CREATE OR REPLACE FUNCTION private.block_retention_case_with_teacher_application()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NEW.user_id IS NOT NULL
     AND EXISTS (SELECT 1 FROM public.teacher_applications ta WHERE ta.user_id=NEW.user_id) THEN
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
FOR EACH ROW EXECUTE FUNCTION private.block_retention_case_with_teacher_application();
