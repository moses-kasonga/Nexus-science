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
BEGIN
  IF NOT public.current_user_is_admin() THEN
    RAISE EXCEPTION 'Réservé aux administrateurs';
  END IF;

  IF p_status NOT IN ('under_review', 'accepted', 'rejected') THEN
    RAISE EXCEPTION 'Statut de traitement invalide';
  END IF;

  UPDATE public.candidate_applications
     SET status = p_status,
         review_note = left(nullif(btrim(p_review_note), ''), 2000),
         reviewed_by = auth.uid(),
         reviewed_at = now(),
         updated_at = now()
   WHERE id = p_application_id
     AND status IN ('submitted', 'under_review');

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Dossier introuvable ou déjà traité';
  END IF;
END;
$function$;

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
