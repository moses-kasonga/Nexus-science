create table public.community_message_reads (
  group_id uuid not null references public.community_groups(id) on delete cascade,
  message_id uuid not null references public.community_messages(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  read_at timestamptz not null default now(),
  constraint community_message_reads_pkey primary key (message_id, user_id),
  constraint community_message_reads_group_message_user_key unique (group_id, message_id, user_id)
);
create index community_message_reads_group_message_idx on public.community_message_reads (group_id, message_id, read_at desc);
alter table public.community_message_reads enable row level security;
revoke all on table public.community_message_reads from anon;
revoke all on table public.community_message_reads from authenticated;
grant select, insert on table public.community_message_reads to authenticated;
create policy community_message_reads_select_group_members on public.community_message_reads
for select to authenticated using (private.is_community_member(group_id));
create policy community_message_reads_insert_self on public.community_message_reads
for insert to authenticated with check (
  user_id = (select auth.uid())
  and private.is_community_member(group_id)
  and exists (
    select 1 from public.community_messages m
    where m.id = community_message_reads.message_id
      and m.group_id = community_message_reads.group_id
      and m.user_id <> (select auth.uid())
      and m.session_id is null
      and m.deleted_at is null
      and m.publication_status = 'published'
  )
);
alter publication supabase_realtime add table public.community_message_reads;