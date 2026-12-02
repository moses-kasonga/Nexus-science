-- Use the canonical SECURITY DEFINER admin predicate in privileged code paths.
CREATE OR REPLACE FUNCTION public.prevent_role_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  IF OLD.role IS DISTINCT FROM NEW.role
       AND NOT public.current_user_is_admin() THEN
    RAISE EXCEPTION 'Modification du rôle non autorisée';
  END IF;

  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.publish_homepage_content()
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_content jsonb;
BEGIN
  IF NOT public.current_user_is_admin() THEN
    RAISE EXCEPTION 'Accès réservé à l’administration.'
      USING ERRCODE = '42501';
  END IF;

  SELECT content
    INTO v_content
    FROM public.homepage_content_drafts
   WHERE id = 'singleton';

  IF v_content IS NULL THEN
    RAISE EXCEPTION 'Aucun brouillon de page d’accueil à publier.'
      USING ERRCODE = 'P0002';
  END IF;

  INSERT INTO public.homepage_content_published
    (id, content, published_by, published_at)
  VALUES
    ('singleton', v_content, auth.uid(), now())
  ON CONFLICT (id) DO UPDATE
    SET content = EXCLUDED.content,
        published_by = EXCLUDED.published_by,
        published_at = EXCLUDED.published_at;
END;
$function$;
