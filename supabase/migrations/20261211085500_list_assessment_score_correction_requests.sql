create or replace function public.get_assessment_score_correction_requests(
  p_assessment_id uuid default null
)
returns setof jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
begin
  if auth.uid() is null then
    raise exception 'Connexion requise';
  end if;

  return query
  select pg_catalog.jsonb_build_object(
    'id', r.id,
    'assessment_id', r.assessment_id,
    'assessment_title', a.title,
    'student_id', r.student_id,
    'student_first_name', student_profile.first_name,
    'student_last_name', student_profile.last_name,
    'requested_by', r.requested_by,
    'requester_first_name', requester_profile.first_name,
    'requester_last_name', requester_profile.last_name,
    'base_score', r.base_score,
    'base_comment', r.base_comment,
    'base_version_id', r.base_version_id,
    'reason', r.reason,
    'proposed_score', r.proposed_score,
    'proposed_comment', r.proposed_comment,
    'status', r.status,
    'reviewed_by', r.reviewed_by,
    'reviewer_note', r.reviewer_note,
    'reviewed_at', r.reviewed_at,
    'created_at', r.created_at,
    'updated_at', r.updated_at
  )
  from public.assessment_score_correction_requests r
  join public.assessments a on a.id = r.assessment_id
  left join public.profiles student_profile on student_profile.id = r.student_id
  left join public.profiles requester_profile on requester_profile.id = r.requested_by
  where (p_assessment_id is null or r.assessment_id = p_assessment_id)
    and (
      public.current_user_is_admin()
      or r.requested_by = auth.uid()
    )
  order by r.created_at desc;
end;
$function$;

revoke all on function public.get_assessment_score_correction_requests(uuid)
  from public, anon;

grant execute on function public.get_assessment_score_correction_requests(uuid)
  to authenticated, service_role;
