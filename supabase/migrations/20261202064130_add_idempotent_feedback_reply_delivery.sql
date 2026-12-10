-- Reserve admin feedback replies before the SMTP side effect.
-- The delivery ledger is private to server-side service-role workflows.

create table if not exists public.feedback_reply_deliveries (
  idempotency_key uuid primary key,
  request_fingerprint text not null,
  root_message_id uuid not null,
  admin_id uuid not null,
  subject text not null check (char_length(btrim(subject)) between 3 and 160),
  body text not null check (char_length(btrim(body)) between 3 and 10000),
  status text not null default 'pending'
    check (status in ('pending', 'sent', 'uncertain')),
  provider_message_id text,
  reply_message_id uuid,
  last_error_code text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  sent_at timestamptz,
  constraint feedback_reply_deliveries_sent_state_check
    check (
      (status = 'sent' and sent_at is not null and reply_message_id is not null)
      or
      (status <> 'sent' and sent_at is null)
    )
);

alter table public.feedback_reply_deliveries
  add column if not exists request_fingerprint text;

update public.feedback_reply_deliveries d
set request_fingerprint = md5(
  d.root_message_id::text
  || char_length(d.subject)::text || ':' || d.subject
  || char_length(d.body)::text || ':' || d.body
)
where d.request_fingerprint is null;

alter table public.feedback_reply_deliveries
  alter column request_fingerprint set not null;

create unique index if not exists feedback_reply_deliveries_payload_fingerprint_uidx
  on public.feedback_reply_deliveries (root_message_id, admin_id, request_fingerprint);

create index if not exists feedback_reply_deliveries_root_created_idx
  on public.feedback_reply_deliveries (root_message_id, created_at desc);

create index if not exists feedback_reply_deliveries_status_created_idx
  on public.feedback_reply_deliveries (status, created_at);

alter table public.feedback_reply_deliveries enable row level security;
revoke all on public.feedback_reply_deliveries from public, anon, authenticated;
grant all on public.feedback_reply_deliveries to service_role;

create or replace function public.reserve_feedback_reply_delivery(
  p_idempotency_key uuid,
  p_root_message_id uuid,
  p_admin_id uuid,
  p_subject text,
  p_body text
)
returns table(outcome text, delivery_status text, reply_message_id uuid)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row public.feedback_reply_deliveries%rowtype;
  v_inserted integer;
  v_fingerprint text;
  v_root public.feedback_messages%rowtype;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;

  if p_idempotency_key is null or p_root_message_id is null
     or p_admin_id is null
     or p_subject is null or char_length(btrim(p_subject)) not between 3 and 160
     or p_subject ~ E'[\\r\\n]'
     or p_body is null or char_length(btrim(p_body)) not between 3 and 10000 then
    raise exception 'invalid_feedback_reply_payload' using errcode = '22023';
  end if;

  if not exists (
    select 1 from public.profiles p
    where p.id = p_admin_id and p.role = 'admin'
  ) then
    raise exception 'admin_required' using errcode = '42501';
  end if;

  select * into v_root
  from public.feedback_messages m
  where m.id = p_root_message_id
    and m.sender_role = 'student'
    and m.reply_to_id is null;

  if not found then
    raise exception 'root_feedback_message_not_found' using errcode = 'P0002';
  end if;

  v_fingerprint := md5(
    p_root_message_id::text
    || char_length(btrim(p_subject))::text || ':' || btrim(p_subject)
    || char_length(btrim(p_body))::text || ':' || btrim(p_body)
  );

  insert into public.feedback_reply_deliveries (
    idempotency_key, request_fingerprint, root_message_id, admin_id, subject, body
  )
  values (
    p_idempotency_key, v_fingerprint, p_root_message_id, p_admin_id,
    btrim(p_subject), btrim(p_body)
  )
  on conflict do nothing;

  get diagnostics v_inserted = row_count;

  select * into v_row
  from public.feedback_reply_deliveries d
  where d.idempotency_key = p_idempotency_key
     or (
       d.root_message_id = p_root_message_id
       and d.admin_id = p_admin_id
       and d.request_fingerprint = v_fingerprint
     )
  order by (d.idempotency_key = p_idempotency_key) desc
  limit 1
  for update;

  if v_row.admin_id <> p_admin_id
     or v_row.root_message_id <> p_root_message_id
     or v_row.subject <> btrim(p_subject)
     or v_row.body <> btrim(p_body) then
    raise exception 'idempotency_key_payload_mismatch' using errcode = '22023';
  end if;

  if v_row.status = 'pending'
     and v_row.created_at < now() - interval '2 minutes' then
    update public.feedback_reply_deliveries d
      set status = 'uncertain',
          last_error_code = 'stale_pending_delivery',
          updated_at = now()
    where d.idempotency_key = p_idempotency_key
    returning * into v_row;
  end if;

  return query
  select
    case
      when v_inserted = 1 then 'reserved'
      when v_row.status = 'sent' then 'already_sent'
      when v_row.status = 'uncertain' then 'delivery_uncertain'
      else 'already_processing'
    end,
    v_row.status,
    v_row.reply_message_id;
