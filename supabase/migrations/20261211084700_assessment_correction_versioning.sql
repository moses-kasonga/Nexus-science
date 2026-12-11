-- Phase 1: audited correction requests and immutable assessment versions.
-- Target: Staging only. Existing published attempts/results are backfilled to version 1.

create table public.assessment_versions (
  id uuid primary key default gen_random_uuid(),
  assessment_id uuid not null references public.assessments(id) on delete restrict,
  version_number integer not null check (version_number > 0),
  title text not null,
  description text,
  kind text not null check (kind in ('quiz', 'devoir', 'examen')),
  max_score numeric(6,2) not null check (max_score > 0),
  due_date date,
  allow_multiple_choice boolean not null,
  allow_written boolean not null,
  created_by uuid references auth.users(id) on delete set null,
  change_reason text,
  created_at timestamptz not null default now(),
  constraint assessment_versions_assessment_version_key unique (assessment_id, version_number),
  constraint assessment_versions_id_assessment_key unique (id, assessment_id),
  constraint assessment_versions_title_check check (
    char_length(btrim(title)) between 1 and 200
  )
);

alter table public.assessments
  add column current_version_id uuid,
  add column submissions_paused boolean not null default false,
  add column submissions_paused_at timestamptz,
  add column submissions_paused_by uuid references auth.users(id) on delete set null;

alter table public.assessment_questions
  add column version_id uuid;

alter table public.assessment_attempts
  add column assessment_version_id uuid;

alter table public.assessment_results
  add column assessment_version_id uuid;

-- Preserve all current published content and existing history as version 1.
insert into public.assessment_versions (
  assessment_id, version_number, title, description, kind, max_score,
  due_date, allow_multiple_choice, allow_written, created_by, change_reason
)
select
  a.id, 1, a.title, a.description, a.kind, a.max_score,
  a.due_date, a.allow_multiple_choice, a.allow_written,
  a.created_by, 'Version initiale créée lors de l’activation du versionnement.'
from public.assessments a
where a.published = true
  and not exists (
    select 1 from public.assessment_versions v
    where v.assessment_id = a.id
  );

update public.assessments a
set current_version_id = v.id
from public.assessment_versions v
where v.assessment_id = a.id
  and v.version_number = 1
  and a.published = true
  and a.current_version_id is null;

update public.assessment_questions q
set version_id = a.current_version_id
from public.assessments a
where a.id = q.assessment_id
  and a.published = true
  and q.version_id is null;

update public.assessment_attempts aa
set assessment_version_id = a.current_version_id
from public.assessments a
where a.id = aa.assessment_id
  and aa.assessment_version_id is null;

update public.assessment_results ar
set assessment_version_id = coalesce(
  (
    select aa.assessment_version_id
    from public.assessment_attempts aa
    where aa.assessment_id = ar.assessment_id
      and aa.student_id = ar.student_id
  ),
  a.current_version_id
)
from public.assessments a
where a.id = ar.assessment_id
  and ar.assessment_version_id is null;

do $$
begin
  if exists (
    select 1 from public.assessment_attempts
    where assessment_version_id is null
  ) then
    raise exception 'Backfill incomplet : une tentative ne possède pas de version.';
  end if;
  if exists (
    select 1 from public.assessment_results
    where assessment_version_id is null
  ) then
    raise exception 'Backfill incomplet : un résultat ne possède pas de version.';
  end if;
end;
$$;

alter table public.assessment_attempts
  alter column assessment_version_id set not null;

alter table public.assessment_results
  alter column assessment_version_id set not null;

alter table public.assessments
  add constraint assessments_current_version_fkey
  foreign key (current_version_id, id)
  references public.assessment_versions (id, assessment_id)
  on delete restrict;

alter table public.assessment_questions
  add constraint assessment_questions_version_fkey
  foreign key (version_id, assessment_id)
  references public.assessment_versions (id, assessment_id)
  on delete restrict;

alter table public.assessment_attempts
  add constraint assessment_attempts_version_fkey
  foreign key (assessment_version_id, assessment_id)
  references public.assessment_versions (id, assessment_id)
  on delete restrict;

alter table public.assessment_results
  add constraint assessment_results_version_fkey
  foreign key (assessment_version_id, assessment_id)
  references public.assessment_versions (id, assessment_id)
  on delete restrict;

create index assessment_questions_version_position_idx
  on public.assessment_questions (version_id, position);

create index assessment_attempts_version_idx
  on public.assessment_attempts (assessment_version_id);

create index assessment_correction_request_placeholder_idx
  on public.assessments (submissions_paused)
  where submissions_paused = true;

create table public.assessment_correction_requests (
  id uuid primary key default gen_random_uuid(),
  assessment_id uuid not null references public.assessments(id) on delete restrict,
  base_version_id uuid not null,
  requested_by uuid not null references auth.users(id) on delete restrict,
  reason text not null check (char_length(btrim(reason)) between 3 and 1000),
  change_summary text not null check (char_length(btrim(change_summary)) between 3 and 2000),
  proposed_content jsonb not null,
  pause_submissions boolean not null default false,
  status text not null default 'pending'
    check (status in ('pending', 'changes_requested', 'approved', 'rejected')),
  reviewed_by uuid references auth.users(id) on delete set null,
  reviewer_note text,
  reviewed_at timestamptz,
  applied_version_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint assessment_correction_requests_base_version_fkey
    foreign key (base_version_id, assessment_id)
    references public.assessment_versions (id, assessment_id)
    on delete restrict,
  constraint assessment_correction_requests_applied_version_fkey
    foreign key (applied_version_id, assessment_id)
    references public.assessment_versions (id, assessment_id)
    on delete restrict,
  constraint assessment_correction_requests_reviewer_note_check
    check (reviewer_note is null or char_length(reviewer_note) <= 2000)
);

