-- Automated, activity-verifiable challenges.
-- Apply after 20261214_challenge_activity_scoring.sql.

alter table public.challenges
  add column if not exists rule_type text not null default 'active_days'
    check (rule_type in ('deadline_commit', 'active_days', 'streak_days')),
  add column if not exists target_active_days smallint not null default 1
    check (target_active_days between 1 and 90),
  add column if not exists is_automated boolean not null default false,
  add column if not exists recurrence_key text;

create unique index if not exists challenges_recurrence_key_unique
  on public.challenges (recurrence_key) where recurrence_key is not null;
grant select (rule_type, target_active_days, is_automated)
  on public.challenges to anon, authenticated;

alter table public.challenge_results
  add column if not exists qualified boolean not null default false,
  add column if not exists completion_time timestamptz;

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

create or replace function public.rkc_refresh_challenge_score(p_challenge_id uuid, p_team_id uuid)
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
  challenge_row public.challenges%rowtype;
  activity_points integer;
  start_day date;
  end_day date;
  accepted_count integer := 0;
  team_qualified boolean := true;
  team_completion_time timestamptz := null;
  member_row record;
  linked_student_id bigint;
  member_days integer;
  member_completion_time timestamptz;
begin
  perform 1 from public.challenge_teams t
   where t.id = p_team_id and t.challenge_id = p_challenge_id
   for update;
  if not found then return 0; end if;

  select * into challenge_row from public.challenges where id = p_challenge_id;
  if not found or challenge_row.status <> 'active' then return 0; end if;
  start_day := (challenge_row.starts_at at time zone public.rkc_timezone())::date;
  end_day := (challenge_row.ends_at at time zone public.rkc_timezone())::date;

  select coalesce(sum(d.points), 0)::integer into activity_points
    from public.challenge_team_members m
    join public.student_accounts sa on sa.user_id = m.user_id
    join public.daily_activity d on d.student_id = sa.student_id
   where m.challenge_id = p_challenge_id
     and m.team_id = p_team_id
     and m.membership_status = 'accepted'
     and d.activity_date between greatest(
       start_day,
       (coalesce(m.responded_at, m.invited_at) at time zone public.rkc_timezone())::date
     ) and end_day;

  if challenge_row.is_automated then
    for member_row in
      select m.user_id, m.responded_at, m.invited_at
        from public.challenge_team_members m
       where m.challenge_id = p_challenge_id
         and m.team_id = p_team_id
         and m.membership_status = 'accepted'
    loop
      accepted_count := accepted_count + 1;
      select sa.student_id into linked_student_id
        from public.student_accounts sa where sa.user_id = member_row.user_id;
      if not found then
        team_qualified := false;
        continue;
      end if;
      select p.progress_days, p.completed_at
        into member_days, member_completion_time
        from public.rkc_member_challenge_progress(
          linked_student_id, p_challenge_id, coalesce(member_row.responded_at, member_row.invited_at)
        ) p;
      if member_completion_time is null then
        team_qualified := false;
      elsif team_completion_time is null or member_completion_time > team_completion_time then
        team_completion_time := member_completion_time;
      end if;
    end loop;
    if accepted_count < challenge_row.min_team_size then team_qualified := false; end if;
  end if;

  insert into public.challenge_results (
    challenge_id, team_id, score, activity_score, submission_score,
    activity_updated_at, qualified, completion_time, updated_at
  ) values (
    p_challenge_id, p_team_id, activity_points, activity_points, 0,
    now(), case when challenge_row.is_automated then team_qualified else false end,
    case when challenge_row.is_automated and team_qualified then team_completion_time else null end,
    now()
  )
  on conflict (challenge_id, team_id) do update
    set activity_score = excluded.activity_score,
        score = excluded.activity_score + challenge_results.submission_score,
        activity_updated_at = now(),
        qualified = case when challenge_row.is_automated then excluded.qualified else challenge_results.qualified end,
        completion_time = case when challenge_row.is_automated then excluded.completion_time else challenge_results.completion_time end,
        updated_at = now()
    where challenge_results.finalized_at is null;
  return activity_points;
end $$;