end;
$$;

create or replace function public.finalize_feedback_reply_delivery(
  p_idempotency_key uuid,
  p_provider_message_id text default null
)
returns table(reply_id uuid, created_at timestamptz, email_sent_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row public.feedback_reply_deliveries%rowtype;
  v_reply public.feedback_messages%rowtype;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;

  select * into v_row
  from public.feedback_reply_deliveries d
  where d.idempotency_key = p_idempotency_key
  for update;

  if not found then
    raise exception 'delivery_reservation_not_found' using errcode = 'P0002';
  end if;

  if v_row.status = 'sent' then
    select * into v_reply
    from public.feedback_messages m
    where m.id = v_row.reply_message_id;

    if found then
      return query select v_reply.id, v_reply.created_at, v_reply.email_sent_at;
      return;
    end if;

    raise exception 'sent_reply_record_missing' using errcode = 'P0002';
  end if;

  if v_row.status <> 'pending' then
    raise exception 'delivery_not_finalizable' using errcode = '55000';
  end if;

  insert into public.feedback_messages (
    student_id, sender_id, sender_role, subject, body, reply_to_id, email_sent_at
  )
  select
    root.student_id, v_row.admin_id, 'admin', v_row.subject, v_row.body,
    v_row.root_message_id, now()
  from public.feedback_messages root
  where root.id = v_row.root_message_id
    and root.sender_role = 'student'
    and root.reply_to_id is null
  returning * into v_reply;

  if not found then
    raise exception 'root_feedback_message_not_found' using errcode = 'P0002';
  end if;

  update public.feedback_reply_deliveries d
  set status = 'sent',
      provider_message_id = nullif(left(p_provider_message_id, 500), ''),
      reply_message_id = v_reply.id,
      sent_at = v_reply.email_sent_at,
      updated_at = now(),
      last_error_code = null
  where d.idempotency_key = p_idempotency_key;

  return query select v_reply.id, v_reply.created_at, v_reply.email_sent_at;
end;
$$;

create or replace function public.mark_feedback_reply_delivery_uncertain(
  p_idempotency_key uuid,
  p_error_code text default 'smtp_result_uncertain'
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;

  update public.feedback_reply_deliveries d
  set status = 'uncertain',
      last_error_code = left(coalesce(nullif(p_error_code, ''), 'smtp_result_uncertain'), 100),
      updated_at = now()
  where d.idempotency_key = p_idempotency_key
    and d.status = 'pending';

  return found;
end;
$$;

revoke all on function public.reserve_feedback_reply_delivery(uuid, uuid, uuid, text, text) from public, anon, authenticated;
revoke all on function public.finalize_feedback_reply_delivery(uuid, text) from public, anon, authenticated;
revoke all on function public.mark_feedback_reply_delivery_uncertain(uuid, text) from public, anon, authenticated;

grant execute on function public.reserve_feedback_reply_delivery(uuid, uuid, uuid, text, text) to service_role;
grant execute on function public.finalize_feedback_reply_delivery(uuid, text) to service_role;
grant execute on function public.mark_feedback_reply_delivery_uncertain(uuid, text) to service_role;
