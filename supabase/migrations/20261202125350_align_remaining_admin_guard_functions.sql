CREATE OR REPLACE FUNCTION public.moise_nexus_admin_stats()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  IF NOT public.current_user_is_admin() THEN
    RAISE EXCEPTION USING
      ERRCODE = '42501',
      MESSAGE = 'Réservé aux administrateurs';
  END IF;

  RETURN jsonb_build_object(
    'students', (SELECT count(*)::integer FROM public.profiles WHERE role = 'student'),
    'teachers', (SELECT count(*)::integer FROM public.profiles WHERE role = 'teacher'),
    'users', (SELECT count(*)::integer FROM public.profiles),
    'published_courses', (SELECT count(*)::integer FROM public.courses WHERE published = true),
    'active_enrollments', (SELECT count(*)::integer FROM public.enrollments WHERE status = 'active'),
    'generated_at', now()
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.review_candidate_application(
  p_application_id uuid,
  p_status text,
  p_review_note text DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_application public.candidate_applications%rowtype;
  v_note text := left(nullif(btrim(p_review_note),''),2000);
BEGIN
  IF NOT public.current_user_is_admin() THEN
    RAISE EXCEPTION 'Réservé aux administrateurs'
      USING ERRCODE='42501';
  END IF;

  IF p_status IS NULL OR p_status NOT IN ('under_review','accepted','rejected') THEN
    RAISE EXCEPTION 'Statut de traitement invalide';
  END IF;

  SELECT *
    INTO v_application
    FROM public.candidate_applications
   WHERE id=p_application_id
   FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Dossier introuvable';
  END IF;

  IF v_application.status NOT IN ('submitted','under_review') THEN
    RAISE EXCEPTION 'Dossier déjà traité ou en attente de nouvelle soumission';
  END IF;

  UPDATE public.candidate_applications
     SET status=p_status,
         review_note=CASE WHEN p_status='rejected' THEN v_note ELSE NULL END,
         reviewed_by=auth.uid(),
         reviewed_at=pg_catalog.now(),
         updated_at=pg_catalog.now()
   WHERE id=p_application_id;

  IF p_status IN ('under_review','accepted') AND v_note IS NOT NULL THEN
    INSERT INTO public.candidate_application_internal_notes(
      application_id,decision_status,note,created_by
    )
    VALUES(p_application_id,p_status,v_note,auth.uid());
  END IF;
END;
$function$;

ALTER POLICY candidate_applications_admin_select
  ON public.candidate_applications
  USING ((SELECT public.current_user_is_admin()));

ALTER POLICY candidate_app_internal_notes_admin_select
  ON public.candidate_application_internal_notes
  USING ((SELECT public.current_user_is_admin()));