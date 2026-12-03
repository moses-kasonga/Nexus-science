-- NEXUS SCIENCE student inactivity retention and pre-deletion notice.
-- Security-sensitive objects stay in the non-exposed private schema.
-- This migration was applied to nexus-science-staging only.


CREATE SCHEMA IF NOT EXISTS private AUTHORIZATION postgres;
REVOKE ALL ON SCHEMA private FROM PUBLIC, anon, authenticated, service_role;

CREATE TABLE IF NOT EXISTS private.student_retention_cases (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  user_id uuid,
  anonymized_user_id uuid,
  last_activity_at timestamptz NOT NULL,
  last_activity_source text NOT NULL CHECK (last_activity_source IN ('session_refresh','last_sign_in','account_created')),
  status text NOT NULL CHECK (status IN (
    'awaiting_email_confirmation','notice_pending','notification_failed',
    'notified','blocked','delete_failed','deleting',
    'auth_deleted_pending_anonymization','cancelled','excluded','anonymized'
  )),
  notice_attempts integer NOT NULL DEFAULT 0 CHECK (notice_attempts >= 0),
  delete_attempts integer NOT NULL DEFAULT 0 CHECK (delete_attempts >= 0),
  finalize_attempts integer NOT NULL DEFAULT 0 CHECK (finalize_attempts >= 0),
  notice_sent_at timestamptz,
  delete_after timestamptz,
  retry_after timestamptz,
  worker_locked_until timestamptz,
  last_error_code text,
  cancelled_at timestamptz,
  completed_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
  CONSTRAINT student_retention_notice_deadline_check
    CHECK (delete_after IS NULL OR notice_sent_at IS NOT NULL AND delete_after >= notice_sent_at + interval '24 hours'),
  CONSTRAINT student_retention_user_state_check
    CHECK ((status = 'anonymized' AND user_id IS NULL AND anonymized_user_id IS NOT NULL)
        OR (status <> 'anonymized' AND user_id IS NOT NULL))
);

CREATE UNIQUE INDEX IF NOT EXISTS student_retention_one_active_case_per_user
  ON private.student_retention_cases(user_id)
  WHERE user_id IS NOT NULL
    AND status IN (
      'awaiting_email_confirmation','notice_pending','notification_failed',
      'notified','blocked','delete_failed','deleting',
      'auth_deleted_pending_anonymization'
    );

CREATE INDEX IF NOT EXISTS student_retention_work_idx
  ON private.student_retention_cases(status, retry_after, delete_after, worker_locked_until)
  WHERE user_id IS NOT NULL;

ALTER TABLE private.student_retention_cases ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.student_retention_cases FROM PUBLIC, anon, authenticated, service_role;

CREATE TABLE IF NOT EXISTS private.student_retention_cron_credentials (
  singleton boolean PRIMARY KEY DEFAULT true CHECK (singleton),
  secret_hash text NOT NULL
);
REVOKE ALL ON private.student_retention_cron_credentials FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION private.student_account_last_activity(p_user_id uuid)
RETURNS timestamptz
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT CASE
    WHEN session_activity.refreshed_at IS NOT NULL
      THEN GREATEST(base_activity.last_activity_at, session_activity.refreshed_at)
    ELSE base_activity.last_activity_at
  END
  FROM (
    SELECT u.id, COALESCE(u.last_sign_in_at, u.created_at) AS last_activity_at
    FROM auth.users AS u
    WHERE u.id = p_user_id
  ) AS base_activity
  LEFT JOIN LATERAL (
    SELECT pg_catalog.timezone('UTC', pg_catalog.max(s.refreshed_at)) AS refreshed_at
    FROM auth.sessions AS s
    WHERE s.user_id = base_activity.id
  ) AS session_activity ON true
$function$;

