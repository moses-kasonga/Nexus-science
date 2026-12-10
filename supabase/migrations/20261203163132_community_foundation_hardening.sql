-- Keep the membership helper out of the exposed public RPC schema.
alter table public.community_groups alter column created_by drop not null;

create or replace function private.is_community_member(p_group_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $function$
  select exists (
    select 1 from public.community_members cm
    where cm.group_id = p_group_id and cm.user_id = auth.uid() and cm.status = 'active'
  );
$function$;
revoke all on function private.is_community_member(uuid) from public, anon;
grant usage on schema private to authenticated;
grant execute on function private.is_community_member(uuid) to authenticated;

drop policy community_groups_read_visible on public.community_groups;
create policy community_groups_read_visible on public.community_groups
for select to anon, authenticated
using (visibility = 'public' or private.is_community_member(id) or (select public.current_user_is_admin()));

drop policy community_members_read_self_or_group on public.community_members;
create policy community_members_read_self_or_group on public.community_members
for select to authenticated
using (user_id = (select auth.uid()) or private.is_community_member(group_id) or (select public.current_user_is_admin()));

drop function public.is_community_member(uuid);

create or replace function private.set_community_member_joined_at()
returns trigger language plpgsql set search_path = ''
as $function$
begin
  new.joined_at := now();
  return new;
end;
$function$;
revoke all on function private.set_community_member_joined_at() from public, anon, authenticated;

create trigger community_member_joined_at_server
before insert on public.community_members
for each row execute function private.set_community_member_joined_at();
