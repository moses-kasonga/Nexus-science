-- A NULL host (for example after profile deletion) must not bypass Live authorization.
create or replace function private.community_end_live_session_impl(p_session_id uuid)
returns void language plpgsql security definer set search_path=''
as $function$
declare v_group_id uuid; v_host_id uuid;
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
 select s.group_id,s.host_id into v_group_id,v_host_id from public.live_sessions s
 where s.id=p_session_id and s.status='live' for update;
 if not found then raise exception 'Live session is not active' using errcode='P0002'; end if;
 if auth.uid() is distinct from v_host_id and not private.is_community_moderator(v_group_id)
  and not public.current_user_is_admin() then raise exception 'Not authorized to end this session' using errcode='42501'; end if;
 update public.live_sessions set status='ended',ended_at=pg_catalog.clock_timestamp() where id=p_session_id;
 update public.live_participants set left_at=coalesce(left_at,pg_catalog.clock_timestamp()),
  is_speaker=false,last_seen_at=pg_catalog.clock_timestamp() where session_id=p_session_id;
end;
$function$;

create or replace function private.community_set_live_speaker_impl(p_session_id uuid,p_user_id uuid,p_is_speaker boolean)
returns void language plpgsql security definer set search_path=''
as $function$
declare v_group_id uuid; v_host_id uuid;
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
 select s.group_id,s.host_id into v_group_id,v_host_id from public.live_sessions s
 where s.id=p_session_id and s.status='live' for update;
 if not found then raise exception 'Live session is not active' using errcode='P0002'; end if;
 if auth.uid() is distinct from v_host_id and not private.is_community_moderator(v_group_id)
  and not public.current_user_is_admin() then raise exception 'Not authorized to manage speakers' using errcode='42501'; end if;
 update public.live_participants set is_speaker=p_is_speaker
 where session_id=p_session_id and user_id=p_user_id and left_at is null;
 if not found then raise exception 'Active participant not found' using errcode='P0002'; end if;
end;
$function$;
