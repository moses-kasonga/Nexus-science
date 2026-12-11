-- Preserve the grading scale and deadline belonging to the exact
-- assessment version used by a submitted or in-progress attempt.

-- Keep old pinned versions visible to the student who owns the attempt.
drop policy if exists assessment_versions_read_authorized on public.assessment_versions;
create policy assessment_versions_read_authorized
on public.assessment_versions
for select to authenticated
using (
  exists (
    select 1
    from public.assessments a
    where a.id = assessment_versions.assessment_id
      and (
        public.current_user_is_admin()
        or public.is_assigned_teacher(a.course_id)
        or (
          a.published
          and a.current_version_id = assessment_versions.id
          and public.has_course_access(a.course_id)
          and not exists (
            select 1
            from public.assessment_attempts own_attempt
            where own_attempt.assessment_id = a.id
              and own_attempt.student_id = (select auth.uid())
          )
        )
        or exists (
          select 1
          from public.assessment_attempts own_attempt
          where own_attempt.assessment_id = a.id
            and own_attempt.assessment_version_id = assessment_versions.id
            and own_attempt.student_id = (select auth.uid())
            and (
              own_attempt.status = 'in_progress'
              or (own_attempt.status = 'submitted' and a.results_published)
            )
        )
      )
  )
);

-- Replace the current due-date lookup in the submitted attempt function,
-- preserving the rest of the already audited submission logic.
do $migration$
declare
  v_definition text;
  v_old text;
  v_new text;
begin
  v_definition := pg_catalog.pg_get_functiondef(
    'public.submit_assessment_answers(uuid,jsonb)'::regprocedure
  );

  v_old := '  v_assessment public.assessments%rowtype;';
  v_new := v_old || E'\n  v_version public.assessment_versions%rowtype;';

  if pg_catalog.position(v_old in v_definition) = 0 then
    raise exception 'Impossible de localiser la déclaration de la version dans submit_assessment_answers.';
  end if;

  v_definition := pg_catalog.replace(v_definition, v_old, v_new);

  v_old := E'  if v_assessment.due_date is not null\n     and pg_catalog.now() >= ((v_assessment.due_date + 1)::timestamp at time zone v_timezone) then';
  v_new := E'  select v.* into v_version\n  from public.assessment_versions v\n  where v.id = v_attempt.assessment_version_id\n    and v.assessment_id = p_assessment_id;\n\n  if not found then\n    raise exception ''Version de tentative introuvable'';\n  end if;\n\n  if v_version.due_date is not null\n     and pg_catalog.now() >= ((v_version.due_date + 1)::timestamp at time zone v_timezone) then';

  if pg_catalog.position(v_old in v_definition) = 0 then
    raise exception 'Impossible de localiser le contrôle de date dans submit_assessment_answers.';
  end if;

  v_definition := pg_catalog.replace(v_definition, v_old, v_new);

  v_definition := pg_catalog.replace(
    v_definition,
    'if not v_assessment.allow_multiple_choice then',
    'if not v_version.allow_multiple_choice then'
  );
  v_definition := pg_catalog.replace(
    v_definition,
    'if not v_assessment.allow_written then',
    'if not v_version.allow_written then'
  );

  execute v_definition;
end;
$migration$;

create or replace function public.save_assessment_result(
  p_assessment_id uuid,
  p_student_id uuid,
  p_score numeric,
  p_comment text
)
returns void
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_course uuid;
  v_current_version_id uuid;
  v_version_id uuid;
  v_max numeric;
  v_results_published boolean;
  v_published boolean;
