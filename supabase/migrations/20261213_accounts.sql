-- RKC contributor accounts and approval foundation.
-- Additive migration: existing public leaderboard tables and their data remain unchanged.
-- Apply after supabase/schema.sql.

create table if not exists public.contributor_profiles (
  user_id uuid primary key references auth.users (id) on delete cascade,
  display_name text not null check (char_length(btrim(display_name)) between 1 and 100),
  github_username text check (
    github_username is null or github_username ~ '^[A-Za-z0-9-]{1,39}$'
  ),
  approval_status text not null default 'pending'
    check (approval_status in ('pending', 'approved', 'rejected', 'suspended')),
  review_note text check (char_length(review_note) <= 500),
  reviewed_by uuid references auth.users (id) on delete set null,
  reviewed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create unique index if not exists contributor_profiles_github_username_lower_key
  on public.contributor_profiles (lower(github_username))
  where github_username is not null;

create index if not exists contributor_profiles_approval_status_idx
  on public.contributor_profiles (approval_status, created_at);

-- New Auth users receive a pending profile automatically. User metadata is user supplied,
-- so it only seeds editable display fields and never grants approval or a role.
create or replace function public.rkc_create_contributor_profile()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  requested_name text;
  requested_github text;
begin
  requested_name := nullif(btrim(new.raw_user_meta_data ->> 'display_name'), '');
  requested_github := nullif(btrim(new.raw_user_meta_data ->> 'github_username'), '');

  insert into public.contributor_profiles (user_id, display_name, github_username)
  values (
    new.id,
    left(coalesce(requested_name, nullif(split_part(coalesce(new.email, 'Contributor'), '@', 1), ''), 'Contributor'), 100),
    case when requested_github ~ '^[A-Za-z0-9-]{1,39}$' then requested_github else null end
  )
  on conflict (user_id) do nothing;
  return new;
end $$;

drop trigger if exists rkc_auth_user_profile on auth.users;
create trigger rkc_auth_user_profile
  after insert on auth.users
  for each row execute function public.rkc_create_contributor_profile();

-- If Auth users already existed before this migration, queue non-admin accounts for review too.
-- Duplicate or malformed user-supplied GitHub handles are left unset for manual correction.
with candidates as (
  select u.id,
         left(coalesce(nullif(btrim(u.raw_user_meta_data ->> 'display_name'), ''),
                       nullif(split_part(coalesce(u.email, ''), '@', 1), ''), 'Contributor'), 100) as display_name,
         case when u.raw_user_meta_data ->> 'github_username' ~ '^[A-Za-z0-9-]{1,39}$'
              then btrim(u.raw_user_meta_data ->> 'github_username') end as github_username
    from auth.users u
   where not exists (select 1 from public.admins a where a.user_id = u.id)
), ranked as (
  select id, display_name, github_username,
         row_number() over (partition by lower(github_username) order by id) as handle_order
    from candidates
)
insert into public.contributor_profiles (user_id, display_name, github_username)
select id, display_name, case when github_username is not null and handle_order = 1 then github_username end
  from ranked
on conflict (user_id) do nothing;

create or replace function public.rkc_is_approved_contributor()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.contributor_profiles
     where user_id = auth.uid() and approval_status = 'approved'
  )
$$;

-- Approval transitions are admin-only and recorded with reviewer and timestamp.
create or replace function public.rkc_review_contributor(
  p_user_id uuid,
  p_status text,
  p_note text default null
)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.is_admin() then
    raise exception 'admin only' using errcode = '42501';
  end if;
  if p_status not in ('approved', 'rejected', 'suspended') then
    raise exception 'invalid review status' using errcode = '22023';
  end if;
  update public.contributor_profiles
     set approval_status = p_status,
         review_note = nullif(left(btrim(coalesce(p_note, '')), 500), ''),
         reviewed_by = auth.uid(),
         reviewed_at = now(),
         updated_at = now()
   where user_id = p_user_id;
  if not found then
    raise exception 'contributor profile not found' using errcode = 'P0002';
  end if;
end $$;

-- Links an approved account to a pre-existing public leaderboard contributor.
-- No user can create or alter this association through the API.
create table if not exists public.student_accounts (
  student_id bigint primary key references public.students (id) on delete cascade,
  user_id uuid not null unique references public.contributor_profiles (user_id) on delete cascade,
  linked_by uuid references auth.users (id) on delete set null,
  linked_at timestamptz not null default now()
);

create or replace function public.rkc_admin_link_student(p_user_id uuid, p_student_id bigint)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  profile_github text;
  student_github text;
