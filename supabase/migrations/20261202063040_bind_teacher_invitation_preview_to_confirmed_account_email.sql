CREATE OR REPLACE FUNCTION public.redeem_teacher_invitation(p_token text)
RETURNS TABLE(email text, expires_at timestamptz)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT ti.email, ti.expires_at
  FROM public.teacher_invitations ti
  JOIN auth.users u
    ON u.id=auth.uid()
   AND u.email_confirmed_at IS NOT NULL
  JOIN public.profiles p
    ON p.id=u.id
   AND p.role='student'
  WHERE p_token IS NOT NULL
    AND length(p_token) BETWEEN 32 AND 128
    AND ti.token_hash=encode(extensions.digest(p_token,'sha256'),'hex')
    AND ti.expires_at>pg_catalog.now()
    AND ti.used_at IS NULL
    AND ti.revoked_at IS NULL
    AND lower(btrim(ti.email))=lower(btrim(u.email))
  LIMIT 1;
$function$;

REVOKE ALL ON FUNCTION public.redeem_teacher_invitation(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.redeem_teacher_invitation(text) TO authenticated;
