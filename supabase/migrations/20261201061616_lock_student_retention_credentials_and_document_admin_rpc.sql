-- Lock down the Vault credential hash table and document the admin-only read endpoint.
ALTER TABLE private.student_retention_cron_credentials ENABLE ROW LEVEL SECURITY;

COMMENT ON TABLE private.student_retention_cases IS
  'Private audit and lifecycle registry for 7-day inactive student account notices and anonymized deletion. No direct API access.';
COMMENT ON TABLE private.student_retention_cron_credentials IS
  'Private SHA-256 hash of the scheduled worker bearer secret. Plaintext credential is kept only in Supabase Vault.';
COMMENT ON FUNCTION public.admin_list_student_retention_cases() IS
  'Intentional SECURITY DEFINER read endpoint: checks current_user_is_admin() before returning deletion-notice data; no service credentials or write actions are exposed.';
