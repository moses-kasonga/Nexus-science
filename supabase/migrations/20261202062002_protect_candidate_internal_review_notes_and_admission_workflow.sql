CREATE TABLE public.candidate_application_internal_notes (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  application_id uuid NOT NULL
    REFERENCES public.candidate_applications(id) ON DELETE CASCADE,
  decision_status text NOT NULL
    CHECK (decision_status IN ('under_review','accepted')),
  note text NOT NULL
    CHECK (length(btrim(note)) > 0),
  created_by uuid NULL
    REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);

CREATE INDEX candidate_app_internal_notes_latest_idx
  ON public.candidate_application_internal_notes(application_id,created_at DESC);

ALTER TABLE public.candidate_application_internal_notes ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.candidate_application_internal_notes
  FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.candidate_application_internal_notes TO authenticated;

CREATE POLICY candidate_app_internal_notes_admin_select
  ON public.candidate_application_internal_notes
  FOR SELECT TO authenticated
  USING ((SELECT public.current_user_is_admin()));

-- Preserve any existing internal notes before clearing the applicant-visible field.
INSERT INTO public.candidate_application_internal_notes(
  application_id,decision_status,note,created_by,created_at
)
SELECT ca.id,ca.status,ca.review_note,ca.reviewed_by,
       coalesce(ca.reviewed_at,ca.updated_at,ca.created_at)
FROM public.candidate_applications ca
WHERE ca.status IN ('under_review','accepted')
  AND nullif(btrim(ca.review_note),'') IS NOT NULL;

UPDATE public.candidate_applications
   SET review_note=NULL
 WHERE status IN ('under_review','accepted')
   AND review_note IS NOT NULL;

ALTER POLICY candidate_applications_admin_select
  ON public.candidate_applications
  USING ((SELECT public.current_user_is_admin()));

CREATE OR REPLACE FUNCTION public.submit_candidate_application(
  p_phone text,
  p_birth_date date,
  p_nationality text,
  p_country_of_residence text,
  p_city text,
  p_education_level text,
  p_desired_program text,
  p_motivation text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_id uuid;
  v_motivation text := btrim(coalesce(p_motivation,''));
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Connexion requise';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.profiles p
    WHERE p.id=auth.uid()
      AND p.role='student'
  ) THEN
    RAISE EXCEPTION 'Seuls les comptes élèves peuvent déposer un dossier candidat';
  END IF;

  IF nullif(btrim(p_phone),'') IS NULL
     OR nullif(btrim(p_nationality),'') IS NULL
     OR nullif(btrim(p_country_of_residence),'') IS NULL
     OR nullif(btrim(p_city),'') IS NULL
     OR nullif(btrim(p_education_level),'') IS NULL
     OR nullif(btrim(p_desired_program),'') IS NULL
     OR length(v_motivation) < 40 THEN
    RAISE EXCEPTION 'Veuillez compléter les champs obligatoires ; la motivation doit contenir au moins 40 caractères';
  END IF;

  IF p_birth_date IS NOT NULL AND p_birth_date > CURRENT_DATE THEN
    RAISE EXCEPTION 'La date de naissance ne peut pas être dans le futur';
  END IF;

  INSERT INTO public.candidate_applications (
    user_id, phone, birth_date, nationality, country_of_residence,
    city, education_level, desired_program, motivation, status, updated_at
  )
  VALUES (
    auth.uid(), left(btrim(p_phone),40), p_birth_date,
    left(btrim(p_nationality),100), left(btrim(p_country_of_residence),100),
    left(btrim(p_city),120), left(btrim(p_education_level),120),
    left(btrim(p_desired_program),160), left(v_motivation,5000),
    'submitted', pg_catalog.now()
  )
  ON CONFLICT (user_id) DO UPDATE SET
    phone=excluded.phone,
    birth_date=excluded.birth_date,
    nationality=excluded.nationality,
    country_of_residence=excluded.country_of_residence,
    city=excluded.city,
    education_level=excluded.education_level,
    desired_program=excluded.desired_program,
    motivation=excluded.motivation,
    status='submitted',
    review_note=NULL,
    reviewed_by=NULL,
    reviewed_at=NULL,
    updated_at=pg_catalog.now()
  WHERE public.candidate_applications.status='rejected'
  RETURNING id INTO v_id;

  IF v_id IS NULL THEN
    RAISE EXCEPTION 'Votre dossier existe déjà et est en cours de traitement. Contactez l’administration pour toute modification.';
  END IF;

  RETURN v_id;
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
