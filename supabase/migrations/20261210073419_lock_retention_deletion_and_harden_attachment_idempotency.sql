-- Promote Staging-validated retention deletion locks and attachment idempotency.

-- Preserve Production-specific RLS, grants, constraints and foreign-key actions.

CREATE OR REPLACE FUNCTION private.block_retention_for_community_group_owner()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  IF NEW.owner_id IS NOT NULL THEN
    PERFORM 1
      FROM private.student_retention_cases AS c
     WHERE c.user_id = NEW.owner_id
       AND c.status = 'deleting'
     FOR UPDATE;

    IF FOUND THEN
      RAISE EXCEPTION 'Account deletion is in progress; group ownership cannot be assigned'
        USING ERRCODE = '55000';
    END IF;

    UPDATE private.student_retention_cases AS c
       SET status = 'blocked',
           worker_locked_until = NULL,
           retry_after = NULL,
           last_error_code = 'community_group_requires_transfer',
           updated_at = pg_catalog.clock_timestamp()
     WHERE c.user_id = NEW.owner_id
       AND c.status IN (
         'awaiting_email_confirmation','notice_pending','notification_failed',
         'notified','blocked','delete_failed'
       );
  END IF;

  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.block_retention_for_community_moderator()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  IF NEW.user_id IS NOT NULL
     AND NEW.role = 'owner_moderator'
     AND NEW.status = 'active' THEN
    PERFORM 1
      FROM private.student_retention_cases AS c
     WHERE c.user_id = NEW.user_id
       AND c.status = 'deleting'
     FOR UPDATE;

    IF FOUND THEN
      RAISE EXCEPTION 'Account deletion is in progress; moderator assignment is blocked'
        USING ERRCODE = '55000';
    END IF;

    UPDATE private.student_retention_cases AS c
       SET status = 'blocked',
           worker_locked_until = NULL,
           retry_after = NULL,
           last_error_code = 'community_group_requires_transfer',
           updated_at = pg_catalog.clock_timestamp()
     WHERE c.user_id = NEW.user_id
       AND c.status IN (
         'awaiting_email_confirmation','notice_pending','notification_failed',
         'notified','blocked','delete_failed'
       );
  END IF;

  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.block_retention_for_teacher_application()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  PERFORM 1
    FROM private.student_retention_cases AS c
   WHERE c.user_id = NEW.user_id
     AND c.status = 'deleting'
   FOR UPDATE;

  IF FOUND THEN
    RAISE EXCEPTION 'Account deletion is in progress; teacher applications are blocked'
      USING ERRCODE = '55000';
  END IF;

  UPDATE private.student_retention_cases AS c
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

