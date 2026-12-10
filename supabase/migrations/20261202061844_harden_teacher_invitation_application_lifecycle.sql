-- Harden the invitation/applicant lifecycle without rewriting existing applications.
CREATE OR REPLACE FUNCTION public.submit_teacher_application(
  p_token text,
  p_specialty text,
  p_qualifications text,
  p_experience text,
  p_motivation text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_email text;
  v_inv uuid;
  v_id uuid;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Connexion requise';
  END IF;

  SELECT lower(btrim(u.email))
    INTO v_email
    FROM auth.users u
   WHERE u.id = auth.uid()
     AND u.email_confirmed_at IS NOT NULL;

  IF v_email IS NULL THEN
    RAISE EXCEPTION 'Une adresse e-mail confirmée est requise pour utiliser cette invitation';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.profiles p
    WHERE p.id = auth.uid()
      AND p.role = 'student'
  ) THEN
    RAISE EXCEPTION 'Seuls les comptes élèves peuvent demander le statut enseignant';
  END IF;

  IF p_token IS NULL OR length(p_token) < 32 OR length(p_token) > 128 THEN
    RAISE EXCEPTION 'Invitation invalide, expirée, déjà utilisée ou destinée à une autre adresse e-mail';
  END IF;

  SELECT ti.id
    INTO v_inv
    FROM public.teacher_invitations ti
   WHERE ti.token_hash = encode(extensions.digest(p_token, 'sha256'), 'hex')
     AND ti.expires_at > pg_catalog.now()
     AND ti.used_at IS NULL
     AND ti.revoked_at IS NULL
     AND lower(btrim(ti.email)) = v_email
   FOR UPDATE;

  IF v_inv IS NULL THEN
    RAISE EXCEPTION 'Invitation invalide, expirée, déjà utilisée ou destinée à une autre adresse e-mail';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.teacher_applications a
    WHERE a.user_id = auth.uid()
  ) THEN
    RAISE EXCEPTION 'Une candidature existe déjà pour ce compte';
  END IF;

  INSERT INTO public.teacher_applications (
    user_id, invitation_id, specialty, qualifications, experience, motivation
  )
  VALUES (
    auth.uid(), v_inv,
    left(nullif(btrim(p_specialty), ''), 300),
    left(nullif(btrim(p_qualifications), ''), 2000),
    left(nullif(btrim(p_experience), ''), 2000),
    left(nullif(btrim(p_motivation), ''), 2000)
  )
  RETURNING id INTO v_id;

  RETURN v_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.mark_invitation_used()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_invitation_id uuid;
BEGIN
  UPDATE public.teacher_invitations ti
     SET used_at = pg_catalog.now()
   WHERE ti.id = NEW.invitation_id
     AND ti.used_at IS NULL
     AND ti.revoked_at IS NULL
     AND ti.expires_at > pg_catalog.now()
  RETURNING ti.id INTO v_invitation_id;

  IF v_invitation_id IS NULL THEN
    RAISE EXCEPTION 'Invitation indisponible : déjà utilisée, expirée ou révoquée';
  END IF;

  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.approve_teacher_application(p_application_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_app public.teacher_applications%rowtype;
  v_role text;
  v_inv_email text;
  v_inv_used_at timestamptz;
  v_inv_revoked_at timestamptz;
  v_user_email text;
BEGIN
  IF NOT public.current_user_is_admin() THEN
    RAISE EXCEPTION 'Réservé aux administrateurs';
  END IF;

  SELECT *
    INTO v_app
    FROM public.teacher_applications
   WHERE id = p_application_id
   FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Candidature introuvable';
  END IF;

  IF v_app.status <> 'pending' THEN
    RAISE EXCEPTION 'Candidature déjà traitée (statut : %)', v_app.status;
  END IF;

  SELECT p.role
    INTO v_role
    FROM public.profiles p
   WHERE p.id = v_app.user_id
   FOR UPDATE;

  IF v_role IS DISTINCT FROM 'student' THEN
    RAISE EXCEPTION 'Seul un compte élève peut être promu enseignant';
  END IF;

  SELECT lower(btrim(ti.email)), ti.used_at, ti.revoked_at
    INTO v_inv_email, v_inv_used_at, v_inv_revoked_at
    FROM public.teacher_invitations ti
   WHERE ti.id = v_app.invitation_id
   FOR SHARE;

  SELECT lower(btrim(u.email))
    INTO v_user_email
    FROM auth.users u
   WHERE u.id = v_app.user_id
     AND u.email_confirmed_at IS NOT NULL;

  IF v_inv_email IS NULL
     OR v_user_email IS NULL
     OR v_inv_email <> v_user_email
     OR v_inv_used_at IS NULL
     OR v_inv_revoked_at IS NOT NULL THEN
    RAISE EXCEPTION 'L’adresse e-mail confirmée du compte ne correspond pas à une invitation valide et consommée';
  END IF;

  UPDATE public.profiles
     SET role = 'teacher', updated_at = pg_catalog.now()
   WHERE id = v_app.user_id;

  UPDATE public.teacher_applications
     SET status = 'approved',
         reviewed_by = auth.uid(),
         reviewed_at = pg_catalog.now(),
         rejection_reason = NULL,
         updated_at = pg_catalog.now()
   WHERE id = p_application_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.reject_teacher_application(
  p_application_id uuid,
  p_reason text DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_status text;
BEGIN
  IF NOT public.current_user_is_admin() THEN
    RAISE EXCEPTION 'Réservé aux administrateurs';
  END IF;

  SELECT ta.status
    INTO v_status
    FROM public.teacher_applications ta
   WHERE ta.id = p_application_id
   FOR UPDATE;

  IF v_status IS NULL THEN
    RAISE EXCEPTION 'Candidature introuvable';
  END IF;

  IF v_status <> 'pending' THEN
    RAISE EXCEPTION 'Candidature déjà traitée (statut : %)', v_status;
  END IF;

  UPDATE public.teacher_applications
     SET status = 'rejected',
         reviewed_by = auth.uid(),
         reviewed_at = pg_catalog.now(),
         rejection_reason = left(nullif(btrim(p_reason), ''), 1000),
         updated_at = pg_catalog.now()
   WHERE id = p_application_id;
END;
$function$;

DROP POLICY IF EXISTS teacher_applications_insert_own
  ON public.teacher_applications;
DROP POLICY IF EXISTS teacher_applications_update_own_pending
  ON public.teacher_applications;
DROP POLICY IF EXISTS teacher_applications_admin_update
  ON public.teacher_applications;

ALTER POLICY teacher_applications_admin_select
  ON public.teacher_applications
  USING ((SELECT public.current_user_is_admin()));

REVOKE INSERT, UPDATE, DELETE
  ON TABLE public.teacher_applications
  FROM authenticated;

DROP POLICY IF EXISTS teacher_invitations_admin_insert
  ON public.teacher_invitations;
DROP POLICY IF EXISTS teacher_invitations_admin_delete
  ON public.teacher_invitations;

ALTER POLICY teacher_invitations_admin_select
  ON public.teacher_invitations
  USING ((SELECT public.current_user_is_admin()));

ALTER POLICY teacher_invitations_admin_update
  ON public.teacher_invitations
  USING ((SELECT public.current_user_is_admin()))
  WITH CHECK ((SELECT public.current_user_is_admin()));

REVOKE INSERT, DELETE
  ON TABLE public.teacher_invitations
  FROM authenticated;

DROP FUNCTION IF EXISTS public.validate_teacher_invitation(uuid);
