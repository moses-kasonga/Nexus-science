-- Private Community attachments with server-generated paths and publish-after-upload semantics.
alter table public.community_messages
  add column publication_status text not null default 'published'
  check (publication_status in ('pending','published','failed'));

alter table public.community_messages drop constraint community_messages_type_check;
alter table public.community_messages
  add constraint community_messages_type_check
  check (type in ('text','question','answer','system','attachment'));

drop policy community_messages_read_group_members on public.community_messages;
create policy community_messages_read_group_members on public.community_messages
for select to authenticated
using (publication_status = 'published' and (private.is_community_member(group_id) or (select public.current_user_is_admin())));

drop policy community_messages_insert_member on public.community_messages;
create policy community_messages_insert_member on public.community_messages
for insert to authenticated
with check (
  publication_status = 'published'
  and user_id = (select auth.uid())
  and private.is_community_member(group_id)
  and (session_id is null or private.is_active_live_participant(session_id, group_id))
);

create table public.community_message_attachments (
  id uuid primary key default gen_random_uuid(),
  message_id uuid not null references public.community_messages(id) on delete cascade,
  group_id uuid not null references public.community_groups(id) on delete cascade,
  uploaded_by uuid not null references public.profiles(id) on delete cascade,
  request_key uuid not null,
  storage_path text not null unique,
  original_filename text not null check (char_length(btrim(original_filename)) between 1 and 255),
  mime_type text not null check (mime_type in ('image/jpeg','image/png','image/webp','application/pdf')),
  byte_size bigint not null check (byte_size between 1 and 10485760),
  status text not null default 'pending' check (status in ('pending','finalized','failed')),
  created_at timestamptz not null default now(),
  finalized_at timestamptz,
  unique(uploaded_by, request_key),
  unique(message_id, id)
);
create index community_attachments_group_created_idx on public.community_message_attachments(group_id, created_at desc);
create index community_attachments_message_idx on public.community_message_attachments(message_id);

alter table public.community_message_attachments enable row level security;
revoke all on public.community_message_attachments from anon, authenticated;
grant select on public.community_message_attachments to authenticated;
create policy community_attachments_read_finalized_members on public.community_message_attachments
for select to authenticated using (status = 'finalized' and private.is_community_member(group_id));

insert into storage.buckets (id,name,public,file_size_limit,allowed_mime_types)
values ('community-attachments','community-attachments',false,10485760,
  array['image/jpeg','image/png','image/webp','application/pdf']::text[])
on conflict (id) do update set public=false,file_size_limit=excluded.file_size_limit,allowed_mime_types=excluded.allowed_mime_types;

create or replace function private.can_upload_community_attachment(p_storage_path text)
returns boolean language sql stable security definer set search_path = ''
as $function$
  select exists (
    select 1 from public.community_message_attachments a
    join public.community_messages m on m.id = a.message_id
    where a.storage_path = p_storage_path and a.uploaded_by = auth.uid()
      and a.status = 'pending' and m.publication_status = 'pending'
      and private.is_community_member(a.group_id)
  );
$function$;
revoke all on function private.can_upload_community_attachment(text) from public, anon;
grant execute on function private.can_upload_community_attachment(text) to authenticated;

create or replace function private.can_read_community_attachment(p_storage_path text)
returns boolean language sql stable security definer set search_path = ''
as $function$
  select exists (
    select 1 from public.community_message_attachments a
    join public.community_messages m on m.id = a.message_id
    where a.storage_path = p_storage_path and a.status = 'finalized'
      and m.publication_status = 'published' and private.is_community_member(a.group_id)
  );
$function$;
revoke all on function private.can_read_community_attachment(text) from public, anon;
grant execute on function private.can_read_community_attachment(text) to authenticated;

create policy community_attachments_storage_insert_reserved on storage.objects
for insert to authenticated
with check (bucket_id = 'community-attachments' and private.can_upload_community_attachment(name));

create policy community_attachments_storage_read_members on storage.objects
for select to authenticated
using (bucket_id = 'community-attachments' and private.can_read_community_attachment(name));

