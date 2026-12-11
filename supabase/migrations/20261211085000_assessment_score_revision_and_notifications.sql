-- Auditable published-result revision requests and in-app notifications.
-- Target: Staging only.

alter index if exists public.assessment_correction_request_placeholder_idx
  rename to assessments_paused_idx;

create table public.assessment_score_correction_requests (
  id uuid primary key default gen_random_uuid(),
  assessment_id uuid not null,
  student_id uuid not null,
  requested_by uuid not null references auth.users(id) on delete restrict,
  base_score numeric(6,2),
  base_comment text,
  base_version_id uuid not null,
  reason text not null check (char_length(btrim(reason)) between 3 and 1000),
  proposed_score numeric(6,2) not null check (proposed_score >= 0),
  proposed_comment text,
  status text not null default 'pending'
    check (status in ('pending', 'changes_requested', 'approved', 'rejected')),
  reviewed_by uuid references auth.users(id) on delete set null,
  reviewer_note text,
  reviewed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint assessment_score_correction_result_fkey
    foreign key (assessment_id, student_id)
    references public.assessment_results (assessment_id, student_id)
    on delete restrict,
  constraint assessment_score_correction_base_version_fkey
    foreign key (base_version_id, assessment_id)
    references public.assessment_versions (id, assessment_id)
    on delete restrict,
  constraint assessment_score_correction_proposed_comment_check
    check (proposed_comment is null or char_length(proposed_comment) <= 1000),
  constraint assessment_score_correction_base_comment_check
    check (base_comment is null or char_length(base_comment) <= 1000),
  constraint assessment_score_correction_reviewer_note_check
    check (reviewer_note is null or char_length(reviewer_note) <= 2000)
);

create unique index assessment_score_correction_one_open_idx
  on public.assessment_score_correction_requests (assessment_id, student_id)
  where status in ('pending', 'changes_requested');

create index assessment_score_correction_status_idx
  on public.assessment_score_correction_requests (status, created_at desc);

create table public.assessment_result_revision_history (
  id uuid primary key default gen_random_uuid(),
  request_id uuid not null unique
    references public.assessment_score_correction_requests(id) on delete restrict,
  assessment_id uuid not null,
  student_id uuid not null,
  assessment_version_id uuid not null,
  previous_score numeric(6,2),
  previous_comment text,
  new_score numeric(6,2) not null,
  new_comment text,
  previous_graded_by uuid references auth.users(id) on delete set null,
  previous_graded_at timestamptz,
  revised_by uuid not null references auth.users(id) on delete restrict,
  revised_at timestamptz not null default now(),
  foreign key (assessment_id, student_id)
    references public.assessment_results (assessment_id, student_id)
    on delete restrict,
  foreign key (assessment_version_id, assessment_id)
    references public.assessment_versions (id, assessment_id)
    on delete restrict
);

create index assessment_result_revision_history_student_idx
  on public.assessment_result_revision_history (student_id, revised_at desc);

create table public.assessment_correction_notifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  assessment_id uuid not null references public.assessments(id) on delete restrict,
  correction_request_id uuid
    references public.assessment_correction_requests(id) on delete restrict,
  score_correction_request_id uuid
    references public.assessment_score_correction_requests(id) on delete restrict,
  notification_type text not null check (
    notification_type in (
      'correction_request_submitted',
      'correction_request_reviewed',
      'assessment_version_published',
      'score_correction_request_submitted',
      'score_correction_request_reviewed',
      'assessment_result_revised'
    )
  ),
  title text not null check (char_length(btrim(title)) between 1 and 160),
  body text not null check (char_length(btrim(body)) between 1 and 1000),
  read_at timestamptz,
  created_at timestamptz not null default now(),
  constraint assessment_correction_notifications_one_request_check
    check (
      (correction_request_id is not null)::integer
      + (score_correction_request_id is not null)::integer = 1
    )
);

create index assessment_correction_notifications_inbox_idx
  on public.assessment_correction_notifications (user_id, created_at desc)
  where read_at is null;

alter table public.assessment_score_correction_requests enable row level security;
alter table public.assessment_result_revision_history enable row level security;
alter table public.assessment_correction_notifications enable row level security;

create policy assessment_score_correction_requests_read_owner_admin
on public.assessment_score_correction_requests
for select to authenticated
using (
  requested_by = (select auth.uid())
  or public.current_user_is_admin()
);

create policy assessment_result_revision_history_read_authorized
on public.assessment_result_revision_history
for select to authenticated
using (
  public.current_user_is_admin()
  or student_id = (select auth.uid())
  or exists (
    select 1
    from public.assessments a
    where a.id = assessment_result_revision_history.assessment_id
      and public.is_assigned_teacher(a.course_id)
  )
);

create policy assessment_correction_notifications_read_own
on public.assessment_correction_notifications
for select to authenticated
using (user_id = (select auth.uid()));

create policy assessment_correction_notifications_update_own
on public.assessment_correction_notifications
for update to authenticated
using (user_id = (select auth.uid()))
with check (user_id = (select auth.uid()));

grant select on public.assessment_score_correction_requests to authenticated;
grant select on public.assessment_result_revision_history to authenticated;
grant select, update (read_at) on public.assessment_correction_notifications to authenticated;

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
  v_max_score numeric;
  v_results_published boolean;
  v_result public.assessment_results%rowtype;
  v_request_id uuid;
