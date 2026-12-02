DROP FUNCTION IF EXISTS public.consume_moise_quota(integer);

CREATE OR REPLACE FUNCTION public.consume_moise_quota()
RETURNS TABLE(
  is_allowed boolean,
  used_today integer,
  remaining_today integer
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_limit CONSTANT integer := 50;
  v_day date := (pg_catalog.now() AT TIME ZONE 'UTC')::date;
  v_count integer;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentification requise.'
      USING ERRCODE='42501';
  END IF;

  INSERT INTO public.moise_usage AS u(user_id,day,message_count)
  VALUES (v_uid,v_day,1)
  ON CONFLICT (user_id,day)
  DO UPDATE
    SET message_count=u.message_count+1
    WHERE u.message_count < v_limit
  RETURNING u.message_count INTO v_count;

  IF v_count IS NULL THEN
    SELECT u.message_count
      INTO v_count
      FROM public.moise_usage u
     WHERE u.user_id=v_uid
       AND u.day=v_day;

    RETURN QUERY SELECT false,coalesce(v_count,0),0;
  ELSE
    RETURN QUERY SELECT true,v_count,v_limit-v_count;
  END IF;
END;
$function$;

REVOKE ALL ON FUNCTION public.consume_moise_quota() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.consume_moise_quota() TO authenticated, service_role;