create unique index assessment_correction_requests_one_open_idx
  on public.assessment_correction_requests (assessment_id)
  where status in ('pending', 'changes_requested');

create index assessment_correction_requests_status_created_idx
  on public.assessment_correction_requests (status, created_at desc);

create table private.assessment_correction_apply_context (
  transaction_id bigint not null,
  assessment_id uuid not null,
  actor_id uuid,
  operation text not null,
  created_at timestamptz not null default now(),
  primary key (transaction_id, assessment_id)
);

revoke all on table private.assessment_correction_apply_context
  from public, anon, authenticated;

-- Validate the complete proposed version before accepting or applying it.
create or replace function private.validate_assessment_correction_payload(p_payload jsonb)
returns void
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_question jsonb;
  v_question_type text;
  v_option_count integer;
  v_index integer;
  v_question_points numeric;
  v_total_points numeric := 0;
  v_max_score numeric;
  v_title text;
  v_kind text;
begin
  if pg_catalog.jsonb_typeof(p_payload) is distinct from 'object' then
    raise exception 'Le contenu proposé doit être un objet JSON.';
  end if;

  v_title := nullif(pg_catalog.btrim(p_payload->>'title'), '');
  if v_title is null or pg_catalog.char_length(v_title) > 200 then
    raise exception 'Le titre doit contenir entre 1 et 200 caractères.';
  end if;

  v_kind := p_payload->>'kind';
  if v_kind not in ('quiz', 'devoir', 'examen') then
    raise exception 'Type d’évaluation invalide.';
  end if;

  if nullif(p_payload->>'max_score', '') is null then
    raise exception 'Le barème maximal est obligatoire.';
  end if;

  v_max_score := (p_payload->>'max_score')::numeric;
  if v_max_score <= 0 or v_max_score > 9999.99 then
    raise exception 'Le barème maximal doit être compris entre 0 et 9999,99.';
  end if;

  if pg_catalog.jsonb_typeof(p_payload->'allow_multiple_choice') is distinct from 'boolean'
     or pg_catalog.jsonb_typeof(p_payload->'allow_written') is distinct from 'boolean' then
    raise exception 'Les modes de réponse doivent être explicitement définis.';
  end if;

  if p_payload ? 'description'
     and p_payload->'description' <> 'null'::jsonb
     and pg_catalog.char_length(p_payload->>'description') > 10000 then
    raise exception 'La description dépasse 10000 caractères.';
  end if;

  if p_payload ? 'due_date'
     and p_payload->'due_date' <> 'null'::jsonb
     and nullif(p_payload->>'due_date', '') is not null then
    perform (p_payload->>'due_date')::date;
  end if;

  if pg_catalog.jsonb_typeof(p_payload->'questions') is distinct from 'array'
     or pg_catalog.jsonb_array_length(p_payload->'questions') < 1
     or pg_catalog.jsonb_array_length(p_payload->'questions') > 100 then
    raise exception 'La version doit contenir entre 1 et 100 questions.';
  end if;

  for v_question in
    select value
    from pg_catalog.jsonb_array_elements(p_payload->'questions') as question(value)
  loop
    if pg_catalog.jsonb_typeof(v_question) is distinct from 'object' then
      raise exception 'Une question proposée est invalide.';
    end if;

    if nullif(pg_catalog.btrim(v_question->>'prompt'), '') is null
       or pg_catalog.char_length(v_question->>'prompt') > 5000 then
      raise exception 'Chaque énoncé doit contenir entre 1 et 5000 caractères.';
    end if;

    v_question_type := v_question->>'question_type';
    if v_question_type not in ('multiple_choice', 'written') then
      raise exception 'Type de question invalide.';
    end if;

    if nullif(v_question->>'points', '') is null then
      raise exception 'Le nombre de points de chaque question est obligatoire.';
    end if;

    v_question_points := (v_question->>'points')::numeric;
    if v_question_points <= 0 or v_question_points > v_max_score then
      raise exception 'Le nombre de points d’une question est hors limites.';
    end if;
    v_total_points := v_total_points + v_question_points;

    if v_question_type = 'multiple_choice' then
      if (p_payload->>'allow_multiple_choice')::boolean is not true then
        raise exception 'Les choix multiples sont désactivés dans cette version.';
      end if;

      if pg_catalog.jsonb_typeof(v_question->'options') is distinct from 'array' then
        raise exception 'Les propositions d’une question à choix multiples sont invalides.';
      end if;

      v_option_count := pg_catalog.jsonb_array_length(v_question->'options');
      if v_option_count < 2 or v_option_count > 20 then
        raise exception 'Chaque question à choix multiples doit avoir entre 2 et 20 propositions.';
      end if;

      if exists (
        select 1
        from pg_catalog.jsonb_array_elements_text(v_question->'options') as option_item(value)
        where nullif(pg_catalog.btrim(value), '') is null
           or pg_catalog.char_length(value) > 2000
      ) then
        raise exception 'Chaque proposition doit contenir entre 1 et 2000 caractères.';
      end if;

      if pg_catalog.jsonb_typeof(v_question->'correct_option_indexes') is distinct from 'array'
         or pg_catalog.jsonb_array_length(v_question->'correct_option_indexes') < 1 then
        raise exception 'Sélectionnez au moins une bonne réponse.';
      end if;

      for v_index in
        select value::integer
        from pg_catalog.jsonb_array_elements_text(v_question->'correct_option_indexes') as correct_item(value)
      loop
        if v_index < 0 or v_index >= v_option_count then
          raise exception 'Une bonne réponse désigne une proposition inexistante.';
        end if;
      end loop;
    else
      if (p_payload->>'allow_written')::boolean is not true then
        raise exception 'Les réponses écrites sont désactivées dans cette version.';
      end if;
      if v_question ? 'expected_text'
         and v_question->'expected_text' <> 'null'::jsonb
         and pg_catalog.char_length(v_question->>'expected_text') > 5000 then
        raise exception 'La réponse attendue dépasse 5000 caractères.';
      end if;
    end if;

    if v_question ? 'explanation'
       and v_question->'explanation' <> 'null'::jsonb
       and pg_catalog.char_length(v_question->>'explanation') > 5000 then
      raise exception 'L’explication dépasse 5000 caractères.';
    end if;
  end loop;

  if v_total_points > v_max_score then
    raise exception 'La somme des points des questions dépasse le barème maximal.';
  end if;
