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
