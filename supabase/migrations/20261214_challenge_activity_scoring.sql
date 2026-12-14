-- Automatic challenge score from existing RKC daily activity.
-- Apply after 20261213_challenges.sql. Rank rewards add to main totals through a separate ledger;
-- the daily_activity table and all streak calculations remain unchanged.

-- Keep existing moderator-entered scores as submission_score; activity_score is additive.
alter table public.challenges
  add column if not exists difficulty text not null default 'easy' check (difficulty in ('easy', 'medium', 'hard')),
  add column if not exists first_place_points integer not null default 0 check (first_place_points between 0 and 10000),
  add column if not exists second_place_points integer not null default 0 check (second_place_points between 0 and 10000),
  add column if not exists third_place_points integer not null default 0 check (third_place_points between 0 and 10000);

-- Rank rewards are separate from team challenge scores and from daily_activity.
-- The student_id snapshot lets awards contribute to that public profile's RKC total.
create table if not exists public.challenge_point_awards (
  challenge_id uuid not null references public.challenges (id) on delete cascade,
  team_id uuid not null,
  student_id bigint not null references public.students (id) on delete cascade,
  final_rank integer not null check (final_rank between 1 and 3),
  points integer not null check (points > 0),
  awarded_on date not null default ((now() at time zone public.rkc_timezone())::date),
  primary key (challenge_id, student_id),
  foreign key (team_id, challenge_id)
    references public.challenge_teams (id, challenge_id) on delete cascade
);
create index if not exists challenge_point_awards_student_day_idx
  on public.challenge_point_awards (student_id, awarded_on desc);
alter table public.challenge_point_awards enable row level security;
revoke all on public.challenge_point_awards from anon, authenticated;
grant select (student_id, points, awarded_on)
  on public.challenge_point_awards to anon, authenticated;
grant select (first_place_points, second_place_points, third_place_points)
  on public.challenges to anon, authenticated;
drop policy if exists "challenge point awards: public read" on public.challenge_point_awards;
create policy "challenge point awards: public read" on public.challenge_point_awards
  for select to anon, authenticated using (true);

grant select (difficulty) on public.challenges to anon, authenticated;

do $$
begin
  if not exists (
    select 1 from information_schema.columns
     where table_schema = 'public' and table_name = 'challenge_results' and column_name = 'submission_score'
  ) then
    alter table public.challenge_results
      add column activity_score integer not null default 0 check (activity_score >= 0),
      add column submission_score integer not null default 0 check (submission_score >= 0),
      add column activity_updated_at timestamptz;
    update public.challenge_results set submission_score = score;
  else
    alter table public.challenge_results
      add column if not exists activity_score integer not null default 0 check (activity_score >= 0),
      add column if not exists activity_updated_at timestamptz;
  end if;
end $$;

-- Legacy pending challenge reviews use the stored difficulty to apply fixed rewards.
create or replace function public.rkc_admin_review_challenge_rewards(
  p_challenge_id uuid,
  p_status text,
  p_first_place_points integer default 0,
  p_second_place_points integer default 0,
  p_third_place_points integer default 0,
  p_note text default null
)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.is_admin() then raise exception 'admin only' using errcode = '42501'; end if;
  if p_status is null or p_status not in ('open', 'rejected') then raise exception 'invalid challenge review status' using errcode = '22023'; end if;
  if p_first_place_points not between 0 and 10000 or p_second_place_points not between 0 and 10000 or p_third_place_points not between 0 and 10000 then
    raise exception 'rank rewards must be between 0 and 10000' using errcode = '22023';
  end if;
  update public.challenges
     set status = p_status,
         first_place_points = case when p_status = 'open' then case difficulty when 'easy' then 100 when 'medium' then 200 when 'hard' then 300 else 100 end else 0 end,
         second_place_points = case when p_status = 'open' then case difficulty when 'easy' then 50 when 'medium' then 100 when 'hard' then 150 else 50 end else 0 end,
         third_place_points = case when p_status = 'open' then case difficulty when 'easy' then 25 when 'medium' then 50 when 'hard' then 75 else 25 end else 0 end,
         reviewed_by = auth.uid(), reviewed_at = now(),
         review_note = nullif(left(btrim(coalesce(p_note, '')), 500), ''), updated_at = now()
   where id = p_challenge_id and status = 'pending_review';
  if not found then raise exception 'pending challenge not found' using errcode = 'P0002'; end if;
