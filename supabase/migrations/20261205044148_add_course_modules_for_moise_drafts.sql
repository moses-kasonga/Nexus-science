-- NEXUS SCIENCE — MOÏSE course draft structure
-- Applied first to Staging. Existing lessons remain attached to their course
-- with module_id NULL for backward compatibility.

begin;

create table public.course_modules (
  id uuid primary key default gen_random_uuid(),
  course_id uuid not null references public.courses(id) on delete cascade,
  title text not null,
  description text,
  order_index integer not null default 0,
  created_by uuid not null default auth.uid() references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint course_modules_title_length check (char_length(btrim(title)) between 1 and 200),
  constraint course_modules_description_length check (description is null or char_length(description) <= 10000),
  constraint course_modules_order_nonnegative check (order_index >= 0),
  constraint course_modules_course_order_unique unique (course_id, order_index),
  constraint course_modules_id_course_unique unique (id, course_id)
);

alter table public.lessons add column module_id uuid;

alter table public.lessons
  add constraint lessons_module_course_fkey
  foreign key (module_id, course_id)
  references public.course_modules(id, course_id)
  on delete restrict;

alter table public.lessons alter column published set default false;

create index course_modules_course_order_idx
  on public.course_modules(course_id, order_index);

create index lessons_module_order_idx
  on public.lessons(module_id, order_index)
  where module_id is not null;

alter table public.course_modules enable row level security;

revoke all on public.course_modules from anon, public;
grant select, insert, update, delete on public.course_modules to authenticated;

create policy course_modules_admin_select
  on public.course_modules for select to authenticated
  using (public.current_user_is_admin());

create policy course_modules_course_reader_select
  on public.course_modules for select to authenticated
  using (
    exists (
      select 1 from public.courses c
      where c.id = course_modules.course_id
        and (c.published = true or public.has_course_access(c.id))
    )
  );

create policy course_modules_admin_insert
  on public.course_modules for insert to authenticated
  with check (public.current_user_is_admin() and created_by = auth.uid());

create policy course_modules_admin_update
  on public.course_modules for update to authenticated
  using (public.current_user_is_admin())
  with check (public.current_user_is_admin());

create policy course_modules_admin_delete
  on public.course_modules for delete to authenticated
  using (public.current_user_is_admin());

commit;
