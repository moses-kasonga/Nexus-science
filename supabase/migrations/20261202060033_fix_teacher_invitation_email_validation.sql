-- Fix a double-escaped dot in the production email regex.
-- Serialize same-address invitation replacement and reject null/oversized values.
CREATE OR REPLACE FUNCTION public.create_teacher_invitation(p_email text)
RETURNS TABLE(invitation_id uuid, raw_token text, email text, expires_at timestamptz)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_email text := lower(btrim(p_email));
  v_token text;
  v_id uuid;
  v_expires timestamptz := now() + interval '12 hours';
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM public.profiles p
    WHERE p.id = auth.uid()
      AND p.role = 'admin'
  ) THEN
    RAISE EXCEPTION 'Réservé aux administrateurs';
  END IF;

  IF v_email IS NULL
     OR length(v_email) > 254
     OR v_email !~ '^[^@[:space:]]+@[^@[:space:]]+[.][^@[:space:]]+$' THEN
    RAISE EXCEPTION 'Adresse e-mail invalide';
  END IF;

  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(v_email, 0)
  );

  UPDATE public.teacher_invitations ti
     SET revoked_at = pg_catalog.now()
   WHERE lower(ti.email) = v_email
     AND ti.used_at IS NULL
     AND ti.revoked_at IS NULL
     AND ti.expires_at > pg_catalog.now();

  v_token := translate(
    encode(extensions.gen_random_bytes(32), 'base64'),
    '+/=',
    '-_'
  );

  INSERT INTO public.teacher_invitations (email, token_hash, expires_at, created_by)
  VALUES (
    v_email,
    encode(extensions.digest(v_token, 'sha256'), 'hex'),
    v_expires,
    auth.uid()
  )
  RETURNING id INTO v_id;

  RETURN QUERY SELECT v_id, v_token, v_email, v_expires;
END;
$function$;
