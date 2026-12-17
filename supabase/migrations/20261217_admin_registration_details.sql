-- Allow authenticated administrators to review signup details without exposing
-- Auth emails through the contributor profile table or public API.
create or replace function public.rkc_admin_list_contributor_requests()
returns table (
  user_id uuid,
  email text,
  display_name text,
  github_username text,
  approval_status text,
  created_at timestamptz,
  review_note text
)
language sql
stable
security definer
set search_path = public, auth
as $$
  select cp.user_id,
         u.email::text,
         cp.display_name,
         cp.github_username,
         cp.approval_status,
         cp.created_at,
         cp.review_note
    from public.contributor_profiles cp
    join auth.users u on u.id = cp.user_id
   where public.is_admin()
   order by cp.created_at desc
$$;

revoke all on function public.rkc_admin_list_contributor_requests() from public, anon;
grant execute on function public.rkc_admin_list_contributor_requests() to authenticated;