create or replace function public.rkc_create_automated_community_challenge(
  p_title text,
  p_description text,
  p_format text,
  p_visibility text,
  p_starts_at timestamptz,
  p_ends_at timestamptz,
  p_min_team_size smallint default null,
  p_max_team_size smallint default null,
  p_difficulty text default 'easy',
  p_rule_type text default 'deadline_commit',
  p_target_active_days smallint default 1
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  result_id uuid;
  team_min smallint;
  team_max smallint;
  reward_first integer;
  reward_second integer;
  reward_third integer;
  duration_days integer;
begin
  if auth.uid() is null or not public.rkc_is_approved_contributor() then
    raise exception 'approved contributor account required' using errcode = '42501';
  end if;
  if p_format not in ('solo', 'duo', 'squad') or p_visibility not in ('public', 'invite_only') then
    raise exception 'invalid challenge format or visibility' using errcode = '22023';
  end if;
  if p_rule_type not in ('deadline_commit', 'active_days', 'streak_days') then
    raise exception 'choose a supported challenge rule' using errcode = '22023';
  end if;
  if p_rule_type = 'streak_days' and p_format <> 'solo' then
    raise exception 'streak challenges currently require Solo format' using errcode = '22023';
  end if;
  if p_starts_at < now() or p_ends_at <= p_starts_at or p_ends_at > p_starts_at + interval '90 days' then
    raise exception 'challenge must start in the future and last no more than 90 days' using errcode = '22023';
  end if;
  if p_difficulty = 'easy' then reward_first := 100; reward_second := 50; reward_third := 25;
  elsif p_difficulty = 'medium' then reward_first := 200; reward_second := 100; reward_third := 50;
  elsif p_difficulty = 'hard' then reward_first := 300; reward_second := 150; reward_third := 75;
  else raise exception 'invalid challenge difficulty' using errcode = '22023';
  end if;
  duration_days := (p_ends_at at time zone public.rkc_timezone())::date
                 - (p_starts_at at time zone public.rkc_timezone())::date + 1;
  if p_rule_type = 'deadline_commit' then p_target_active_days := 1; end if;
  if p_target_active_days is null or p_target_active_days < 1 or p_target_active_days > duration_days then
    raise exception 'active-day goal must fit inside the challenge duration' using errcode = '22023';
  end if;
  if p_format = 'solo' then team_min := 1; team_max := 1;
  elsif p_format = 'duo' then team_min := 2; team_max := 2;
  else team_min := coalesce(p_min_team_size, 2); team_max := coalesce(p_max_team_size, 5);
  end if;
  insert into public.challenges (
    title, description, format, visibility, origin, created_by, status,
    starts_at, ends_at, min_team_size, max_team_size, completion_bonus_xp,
    difficulty, first_place_points, second_place_points, third_place_points,
    rule_type, target_active_days, is_automated
  ) values (
    btrim(p_title), btrim(p_description), p_format, p_visibility, 'user', auth.uid(), 'open',
    p_starts_at, p_ends_at, team_min, team_max, 0,
    p_difficulty, reward_first, reward_second, reward_third,
    p_rule_type, p_target_active_days, true
  ) returning id into result_id;
  return result_id;
end $$;

-- Refresh on activity and membership changes already calls this function.
-- Prevent manual submissions from entering a challenge that promises automatic verification.
create or replace function public.rkc_reject_automated_submission()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if exists (select 1 from public.challenges where id = new.challenge_id and is_automated) then
    raise exception 'automated challenges are verified from linked GitHub activity' using errcode = '22023';
  end if;
  return new;
end $$;
drop trigger if exists challenge_submissions_auto_verify on public.challenge_submissions;
create trigger challenge_submissions_auto_verify
  before insert on public.challenge_submissions
  for each row execute function public.rkc_reject_automated_submission();

-- Legacy admin RPCs can still manage old challenges, but cannot finalize an
-- automated challenge or bypass its sync/freshness gate.
create or replace function public.rkc_guard_automated_challenge_status()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if old.is_automated and new.status = 'completed'
     and coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'automated challenges are finalized by the activity sync' using errcode = '42501';
  end if;
  if old.is_automated and old.status = 'open' and new.status = 'active'
     and now() < old.starts_at then
    raise exception 'automated challenge has not reached its scheduled start' using errcode = '22023';
  end if;
  return new;
end $$;
drop trigger if exists automated_challenge_status_guard on public.challenges;
create trigger automated_challenge_status_guard
  before update of status on public.challenges
  for each row execute function public.rkc_guard_automated_challenge_status();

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
      'Log at least one qualifying commit during this IST day. Finish earlier for a higher rank. Verified from linked RKC activity.',
      'solo', 'public', 'platform', null, 'open', local_start, local_end, 1, 1, 0,
      'easy', 100, 50, 25, 'deadline_commit', 1, true, recurring_key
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
      'Weekly 5-Day Streak Sprint · ' || to_char(period_start, 'Mon DD'),
      'Make qualifying commits on five separate days this IST week. All ranked placements are calculated automatically from linked RKC activity.',
      'solo', 'public', 'platform', null, 'open', local_start, local_end, 1, 1, 0,
      'medium', 200, 100, 50, 'active_days', 5, true, recurring_key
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

create or replace function public.rkc_admin_create_platform_automated_challenge(
  p_title text,
  p_description text,
  p_format text,
  p_visibility text,
  p_starts_at timestamptz,
  p_ends_at timestamptz,
  p_min_team_size smallint default null,
  p_max_team_size smallint default null,
  p_completion_bonus_xp integer default 0,
  p_difficulty text default 'easy',
  p_rule_type text default 'deadline_commit',
  p_target_active_days smallint default 1
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  result_id uuid;
  team_min smallint;
  team_max smallint;
  reward_first integer;
  reward_second integer;
  reward_third integer;
  duration_days integer;
begin
  if not public.is_admin() then raise exception 'admin only' using errcode = '42501'; end if;
  if p_format not in ('solo', 'duo', 'squad') or p_visibility <> 'public' then
    raise exception 'platform challenges must be public and use a valid format' using errcode = '22023';
  end if;
  if p_rule_type not in ('deadline_commit', 'active_days', 'streak_days') then
    raise exception 'choose a supported challenge rule' using errcode = '22023';
  end if;
  if p_rule_type = 'streak_days' and p_format <> 'solo' then
    raise exception 'streak challenges currently require Solo format' using errcode = '22023';
  end if;
  if p_starts_at < now() or p_ends_at <= p_starts_at or p_ends_at > p_starts_at + interval '90 days' then
    raise exception 'challenge must start in the future and last no more than 90 days' using errcode = '22023';
  end if;
  if p_difficulty = 'easy' then reward_first := 100; reward_second := 50; reward_third := 25;
  elsif p_difficulty = 'medium' then reward_first := 200; reward_second := 100; reward_third := 50;
  elsif p_difficulty = 'hard' then reward_first := 300; reward_second := 150; reward_third := 75;
  else raise exception 'invalid challenge difficulty' using errcode = '22023';
  end if;
  duration_days := (p_ends_at at time zone public.rkc_timezone())::date
                 - (p_starts_at at time zone public.rkc_timezone())::date + 1;
  if p_rule_type = 'deadline_commit' then p_target_active_days := 1; end if;
  if p_target_active_days is null or p_target_active_days < 1 or p_target_active_days > duration_days then
    raise exception 'active-day goal must fit inside the challenge duration' using errcode = '22023';
  end if;
  if p_format = 'solo' then team_min := 1; team_max := 1;
  elsif p_format = 'duo' then team_min := 2; team_max := 2;
  else team_min := coalesce(p_min_team_size, 2); team_max := coalesce(p_max_team_size, 5);
  end if;
  insert into public.challenges (
    title, description, format, visibility, origin, created_by, status,
    starts_at, ends_at, min_team_size, max_team_size, completion_bonus_xp,
    difficulty, first_place_points, second_place_points, third_place_points,
    rule_type, target_active_days, is_automated
  ) values (
    btrim(p_title), btrim(p_description), p_format, p_visibility, 'platform', null, 'open',
    p_starts_at, p_ends_at, team_min, team_max, coalesce(p_completion_bonus_xp, 0),
    p_difficulty, reward_first, reward_second, reward_third,
    p_rule_type, p_target_active_days, true
  ) returning id into result_id;
  return result_id;
end $$;

-- Team creation and solo joining remain open after automatic activation.
create or replace function public.rkc_join_solo_challenge(p_challenge_id uuid)
returns uuid
language plpgsql security definer set search_path = public
as $$
declare challenge_row public.challenges%rowtype; member_name text; team_id uuid;
begin
  if auth.uid() is null or not public.rkc_is_approved_contributor() then
    raise exception 'approved contributor account required' using errcode = '42501';
  end if;
  select * into challenge_row from public.challenges where id = p_challenge_id for update;
  if not found or challenge_row.format <> 'solo' or challenge_row.status not in ('open', 'active')
     or challenge_row.visibility <> 'public' or now() > challenge_row.ends_at then
    raise exception 'solo challenge is not open for joining' using errcode = '22023';
  end if;
  select display_name into member_name from public.contributor_profiles where user_id = auth.uid();
  insert into public.challenge_teams (challenge_id, name, captain_user_id)
  values (p_challenge_id, member_name, auth.uid()) returning id into team_id;
  insert into public.challenge_team_members (challenge_id, team_id, user_id, member_role, membership_status, invited_by, responded_at)
  values (p_challenge_id, team_id, auth.uid(), 'captain', 'accepted', auth.uid(), now());
  return team_id;
end $$;

create or replace function public.rkc_create_challenge_team(p_challenge_id uuid, p_team_name text)
returns uuid
language plpgsql security definer set search_path = public
as $$
declare challenge_row public.challenges%rowtype; team_id uuid;
begin
  if auth.uid() is null or not public.rkc_is_approved_contributor() then
    raise exception 'approved contributor account required' using errcode = '42501';
  end if;
  select * into challenge_row from public.challenges where id = p_challenge_id for update;
  if not found or challenge_row.format not in ('duo', 'squad') or challenge_row.status not in ('open', 'active')
     or now() > challenge_row.ends_at then
    raise exception 'team challenge is not open for joining' using errcode = '22023';
  end if;
  insert into public.challenge_teams (challenge_id, name, captain_user_id)
  values (p_challenge_id, btrim(p_team_name), auth.uid()) returning id into team_id;
  insert into public.challenge_team_members (challenge_id, team_id, user_id, member_role, membership_status, invited_by, responded_at)
  values (p_challenge_id, team_id, auth.uid(), 'captain', 'accepted', auth.uid(), now());
  return team_id;
end $$;

create or replace function public.rkc_invite_solo_challenge(p_challenge_id uuid, p_invited_user uuid)
returns uuid
language plpgsql security definer set search_path = public
as $$
declare challenge_row public.challenges%rowtype; invitee_name text; team_id uuid;
begin
  if auth.uid() is null or not public.rkc_is_approved_contributor() then
    raise exception 'approved contributor account required' using errcode = '42501';
  end if;
  select * into challenge_row from public.challenges where id = p_challenge_id for update;
  if not found or challenge_row.format <> 'solo' or challenge_row.status not in ('open', 'active') or now() > challenge_row.ends_at then
    raise exception 'solo challenge is not open for invitations' using errcode = '22023';
  end if;
  if challenge_row.created_by is distinct from auth.uid() and not public.is_admin() then raise exception 'challenge creator only' using errcode = '42501'; end if;
  if p_invited_user = auth.uid() or not exists (
    select 1 from public.contributor_profiles where user_id = p_invited_user and approval_status = 'approved'
  ) then raise exception 'invitee must be another approved contributor' using errcode = '22023'; end if;
  select display_name into invitee_name from public.contributor_profiles where user_id = p_invited_user;
  insert into public.challenge_teams (challenge_id, name, captain_user_id)
  values (p_challenge_id, invitee_name, p_invited_user) returning id into team_id;
  insert into public.challenge_team_members (challenge_id, team_id, user_id, member_role, membership_status, invited_by)
  values (p_challenge_id, team_id, p_invited_user, 'captain', 'invited', auth.uid());
  return team_id;
end $$;

-- Community challenge creation uses only structured rules whose outcomes can be checked in RKC.
revoke all on function public.rkc_create_community_challenge(text, text, text, text, timestamptz, timestamptz, smallint, smallint, text) from public, anon, authenticated;
revoke all on function public.rkc_create_challenge(text, text, text, text, timestamptz, timestamptz, smallint, smallint) from public, anon, authenticated;
revoke all on function public.rkc_admin_create_platform_challenge_fixed(text, text, text, text, timestamptz, timestamptz, smallint, smallint, integer, text) from public, anon, authenticated;
revoke all on function public.rkc_admin_create_platform_challenge_rewards(text, text, text, text, timestamptz, timestamptz, smallint, smallint, integer, integer, integer, integer) from public, anon, authenticated;

revoke all on function public.rkc_member_challenge_progress(bigint, uuid, timestamptz) from public, anon, authenticated;
revoke all on function public.rkc_reject_automated_submission() from public, anon, authenticated;
revoke all on function public.rkc_guard_automated_challenge_status() from public, anon, authenticated;
revoke all on function public.rkc_process_automated_challenges() from public, anon, authenticated;
grant execute on function public.rkc_create_automated_community_challenge(text, text, text, text, timestamptz, timestamptz, smallint, smallint, text, text, smallint) to authenticated;
grant execute on function public.rkc_process_automated_challenges() to service_role;
revoke all on function public.rkc_admin_create_platform_automated_challenge(text, text, text, text, timestamptz, timestamptz, smallint, smallint, integer, text, text, smallint) from public, anon;
grant execute on function public.rkc_admin_create_platform_automated_challenge(text, text, text, text, timestamptz, timestamptz, smallint, smallint, integer, text, text, smallint) to authenticated;