CREATE OR REPLACE FUNCTION private.community_reserve_message_attachment_impl(p_group_id uuid, p_request_key uuid, p_filename text, p_mime_type text, p_byte_size bigint, p_caption text DEFAULT ''::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_existing public.community_message_attachments%ROWTYPE;
  v_message_id uuid;
  v_attachment_id uuid := pg_catalog.gen_random_uuid();
  v_storage_path text;
  v_caption text;
  v_pending_count integer;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '28000';
  END IF;
  IF p_request_key IS NULL THEN
    RAISE EXCEPTION 'Request key required' USING ERRCODE = '22023';
  END IF;
  IF NOT private.is_community_member(p_group_id) THEN
    RAISE EXCEPTION 'Active group membership required' USING ERRCODE = '42501';
  END IF;
  IF pg_catalog.char_length(pg_catalog.btrim(COALESCE(p_filename, ''))) NOT BETWEEN 1 AND 255 THEN
    RAISE EXCEPTION 'Invalid filename' USING ERRCODE = '22023';
  END IF;
  IF p_mime_type IS NULL OR p_mime_type NOT IN (
    'image/jpeg','image/png','image/webp','application/pdf',
    'audio/webm','audio/ogg','audio/mp4'
  ) THEN
    RAISE EXCEPTION 'Unsupported file type' USING ERRCODE = '22023';
  END IF;
  IF p_byte_size IS NULL OR p_byte_size < 1 OR p_byte_size > 10485760 THEN
    RAISE EXCEPTION 'File exceeds the 10 MB limit' USING ERRCODE = '22023';
  END IF;

  SELECT *
    INTO v_existing
    FROM public.community_message_attachments
   WHERE uploaded_by = v_user_id
     AND request_key = p_request_key
   FOR UPDATE;

  IF FOUND THEN
    IF v_existing.group_id <> p_group_id
       OR v_existing.original_filename <> p_filename
       OR v_existing.mime_type <> p_mime_type
       OR v_existing.byte_size <> p_byte_size THEN
      RAISE EXCEPTION 'Idempotency key reused with different attachment metadata'
        USING ERRCODE = '22023';
    END IF;

    RETURN pg_catalog.jsonb_build_object(
      'attachment_id',v_existing.id,
      'message_id',v_existing.message_id,
      'storage_path',v_existing.storage_path,
      'status',v_existing.status
    );
  END IF;

  PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_user_id::text, 9137));

  SELECT *
    INTO v_existing
    FROM public.community_message_attachments
   WHERE uploaded_by = v_user_id
     AND request_key = p_request_key
   FOR UPDATE;

  IF FOUND THEN
    IF v_existing.group_id <> p_group_id
       OR v_existing.original_filename <> p_filename
       OR v_existing.mime_type <> p_mime_type
       OR v_existing.byte_size <> p_byte_size THEN
      RAISE EXCEPTION 'Idempotency key reused with different attachment metadata'
        USING ERRCODE = '22023';
    END IF;

    RETURN pg_catalog.jsonb_build_object(
      'attachment_id',v_existing.id,
      'message_id',v_existing.message_id,
      'storage_path',v_existing.storage_path,
      'status',v_existing.status
    );
  END IF;

  SELECT pg_catalog.count(*)::integer
    INTO v_pending_count
    FROM public.community_message_attachments
   WHERE uploaded_by = v_user_id
     AND status = 'pending'
     AND created_at > pg_catalog.now() - interval '24 hours';

  IF v_pending_count >= 10 THEN
    RAISE EXCEPTION 'Too many pending community attachments; finalize or retry later'
      USING ERRCODE = '54000';
  END IF;

  v_caption := COALESCE(NULLIF(pg_catalog.btrim(p_caption), ''), p_filename);
  IF pg_catalog.char_length(v_caption) > 4000 THEN
    RAISE EXCEPTION 'Caption too long' USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.community_messages(group_id,user_id,type,content,publication_status)
  VALUES (p_group_id,v_user_id,'attachment',v_caption,'pending')
  RETURNING id INTO v_message_id;

  v_storage_path := p_group_id::text || '/' || v_message_id::text || '/' || v_attachment_id::text;

  INSERT INTO public.community_message_attachments(
    id,message_id,group_id,uploaded_by,request_key,storage_path,
    original_filename,mime_type,byte_size,status
  ) VALUES (
    v_attachment_id,v_message_id,p_group_id,v_user_id,p_request_key,v_storage_path,
    p_filename,p_mime_type,p_byte_size,'pending'
  );

  RETURN pg_catalog.jsonb_build_object(
    'attachment_id',v_attachment_id,
    'message_id',v_message_id,
    'storage_path',v_storage_path,
    'status','pending'
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.prevent_retention_locked_assignment()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_user_id uuid;
BEGIN
  IF TG_NARGS <> 1
     OR NOT (
       (TG_TABLE_NAME IN ('courses','course_teachers') AND TG_ARGV[0] = 'teacher_id')
       OR (TG_TABLE_NAME = 'teacher_invitations' AND TG_ARGV[0] = 'created_by')
     ) THEN
    RAISE EXCEPTION 'Invalid retention assignment guard configuration'
      USING ERRCODE = '22023';
  END IF;

  v_user_id := NULLIF(pg_catalog.to_jsonb(NEW) ->> TG_ARGV[0], '')::uuid;
  IF v_user_id IS NULL THEN
    RETURN NEW;
  END IF;

  PERFORM 1
    FROM private.student_retention_cases AS c
   WHERE c.user_id = v_user_id
     AND c.status = 'deleting'
   FOR UPDATE;

  IF FOUND THEN
    RAISE EXCEPTION 'Account deletion is in progress; staff responsibility cannot be assigned'
      USING ERRCODE = '55000';
  END IF;

  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.student_account_last_activity(p_user_id uuid)
 RETURNS timestamp with time zone
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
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

CREATE OR REPLACE FUNCTION public.claim_student_retention_work(p_batch_size integer DEFAULT 20)
 RETURNS TABLE(case_id uuid, action text, user_id uuid, recipient_email text, first_name text, preferred_language text, last_activity_at timestamp with time zone, delete_after timestamp with time zone)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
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
    AND NOT EXISTS (
      SELECT 1 FROM public.course_teachers AS ct WHERE ct.teacher_id = u.id
    )
    AND NOT EXISTS (
      SELECT 1 FROM public.courses AS co WHERE co.teacher_id = u.id
    )
    AND NOT EXISTS (
      SELECT 1 FROM public.teacher_invitations AS ti WHERE ti.created_by = u.id
    )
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

CREATE OR REPLACE FUNCTION public.prevent_role_change()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  IF OLD.role IS DISTINCT FROM NEW.role THEN
    PERFORM 1
      FROM private.student_retention_cases AS c
     WHERE c.user_id = OLD.id
       AND c.status = 'deleting'
     FOR UPDATE;

    IF FOUND THEN
      RAISE EXCEPTION 'Account deletion is in progress; role changes are blocked'
        USING ERRCODE = '55000';
    END IF;

    IF NOT public.current_user_is_admin() THEN
      RAISE EXCEPTION 'Modification du rôle non autorisée'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.prevent_retention_locked_assignment() FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS courses_prevent_retention_locked_teacher ON public.courses;

CREATE TRIGGER courses_prevent_retention_locked_teacher
BEFORE INSERT OR UPDATE OF teacher_id ON public.courses
FOR EACH ROW EXECUTE FUNCTION private.prevent_retention_locked_assignment('teacher_id');

DROP TRIGGER IF EXISTS course_teachers_prevent_retention_locked_teacher ON public.course_teachers;

CREATE TRIGGER course_teachers_prevent_retention_locked_teacher
BEFORE INSERT OR UPDATE OF teacher_id ON public.course_teachers
FOR EACH ROW EXECUTE FUNCTION private.prevent_retention_locked_assignment('teacher_id');

DROP TRIGGER IF EXISTS teacher_invitations_prevent_retention_locked_creator ON public.teacher_invitations;

CREATE TRIGGER teacher_invitations_prevent_retention_locked_creator
BEFORE INSERT OR UPDATE OF created_by ON public.teacher_invitations
FOR EACH ROW EXECUTE FUNCTION private.prevent_retention_locked_assignment('created_by');
