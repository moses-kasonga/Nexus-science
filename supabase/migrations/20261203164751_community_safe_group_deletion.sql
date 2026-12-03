alter table public.community_groups
  add column deletion_state text not null default 'active' check (deletion_state in ('active','deleting')),
  add column deletion_requested_by uuid references public.profiles(id) on delete set null;

drop policy community_groups_read_visible on public.community_groups;
create policy community_groups_read_visible on public.community_groups
for select to anon,authenticated
using ((deletion_state='active' and (visibility='public' or private.is_community_member(id) or (select public.current_user_is_admin())))
  or (deletion_state='deleting' and (deletion_requested_by=(select auth.uid()) or (select public.current_user_is_admin()))));

drop policy community_groups_create_self on public.community_groups;
create policy community_groups_create_self on public.community_groups
for insert to authenticated
with check (owner_id=(select auth.uid()) and created_by=(select auth.uid()) and deletion_state='active'
  and (course_id is null or exists(select 1 from public.courses c where c.id=course_id and c.archived_at is null and public.has_course_access(c.id))));

drop policy community_groups_update_owner on public.community_groups;
create policy community_groups_update_owner on public.community_groups
for update to authenticated
using (deletion_state='active' and (owner_id=(select auth.uid()) or (select public.current_user_is_admin())))
with check (deletion_state='active' and (owner_id=(select auth.uid()) or (select public.current_user_is_admin()))
  and (course_id is null or exists(select 1 from public.courses c where c.id=course_id and c.archived_at is null and public.has_course_access(c.id))));

drop policy community_groups_delete_owner on public.community_groups;
revoke delete on public.community_groups from authenticated;

create or replace function private.is_community_member(p_group_id uuid)
returns boolean language sql stable security definer set search_path=''
as $function$
 select exists(select 1 from public.community_members cm join public.community_groups g on g.id=cm.group_id
  where cm.group_id=p_group_id and cm.user_id=auth.uid() and cm.status='active' and g.deletion_state='active');
$function$;
revoke all on function private.is_community_member(uuid) from public,anon;
grant execute on function private.is_community_member(uuid) to authenticated;

create or replace function private.is_community_moderator(p_group_id uuid)
returns boolean language sql stable security definer set search_path=''
as $function$
 select exists(select 1 from public.community_members cm join public.community_groups g on g.id=cm.group_id
  where cm.group_id=p_group_id and cm.user_id=auth.uid() and cm.role='owner_moderator'
   and cm.status='active' and g.deletion_state='active');
$function$;
revoke all on function private.is_community_moderator(uuid) from public,anon;
grant execute on function private.is_community_moderator(uuid) to authenticated;

create or replace function private.community_join_group_impl(p_group_id uuid)
returns text language plpgsql security definer set search_path=''
as $function$
declare v_user_id uuid:=auth.uid(); v_visibility text; v_group_state text; v_status text;
begin
 if v_user_id is null then raise exception 'Authentication required' using errcode='28000'; end if;
 select g.visibility,g.deletion_state into v_visibility,v_group_state from public.community_groups g where g.id=p_group_id;
 if not found or v_group_state<>'active' then raise exception 'Group not found or unavailable' using errcode='P0002'; end if;
 select cm.status into v_status from public.community_members cm where cm.group_id=p_group_id and cm.user_id=v_user_id for update;
 if found then
  if v_status='active' then return 'already_member'; end if;
  if v_status='pending' then return 'request_pending'; end if;
  if v_status='blocked' then raise exception 'Membership is blocked' using errcode='42501'; end if;
  update public.community_members set status=case when v_visibility='public' then 'active' else 'pending' end
  where group_id=p_group_id and user_id=v_user_id and role='member';
  return case when v_visibility='public' then 'joined' else 'requested' end;
 end if;
 insert into public.community_members(group_id,user_id,role,status)
 values(p_group_id,v_user_id,'member',case when v_visibility='public' then 'active' else 'pending' end);
 return case when v_visibility='public' then 'joined' else 'requested' end;
end;
$function$;

