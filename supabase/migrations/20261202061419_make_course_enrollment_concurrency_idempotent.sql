CREATE OR REPLACE FUNCTION public.enroll_in_course(p_course_id uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_student uuid := auth.uid();
  v_id uuid;
  v_status text;
BEGIN
  IF v_student IS NULL THEN
    RAISE EXCEPTION 'Connexion requise';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.profiles p
    WHERE p.id = v_student
      AND p.role = 'student'
  ) THEN
    RAISE EXCEPTION 'Seuls les comptes élèves peuvent s’inscrire à une formation';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.courses c
    WHERE c.id = p_course_id
      AND c.published = true
  ) THEN
    RAISE EXCEPTION 'Formation indisponible';
  END IF;

  INSERT INTO public.enrollments (
    course_id, student_id, status, granted_by
  )
  VALUES (
    p_course_id, v_student, 'active', NULL
  )
  ON CONFLICT (course_id, student_id) DO NOTHING
  RETURNING id INTO v_id;

  IF v_id IS NOT NULL THEN
    RETURN v_id;
  END IF;

  SELECT e.id, e.status
    INTO v_id, v_status
    FROM public.enrollments e
   WHERE e.course_id = p_course_id
     AND e.student_id = v_student
   FOR SHARE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Impossible de confirmer l’inscription';
  END IF;

  IF v_status = 'revoked' THEN
    RAISE EXCEPTION 'Votre accès à cette formation a été retiré par l’administration';
  END IF;

  RETURN v_id;
END;
$function$;
