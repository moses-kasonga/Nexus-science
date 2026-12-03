-- Student retention must never delete a community owner or active group moderator.
create index community_groups_owner_id_idx on public.community_groups(owner_id);
create index community_members_user_role_status_idx on public.community_members(user_id,role,status);

create or replace function private.user_has_community_responsibility(p_user_id uuid)
returns boolean language sql stable security definer set search_path=''
as $function$
 select exists(select 1 from public.community_groups g where g.owner_id=p_user_id)
 or exists(select 1 from public.community_members cm where cm.user_id=p_user_id
   and cm.role='owner_moderator' and cm.status='active');
$function$;
revoke all on function private.user_has_community_responsibility(uuid) from public,anon,authenticated;

create or replace function private.block_retention_case_with_community_responsibility()
returns trigger language plpgsql security definer set search_path=''
as $function$
begin
 if new.user_id is not null and private.user_has_community_responsibility(new.user_id) then
  new.status:='blocked'; new.worker_locked_until:=null; new.retry_after:=null;
  new.last_error_code:='community_group_requires_transfer';
 end if;
 return new;
end;
$function$;
revoke all on function private.block_retention_case_with_community_responsibility() from public,anon,authenticated;
create trigger block_retention_case_with_community_responsibility
before insert on private.student_retention_cases
for each row execute function private.block_retention_case_with_community_responsibility();

create or replace function private.block_retention_for_community_group_owner()
returns trigger language plpgsql security definer set search_path=''
as $function$
begin
 if new.owner_id is not null then
  update private.student_retention_cases c
  set status='blocked',worker_locked_until=null,retry_after=null,
      last_error_code='community_group_requires_transfer',updated_at=pg_catalog.clock_timestamp()
  where c.user_id=new.owner_id and c.status in
   ('awaiting_email_confirmation','notice_pending','notification_failed','notified','blocked','delete_failed','deleting');
 end if;
 return new;
end;
$function$;
revoke all on function private.block_retention_for_community_group_owner() from public,anon,authenticated;
create trigger block_retention_for_community_group_owner
after insert or update of owner_id on public.community_groups
for each row execute function private.block_retention_for_community_group_owner();

create or replace function private.block_retention_for_community_moderator()
returns trigger language plpgsql security definer set search_path=''
as $function$
begin
 if new.user_id is not null and new.role='owner_moderator' and new.status='active' then
  update private.student_retention_cases c
  set status='blocked',worker_locked_until=null,retry_after=null,
      last_error_code='community_group_requires_transfer',updated_at=pg_catalog.clock_timestamp()
  where c.user_id=new.user_id and c.status in
   ('awaiting_email_confirmation','notice_pending','notification_failed','notified','blocked','delete_failed','deleting');
 end if;
 return new;
end;
$function$;
revoke all on function private.block_retention_for_community_moderator() from public,anon,authenticated;
create trigger block_retention_for_community_moderator
after insert or update of role,status on public.community_members
for each row execute function private.block_retention_for_community_moderator();

update private.student_retention_cases c
set status='blocked',worker_locked_until=null,retry_after=null,
    last_error_code='community_group_requires_transfer',updated_at=pg_catalog.clock_timestamp()
where c.user_id is not null and c.status in
 ('awaiting_email_confirmation','notice_pending','notification_failed','notified','blocked','delete_failed','deleting')
 and private.user_has_community_responsibility(c.user_id);

create or replace function public.authorize_student_account_deletion(p_case_id uuid)
returns boolean language plpgsql security definer set search_path=''
as $function$
declare
 v_case private.student_retention_cases%rowtype;
 v_now timestamptz:=pg_catalog.clock_timestamp();
 v_activity timestamptz;
begin
 select * into v_case from private.student_retention_cases where id=p_case_id for update;
 if not found or v_case.status<>'deleting' or v_case.user_id is null
   or v_case.notice_sent_at is null or v_case.delete_after is null
   or v_case.delete_after>v_now or v_case.notice_sent_at+interval '24 hours'>v_now then
  return false;
 end if;
 if v_case.anonymization_prepared_at is null then
  v_activity:=private.student_account_last_activity(v_case.user_id);
  if v_activity is null or v_activity>v_case.last_activity_at then
   update private.student_retention_cases set status='cancelled',cancelled_at=v_now,
    worker_locked_until=null,retry_after=null,last_error_code=null,updated_at=v_now where id=p_case_id;
   return false;
  end if;
 else
  v_activity:=private.student_account_last_activity(v_case.user_id);
  if v_activity is null or v_activity>v_case.last_activity_at then
   update private.student_retention_cases set status='blocked',worker_locked_until=null,
    retry_after=null,last_error_code='activity_after_anonymization_started',updated_at=v_now where id=p_case_id;
   return false;
  end if;
 end if;
 if not exists(select 1 from public.profiles where id=v_case.user_id and role='student') then
  update private.student_retention_cases set status='excluded',worker_locked_until=null,
   retry_after=null,last_error_code='role_changed',updated_at=v_now where id=p_case_id;
  return false;
 end if;
 if private.user_has_community_responsibility(v_case.user_id) then
  update private.student_retention_cases set status='blocked',worker_locked_until=null,
   retry_after=null,last_error_code='community_group_requires_transfer',updated_at=v_now where id=p_case_id;
  return false;
 end if;
 if exists(select 1 from public.course_teachers where teacher_id=v_case.user_id)
  or exists(select 1 from public.courses where teacher_id=v_case.user_id)
  or exists(select 1 from public.teacher_invitations where created_by=v_case.user_id)
  or exists(select 1 from public.teacher_applications where user_id=v_case.user_id) then
  update private.student_retention_cases set status='blocked',worker_locked_until=null,
   retry_after=null,last_error_code='staff_assignment_requires_review',updated_at=v_now where id=p_case_id;
  return false;
 end if;
 return exists(select 1 from auth.users where id=v_case.user_id);
end;
$function$;