REVOKE ALL ON FUNCTION private.student_account_last_activity(uuid) FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.verify_student_retention_cron_token(p_token text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT p_token IS NOT NULL
     AND pg_catalog.length(p_token) = 64
     AND EXISTS (
       SELECT 1
       FROM private.student_retention_cron_credentials AS c
       WHERE c.singleton
         AND c.secret_hash = pg_catalog.encode(extensions.digest(p_token, 'sha256'), 'hex')
     )
$function$;

REVOKE ALL ON FUNCTION public.verify_student_retention_cron_token(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.verify_student_retention_cron_token(text) TO service_role;

CREATE OR REPLACE FUNCTION public.claim_student_retention_work(p_batch_size integer DEFAULT 20)
RETURNS TABLE (
  case_id uuid,
  action text,
  user_id uuid,
  recipient_email text,
  first_name text,
  preferred_language text,
  last_activity_at timestamptz,
  delete_after timestamptz
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_now timestamptz := pg_catalog.clock_timestamp();
  v_limit integer := LEAST(GREATEST(COALESCE(p_batch_size, 20), 1), 50);
BEGIN
  UPDATE private.student_retention_cases AS c
     SET status = 'cancelled',
         cancelled_at = v_now,
         worker_locked_until = NULL,
         retry_after = NULL,
         last_error_code = NULL,
         updated_at = v_now
   WHERE c.user_id IS NOT NULL
     AND c.status IN (
       'awaiting_email_confirmation','notice_pending','notification_failed',
       'notified','blocked','delete_failed'
     )
     AND private.student_account_last_activity(c.user_id) > c.last_activity_at;

  UPDATE private.student_retention_cases AS c
     SET status = 'excluded',
         worker_locked_until = NULL,
         retry_after = NULL,
         last_error_code = 'role_changed',
         updated_at = v_now
   WHERE c.user_id IS NOT NULL
     AND c.status IN (
       'awaiting_email_confirmation','notice_pending','notification_failed',
       'notified','blocked','delete_failed'
     )
     AND EXISTS (SELECT 1 FROM auth.users AS u WHERE u.id = c.user_id)
     AND NOT EXISTS (
       SELECT 1 FROM public.profiles AS p
       WHERE p.id = c.user_id AND p.role = 'student'
     );

  UPDATE private.student_retention_cases AS c
     SET status = 'blocked',
         worker_locked_until = NULL,
         retry_after = NULL,
         last_error_code = 'staff_assignment_requires_review',
         updated_at = v_now
   WHERE c.user_id IS NOT NULL
     AND c.status IN ('notice_pending','notification_failed','notified','delete_failed')
     AND (
       EXISTS (SELECT 1 FROM public.course_teachers AS ct WHERE ct.teacher_id = c.user_id)
       OR EXISTS (SELECT 1 FROM public.courses AS co WHERE co.teacher_id = c.user_id)
       OR EXISTS (SELECT 1 FROM public.teacher_invitations AS ti WHERE ti.created_by = c.user_id)
     );

  UPDATE private.student_retention_cases AS c
     SET status = 'notice_pending',
         retry_after = NULL,
         last_error_code = NULL,
         updated_at = v_now
    FROM auth.users AS u
   WHERE c.user_id = u.id
     AND c.status = 'awaiting_email_confirmation'
     AND u.email_confirmed_at IS NOT NULL
     AND u.email IS NOT NULL
     AND private.student_account_last_activity(c.user_id) <= v_now - interval '6 days';

  INSERT INTO private.student_retention_cases (
    user_id, last_activity_at, last_activity_source, status
  )
  SELECT
    u.id,
    activity.last_activity_at,
    CASE
      WHEN activity.refreshed_at IS NOT NULL
       AND activity.refreshed_at > COALESCE(u.last_sign_in_at, u.created_at)
        THEN 'session_refresh'
      WHEN u.last_sign_in_at IS NOT NULL THEN 'last_sign_in'
      ELSE 'account_created'
    END,
    CASE
      WHEN u.email_confirmed_at IS NOT NULL AND u.email IS NOT NULL
        THEN 'notice_pending'
      ELSE 'awaiting_email_confirmation'
    END
  FROM auth.users AS u
  JOIN public.profiles AS p ON p.id = u.id AND p.role = 'student'
  LEFT JOIN LATERAL (
    SELECT pg_catalog.timezone('UTC', pg_catalog.max(s.refreshed_at)) AS refreshed_at
    FROM auth.sessions AS s
    WHERE s.user_id = u.id
  ) AS session_activity ON true
  CROSS JOIN LATERAL (
    SELECT
      GREATEST(
        COALESCE(u.last_sign_in_at, u.created_at),
        COALESCE(session_activity.refreshed_at, COALESCE(u.last_sign_in_at, u.created_at))
      ) AS last_activity_at,
      session_activity.refreshed_at
  ) AS activity
  WHERE activity.last_activity_at <= v_now - interval '6 days'
    AND NOT EXISTS (SELECT 1 FROM public.course_teachers AS ct WHERE ct.teacher_id = u.id)
    AND NOT EXISTS (SELECT 1 FROM public.courses AS co WHERE co.teacher_id = u.id)
    AND NOT EXISTS (SELECT 1 FROM public.teacher_invitations AS ti WHERE ti.created_by = u.id)
  ON CONFLICT DO NOTHING;

  RETURN QUERY
  WITH candidates AS MATERIALIZED (
    SELECT
      c.id AS retention_case_id,
      c.user_id AS retention_user_id,
      CASE
        WHEN c.status IN ('notice_pending','notification_failed') THEN 'notify'
        WHEN c.status IN ('notified','delete_failed','deleting')
          AND NOT EXISTS (SELECT 1 FROM auth.users AS u WHERE u.id = c.user_id)
          THEN 'finalize'
        WHEN c.status IN ('notified','delete_failed','deleting')
          AND c.delete_after <= v_now
          THEN 'delete'
        WHEN c.status = 'auth_deleted_pending_anonymization' THEN 'finalize'
        ELSE NULL
      END AS work_action
    FROM private.student_retention_cases AS c
    WHERE c.user_id IS NOT NULL
      AND (c.worker_locked_until IS NULL OR c.worker_locked_until < v_now)
      AND (c.retry_after IS NULL OR c.retry_after <= v_now)
      AND (
        c.status IN ('notice_pending','notification_failed','auth_deleted_pending_anonymization')
        OR (c.status IN ('notified','delete_failed','deleting') AND c.delete_after <= v_now)
      )
    ORDER BY
      CASE
        WHEN c.status IN ('notice_pending','notification_failed') THEN 1
        WHEN c.status = 'auth_deleted_pending_anonymization' THEN 2
        ELSE 3
      END,
      COALESCE(c.delete_after, c.created_at)
    LIMIT v_limit
    FOR UPDATE OF c SKIP LOCKED
  ),
  claimed AS (
    UPDATE private.student_retention_cases AS c
       SET status = CASE
             WHEN candidates.work_action = 'delete' THEN 'deleting'
             WHEN candidates.work_action = 'finalize' THEN 'auth_deleted_pending_anonymization'
             ELSE c.status
           END,
           notice_attempts = c.notice_attempts + CASE WHEN candidates.work_action = 'notify' THEN 1 ELSE 0 END,
           delete_attempts = c.delete_attempts + CASE WHEN candidates.work_action = 'delete' THEN 1 ELSE 0 END,
           finalize_attempts = c.finalize_attempts + CASE WHEN candidates.work_action = 'finalize' THEN 1 ELSE 0 END,
           worker_locked_until = v_now + interval '10 minutes',
           updated_at = v_now
      FROM candidates
     WHERE c.id = candidates.retention_case_id
     RETURNING c.id, c.user_id, c.status, c.last_activity_at, c.delete_after, candidates.work_action
  )
  SELECT
    claimed.id,
    claimed.work_action,
    claimed.user_id,
    u.email::text,
    p.first_name,
    p.preferred_language,
    claimed.last_activity_at,
    claimed.delete_after
  FROM claimed
  LEFT JOIN auth.users AS u ON u.id = claimed.user_id
  LEFT JOIN public.profiles AS p ON p.id = claimed.user_id
  WHERE claimed.work_action IS NOT NULL;
END;
$function$;

REVOKE ALL ON FUNCTION public.claim_student_retention_work(integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.claim_student_retention_work(integer) TO service_role;

CREATE OR REPLACE FUNCTION public.mark_student_retention_notice_sent(p_case_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_case private.student_retention_cases%ROWTYPE;
  v_now timestamptz := pg_catalog.clock_timestamp();
  v_current_activity timestamptz;
BEGIN
  SELECT * INTO v_case
  FROM private.student_retention_cases
  WHERE id = p_case_id
  FOR UPDATE;

  IF NOT FOUND OR v_case.status NOT IN ('notice_pending','notification_failed') THEN
    RETURN false;
  END IF;

  v_current_activity := private.student_account_last_activity(v_case.user_id);

  IF v_current_activity IS NULL OR v_current_activity > v_case.last_activity_at THEN
    UPDATE private.student_retention_cases
       SET status = 'cancelled',
           cancelled_at = v_now,
           worker_locked_until = NULL,
           retry_after = NULL,
           last_error_code = NULL,
           updated_at = v_now
     WHERE id = p_case_id;
    RETURN false;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.profiles
    WHERE id = v_case.user_id AND role = 'student'
  ) THEN
    UPDATE private.student_retention_cases
       SET status = 'excluded',
           worker_locked_until = NULL,
           last_error_code = 'role_changed',
           updated_at = v_now
     WHERE id = p_case_id;
    RETURN false;
  END IF;

  UPDATE private.student_retention_cases
     SET status = 'notified',
         notice_sent_at = v_now,
         delete_after = GREATEST(v_now + interval '24 hours', last_activity_at + interval '7 days'),
         retry_after = NULL,
         worker_locked_until = NULL,
         last_error_code = NULL,
         updated_at = v_now
   WHERE id = p_case_id;

  RETURN true;
END;
$function$;

REVOKE ALL ON FUNCTION public.mark_student_retention_notice_sent(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.mark_student_retention_notice_sent(uuid) TO service_role;

CREATE OR REPLACE FUNCTION public.mark_student_retention_notice_failed(p_case_id uuid, p_error_code text)
RETURNS void
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $function$
  UPDATE private.student_retention_cases
     SET status = 'notification_failed',
         retry_after = pg_catalog.clock_timestamp() + interval '30 minutes',
         worker_locked_until = NULL,
         last_error_code = CASE
           WHEN p_error_code IN ('smtp_not_configured','app_origin_invalid','email_missing','smtp_delivery_failed')
             THEN p_error_code
           ELSE 'notification_delivery_failed'
         END,
         updated_at = pg_catalog.clock_timestamp()
   WHERE id = p_case_id
     AND status IN ('notice_pending','notification_failed')
$function$;

REVOKE ALL ON FUNCTION public.mark_student_retention_notice_failed(uuid,text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.mark_student_retention_notice_failed(uuid,text) TO service_role;

CREATE OR REPLACE FUNCTION public.mark_student_retention_delete_failed(p_case_id uuid, p_error_code text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user_id uuid;
  v_auth_exists boolean;
  v_now timestamptz := pg_catalog.clock_timestamp();
BEGIN
  SELECT user_id INTO v_user_id
  FROM private.student_retention_cases
  WHERE id = p_case_id
  FOR UPDATE;

  IF NOT FOUND THEN RETURN; END IF;

  SELECT EXISTS (SELECT 1 FROM auth.users WHERE id = v_user_id) INTO v_auth_exists;

  UPDATE private.student_retention_cases
     SET status = CASE WHEN v_auth_exists THEN 'delete_failed' ELSE 'auth_deleted_pending_anonymization' END,
         retry_after = v_now + interval '30 minutes',
         worker_locked_until = NULL,
         last_error_code = CASE
           WHEN p_error_code IN ('auth_delete_failed','anonymization_failed')
             THEN p_error_code
           ELSE 'retention_processing_failed'
         END,
         updated_at = v_now
   WHERE id = p_case_id;
END;
$function$;

REVOKE ALL ON FUNCTION public.mark_student_retention_delete_failed(uuid,text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.mark_student_retention_delete_failed(uuid,text) TO service_role;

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


-- Restrict retention PII reads to the server-side Edge Function.
CREATE OR REPLACE FUNCTION public.admin_list_student_retention_cases()
RETURNS TABLE (
  case_id uuid,
  first_name text,
  last_name text,
  email text,
  status text,
  last_activity_at timestamptz,
  notice_sent_at timestamptz,
  delete_after timestamptz,
  last_error_code text,
  notice_attempts integer,
  created_at timestamptz
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT
    c.id,
    p.first_name,
    p.last_name,
    u.email::text,
    c.status,
    c.last_activity_at,
    c.notice_sent_at,
    c.delete_after,
    c.last_error_code,
    c.notice_attempts,
    c.created_at
  FROM private.student_retention_cases AS c
  LEFT JOIN public.profiles AS p ON p.id = c.user_id
  LEFT JOIN auth.users AS u ON u.id = c.user_id
  WHERE c.status IN (
    'awaiting_email_confirmation','notice_pending','notification_failed',
    'notified','blocked','delete_failed','deleting',
    'auth_deleted_pending_anonymization'
  )
  ORDER BY
    CASE c.status
      WHEN 'notified' THEN 1
      WHEN 'notification_failed' THEN 2
      WHEN 'notice_pending' THEN 3
      WHEN 'blocked' THEN 4
      ELSE 5
    END,
    c.delete_after NULLS LAST,
    c.created_at
$function$;

REVOKE ALL ON FUNCTION public.admin_list_student_retention_cases() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_list_student_retention_cases() TO service_role;

COMMENT ON FUNCTION public.admin_list_student_retention_cases() IS
  'Service-role-only data accessor. The admin-student-retention-list Edge Function verifies the caller JWT and administrator profile before invoking this function.';



-- Recovery metadata required by the post-Auth finalizer.
ALTER TABLE private.student_retention_cases
  ADD COLUMN IF NOT EXISTS anonymization_prepared_at timestamptz;

ALTER TABLE private.student_retention_cron_credentials ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.student_retention_cases
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON TABLE private.student_retention_cron_credentials
  FROM PUBLIC, anon, authenticated, service_role;

-- Deletion must be re-authorized immediately before the Auth API call.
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
  SELECT * INTO v_case
  FROM private.student_retention_cases
  WHERE id = p_case_id
  FOR UPDATE;

  IF NOT FOUND
     OR v_case.status <> 'deleting'
     OR v_case.user_id IS NULL
     OR v_case.notice_sent_at IS NULL
     OR v_case.delete_after IS NULL
     OR v_case.delete_after > v_now
     OR v_case.notice_sent_at + interval '24 hours' > v_now THEN
    RETURN false;
  END IF;

  v_activity := private.student_account_last_activity(v_case.user_id);
  IF v_activity IS NULL OR v_activity > v_case.last_activity_at THEN
    UPDATE private.student_retention_cases
       SET status = 'cancelled',
           cancelled_at = v_now,
           worker_locked_until = NULL,
           retry_after = NULL,
           last_error_code = NULL,
           updated_at = v_now
     WHERE id = p_case_id;
    RETURN false;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.profiles
    WHERE id = v_case.user_id AND role = 'student'
  ) THEN
    UPDATE private.student_retention_cases
       SET status = 'excluded',
           worker_locked_until = NULL,
           retry_after = NULL,
           last_error_code = 'role_changed',
           updated_at = v_now
     WHERE id = p_case_id;
    RETURN false;
  END IF;

  IF EXISTS (SELECT 1 FROM public.course_teachers WHERE teacher_id = v_case.user_id)
     OR EXISTS (SELECT 1 FROM public.courses WHERE teacher_id = v_case.user_id)
     OR EXISTS (SELECT 1 FROM public.teacher_invitations WHERE created_by = v_case.user_id)
     OR EXISTS (SELECT 1 FROM public.teacher_applications WHERE user_id = v_case.user_id) THEN
    UPDATE private.student_retention_cases
       SET status = 'blocked',
           worker_locked_until = NULL,
           retry_after = NULL,
           last_error_code = 'staff_assignment_requires_review',
           updated_at = v_now
     WHERE id = p_case_id;
    RETURN false;
  END IF;

  RETURN EXISTS (SELECT 1 FROM auth.users WHERE id = v_case.user_id);
END;
$function$;

REVOKE ALL ON FUNCTION public.authorize_student_account_deletion(uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.authorize_student_account_deletion(uuid)
  TO service_role;

-- Block any case created for an existing teacher applicant.
CREATE OR REPLACE FUNCTION private.block_retention_case_with_teacher_application()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NEW.user_id IS NOT NULL
     AND EXISTS (
       SELECT 1 FROM public.teacher_applications ta
       WHERE ta.user_id = NEW.user_id
     ) THEN
    NEW.status := 'blocked';
    NEW.worker_locked_until := NULL;
    NEW.retry_after := NULL;
    NEW.last_error_code := 'teacher_application_requires_review';
  END IF;
  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.block_retention_case_with_teacher_application()
  FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS block_retention_case_with_teacher_application
  ON private.student_retention_cases;
CREATE TRIGGER block_retention_case_with_teacher_application
BEFORE INSERT ON private.student_retention_cases
FOR EACH ROW
EXECUTE FUNCTION private.block_retention_case_with_teacher_application();

-- If a teacher application is created later, immediately block any open case.
CREATE OR REPLACE FUNCTION private.block_retention_for_teacher_application()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  UPDATE private.student_retention_cases c
     SET status = 'blocked',
         worker_locked_until = NULL,
         retry_after = NULL,
         last_error_code = 'teacher_application_requires_review',
         updated_at = pg_catalog.clock_timestamp()
   WHERE c.user_id = NEW.user_id
     AND c.status IN (
       'awaiting_email_confirmation','notice_pending','notification_failed',
       'notified','blocked','delete_failed'
     );
  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.block_retention_for_teacher_application()
  FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS block_retention_for_teacher_application
  ON public.teacher_applications;
CREATE TRIGGER block_retention_for_teacher_application
AFTER INSERT OR UPDATE OF user_id ON public.teacher_applications
FOR EACH ROW
EXECUTE FUNCTION private.block_retention_for_teacher_application();

COMMENT ON TABLE private.student_retention_cases IS
  'Private audit and lifecycle registry for inactive student notices, deletion and academic anonymization. No direct API access.';
COMMENT ON TABLE private.student_retention_cron_credentials IS
  'Private SHA-256 hash of the scheduled worker bearer secret; plaintext credential is held only in Supabase Vault.';
COMMENT ON FUNCTION public.admin_list_student_retention_cases() IS
  'Service-role-only PII accessor. The admin Edge Function verifies the caller session and current administrator role.';
