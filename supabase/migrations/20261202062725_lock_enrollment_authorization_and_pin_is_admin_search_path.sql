CREATE OR REPLACE FUNCTION public.is_admin()
RETURNS boolean
LANGUAGE sql
STABLE
SET search_path TO ''
AS $function$
  SELECT EXISTS (
    SELECT 1
    FROM public.profiles p
    WHERE p.id=auth.uid()
      AND p.role='admin'
  );
$function$;

CREATE OR REPLACE FUNCTION public.enroll_in_course(p_course_id uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_student uuid := auth.uid();
  v_profile_id uuid;
  v_course_id uuid;
  v_id uuid;
  v_status text;
BEGIN
  IF v_student IS NULL THEN
    RAISE EXCEPTION 'Connexion requise';
  END IF;

  SELECT p.id
    INTO v_profile_id
    FROM public.profiles p
   WHERE p.id=v_student
     AND p.role='student'
   FOR SHARE;

  IF v_profile_id IS NULL THEN
    RAISE EXCEPTION 'Seuls les comptes élèves peuvent s’inscrire à une formation';
  END IF;

  SELECT c.id
    INTO v_course_id
    FROM public.courses c
   WHERE c.id=p_course_id
     AND c.published=true
   FOR SHARE;

  IF v_course_id IS NULL THEN
    RAISE EXCEPTION 'Formation indisponible';
  END IF;

  SELECT e.id,e.status
    INTO v_id,v_status
    FROM public.enrollments e
   WHERE e.course_id=p_course_id
     AND e.student_id=v_student
   FOR UPDATE;

  IF FOUND THEN
    IF v_status='revoked' THEN
      RAISE EXCEPTION 'Votre accès à cette formation a été retiré par l’administration';
    END IF;
    RETURN v_id;
  END IF;

  INSERT INTO public.enrollments(course_id,student_id,status,granted_by)
  VALUES(p_course_id,v_student,'active',NULL)
  ON CONFLICT(course_id,student_id) DO NOTHING
  RETURNING id INTO v_id;

  IF v_id IS NOT NULL THEN
    RETURN v_id;
  END IF;

  SELECT e.id,e.status
    INTO v_id,v_status
    FROM public.enrollments e
   WHERE e.course_id=p_course_id
     AND e.student_id=v_student
   FOR UPDATE;

  IF v_id IS NULL THEN
    RAISE EXCEPTION 'Inscription non confirmée ; veuillez réessayer';
  END IF;

  IF v_status='revoked' THEN
    RAISE EXCEPTION 'Votre accès à cette formation a été retiré par l’administration';
  END IF;

  RETURN v_id;
END;
$function$;