end $$;

create or replace function public.rkc_admin_create_platform_challenge_rewards(
  p_title text,
  p_description text,
  p_format text,
  p_visibility text,
  p_starts_at timestamptz,
  p_ends_at timestamptz,
  p_min_team_size smallint default null,
  p_max_team_size smallint default null,
  p_completion_bonus_xp integer default 0,
  p_first_place_points integer default 0,
  p_second_place_points integer default 0,
  p_third_place_points integer default 0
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
begin
  if not public.is_admin() then raise exception 'admin only' using errcode = '42501'; end if;
  if p_format not in ('solo', 'duo', 'squad') or p_visibility <> 'public' then
    raise exception 'platform challenges must be public and use a valid format' using errcode = '22023';
  end if;
  if p_first_place_points not between 0 and 10000 or p_second_place_points not between 0 and 10000 or p_third_place_points not between 0 and 10000 then
    raise exception 'rank rewards must be between 0 and 10000' using errcode = '22023';
  end if;
  if p_format = 'solo' then team_min := 1; team_max := 1;
  elsif p_format = 'duo' then team_min := 2; team_max := 2;
  else team_min := coalesce(p_min_team_size, 2); team_max := coalesce(p_max_team_size, 5);
  end if;
  insert into public.challenges (
    title, description, format, visibility, origin, created_by, status,
    starts_at, ends_at, min_team_size, max_team_size, completion_bonus_xp,
    first_place_points, second_place_points, third_place_points
  ) values (
    btrim(p_title), btrim(p_description), p_format, p_visibility, 'platform', null, 'open',
    p_starts_at, p_ends_at, team_min, team_max, coalesce(p_completion_bonus_xp, 0),
    p_first_place_points, p_second_place_points, p_third_place_points
  ) returning id into result_id;
  return result_id;
end $$;

revoke all on function public.rkc_admin_review_challenge_rewards(uuid, text, integer, integer, integer, text) from public, anon;
grant execute on function public.rkc_admin_review_challenge_rewards(uuid, text, integer, integer, integer, text) to authenticated;
revoke all on function public.rkc_admin_create_platform_challenge_rewards(text, text, text, text, timestamptz, timestamptz, smallint, smallint, integer, integer, integer, integer) from public, anon;
grant execute on function public.rkc_admin_create_platform_challenge_rewards(text, text, text, text, timestamptz, timestamptz, smallint, smallint, integer, integer, integer, integer) to authenticated;

-- Community challenges publish immediately for approved contributors. Rank rewards
-- come from this fixed difficulty table; creators cannot choose point amounts.
create or replace function public.rkc_create_community_challenge(
  p_title text,
  p_description text,
  p_format text,
  p_visibility text,
  p_starts_at timestamptz,
  p_ends_at timestamptz,
  p_min_team_size smallint default null,
  p_max_team_size smallint default null,
  p_difficulty text default 'easy'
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
  points_first integer;
  points_second integer;
  points_third integer;
begin
  if auth.uid() is null or not public.rkc_is_approved_contributor() then
    raise exception 'approved contributor account required' using errcode = '42501';
  end if;
  if p_format not in ('solo', 'duo', 'squad') or p_visibility not in ('public', 'invite_only') then
    raise exception 'invalid challenge format or visibility' using errcode = '22023';
  end if;
  if p_difficulty = 'easy' then points_first := 100; points_second := 50; points_third := 25;
  elsif p_difficulty = 'medium' then points_first := 200; points_second := 100; points_third := 50;
  elsif p_difficulty = 'hard' then points_first := 300; points_second := 150; points_third := 75;
  else raise exception 'invalid challenge difficulty' using errcode = '22023';
  end if;
  if p_format = 'solo' then team_min := 1; team_max := 1;
  elsif p_format = 'duo' then team_min := 2; team_max := 2;
  else team_min := coalesce(p_min_team_size, 2); team_max := coalesce(p_max_team_size, 5);
  end if;
  insert into public.challenges (
    title, description, format, visibility, origin, created_by, status, starts_at, ends_at,
    min_team_size, max_team_size, completion_bonus_xp, difficulty,
    first_place_points, second_place_points, third_place_points
  ) values (
    btrim(p_title), btrim(p_description), p_format, p_visibility, 'user', auth.uid(), 'open', p_starts_at, p_ends_at,
    team_min, team_max, 0, p_difficulty, points_first, points_second, points_third
  ) returning id into result_id;
  return result_id;
end $$;

create or replace function public.rkc_admin_create_platform_challenge_fixed(
  p_title text,
  p_description text,
  p_format text,
  p_visibility text,
  p_starts_at timestamptz,
  p_ends_at timestamptz,
  p_min_team_size smallint default null,
  p_max_team_size smallint default null,
  p_completion_bonus_xp integer default 0,
  p_difficulty text default 'easy'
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
  points_first integer;
  points_second integer;
  points_third integer;
begin
  if not public.is_admin() then raise exception 'admin only' using errcode = '42501'; end if;
  if p_format not in ('solo', 'duo', 'squad') or p_visibility <> 'public' then
    raise exception 'platform challenges must be public and use a valid format' using errcode = '22023';
  end if;
  if p_difficulty = 'easy' then points_first := 100; points_second := 50; points_third := 25;
  elsif p_difficulty = 'medium' then points_first := 200; points_second := 100; points_third := 50;
  elsif p_difficulty = 'hard' then points_first := 300; points_second := 150; points_third := 75;
  else raise exception 'invalid challenge difficulty' using errcode = '22023';
  end if;
  if p_format = 'solo' then team_min := 1; team_max := 1;
  elsif p_format = 'duo' then team_min := 2; team_max := 2;
  else team_min := coalesce(p_min_team_size, 2); team_max := coalesce(p_max_team_size, 5);
  end if;
  insert into public.challenges (
    title, description, format, visibility, origin, created_by, status, starts_at, ends_at,
    min_team_size, max_team_size, completion_bonus_xp, difficulty,
    first_place_points, second_place_points, third_place_points
  ) values (
    btrim(p_title), btrim(p_description), p_format, p_visibility, 'platform', null, 'open', p_starts_at, p_ends_at,
    team_min, team_max, coalesce(p_completion_bonus_xp, 0), p_difficulty,
    points_first, points_second, points_third
  ) returning id into result_id;
  return result_id;
end $$;

revoke all on function public.rkc_create_community_challenge(text, text, text, text, timestamptz, timestamptz, smallint, smallint, text) from public, anon;
grant execute on function public.rkc_create_community_challenge(text, text, text, text, timestamptz, timestamptz, smallint, smallint, text) to authenticated;
revoke all on function public.rkc_admin_create_platform_challenge_fixed(text, text, text, text, timestamptz, timestamptz, smallint, smallint, integer, text) from public, anon;
grant execute on function public.rkc_admin_create_platform_challenge_fixed(text, text, text, text, timestamptz, timestamptz, smallint, smallint, integer, text) to authenticated;
-- Disable the older user-facing RPCs so new challenges cannot bypass fixed rewards.
revoke all on function public.rkc_admin_create_platform_challenge_rewards(text, text, text, text, timestamptz, timestamptz, smallint, smallint, integer, integer, integer, integer) from public, anon, authenticated;
revoke all on function public.rkc_create_platform_challenge(text, text, text, text, timestamptz, timestamptz, smallint, smallint, integer) from public, anon, authenticated;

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
begin
  -- Serialize recalculations for a team so overlapping sync batches cannot overwrite
  -- one another with a stale sum.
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

  insert into public.challenge_results (
    challenge_id, team_id, score, activity_score, submission_score, activity_updated_at, updated_at
  ) values (
    p_challenge_id, p_team_id, activity_points, activity_points, 0, now(), now()
  )
  on conflict (challenge_id, team_id) do update
    set activity_score = excluded.activity_score,
        score = excluded.activity_score + challenge_results.submission_score,
        activity_updated_at = now(),
        updated_at = now()
    where challenge_results.finalized_at is null;
  return activity_points;
end $$;

create or replace function public.rkc_refresh_challenge_scores_for_user(p_user_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare target record;
begin
  for target in
    select distinct m.challenge_id, m.team_id
      from public.challenge_team_members m
      join public.challenges c on c.id = m.challenge_id and c.status = 'active'
     where m.user_id = p_user_id and m.membership_status = 'accepted'
  loop
    perform public.rkc_refresh_challenge_score(target.challenge_id, target.team_id);
  end loop;
end $$;

create or replace function public.rkc_daily_activity_challenge_scores()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare changed_user uuid;
begin
  if tg_op = 'UPDATE' and old.student_id is distinct from new.student_id then
    for changed_user in select user_id from public.student_accounts where student_id = old.student_id loop
      perform public.rkc_refresh_challenge_scores_for_user(changed_user);
    end loop;
  end if;
  if tg_op <> 'DELETE' then
    for changed_user in select user_id from public.student_accounts where student_id = new.student_id loop
      perform public.rkc_refresh_challenge_scores_for_user(changed_user);
    end loop;
  elsif tg_op = 'DELETE' then
    for changed_user in select user_id from public.student_accounts where student_id = old.student_id loop
      perform public.rkc_refresh_challenge_scores_for_user(changed_user);
    end loop;
  end if;
  return null;
end $$;

drop trigger if exists daily_activity_challenge_scores on public.daily_activity;
create trigger daily_activity_challenge_scores
  after insert or update or delete on public.daily_activity
  for each row execute function public.rkc_daily_activity_challenge_scores();

create or replace function public.rkc_student_account_challenge_scores()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if tg_op in ('UPDATE', 'DELETE') then
    perform public.rkc_refresh_challenge_scores_for_user(old.user_id);
  end if;
  if tg_op in ('INSERT', 'UPDATE') then
    perform public.rkc_refresh_challenge_scores_for_user(new.user_id);
  end if;
  return null;
end $$;

drop trigger if exists student_accounts_challenge_scores on public.student_accounts;
create trigger student_accounts_challenge_scores
  after insert or update or delete on public.student_accounts
  for each row execute function public.rkc_student_account_challenge_scores();

create or replace function public.rkc_team_member_challenge_scores()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if tg_op in ('UPDATE', 'DELETE') then
    perform public.rkc_refresh_challenge_score(old.challenge_id, old.team_id);
  end if;
  if tg_op in ('INSERT', 'UPDATE') then
    perform public.rkc_refresh_challenge_score(new.challenge_id, new.team_id);
  end if;
  return null;
end $$;

drop trigger if exists challenge_team_member_challenge_scores on public.challenge_team_members;
create trigger challenge_team_member_challenge_scores
  after insert or update or delete on public.challenge_team_members
  for each row execute function public.rkc_team_member_challenge_scores();

create or replace function public.rkc_challenge_started_scores()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare target record;
begin
  for target in select id from public.challenge_teams where challenge_id = new.id loop
    perform public.rkc_refresh_challenge_score(new.id, target.id);
  end loop;
  return null;
end $$;

drop trigger if exists challenge_started_scores on public.challenges;
create trigger challenge_started_scores
  after update of status on public.challenges
  for each row when (old.status is distinct from new.status and new.status = 'active')
  execute function public.rkc_challenge_started_scores();

-- Include the activity-derived score when an admin accepts a work submission.
create or replace function public.rkc_review_challenge_submission(
  p_submission_id uuid,
  p_status text,
  p_score integer default 0,
  p_note text default null
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  submission_row public.challenge_submissions%rowtype;
  challenge_row public.challenges%rowtype;
begin
  if not public.is_admin() then raise exception 'admin only' using errcode = '42501'; end if;
  if p_status is null or p_status not in ('approved', 'rejected') or p_score is null or p_score < 0 or p_score > 10000 then
    raise exception 'invalid submission review' using errcode = '22023';
  end if;
  select * into submission_row from public.challenge_submissions where id = p_submission_id for update;
  if not found or submission_row.review_status <> 'pending' then raise exception 'pending submission not found' using errcode = 'P0002'; end if;
  select * into challenge_row from public.challenges where id = submission_row.challenge_id for update;
  if challenge_row.status <> 'active' then raise exception 'challenge is not active for review' using errcode = '22023'; end if;
  update public.challenge_submissions
     set review_status = p_status,
         score = case when p_status = 'approved' then p_score else 0 end,
         reviewed_by = auth.uid(), reviewed_at = now(),
         review_note = nullif(left(btrim(coalesce(p_note, '')), 500), '')
   where id = p_submission_id;
  if p_status = 'approved' then
    insert into public.challenge_results (
      challenge_id, team_id, score, activity_score, submission_score, updated_at
    ) values (
      submission_row.challenge_id, submission_row.team_id, p_score, 0, p_score, now()
    )
    on conflict (challenge_id, team_id) do update
      set submission_score = challenge_results.submission_score + excluded.submission_score,
          score = challenge_results.activity_score + challenge_results.submission_score + excluded.submission_score,
          updated_at = now();
    perform public.rkc_refresh_challenge_score(submission_row.challenge_id, submission_row.team_id);
  end if;
end $$;

-- Recompute every team immediately before rankings and rewards are finalized.
create or replace function public.rkc_finalize_challenge(p_challenge_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  challenge_row public.challenges%rowtype;
  target record;
begin
  if not public.is_admin() then raise exception 'admin only' using errcode = '42501'; end if;
  select * into challenge_row from public.challenges where id = p_challenge_id for update;
  if not found or challenge_row.status <> 'active' or now() < challenge_row.ends_at then raise exception 'challenge has not finished' using errcode = '22023'; end if;
  if exists (select 1 from public.challenge_submissions where challenge_id = p_challenge_id and review_status = 'pending') then
    raise exception 'review all submissions before finalizing' using errcode = '22023';
  end if;
  for target in select id from public.challenge_teams where challenge_id = p_challenge_id loop
    perform public.rkc_refresh_challenge_score(p_challenge_id, target.id);
  end loop;
  if exists (
    select 1 from public.challenge_results r
     where r.challenge_id = p_challenge_id and r.score > 0
       and (select count(*) from public.challenge_team_members m
             where m.team_id = r.team_id and m.membership_status = 'accepted') < challenge_row.min_team_size
  ) then raise exception 'a scored team no longer meets the minimum size' using errcode = '22023'; end if;
  update public.challenge_results r
     set final_rank = ranked.rank,
         finalized_at = now(),
         updated_at = now()
    from (
      select team_id, rank() over (order by score desc) as rank
        from public.challenge_results where challenge_id = p_challenge_id
    ) ranked
   where r.challenge_id = p_challenge_id and r.team_id = ranked.team_id;
  insert into public.challenge_point_awards (
    challenge_id, team_id, student_id, final_rank, points
  )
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
   where r.challenge_id = p_challenge_id and r.score > 0 and r.final_rank between 1 and 3
     and case r.final_rank
           when 1 then challenge_row.first_place_points
           when 2 then challenge_row.second_place_points
           when 3 then challenge_row.third_place_points
         end > 0
  on conflict (challenge_id, student_id) do nothing;
  if challenge_row.completion_bonus_xp > 0 then
    insert into public.xp_events (user_id, challenge_id, source_type, source_id, xp_delta, note, awarded_by)
    select m.user_id, challenge_row.id, 'challenge_completion', challenge_row.id,
           challenge_row.completion_bonus_xp, 'Challenge completion bonus', auth.uid()
      from public.challenge_results r
      join public.challenge_team_members m on m.team_id = r.team_id and m.challenge_id = r.challenge_id
     where r.challenge_id = p_challenge_id and r.score > 0 and m.membership_status = 'accepted'
    on conflict (user_id, source_type, source_id) do nothing;
  end if;
  insert into public.user_badges (user_id, badge_key, challenge_id, source_id, awarded_by)
  select distinct m.user_id, 'first_finish', challenge_row.id, challenge_row.id, auth.uid()
    from public.challenge_results r
    join public.challenge_team_members m on m.team_id = r.team_id and m.challenge_id = r.challenge_id
   where r.challenge_id = p_challenge_id and r.score > 0 and m.membership_status = 'accepted'
  on conflict (user_id, badge_key) do nothing;
  insert into public.user_badges (user_id, badge_key, challenge_id, source_id, awarded_by)
  select distinct m.user_id, 'racing_champion', challenge_row.id, challenge_row.id, auth.uid()
    from public.challenge_results r
    join public.challenge_team_members m on m.team_id = r.team_id and m.challenge_id = r.challenge_id
   where r.challenge_id = p_challenge_id and r.final_rank = 1 and r.score > 0 and m.membership_status = 'accepted'
  on conflict (user_id, badge_key) do nothing;
  if challenge_row.format = 'squad' then
    insert into public.user_badges (user_id, badge_key, challenge_id, source_id, awarded_by)
    select distinct m.user_id, 'squad_builder', challenge_row.id, challenge_row.id, auth.uid()
      from public.challenge_results r
      join public.challenge_team_members m on m.team_id = r.team_id and m.challenge_id = r.challenge_id
     where r.challenge_id = p_challenge_id and r.score > 0 and m.membership_status = 'accepted'
    on conflict (user_id, badge_key) do nothing;
  end if;
  update public.challenges set status = 'completed', updated_at = now() where id = p_challenge_id;
end $$;

-- These functions are called by triggers or trusted admin RPCs only.
revoke all on function public.rkc_refresh_challenge_score(uuid, uuid) from public, anon, authenticated;
revoke all on function public.rkc_refresh_challenge_scores_for_user(uuid) from public, anon, authenticated;
revoke all on function public.rkc_daily_activity_challenge_scores() from public, anon, authenticated;
revoke all on function public.rkc_student_account_challenge_scores() from public, anon, authenticated;
revoke all on function public.rkc_team_member_challenge_scores() from public, anon, authenticated;
revoke all on function public.rkc_challenge_started_scores() from public, anon, authenticated;
revoke all on function public.rkc_review_challenge_submission(uuid, text, integer, text) from public, anon;
revoke all on function public.rkc_finalize_challenge(uuid) from public, anon;
grant execute on function public.rkc_review_challenge_submission(uuid, text, integer, text) to authenticated;
grant execute on function public.rkc_finalize_challenge(uuid) to authenticated;

-- Initialize score breakdowns for any challenge that was already running.
do $$
declare target record;
begin
  for target in
    select t.challenge_id, t.id as team_id
      from public.challenge_teams t
      join public.challenges c on c.id = t.challenge_id
     where c.status = 'active'
  loop
    perform public.rkc_refresh_challenge_score(target.challenge_id, target.team_id);
  end loop;
end $$;

