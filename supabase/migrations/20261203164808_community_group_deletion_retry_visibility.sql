drop policy community_groups_read_visible on public.community_groups;
create policy community_groups_read_visible on public.community_groups
for select to anon,authenticated
using (
 (deletion_state='active' and (visibility='public' or private.is_community_member(id) or (select public.current_user_is_admin())))
 or (deletion_state='deleting' and (deletion_requested_by=(select auth.uid()) or (select public.current_user_is_admin())))
);
