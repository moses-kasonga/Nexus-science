-- Preserve the existing feedback access rules while evaluating auth.uid()
-- once per statement instead of once per candidate row.
ALTER POLICY feedback_message_deletions_read_own
  ON public.feedback_message_deletions
  USING (user_id = (SELECT auth.uid()));

ALTER POLICY feedback_message_deletions_insert_own
  ON public.feedback_message_deletions
  WITH CHECK (
    user_id = (SELECT auth.uid())
    AND EXISTS (
      SELECT 1
      FROM public.feedback_messages AS message
      WHERE message.id = feedback_message_deletions.message_id
        AND (
          message.student_id = (SELECT auth.uid())
          OR (SELECT public.current_user_is_admin())
        )
    )
  );

ALTER POLICY feedback_messages_student_insert
  ON public.feedback_messages
  WITH CHECK (
    student_id = (SELECT auth.uid())
    AND sender_id = (SELECT auth.uid())
    AND sender_role = 'student'
    AND reply_to_id IS NULL
    AND email_sent_at IS NULL
  );

ALTER POLICY feedback_messages_read_own_or_admin
  ON public.feedback_messages
  USING (
    (
      student_id = (SELECT auth.uid())
      OR (SELECT public.current_user_is_admin())
    )
    AND NOT EXISTS (
      SELECT 1
      FROM public.feedback_message_deletions AS deletion
      WHERE deletion.message_id = feedback_messages.id
        AND deletion.user_id = (SELECT auth.uid())
    )
  );
