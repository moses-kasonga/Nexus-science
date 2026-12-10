-- Recheck activity/role/teacher assignments immediately before Auth deletion,
-- then schedule the private Edge Function worker every ten minutes.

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
     OR EXISTS (SELECT 1 FROM public.teacher_invitations WHERE created_by = v_case.user_id) THEN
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

REVOKE ALL ON FUNCTION public.authorize_student_account_deletion(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.authorize_student_account_deletion(uuid) TO service_role;

SELECT cron.schedule(
  'nexus-student-account-retention',
  '*/10 * * * *',
  $job$
    SELECT net.http_post(
      url := 'https://wxszuziqcbobzzunocyd.supabase.co/functions/v1/student-account-retention',
      headers := jsonb_build_object(
        'Content-Type', 'application/json',
        'apikey', (SELECT decrypted_secret FROM vault.decrypted_secrets WHERE name = 'student_retention_publishable_key'),
        'x-retention-cron-secret', (SELECT decrypted_secret FROM vault.decrypted_secrets WHERE name = 'student_retention_cron_secret')
      ),
      body := '{}'::jsonb,
      timeout_milliseconds := 10000
    );
  $job$
);
