-- Add weekly Duo and four-person Squad streak competitions.
-- Apply after 20261224_team_streak_challenges.sql.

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

  -- Separate competitions let friends race together without changing existing solo entries.
  for day_offset in 0..1 loop
    period_start := week_start + 7 * day_offset;
    local_start := period_start::timestamp at time zone public.rkc_timezone();
    local_end := (period_start + 7)::timestamp at time zone public.rkc_timezone() - interval '1 microsecond';

    recurring_key := 'weekly:duo:' || to_char(period_start, 'YYYY-MM-DD');
    insert into public.challenges (
      title, description, format, visibility, origin, created_by, status,
      starts_at, ends_at, min_team_size, max_team_size, completion_bonus_xp,
      difficulty, first_place_points, second_place_points, third_place_points,
      rule_type, target_active_days, is_automated, recurrence_key
    ) values (
      'Weekly 7-Day Duo Streak · ' || to_char(period_start, 'Mon DD'),
      'Form a team of two before Monday IST. Each member must commit on all seven dates through Sunday. The team finishes when both qualify.',
      'duo', 'public', 'platform', null, 'open', local_start, local_end, 2, 2, 0,
      'medium', 200, 100, 50, 'streak_days', 7, true, recurring_key
    ) on conflict (recurrence_key) where recurrence_key is not null do nothing;
    if found then weekly_created := weekly_created + 1; end if;

    recurring_key := 'weekly:squad:' || to_char(period_start, 'YYYY-MM-DD');
    insert into public.challenges (
      title, description, format, visibility, origin, created_by, status,
      starts_at, ends_at, min_team_size, max_team_size, completion_bonus_xp,
      difficulty, first_place_points, second_place_points, third_place_points,
      rule_type, target_active_days, is_automated, recurrence_key
    ) values (
      'Weekly 7-Day Squad Streak · ' || to_char(period_start, 'Mon DD'),
      'Form a team of four before Monday IST. Each member must commit on all seven dates through Sunday. The team finishes when all four qualify.',
      'squad', 'public', 'platform', null, 'open', local_start, local_end, 4, 4, 0,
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
               rank() over (order by
                 case when challenge_row.rule_type <> 'streak_days' then score end desc nulls last,
                 completion_time asc) as final_rank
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

