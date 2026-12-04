-- Community membership lifecycle: private requests, moderation and owner transfer.
-- Privileged implementation stays in the non-exposed private schema.
create or replace function private.set_community_member_joined_at()
returns trigger language plpgsql set search_path = ''
as $function$
begin
  if new.status = 'active' then new.joined_at := now();
  else new.joined_at := null;
  end if;
  return new;
end;
$function$;

create or replace function private.touch_community_updated_at()
returns trigger language plpgsql set search_path = ''
as $function$
begin
  new.updated_at := now();
  return new;
end;
$function$;
revoke all on function private.touch_community_updated_at() from public, anon, authenticated;

create trigger community_groups_touch_updated_at before update on public.community_groups
for each row execute function private.touch_community_updated_at();
create trigger community_members_touch_updated_at before update on public.community_members
for each row execute function private.touch_community_updated_at();
create trigger community_preferences_touch_updated_at before update on public.community_preferences
for each row execute function private.touch_community_updated_at();

create or replace function private.community_join_group_impl(p_group_id uuid)
returns text language plpgsql security definer set search_path = ''
as $function$
declare
  v_user_id uuid := auth.uid();
  v_visibility text;
  v_status text;
begin
  if v_user_id is null then raise exception 'Authentication required' using errcode = '28000'; end if;
  select g.visibility into v_visibility from public.community_groups g where g.id = p_group_id;
  if not found then raise exception 'Group not found' using errcode = 'P0002'; end if;
  select cm.status into v_status from public.community_members cm
    where cm.group_id = p_group_id and cm.user_id = v_user_id for update;
  if found then
    if v_status = 'active' then return 'already_member'; end if;
    if v_status = 'pending' then return 'request_pending'; end if;
    if v_status = 'blocked' then raise exception 'Membership is blocked' using errcode = '42501'; end if;
    update public.community_members
      set status = case when v_visibility = 'public' then 'active' else 'pending' end
      where group_id = p_group_id and user_id = v_user_id and role = 'member';
    return case when v_visibility = 'public' then 'joined' else 'requested' end;
  end if;
  insert into public.community_members (group_id, user_id, role, status)
  values (p_group_id, v_user_id, 'member', case when v_visibility = 'public' then 'active' else 'pending' end);
  return case when v_visibility = 'public' then 'joined' else 'requested' end;
end;
$function$;

create or replace function public.community_join_group(p_group_id uuid)
returns text language sql security invoker set search_path = ''
as $function$ select private.community_join_group_impl(p_group_id); $function$;
revoke all on function private.community_join_group_impl(uuid) from public, anon;
grant execute on function private.community_join_group_impl(uuid) to authenticated;
revoke all on function public.community_join_group(uuid) from public, anon;
grant execute on function public.community_join_group(uuid) to authenticated;

create or replace function private.community_review_membership_impl(p_group_id uuid, p_user_id uuid, p_action text)
returns void language plpgsql security definer set search_path = ''
as $function$
declare
  v_actor uuid := auth.uid();
  v_target_role text;
  v_target_status text;
  v_can_moderate boolean;
begin
  if v_actor is null then raise exception 'Authentication required' using errcode = '28000'; end if;
  if p_action not in ('approve', 'reject', 'block', 'remove') then
    raise exception 'Invalid moderation action' using errcode = '22023';
  end if;
  select exists (
    select 1 from public.community_members cm
    where cm.group_id = p_group_id and cm.user_id = v_actor
      and cm.role = 'owner_moderator' and cm.status = 'active'
  ) into v_can_moderate;
  if not v_can_moderate and not public.current_user_is_admin() then
    raise exception 'Not authorized to moderate this group' using errcode = '42501';
  end if;
  select cm.role, cm.status into v_target_role, v_target_status
  from public.community_members cm
  where cm.group_id = p_group_id and cm.user_id = p_user_id for update;
  if not found or v_target_role <> 'member' then
    raise exception 'Membership not found or not manageable' using errcode = 'P0002';
  end if;
  if p_action in ('approve', 'reject') and v_target_status <> 'pending' then
    raise exception 'Only pending requests can be approved or rejected' using errcode = '22023';
  end if;
  if p_action = 'remove' and v_target_status <> 'active' then
    raise exception 'Only active members can be removed' using errcode = '22023';
  end if;
  if p_action = 'remove' then
    delete from public.community_members
    where group_id = p_group_id and user_id = p_user_id and role = 'member';
  else
    update public.community_members
    set status = case p_action when 'approve' then 'active' when 'reject' then 'rejected' when 'block' then 'blocked' end
    where group_id = p_group_id and user_id = p_user_id and role = 'member';
  end if;
end;
$function$;

create or replace function public.community_review_membership(p_group_id uuid, p_user_id uuid, p_action text)
returns void language sql security invoker set search_path = ''
as $function$ select private.community_review_membership_impl(p_group_id, p_user_id, p_action); $function$;
revoke all on function private.community_review_membership_impl(uuid, uuid, text) from public, anon;
grant execute on function private.community_review_membership_impl(uuid, uuid, text) to authenticated;
revoke all on function public.community_review_membership(uuid, uuid, text) from public, anon;
grant execute on function public.community_review_membership(uuid, uuid, text) to authenticated;

create or replace function private.community_transfer_ownership_impl(p_group_id uuid, p_new_owner_id uuid)
returns void language plpgsql security definer set search_path = ''
as $function$
declare
  v_actor uuid := auth.uid();
  v_current_owner uuid;
begin
  if v_actor is null then raise exception 'Authentication required' using errcode = '28000'; end if;
  select g.owner_id into v_current_owner from public.community_groups g where g.id = p_group_id for update;
  if not found then raise exception 'Group not found' using errcode = 'P0002'; end if;
  if v_actor <> v_current_owner and not public.current_user_is_admin() then
    raise exception 'Only the owner or an administrator can transfer ownership' using errcode = '42501';
  end if;
  if p_new_owner_id = v_current_owner then return; end if;
  perform 1 from public.community_members cm
  where cm.group_id = p_group_id and cm.user_id = p_new_owner_id
    and cm.role = 'member' and cm.status = 'active' for update;
  if not found then raise exception 'New owner must be an active group member' using errcode = '22023'; end if;
  update public.community_members set role = 'member'
  where group_id = p_group_id and user_id = v_current_owner and role = 'owner_moderator';
  update public.community_members set role = 'owner_moderator'
  where group_id = p_group_id and user_id = p_new_owner_id and role = 'member' and status = 'active';
  update public.community_groups set owner_id = p_new_owner_id where id = p_group_id;
end;
$function$;

create or replace function public.community_transfer_ownership(p_group_id uuid, p_new_owner_id uuid)
returns void language sql security invoker set search_path = ''
as $function$ select private.community_transfer_ownership_impl(p_group_id, p_new_owner_id); $function$;
revoke all on function private.community_transfer_ownership_impl(uuid, uuid) from public, anon;
grant execute on function private.community_transfer_ownership_impl(uuid, uuid) to authenticated;
revoke all on function public.community_transfer_ownership(uuid, uuid) from public, anon;
grant execute on function public.community_transfer_ownership(uuid, uuid) to authenticated;
