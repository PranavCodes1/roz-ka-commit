-- Let admins permanently delete challenges and their dependent competition data.
-- Tombstones stop a deleted daily/weekly platform challenge from being reseeded.
create table if not exists public.challenge_deletion_tombstones (
  challenge_id uuid primary key,
  recurrence_key text unique,
  challenge_title text not null,
  deleted_by uuid references auth.users (id) on delete set null,
  deleted_at timestamptz not null default now()
);

alter table public.challenge_deletion_tombstones enable row level security;
revoke all on public.challenge_deletion_tombstones from public, anon, authenticated;

create or replace function public.rkc_skip_deleted_recurring_challenge()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if new.recurrence_key is not null and exists (
    select 1 from public.challenge_deletion_tombstones t
     where t.recurrence_key = new.recurrence_key
  ) then
    return null;
  end if;
  return new;
end $$;

drop trigger if exists challenge_skip_deleted_recurrence on public.challenges;
create trigger challenge_skip_deleted_recurrence
  before insert on public.challenges
  for each row execute function public.rkc_skip_deleted_recurring_challenge();

create or replace function public.rkc_admin_delete_challenge(p_challenge_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  challenge_row public.challenges%rowtype;
begin
  if not public.is_admin() then
    raise exception 'admin only' using errcode = '42501';
  end if;

  select * into challenge_row
    from public.challenges
   where id = p_challenge_id
   for update;
  if not found then
    raise exception 'challenge not found' using errcode = 'P0002';
  end if;

  insert into public.challenge_deletion_tombstones (
    challenge_id, recurrence_key, challenge_title, deleted_by
  ) values (
    challenge_row.id, challenge_row.recurrence_key, challenge_row.title, auth.uid()
  ) on conflict do nothing;

  -- Remove rewards and badges with the challenge so totals reflect deletion.
  delete from public.xp_events where challenge_id = p_challenge_id;
  delete from public.user_badges where challenge_id = p_challenge_id;
  -- Teams, submissions, results and challenge_point_awards cascade from challenges.
  delete from public.challenges where id = p_challenge_id;
end $$;

revoke all on function public.rkc_skip_deleted_recurring_challenge() from public, anon, authenticated;
revoke all on function public.rkc_admin_delete_challenge(uuid) from public, anon;
grant execute on function public.rkc_admin_delete_challenge(uuid) to authenticated;