begin
  if auth.uid() is null then
    raise exception 'Connexion requise';
  end if;

  if auth.uid() = p_student_id then
    raise exception 'Vous ne pouvez pas attribuer ou modifier votre propre note.'
      using errcode = '42501';
  end if;

  select a.course_id, a.current_version_id, a.results_published, a.published
    into v_course, v_current_version_id, v_results_published, v_published
    from public.assessments a
   where a.id = p_assessment_id
   for share;

  if v_course is null then
    raise exception 'Évaluation introuvable';
  end if;

  if not v_published then
    raise exception 'L’évaluation doit être publiée avant la saisie des résultats';
  end if;

  if v_results_published then
    raise exception 'Les résultats publiés sont verrouillés';
  end if;

  if not (
    public.current_user_is_admin()
    or public.is_assigned_teacher(v_course)
  ) then
    raise exception 'Réservé à l’enseignant affecté à la formation ou à l’administration'
      using errcode = '42501';
  end if;

  if not exists (
    select 1
    from public.enrollments e
    where e.course_id = v_course
      and e.student_id = p_student_id
      and e.status = 'active'
  ) then
    raise exception 'Cet élève n’est pas inscrit à cette formation';
  end if;

  select aa.assessment_version_id
    into v_version_id
    from public.assessment_attempts aa
   where aa.assessment_id = p_assessment_id
     and aa.student_id = p_student_id
     and aa.status = 'submitted'
   limit 1;

  if v_version_id is null then
    v_version_id := v_current_version_id;
  end if;

  if v_version_id is null then
    raise exception 'Version de cette évaluation introuvable';
  end if;

  select v.max_score
    into v_max
    from public.assessment_versions v
   where v.id = v_version_id
     and v.assessment_id = p_assessment_id;

  if v_max is null then
    raise exception 'Barème de la version de cette évaluation introuvable';
  end if;

  if p_score is not null and (p_score < 0 or p_score > v_max) then
    raise exception 'La note doit être comprise entre 0 et %', v_max;
  end if;

  insert into public.assessment_results (
    assessment_id, student_id, score, comment,
    graded_by, graded_at, assessment_version_id
  )
  values (
    p_assessment_id,
    p_student_id,
    p_score,
    pg_catalog.left(nullif(pg_catalog.btrim(p_comment), ''), 1000),
    auth.uid(),
    now(),
    v_version_id
  )
  on conflict (assessment_id, student_id) do update
    set score = excluded.score,
        comment = excluded.comment,
        graded_by = auth.uid(),
        graded_at = now(),
        assessment_version_id = excluded.assessment_version_id;
end;
$function$;

create or replace function public.request_assessment_score_correction(
  p_assessment_id uuid,
  p_student_id uuid,
  p_reason text,
  p_proposed_score numeric,
  p_proposed_comment text default null
)
returns uuid
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_course uuid;
  v_results_published boolean;
  v_result public.assessment_results%rowtype;
  v_max_score numeric;
  v_request_id uuid;
begin
  if auth.uid() is null then
    raise exception 'Connexion requise';
  end if;

  if auth.uid() = p_student_id then
    raise exception 'Un élève ne peut pas proposer de modification de sa propre note.'
      using errcode = '42501';
  end if;

  select a.course_id, a.results_published
    into v_course, v_results_published
    from public.assessments a
   where a.id = p_assessment_id
     and a.published
   for update;

  if not found then
    raise exception 'Évaluation publiée introuvable.';
  end if;

  if not v_results_published then
    raise exception 'Cette procédure concerne uniquement les résultats déjà publiés.';
  end if;

  if not (
    public.current_user_is_admin()
    or public.is_assigned_teacher(v_course)
  ) then
    raise exception 'Demande réservée à l’enseignant affecté ou à l’administration.'
      using errcode = '42501';
  end if;

  if nullif(pg_catalog.btrim(p_reason), '') is null
     or pg_catalog.char_length(pg_catalog.btrim(p_reason)) not between 3 and 1000 then
    raise exception 'Le motif doit contenir entre 3 et 1000 caractères.';
  end if;

  if p_proposed_comment is not null
     and pg_catalog.char_length(p_proposed_comment) > 1000 then
    raise exception 'Le commentaire ne peut pas dépasser 1000 caractères.';
  end if;

  select * into v_result
  from public.assessment_results ar
  where ar.assessment_id = p_assessment_id
    and ar.student_id = p_student_id
  for update;

  if not found then
    raise exception 'Résultat de l’élève introuvable.';
  end if;

  select v.max_score into v_max_score
  from public.assessment_versions v
  where v.id = v_result.assessment_version_id
    and v.assessment_id = p_assessment_id;

  if v_max_score is null then
    raise exception 'Barème de la version du résultat introuvable.';
  end if;

  if p_proposed_score is null
     or p_proposed_score < 0
     or p_proposed_score > v_max_score then
    raise exception 'La nouvelle note doit être comprise entre 0 et %.', v_max_score;
  end if;

  if exists (
    select 1
    from public.assessment_score_correction_requests r
    where r.assessment_id = p_assessment_id
      and r.student_id = p_student_id
      and r.status in ('pending', 'changes_requested')
  ) then
    raise exception 'Une demande de révision de cette note est déjà en cours.';
  end if;

  insert into public.assessment_score_correction_requests (
    assessment_id, student_id, requested_by,
    base_score, base_comment, base_version_id,
    reason, proposed_score, proposed_comment
  )
  values (
    p_assessment_id, p_student_id, auth.uid(),
    v_result.score, v_result.comment, v_result.assessment_version_id,
    pg_catalog.btrim(p_reason), p_proposed_score,
    nullif(pg_catalog.btrim(p_proposed_comment), '')
  )
  returning id into v_request_id;

  return v_request_id;