create or replace function private.community_transfer_ownership_impl(p_group_id uuid,p_new_owner_id uuid)
returns void language plpgsql security definer set search_path=''
as $function$
declare v_actor uuid:=auth.uid(); v_current_owner uuid; v_deletion_state text;
begin
 if v_actor is null then raise exception 'Authentication required' using errcode='28000'; end if;
 select g.owner_id,g.deletion_state into v_current_owner,v_deletion_state from public.community_groups g where g.id=p_group_id for update;
 if not found or v_deletion_state<>'active' then raise exception 'Group not available' using errcode='P0002'; end if;
 if v_actor<>v_current_owner and not public.current_user_is_admin() then raise exception 'Only the owner or an administrator can transfer ownership' using errcode='42501'; end if;
 if p_new_owner_id=v_current_owner then return; end if;
 perform 1 from public.community_members cm where cm.group_id=p_group_id and cm.user_id=p_new_owner_id
  and cm.role='member' and cm.status='active' for update;
 if not found then raise exception 'New owner must be an active group member' using errcode='22023'; end if;
 update public.community_members set role='member' where group_id=p_group_id and user_id=v_current_owner and role='owner_moderator';
 update public.community_members set role='owner_moderator' where group_id=p_group_id and user_id=p_new_owner_id and role='member' and status='active';
 update public.community_groups set owner_id=p_new_owner_id where id=p_group_id;
end;
$function$;

create or replace function private.community_begin_group_deletion_impl(p_group_id uuid)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare v_actor uuid:=auth.uid(); v_owner uuid; v_state text; v_requested_by uuid; v_paths jsonb;
begin
 if v_actor is null then raise exception 'Authentication required' using errcode='28000'; end if;
 select g.owner_id,g.deletion_state,g.deletion_requested_by into v_owner,v_state,v_requested_by
 from public.community_groups g where g.id=p_group_id for update;
 if not found then raise exception 'Group not found' using errcode='P0002'; end if;
 if v_actor<>v_owner and not public.current_user_is_admin() then raise exception 'Only the owner or an administrator can delete this group' using errcode='42501'; end if;
 if v_state='deleting' and v_requested_by is distinct from v_actor and not public.current_user_is_admin() then
  raise exception 'Deletion is already in progress' using errcode='42501';
 end if;
 if v_state='active' then update public.community_groups set deletion_state='deleting',deletion_requested_by=v_actor where id=p_group_id; end if;
 select coalesce(jsonb_agg(a.storage_path),'[]'::jsonb) into v_paths
 from public.community_message_attachments a where a.group_id=p_group_id;
 return jsonb_build_object('group_id',p_group_id,'storage_paths',v_paths,'status','deleting');
end;
$function$;

create or replace function public.community_begin_group_deletion(p_group_id uuid)
returns jsonb language sql security invoker set search_path=''
as $function$ select private.community_begin_group_deletion_impl(p_group_id); $function$;
revoke all on function private.community_begin_group_deletion_impl(uuid) from public,anon;
grant execute on function private.community_begin_group_deletion_impl(uuid) to authenticated;
revoke all on function public.community_begin_group_deletion(uuid) from public,anon;
grant execute on function public.community_begin_group_deletion(uuid) to authenticated;

create or replace function private.community_finalize_group_deletion_impl(p_group_id uuid)
returns void language plpgsql security definer set search_path=''
as $function$
declare v_state text; v_requested_by uuid;
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
 select g.deletion_state,g.deletion_requested_by into v_state,v_requested_by
 from public.community_groups g where g.id=p_group_id for update;
 if not found then return; end if;
 if v_state<>'deleting' or (v_requested_by is distinct from auth.uid() and not public.current_user_is_admin()) then
  raise exception 'Deletion was not authorized for this account' using errcode='42501';
 end if;
 if exists(select 1 from storage.objects o where o.bucket_id='community-attachments' and o.name like p_group_id::text||'/%') then
  raise exception 'Storage cleanup incomplete' using errcode='55000';
 end if;
 delete from public.community_groups where id=p_group_id;
end;
$function$;

create or replace function public.community_finalize_group_deletion(p_group_id uuid)
returns void language sql security invoker set search_path=''
as $function$ select private.community_finalize_group_deletion_impl(p_group_id); $function$;
revoke all on function private.community_finalize_group_deletion_impl(uuid) from public,anon;
grant execute on function private.community_finalize_group_deletion_impl(uuid) to authenticated;
revoke all on function public.community_finalize_group_deletion(uuid) from public,anon;
grant execute on function public.community_finalize_group_deletion(uuid) to authenticated;
