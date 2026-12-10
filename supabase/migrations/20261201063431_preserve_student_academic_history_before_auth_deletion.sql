-- Preserve academic identity independently from Supabase Auth accounts.
-- Student performance data must not cascade away when an Auth account is deleted.

CREATE TABLE IF NOT EXISTS private.student_retention_subjects (
  subject_id uuid PRIMARY KEY,
  subject_kind text NOT NULL CHECK (subject_kind IN ('active','anonymized')),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);
ALTER TABLE private.student_retention_subjects ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.student_retention_subjects FROM PUBLIC, anon, authenticated, service_role;

INSERT INTO private.student_retention_subjects(subject_id, subject_kind)
SELECT id, 'active' FROM auth.users
UNION
SELECT student_id, 'active' FROM public.assessment_attempts
UNION
SELECT student_id, 'active' FROM public.assessment_results
UNION
SELECT student_id, 'active' FROM public.enrollments
ON CONFLICT (subject_id) DO NOTHING;

DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.assessment_attempts t
    WHERE NOT EXISTS (SELECT 1 FROM private.student_retention_subjects s WHERE s.subject_id=t.student_id)
  ) OR EXISTS (
    SELECT 1 FROM public.assessment_results t
    WHERE NOT EXISTS (SELECT 1 FROM private.student_retention_subjects s WHERE s.subject_id=t.student_id)
  ) OR EXISTS (
    SELECT 1 FROM public.enrollments t
    WHERE NOT EXISTS (SELECT 1 FROM private.student_retention_subjects s WHERE s.subject_id=t.student_id)
  ) THEN
    RAISE EXCEPTION 'Cannot migrate academic identity references: an unregistered student_id exists';
  END IF;
END;
$$;

ALTER TABLE public.assessment_attempts DROP CONSTRAINT IF EXISTS assessment_attempts_student_id_fkey;
ALTER TABLE public.assessment_attempts
  ADD CONSTRAINT assessment_attempts_student_subject_fkey
  FOREIGN KEY (student_id) REFERENCES private.student_retention_subjects(subject_id)
  ON DELETE RESTRICT NOT VALID;
ALTER TABLE public.assessment_attempts VALIDATE CONSTRAINT assessment_attempts_student_subject_fkey;

ALTER TABLE public.assessment_results DROP CONSTRAINT IF EXISTS assessment_results_student_id_fkey;
ALTER TABLE public.assessment_results
  ADD CONSTRAINT assessment_results_student_subject_fkey
  FOREIGN KEY (student_id) REFERENCES private.student_retention_subjects(subject_id)
  ON DELETE RESTRICT NOT VALID;
ALTER TABLE public.assessment_results VALIDATE CONSTRAINT assessment_results_student_subject_fkey;

ALTER TABLE public.enrollments DROP CONSTRAINT IF EXISTS enrollments_student_id_fkey;
ALTER TABLE public.enrollments
  ADD CONSTRAINT enrollments_student_subject_fkey
  FOREIGN KEY (student_id) REFERENCES private.student_retention_subjects(subject_id)
  ON DELETE RESTRICT NOT VALID;
ALTER TABLE public.enrollments VALIDATE CONSTRAINT enrollments_student_subject_fkey;

CREATE OR REPLACE FUNCTION private.register_student_subject_from_profile()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NEW.role = 'student' THEN
    INSERT INTO private.student_retention_subjects(subject_id, subject_kind)
    VALUES (NEW.id, 'active')
    ON CONFLICT (subject_id) DO NOTHING;
  END IF;
  RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION private.register_student_subject_from_profile() FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS register_student_subject_from_profile ON public.profiles;
CREATE TRIGGER register_student_subject_from_profile
AFTER INSERT OR UPDATE OF role ON public.profiles
FOR EACH ROW EXECUTE FUNCTION private.register_student_subject_from_profile();

CREATE OR REPLACE FUNCTION private.ensure_student_subject_for_record()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NEW.student_id IS NULL THEN
    RAISE EXCEPTION 'student_id cannot be null';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM private.student_retention_subjects s
    WHERE s.subject_id = NEW.student_id
  ) THEN
    INSERT INTO private.student_retention_subjects(subject_id, subject_kind)
    SELECT u.id, 'active'
    FROM auth.users u
    JOIN public.profiles p ON p.id = u.id
    WHERE u.id = NEW.student_id AND p.role = 'student'
    ON CONFLICT (subject_id) DO NOTHING;
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM private.student_retention_subjects s
    WHERE s.subject_id = NEW.student_id
  ) THEN
    RAISE EXCEPTION 'student_id must identify a registered student subject';
  END IF;
  RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION private.ensure_student_subject_for_record() FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS ensure_assessment_attempt_student_subject ON public.assessment_attempts;
