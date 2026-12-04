-- Allow empty content only for globally deleted Community messages.
alter table public.community_messages
  drop constraint community_messages_content_check;

alter table public.community_messages
  add constraint community_messages_content_check
  check (
    (deleted_at is null and char_length(btrim(content)) between 1 and 4000)
    or
    (deleted_at is not null and content = '')
  );