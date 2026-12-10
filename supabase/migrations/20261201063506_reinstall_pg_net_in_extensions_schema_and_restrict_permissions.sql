-- pg_net is non-relocatable and belongs in the extensions schema.
-- Cron was paused and the request queue verified empty before recreation.
CREATE SCHEMA IF NOT EXISTS extensions;
DROP EXTENSION pg_net;
CREATE EXTENSION pg_net WITH SCHEMA extensions;

REVOKE ALL ON SCHEMA net FROM PUBLIC, anon, authenticated, service_role;
GRANT USAGE ON SCHEMA net TO postgres;
REVOKE ALL ON ALL TABLES IN SCHEMA net FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA net FROM PUBLIC, anon, authenticated, service_role;
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA net FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA net TO postgres;
