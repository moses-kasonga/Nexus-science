-- Decouple retained academic identity from Supabase Auth deletion.
-- This migration is intentionally scoped to identity preservation and FK semantics.
-- It does not install or schedule the retention worker.

CREATE TABLE IF NOT EXISTS private.student_retention_subjects (
  subject_id uuid PRIMARY KEY,
  subject_kind text NOT NULL
    CHECK (subject_kind IN ('active', 'anonymized')),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);

ALTER TABLE private.student_retention_subjects ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.student_retention_subjects
  FROM PUBLIC, anon, authenticated, service_role;

-- Register every existing Auth identity and every historical academic subject
-- before changing the three academic foreign keys.
INSERT INTO private.student_retention_subjects (subject_id, subject_kind)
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
    SELECT 1
    FROM public.assessment_attempts t
    WHERE NOT EXISTS (
      SELECT 1 FROM private.student_retention_subjects s
      WHERE s.subject_id = t.student_id
    )
  ) OR EXISTS (
    SELECT 1
    FROM public.assessment_results t
    WHERE NOT EXISTS (
      SELECT 1 FROM private.student_retention_subjects s
      WHERE s.subject_id = t.student_id
    )
  ) OR EXISTS (
    SELECT 1
    FROM public.enrollments t
    WHERE NOT EXISTS (
      SELECT 1 FROM private.student_retention_subjects s
      WHERE s.subject_id = t.student_id
    )
  ) THEN
    RAISE EXCEPTION
      'Cannot preserve academic identities: an academic subject is missing from the private registry';
  END IF;
END;
$$;

-- Add and validate replacement constraints before removing Auth-coupled ones.
ALTER TABLE public.assessment_attempts
  ADD CONSTRAINT assessment_attempts_student_subject_fkey
  FOREIGN KEY (student_id)
  REFERENCES private.student_retention_subjects(subject_id)
  ON DELETE RESTRICT NOT VALID;
ALTER TABLE public.assessment_attempts
  VALIDATE CONSTRAINT assessment_attempts_student_subject_fkey;
ALTER TABLE public.assessment_attempts
  DROP CONSTRAINT assessment_attempts_student_id_fkey;

ALTER TABLE public.assessment_results
  ADD CONSTRAINT assessment_results_student_subject_fkey
  FOREIGN KEY (student_id)
  REFERENCES private.student_retention_subjects(subject_id)
  ON DELETE RESTRICT NOT VALID;
ALTER TABLE public.assessment_results
  VALIDATE CONSTRAINT assessment_results_student_subject_fkey;
ALTER TABLE public.assessment_results
  DROP CONSTRAINT assessment_results_student_id_fkey;

ALTER TABLE public.enrollments
  ADD CONSTRAINT enrollments_student_subject_fkey
  FOREIGN KEY (student_id)
  REFERENCES private.student_retention_subjects(subject_id)
  ON DELETE RESTRICT NOT VALID;
ALTER TABLE public.enrollments
  VALIDATE CONSTRAINT enrollments_student_subject_fkey;
ALTER TABLE public.enrollments
  DROP CONSTRAINT enrollments_student_id_fkey;

-- These attribution columns are nullable. SET NULL preserves the authored or
-- graded content while removing the deleted Auth identity and avoiding an FK
-- blocker if a student account was historically used in one of these roles.
ALTER TABLE public.assessment_responses
  ADD CONSTRAINT assessment_responses_graded_by_retention_set_null_fkey
  FOREIGN KEY (graded_by) REFERENCES auth.users(id)
  ON DELETE SET NULL NOT VALID;
ALTER TABLE public.assessment_responses
  VALIDATE CONSTRAINT assessment_responses_graded_by_retention_set_null_fkey;
ALTER TABLE public.assessment_responses
  DROP CONSTRAINT assessment_responses_graded_by_fkey;
ALTER TABLE public.assessment_responses
  RENAME CONSTRAINT assessment_responses_graded_by_retention_set_null_fkey
  TO assessment_responses_graded_by_fkey;

ALTER TABLE public.assessment_results
  ADD CONSTRAINT assessment_results_graded_by_retention_set_null_fkey
  FOREIGN KEY (graded_by) REFERENCES auth.users(id)
  ON DELETE SET NULL NOT VALID;
ALTER TABLE public.assessment_results
  VALIDATE CONSTRAINT assessment_results_graded_by_retention_set_null_fkey;
ALTER TABLE public.assessment_results
  DROP CONSTRAINT assessment_results_graded_by_fkey;
ALTER TABLE public.assessment_results
  RENAME CONSTRAINT assessment_results_graded_by_retention_set_null_fkey
  TO assessment_results_graded_by_fkey;

ALTER TABLE public.assessments
  ADD CONSTRAINT assessments_created_by_retention_set_null_fkey
  FOREIGN KEY (created_by) REFERENCES auth.users(id)
  ON DELETE SET NULL NOT VALID;
