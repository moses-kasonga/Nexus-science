-- Public website and authenticated clients may read published content.
-- Changes must pass through the administrator-guarded publish RPC.
REVOKE INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER
ON TABLE public.homepage_content_published
FROM anon, authenticated;
