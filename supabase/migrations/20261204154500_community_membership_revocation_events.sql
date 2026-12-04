-- Notify only the removed member so their client can close the private group channel.
-- The notice table is exposed for Realtime but row-readable only by its target user.

CREATE TABLE IF NOT EXISTS public.community_membership_revocations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  group_id uuid NOT NULL,
  user_id uuid NOT NULL,
  changed_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS community_membership_revocations_user_created_idx
  ON public.community_membership_revocations (user_id, created_at DESC);

ALTER TABLE public.community_membership_revocations ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.community_membership_revocations FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.community_membership_revocations TO authenticated;

CREATE POLICY community_membership_revocations_read_self
ON public.community_membership_revocations
FOR SELECT TO authenticated
USING (user_id = (SELECT auth.uid()));

CREATE OR REPLACE FUNCTION private.capture_community_membership_revocation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF TG_OP = 'DELETE' THEN
    IF OLD.status = 'active' THEN
      DELETE FROM public.community_membership_revocations
      WHERE created_at < now() - interval '30 days';

      INSERT INTO public.community_membership_revocations (group_id, user_id, changed_by)
      VALUES (OLD.group_id, OLD.user_id, auth.uid());
    END IF;
    RETURN OLD;
  END IF;

  IF OLD.status = 'active' AND NEW.status <> 'active' THEN
    DELETE FROM public.community_membership_revocations
    WHERE created_at < now() - interval '30 days';

    INSERT INTO public.community_membership_revocations (group_id, user_id, changed_by)
    VALUES (OLD.group_id, OLD.user_id, auth.uid());
  END IF;

  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.capture_community_membership_revocation() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS community_membership_revocation_after_delete ON public.community_members;
CREATE TRIGGER community_membership_revocation_after_delete
AFTER DELETE ON public.community_members
FOR EACH ROW
EXECUTE FUNCTION private.capture_community_membership_revocation();

DROP TRIGGER IF EXISTS community_membership_revocation_after_status_change ON public.community_members;
CREATE TRIGGER community_membership_revocation_after_status_change
AFTER UPDATE OF status ON public.community_members
FOR EACH ROW
EXECUTE FUNCTION private.capture_community_membership_revocation();

DO $publication$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_publication_tables
    WHERE pubname = 'supabase_realtime'
      AND schemaname = 'public'
      AND tablename = 'community_membership_revocations'
  ) THEN
    ALTER PUBLICATION supabase_realtime
      ADD TABLE public.community_membership_revocations;
  END IF;
END;
$publication$;
