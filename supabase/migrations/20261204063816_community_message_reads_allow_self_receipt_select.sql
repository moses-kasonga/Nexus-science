-- Allow users to read their own receipt rows so duplicate checks remain
-- idempotent, while exposing reader identities only to the author of a message.

DROP POLICY IF EXISTS community_message_reads_select_own_message_author
ON public.community_message_reads;

CREATE POLICY community_message_reads_select_author_or_self
ON public.community_message_reads
FOR SELECT
TO authenticated
USING (
  private.is_community_member(group_id)
  AND (
    user_id = (SELECT auth.uid())
    OR EXISTS (
      SELECT 1
      FROM public.community_messages AS message
      WHERE message.id = community_message_reads.message_id
        AND message.group_id = community_message_reads.group_id
        AND message.user_id = (SELECT auth.uid())
        AND message.deleted_at IS NULL
        AND message.publication_status = 'published'
        AND message.session_id IS NULL
    )
  )
);