CREATE TRIGGER ensure_assessment_attempt_student_subject
BEFORE INSERT OR UPDATE OF student_id ON public.assessment_attempts
FOR EACH ROW EXECUTE FUNCTION private.ensure_student_subject_for_record();

DROP TRIGGER IF EXISTS ensure_assessment_result_student_subject ON public.assessment_results;
CREATE TRIGGER ensure_assessment_result_student_subject
BEFORE INSERT OR UPDATE OF student_id ON public.assessment_results
FOR EACH ROW EXECUTE FUNCTION private.ensure_student_subject_for_record();

DROP TRIGGER IF EXISTS ensure_enrollment_student_subject ON public.enrollments;
CREATE TRIGGER ensure_enrollment_student_subject
BEFORE INSERT OR UPDATE OF student_id ON public.enrollments
FOR EACH ROW EXECUTE FUNCTION private.ensure_student_subject_for_record();

ALTER TABLE private.student_retention_cases
  ADD COLUMN IF NOT EXISTS anonymization_prepared_at timestamptz;

UPDATE private.student_retention_cases c
SET status='blocked', worker_locked_until=NULL, retry_after=NULL,
    last_error_code='teacher_application_requires_review',
    updated_at=pg_catalog.clock_timestamp()
WHERE c.user_id IS NOT NULL
  AND c.status IN ('awaiting_email_confirmation','notice_pending','notification_failed','notified','delete_failed')
  AND EXISTS (SELECT 1 FROM public.teacher_applications a WHERE a.user_id=c.user_id);

CREATE OR REPLACE FUNCTION private.block_retention_for_teacher_application()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  UPDATE private.student_retention_cases c
  SET status='blocked', worker_locked_until=NULL, retry_after=NULL,
      last_error_code='teacher_application_requires_review',
      updated_at=pg_catalog.clock_timestamp()
  WHERE c.user_id=NEW.user_id
    AND c.status IN ('awaiting_email_confirmation','notice_pending','notification_failed','notified','delete_failed');
  RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION private.block_retention_for_teacher_application() FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS block_retention_for_teacher_application ON public.teacher_applications;
CREATE TRIGGER block_retention_for_teacher_application
AFTER INSERT OR UPDATE OF user_id ON public.teacher_applications
FOR EACH ROW EXECUTE FUNCTION private.block_retention_for_teacher_application();

CREATE OR REPLACE FUNCTION public.authorize_student_account_deletion(p_case_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_case private.student_retention_cases%ROWTYPE;
  v_now timestamptz := pg_catalog.clock_timestamp();
  v_activity timestamptz;
BEGIN
  SELECT * INTO v_case FROM private.student_retention_cases WHERE id=p_case_id FOR UPDATE;
  IF NOT FOUND OR v_case.status <> 'deleting' OR v_case.user_id IS NULL
     OR v_case.notice_sent_at IS NULL OR v_case.delete_after IS NULL
     OR v_case.delete_after > v_now
     OR v_case.notice_sent_at + interval '24 hours' > v_now THEN
    RETURN false;
  END IF;

  IF v_case.anonymization_prepared_at IS NULL THEN
    v_activity := private.student_account_last_activity(v_case.user_id);
    IF v_activity IS NULL OR v_activity > v_case.last_activity_at THEN
      UPDATE private.student_retention_cases
      SET status='cancelled',cancelled_at=v_now,worker_locked_until=NULL,
          retry_after=NULL,last_error_code=NULL,updated_at=v_now
      WHERE id=p_case_id;
      RETURN false;
    END IF;
  ELSE
    v_activity := private.student_account_last_activity(v_case.user_id);
    IF v_activity IS NULL OR v_activity > v_case.last_activity_at THEN
      UPDATE private.student_retention_cases
      SET status='blocked',worker_locked_until=NULL,retry_after=NULL,
          last_error_code='activity_after_anonymization_started',updated_at=v_now
      WHERE id=p_case_id;
      RETURN false;
    END IF;
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id=v_case.user_id AND role='student') THEN
    UPDATE private.student_retention_cases
    SET status='excluded',worker_locked_until=NULL,retry_after=NULL,
        last_error_code='role_changed',updated_at=v_now
    WHERE id=p_case_id;
    RETURN false;
  END IF;

  IF EXISTS (SELECT 1 FROM public.course_teachers WHERE teacher_id=v_case.user_id)
     OR EXISTS (SELECT 1 FROM public.courses WHERE teacher_id=v_case.user_id)
     OR EXISTS (SELECT 1 FROM public.teacher_invitations WHERE created_by=v_case.user_id)
     OR EXISTS (SELECT 1 FROM public.teacher_applications WHERE user_id=v_case.user_id) THEN
    UPDATE private.student_retention_cases
    SET status='blocked',worker_locked_until=NULL,retry_after=NULL,
        last_error_code='staff_assignment_requires_review',updated_at=v_now
    WHERE id=p_case_id;
    RETURN false;
  END IF;
  RETURN EXISTS (SELECT 1 FROM auth.users WHERE id=v_case.user_id);
