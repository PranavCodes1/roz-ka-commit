-- Strengthen future scheduled challenges without changing ongoing or completed events.
alter table public.challenges drop constraint if exists challenges_rule_type_check;
alter table public.challenges add constraint challenges_rule_type_check
  check (rule_type in ('deadline_commit', 'active_days', 'streak_days', 'hourly_commit'));

update public.challenges
   set rule_type = 'hourly_commit',
       description = 'Make qualifying public commits in three distinct IST clock hours today. The earliest third hour breaks ties.',
       updated_at = now()
 where is_automated and recurrence_key like 'daily:%'
   and status = 'open' and starts_at > now();

update public.challenges
   set rule_type = 'streak_days', target_active_days = 7,
       title = regexp_replace(title, '^Weekly 5-Day Streak Sprint', 'Weekly 7-Day Streak Sprint'),
       description = 'Make at least one qualifying commit every day from Monday through Sunday IST. Missing a date breaks the seven-day goal.',
       updated_at = now()
 where is_automated and recurrence_key like 'weekly:%'
   and status = 'open' and starts_at > now();

create or replace function public.rkc_member_challenge_progress(
  p_student_id bigint,
  p_challenge_id uuid,
  p_joined_at timestamptz
)
returns table (progress_days integer, completed_at timestamptz)
language plpgsql
security definer
set search_path = public
as $$
declare
  challenge_row public.challenges%rowtype;
  from_day date;
  through_day date;
  completion_day date;
  previous_day date;
  active_date date;
  active_run integer := 0;
begin
  progress_days := 0;
  completed_at := null;
  select * into challenge_row from public.challenges where id = p_challenge_id;
  if not found then return next; return; end if;

  from_day := greatest(
    (challenge_row.starts_at at time zone public.rkc_timezone())::date,
    (coalesce(p_joined_at, challenge_row.starts_at) at time zone public.rkc_timezone())::date
  );
  through_day := (challenge_row.ends_at at time zone public.rkc_timezone())::date;

  select count(*)::integer into progress_days
    from public.daily_activity d
   where d.student_id = p_student_id
     and d.commit_count > 0
     and d.activity_date between from_day and through_day;

  if challenge_row.rule_type = 'hourly_commit' then
    -- One qualifying public commit in each of three distinct local clock hours.
    -- Manual entries have no verified commit time and cannot establish an hour.
    select hour_completed into completed_at
      from (
        select min(c.committed_at) as hour_completed,
               date_trunc('hour', c.committed_at at time zone public.rkc_timezone()) as local_hour
          from public.commits c
         where c.student_id = p_student_id
           and c.committed_at >= greatest(challenge_row.starts_at, coalesce(p_joined_at, challenge_row.starts_at))
           and c.committed_at <= challenge_row.ends_at
         group by 2
      ) hours
     order by local_hour
     offset 2 limit 1;
    return next;
    return;
  end if;

  if challenge_row.rule_type = 'deadline_commit' then
    select min(activity_time) into completed_at from (
      select c.committed_at as activity_time
        from public.commits c
       where c.student_id = p_student_id
         and c.committed_at >= greatest(challenge_row.starts_at, coalesce(p_joined_at, challenge_row.starts_at))
         and c.committed_at <= challenge_row.ends_at
      union all
      select mc.created_at
        from public.manual_contributions mc
       where mc.student_id = p_student_id
         and mc.activity_date between from_day and through_day
         and mc.created_at >= greatest(challenge_row.starts_at, coalesce(p_joined_at, challenge_row.starts_at))
         and mc.created_at <= challenge_row.ends_at
    ) qualifying_work;
    return next;
  end if;

  if challenge_row.rule_type = 'active_days' and progress_days >= challenge_row.target_active_days then
    select activity_date into completion_day
      from (
        select d.activity_date,
               row_number() over (order by d.activity_date) as day_number
          from public.daily_activity d
         where d.student_id = p_student_id
           and d.commit_count > 0
           and d.activity_date between from_day and through_day
      ) active_days
     where day_number = challenge_row.target_active_days;
  elsif challenge_row.rule_type = 'streak_days' then
    for active_date in
      select d.activity_date
        from public.daily_activity d
       where d.student_id = p_student_id
         and d.commit_count > 0
         and d.activity_date between from_day and through_day
       order by d.activity_date
    loop
      if previous_day is not null and active_date = previous_day + 1 then
        active_run := active_run + 1;
      else
        active_run := 1;
      end if;
      previous_day := active_date;
      if active_run >= challenge_row.target_active_days then
        completion_day := active_date;
        exit;
      end if;
    end loop;
  end if;

  if completion_day is not null then
    select min(activity_time) into completed_at from (
      select c.committed_at as activity_time
        from public.commits c
       where c.student_id = p_student_id
         and c.commit_date = completion_day
         and c.committed_at >= greatest(challenge_row.starts_at, coalesce(p_joined_at, challenge_row.starts_at))
         and c.committed_at <= challenge_row.ends_at
      union all
      select mc.created_at
        from public.manual_contributions mc
       where mc.student_id = p_student_id
         and mc.activity_date = completion_day
         and mc.created_at >= greatest(challenge_row.starts_at, coalesce(p_joined_at, challenge_row.starts_at))
         and mc.created_at <= challenge_row.ends_at
    ) completion_work;
    -- Daily activity can also include a verified source without a timestamped row.
    if completed_at is null then
      completed_at := completion_day::timestamp at time zone public.rkc_timezone();
    end if;
  end if;
  return next;
