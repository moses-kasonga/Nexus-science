CREATE OR REPLACE FUNCTION public.finalize_student_account_anonymization(p_case_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_case private.student_retention_cases%ROWTYPE;
  v_user_id uuid;
  v_anonymous_id uuid;
  v_now timestamptz := pg_catalog.clock_timestamp();
BEGIN
  SELECT * INTO v_case
  FROM private.student_retention_cases
  WHERE id = p_case_id
  FOR UPDATE;

  IF NOT FOUND THEN RETURN false; END IF;
  IF v_case.status = 'anonymized' THEN RETURN true; END IF;
  IF v_case.status NOT IN ('deleting','auth_deleted_pending_anonymization','delete_failed')
     OR v_case.user_id IS NULL THEN
    RAISE EXCEPTION 'Retention case is not eligible for finalization';
  END IF;

  v_user_id := v_case.user_id;
  IF EXISTS (SELECT 1 FROM auth.users WHERE id = v_user_id) THEN
    RAISE EXCEPTION 'Auth account must be deleted before finalization';
  END IF;

  v_anonymous_id := v_case.anonymized_user_id;

  IF v_case.anonymization_prepared_at IS NULL OR v_anonymous_id IS NULL THEN
    v_anonymous_id := pg_catalog.gen_random_uuid();

    INSERT INTO private.student_retention_subjects(subject_id, subject_kind)
    VALUES (v_user_id, 'active')
    ON CONFLICT (subject_id) DO NOTHING;

    INSERT INTO private.student_retention_subjects(subject_id, subject_kind)
    VALUES (v_anonymous_id, 'anonymized');

    UPDATE public.assessment_attempts
       SET student_id = v_anonymous_id
     WHERE student_id = v_user_id;

    UPDATE public.assessment_results
       SET student_id = v_anonymous_id,
           comment = NULL
     WHERE student_id = v_user_id;

    UPDATE public.enrollments
       SET student_id = v_anonymous_id,
           status = 'revoked',
           updated_at = v_now
     WHERE student_id = v_user_id;

    UPDATE public.assessment_responses AS r
       SET written_answer = NULL,
           teacher_feedback = NULL
      FROM public.assessment_attempts AS a
     WHERE a.id = r.attempt_id
       AND a.student_id = v_anonymous_id;

    DELETE FROM public.candidate_applications WHERE user_id = v_user_id;
    DELETE FROM public.feedback_message_deletions WHERE user_id = v_user_id;
    DELETE FROM public.feedback_messages
     WHERE student_id = v_user_id OR sender_id = v_user_id;
    DELETE FROM public.moise_usage WHERE user_id = v_user_id;

    UPDATE public.assessment_responses SET graded_by = NULL WHERE graded_by = v_user_id;
    UPDATE public.assessment_results SET graded_by = NULL WHERE graded_by = v_user_id;
    UPDATE public.assessments SET created_by = NULL WHERE created_by = v_user_id;
    UPDATE public.lesson_assets SET created_by = NULL WHERE created_by = v_user_id;
    UPDATE public.course_schedules SET created_by = NULL WHERE created_by = v_user_id;
    UPDATE public.enrollments SET granted_by = NULL WHERE granted_by = v_user_id;
    UPDATE public.candidate_applications SET reviewed_by = NULL WHERE reviewed_by = v_user_id;
    UPDATE public.teacher_applications SET reviewed_by = NULL WHERE reviewed_by = v_user_id;
    UPDATE public.candidate_application_internal_notes SET created_by = NULL WHERE created_by = v_user_id;
    UPDATE public.homepage_content_drafts SET updated_by = NULL WHERE updated_by = v_user_id;
    UPDATE public.homepage_content_published SET published_by = NULL WHERE published_by = v_user_id;

    DELETE FROM private.student_retention_subjects
     WHERE subject_id = v_user_id
       AND subject_kind = 'active';

    UPDATE private.student_retention_cases
       SET anonymized_user_id = v_anonymous_id,
           anonymization_prepared_at = v_now,
           updated_at = v_now
     WHERE id = p_case_id;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM private.student_retention_subjects
    WHERE subject_id = v_anonymous_id
      AND subject_kind = 'anonymized'
  ) THEN
    RAISE EXCEPTION 'Pseudonymous student subject registry entry is missing';
  END IF;

  DELETE FROM public.profiles WHERE id = v_user_id;

  UPDATE private.student_retention_cases
     SET user_id = NULL,
         anonymized_user_id = v_anonymous_id,
         status = 'anonymized',
         completed_at = v_now,
         worker_locked_until = NULL,
         retry_after = NULL,
         last_error_code = NULL,
         updated_at = v_now
   WHERE id = p_case_id;

  RETURN true;
END;
$function$;

REVOKE ALL ON FUNCTION public.finalize_student_account_anonymization(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_student_account_anonymization(uuid) TO service_role;
