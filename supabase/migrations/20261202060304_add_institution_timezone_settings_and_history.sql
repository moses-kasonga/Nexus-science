CREATE SCHEMA IF NOT EXISTS private AUTHORIZATION postgres;
REVOKE ALL ON SCHEMA private FROM PUBLIC, anon, authenticated, service_role;

CREATE TABLE private.institution_settings (
  singleton boolean PRIMARY KEY DEFAULT true CHECK (singleton IS TRUE),
  timezone_name text NOT NULL,
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_by uuid NULL REFERENCES auth.users(id) ON DELETE SET NULL
);

CREATE TABLE private.institution_timezone_history (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  old_timezone_name text NULL,
  new_timezone_name text NOT NULL,
  changed_by uuid NULL REFERENCES auth.users(id) ON DELETE SET NULL,
  changed_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  reason text NOT NULL,
  source text NOT NULL CHECK (source IN ('bootstrap','admin_rpc'))
);

CREATE INDEX institution_timezone_history_changed_at_idx
  ON private.institution_timezone_history (changed_at DESC, id DESC);

ALTER TABLE private.institution_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.institution_timezone_history ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON private.institution_settings FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON private.institution_timezone_history FROM PUBLIC, anon, authenticated, service_role;

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA private
  REVOKE ALL ON TABLES FROM PUBLIC;

INSERT INTO private.institution_settings(singleton, timezone_name)
VALUES (true, 'Africa/Luanda')
ON CONFLICT (singleton) DO NOTHING;

INSERT INTO private.institution_timezone_history(
  old_timezone_name, new_timezone_name, changed_by, reason, source
)
SELECT NULL, 'Africa/Luanda', NULL, 'Initial institutional timezone default.', 'bootstrap'
WHERE NOT EXISTS (
  SELECT 1 FROM private.institution_timezone_history
);

CREATE OR REPLACE FUNCTION private.prevent_institution_timezone_history_mutation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  RAISE EXCEPTION 'Institution timezone history is append-only';
END;
$function$;

REVOKE ALL ON FUNCTION private.prevent_institution_timezone_history_mutation() FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER institution_timezone_history_no_mutation
BEFORE UPDATE OR DELETE ON private.institution_timezone_history
FOR EACH ROW
EXECUTE FUNCTION private.prevent_institution_timezone_history_mutation();

CREATE OR REPLACE FUNCTION public.get_institution_timezone()
RETURNS text
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_timezone text;
BEGIN
  IF NOT public.current_user_is_admin() THEN
    RAISE EXCEPTION 'Accès réservé à l’administration'
      USING ERRCODE = '42501';
  END IF;

  SELECT s.timezone_name
    INTO v_timezone
    FROM private.institution_settings s
   WHERE s.singleton IS TRUE;

  IF v_timezone IS NULL THEN
    RAISE EXCEPTION 'Fuseau horaire institutionnel non configuré';
  END IF;

  RETURN v_timezone;
END;
$function$;

CREATE OR REPLACE FUNCTION public.set_institution_timezone(
  p_timezone text,
  p_reason text
)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_timezone text := btrim(p_timezone);
  v_reason text := btrim(p_reason);
  v_old_timezone text;
BEGIN
  IF NOT public.current_user_is_admin() THEN
    RAISE EXCEPTION 'Accès réservé à l’administration'
      USING ERRCODE = '42501';
  END IF;

  IF v_timezone IS NULL
     OR length(v_timezone) > 100
     OR NOT EXISTS (
       SELECT 1
       FROM pg_catalog.pg_timezone_names tz
       WHERE tz.name = v_timezone
     ) THEN
    RAISE EXCEPTION 'Fuseau horaire IANA invalide';
  END IF;

  IF v_reason IS NULL OR length(v_reason) < 3 OR length(v_reason) > 1000 THEN
    RAISE EXCEPTION 'Le motif doit contenir entre 3 et 1000 caractères';
  END IF;

  SELECT s.timezone_name
    INTO v_old_timezone
    FROM private.institution_settings s
   WHERE s.singleton IS TRUE
   FOR UPDATE;

  IF v_old_timezone IS NULL THEN
    RAISE EXCEPTION 'Paramètres institutionnels introuvables';
  END IF;

  IF v_old_timezone IS DISTINCT FROM v_timezone THEN
    UPDATE private.institution_settings
       SET timezone_name = v_timezone,
           updated_at = pg_catalog.now(),
           updated_by = auth.uid()
     WHERE singleton IS TRUE;

    INSERT INTO private.institution_timezone_history(
      old_timezone_name, new_timezone_name, changed_by, reason, source
    )
    VALUES (
      v_old_timezone, v_timezone, auth.uid(), v_reason, 'admin_rpc'
    );
  END IF;

  RETURN v_timezone;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_institution_timezone_history(
  p_limit integer DEFAULT 50
)
RETURNS TABLE(
  id bigint,
  old_timezone_name text,
  new_timezone_name text,
  changed_by uuid,
  changed_at timestamptz,
  reason text,
  source text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  IF NOT public.current_user_is_admin() THEN
    RAISE EXCEPTION 'Accès réservé à l’administration'
      USING ERRCODE = '42501';
  END IF;

  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 100 THEN
    RAISE EXCEPTION 'La limite doit être comprise entre 1 et 100';
  END IF;

  RETURN QUERY
  SELECT h.id, h.old_timezone_name, h.new_timezone_name,
         h.changed_by, h.changed_at, h.reason, h.source
  FROM private.institution_timezone_history h
  ORDER BY h.id DESC
  LIMIT p_limit;
END;
$function$;

REVOKE ALL ON FUNCTION public.get_institution_timezone() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.set_institution_timezone(text,text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.get_institution_timezone_history(integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_institution_timezone() TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_institution_timezone(text,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_institution_timezone_history(integer) TO authenticated;
