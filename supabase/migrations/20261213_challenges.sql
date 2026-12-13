-- Additive RKC challenge, team, result, XP and badge schema.
-- Apply after 20261213_accounts.sql. Personal daily_activity, points, streaks and
-- the existing public leaderboard are deliberately not modified by this migration.

create table if not exists public.challenges (
  id uuid primary key default gen_random_uuid(),
  title text not null check (char_length(btrim(title)) between 3 and 120),
  description text not null check (char_length(btrim(description)) between 10 and 5000),
  format text not null check (format in ('solo', 'duo', 'squad')),
  visibility text not null default 'public' check (visibility in ('public', 'invite_only')),
  origin text not null default 'user' check (origin in ('user', 'platform')),
  created_by uuid references public.contributor_profiles (user_id) on delete cascade,
  status text not null default 'pending_review'
    check (status in ('pending_review', 'open', 'active', 'completed', 'rejected', 'cancelled')),
  starts_at timestamptz not null,
  ends_at timestamptz not null,
  min_team_size smallint not null,
  max_team_size smallint not null,
  completion_bonus_xp integer not null default 0 check (completion_bonus_xp between 0 and 5000),
  reviewed_by uuid references auth.users (id) on delete set null,
  reviewed_at timestamptz,
  review_note text check (char_length(review_note) <= 500),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (ends_at > starts_at),
  check (min_team_size > 0 and max_team_size >= min_team_size and max_team_size <= 10),
  check (
    (format = 'solo' and min_team_size = 1 and max_team_size = 1) or
    (format = 'duo' and min_team_size = 2 and max_team_size = 2) or
    (format = 'squad' and min_team_size >= 2)
  ),
  check ((origin = 'user' and created_by is not null) or (origin = 'platform' and created_by is null))
);

create index if not exists challenges_public_listing_idx
  on public.challenges (status, starts_at) where visibility = 'public';
create index if not exists challenges_creator_idx on public.challenges (created_by, created_at desc);

create table if not exists public.challenge_teams (
  id uuid primary key default gen_random_uuid(),
  challenge_id uuid not null references public.challenges (id) on delete cascade,
  name text not null check (char_length(btrim(name)) between 1 and 80),
  captain_user_id uuid not null references public.contributor_profiles (user_id) on delete cascade,
  created_at timestamptz not null default now(),
  unique (id, challenge_id)
);
create index if not exists challenge_teams_challenge_idx on public.challenge_teams (challenge_id, created_at);

create table if not exists public.challenge_team_members (
  id uuid primary key default gen_random_uuid(),
  challenge_id uuid not null,
  team_id uuid not null,
  user_id uuid not null references public.contributor_profiles (user_id) on delete cascade,
  member_role text not null default 'member' check (member_role in ('captain', 'member')),
  membership_status text not null default 'invited'
    check (membership_status in ('invited', 'accepted', 'declined', 'left')),
  invited_by uuid references public.contributor_profiles (user_id) on delete set null,
  invited_at timestamptz not null default now(),
  responded_at timestamptz,
  unique (challenge_id, user_id),
  constraint challenge_team_members_team_fk foreign key (team_id, challenge_id)
    references public.challenge_teams (id, challenge_id) on delete cascade
);
create index if not exists challenge_team_members_user_idx
  on public.challenge_team_members (user_id, membership_status, invited_at desc);
create index if not exists challenge_team_members_team_idx
  on public.challenge_team_members (team_id, membership_status);

create table if not exists public.challenge_submissions (
  id uuid primary key default gen_random_uuid(),
  challenge_id uuid not null,
  team_id uuid not null,
  submitted_by uuid references public.contributor_profiles (user_id) on delete set null,
  title text not null check (char_length(btrim(title)) between 3 and 120),
  details text not null check (char_length(btrim(details)) between 10 and 5000),
  evidence_url text check (evidence_url is null or evidence_url ~ '^https?://[^[:space:]]+$'),
  review_status text not null default 'pending' check (review_status in ('pending', 'approved', 'rejected')),
  score integer not null default 0 check (score between 0 and 10000),
  reviewed_by uuid references auth.users (id) on delete set null,
  reviewed_at timestamptz,
  review_note text check (char_length(review_note) <= 500),
  created_at timestamptz not null default now(),
  constraint challenge_submissions_team_fk foreign key (team_id, challenge_id)
    references public.challenge_teams (id, challenge_id) on delete cascade
);
create index if not exists challenge_submissions_review_idx
  on public.challenge_submissions (review_status, created_at);