end;
$function$;

create or replace function public.revise_assessment_score_correction_request(
  p_request_id uuid,
  p_reason text,
  p_proposed_score numeric,
  p_proposed_comment text default null
)
returns void
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_request public.assessment_score_correction_requests%rowtype;
  v_course_id uuid;
  v_results_published boolean;
  v_result public.assessment_results%rowtype;
  v_max_score numeric;
begin
  if auth.uid() is null then
    raise exception 'Connexion requise';
  end if;

  select * into v_request
  from public.assessment_score_correction_requests r
  where r.id = p_request_id
  for update;

  if not found then
    raise exception 'Demande de révision de note introuvable.';
  end if;

  if v_request.requested_by <> auth.uid()
     and not public.current_user_is_admin() then
    raise exception 'Vous ne pouvez pas modifier cette demande.'
      using errcode = '42501';
  end if;

  if v_request.status <> 'changes_requested' then
    raise exception 'Cette demande ne nécessite pas de modification.';
  end if;

  select a.course_id, a.results_published
  into v_course_id, v_results_published
  from public.assessments a
  where a.id = v_request.assessment_id
    and a.published
  for update;

  if not found or not v_results_published then
    raise exception 'Les résultats de cette évaluation ne sont plus publiés.';
  end if;

  if not (
    public.current_user_is_admin()
    or public.is_assigned_teacher(v_course_id)
  ) then
    raise exception 'Vous n’êtes plus autorisé à modifier cette demande.'
      using errcode = '42501';
  end if;

  if nullif(pg_catalog.btrim(p_reason), '') is null
     or pg_catalog.char_length(pg_catalog.btrim(p_reason)) not between 3 and 1000 then
    raise exception 'Le motif doit contenir entre 3 et 1000 caractères.';
  end if;

  if p_proposed_comment is not null
     and pg_catalog.char_length(p_proposed_comment) > 1000 then
    raise exception 'Le commentaire ne peut pas dépasser 1000 caractères.';
  end if;

  select * into v_result
  from public.assessment_results ar
  where ar.assessment_id = v_request.assessment_id
    and ar.student_id = v_request.student_id
  for update;

  if not found then
    raise exception 'Résultat de l’élève introuvable.';
  end if;

  select v.max_score into v_max_score
  from public.assessment_versions v
  where v.id = v_result.assessment_version_id
    and v.assessment_id = v_request.assessment_id;

  if v_max_score is null then
    raise exception 'Barème de la version du résultat introuvable.';
  end if;

  if p_proposed_score is null
     or p_proposed_score < 0
     or p_proposed_score > v_max_score then
    raise exception 'La note proposée doit être comprise entre 0 et %.', v_max_score;
  end if;

  update public.assessment_score_correction_requests
  set reason = pg_catalog.btrim(p_reason),
      base_score = v_result.score,
      base_comment = v_result.comment,
      base_version_id = v_result.assessment_version_id,
      proposed_score = p_proposed_score,
      proposed_comment = nullif(pg_catalog.btrim(p_proposed_comment), ''),
      status = 'pending',
      reviewed_by = null,
      reviewer_note = null,
      reviewed_at = null,
      updated_at = now()
  where id = p_request_id;
end;
$function$;

create or replace function public.review_assessment_score_correction(
  p_request_id uuid,
  p_decision text,
  p_admin_note text default null
)
returns void
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_request public.assessment_score_correction_requests%rowtype;
  v_assessment public.assessments%rowtype;
  v_result public.assessment_results%rowtype;
  v_max_score numeric;
  v_note text := nullif(pg_catalog.btrim(p_admin_note), '');
