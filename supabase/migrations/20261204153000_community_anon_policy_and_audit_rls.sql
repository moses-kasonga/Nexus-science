-- Separate anonymous public-group visibility from authenticated membership/admin reads.
-- Defense in depth: keep the private visibility audit table inaccessible to API roles.

DROP POLICY IF EXISTS community_groups_read_visible ON public.community_groups;

CREATE POLICY community_groups_read_public_anon
ON public.community_groups
FOR SELECT
TO anon
USING (
  deletion_state = 'active'
  AND visibility = 'public'
);

CREATE POLICY community_groups_read_visible_authenticated
ON public.community_groups
FOR SELECT
TO authenticated
USING (
  (
    deletion_state = 'active'
    AND (
      visibility = 'public'
      OR private.is_community_member(id)
      OR (SELECT public.current_user_is_admin())
    )
  )
  OR (
    deletion_state = 'deleting'
    AND (
      deletion_requested_by = (SELECT auth.uid())
      OR (SELECT public.current_user_is_admin())
    )
  )
);

ALTER TABLE public.community_group_visibility_audit ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.community_group_visibility_audit FROM PUBLIC, anon, authenticated;
