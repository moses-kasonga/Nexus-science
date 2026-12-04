-- NEXUS Community security hardening round 1 (Staging)
-- Prevent blocked users deleting their block; restrict anonymous group columns;
-- audit visibility changes; cap pending uploads; re-check membership at finalization.

drop policy if exists community_members_leave on public.community_members;
create policy community_members_leave on public.community_members
for delete to authenticated
using (user_id = (select auth.uid()) and role = 'member' and status <> 'blocked');

revoke select on public.community_groups from anon;
grant select (id, name, description, visibility, subject, education_level, course_id, created_at)
on public.community_groups to anon;

create table if not exists public.community_group_visibility_audit (
  id bigint generated always as identity primary key,
  group_id uuid not null,
  changed_by uuid,
  old_visibility text not null,
  new_visibility text not null,
  changed_at timestamptz not null default now()
);
revoke all on public.community_group_visibility_audit from public, anon, authenticated;

create or replace function private.audit_community_group_visibility()
returns trigger language plpgsql security definer set search_path = ''
as $function$
begin
  if new.visibility is distinct from old.visibility then
    insert into public.community_group_visibility_audit
      (group_id, changed_by, old_visibility, new_visibility)
    values (old.id, auth.uid(), old.visibility, new.visibility);
  end if;
  return new;
end;
$function$;
revoke all on function private.audit_community_group_visibility() from public, anon, authenticated;
drop trigger if exists community_group_visibility_audit_trigger on public.community_groups;
create trigger community_group_visibility_audit_trigger
after update of visibility on public.community_groups
for each row execute function private.audit_community_group_visibility();

create or replace function private.community_reserve_message_attachment_impl(
  p_group_id uuid,p_request_key uuid,p_filename text,p_mime_type text,
  p_byte_size bigint,p_caption text default ''
)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_user_id uuid := auth.uid();
  v_existing public.community_message_attachments%rowtype;
  v_message_id uuid;
  v_attachment_id uuid := gen_random_uuid();
  v_storage_path text;
  v_caption text;
  v_pending_count integer;
begin
  if v_user_id is null then raise exception 'Authentication required' using errcode = '28000'; end if;
  if p_request_key is null then raise exception 'Request key required' using errcode = '22023'; end if;
  if not private.is_community_member(p_group_id) then raise exception 'Active group membership required' using errcode = '42501'; end if;
  if char_length(btrim(coalesce(p_filename,''))) not between 1 and 255 then raise exception 'Invalid filename' using errcode = '22023'; end if;
  if p_mime_type not in ('image/jpeg','image/png','image/webp','application/pdf','audio/webm','audio/ogg','audio/mp4') then
    raise exception 'Unsupported file type' using errcode = '22023';
  end if;
  if p_byte_size is null or p_byte_size < 1 or p_byte_size > 10485760 then
    raise exception 'File exceeds the 10 MB limit' using errcode = '22023';
  end if;

  select * into v_existing from public.community_message_attachments
  where uploaded_by=v_user_id and request_key=p_request_key for update;
  if found then
    if v_existing.group_id<>p_group_id or v_existing.original_filename<>p_filename
      or v_existing.mime_type<>p_mime_type or v_existing.byte_size<>p_byte_size then
      raise exception 'Idempotency key reused with different attachment metadata' using errcode='22023';
    end if;
    return jsonb_build_object('attachment_id',v_existing.id,'message_id',v_existing.message_id,
      'storage_path',v_existing.storage_path,'status',v_existing.status);
  end if;

  perform pg_advisory_xact_lock(hashtextextended(v_user_id::text,9137));
  select count(*)::integer into v_pending_count from public.community_message_attachments
  where uploaded_by=v_user_id and status='pending' and created_at>now()-interval '24 hours';
  if v_pending_count>=10 then
    raise exception 'Too many pending community attachments; finalize or retry later' using errcode='54000';
  end if;

  v_caption:=coalesce(nullif(btrim(p_caption),''),p_filename);
  if char_length(v_caption)>4000 then raise exception 'Caption too long' using errcode='22023'; end if;
  insert into public.community_messages(group_id,user_id,type,content,publication_status)
  values(p_group_id,v_user_id,'attachment',v_caption,'pending') returning id into v_message_id;
  v_storage_path:=p_group_id::text||'/'||v_message_id::text||'/'||v_attachment_id::text;
  insert into public.community_message_attachments(
    id,message_id,group_id,uploaded_by,request_key,storage_path,original_filename,mime_type,byte_size,status
  ) values(v_attachment_id,v_message_id,p_group_id,v_user_id,p_request_key,v_storage_path,p_filename,p_mime_type,p_byte_size,'pending');
  return jsonb_build_object('attachment_id',v_attachment_id,'message_id',v_message_id,
    'storage_path',v_storage_path,'status','pending');
end;
$function$;
revoke all on function private.community_reserve_message_attachment_impl(uuid,uuid,text,text,bigint,text) from public,anon;
grant execute on function private.community_reserve_message_attachment_impl(uuid,uuid,text,text,bigint,text) to authenticated;

create or replace function private.community_finalize_message_attachment_impl(p_attachment_id uuid)
returns void language plpgsql security definer set search_path = ''
as $function$
declare v_attachment public.community_message_attachments%rowtype;
begin
  if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
  select * into v_attachment from public.community_message_attachments
  where id=p_attachment_id and uploaded_by=auth.uid() for update;
  if not found then raise exception 'Attachment reservation not found' using errcode='P0002'; end if;
  if v_attachment.status='finalized' then return; end if;
  if v_attachment.status<>'pending' then raise exception 'Attachment is not pending' using errcode='22023'; end if;
  if not private.is_community_member(v_attachment.group_id) then
    raise exception 'Active group membership required at finalization' using errcode='42501';
  end if;
  if not exists(select 1 from storage.objects o where o.bucket_id='community-attachments' and o.name=v_attachment.storage_path) then
    raise exception 'Uploaded object not found' using errcode='P0002';
  end if;
  update public.community_message_attachments set status='finalized',finalized_at=now() where id=p_attachment_id;
  update public.community_messages set publication_status='published'
  where id=v_attachment.message_id and publication_status='pending';
end;
$function$;
revoke all on function private.community_finalize_message_attachment_impl(uuid) from public,anon;
grant execute on function private.community_finalize_message_attachment_impl(uuid) to authenticated;