begin
  if auth.uid() is null or not public.current_user_is_admin() then
    raise exception 'Validation réservée à l’administration.'
      using errcode = '42501';
  end if;

  if p_decision not in ('approved', 'rejected', 'changes_requested') then
    raise exception 'Décision administrative invalide.';
  end if;

  if v_note is not null and pg_catalog.char_length(v_note) > 2000 then
    raise exception 'Le commentaire administratif dépasse 2000 caractères.';
  end if;

  select * into v_request
  from public.assessment_score_correction_requests r
  where r.id = p_request_id
  for update;

  if not found then
    raise exception 'Demande de révision de note introuvable.';
  end if;

  if v_request.status not in ('pending', 'changes_requested') then
    raise exception 'Cette demande a déjà été traitée.';
  end if;

  if p_decision = 'changes_requested' then
    update public.assessment_score_correction_requests
    set status = 'changes_requested',
        reviewed_by = auth.uid(),
        reviewer_note = v_note,
        reviewed_at = now(),
        updated_at = now()
    where id = p_request_id;
    return;
  end if;

  if p_decision = 'rejected' then
    update public.assessment_score_correction_requests
    set status = 'rejected',
        reviewed_by = auth.uid(),
        reviewer_note = v_note,
        reviewed_at = now(),
        updated_at = now()
    where id = p_request_id;
    return;
  end if;

  if v_request.requested_by = auth.uid() then
    raise exception 'Un administrateur ne peut pas approuver sa propre demande.';
  end if;

  select * into v_assessment
  from public.assessments a
  where a.id = v_request.assessment_id
  for update;

  if not found or not v_assessment.published or not v_assessment.results_published then
    raise exception 'Les résultats de cette évaluation ne sont plus publiés.';
  end if;

  select * into v_result
  from public.assessment_results ar
  where ar.assessment_id = v_request.assessment_id
    and ar.student_id = v_request.student_id
  for update;

  if not found then
    raise exception 'Résultat introuvable.';
  end if;

  if v_result.score is distinct from v_request.base_score
     or v_result.comment is distinct from v_request.base_comment
     or v_result.assessment_version_id is distinct from v_request.base_version_id then
    raise exception 'Le résultat a changé depuis la demande. Une nouvelle demande est nécessaire.';
  end if;

  select v.max_score into v_max_score
  from public.assessment_versions v
  where v.id = v_result.assessment_version_id
    and v.assessment_id = v_request.assessment_id;

  if v_max_score is null then
    raise exception 'Barème de la version du résultat introuvable.';
  end if;

  if v_request.proposed_score < 0
     or v_request.proposed_score > v_max_score then
    raise exception 'La note proposée dépasse le barème de la version de cette évaluation (%).', v_max_score;
  end if;

  insert into public.assessment_result_revision_history (
    request_id, assessment_id, student_id, assessment_version_id,
    previous_score, previous_comment, new_score, new_comment,
    previous_graded_by, previous_graded_at, revised_by
  )
  values (
    v_request.id,
    v_request.assessment_id,
    v_request.student_id,
    v_result.assessment_version_id,
    v_result.score,
    v_result.comment,
    v_request.proposed_score,
    v_request.proposed_comment,
    v_result.graded_by,
    v_result.graded_at,
    auth.uid()
  );

  update public.assessment_results
  set score = v_request.proposed_score,
      comment = v_request.proposed_comment,
      graded_by = auth.uid(),
      graded_at = now()
  where assessment_id = v_request.assessment_id
    and student_id = v_request.student_id;

  update public.assessment_score_correction_requests
  set status = 'approved',
      reviewed_by = auth.uid(),
      reviewer_note = v_note,
      reviewed_at = now(),
      updated_at = now()
  where id = p_request_id;
end;
$function$;

revoke all on function public.save_assessment_result(uuid, uuid, numeric, text)
  from public, anon;
revoke all on function public.request_assessment_score_correction(uuid, uuid, text, numeric, text)
  from public, anon;
revoke all on function public.revise_assessment_score_correction_request(uuid, text, numeric, text)
  from public, anon;
revoke all on function public.review_assessment_score_correction(uuid, text, text)
  from public, anon;

grant execute on function public.save_assessment_result(uuid, uuid, numeric, text)
  to authenticated, service_role;
grant execute on function public.request_assessment_score_correction(uuid, uuid, text, numeric, text)
  to authenticated, service_role;
grant execute on function public.revise_assessment_score_correction_request(uuid, text, numeric, text)
  to authenticated, service_role;
grant execute on function public.review_assessment_score_correction(uuid, text, text)
  to authenticated, service_role;
