-- Prevent clients from forging system or attachment messages through the direct insert path.
drop policy community_messages_insert_member on public.community_messages;
create policy community_messages_insert_member on public.community_messages
for insert to authenticated
with check (
  publication_status = 'published'
  and type in ('text','question','answer')
  and user_id = (select auth.uid())
  and private.is_community_member(group_id)
  and (session_id is null or private.is_active_live_participant(session_id, group_id))
);
alter table public.community_messages replica identity full;