end;
$function$;

revoke all on function private.validate_assessment_correction_payload(jsonb)
  from public, anon, authenticated;

-- All published assessment content is immutable outside an approved correction RPC.
create or replace function public.validate_assessment_publication()
returns trigger
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_has_history boolean;
  v_authorized_correction boolean := false;
begin
  if tg_op = 'INSERT' then
    if new.published or new.results_published then
      raise exception
        'Créez d’abord l’évaluation comme brouillon, puis publiez-la après validation';
    end if;
    return new;
  end if;

  select exists (
    select 1
    from private.assessment_correction_apply_context c
    where c.transaction_id = pg_catalog.txid_current()
      and c.assessment_id = old.id
      and c.actor_id is not distinct from auth.uid()
  )
  into v_authorized_correction;

  if old.results_published and not new.results_published then
    raise exception 'La publication des résultats ne peut pas être rétractée';
  end if;

  if new.results_published and not new.published then
    raise exception 'Publiez d’abord l’évaluation avant ses résultats';
  end if;

  if old.published and row(
    new.course_id,
    new.title,
    new.description,
    new.kind,
    new.max_score,
    new.due_date,
    new.allow_multiple_choice,
    new.allow_written,
    new.published,
    new.current_version_id,
    new.submissions_paused
  ) is distinct from row(
    old.course_id,
    old.title,
    old.description,
    old.kind,
    old.max_score,
    old.due_date,
    old.allow_multiple_choice,
    old.allow_written,
    old.published,
    old.current_version_id,
    old.submissions_paused
  ) and not v_authorized_correction then
    raise exception
      'Une évaluation publiée ne peut être modifiée que par une correction validée par l’administration'
      using errcode = '42501';
  end if;

  select
    exists (
      select 1 from public.assessment_attempts aa
      where aa.assessment_id = old.id
    )
    or exists (
      select 1 from public.assessment_results ar
      where ar.assessment_id = old.id
    )
  into v_has_history;

  if v_has_history and row(
    new.course_id,
    new.title,
    new.description,
    new.kind,
    new.max_score,
    new.due_date,
    new.allow_multiple_choice,
    new.allow_written,
    new.published
  ) is distinct from row(
    old.course_id,
    old.title,
    old.description,
    old.kind,
    old.max_score,
    old.due_date,
    old.allow_multiple_choice,
    old.allow_written,
    old.published
  ) and not v_authorized_correction then
    raise exception
      'La définition et les paramètres de cette évaluation sont verrouillés après réception de tentatives ou de résultats';
  end if;

  if old.published and (
    new.allow_multiple_choice is distinct from old.allow_multiple_choice
    or new.allow_written is distinct from old.allow_written
  ) and not v_authorized_correction then
    raise exception
      'Les modes de réponse ne peuvent plus être modifiés après publication';
  end if;

  if new.published and not old.published then
    if not exists (
      select 1 from public.assessment_questions q
      where q.assessment_id = new.id
        and q.version_id is null
    ) then
      raise exception
        'Ajoutez au moins une question avant de publier l’évaluation';
    end if;

    if exists (
      select 1
      from public.assessment_questions q
      where q.assessment_id = new.id
        and q.version_id is null
        and (
          (
            q.question_type = 'multiple_choice'
            and (
              not new.allow_multiple_choice
              or (
                select count(*) from public.assessment_options o
                where o.question_id = q.id
              ) < 2
              or not exists (
                select 1 from public.assessment_answer_keys k
                where k.question_id = q.id
                  and pg_catalog.cardinality(k.correct_option_ids) > 0
              )
            )
          )
          or (
            q.question_type = 'written'
            and not new.allow_written
          )
        )
    ) then
      raise exception
        'Certaines questions sont incomplètes ou leur type de réponse est désactivé';
    end if;
  end if;

  if new.results_published and not old.results_published then
    if exists (
      select 1
      from public.assessment_responses r
      join public.assessment_attempts aa on aa.id = r.attempt_id
      where aa.assessment_id = new.id
        and r.points_awarded is null
    ) then
      raise exception
        'Corrigez toutes les réponses écrites avant de publier les résultats';
    end if;
  end if;

  return new;
end;
$function$;

-- Create the initial immutable version at first publication.
create or replace function private.capture_initial_assessment_version()
returns trigger
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_version_id uuid;
begin
  if new.published and not old.published and new.current_version_id is null then
    insert into public.assessment_versions (
      assessment_id, version_number, title, description, kind, max_score,
      due_date, allow_multiple_choice, allow_written, created_by, change_reason
    )
    values (
      new.id, 1, new.title, new.description, new.kind, new.max_score,
      new.due_date, new.allow_multiple_choice, new.allow_written,
      coalesce(new.created_by, auth.uid()),
      'Version initiale créée lors de la première publication.'
    )
    returning id into v_version_id;

    insert into private.assessment_correction_apply_context (
      transaction_id, assessment_id, actor_id, operation
    )
    values (pg_catalog.txid_current(), new.id, auth.uid(), 'initial_publication')
    on conflict (transaction_id, assessment_id) do nothing;

    update public.assessment_questions
    set version_id = v_version_id
    where assessment_id = new.id
      and version_id is null;

    update public.assessments
    set current_version_id = v_version_id
    where id = new.id;

    delete from private.assessment_correction_apply_context
    where transaction_id = pg_catalog.txid_current()
      and assessment_id = new.id;
  end if;

  return new;
