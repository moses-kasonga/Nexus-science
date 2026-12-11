-- Return the exact base-version snapshot alongside the proposed correction,
-- so administrators can inspect what changes before approving.

create or replace function public.get_assessment_correction_requests(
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
    'requested_by', r.requested_by,
    'requester_first_name', p.first_name,
    'requester_last_name', p.last_name,
    'base_version_id', r.base_version_id,
    'base_version_number', v.version_number,
    'base_content', pg_catalog.jsonb_build_object(
      'title', v.title,
      'description', v.description,
      'kind', v.kind,
      'max_score', v.max_score,
      'due_date', v.due_date,
      'allow_multiple_choice', v.allow_multiple_choice,
      'allow_written', v.allow_written,
      'questions', coalesce((
        select pg_catalog.jsonb_agg(
          pg_catalog.jsonb_build_object(
            'prompt', q.prompt,
            'question_type', q.question_type,
            'points', q.points,
            'position', q.position,
            'options', case
              when q.question_type = 'multiple_choice' then (
                select coalesce(
                  pg_catalog.jsonb_agg(o.label order by o.position),
                  '[]'::jsonb
                )
                from public.assessment_options o
                where o.question_id = q.id
              )
              else '[]'::jsonb
            end,
            'correct_option_indexes', case
              when q.question_type = 'multiple_choice' then (
                select coalesce(
                  pg_catalog.jsonb_agg(o.position order by o.position),
                  '[]'::jsonb
                )
                from public.assessment_options o
                where o.question_id = q.id
                  and exists (
                    select 1
                    from public.assessment_answer_keys k
                    where k.question_id = q.id
                      and o.id = any(k.correct_option_ids)
                  )
              )
              else '[]'::jsonb
            end,
            'expected_text', k.expected_text,
            'explanation', k.explanation
          )
          order by q.position
        )
        from public.assessment_questions q
        left join public.assessment_answer_keys k on k.question_id = q.id
        where q.assessment_id = r.assessment_id
          and q.version_id = r.base_version_id
      ), '[]'::jsonb)
    ),
    'reason', r.reason,
    'change_summary', r.change_summary,
    'proposed_content', r.proposed_content,
    'pause_submissions', r.pause_submissions,
    'submissions_paused', a.submissions_paused,
    'status', r.status,
    'reviewed_by', r.reviewed_by,
    'reviewer_note', r.reviewer_note,
    'reviewed_at', r.reviewed_at,
    'applied_version_id', r.applied_version_id,
    'created_at', r.created_at,
    'updated_at', r.updated_at
  )
  from public.assessment_correction_requests r
  join public.assessments a on a.id = r.assessment_id
  join public.assessment_versions v on v.id = r.base_version_id
  left join public.profiles p on p.id = r.requested_by
  where (p_assessment_id is null or r.assessment_id = p_assessment_id)
    and (
      public.current_user_is_admin()
      or r.requested_by = auth.uid()
    )
  order by r.created_at desc;
end;
$function$;

revoke all on function public.get_assessment_correction_requests(uuid)
  from public, anon;
grant execute on function public.get_assessment_correction_requests(uuid)
  to authenticated, service_role;
