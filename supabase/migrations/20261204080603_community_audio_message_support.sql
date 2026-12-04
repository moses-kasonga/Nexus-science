-- Add private audio voice-note support to the existing community attachment pipeline.
alter table public.community_message_attachments
  drop constraint community_message_attachments_mime_type_check;

alter table public.community_message_attachments
  add constraint community_message_attachments_mime_type_check
  check (mime_type in (
    'image/jpeg',
    'image/png',
    'image/webp',
    'application/pdf',
    'audio/webm',
    'audio/ogg',
    'audio/mp4'
  ));

update storage.buckets
set public = false,
    file_size_limit = 10485760,
    allowed_mime_types = array[
      'image/jpeg',
      'image/png',
      'image/webp',
      'application/pdf',
      'audio/webm',
      'audio/ogg',
      'audio/mp4'
    ]::text[]
where id = 'community-attachments';

create or replace function private.community_reserve_message_attachment_impl(
  p_group_id uuid,
  p_request_key uuid,
  p_filename text,
  p_mime_type text,
  p_byte_size bigint,
  p_caption text default ''
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_user_id uuid := auth.uid();
  v_existing public.community_message_attachments%rowtype;
  v_message_id uuid;
  v_attachment_id uuid := gen_random_uuid();
  v_storage_path text;
  v_caption text;
begin
  if v_user_id is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;

  if p_request_key is null then
    raise exception 'Request key required' using errcode = '22023';
  end if;

  if not private.is_community_member(p_group_id) then
    raise exception 'Active group membership required' using errcode = '42501';
  end if;

  if char_length(btrim(coalesce(p_filename, ''))) not between 1 and 255 then
    raise exception 'Invalid filename' using errcode = '22023';
  end if;

  if p_mime_type not in (
    'image/jpeg',
    'image/png',
    'image/webp',
    'application/pdf',
    'audio/webm',
    'audio/ogg',
    'audio/mp4'
  ) then
    raise exception 'Unsupported file type' using errcode = '22023';
  end if;

  if p_byte_size is null or p_byte_size < 1 or p_byte_size > 10485760 then
    raise exception 'File exceeds the 10 MB limit' using errcode = '22023';
  end if;

  select *
  into v_existing
  from public.community_message_attachments
  where uploaded_by = v_user_id
    and request_key = p_request_key
  for update;

  if found then
    if v_existing.group_id <> p_group_id
      or v_existing.original_filename <> p_filename
      or v_existing.mime_type <> p_mime_type
      or v_existing.byte_size <> p_byte_size then
      raise exception 'Idempotency key reused with different attachment metadata' using errcode = '22023';
    end if;

    return jsonb_build_object(
      'attachment_id', v_existing.id,
      'message_id', v_existing.message_id,
      'storage_path', v_existing.storage_path,
      'status', v_existing.status
    );
  end if;

  v_caption := coalesce(nullif(btrim(p_caption), ''), p_filename);

  if char_length(v_caption) > 4000 then
    raise exception 'Caption too long' using errcode = '22023';
  end if;

  insert into public.community_messages(
    group_id,
    user_id,
    type,
    content,
    publication_status
  )
  values (
    p_group_id,
    v_user_id,
    'attachment',
    v_caption,
    'pending'
  )
  returning id into v_message_id;

  v_storage_path := p_group_id::text || '/' || v_message_id::text || '/' || v_attachment_id::text;

  insert into public.community_message_attachments(
    id,
    message_id,
    group_id,
    uploaded_by,
    request_key,
    storage_path,
    original_filename,
    mime_type,
    byte_size,
    status
  )
  values (
    v_attachment_id,
    v_message_id,
    p_group_id,
    v_user_id,
    p_request_key,
    v_storage_path,
    p_filename,
    p_mime_type,
    p_byte_size,
    'pending'
  );

  return jsonb_build_object(
    'attachment_id', v_attachment_id,
    'message_id', v_message_id,
    'storage_path', v_storage_path,
    'status', 'pending'
  );
end;
$function$;

revoke all on function private.community_reserve_message_attachment_impl(uuid, uuid, text, text, bigint, text)
  from public, anon;
grant execute on function private.community_reserve_message_attachment_impl(uuid, uuid, text, text, bigint, text)
  to authenticated;
