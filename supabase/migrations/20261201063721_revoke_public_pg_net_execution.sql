REVOKE ALL ON SCHEMA net FROM PUBLIC;
REVOKE ALL ON SCHEMA net FROM anon, authenticated, service_role;
GRANT USAGE ON SCHEMA net TO postgres;

REVOKE ALL ON ALL TABLES IN SCHEMA net FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA net FROM PUBLIC, anon, authenticated, service_role;
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA net FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA net TO postgres;