ALTER TABLE public.assessments
  VALIDATE CONSTRAINT assessments_created_by_retention_set_null_fkey;
ALTER TABLE public.assessments
  DROP CONSTRAINT assessments_created_by_fkey;
ALTER TABLE public.assessments
  RENAME CONSTRAINT assessments_created_by_retention_set_null_fkey
  TO assessments_created_by_fkey;

ALTER TABLE public.enrollments
  ADD CONSTRAINT enrollments_granted_by_retention_set_null_fkey
  FOREIGN KEY (granted_by) REFERENCES auth.users(id)
  ON DELETE SET NULL NOT VALID;
ALTER TABLE public.enrollments
  VALIDATE CONSTRAINT enrollments_granted_by_retention_set_null_fkey;
ALTER TABLE public.enrollments
  DROP CONSTRAINT enrollments_granted_by_fkey;
ALTER TABLE public.enrollments
  RENAME CONSTRAINT enrollments_granted_by_retention_set_null_fkey
  TO enrollments_granted_by_fkey;

ALTER TABLE public.candidate_applications
  ADD CONSTRAINT candidate_applications_reviewed_by_retention_set_null_fkey
  FOREIGN KEY (reviewed_by) REFERENCES auth.users(id)
  ON DELETE SET NULL NOT VALID;
ALTER TABLE public.candidate_applications
  VALIDATE CONSTRAINT candidate_applications_reviewed_by_retention_set_null_fkey;
ALTER TABLE public.candidate_applications
  DROP CONSTRAINT candidate_applications_reviewed_by_fkey;
ALTER TABLE public.candidate_applications
  RENAME CONSTRAINT candidate_applications_reviewed_by_retention_set_null_fkey
  TO candidate_applications_reviewed_by_fkey;

ALTER TABLE public.teacher_applications
  ADD CONSTRAINT teacher_applications_reviewed_by_retention_set_null_fkey
  FOREIGN KEY (reviewed_by) REFERENCES auth.users(id)
  ON DELETE SET NULL NOT VALID;
ALTER TABLE public.teacher_applications
  VALIDATE CONSTRAINT teacher_applications_reviewed_by_retention_set_null_fkey;
ALTER TABLE public.teacher_applications
  DROP CONSTRAINT teacher_applications_reviewed_by_fkey;
ALTER TABLE public.teacher_applications
  RENAME CONSTRAINT teacher_applications_reviewed_by_retention_set_null_fkey
  TO teacher_applications_reviewed_by_fkey;

CREATE OR REPLACE FUNCTION private.register_student_subject_from_profile()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NEW.role = 'student' THEN
    INSERT INTO private.student_retention_subjects (subject_id, subject_kind)
    VALUES (NEW.id, 'active')
    ON CONFLICT (subject_id) DO NOTHING;
  END IF;
  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.register_student_subject_from_profile()
  FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS register_student_subject_from_profile ON public.profiles;
CREATE TRIGGER register_student_subject_from_profile
AFTER INSERT OR UPDATE OF role ON public.profiles
FOR EACH ROW
EXECUTE FUNCTION private.register_student_subject_from_profile();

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
    SELECT 1
    FROM private.student_retention_subjects s
    WHERE s.subject_id = NEW.student_id
  ) THEN
    INSERT INTO private.student_retention_subjects (subject_id, subject_kind)
    SELECT u.id, 'active'
    FROM auth.users u
    JOIN public.profiles p ON p.id = u.id
    WHERE u.id = NEW.student_id
      AND p.role = 'student'
    ON CONFLICT (subject_id) DO NOTHING;
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM private.student_retention_subjects s
    WHERE s.subject_id = NEW.student_id
  ) THEN
    RAISE EXCEPTION
      'student_id must identify a registered academic subject';
  END IF;

  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.ensure_student_subject_for_record()
  FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS ensure_assessment_attempt_student_subject
  ON public.assessment_attempts;
CREATE TRIGGER ensure_assessment_attempt_student_subject
BEFORE INSERT OR UPDATE OF student_id ON public.assessment_attempts
FOR EACH ROW
EXECUTE FUNCTION private.ensure_student_subject_for_record();

DROP TRIGGER IF EXISTS ensure_assessment_result_student_subject
  ON public.assessment_results;
CREATE TRIGGER ensure_assessment_result_student_subject
BEFORE INSERT OR UPDATE OF student_id ON public.assessment_results
FOR EACH ROW
EXECUTE FUNCTION private.ensure_student_subject_for_record();

DROP TRIGGER IF EXISTS ensure_enrollment_student_subject
  ON public.enrollments;
CREATE TRIGGER ensure_enrollment_student_subject
BEFORE INSERT OR UPDATE OF student_id ON public.enrollments
FOR EACH ROW
EXECUTE FUNCTION private.ensure_student_subject_for_record();

COMMENT ON TABLE private.student_retention_subjects IS
  'Private pseudonymous identity registry that decouples retained academic records from Supabase Auth users. Direct client access is revoked.';
