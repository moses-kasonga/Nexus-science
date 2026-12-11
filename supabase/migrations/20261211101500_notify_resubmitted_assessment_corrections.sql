-- Notify administrators again when a teacher resubmits a request
-- after the administrator asked for changes.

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
  v_title text;
  v_body text;
begin
  if tg_table_name = 'assessment_correction_requests' then
    if tg_op = 'INSERT'
       or (old.status = 'changes_requested' and new.status = 'pending') then
      for v_admin in
        select p.id
        from public.profiles p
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
          case when tg_op = 'INSERT'
            then 'Demande de correction à examiner'
            else 'Demande de correction mise à jour'
          end,
          case when tg_op = 'INSERT'
            then 'Un enseignant a signalé une erreur et proposé une nouvelle version.'
            else 'Un enseignant a répondu à votre demande de modification. La correction attend une nouvelle décision.'
          end
        );
      end loop;

      if tg_op = 'INSERT' then
        return new;
      end if;
    end if;

    if tg_op = 'UPDATE' and old.status is distinct from new.status
       and not (old.status = 'changes_requested' and new.status = 'pending') then
      v_title := case
        when new.status = 'approved' then 'Correction approuvée'
        when new.status = 'rejected' then 'Demande refusée'
        else 'Modifications demandées'
      end;

      insert into public.assessment_correction_notifications (
        user_id, assessment_id, correction_request_id,
        notification_type, title, body
      )
      values (
        new.requested_by, new.assessment_id, new.id,
        'correction_request_reviewed',
        v_title,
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
    if tg_op = 'INSERT'
       or (old.status = 'changes_requested' and new.status = 'pending') then
      for v_admin in
        select p.id
        from public.profiles p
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
          case when tg_op = 'INSERT'
            then 'Révision de note à examiner'
            else 'Révision de note mise à jour'
          end,
          case when tg_op = 'INSERT'
            then 'Une demande de révision d’une note publiée attend votre décision.'
            else 'Un enseignant a répondu à votre demande de précisions sur une note. Une nouvelle décision est requise.'
          end
        );
      end loop;

      if tg_op = 'INSERT' then
        return new;
      end if;
    end if;

    if tg_op = 'UPDATE' and old.status is distinct from new.status
       and not (old.status = 'changes_requested' and new.status = 'pending') then
      v_title := case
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
        v_title,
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