end $$;

create or replace function public.rkc_process_automated_challenges()
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  today_local date := (now() at time zone public.rkc_timezone())::date;
  week_start date := today_local - (extract(isodow from today_local)::integer - 1);
  day_offset integer;
  period_start date;
  local_start timestamptz;
  local_end timestamptz;
  recurring_key text;
  challenge_row public.challenges%rowtype;
  target record;
  daily_created integer := 0;
  weekly_created integer := 0;
  activated integer := 0;
  finalized integer := 0;
  rank_value integer;
begin
  if coalesce(auth.role(), '') <> 'service_role' and not public.is_admin() then
    raise exception 'service role or admin required' using errcode = '42501';
  end if;

  -- Seed today's and tomorrow's daily challenges, plus this and next week's challenge.
  for day_offset in 0..1 loop
    period_start := today_local + day_offset;
    local_start := period_start::timestamp at time zone public.rkc_timezone();
    local_end := (period_start + 1)::timestamp at time zone public.rkc_timezone() - interval '1 microsecond';
    recurring_key := 'daily:' || to_char(period_start, 'YYYY-MM-DD');
    insert into public.challenges (
      title, description, format, visibility, origin, created_by, status,
      starts_at, ends_at, min_team_size, max_team_size, completion_bonus_xp,
      difficulty, first_place_points, second_place_points, third_place_points,
      rule_type, target_active_days, is_automated, recurrence_key
    ) values (
      'Daily Commit Dash · ' || to_char(period_start, 'Mon DD'),
      'Make qualifying public commits in three distinct IST clock hours today. The earliest third hour breaks ties.',
      'solo', 'public', 'platform', null, 'open', local_start, local_end, 1, 1, 0,
      'easy', 100, 50, 25, 'hourly_commit', 1, true, recurring_key
    ) on conflict (recurrence_key) where recurrence_key is not null do nothing;
    if found then daily_created := daily_created + 1; end if;
  end loop;

  for day_offset in 0..1 loop
    period_start := week_start + (7 * day_offset);
    local_start := period_start::timestamp at time zone public.rkc_timezone();
    local_end := (period_start + 7)::timestamp at time zone public.rkc_timezone() - interval '1 microsecond';
    recurring_key := 'weekly:' || to_char(period_start, 'YYYY-MM-DD');
    insert into public.challenges (
      title, description, format, visibility, origin, created_by, status,
      starts_at, ends_at, min_team_size, max_team_size, completion_bonus_xp,
      difficulty, first_place_points, second_place_points, third_place_points,
      rule_type, target_active_days, is_automated, recurrence_key
    ) values (
      'Weekly 7-Day Streak Sprint · ' || to_char(period_start, 'Mon DD'),
      'Make at least one qualifying commit every day from Monday through Sunday IST. Missing a date breaks the seven-day goal.',
      'solo', 'public', 'platform', null, 'open', local_start, local_end, 1, 1, 0,
      'medium', 200, 100, 50, 'streak_days', 7, true, recurring_key
    ) on conflict (recurrence_key) where recurrence_key is not null do nothing;
    if found then weekly_created := weekly_created + 1; end if;
  end loop;

  -- Activate at the scheduled start. Members can join before or during the window.
  for challenge_row in
    update public.challenges c
       set status = 'active', updated_at = now()
     where c.is_automated and c.status = 'open'
       and c.starts_at <= now()
     returning c.*
  loop
    activated := activated + 1;
  end loop;

  -- Wait until every linked participant has been synced after the deadline before closing.
  for challenge_row in
    select c.* from public.challenges c
     where c.is_automated and c.status = 'active' and c.ends_at < now()
       and not exists (
         select 1
           from public.challenge_team_members m
           join public.student_accounts sa on sa.user_id = m.user_id
           join public.students s on s.id = sa.student_id
          where m.challenge_id = c.id and m.membership_status = 'accepted'
            and (s.last_synced_at is null or s.last_synced_at < c.ends_at)
       )
     order by c.ends_at
     for update skip locked
  loop
    for target in select id from public.challenge_teams where challenge_id = challenge_row.id loop
      perform public.rkc_refresh_challenge_score(challenge_row.id, target.id);
    end loop;

    update public.challenge_results r
       set final_rank = ranked.final_rank,
           finalized_at = now(),
           updated_at = now()
      from (
        select team_id,
               rank() over (order by score desc, completion_time asc) as final_rank
          from public.challenge_results
         where challenge_id = challenge_row.id and qualified
      ) ranked
     where r.challenge_id = challenge_row.id and r.team_id = ranked.team_id;
    update public.challenge_results
       set finalized_at = now(), updated_at = now()
     where challenge_id = challenge_row.id and finalized_at is null;

    insert into public.challenge_point_awards (challenge_id, team_id, student_id, final_rank, points)
    select r.challenge_id, r.team_id, sa.student_id, r.final_rank,
           case r.final_rank
             when 1 then challenge_row.first_place_points
             when 2 then challenge_row.second_place_points
             when 3 then challenge_row.third_place_points
           end
      from public.challenge_results r
      join public.challenge_team_members m
        on m.team_id = r.team_id and m.challenge_id = r.challenge_id and m.membership_status = 'accepted'
      join public.student_accounts sa on sa.user_id = m.user_id
     where r.challenge_id = challenge_row.id and r.qualified and r.final_rank between 1 and 3
       and case r.final_rank
             when 1 then challenge_row.first_place_points
             when 2 then challenge_row.second_place_points
             when 3 then challenge_row.third_place_points
           end > 0
    on conflict (challenge_id, student_id) do nothing;

    if challenge_row.completion_bonus_xp > 0 then
      insert into public.xp_events (user_id, challenge_id, source_type, source_id, xp_delta, note)
      select m.user_id, challenge_row.id, 'challenge_completion', challenge_row.id,
             challenge_row.completion_bonus_xp, 'Automated challenge completion'
        from public.challenge_results r
        join public.challenge_team_members m on m.team_id = r.team_id and m.challenge_id = r.challenge_id
       where r.challenge_id = challenge_row.id and r.qualified and m.membership_status = 'accepted'
      on conflict (user_id, source_type, source_id) do nothing;
    end if;
    insert into public.user_badges (user_id, badge_key, challenge_id, source_id)
    select distinct m.user_id, 'first_finish', challenge_row.id, challenge_row.id
      from public.challenge_results r
      join public.challenge_team_members m on m.team_id = r.team_id and m.challenge_id = r.challenge_id
     where r.challenge_id = challenge_row.id and r.qualified and m.membership_status = 'accepted'
    on conflict (user_id, badge_key) do nothing;
    insert into public.user_badges (user_id, badge_key, challenge_id, source_id)
    select distinct m.user_id, 'racing_champion', challenge_row.id, challenge_row.id
      from public.challenge_results r
      join public.challenge_team_members m on m.team_id = r.team_id and m.challenge_id = r.challenge_id
     where r.challenge_id = challenge_row.id and r.qualified and r.final_rank = 1 and m.membership_status = 'accepted'
    on conflict (user_id, badge_key) do nothing;
    if challenge_row.format = 'squad' then
      insert into public.user_badges (user_id, badge_key, challenge_id, source_id)
      select distinct m.user_id, 'squad_builder', challenge_row.id, challenge_row.id
        from public.challenge_results r
        join public.challenge_team_members m on m.team_id = r.team_id and m.challenge_id = r.challenge_id
       where r.challenge_id = challenge_row.id and r.qualified and m.membership_status = 'accepted'
      on conflict (user_id, badge_key) do nothing;
    end if;
    update public.challenges set status = 'completed', updated_at = now() where id = challenge_row.id;
    finalized := finalized + 1;
  end loop;

  return jsonb_build_object(
    'daily_created', daily_created,
    'weekly_created', weekly_created,
    'activated', activated,
    'finalized', finalized
  );
end $$;

