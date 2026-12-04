-- NEXUS SCIENCE COMMUNITY — foundational schema (Phase 1)
-- Groups, local memberships and the user's community profile preferences.
-- No changes to existing authentication, academic roles, courses or retention workflows.

create table public.community_groups (
  id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(btrim(name)) between 3 and 80),
  description text not null default '' check (char_length(description) <= 2000),
  visibility text not null default 'public' check (visibility in ('public', 'private')),
  subject text not null check (subject in ('biology', 'chemistry', 'mathematics', 'physics', 'health', 'general')),
  education_level text check (education_level is null or education_level in ('high_school', 'university', 'professional', 'self_taught')),
  course_id uuid references public.courses(id) on delete set null,
  owner_id uuid not null references public.profiles(id) on delete restrict,
  created_by uuid not null default auth.uid() references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index community_groups_visibility_created_idx on public.community_groups (visibility, created_at desc);
create index community_groups_course_id_idx on public.community_groups (course_id) where course_id is not null;
create index community_groups_subject_idx on public.community_groups (subject);

create table public.community_members (
  id uuid primary key default gen_random_uuid(),
  group_id uuid not null references public.community_groups(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  role text not null default 'member' check (role in ('member', 'owner_moderator')),
  status text not null default 'active' check (status in ('pending', 'active', 'rejected', 'blocked')),
  joined_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (group_id, user_id),
  check ((status = 'active' and joined_at is not null) or status <> 'active')
);

create index community_members_user_status_idx on public.community_members (user_id, status);
create index community_members_group_status_idx on public.community_members (group_id, status);

create table public.community_preferences (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  education_level text not null check (education_level in ('high_school', 'university', 'professional', 'self_taught')),
  subjects text[] not null,
  updated_at timestamptz not null default now(),
  constraint community_preferences_exactly_two_subjects check (
    cardinality(subjects) = 2
    and subjects[1] <> subjects[2]
    and subjects <@ array['biology', 'chemistry', 'mathematics', 'physics', 'health']::text[]
  )
);

create or replace function public.is_community_member(p_group_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $function$
  select exists (
    select 1 from public.community_members cm
    where cm.group_id = p_group_id and cm.user_id = auth.uid() and cm.status = 'active'
  );
$function$;
revoke all on function public.is_community_member(uuid) from public, anon;
grant execute on function public.is_community_member(uuid) to authenticated;

create or replace function public.seed_community_group_owner()
returns trigger language plpgsql security definer set search_path = ''
as $function$
begin
  insert into public.community_members (group_id, user_id, role, status, joined_at)
  values (new.id, new.owner_id, 'owner_moderator', 'active', now());
  return new;
end;
$function$;
revoke all on function public.seed_community_group_owner() from public, anon, authenticated;

create trigger community_group_seed_owner
after insert on public.community_groups
for each row execute function public.seed_community_group_owner();

alter table public.community_groups enable row level security;
alter table public.community_members enable row level security;
alter table public.community_preferences enable row level security;

create policy community_groups_read_visible on public.community_groups
for select to anon, authenticated
using (visibility = 'public' or public.is_community_member(id) or (select public.current_user_is_admin()));

create policy community_groups_create_self on public.community_groups
for insert to authenticated
with check (owner_id = (select auth.uid()) and created_by = (select auth.uid()));

create policy community_groups_update_owner on public.community_groups
for update to authenticated
using (owner_id = (select auth.uid()) or (select public.current_user_is_admin()))
with check (owner_id = (select auth.uid()) or (select public.current_user_is_admin()));

create policy community_groups_delete_owner on public.community_groups
for delete to authenticated
using (owner_id = (select auth.uid()) or (select public.current_user_is_admin()));

create policy community_members_read_self_or_group on public.community_members
for select to authenticated
using (user_id = (select auth.uid()) or public.is_community_member(group_id) or (select public.current_user_is_admin()));

create policy community_members_join_public on public.community_members
for insert to authenticated
with check (
  user_id = (select auth.uid()) and role = 'member' and status = 'active'
  and exists (select 1 from public.community_groups g where g.id = group_id and g.visibility = 'public')
);

create policy community_members_leave on public.community_members
for delete to authenticated
using (user_id = (select auth.uid()) and role = 'member');

create policy community_preferences_read_own on public.community_preferences
for select to authenticated using (user_id = (select auth.uid()));
create policy community_preferences_insert_own on public.community_preferences
for insert to authenticated with check (user_id = (select auth.uid()));
create policy community_preferences_update_own on public.community_preferences
for update to authenticated
using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

revoke all on public.community_groups, public.community_members, public.community_preferences from anon, authenticated;
grant select on public.community_groups to anon, authenticated;
grant insert (name, description, visibility, subject, education_level, course_id, owner_id, created_by)
  on public.community_groups to authenticated;
grant update (name, description, visibility, subject, education_level, course_id)
  on public.community_groups to authenticated;
grant delete on public.community_groups to authenticated;
grant select, delete on public.community_members to authenticated;
grant insert (group_id, user_id, role, status, joined_at) on public.community_members to authenticated;
grant select, insert, update on public.community_preferences to authenticated;
