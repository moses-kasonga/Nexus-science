-- Heartbeat-backed Live presence prevents stale participant rows after abrupt disconnects.
alter table public.live_participants add column last_seen_at timestamptz not null default now();

create or replace function private.is_active_live_participant(p_session_id uuid,p_group_id uuid)
returns boolean language sql stable security definer set search_path=''
as $function$
 select exists(select 1 from public.live_sessions s
 join public.live_participants p on p.session_id=s.id
 where s.id=p_session_id and s.group_id=p_group_id and s.status='live'
 and p.user_id=auth.uid() and p.left_at is null
 and p.last_seen_at>pg_catalog.clock_timestamp()-interval '90 seconds');
$function$;
revoke all on function private.is_active_live_participant(uuid,uuid) from public,anon;
grant execute on function private.is_active_live_participant(uuid,uuid) to authenticated;

create or replace function private.community_start_live_session_impl(p_group_id uuid,p_title text)
returns uuid language plpgsql security definer set search_path=''
as $function$
declare v_user_id uuid:=auth.uid(); v_session_id uuid;
begin
 if v_user_id is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if char_length(btrim(coalesce(p_title,'')))<3 or char_length(p_title)>120 then raise exception 'Invalid session title' using errcode='22023'; end if;
 if not private.is_community_moderator(p_group_id) and not public.current_user_is_admin() then
  raise exception 'Only a group owner/moderator can start a Live session' using errcode='42501';
 end if;
 perform 1 from public.community_groups g where g.id=p_group_id for update;
 if not found then raise exception 'Group not found' using errcode='P0002'; end if;
 select s.id into v_session_id from public.live_sessions s
 where s.group_id=p_group_id and s.status='live' order by s.started_at desc limit 1 for update;
 if v_session_id is null then
  insert into public.live_sessions(group_id,host_id,title)
  values(p_group_id,v_user_id,btrim(p_title)) returning id into v_session_id;
 end if;
 insert into public.live_participants(session_id,user_id,is_speaker,last_seen_at)
 values(v_session_id,v_user_id,true,pg_catalog.clock_timestamp())
 on conflict(session_id,user_id) do update set left_at=null,is_speaker=true,
  joined_at=pg_catalog.clock_timestamp(),last_seen_at=pg_catalog.clock_timestamp();
 return v_session_id;
end;
$function$;

create or replace function private.community_join_live_session_impl(p_session_id uuid)
returns void language plpgsql security definer set search_path=''
as $function$
declare v_group_id uuid;
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
 select s.group_id into v_group_id from public.live_sessions s
 where s.id=p_session_id and s.status='live' for update;
 if not found then raise exception 'Live session is not active' using errcode='P0002'; end if;
 if not private.is_community_member(v_group_id) then raise exception 'Active group membership required' using errcode='42501'; end if;
 insert into public.live_participants(session_id,user_id,is_speaker,last_seen_at)
 values(p_session_id,auth.uid(),false,pg_catalog.clock_timestamp())
 on conflict(session_id,user_id) do update set left_at=null,
  joined_at=pg_catalog.clock_timestamp(),last_seen_at=pg_catalog.clock_timestamp();
end;
$function$;

create or replace function private.community_leave_live_session_impl(p_session_id uuid)
returns void language plpgsql security definer set search_path=''
as $function$
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
 update public.live_participants set left_at=pg_catalog.clock_timestamp(),is_speaker=false,
  last_seen_at=pg_catalog.clock_timestamp()
 where session_id=p_session_id and user_id=auth.uid() and left_at is null;
end;
$function$;

create or replace function private.community_end_live_session_impl(p_session_id uuid)
returns void language plpgsql security definer set search_path=''
as $function$
declare v_group_id uuid; v_host_id uuid;
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
 select s.group_id,s.host_id into v_group_id,v_host_id from public.live_sessions s
 where s.id=p_session_id and s.status='live' for update;
 if not found then raise exception 'Live session is not active' using errcode='P0002'; end if;
 if auth.uid()<>v_host_id and not private.is_community_moderator(v_group_id)
  and not public.current_user_is_admin() then raise exception 'Not authorized to end this session' using errcode='42501'; end if;
 update public.live_sessions set status='ended',ended_at=pg_catalog.clock_timestamp() where id=p_session_id;
 update public.live_participants set left_at=coalesce(left_at,pg_catalog.clock_timestamp()),
  is_speaker=false,last_seen_at=pg_catalog.clock_timestamp() where session_id=p_session_id;
end;
$function$;

create or replace function private.community_ping_live_session_impl(p_session_id uuid)
returns void language plpgsql security definer set search_path=''
as $function$
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
 update public.live_participants p set last_seen_at=pg_catalog.clock_timestamp()
 from public.live_sessions s
 where p.session_id=p_session_id and p.user_id=auth.uid() and p.left_at is null
  and s.id=p.session_id and s.status='live';
 if not found then raise exception 'Active Live participant not found' using errcode='P0002'; end if;
end;
$function$;

create or replace function public.community_ping_live_session(p_session_id uuid)
returns void language sql security invoker set search_path=''
as $function$ select private.community_ping_live_session_impl(p_session_id); $function$;
revoke all on function private.community_ping_live_session_impl(uuid) from public,anon;
grant execute on function private.community_ping_live_session_impl(uuid) to authenticated;
revoke all on function public.community_ping_live_session(uuid) from public,anon;
grant execute on function public.community_ping_live_session(uuid) to authenticated;
