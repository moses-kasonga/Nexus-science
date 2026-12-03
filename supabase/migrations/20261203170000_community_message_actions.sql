-- NEXUS COMMUNITY: per-user hide, global delete, and text-message editing.
-- Applies only to the Staging schema before any Production rollout.

alter table public.community_messages
  add column edited_at timestamptz,
  add column deleted_at timestamptz,
  add column deleted_by uuid references public.profiles(id) on delete set null;

create table public.community_message_user_hides (
  user_id uuid not null references public.profiles(id) on delete cascade,
  message_id uuid not null references public.community_messages(id) on delete cascade,
  hidden_at timestamptz not null default now(),
  primary key (user_id, message_id)
);

alter table public.community_message_user_hides enable row level security;
revoke all on public.community_message_user_hides from anon, authenticated;
grant select, insert on public.community_message_user_hides to authenticated;

create policy community_message_user_hides_select_self
on public.community_message_user_hides
for select to authenticated
using (user_id = (select auth.uid()));

create policy community_message_user_hides_insert_self
on public.community_message_user_hides
for insert to authenticated
with check (
  user_id = (select auth.uid())
  and exists (
    select 1
    from public.community_messages m
    where m.id = message_id
      and m.session_id is null
      and m.publication_status = 'published'
      and private.is_community_member(m.group_id)
  )
);

-- Hide both the attachment metadata and the private Storage object from the
-- member who hid that message, without affecting other members.
drop policy community_attachments_read_finalized_members
on public.community_message_attachments;

create policy community_attachments_read_finalized_members
on public.community_message_attachments
for select to authenticated
using (
  status = 'finalized'
  and private.is_community_member(group_id)
  and exists (
    select 1
    from public.community_messages m
    where m.id = message_id
      and m.deleted_at is null
      and not exists (
        select 1
        from public.community_message_user_hides h
        where h.message_id = m.id
          and h.user_id = (select auth.uid())
      )
  )
);

create or replace function private.can_read_community_attachment(p_storage_path text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $function$
  select exists (
    select 1
    from public.community_message_attachments a
    join public.community_messages m on m.id = a.message_id
    where a.storage_path = p_storage_path
      and a.status = 'finalized'
      and m.publication_status = 'published'
      and m.deleted_at is null
      and private.is_community_member(a.group_id)
      and not exists (
        select 1
        from public.community_message_user_hides h
        where h.message_id = m.id
          and h.user_id = auth.uid()
      )
  );
$function$;

revoke all on function private.can_read_community_attachment(text) from public, anon;
grant execute on function private.can_read_community_attachment(text) to authenticated;

create or replace function private.can_delete_community_attachment(p_storage_path text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $function$
  select exists (
    select 1
    from public.community_message_attachments a
    join public.community_messages m on m.id = a.message_id
    where a.storage_path = p_storage_path
      and a.status = 'finalized'
      and m.deleted_at is not null
      and m.deleted_by = auth.uid()
  );
$function$;

revoke all on function private.can_delete_community_attachment(text) from public, anon;
grant execute on function private.can_delete_community_attachment(text) to authenticated;

create policy community_attachments_storage_delete_after_message_delete
on storage.objects
for delete to authenticated
using (
  bucket_id = 'community-attachments'
  and private.can_delete_community_attachment(name)
);

-- Text messages can only be edited by their author while they are still
-- published, not deleted, and the author remains an active group member.
create or replace function private.community_edit_message_impl(
  p_message_id uuid,
  p_content text
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor uuid := auth.uid();
  v_message public.community_messages%rowtype;
  v_content text := btrim(coalesce(p_content, ''));
begin
  if v_actor is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;
  if char_length(v_content) not between 1 and 4000 then
    raise exception 'Message must contain between 1 and 4000 characters' using errcode = '22023';
  end if;

  select m.* into v_message
  from public.community_messages m
  where m.id = p_message_id
  for update;

  if not found then
    raise exception 'Message not found' using errcode = 'P0002';
  end if;
  if v_message.session_id is not null
     or v_message.type <> 'text'
     or v_message.user_id is distinct from v_actor
     or v_message.publication_status <> 'published'
     or v_message.deleted_at is not null then
    raise exception 'This message cannot be edited by this account' using errcode = '42501';
  end if;
  if not private.is_community_member(v_message.group_id) then
    raise exception 'Active group membership required' using errcode = '42501';
  end if;

  update public.community_messages
  set content = v_content,
      edited_at = now()
  where id = p_message_id;
end;
$function$;

revoke all on function private.community_edit_message_impl(uuid, text) from public, anon;
grant execute on function private.community_edit_message_impl(uuid, text) to authenticated;

create or replace function public.community_edit_message(
  p_message_id uuid,
  p_content text
)
returns void
language sql
security invoker
set search_path = ''
as $function$
  select private.community_edit_message_impl(p_message_id, p_content);
$function$;

revoke all on function public.community_edit_message(uuid, text) from public, anon;
grant execute on function public.community_edit_message(uuid, text) to authenticated;

-- Global deletion is a tombstone, not a hard delete. All active group members
-- receive the updated row through Realtime; the attachment object becomes
-- unreadable immediately and can then be removed by the actor who deleted it.
create or replace function private.community_delete_message_everyone_impl(
  p_message_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor uuid := auth.uid();
  v_message public.community_messages%rowtype;
  v_storage_paths jsonb;
begin
  if v_actor is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;

  select m.* into v_message
  from public.community_messages m
  where m.id = p_message_id
  for update;

  if not found or v_message.session_id is not null
     or v_message.publication_status <> 'published' then
    raise exception 'Message not found or unavailable' using errcode = 'P0002';
  end if;

  if not private.is_community_member(v_message.group_id)
     and not public.current_user_is_admin() then
    raise exception 'Active group membership required' using errcode = '42501';
  end if;

  if v_message.user_id is distinct from v_actor
     and not private.is_community_moderator(v_message.group_id)
     and not public.current_user_is_admin() then
    raise exception 'Only the author or a group moderator can delete this message for everyone' using errcode = '42501';
  end if;

  select coalesce(jsonb_agg(a.storage_path order by a.created_at), '[]'::jsonb)
  into v_storage_paths
  from public.community_message_attachments a
  where a.message_id = p_message_id
    and a.status = 'finalized';

  if v_message.deleted_at is not null then
    if v_message.deleted_by is distinct from v_actor then
      raise exception 'This message has already been deleted for everyone' using errcode = '22023';
    end if;
    return jsonb_build_object('storage_paths', v_storage_paths);
  end if;

  update public.community_messages
  set content = '',
      deleted_at = now(),
      deleted_by = v_actor
  where id = p_message_id;

  return jsonb_build_object('storage_paths', v_storage_paths);
end;
$function$;

revoke all on function private.community_delete_message_everyone_impl(uuid) from public, anon;
grant execute on function private.community_delete_message_everyone_impl(uuid) to authenticated;

create or replace function public.community_delete_message_everyone(
  p_message_id uuid
)
returns jsonb
language sql
security invoker
set search_path = ''
as $function$
  select private.community_delete_message_everyone_impl(p_message_id);
$function$;

revoke all on function public.community_delete_message_everyone(uuid) from public, anon;
grant execute on function public.community_delete_message_everyone(uuid) to authenticated;