begin
  if not public.is_admin() then raise exception 'admin only' using errcode = '42501'; end if;
  select github_username into profile_github from public.contributor_profiles
   where user_id = p_user_id and approval_status = 'approved';
  if not found then raise exception 'approved contributor profile not found' using errcode = 'P0002'; end if;
  select github_username into student_github from public.students where id = p_student_id;
  if not found then raise exception 'public contributor not found' using errcode = 'P0002'; end if;
  if profile_github is null or lower(profile_github) <> lower(student_github) then
    raise exception 'GitHub usernames must match before linking' using errcode = '23514';
  end if;
  insert into public.student_accounts (student_id, user_id, linked_by)
  values (p_student_id, p_user_id, auth.uid());
end $$;

create or replace function public.rkc_admin_approve_and_link(p_user_id uuid, p_student_id bigint)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  profile_github text;
  student_github text;
begin
  if not public.is_admin() then raise exception 'admin only' using errcode = '42501'; end if;
  select github_username into profile_github from public.contributor_profiles where user_id = p_user_id;
  if not found then raise exception 'contributor profile not found' using errcode = 'P0002'; end if;
  select github_username into student_github from public.students where id = p_student_id;
  if not found then raise exception 'public contributor not found' using errcode = 'P0002'; end if;
  if profile_github is null or lower(profile_github) <> lower(student_github) then
    raise exception 'GitHub usernames must match before linking' using errcode = '23514';
  end if;
  update public.contributor_profiles
     set approval_status = 'approved', review_note = null, reviewed_by = auth.uid(), reviewed_at = now(), updated_at = now()
   where user_id = p_user_id;
  insert into public.student_accounts (student_id, user_id, linked_by)
  values (p_student_id, p_user_id, auth.uid());
end $$;

create or replace function public.rkc_admin_unlink_student(p_user_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.is_admin() then raise exception 'admin only' using errcode = '42501'; end if;
  delete from public.student_accounts where user_id = p_user_id;
end $$;

alter table public.contributor_profiles enable row level security;
alter table public.student_accounts enable row level security;

revoke all on public.contributor_profiles, public.student_accounts from anon, authenticated;
grant select on public.contributor_profiles to authenticated;
grant update (display_name, github_username) on public.contributor_profiles to authenticated;
grant select (student_id, user_id, linked_at) on public.student_accounts to authenticated;

drop policy if exists "contributor profiles: own or admin read" on public.contributor_profiles;
create policy "contributor profiles: own or admin read" on public.contributor_profiles
  for select to authenticated
  using (user_id = auth.uid() or public.is_admin());

drop policy if exists "contributor profiles: own editable fields" on public.contributor_profiles;
create policy "contributor profiles: own editable fields" on public.contributor_profiles
  for update to authenticated
  using (user_id = auth.uid() and approval_status = 'pending')
  with check (user_id = auth.uid() and approval_status = 'pending');

drop policy if exists "contributor profiles: admin update" on public.contributor_profiles;
create policy "contributor profiles: admin update" on public.contributor_profiles
  for update to authenticated
  using (public.is_admin())
  with check (public.is_admin());

drop policy if exists "student accounts: own or admin read" on public.student_accounts;
create policy "student accounts: own or admin read" on public.student_accounts
  for select to authenticated
  using (user_id = auth.uid() or public.is_admin());

revoke all on function public.rkc_create_contributor_profile() from public, anon, authenticated;
revoke all on function public.rkc_review_contributor(uuid, text, text) from public, anon;
grant execute on function public.rkc_review_contributor(uuid, text, text) to authenticated;
revoke all on function public.rkc_is_approved_contributor() from public, anon;
grant execute on function public.rkc_is_approved_contributor() to authenticated;
revoke all on function public.rkc_admin_link_student(uuid, bigint) from public, anon;
revoke all on function public.rkc_admin_approve_and_link(uuid, bigint) from public, anon;
revoke all on function public.rkc_admin_unlink_student(uuid) from public, anon;
grant execute on function public.rkc_admin_link_student(uuid, bigint) to authenticated;
grant execute on function public.rkc_admin_approve_and_link(uuid, bigint) to authenticated;
grant execute on function public.rkc_admin_unlink_student(uuid) to authenticated;

grant usage on schema public to service_role;
grant select, insert, update, delete on public.contributor_profiles, public.student_accounts to service_role;
grant execute on function public.rkc_is_approved_contributor(), public.rkc_review_contributor(uuid, text, text),
  public.rkc_admin_link_student(uuid, bigint), public.rkc_admin_approve_and_link(uuid, bigint),
  public.rkc_admin_unlink_student(uuid) to service_role;