end;
$function$;

revoke all on function private.capture_initial_assessment_version()
  from public, anon, authenticated;

drop trigger if exists capture_initial_assessment_version on public.assessments;
create trigger capture_initial_assessment_version
after update of published on public.assessments
for each row
when (old.published is distinct from new.published and new.published is true)
execute function private.capture_initial_assessment_version();

-- Prevent attempts from being attached to a stale or paused version.
create or replace function private.bind_assessment_attempt_version()
returns trigger
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_current_version uuid;
  v_published boolean;
  v_paused boolean;
  v_results_published boolean;
begin
  select a.current_version_id, a.published, a.submissions_paused, a.results_published
  into v_current_version, v_published, v_paused, v_results_published
  from public.assessments a
  where a.id = new.assessment_id
  for share;

  if not found or not v_published or v_results_published then
    raise exception 'Évaluation indisponible';
  end if;

  if v_paused then
    raise exception 'Les soumissions sont temporairement suspendues pour correction.';
  end if;

  if v_current_version is null then
    raise exception 'La version publiée de cette évaluation est introuvable.';
  end if;

  if new.assessment_version_id is null then
    new.assessment_version_id := v_current_version;
  elsif new.assessment_version_id is distinct from v_current_version then
    raise exception 'La tentative doit utiliser la version actuellement publiée.';
  end if;

  return new;
end;
$function$;

revoke all on function private.bind_assessment_attempt_version()
  from public, anon, authenticated;

drop trigger if exists bind_assessment_attempt_version on public.assessment_attempts;
create trigger bind_assessment_attempt_version
before insert on public.assessment_attempts
for each row execute function private.bind_assessment_attempt_version();

-- Ensure every response belongs to the exact version attached to its attempt.
create or replace function private.enforce_response_question_version()
returns trigger
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_attempt_version uuid;
  v_question_version uuid;
begin
  select aa.assessment_version_id into v_attempt_version
  from public.assessment_attempts aa
  where aa.id = new.attempt_id;

  select q.version_id into v_question_version
  from public.assessment_questions q
  where q.id = new.question_id;

  if v_attempt_version is null or v_question_version is null
     or v_attempt_version is distinct from v_question_version then
    raise exception 'La question ne correspond pas à la version de cette tentative.';
  end if;

  return new;
end;
$function$;

revoke all on function private.enforce_response_question_version()
  from public, anon, authenticated;

drop trigger if exists enforce_response_question_version on public.assessment_responses;
create trigger enforce_response_question_version
before insert or update of attempt_id, question_id on public.assessment_responses
for each row execute function private.enforce_response_question_version();

-- Bind manually recorded or automatically calculated results to their attempt version.
create or replace function private.bind_assessment_result_version()
returns trigger
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_attempt_version uuid;
  v_current_version uuid;
begin
  select aa.assessment_version_id into v_attempt_version
  from public.assessment_attempts aa
  where aa.assessment_id = new.assessment_id
    and aa.student_id = new.student_id;

  select a.current_version_id into v_current_version
  from public.assessments a
  where a.id = new.assessment_id;

  if v_attempt_version is not null then
    if new.assessment_version_id is null then
      new.assessment_version_id := v_attempt_version;
    elsif new.assessment_version_id is distinct from v_attempt_version then
      raise exception 'Le résultat doit conserver la version de la tentative.';
    end if;
  else
    if v_current_version is null then
      raise exception 'La version de cette évaluation est introuvable.';
    end if;
    if new.assessment_version_id is null then
      new.assessment_version_id := v_current_version;
    elsif new.assessment_version_id is distinct from v_current_version then
      raise exception 'Le résultat manuel doit être associé à la version actuelle.';
    end if;
  end if;

  return new;
end;
$function$;

revoke all on function private.bind_assessment_result_version()
  from public, anon, authenticated;

drop trigger if exists bind_assessment_result_version on public.assessment_results;
create trigger bind_assessment_result_version
before insert or update of assessment_id, student_id, assessment_version_id
on public.assessment_results
for each row execute function private.bind_assessment_result_version();

alter table public.assessment_versions enable row level security;
alter table public.assessment_correction_requests enable row level security;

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
        )
      )
  )
);

create policy assessment_correction_requests_read_owner_or_admin
on public.assessment_correction_requests
for select to authenticated
using (
  requested_by = (select auth.uid())
  or public.current_user_is_admin()
);

-- Students can read only questions/options from the currently published version.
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
      )
  )
);

-- Request payload shape:
-- {
--   title, description, kind, max_score, due_date,
--   allow_multiple_choice, allow_written,
--   questions: [{
--     prompt, question_type, points, position,
--     options: ["..."], correct_option_indexes: [0],
--     expected_text, explanation
--   }]
-- }
create or replace function public.request_assessment_correction(
  p_assessment_id uuid,
  p_reason text,
  p_change_summary text,
  p_proposed_content jsonb,
  p_pause_submissions boolean default false
)
returns uuid
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_assessment public.assessments%rowtype;
  v_request_id uuid;
