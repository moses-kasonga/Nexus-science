-- A community group may link only to an active course the creator can access.
drop policy community_groups_create_self on public.community_groups;
create policy community_groups_create_self on public.community_groups
for insert to authenticated
with check (
  owner_id=(select auth.uid())
  and created_by=(select auth.uid())
  and (
    course_id is null
    or exists(select 1 from public.courses c where c.id=course_id
      and c.archived_at is null and public.has_course_access(c.id))
  )
);

drop policy community_groups_update_owner on public.community_groups;
create policy community_groups_update_owner on public.community_groups
for update to authenticated
using (owner_id=(select auth.uid()) or (select public.current_user_is_admin()))
with check (
  (owner_id=(select auth.uid()) or (select public.current_user_is_admin()))
  and (
    course_id is null
    or exists(select 1 from public.courses c where c.id=course_id
      and c.archived_at is null and public.has_course_access(c.id))
  )
);