create index if not exists challenge_submissions_team_idx
  on public.challenge_submissions (challenge_id, team_id, created_at);

create table if not exists public.challenge_results (
  challenge_id uuid not null references public.challenges (id) on delete cascade,
  team_id uuid not null,
  score integer not null default 0 check (score >= 0),
  final_rank integer check (final_rank is null or final_rank > 0),
  finalized_at timestamptz,
  updated_at timestamptz not null default now(),
  primary key (challenge_id, team_id),
  constraint challenge_results_team_fk foreign key (team_id, challenge_id)
    references public.challenge_teams (id, challenge_id) on delete cascade
);
create index if not exists challenge_results_live_idx
  on public.challenge_results (challenge_id, score desc, team_id);

create table if not exists public.xp_events (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.contributor_profiles (user_id) on delete cascade,
  challenge_id uuid references public.challenges (id) on delete set null,
  source_type text not null check (source_type in ('challenge_submission', 'challenge_completion', 'admin_adjustment')),
  source_id uuid not null,
  xp_delta integer not null check (xp_delta between -5000 and 5000 and xp_delta <> 0),
  note text check (char_length(note) <= 300),
  awarded_by uuid references auth.users (id) on delete set null,
  created_at timestamptz not null default now(),
  unique (user_id, source_type, source_id)
);
create index if not exists xp_events_user_idx on public.xp_events (user_id, created_at desc);

create table if not exists public.badge_catalog (
  badge_key text primary key check (badge_key ~ '^[a-z0-9_]{2,48}$'),
  name text not null check (char_length(btrim(name)) between 2 and 80),
  description text not null check (char_length(btrim(description)) between 5 and 500),
  icon text not null default '🏅' check (char_length(icon) <= 12),
  is_active boolean not null default true,
  created_at timestamptz not null default now()
);

insert into public.badge_catalog (badge_key, name, description, icon) values
  ('first_finish', 'First Finish', 'Completed your first RKC challenge.', '🏁'),
  ('racing_champion', 'Racing Champion', 'Finished a challenge in first place.', '🏆'),
  ('squad_builder', 'Squad Builder', 'Completed a Squad challenge with your team.', '🤝')
on conflict (badge_key) do nothing;

create table if not exists public.user_badges (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.contributor_profiles (user_id) on delete cascade,
  badge_key text not null references public.badge_catalog (badge_key) on delete restrict,
  challenge_id uuid references public.challenges (id) on delete set null,
  source_id uuid,
  awarded_at timestamptz not null default now(),
  awarded_by uuid references auth.users (id) on delete set null,
  unique (user_id, badge_key)
);
create index if not exists user_badges_user_idx on public.user_badges (user_id, awarded_at desc);