begin
  if auth.uid() is null then
    raise exception 'Connexion requise';
  end if;

  select * into v_assessment
  from public.assessments a
  where a.id = p_assessment_id
  for update;

  if not found then
    raise exception 'Évaluation introuvable';
  end if;

  if not (
    public.current_user_is_admin()
    or public.is_assigned_teacher(v_assessment.course_id)
  ) then
    raise exception 'Seul l’enseignant affecté ou l’administration peut demander une correction.'
      using errcode = '42501';
  end if;

  if not v_assessment.published or v_assessment.current_version_id is null then
    raise exception 'Seules les évaluations publiées peuvent faire l’objet d’une demande de correction.';
  end if;

  if v_assessment.results_published then
    raise exception 'Les résultats sont déjà publiés. Utilisez la procédure distincte de révision des notes.';
  end if;

  if nullif(pg_catalog.btrim(p_reason), '') is null
     or pg_catalog.char_length(pg_catalog.btrim(p_reason)) < 3
     or pg_catalog.char_length(p_reason) > 1000 then
    raise exception 'Le motif doit contenir entre 3 et 1000 caractères.';
  end if;

  if nullif(pg_catalog.btrim(p_change_summary), '') is null
     or pg_catalog.char_length(pg_catalog.btrim(p_change_summary)) < 3
     or pg_catalog.char_length(p_change_summary) > 2000 then
    raise exception 'Le résumé de la correction doit contenir entre 3 et 2000 caractères.';
  end if;

  if exists (
    select 1 from public.assessment_correction_requests r
    where r.assessment_id = p_assessment_id
      and r.status in ('pending', 'changes_requested')
  ) then
    raise exception 'Une demande de correction est déjà en cours pour cette évaluation.';
  end if;

  perform private.validate_assessment_correction_payload(p_proposed_content);

  insert into public.assessment_correction_requests (
    assessment_id, base_version_id, requested_by, reason, change_summary,
    proposed_content, pause_submissions
  )
  values (
    p_assessment_id, v_assessment.current_version_id, auth.uid(),
    pg_catalog.btrim(p_reason), pg_catalog.btrim(p_change_summary),
    p_proposed_content, coalesce(p_pause_submissions, false)
  )
  returning id into v_request_id;

  if coalesce(p_pause_submissions, false) is distinct from v_assessment.submissions_paused then
    insert into private.assessment_correction_apply_context (
      transaction_id, assessment_id, actor_id, operation
    )
    values (pg_catalog.txid_current(), p_assessment_id, auth.uid(), 'request_pause');

    update public.assessments
    set submissions_paused = coalesce(p_pause_submissions, false),
        submissions_paused_at = case when p_pause_submissions then now() else null end,
        submissions_paused_by = case when p_pause_submissions then auth.uid() else null end
    where id = p_assessment_id;

    delete from private.assessment_correction_apply_context
    where transaction_id = pg_catalog.txid_current()
      and assessment_id = p_assessment_id;
  end if;

  return v_request_id;
end;
$function$;

create or replace function public.revise_assessment_correction_request(
  p_request_id uuid,
  p_reason text,
  p_change_summary text,
  p_proposed_content jsonb,
  p_pause_submissions boolean default true
)
returns void
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_request public.assessment_correction_requests%rowtype;
  v_assessment public.assessments%rowtype;
begin
  if auth.uid() is null then
    raise exception 'Connexion requise';
  end if;

  select * into v_request
  from public.assessment_correction_requests r
  where r.id = p_request_id
  for update;

  if not found then
    raise exception 'Demande de correction introuvable';
  end if;

  if v_request.requested_by <> auth.uid()
     and not public.current_user_is_admin() then
    raise exception 'Vous ne pouvez pas modifier cette demande.'
      using errcode = '42501';
  end if;

  if v_request.status <> 'changes_requested' then
    raise exception 'Cette demande ne nécessite pas de modification.';
  end if;

  select * into v_assessment
  from public.assessments a
  where a.id = v_request.assessment_id
  for update;

  if not found or v_assessment.current_version_id is distinct from v_request.base_version_id then
    raise exception 'La version de base a changé. Créez une nouvelle demande.';
  end if;

  if v_assessment.results_published then
    raise exception 'Les résultats sont déjà publiés. Utilisez la procédure distincte de révision des notes.';
  end if;

  if nullif(pg_catalog.btrim(p_reason), '') is null
     or pg_catalog.char_length(pg_catalog.btrim(p_reason)) not between 3 and 1000
     or nullif(pg_catalog.btrim(p_change_summary), '') is null
     or pg_catalog.char_length(pg_catalog.btrim(p_change_summary)) not between 3 and 2000 then
    raise exception 'Le motif ou le résumé de la correction est invalide.';
  end if;

  perform private.validate_assessment_correction_payload(p_proposed_content);

  update public.assessment_correction_requests
  set reason = pg_catalog.btrim(p_reason),
      change_summary = pg_catalog.btrim(p_change_summary),
      proposed_content = p_proposed_content,
      pause_submissions = coalesce(p_pause_submissions, true),
      status = 'pending',
      reviewed_by = null,
      reviewer_note = null,
      reviewed_at = null,
      updated_at = now()
  where id = p_request_id;

  if v_assessment.submissions_paused is distinct from coalesce(p_pause_submissions, true) then
    insert into private.assessment_correction_apply_context (
      transaction_id, assessment_id, actor_id, operation
    )
    values (pg_catalog.txid_current(), v_assessment.id, auth.uid(), 'revise_pause');

    update public.assessments
    set submissions_paused = coalesce(p_pause_submissions, true),
        submissions_paused_at = case when p_pause_submissions then now() else null end,
        submissions_paused_by = case when p_pause_submissions then auth.uid() else null end
    where id = v_assessment.id;

    delete from private.assessment_correction_apply_context
    where transaction_id = pg_catalog.txid_current()
      and assessment_id = v_assessment.id;
  end if;
