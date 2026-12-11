-- Persist in-progress assessment attempts and answer drafts.
-- New attempts are pinned to the version available when they start.
-- Existing submitted attempts and published results remain unchanged.

alter table public.assessment_attempts
  add column status text not null default 'submitted'
    check (status in ('in_progress', 'submitted')),
  add column started_at timestamptz not null default now();

alter table public.assessment_attempts
  alter column submitted_at drop not null,
  alter column submitted_at drop default;

create index assessment_attempts_status_idx
  on public.assessment_attempts (assessment_id, status);

-- Students may read their own in-progress draft responses, but never answer keys.
drop policy if exists assessment_responses_student_read on public.assessment_responses;
create policy assessment_responses_student_read
on public.assessment_responses
for select to authenticated
using (
  exists (
    select 1
    from public.assessment_attempts aa
    join public.assessments a on a.id = aa.assessment_id
    where aa.id = assessment_responses.attempt_id
      and aa.student_id = (select auth.uid())
      and (
        aa.status = 'in_progress'
        or (aa.status = 'submitted' and a.published and a.results_published)
      )
  )
);

-- Keep the exact version visible to the owner of an in-progress attempt,
-- even after an administrator publishes a corrected version.
drop policy if exists assessment_questions_read_access on public.assessment_questions;
create policy assessment_questions_read_access
on public.assessment_questions
for select to authenticated
using (
  exists (
    select 1
    from public.assessments a
    where a.id = assessment_questions.assessment_id
      and (
        public.current_user_is_admin()
        or public.is_assigned_teacher(a.course_id)
        or (
          a.published
          and assessment_questions.version_id = a.current_version_id
          and public.has_course_access(a.course_id)
        )
        or exists (
          select 1
          from public.assessment_attempts aa
          where aa.assessment_id = a.id
            and aa.assessment_version_id = assessment_questions.version_id
            and aa.student_id = (select auth.uid())
            and (
              aa.status = 'in_progress'
              or (aa.status = 'submitted' and a.results_published)
            )
        )
      )
  )
);

drop policy if exists assessment_options_read_access on public.assessment_options;
create policy assessment_options_read_access
on public.assessment_options
for select to authenticated
using (
  exists (
    select 1
    from public.assessment_questions q
    join public.assessments a on a.id = q.assessment_id
    where q.id = assessment_options.question_id
      and (
        public.current_user_is_admin()
        or public.is_assigned_teacher(a.course_id)
        or (
          a.published
          and q.version_id = a.current_version_id
          and public.has_course_access(a.course_id)
        )
        or exists (
          select 1
          from public.assessment_attempts aa
          where aa.assessment_id = a.id
            and aa.assessment_version_id = q.version_id
            and aa.student_id = (select auth.uid())
            and (
              aa.status = 'in_progress'
              or (aa.status = 'submitted' and a.results_published)
            )
        )
      )
  )
);

