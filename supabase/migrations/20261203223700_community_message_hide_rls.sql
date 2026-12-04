-- Enforce per-user message hiding at the database read boundary.
drop policy community_messages_read_group_members on public.community_messages;

create policy community_messages_read_group_members
on public.community_messages
for select to authenticated
using (
  publication_status = 'published'
  and (
    private.is_community_member(group_id)
    or (select public.current_user_is_admin())
  )
  and not exists (
    select 1
    from public.community_message_user_hides h
    where h.message_id = community_messages.id
      and h.user_id = (select auth.uid())
  )
);