end;
$function$;

create or replace function public.review_assessment_correction(
  p_request_id uuid,
  p_decision text,
  p_admin_note text default null
)
returns uuid
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_request public.assessment_correction_requests%rowtype;
  v_assessment public.assessments%rowtype;
  v_version_id uuid;
  v_next_version integer;
  v_question jsonb;
  v_question_id uuid;
  v_option_ids uuid[];
  v_correct_ids uuid[];
  v_index integer;
  v_position integer;
  v_admin_note text := nullif(pg_catalog.btrim(p_admin_note), '');
begin
  if auth.uid() is null or not public.current_user_is_admin() then
    raise exception 'Validation réservée à l’administration.'
      using errcode = '42501';
  end if;

  if p_decision not in ('approved', 'rejected', 'changes_requested') then
    raise exception 'Décision administrative invalide.';
  end if;

  if v_admin_note is not null and pg_catalog.char_length(v_admin_note) > 2000 then
    raise exception 'Le commentaire administratif dépasse 2000 caractères.';
  end if;

  select * into v_request
  from public.assessment_correction_requests r
  where r.id = p_request_id
  for update;

  if not found then
    raise exception 'Demande de correction introuvable';
  end if;

  if v_request.status not in ('pending', 'changes_requested') then
    raise exception 'Cette demande a déjà été traitée.';
  end if;

  select * into v_assessment
  from public.assessments a
  where a.id = v_request.assessment_id
  for update;

  if not found then
    raise exception 'Évaluation introuvable';
  end if;

  if v_assessment.current_version_id is distinct from v_request.base_version_id then
    raise exception 'La version de base a changé. Cette demande doit être réexaminée.';
  end if;

  if p_decision = 'changes_requested' then
    update public.assessment_correction_requests
    set status = 'changes_requested',
        reviewed_by = auth.uid(),
        reviewer_note = v_admin_note,
        reviewed_at = now(),
        updated_at = now()
    where id = p_request_id;
    return null;
  end if;

  if p_decision = 'rejected' then
    update public.assessment_correction_requests
    set status = 'rejected',
        reviewed_by = auth.uid(),
        reviewer_note = v_admin_note,
        reviewed_at = now(),
        updated_at = now()
    where id = p_request_id;

    if v_assessment.submissions_paused then
      insert into private.assessment_correction_apply_context (
        transaction_id, assessment_id, actor_id, operation
      )
      values (pg_catalog.txid_current(), v_assessment.id, auth.uid(), 'reject_resume');

      update public.assessments
      set submissions_paused = false,
          submissions_paused_at = null,
          submissions_paused_by = null
      where id = v_assessment.id;

      delete from private.assessment_correction_apply_context
      where transaction_id = pg_catalog.txid_current()
        and assessment_id = v_assessment.id;
    end if;

    return null;
  end if;

  if v_assessment.results_published then
    raise exception 'Les résultats sont déjà publiés. Une révision des notes est requise, pas une nouvelle version de l’évaluation.';
  end if;

  perform private.validate_assessment_correction_payload(v_request.proposed_content);

  select coalesce(max(version_number), 0) + 1
  into v_next_version
  from public.assessment_versions
  where assessment_id = v_assessment.id;

  insert into public.assessment_versions (
    assessment_id, version_number, title, description, kind, max_score,
    due_date, allow_multiple_choice, allow_written, created_by, change_reason
  )
  values (
    v_assessment.id,
    v_next_version,
    pg_catalog.btrim(v_request.proposed_content->>'title'),
    nullif(v_request.proposed_content->>'description', ''),
    v_request.proposed_content->>'kind',
    (v_request.proposed_content->>'max_score')::numeric,
    nullif(v_request.proposed_content->>'due_date', '')::date,
    (v_request.proposed_content->>'allow_multiple_choice')::boolean,
    (v_request.proposed_content->>'allow_written')::boolean,
    auth.uid(),
    v_request.change_summary
  )
  returning id into v_version_id;

  for v_question in
    select value
    from pg_catalog.jsonb_array_elements(v_request.proposed_content->'questions') as question(value)
  loop
    v_position := coalesce(nullif(v_question->>'position', '')::integer, 0);

    insert into public.assessment_questions (
      assessment_id, version_id, prompt, question_type, points, position
    )
    values (
      v_assessment.id,
      v_version_id,
      pg_catalog.btrim(v_question->>'prompt'),
      v_question->>'question_type',
      (v_question->>'points')::numeric,
      v_position
    )
    returning id into v_question_id;

    if v_question->>'question_type' = 'multiple_choice' then
      with option_values as (
        select label, (ordinality - 1)::integer as position
        from pg_catalog.jsonb_array_elements_text(v_question->'options')
          with ordinality as option_item(label, ordinality)
      ),
      inserted_options as (
        insert into public.assessment_options (question_id, label, position)
        select v_question_id, label, position
        from option_values
        returning id, position
      )
      select coalesce(pg_catalog.array_agg(id order by position), '{}'::uuid[])
      into v_option_ids
      from inserted_options;

      v_correct_ids := '{}'::uuid[];

      for v_index in
        select value::integer + 1
        from pg_catalog.jsonb_array_elements_text(v_question->'correct_option_indexes') as correct_item(value)
      loop
        v_correct_ids := pg_catalog.array_append(v_correct_ids, v_option_ids[v_index]);
      end loop;

      insert into public.assessment_answer_keys (
        question_id, correct_option_ids, expected_text, explanation
      )
      values (
        v_question_id,
        v_correct_ids,
        null,
        nullif(v_question->>'explanation', '')
      );
    else
      insert into public.assessment_answer_keys (
        question_id, correct_option_ids, expected_text, explanation
      )
      values (
        v_question_id,
        '{}'::uuid[],
        nullif(v_question->>'expected_text', ''),
        nullif(v_question->>'explanation', '')
      );
    end if;
  end loop;

  insert into private.assessment_correction_apply_context (
    transaction_id, assessment_id, actor_id, operation
  )
  values (pg_catalog.txid_current(), v_assessment.id, auth.uid(), 'approved_correction');

  update public.assessments
  set title = pg_catalog.btrim(v_request.proposed_content->>'title'),
      description = nullif(v_request.proposed_content->>'description', ''),
      kind = v_request.proposed_content->>'kind',
      max_score = (v_request.proposed_content->>'max_score')::numeric,
      due_date = nullif(v_request.proposed_content->>'due_date', '')::date,
      allow_multiple_choice = (v_request.proposed_content->>'allow_multiple_choice')::boolean,
      allow_written = (v_request.proposed_content->>'allow_written')::boolean,
      current_version_id = v_version_id,
      submissions_paused = false,
      submissions_paused_at = null,
      submissions_paused_by = null,
      updated_at = now()
  where id = v_assessment.id;

  delete from private.assessment_correction_apply_context
  where transaction_id = pg_catalog.txid_current()
    and assessment_id = v_assessment.id;

  update public.assessment_correction_requests
  set status = 'approved',
      reviewed_by = auth.uid(),
      reviewer_note = v_admin_note,
      reviewed_at = now(),
      applied_version_id = v_version_id,
      updated_at = now()
  where id = p_request_id;

  return v_version_id;
