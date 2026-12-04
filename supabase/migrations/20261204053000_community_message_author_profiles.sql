-- Expose only the display fields needed by members of the same community group.
-- Profiles remain private to their owner/admin/authorized academic readers.

create or replace function public.get_community_message_authors(
  p_group_id uuid,
  p_user_ids uuid[]
)
returns table (
  user_id uuid,
  first_name text,
  last_name text,
  avatar_url text
)
language sql
stable
security definer
set search_path = ''
as $function$
  select p.id, p.first_name, p.last_name, p.avatar_url
  from public.profiles p
  join public.community_members cm
    on cm.user_id = p.id
   and cm.group_id = p_group_id
   and cm.status = 'active'
  where auth.uid() is not null
    and private.is_community_member(p_group_id)
    and p.id = any(coalesce(p_user_ids, array[]::uuid[]))
  limit 100;
$function$;

revoke all on function public.get_community_message_authors(uuid, uuid[]) from public, anon;
grant execute on function public.get_community_message_authors(uuid, uuid[]) to authenticated;