-- Create a user-authored challenge in moderation queue. A client cannot create platform challenges.
create or replace function public.rkc_create_challenge(
  p_title text,
  p_description text,
  p_format text,
  p_visibility text,
  p_starts_at timestamptz,
  p_ends_at timestamptz,
  p_min_team_size smallint default null,
  p_max_team_size smallint default null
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
  if auth.uid() is null or not public.rkc_is_approved_contributor() then
    raise exception 'approved contributor account required' using errcode = '42501';
  end if;
  if p_format not in ('solo', 'duo', 'squad') then
    raise exception 'invalid challenge format' using errcode = '22023';
  end if;
  if p_visibility not in ('public', 'invite_only') then
    raise exception 'invalid visibility' using errcode = '22023';
  end if;
  if p_format = 'solo' then team_min := 1; team_max := 1;
  elsif p_format = 'duo' then team_min := 2; team_max := 2;
  else team_min := coalesce(p_min_team_size, 2); team_max := coalesce(p_max_team_size, 5);
  end if;
  insert into public.challenges (
    title, description, format, visibility, origin, created_by, status,
    starts_at, ends_at, min_team_size, max_team_size, completion_bonus_xp
  ) values (
    btrim(p_title), btrim(p_description), p_format, p_visibility, 'user', auth.uid(), 'pending_review',
    p_starts_at, p_ends_at, team_min, team_max, 0
  ) returning id into result_id;
  return result_id;
end $$;

create or replace function public.rkc_create_platform_challenge(
  p_title text,
  p_description text,
  p_format text,
  p_visibility text,
  p_starts_at timestamptz,
  p_ends_at timestamptz,
  p_min_team_size smallint default null,
  p_max_team_size smallint default null,
  p_completion_bonus_xp integer default 0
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
  if p_format = 'solo' then team_min := 1; team_max := 1;
  elsif p_format = 'duo' then team_min := 2; team_max := 2;
  else team_min := coalesce(p_min_team_size, 2); team_max := coalesce(p_max_team_size, 5);
  end if;
  insert into public.challenges (
    title, description, format, visibility, origin, created_by, status,
    starts_at, ends_at, min_team_size, max_team_size, completion_bonus_xp
  ) values (
    btrim(p_title), btrim(p_description), p_format, p_visibility, 'platform', null, 'open',
    p_starts_at, p_ends_at, team_min, team_max, coalesce(p_completion_bonus_xp, 0)
  ) returning id into result_id;
  return result_id;
end $$;

-- Admin moderation also controls platform-created challenge status. Platform challenges
-- are provisioned through trusted SQL or a later admin authoring screen, never public signup.
create or replace function public.rkc_review_challenge(
  p_challenge_id uuid,
  p_status text,
  p_note text default null
)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.is_admin() then raise exception 'admin only' using errcode = '42501'; end if;
  if p_status is null or p_status not in ('open', 'rejected', 'cancelled') then
    raise exception 'invalid challenge review status' using errcode = '22023';
  end if;
  update public.challenges
     set status = p_status,
         reviewed_by = auth.uid(), reviewed_at = now(),
         review_note = nullif(left(btrim(coalesce(p_note, '')), 500), ''), updated_at = now()
   where id = p_challenge_id and status = 'pending_review';
  if not found then raise exception 'pending challenge not found' using errcode = 'P0002'; end if;
end $$;

create or replace function public.rkc_start_challenge(p_challenge_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare challenge_row public.challenges%rowtype;
begin
  if not public.is_admin() then raise exception 'admin only' using errcode = '42501'; end if;
  select * into challenge_row from public.challenges where id = p_challenge_id for update;
  if not found or challenge_row.status <> 'open' then raise exception 'open challenge not found' using errcode = '22023'; end if;
  if now() < challenge_row.starts_at or now() > challenge_row.ends_at then
    raise exception 'challenge is outside its scheduled window' using errcode = '22023';
  end if;
  if not exists (
    select 1 from public.challenge_teams t
     where t.challenge_id = p_challenge_id
       and (select count(*) from public.challenge_team_members m
             where m.team_id = t.id and m.membership_status = 'accepted') >= challenge_row.min_team_size
  ) then raise exception 'at least one eligible team is required to start' using errcode = '22023'; end if;
  update public.challenges set status = 'active', updated_at = now() where id = p_challenge_id;
end $$;

create or replace function public.rkc_join_solo_challenge(p_challenge_id uuid)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  challenge_row public.challenges%rowtype;
  member_name text;
  team_id uuid;
begin
  if auth.uid() is null or not public.rkc_is_approved_contributor() then
    raise exception 'approved contributor account required' using errcode = '42501';
  end if;
  select * into challenge_row from public.challenges where id = p_challenge_id for update;
  if not found or challenge_row.format <> 'solo' or challenge_row.status <> 'open'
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

create or replace function public.rkc_invite_solo_challenge(p_challenge_id uuid, p_invited_user uuid)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  challenge_row public.challenges%rowtype;
  invitee_name text;
  team_id uuid;
begin
  if auth.uid() is null or not public.rkc_is_approved_contributor() then
    raise exception 'approved contributor account required' using errcode = '42501';
  end if;
  select * into challenge_row from public.challenges where id = p_challenge_id for update;
  if not found or challenge_row.format <> 'solo' or challenge_row.status <> 'open' or now() > challenge_row.ends_at then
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

create or replace function public.rkc_create_challenge_team(p_challenge_id uuid, p_team_name text)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  challenge_row public.challenges%rowtype;
  team_id uuid;
begin
  if auth.uid() is null or not public.rkc_is_approved_contributor() then
    raise exception 'approved contributor account required' using errcode = '42501';
  end if;
  select * into challenge_row from public.challenges where id = p_challenge_id for update;
  if not found or challenge_row.format not in ('duo', 'squad') or challenge_row.status <> 'open'
     or now() < challenge_row.starts_at or now() > challenge_row.ends_at then
    raise exception 'team challenge is not open for joining' using errcode = '22023';
  end if;
  insert into public.challenge_teams (challenge_id, name, captain_user_id)
  values (p_challenge_id, btrim(p_team_name), auth.uid()) returning id into team_id;
  insert into public.challenge_team_members (challenge_id, team_id, user_id, member_role, membership_status, invited_by, responded_at)
  values (p_challenge_id, team_id, auth.uid(), 'captain', 'accepted', auth.uid(), now());
  return team_id;
end $$;

create or replace function public.rkc_invite_challenge_member(p_team_id uuid, p_invited_user uuid)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  team_row public.challenge_teams%rowtype;
  challenge_row public.challenges%rowtype;
  membership_id uuid;
  active_count integer;
begin
  if auth.uid() is null or not public.rkc_is_approved_contributor() then
    raise exception 'approved contributor account required' using errcode = '42501';
  end if;
  select * into team_row from public.challenge_teams where id = p_team_id for update;
  if not found or team_row.captain_user_id <> auth.uid() then raise exception 'team captain only' using errcode = '42501'; end if;
  select * into challenge_row from public.challenges where id = team_row.challenge_id for update;
  if challenge_row.status not in ('open', 'active') or now() > challenge_row.ends_at then raise exception 'challenge is not open' using errcode = '22023'; end if;
  if p_invited_user = auth.uid() or not exists (
    select 1 from public.contributor_profiles where user_id = p_invited_user and approval_status = 'approved'
  ) then raise exception 'invitee must be another approved contributor' using errcode = '22023'; end if;
  select count(*) into active_count from public.challenge_team_members
   where team_id = p_team_id and membership_status in ('invited', 'accepted');
  if active_count >= challenge_row.max_team_size then raise exception 'team is full' using errcode = '22023'; end if;
  insert into public.challenge_team_members (challenge_id, team_id, user_id, member_role, membership_status, invited_by)
  values (team_row.challenge_id, p_team_id, p_invited_user, 'member', 'invited', auth.uid())
  returning id into membership_id;
  return membership_id;
end $$;

create or replace function public.rkc_respond_challenge_invite(p_membership_id uuid, p_accept boolean)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  membership_row public.challenge_team_members%rowtype;
  challenge_row public.challenges%rowtype;
  active_count integer;
begin
  if auth.uid() is null or not public.rkc_is_approved_contributor() then
    raise exception 'approved contributor account required' using errcode = '42501';
  end if;
  select * into membership_row from public.challenge_team_members where id = p_membership_id for update;
  if not found or membership_row.user_id <> auth.uid() or membership_row.membership_status <> 'invited' then
    raise exception 'invitation not found' using errcode = '42501';
  end if;
  select * into challenge_row from public.challenges where id = membership_row.challenge_id;
  if challenge_row.status not in ('open', 'active') or now() > challenge_row.ends_at then raise exception 'challenge is not open' using errcode = '22023'; end if;
  if p_accept then
    perform 1 from public.challenge_teams where id = membership_row.team_id for update;
    select count(*) into active_count from public.challenge_team_members
     where team_id = membership_row.team_id and membership_status in ('invited', 'accepted');
    if active_count > challenge_row.max_team_size then raise exception 'team is full' using errcode = '22023'; end if;
  end if;
  update public.challenge_team_members
     set membership_status = case when p_accept then 'accepted' else 'declined' end,
         responded_at = now()
   where id = p_membership_id;
end $$;

create or replace function public.rkc_submit_challenge_work(
  p_team_id uuid,
  p_title text,
  p_details text,
  p_evidence_url text default null
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  challenge_row public.challenges%rowtype;
  challenge_id_value uuid;
  submission_id uuid;
begin
  if auth.uid() is null or not public.rkc_is_approved_contributor() then
    raise exception 'approved contributor account required' using errcode = '42501';
  end if;
  if not exists (select 1 from public.challenge_team_members
    where team_id = p_team_id and user_id = auth.uid() and membership_status = 'accepted') then
    raise exception 'accepted team membership required' using errcode = '42501';
  end if;
  select challenge_id into challenge_id_value from public.challenge_teams where id = p_team_id;
  select * into challenge_row from public.challenges where id = challenge_id_value;
  if challenge_row.status <> 'active' or now() < challenge_row.starts_at or now() > challenge_row.ends_at then
    raise exception 'challenge is not accepting submissions' using errcode = '22023';
  end if;
  insert into public.challenge_submissions (challenge_id, team_id, submitted_by, title, details, evidence_url)
  values (challenge_id_value, p_team_id, auth.uid(), btrim(p_title), btrim(p_details), nullif(btrim(p_evidence_url), ''))
  returning id into submission_id;
  return submission_id;
end $$;

-- Admin review is the trusted scoring path. It updates competition results and the
-- separate XP ledger; it never writes daily_activity or the existing public points.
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
    insert into public.challenge_results (challenge_id, team_id, score, updated_at)
    values (submission_row.challenge_id, submission_row.team_id, p_score, now())
    on conflict (challenge_id, team_id) do update
      set score = challenge_results.score + excluded.score,
          updated_at = now();
  end if;
end $$;

create or replace function public.rkc_finalize_challenge(p_challenge_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare challenge_row public.challenges%rowtype;
begin
  if not public.is_admin() then raise exception 'admin only' using errcode = '42501'; end if;
  select * into challenge_row from public.challenges where id = p_challenge_id for update;
  if not found or challenge_row.status <> 'active' or now() < challenge_row.ends_at then raise exception 'challenge has not finished' using errcode = '22023'; end if;
  if exists (select 1 from public.challenge_submissions where challenge_id = p_challenge_id and review_status = 'pending') then
    raise exception 'review all submissions before finalizing' using errcode = '22023';
  end if;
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

-- SECURITY DEFINER membership helpers avoid recursive RLS when team/member policies
-- need to check each other. They return only a boolean for the current Auth user.
create or replace function public.rkc_is_challenge_member(p_challenge_id uuid)
returns boolean
language sql stable security definer
set search_path = public
as $$
  select auth.uid() is not null and exists (
    select 1 from public.challenge_team_members m
     where m.challenge_id = p_challenge_id and m.user_id = auth.uid()
       and m.membership_status in ('invited', 'accepted')
  )
$$;

create or replace function public.rkc_is_accepted_challenge_member(p_challenge_id uuid)
returns boolean
language sql stable security definer
set search_path = public
as $$
  select auth.uid() is not null and exists (
    select 1 from public.challenge_team_members m
     where m.challenge_id = p_challenge_id and m.user_id = auth.uid()
       and m.membership_status = 'accepted'
  )
$$;

create or replace function public.rkc_is_accepted_team_member(p_team_id uuid)
returns boolean
language sql stable security definer
set search_path = public
as $$
  select auth.uid() is not null and exists (
    select 1 from public.challenge_team_members m
     where m.team_id = p_team_id and m.user_id = auth.uid()
       and m.membership_status = 'accepted'
  )
$$;

create or replace function public.rkc_is_team_captain(p_team_id uuid)
returns boolean
language sql stable security definer
set search_path = public
as $$
  select auth.uid() is not null and exists (
    select 1 from public.challenge_teams t
     where t.id = p_team_id and t.captain_user_id = auth.uid()
  )
$$;

-- Return only approved public-facing identity fields to approved participants.
-- This avoids exposing review notes or account metadata through table-wide SELECT.
create or replace function public.rkc_approved_contributors()
returns table (user_id uuid, display_name text, github_username text)
language plpgsql stable security definer
set search_path = public
as $$
begin
  if auth.uid() is null or not public.rkc_is_approved_contributor() then
    raise exception 'approved contributor account required' using errcode = '42501';
  end if;
  return query
    select p.user_id, p.display_name, p.github_username
      from public.contributor_profiles p
     where p.approval_status = 'approved'
     order by p.display_name;
end $$;

create or replace function public.rkc_my_challenge_ids()
returns setof uuid
language sql stable security definer
set search_path = public
as $$
  select c.id from public.challenges c
   where c.created_by = auth.uid() and public.rkc_is_approved_contributor()
$$;

alter table public.challenges enable row level security;
alter table public.challenge_teams enable row level security;
alter table public.challenge_team_members enable row level security;
alter table public.challenge_submissions enable row level security;
alter table public.challenge_results enable row level security;
alter table public.xp_events enable row level security;
alter table public.badge_catalog enable row level security;
alter table public.user_badges enable row level security;

revoke all on public.challenges, public.challenge_teams, public.challenge_team_members,
  public.challenge_submissions, public.challenge_results, public.xp_events,
  public.badge_catalog, public.user_badges from anon, authenticated;
grant select (id, title, description, format, visibility, origin, status, starts_at, ends_at,
  min_team_size, max_team_size, completion_bonus_xp, created_at, updated_at)
  on public.challenges to anon, authenticated;
grant select (id, challenge_id, name, created_at) on public.challenge_teams to anon, authenticated;
grant select on public.challenge_results, public.badge_catalog to anon, authenticated;
grant select (id, challenge_id, team_id, user_id, member_role, membership_status, invited_at, responded_at)
  on public.challenge_team_members to authenticated;
grant select (id, challenge_id, team_id, title, details, evidence_url, review_status, score, created_at)
  on public.challenge_submissions to authenticated;
grant select (id, user_id, challenge_id, source_type, source_id, xp_delta, note, created_at)
  on public.xp_events to authenticated;
grant select (id, user_id, badge_key, challenge_id, source_id, awarded_at)
  on public.user_badges to authenticated;

drop policy if exists "challenges: public or owner or admin read" on public.challenges;
create policy "challenges: public or owner or admin read" on public.challenges for select to anon, authenticated
  using ((visibility = 'public' and status in ('open', 'active', 'completed'))
      or created_by = auth.uid() or public.rkc_is_challenge_member(id) or public.is_admin());

drop policy if exists "challenge teams: public or participant read" on public.challenge_teams;
create policy "challenge teams: public or participant read" on public.challenge_teams for select to anon, authenticated
  using (
    exists (select 1 from public.challenges c where c.id = challenge_id and c.visibility = 'public' and c.status in ('open', 'active', 'completed'))
    or captain_user_id = auth.uid()
    or public.rkc_is_challenge_member(challenge_id)
    or public.is_admin()
  );

drop policy if exists "challenge members: own or team creator or admin read" on public.challenge_team_members;
create policy "challenge members: own or team creator or admin read" on public.challenge_team_members for select to authenticated
  using (user_id = auth.uid()
      or public.rkc_is_team_captain(team_id)
      or public.is_admin());

drop policy if exists "challenge submissions: submitter or admin read" on public.challenge_submissions;
create policy "challenge submissions: submitter or admin read" on public.challenge_submissions for select to authenticated
  using (submitted_by = auth.uid()
      or public.rkc_is_accepted_team_member(team_id)
      or public.is_admin());

drop policy if exists "challenge results: public or participant read" on public.challenge_results;
create policy "challenge results: public or participant read" on public.challenge_results for select to anon, authenticated
  using (
    exists (select 1 from public.challenges c where c.id = challenge_id and c.visibility = 'public' and c.status in ('open', 'active', 'completed'))
    or public.rkc_is_challenge_member(challenge_id)
    or public.is_admin()
  );

drop policy if exists "xp events: own or admin read" on public.xp_events;
create policy "xp events: own or admin read" on public.xp_events for select to authenticated
  using (user_id = auth.uid() or public.is_admin());

drop policy if exists "badge catalog: public read" on public.badge_catalog;
create policy "badge catalog: public read" on public.badge_catalog for select to anon, authenticated using (is_active or public.is_admin());

drop policy if exists "user badges: own or admin read" on public.user_badges;
create policy "user badges: own or admin read" on public.user_badges for select to authenticated
  using (user_id = auth.uid() or public.is_admin());

revoke all on function public.rkc_create_challenge(text, text, text, text, timestamptz, timestamptz, smallint, smallint) from public, anon;
revoke all on function public.rkc_create_platform_challenge(text, text, text, text, timestamptz, timestamptz, smallint, smallint, integer) from public, anon;
revoke all on function public.rkc_review_challenge(uuid, text, text) from public, anon;
revoke all on function public.rkc_start_challenge(uuid) from public, anon;
revoke all on function public.rkc_join_solo_challenge(uuid) from public, anon;
revoke all on function public.rkc_invite_solo_challenge(uuid, uuid) from public, anon;
revoke all on function public.rkc_create_challenge_team(uuid, text) from public, anon;
revoke all on function public.rkc_invite_challenge_member(uuid, uuid) from public, anon;
revoke all on function public.rkc_respond_challenge_invite(uuid, boolean) from public, anon;
revoke all on function public.rkc_submit_challenge_work(uuid, text, text, text) from public, anon;
revoke all on function public.rkc_review_challenge_submission(uuid, text, integer, text) from public, anon;
revoke all on function public.rkc_finalize_challenge(uuid) from public, anon;
grant execute on function public.rkc_create_challenge(text, text, text, text, timestamptz, timestamptz, smallint, smallint) to authenticated;
grant execute on function public.rkc_create_platform_challenge(text, text, text, text, timestamptz, timestamptz, smallint, smallint, integer) to authenticated;
grant execute on function public.rkc_review_challenge(uuid, text, text) to authenticated;
grant execute on function public.rkc_start_challenge(uuid) to authenticated;
grant execute on function public.rkc_join_solo_challenge(uuid) to authenticated;
grant execute on function public.rkc_invite_solo_challenge(uuid, uuid) to authenticated;
grant execute on function public.rkc_create_challenge_team(uuid, text) to authenticated;
grant execute on function public.rkc_invite_challenge_member(uuid, uuid) to authenticated;
grant execute on function public.rkc_respond_challenge_invite(uuid, boolean) to authenticated;
grant execute on function public.rkc_submit_challenge_work(uuid, text, text, text) to authenticated;
grant execute on function public.rkc_review_challenge_submission(uuid, text, integer, text) to authenticated;
grant execute on function public.rkc_finalize_challenge(uuid) to authenticated;
revoke all on function public.rkc_is_challenge_member(uuid) from public;
revoke all on function public.rkc_is_accepted_challenge_member(uuid) from public;
revoke all on function public.rkc_is_accepted_team_member(uuid) from public, anon;
revoke all on function public.rkc_is_team_captain(uuid) from public, anon;
revoke all on function public.rkc_approved_contributors() from public, anon;
revoke all on function public.rkc_my_challenge_ids() from public, anon;
grant execute on function public.rkc_is_challenge_member(uuid) to anon, authenticated;
grant execute on function public.rkc_is_accepted_challenge_member(uuid) to authenticated;
grant execute on function public.rkc_is_accepted_team_member(uuid) to authenticated;
grant execute on function public.rkc_is_team_captain(uuid) to authenticated;
grant execute on function public.rkc_approved_contributors() to authenticated;
grant execute on function public.rkc_my_challenge_ids() to authenticated;

grant usage on schema public to service_role;
grant select, insert, update, delete on public.challenges, public.challenge_teams,
  public.challenge_team_members, public.challenge_submissions, public.challenge_results,
  public.xp_events, public.badge_catalog, public.user_badges to service_role;