end;
$function$;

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

-- Lock student submission against the current version and pause flag.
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
  v_attempt uuid;
  v_assessment public.assessments%rowtype;
  v_timezone text;
  v_answer jsonb;
  v_question public.assessment_questions%rowtype;
  v_selected uuid[];
  v_correct uuid[];
  v_awarded numeric(6,2);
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

  select a.* into v_assessment
  from public.assessments a
  where a.id = p_assessment_id
  for share;

  if not found or not v_assessment.published then
    raise exception 'Évaluation indisponible';
  end if;

  if v_assessment.submissions_paused then
    raise exception 'Les soumissions sont temporairement suspendues pour correction.';
  end if;

  if v_assessment.current_version_id is null then
    raise exception 'La version publiée de cette évaluation est introuvable.';
  end if;

  if v_assessment.results_published then
    raise exception 'La soumission est fermée car les résultats de cette évaluation ont été publiés';
  end if;

  select s.timezone_name into v_timezone
  from private.institution_settings s
  where s.singleton is true;

  if v_timezone is null
     or not exists (
       select 1
       from pg_catalog.pg_timezone_names tz
       where tz.name = v_timezone
     ) then
    raise exception 'Le fuseau horaire institutionnel est invalide ou non configuré';
  end if;

  if v_assessment.due_date is not null
     and pg_catalog.now() >= (
       (v_assessment.due_date + 1)::timestamp at time zone v_timezone
     ) then
    raise exception 'La date limite de cette évaluation est dépassée';
  end if;

  if not exists (
    select 1 from public.enrollments e
    where e.course_id = v_assessment.course_id
      and e.student_id = v_student
      and e.status = 'active'
  ) then
    raise exception 'Inscription active requise';
  end if;

  if pg_catalog.jsonb_typeof(p_answers) is distinct from 'array' then
    raise exception 'Format des réponses invalide';
  end if;

  if not exists (
    select 1 from public.assessment_questions q
    where q.assessment_id = p_assessment_id
      and q.version_id = v_assessment.current_version_id
  ) then
    raise exception 'Cette version ne contient aucune question';
  end if;

  if exists (
    select 1 from public.assessment_attempts aa
    where aa.assessment_id = p_assessment_id
      and aa.student_id = v_student
  ) then
    raise exception 'Cette évaluation a déjà été soumise';
  end if;

  if exists (
    select 1 from public.assessment_results ar
    where ar.assessment_id = p_assessment_id
      and ar.student_id = v_student
  ) then
    raise exception 'Un résultat est déjà enregistré pour cette évaluation; contactez l’administration';
  end if;

  insert into public.assessment_attempts (
    assessment_id, student_id, assessment_version_id
  )
  values (
    p_assessment_id, v_student, v_assessment.current_version_id
  )
  on conflict (assessment_id, student_id) do nothing
  returning id into v_attempt;

  if v_attempt is null then
    raise exception 'Cette évaluation a déjà été soumise';
  end if;

  for v_answer in
    select value from pg_catalog.jsonb_array_elements(p_answers)
  loop
    if pg_catalog.jsonb_typeof(v_answer) is distinct from 'object' then
      raise exception 'Format de réponse invalide';
    end if;

    if nullif(v_answer->>'question_id', '') is null then
      raise exception 'Identifiant de question manquant';
    end if;

    select q.* into v_question
    from public.assessment_questions q
    where q.id = (v_answer->>'question_id')::uuid
      and q.assessment_id = p_assessment_id
      and q.version_id = v_assessment.current_version_id;

    if not found then
      raise exception 'Question invalide pour la version publiée';
    end if;

    if v_question.question_type = 'multiple_choice' then
      if not v_assessment.allow_multiple_choice then
        raise exception 'Les choix multiples sont désactivés';
      end if;

      select coalesce(pg_catalog.array_agg(value::uuid order by value::uuid), '{}'::uuid[])
      into v_selected
      from pg_catalog.jsonb_array_elements_text(
        coalesce(v_answer->'selected_option_ids', '[]'::jsonb)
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
        raise exception 'Option invalide';
      end if;

      select k.correct_option_ids into v_correct
      from public.assessment_answer_keys k
      where k.question_id = v_question.id;

      if not found or v_correct is null then
        raise exception 'Clé de correction indisponible pour une question';
      end if;

      if (
        select coalesce(pg_catalog.array_agg(x order by x), '{}'::uuid[])
        from pg_catalog.unnest(v_correct) as correct_id(x)
      ) = (
        select coalesce(pg_catalog.array_agg(x order by x), '{}'::uuid[])
        from pg_catalog.unnest(v_selected) as selected_id(x)
      ) then
        v_awarded := v_question.points;
      else
        v_awarded := 0;
      end if;

      insert into public.assessment_responses (
        attempt_id, question_id, selected_option_ids, points_awarded
      )
      values (v_attempt, v_question.id, v_selected, v_awarded);
    else
      if not v_assessment.allow_written then
        raise exception 'Les réponses écrites sont désactivées';
      end if;

      insert into public.assessment_responses (
        attempt_id, question_id, written_answer
      )
      values (
        v_attempt,
        v_question.id,
        pg_catalog.left(coalesce(v_answer->>'written_answer', ''), 10000)
      );
    end if;
  end loop;

  if exists (
    select 1
    from public.assessment_questions q
    where q.assessment_id = p_assessment_id
      and q.version_id = v_assessment.current_version_id
      and not exists (
        select 1 from public.assessment_responses r
        where r.attempt_id = v_attempt
          and r.question_id = q.id
      )
  ) then
    raise exception 'Toutes les questions doivent recevoir une réponse';
  end if;

  insert into public.assessment_results (
    assessment_id, student_id, score, comment, assessment_version_id
  )
  select
    p_assessment_id,
    v_student,
    case
      when exists (
        select 1 from public.assessment_responses r
        where r.attempt_id = v_attempt
          and r.points_awarded is null
      ) then null
      else coalesce(sum(r.points_awarded), 0)
    end,
    null,
    v_assessment.current_version_id
  from public.assessment_responses r
  where r.attempt_id = v_attempt;
end;
$function$;

-- Historical review uses the version actually attempted, never the latest version.
create or replace function public.get_my_assessment_review(p_assessment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_student uuid := auth.uid();
  v_role text;
  v_attempt uuid;
  v_version uuid;
  v_data jsonb;
begin
  if v_student is null then
    raise exception 'Connexion requise';
  end if;

  select p.role into v_role
  from public.profiles p
  where p.id = v_student;

  if v_role is distinct from 'student' then
    raise exception 'Le corrigé est réservé aux comptes étudiants';
  end if;

  if not exists (
    select 1 from public.assessments a
    where a.id = p_assessment_id
      and a.published
      and a.results_published
  ) then
    raise exception 'Le corrigé n’est pas encore disponible';
  end if;

  select aa.id, aa.assessment_version_id
  into v_attempt, v_version
  from public.assessment_attempts aa
  where aa.assessment_id = p_assessment_id
    and aa.student_id = v_student;

  if v_attempt is null or v_version is null then
    raise exception 'Aucune copie trouvée';
  end if;

  select coalesce(
    pg_catalog.jsonb_agg(
      pg_catalog.jsonb_build_object(
        'question_id', q.id,
        'prompt', q.prompt,
        'question_type', q.question_type,
        'points', q.points,
        'options', (
          select coalesce(
            pg_catalog.jsonb_agg(
              pg_catalog.jsonb_build_object('id', o.id, 'label', o.label)
              order by o.position
            ),
            '[]'::jsonb
          )
          from public.assessment_options o
          where o.question_id = q.id
        ),
        'selected_option_ids', r.selected_option_ids,
        'written_answer', r.written_answer,
        'points_awarded', r.points_awarded,
        'teacher_feedback', r.teacher_feedback,
        'correct_option_ids', k.correct_option_ids,
        'expected_text', k.expected_text,
        'explanation', k.explanation
      )
      order by q.position
    ),
    '[]'::jsonb
  )
  into v_data
  from public.assessment_questions q
  left join public.assessment_responses r
    on r.question_id = q.id
   and r.attempt_id = v_attempt
  left join public.assessment_answer_keys k
    on k.question_id = q.id
  where q.assessment_id = p_assessment_id
    and q.version_id = v_version;

  return v_data;
end;
$function$;

revoke all on function public.request_assessment_correction(uuid, text, text, jsonb, boolean)
  from public, anon;
revoke all on function public.revise_assessment_correction_request(uuid, text, text, jsonb, boolean)
  from public, anon;
revoke all on function public.review_assessment_correction(uuid, text, text)
  from public, anon;
revoke all on function public.get_assessment_correction_requests(uuid)
  from public, anon;
revoke all on function public.submit_assessment_answers(uuid, jsonb)
  from public, anon;
revoke all on function public.get_my_assessment_review(uuid)
  from public, anon;

grant execute on function public.request_assessment_correction(uuid, text, text, jsonb, boolean)
  to authenticated, service_role;
grant execute on function public.revise_assessment_correction_request(uuid, text, text, jsonb, boolean)
  to authenticated, service_role;
grant execute on function public.review_assessment_correction(uuid, text, text)
  to authenticated, service_role;
grant execute on function public.get_assessment_correction_requests(uuid)
  to authenticated, service_role;
grant execute on function public.submit_assessment_answers(uuid, jsonb)
  to authenticated, service_role;
grant execute on function public.get_my_assessment_review(uuid)
  to authenticated, service_role;

-- These tables are accessed via guarded RPCs; authenticated users only get read
-- through the RLS policy where explicitly needed.
grant select on public.assessment_versions to authenticated;
grant select on public.assessment_correction_requests to authenticated;
