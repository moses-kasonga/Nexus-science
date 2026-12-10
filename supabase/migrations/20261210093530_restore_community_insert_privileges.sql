-- Restore the narrowly scoped INSERT privileges required by the Community Phase 1 UI.
-- Existing RLS policies remain the authorization boundary:
--   community_groups_create_self
--   community_messages_insert_member
-- No anonymous write privileges are granted.

grant insert (name, description, visibility, subject, education_level, course_id, owner_id, created_by)
  on public.community_groups to authenticated;

grant insert (group_id, session_id, user_id, type, content)
  on public.community_messages to authenticated;
