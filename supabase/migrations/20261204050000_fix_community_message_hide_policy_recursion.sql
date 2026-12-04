-- Fix RLS recursion when a member hides a message for themselves.
-- The message SELECT policy checks community_message_user_hides, so the
-- hide INSERT policy must not query community_messages under its RLS policy.
-- This narrow SECURITY DEFINER predicate performs the membership check while
-- keeping the inserted user_id bound to auth.uid().

create or replace function private.can_hide_community_message(p_message_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $function$
  select
    auth.uid() is not null
    and exists (
      select 1
      from public.community_messages m
      where m.id = p_message_id
        and m.session_id is null
        and m.publication_status = 'published'
        and private.is_community_member(m.group_id)
    );
$function$;

revoke all on function private.can_hide_community_message(uuid) from public, anon;
grant execute on function private.can_hide_community_message(uuid) to authenticated;

drop policy if exists community_message_user_hides_insert_self
on public.community_message_user_hides;

create policy community_message_user_hides_insert_self
on public.community_message_user_hides
for insert to authenticated
with check (
  user_id = (select auth.uid())
  and (select private.can_hide_community_message(message_id))
);
