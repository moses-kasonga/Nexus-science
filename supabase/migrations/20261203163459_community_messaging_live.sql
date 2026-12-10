-- NEXUS COMMUNITY: group messages and text-only Live revision sessions.
-- Audio/video SDKs are intentionally excluded from Phase 1.

create table public.live_sessions (
  id uuid primary key default gen_random_uuid(),
  group_id uuid not null references public.community_groups(id) on delete cascade,
  host_id uuid references public.profiles(id) on delete set null,
  title text not null check (char_length(btrim(title)) between 3 and 120),
  status text not null default 'live' check (status in ('live','ended')),
  started_at timestamptz not null default now(),
  ended_at timestamptz,
  check ((status = 'live' and ended_at is null) or (status = 'ended' and ended_at is not null))
);
create unique index live_sessions_one_active_per_group on public.live_sessions(group_id) where status = 'live';
create index live_sessions_group_started_idx on public.live_sessions(group_id, started_at desc);

create table public.live_participants (
  id uuid primary key default gen_random_uuid(),
  session_id uuid not null references public.live_sessions(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  is_speaker boolean not null default false,
  joined_at timestamptz not null default now(),
  left_at timestamptz,
  unique(session_id, user_id)
);
create index live_participants_session_active_idx on public.live_participants(session_id) where left_at is null;

create table public.community_messages (
  id uuid primary key default gen_random_uuid(),
  group_id uuid not null references public.community_groups(id) on delete cascade,
  session_id uuid references public.live_sessions(id) on delete cascade,
  user_id uuid references public.profiles(id) on delete set null,
  type text not null default 'text' check (type in ('text','question','answer','system')),
  content text not null check (char_length(btrim(content)) between 1 and 4000),
  created_at timestamptz not null default now()
);
create index community_messages_group_created_idx on public.community_messages(group_id, created_at desc);
create index community_messages_session_created_idx on public.community_messages(session_id, created_at asc) where session_id is not null;

alter table public.live_sessions enable row level security;
alter table public.live_participants enable row level security;
alter table public.community_messages enable row level security;

create or replace function private.is_community_moderator(p_group_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $function$
  select exists (
    select 1 from public.community_members cm
    where cm.group_id = p_group_id and cm.user_id = auth.uid()
      and cm.role = 'owner_moderator' and cm.status = 'active'
  );
$function$;
revoke all on function private.is_community_moderator(uuid) from public, anon;
grant execute on function private.is_community_moderator(uuid) to authenticated;

create or replace function private.is_active_live_participant(p_session_id uuid, p_group_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $function$
  select exists (
    select 1 from public.live_sessions s
    join public.live_participants p on p.session_id = s.id
    where s.id = p_session_id and s.group_id = p_group_id
      and s.status = 'live' and p.user_id = auth.uid() and p.left_at is null
  );
$function$;
revoke all on function private.is_active_live_participant(uuid, uuid) from public, anon;
grant execute on function private.is_active_live_participant(uuid, uuid) to authenticated;

create policy live_sessions_read_group_members on public.live_sessions
for select to authenticated
using (private.is_community_member(group_id) or (select public.current_user_is_admin()));

create policy live_participants_read_group_members on public.live_participants
for select to authenticated
using (
  exists (select 1 from public.live_sessions s
    where s.id = session_id and private.is_community_member(s.group_id))
  or (select public.current_user_is_admin())
);

create policy community_messages_read_group_members on public.community_messages
for select to authenticated
using (private.is_community_member(group_id) or (select public.current_user_is_admin()));

create policy community_messages_insert_member on public.community_messages
for insert to authenticated
with check (
  user_id = (select auth.uid())
  and private.is_community_member(group_id)
  and (session_id is null or private.is_active_live_participant(session_id, group_id))
);

revoke all on public.live_sessions, public.live_participants, public.community_messages from anon, authenticated;
grant select on public.live_sessions, public.live_participants, public.community_messages to authenticated;
grant insert (group_id, session_id, user_id, type, content) on public.community_messages to authenticated;

create or replace function private.community_start_live_session_impl(p_group_id uuid, p_title text)
returns uuid language plpgsql security definer set search_path = ''
as $function$
declare
  v_user_id uuid := auth.uid();
  v_session_id uuid;
begin
  if v_user_id is null then raise exception 'Authentication required' using errcode = '28000'; end if;
  if char_length(btrim(coalesce(p_title,''))) < 3 or char_length(p_title) > 120 then
    raise exception 'Invalid session title' using errcode = '22023';
  end if;
  if not private.is_community_moderator(p_group_id) and not public.current_user_is_admin() then
    raise exception 'Only a group owner/moderator can start a Live session' using errcode = '42501';
  end if;
  perform 1 from public.community_groups g where g.id = p_group_id for update;
  if not found then raise exception 'Group not found' using errcode = 'P0002'; end if;
  select s.id into v_session_id from public.live_sessions s
  where s.group_id = p_group_id and s.status = 'live'
  order by s.started_at desc limit 1 for update;
  if v_session_id is null then
    insert into public.live_sessions(group_id, host_id, title)
    values (p_group_id, v_user_id, btrim(p_title)) returning id into v_session_id;
  end if;
  insert into public.live_participants(session_id, user_id, is_speaker)
  values (v_session_id, v_user_id, true)
  on conflict (session_id, user_id)
  do update set left_at = null, is_speaker = true, joined_at = now();
  return v_session_id;
end;
$function$;
create or replace function public.community_start_live_session(p_group_id uuid, p_title text)
returns uuid language sql security invoker set search_path = ''
as $function$ select private.community_start_live_session_impl(p_group_id, p_title); $function$;
revoke all on function private.community_start_live_session_impl(uuid, text) from public, anon;
grant execute on function private.community_start_live_session_impl(uuid, text) to authenticated;
revoke all on function public.community_start_live_session(uuid, text) from public, anon;
grant execute on function public.community_start_live_session(uuid, text) to authenticated;

create or replace function private.community_join_live_session_impl(p_session_id uuid)
returns void language plpgsql security definer set search_path = ''
as $function$
declare v_group_id uuid;
begin
  if auth.uid() is null then raise exception 'Authentication required' using errcode = '28000'; end if;
  select s.group_id into v_group_id from public.live_sessions s
  where s.id = p_session_id and s.status = 'live' for update;
  if not found then raise exception 'Live session is not active' using errcode = 'P0002'; end if;
  if not private.is_community_member(v_group_id) then
    raise exception 'Active group membership required' using errcode = '42501';
  end if;
  insert into public.live_participants(session_id,user_id,is_speaker)
  values (p_session_id,auth.uid(),false)
  on conflict (session_id,user_id) do update set left_at = null, joined_at = now();
end;
$function$;
create or replace function public.community_join_live_session(p_session_id uuid)
returns void language sql security invoker set search_path = ''
as $function$ select private.community_join_live_session_impl(p_session_id); $function$;
revoke all on function private.community_join_live_session_impl(uuid) from public, anon;
grant execute on function private.community_join_live_session_impl(uuid) to authenticated;
revoke all on function public.community_join_live_session(uuid) from public, anon;
grant execute on function public.community_join_live_session(uuid) to authenticated;

create or replace function private.community_leave_live_session_impl(p_session_id uuid)
returns void language plpgsql security definer set search_path = ''
as $function$
begin
  if auth.uid() is null then raise exception 'Authentication required' using errcode = '28000'; end if;
  update public.live_participants set left_at = now(), is_speaker = false
  where session_id = p_session_id and user_id = auth.uid() and left_at is null;
end;
$function$;
create or replace function public.community_leave_live_session(p_session_id uuid)
returns void language sql security invoker set search_path = ''
as $function$ select private.community_leave_live_session_impl(p_session_id); $function$;
revoke all on function private.community_leave_live_session_impl(uuid) from public, anon;
grant execute on function private.community_leave_live_session_impl(uuid) to authenticated;
revoke all on function public.community_leave_live_session(uuid) from public, anon;
grant execute on function public.community_leave_live_session(uuid) to authenticated;

create or replace function private.community_end_live_session_impl(p_session_id uuid)
returns void language plpgsql security definer set search_path = ''
as $function$
declare v_group_id uuid; v_host_id uuid;
begin
  if auth.uid() is null then raise exception 'Authentication required' using errcode = '28000'; end if;
  select s.group_id, s.host_id into v_group_id, v_host_id from public.live_sessions s
  where s.id = p_session_id and s.status = 'live' for update;
  if not found then raise exception 'Live session is not active' using errcode = 'P0002'; end if;
  if auth.uid() <> v_host_id and not private.is_community_moderator(v_group_id)
     and not public.current_user_is_admin() then
    raise exception 'Not authorized to end this session' using errcode = '42501';
  end if;
  update public.live_sessions set status = 'ended', ended_at = now() where id = p_session_id;
  update public.live_participants set left_at = coalesce(left_at, now()), is_speaker = false
  where session_id = p_session_id;
end;
$function$;
create or replace function public.community_end_live_session(p_session_id uuid)
returns void language sql security invoker set search_path = ''
as $function$ select private.community_end_live_session_impl(p_session_id); $function$;
revoke all on function private.community_end_live_session_impl(uuid) from public, anon;
grant execute on function private.community_end_live_session_impl(uuid) to authenticated;
revoke all on function public.community_end_live_session(uuid) from public, anon;
grant execute on function public.community_end_live_session(uuid) to authenticated;

create or replace function private.community_set_live_speaker_impl(p_session_id uuid, p_user_id uuid, p_is_speaker boolean)
returns void language plpgsql security definer set search_path = ''
as $function$
declare v_group_id uuid; v_host_id uuid;
begin
  if auth.uid() is null then raise exception 'Authentication required' using errcode = '28000'; end if;
  select s.group_id, s.host_id into v_group_id, v_host_id from public.live_sessions s
  where s.id = p_session_id and s.status = 'live' for update;
  if not found then raise exception 'Live session is not active' using errcode = 'P0002'; end if;
  if auth.uid() <> v_host_id and not private.is_community_moderator(v_group_id)
     and not public.current_user_is_admin() then
    raise exception 'Not authorized to manage speakers' using errcode = '42501';
  end if;
  update public.live_participants set is_speaker = p_is_speaker
  where session_id = p_session_id and user_id = p_user_id and left_at is null;
  if not found then raise exception 'Active participant not found' using errcode = 'P0002'; end if;
end;
$function$;
create or replace function public.community_set_live_speaker(p_session_id uuid, p_user_id uuid, p_is_speaker boolean)
returns void language sql security invoker set search_path = ''
as $function$ select private.community_set_live_speaker_impl(p_session_id, p_user_id, p_is_speaker); $function$;
revoke all on function private.community_set_live_speaker_impl(uuid, uuid, boolean) from public, anon;
grant execute on function private.community_set_live_speaker_impl(uuid, uuid, boolean) to authenticated;
revoke all on function public.community_set_live_speaker(uuid, uuid, boolean) from public, anon;
grant execute on function public.community_set_live_speaker(uuid, uuid, boolean) to authenticated;

do $publication$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    if not exists (select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='community_messages') then
      alter publication supabase_realtime add table public.community_messages;
    end if;
    if not exists (select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='live_participants') then
      alter publication supabase_realtime add table public.live_participants;
    end if;
    if not exists (select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='live_sessions') then
      alter publication supabase_realtime add table public.live_sessions;
    end if;
  end if;
end;
$publication$;
