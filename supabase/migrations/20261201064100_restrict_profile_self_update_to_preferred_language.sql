REVOKE UPDATE ON TABLE public.profiles FROM authenticated;
GRANT UPDATE (preferred_language) ON TABLE public.profiles TO authenticated;

COMMENT ON COLUMN public.profiles.preferred_language IS
  'The only profile column directly editable by authenticated clients; all other profile changes require trusted server-side logic.';
