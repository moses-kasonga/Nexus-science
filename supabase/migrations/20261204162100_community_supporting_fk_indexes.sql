-- Cover foreign-key lookup and cascade paths introduced by Community Phase 1.
-- These indexes keep member/message cleanup and ownership lookups bounded.

create index if not exists community_groups_created_by_idx
  on public.community_groups(created_by);
create index if not exists community_groups_deletion_requested_by_idx
  on public.community_groups(deletion_requested_by);
create index if not exists community_message_reads_user_id_idx
  on public.community_message_reads(user_id);
create index if not exists community_message_user_hides_message_id_idx
  on public.community_message_user_hides(message_id);
create index if not exists community_messages_deleted_by_idx
  on public.community_messages(deleted_by);
create index if not exists community_messages_user_id_idx
  on public.community_messages(user_id);
create index if not exists live_participants_user_id_idx
  on public.live_participants(user_id);
create index if not exists live_sessions_host_id_idx
  on public.live_sessions(host_id);
