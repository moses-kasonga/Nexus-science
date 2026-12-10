-- Grant the Edge Function service role the minimum read privilege it needs
-- to inspect community attachment reservations during finalization.
grant select on table public.community_message_attachments to service_role;

-- Verification:
-- select has_table_privilege('service_role', 'public.community_message_attachments', 'SELECT');
-- Rollback:
-- revoke select on table public.community_message_attachments from service_role;
