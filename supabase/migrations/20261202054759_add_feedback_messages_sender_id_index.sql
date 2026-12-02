-- Add a covering index for feedback_messages.sender_id foreign key.
-- This is a performance-only change; it does not alter row visibility or writes.
CREATE INDEX IF NOT EXISTS feedback_messages_sender_id_idx
  ON public.feedback_messages USING btree (sender_id);