begin
  if auth.uid() is null then
    raise exception 'Connexion requise';
  end if;

  if auth.uid() = p_student_id then
    raise exception 'Un élève ne peut pas proposer de modification de sa propre note.'
      using errcode = '42501';
  end if;

  select a.course_id, a.max_score, a.results_published
  into v_course, v_max_score, v_results_published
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

  if p_proposed_score is null
     or p_proposed_score < 0
     or p_proposed_score > v_max_score then
    raise exception 'La nouvelle note doit être comprise entre 0 et %.', v_max_score;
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

  if v_request.proposed_score < 0
     or v_request.proposed_score > v_assessment.max_score then
    raise exception 'La note proposée dépasse le nouveau barème maximal.';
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

create or replace function private.notify_assessment_correction_request()
returns trigger
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_admin record;
  v_student_id uuid;
  v_course_id uuid;
  v_assessment_title text;
  v_type text;
  v_title text;
  v_body text;
begin
  if tg_table_name = 'assessment_correction_requests' then
    if tg_op = 'INSERT' then
      for v_admin in
        select p.id from public.profiles p
        where p.role = 'admin'
          and p.id is distinct from new.requested_by
      loop
        insert into public.assessment_correction_notifications (
          user_id, assessment_id, correction_request_id,
          notification_type, title, body
        )
        values (
          v_admin.id, new.assessment_id, new.id,
          'correction_request_submitted',
          'Demande de correction à examiner',
          'Un enseignant a signalé une erreur et proposé une nouvelle version.'
        );
      end loop;
      return new;
    end if;

    if old.status is distinct from new.status then
      v_type := case
        when new.status = 'approved' then 'Correction approuvée'
        when new.status = 'rejected' then 'Demande refusée'
        else 'Révision demandée'
      end;

      insert into public.assessment_correction_notifications (
        user_id, assessment_id, correction_request_id,
        notification_type, title, body
      )
      values (
        new.requested_by, new.assessment_id, new.id,
        'correction_request_reviewed',
        v_type,
        coalesce(new.reviewer_note, 'Votre demande a été examinée par l’administration.')
      );

      if new.status = 'approved' then
        select a.course_id, a.title
        into v_course_id, v_assessment_title
        from public.assessments a
        where a.id = new.assessment_id;

        for v_student_id in
          select e.student_id
          from public.enrollments e
          where e.course_id = v_course_id
            and e.status = 'active'
          union
          select aa.student_id
          from public.assessment_attempts aa
          where aa.assessment_id = new.assessment_id
        loop
          insert into public.assessment_correction_notifications (
            user_id, assessment_id, correction_request_id,
            notification_type, title, body
          )
          values (
            v_student_id, new.assessment_id, new.id,
            'assessment_version_published',
            'Nouvelle version d’évaluation',
            'Une correction a été validée pour « ' || v_assessment_title ||
            ' ». Les copies déjà soumises restent associées à leur version initiale.'
          );
        end loop;
      end if;
    end if;

    return new;
  end if;

  if tg_table_name = 'assessment_score_correction_requests' then
    if tg_op = 'INSERT' then
      for v_admin in
        select p.id from public.profiles p
        where p.role = 'admin'
          and p.id is distinct from new.requested_by
      loop
        insert into public.assessment_correction_notifications (
          user_id, assessment_id, score_correction_request_id,
          notification_type, title, body
        )
        values (
          v_admin.id, new.assessment_id, new.id,
          'score_correction_request_submitted',
          'Révision de note à examiner',
          'Une demande de révision d’une note publiée attend votre décision.'
        );
      end loop;
      return new;
    end if;

    if old.status is distinct from new.status then
      v_type := case
        when new.status = 'approved' then 'Révision de note approuvée'
        when new.status = 'rejected' then 'Révision de note refusée'
        else 'Précisions demandées sur la note'
      end;

      insert into public.assessment_correction_notifications (
        user_id, assessment_id, score_correction_request_id,
        notification_type, title, body
      )
      values (
        new.requested_by, new.assessment_id, new.id,
        'score_correction_request_reviewed',
        v_type,
        coalesce(new.reviewer_note, 'Votre demande a été examinée par l’administration.')
      );

      if new.status = 'approved' then
        insert into public.assessment_correction_notifications (
          user_id, assessment_id, score_correction_request_id,
          notification_type, title, body
        )
        values (
          new.student_id, new.assessment_id, new.id,
          'assessment_result_revised',
          'Votre résultat a été révisé',
          'Votre note publiée a été modifiée après validation administrative.'
        );
      end if;
    end if;

    return new;
  end if;

  return new;
end;
$function$;

revoke all on function private.notify_assessment_correction_request()
  from public, anon, authenticated;

drop trigger if exists assessment_correction_request_notifications
  on public.assessment_correction_requests;
create trigger assessment_correction_request_notifications
after insert or update of status
on public.assessment_correction_requests
for each row execute function private.notify_assessment_correction_request();

drop trigger if exists assessment_score_correction_request_notifications
  on public.assessment_score_correction_requests;
create trigger assessment_score_correction_request_notifications
after insert or update of status
on public.assessment_score_correction_requests
for each row execute function private.notify_assessment_correction_request();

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
  v_max_score numeric;
  v_results_published boolean;
  v_result public.assessment_results%rowtype;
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

  select a.course_id, a.max_score, a.results_published
  into v_course_id, v_max_score, v_results_published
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

  if p_proposed_score is null or p_proposed_score < 0 or p_proposed_score > v_max_score then
    raise exception 'La note proposée doit être comprise entre 0 et %.', v_max_score;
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

grant select on public.assessment_result_revision_history to authenticated;

revoke all on function public.request_assessment_score_correction(uuid, uuid, text, numeric, text)
  from public, anon;
revoke all on function public.review_assessment_score_correction(uuid, text, text)
  from public, anon;

grant execute on function public.request_assessment_score_correction(uuid, uuid, text, numeric, text)
  to authenticated, service_role;
grant execute on function public.review_assessment_score_correction(uuid, text, text)
  to authenticated, service_role;
