-- Trigger execution does not require client EXECUTE privilege.
-- Keep the trigger attached while preventing direct PostgREST RPC invocation.
REVOKE ALL ON FUNCTION public.prevent_assessment_delete_with_history()
FROM PUBLIC, anon, authenticated, service_role;