END;
$function$;
REVOKE ALL ON FUNCTION public.authorize_student_account_deletion(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.authorize_student_account_deletion(uuid) TO service_role;

CREATE OR REPLACE FUNCTION public.prepare_student_account_anonymization(p_case_id uuid)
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
  IF NOT public.authorize_student_account_deletion(p_case_id) THEN RETURN false; END IF;

  SELECT * INTO v_case FROM private.student_retention_cases WHERE id=p_case_id FOR UPDATE;
  IF NOT FOUND OR v_case.status <> 'deleting' OR v_case.user_id IS NULL THEN RETURN false; END IF;
  IF v_case.anonymization_prepared_at IS NOT NULL THEN RETURN true; END IF;

  v_user_id := v_case.user_id;
  IF NOT EXISTS (SELECT 1 FROM auth.users WHERE id=v_user_id) THEN
    RAISE EXCEPTION 'Auth account disappeared before academic anonymization was prepared';
  END IF;
  IF EXISTS (SELECT 1 FROM public.teacher_applications WHERE user_id=v_user_id) THEN
    RAISE EXCEPTION 'A teacher application requires administrative review';
  END IF;

  v_anonymous_id := pg_catalog.gen_random_uuid();
  INSERT INTO private.student_retention_subjects(subject_id,subject_kind)
  VALUES (v_anonymous_id,'anonymized');

  UPDATE public.assessment_attempts SET student_id=v_anonymous_id WHERE student_id=v_user_id;
  UPDATE public.assessment_results
  SET student_id=v_anonymous_id,comment=NULL WHERE student_id=v_user_id;
  UPDATE public.enrollments
  SET student_id=v_anonymous_id,status='revoked',updated_at=v_now
  WHERE student_id=v_user_id;

  UPDATE public.assessment_responses r
  SET written_answer=NULL,teacher_feedback=NULL
  FROM public.assessment_attempts a
  WHERE a.id=r.attempt_id AND a.student_id=v_anonymous_id;

  DELETE FROM private.student_retention_subjects
  WHERE subject_id=v_user_id AND subject_kind='active';

  DELETE FROM public.candidate_applications WHERE user_id=v_user_id;
  DELETE FROM public.feedback_message_deletions WHERE user_id=v_user_id;
  DELETE FROM public.feedback_messages WHERE student_id=v_user_id OR sender_id=v_user_id;
  DELETE FROM public.moise_usage WHERE user_id=v_user_id;

  UPDATE public.assessment_responses SET graded_by=NULL WHERE graded_by=v_user_id;
  UPDATE public.assessment_results SET graded_by=NULL WHERE graded_by=v_user_id;
  UPDATE public.assessments SET created_by=NULL WHERE created_by=v_user_id;
  UPDATE public.lesson_assets SET created_by=NULL WHERE created_by=v_user_id;
  UPDATE public.course_schedules SET created_by=NULL WHERE created_by=v_user_id;
  UPDATE public.enrollments SET granted_by=NULL WHERE granted_by=v_user_id;
  UPDATE public.candidate_applications SET reviewed_by=NULL WHERE reviewed_by=v_user_id;
  UPDATE public.teacher_applications SET reviewed_by=NULL WHERE reviewed_by=v_user_id;
  UPDATE public.candidate_application_internal_notes SET created_by=NULL WHERE created_by=v_user_id;
  UPDATE public.homepage_content_drafts SET updated_by=NULL WHERE updated_by=v_user_id;
  UPDATE public.homepage_content_published SET published_by=NULL WHERE published_by=v_user_id;

  UPDATE private.student_retention_cases
  SET anonymized_user_id=v_anonymous_id,anonymization_prepared_at=v_now,updated_at=v_now
  WHERE id=p_case_id;
  RETURN true;
END;
$function$;
REVOKE ALL ON FUNCTION public.prepare_student_account_anonymization(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.prepare_student_account_anonymization(uuid) TO service_role;