create or replace function private.community_reserve_message_attachment_impl(
  p_group_id uuid,p_request_key uuid,p_filename text,p_mime_type text,p_byte_size bigint,p_caption text default ''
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
begin
  if v_user_id is null then raise exception 'Authentication required' using errcode = '28000'; end if;
  if p_request_key is null then raise exception 'Request key required' using errcode = '22023'; end if;
  if not private.is_community_member(p_group_id) then raise exception 'Active group membership required' using errcode = '42501'; end if;
  if char_length(btrim(coalesce(p_filename,''))) not between 1 and 255 then raise exception 'Invalid filename' using errcode = '22023'; end if;
  if p_mime_type not in ('image/jpeg','image/png','image/webp','application/pdf') then raise exception 'Unsupported file type' using errcode = '22023'; end if;
  if p_byte_size is null or p_byte_size < 1 or p_byte_size > 10485760 then raise exception 'File exceeds the 10 MB limit' using errcode = '22023'; end if;

  select * into v_existing from public.community_message_attachments
  where uploaded_by=v_user_id and request_key=p_request_key for update;
  if found then
    if v_existing.group_id <> p_group_id or v_existing.original_filename <> p_filename
      or v_existing.mime_type <> p_mime_type or v_existing.byte_size <> p_byte_size then
      raise exception 'Idempotency key reused with different attachment metadata' using errcode = '22023';
    end if;
    return jsonb_build_object('attachment_id',v_existing.id,'message_id',v_existing.message_id,
      'storage_path',v_existing.storage_path,'status',v_existing.status);
  end if;

  v_caption := coalesce(nullif(btrim(p_caption),''),p_filename);
  if char_length(v_caption) > 4000 then raise exception 'Caption too long' using errcode = '22023'; end if;
  insert into public.community_messages(group_id,user_id,type,content,publication_status)
  values (p_group_id,v_user_id,'attachment',v_caption,'pending') returning id into v_message_id;

  v_storage_path := p_group_id::text || '/' || v_message_id::text || '/' || v_attachment_id::text;
  insert into public.community_message_attachments(
    id,message_id,group_id,uploaded_by,request_key,storage_path,original_filename,mime_type,byte_size,status
  ) values (
    v_attachment_id,v_message_id,p_group_id,v_user_id,p_request_key,v_storage_path,p_filename,p_mime_type,p_byte_size,'pending'
  );
  return jsonb_build_object('attachment_id',v_attachment_id,'message_id',v_message_id,
    'storage_path',v_storage_path,'status','pending');
end;
$function$;

create or replace function public.community_reserve_message_attachment(
  p_group_id uuid,p_request_key uuid,p_filename text,p_mime_type text,p_byte_size bigint,p_caption text default ''
)
returns jsonb language sql security invoker set search_path = ''
as $function$
  select private.community_reserve_message_attachment_impl(p_group_id,p_request_key,p_filename,p_mime_type,p_byte_size,p_caption);
$function$;
revoke all on function private.community_reserve_message_attachment_impl(uuid,uuid,text,text,bigint,text) from public, anon;
grant execute on function private.community_reserve_message_attachment_impl(uuid,uuid,text,text,bigint,text) to authenticated;
revoke all on function public.community_reserve_message_attachment(uuid,uuid,text,text,bigint,text) from public, anon;
grant execute on function public.community_reserve_message_attachment(uuid,uuid,text,text,bigint,text) to authenticated;

create or replace function private.community_finalize_message_attachment_impl(p_attachment_id uuid)
returns void language plpgsql security definer set search_path = ''
as $function$
declare v_attachment public.community_message_attachments%rowtype;
begin
  if auth.uid() is null then raise exception 'Authentication required' using errcode = '28000'; end if;
  select * into v_attachment from public.community_message_attachments
  where id=p_attachment_id and uploaded_by=auth.uid() for update;
  if not found then raise exception 'Attachment reservation not found' using errcode = 'P0002'; end if;
  if v_attachment.status='finalized' then return; end if;
  if v_attachment.status <> 'pending' then raise exception 'Attachment is not pending' using errcode = '22023'; end if;
  if not exists (select 1 from storage.objects o where o.bucket_id='community-attachments' and o.name=v_attachment.storage_path) then
    raise exception 'Uploaded object not found' using errcode = 'P0002';
  end if;
  update public.community_message_attachments set status='finalized',finalized_at=now() where id=p_attachment_id;
  update public.community_messages set publication_status='published'
  where id=v_attachment.message_id and publication_status='pending';
end;
$function$;

create or replace function public.community_finalize_message_attachment(p_attachment_id uuid)
returns void language sql security invoker set search_path = ''
as $function$ select private.community_finalize_message_attachment_impl(p_attachment_id); $function$;
revoke all on function private.community_finalize_message_attachment_impl(uuid) from public, anon;
grant execute on function private.community_finalize_message_attachment_impl(uuid) to authenticated;
revoke all on function public.community_finalize_message_attachment(uuid) from public, anon;
grant execute on function public.community_finalize_message_attachment(uuid) to authenticated;

create or replace function private.community_fail_message_attachment_impl(p_attachment_id uuid)
returns void language plpgsql security definer set search_path = ''
as $function$
declare v_message_id uuid;
begin
  if auth.uid() is null then raise exception 'Authentication required' using errcode = '28000'; end if;
  update public.community_message_attachments set status='failed'
  where id=p_attachment_id and uploaded_by=auth.uid() and status='pending'
  returning message_id into v_message_id;
  if not found then raise exception 'Pending attachment reservation not found' using errcode = 'P0002'; end if;
  update public.community_messages set publication_status='failed'
  where id=v_message_id and publication_status='pending';
end;
$function$;

create or replace function public.community_fail_message_attachment(p_attachment_id uuid)
returns void language sql security invoker set search_path = ''
as $function$ select private.community_fail_message_attachment_impl(p_attachment_id); $function$;
revoke all on function private.community_fail_message_attachment_impl(uuid) from public, anon;
grant execute on function private.community_fail_message_attachment_impl(uuid) to authenticated;
revoke all on function public.community_fail_message_attachment(uuid) from public, anon;
grant execute on function public.community_fail_message_attachment(uuid) to authenticated;