create or replace function public.start_assessment_attempt(p_assessment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_student uuid := auth.uid();
  v_role text;
  v_attempt public.assessment_attempts%rowtype;
  v_assessment public.assessments%rowtype;
  v_timezone text;
  v_responses jsonb;
begin
  if v_student is null then
    raise exception 'Connexion requise';
  end if;

  select p.role into v_role
  from public.profiles p
  where p.id = v_student;

  if v_role is distinct from 'student' then
    raise exception 'Seuls les comptes étudiants peuvent commencer une évaluation';
  end if;

  select aa.* into v_attempt
  from public.assessment_attempts aa
  where aa.assessment_id = p_assessment_id
    and aa.student_id = v_student
  for update;

  if found then
    if v_attempt.status = 'submitted' then
      raise exception 'Cette évaluation a déjà été soumise';
    end if;

    select a.* into v_assessment
    from public.assessments a
    where a.id = p_assessment_id
    for share;

    if not found or not v_assessment.published or v_assessment.results_published then
      raise exception 'Cette tentative ne peut plus être reprise';
    end if;

    select coalesce(
      pg_catalog.jsonb_agg(
        pg_catalog.jsonb_build_object(
          'question_id', r.question_id,
          'selected_option_ids', r.selected_option_ids,
          'written_answer', r.written_answer
        )
      ),
      '[]'::jsonb
    )
    into v_responses
    from public.assessment_responses r
    where r.attempt_id = v_attempt.id;

    return pg_catalog.jsonb_build_object(
      'attempt_id', v_attempt.id,
      'assessment_version_id', v_attempt.assessment_version_id,
      'status', v_attempt.status,
      'responses', v_responses,
      'submissions_paused', v_assessment.submissions_paused
    );
  end if;

  select a.* into v_assessment
  from public.assessments a
  where a.id = p_assessment_id
  for update;

  if not found or not v_assessment.published or v_assessment.results_published then
    raise exception 'Évaluation indisponible';
  end if;

  if v_assessment.submissions_paused then
    raise exception 'Les nouvelles tentatives sont temporairement suspendues pour correction.';
  end if;

  if v_assessment.current_version_id is null then
    raise exception 'La version publiée de cette évaluation est introuvable.';
  end if;

  if not exists (
    select 1 from public.enrollments e
    where e.course_id = v_assessment.course_id
      and e.student_id = v_student
      and e.status = 'active'
  ) then
    raise exception 'Inscription active requise';
  end if;

  select s.timezone_name into v_timezone
  from private.institution_settings s
  where s.singleton is true;

  if v_timezone is null
     or not exists (
       select 1 from pg_catalog.pg_timezone_names tz
       where tz.name = v_timezone
     ) then
    raise exception 'Le fuseau horaire institutionnel est invalide ou non configuré';
  end if;

  if v_assessment.due_date is not null
     and pg_catalog.now() >= ((v_assessment.due_date + 1)::timestamp at time zone v_timezone) then
    raise exception 'La date limite de cette évaluation est dépassée';
  end if;

  if exists (
    select 1 from public.assessment_results ar
    where ar.assessment_id = p_assessment_id
      and ar.student_id = v_student
  ) then
    raise exception 'Un résultat est déjà enregistré pour cette évaluation; contactez l’administration';
  end if;

  insert into public.assessment_attempts (
    assessment_id, student_id, assessment_version_id,
    status, started_at, submitted_at
  )
  values (
    p_assessment_id, v_student, v_assessment.current_version_id,
    'in_progress', now(), null
  )
  returning * into v_attempt;

  return pg_catalog.jsonb_build_object(
    'attempt_id', v_attempt.id,
    'assessment_version_id', v_attempt.assessment_version_id,
    'status', v_attempt.status,
    'responses', '[]'::jsonb,
    'submissions_paused', false
  );
end;
$function$;

create or replace function public.save_assessment_draft_answers(
  p_attempt_id uuid,
  p_answers jsonb
)
returns void
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_student uuid := auth.uid();
  v_attempt public.assessment_attempts%rowtype;
  v_assessment public.assessments%rowtype;
  v_version public.assessment_versions%rowtype;
  v_answer jsonb;
  v_question public.assessment_questions%rowtype;
  v_selected uuid[];
begin
  if v_student is null then
    raise exception 'Connexion requise';
  end if;

  select aa.* into v_attempt
  from public.assessment_attempts aa
  where aa.id = p_attempt_id
    and aa.student_id = v_student
  for update;

  if not found then
    raise exception 'Tentative introuvable';
  end if;

  if v_attempt.status <> 'in_progress' then
    raise exception 'Cette tentative est déjà soumise et verrouillée';
  end if;

  select a.* into v_assessment
  from public.assessments a
  where a.id = v_attempt.assessment_id
  for share;

  if not found or not v_assessment.published or v_assessment.results_published then
    raise exception 'Cette tentative n’accepte plus de brouillon';
  end if;

  select v.* into v_version
  from public.assessment_versions v
  where v.id = v_attempt.assessment_version_id
    and v.assessment_id = v_attempt.assessment_id;

  if not found then
    raise exception 'Version de tentative introuvable';
  end if;

  if pg_catalog.jsonb_typeof(p_answers) is distinct from 'array'
     or pg_catalog.jsonb_array_length(p_answers) > 100 then
    raise exception 'Format des réponses invalide';
  end if;

  for v_answer in
    select value from pg_catalog.jsonb_array_elements(p_answers)
  loop
    if pg_catalog.jsonb_typeof(v_answer) is distinct from 'object'
       or nullif(v_answer->>'question_id', '') is null then
      raise exception 'Format de réponse invalide';
    end if;

    select q.* into v_question
    from public.assessment_questions q
    where q.id = (v_answer->>'question_id')::uuid
      and q.assessment_id = v_attempt.assessment_id
      and q.version_id = v_attempt.assessment_version_id;

    if not found then
      raise exception 'Question invalide pour la version de cette tentative';
    end if;

    if v_question.question_type = 'multiple_choice' then
      if not v_version.allow_multiple_choice then
        raise exception 'Les choix multiples sont désactivés dans cette version';
      end if;

      if pg_catalog.jsonb_typeof(coalesce(v_answer->'selected_option_ids','[]'::jsonb)) is distinct from 'array' then
        raise exception 'Format des choix invalide';
      end if;

      select coalesce(pg_catalog.array_agg(distinct value::uuid order by value::uuid), '{}'::uuid[])
      into v_selected
      from pg_catalog.jsonb_array_elements_text(
        coalesce(v_answer->'selected_option_ids','[]'::jsonb)
      ) as selected(value);

      if exists (
        select 1
        from pg_catalog.unnest(v_selected) as selected_id(value)
        where not exists (
          select 1 from public.assessment_options o
          where o.id = selected_id.value
            and o.question_id = v_question.id
        )
      ) then
        raise exception 'Une proposition ne correspond pas à cette question';
      end if;

      insert into public.assessment_responses (
        attempt_id, question_id, selected_option_ids, written_answer
      )
      values (v_attempt.id, v_question.id, v_selected, null)
      on conflict (attempt_id, question_id) do update
      set selected_option_ids = excluded.selected_option_ids;
    else
      if not v_version.allow_written then
        raise exception 'Les réponses écrites sont désactivées dans cette version';
      end if;

      if pg_catalog.char_length(coalesce(v_answer->>'written_answer','')) > 10000 then
        raise exception 'La réponse écrite dépasse 10000 caractères';
      end if;

      insert into public.assessment_responses (
        attempt_id, question_id, selected_option_ids, written_answer
      )
      values (
        v_attempt.id,
        v_question.id,
        '{}'::uuid[],
        coalesce(v_answer->>'written_answer','')
      )
      on conflict (attempt_id, question_id) do update
      set written_answer = excluded.written_answer;
    end if;
  end loop;
end;
$function$;

create or replace function public.submit_assessment_answers(
  p_assessment_id uuid,
  p_answers jsonb
)
returns void
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_student uuid := auth.uid();
  v_role text;
  v_attempt public.assessment_attempts%rowtype;
  v_assessment public.assessments%rowtype;
  v_timezone text;
begin
  if v_student is null then
    raise exception 'Connexion requise';
  end if;

  select p.role into v_role
  from public.profiles p
  where p.id = v_student;

  if v_role is distinct from 'student' then
    raise exception 'Seuls les comptes étudiants peuvent soumettre une évaluation';
  end if;

  select aa.* into v_attempt
  from public.assessment_attempts aa
  where aa.assessment_id = p_assessment_id
    and aa.student_id = v_student
  for update;

  if not found then
    if exists (
      select 1 from public.assessments a
      where a.id = p_assessment_id
        and a.submissions_paused
    ) then
      raise exception 'Les nouvelles tentatives sont temporairement suspendues pour correction.';
    end if;

    perform public.start_assessment_attempt(p_assessment_id);

    select aa.* into v_attempt
    from public.assessment_attempts aa
    where aa.assessment_id = p_assessment_id
      and aa.student_id = v_student
    for update;
  end if;

  if v_attempt.status <> 'in_progress' then
    raise exception 'Cette évaluation a déjà été soumise';
  end if;

  select a.* into v_assessment
  from public.assessments a
  where a.id = p_assessment_id
  for share;

  if not found or not v_assessment.published or v_assessment.results_published then
    raise exception 'Évaluation indisponible';
  end if;

  select s.timezone_name into v_timezone
  from private.institution_settings s
  where s.singleton is true;

  if v_timezone is null
     or not exists (
       select 1 from pg_catalog.pg_timezone_names tz
       where tz.name = v_timezone
     ) then
    raise exception 'Le fuseau horaire institutionnel est invalide ou non configuré';
  end if;

  if v_assessment.due_date is not null
     and pg_catalog.now() >= ((v_assessment.due_date + 1)::timestamp at time zone v_timezone) then
    raise exception 'La date limite de cette évaluation est dépassée';
  end if;

  perform public.save_assessment_draft_answers(v_attempt.id, p_answers);

  if not exists (
    select 1
    from public.assessment_questions q
    where q.assessment_id = p_assessment_id
      and q.version_id = v_attempt.assessment_version_id
  ) then
    raise exception 'Cette version ne contient aucune question';
  end if;

  if exists (
    select 1
    from public.assessment_questions q
    where q.assessment_id = p_assessment_id
      and q.version_id = v_attempt.assessment_version_id
      and not exists (
        select 1 from public.assessment_responses r
        where r.attempt_id = v_attempt.id
          and r.question_id = q.id
      )
  ) then
    raise exception 'Toutes les questions doivent recevoir une réponse';
  end if;

  update public.assessment_responses r
  set points_awarded = case
    when (
      select coalesce(pg_catalog.array_agg(x order by x), '{}'::uuid[])
      from pg_catalog.unnest(k.correct_option_ids) as correct_id(x)
    ) = (
      select coalesce(pg_catalog.array_agg(x order by x), '{}'::uuid[])
      from pg_catalog.unnest(r.selected_option_ids) as selected_id(x)
    ) then q.points
    else 0
  end
  from public.assessment_questions q
  join public.assessment_answer_keys k on k.question_id = q.id
  where r.attempt_id = v_attempt.id
    and r.question_id = q.id
    and q.version_id = v_attempt.assessment_version_id
    and q.question_type = 'multiple_choice';

  update public.assessment_attempts
  set status = 'submitted',
      submitted_at = now()
  where id = v_attempt.id
    and status = 'in_progress';

  insert into public.assessment_results (
    assessment_id, student_id, score, comment, assessment_version_id
  )
  select
    p_assessment_id,
    v_student,
    case
      when exists (
        select 1 from public.assessment_responses r
        where r.attempt_id = v_attempt.id
          and r.points_awarded is null
      ) then null
      else coalesce(sum(r.points_awarded), 0)
    end,
    null,
    v_attempt.assessment_version_id
  from public.assessment_responses r
  where r.attempt_id = v_attempt.id;
end;
$function$;

create or replace function public.grade_assessment_written_response(
  p_response_id uuid,
  p_points numeric,
  p_feedback text default null
)
returns void
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_course uuid;
  v_question_points numeric;
  v_attempt uuid;
  v_assessment uuid;
  v_student uuid;
  v_attempt_status text;
  v_results_published boolean;
  v_assessment_published boolean;
begin
  if auth.uid() is null then
    raise exception 'Connexion requise';
  end if;

  select
    a.course_id,
    q.points,
    r.attempt_id,
    at.assessment_id,
    at.student_id,
    at.status,
    a.results_published,
    a.published
  into
    v_course,
    v_question_points,
    v_attempt,
    v_assessment,
    v_student,
    v_attempt_status,
    v_results_published,
    v_assessment_published
  from public.assessment_responses r
  join public.assessment_questions q on q.id = r.question_id
  join public.assessment_attempts at on at.id = r.attempt_id
  join public.assessments a on a.id = at.assessment_id
  where r.id = p_response_id
    and q.question_type = 'written'
  for share of a, at;

  if v_course is null then
    raise exception 'Réponse écrite introuvable';
  end if;

  if v_student = auth.uid() then
    raise exception 'Vous ne pouvez pas corriger votre propre réponse.'
      using errcode = '42501';
  end if;

  if v_attempt_status <> 'submitted' then
    raise exception 'La tentative doit être soumise avant sa correction.';
  end if;

  if not v_assessment_published then
    raise exception 'L’évaluation doit être publiée avant sa correction';
  end if;

  if v_results_published then
    raise exception 'Les résultats publiés sont verrouillés';
  end if;

  if not (
    public.current_user_is_admin()
    or public.is_assigned_teacher(v_course)
  ) then
    raise exception 'Correction réservée à l’enseignant affecté ou à l’administration'
      using errcode = '42501';
  end if;

  if p_points is null or p_points < 0 or p_points > v_question_points then
    raise exception 'La note doit être comprise entre 0 et %', v_question_points;
  end if;

  update public.assessment_responses
  set points_awarded = p_points,
      teacher_feedback = left(nullif(btrim(p_feedback), ''), 2000),
      graded_by = auth.uid(),
      graded_at = now()
  where id = p_response_id;

  update public.assessment_results ar
  set score = (
        select coalesce(sum(r.points_awarded), 0)
        from public.assessment_responses r
        where r.attempt_id = v_attempt
      ),
      graded_by = auth.uid(),
      graded_at = now()
  where ar.assessment_id = v_assessment
    and ar.student_id = v_student
    and not exists (
      select 1 from public.assessment_responses r
      where r.attempt_id = v_attempt
        and r.points_awarded is null
    );
end;
$function$;

-- Never publish results while a student still has an active in-progress attempt.
create or replace function private.prevent_results_publish_with_in_progress_attempts()
returns trigger
language plpgsql
security definer
set search_path to ''
as $function$
begin
  if new.results_published
     and not old.results_published
     and exists (
       select 1
       from public.assessment_attempts aa
       where aa.assessment_id = new.id
         and aa.status = 'in_progress'
     ) then
    raise exception 'Des élèves ont encore une tentative en cours. Attendez leur soumission avant de publier les résultats.';
  end if;

  return new;
end;
$function$;

revoke all on function private.prevent_results_publish_with_in_progress_attempts()
  from public, anon, authenticated;

drop trigger if exists prevent_results_publish_with_in_progress_attempts
  on public.assessments;
create trigger prevent_results_publish_with_in_progress_attempts
before update of results_published
on public.assessments
for each row
execute function private.prevent_results_publish_with_in_progress_attempts();

revoke all on function public.start_assessment_attempt(uuid) from public, anon;
revoke all on function public.save_assessment_draft_answers(uuid, jsonb) from public, anon;
revoke all on function public.submit_assessment_answers(uuid, jsonb) from public, anon;
revoke all on function public.grade_assessment_written_response(uuid, numeric, text) from public, anon;

grant execute on function public.start_assessment_attempt(uuid) to authenticated, service_role;
grant execute on function public.save_assessment_draft_answers(uuid, jsonb) to authenticated, service_role;
grant execute on function public.submit_assessment_answers(uuid, jsonb) to authenticated, service_role;
grant execute on function public.grade_assessment_written_response(uuid, numeric, text) to authenticated, service_role;
