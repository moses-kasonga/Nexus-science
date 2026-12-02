-- 1) Colonne de publication sur courses ; on préserve la visibilité actuelle des cours existants
alter table public.courses add column if not exists published boolean not null default false;
update public.courses set published = true where published is distinct from true;

-- 2) Fonctions d'autorisation, autonomes (SECURITY DEFINER requis : course_teachers/enrollments/profiles
-- ne sont pas lisibles par un simple utilisateur connecté)
create or replace function public.is_course_teacher(p_course_id uuid)
returns boolean
language sql
security definer
set search_path = ''
stable
as $$
  select exists (
    select 1 from public.course_teachers ct
    where ct.course_id = p_course_id and ct.teacher_id = auth.uid()
  );
$$;
revoke all on function public.is_course_teacher(uuid) from public, anon;
grant execute on function public.is_course_teacher(uuid) to authenticated;

create table if not exists public.enrollments (
  id uuid primary key default gen_random_uuid(),
  course_id uuid not null references public.courses(id) on delete cascade,
  student_id uuid not null references auth.users(id) on delete cascade,
  status text not null default 'active' check (status in ('active','revoked')),
  granted_by uuid references auth.users(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (course_id, student_id)
);
alter table public.enrollments enable row level security;

create or replace function public.has_course_access(p_course_id uuid)
returns boolean
language sql
security definer
set search_path = ''
stable
as $$
  select
    exists (select 1 from public.profiles p where p.id = auth.uid() and p.role = 'admin')
    or exists (select 1 from public.course_teachers ct where ct.course_id = p_course_id and ct.teacher_id = auth.uid())
    or exists (select 1 from public.enrollments e where e.course_id = p_course_id and e.student_id = auth.uid() and e.status = 'active');
$$;
revoke all on function public.has_course_access(uuid) from public, anon;
grant execute on function public.has_course_access(uuid) to authenticated;

-- 3) courses : remplace la règle "using (true)"
drop policy if exists courses_select_public on public.courses;
create policy courses_select_anon on public.courses for select to anon using (published = true);
create policy courses_select_authenticated on public.courses for select to authenticated
  using (published = true or (select public.is_admin()) or (select public.is_course_teacher(id)));

-- 4) lessons : remplace la règle "using (true)"
drop policy if exists lessons_select_authenticated on public.lessons;
create policy lessons_select_access on public.lessons for select to authenticated
  using ((select public.has_course_access(course_id)));

-- 5) enrollments : lecture (étudiant = soi-même, enseignant = ses cours, admin = tout) ; écriture réservée à l'admin pour l'instant
create policy enrollments_select_own on public.enrollments for select to authenticated using (student_id = auth.uid());
create policy enrollments_select_teacher on public.enrollments for select to authenticated using ((select public.is_course_teacher(course_id)));
create policy enrollments_admin_select on public.enrollments for select to authenticated using ((select public.is_admin()));
create policy enrollments_admin_insert on public.enrollments for insert to authenticated with check ((select public.is_admin()));
create policy enrollments_admin_update on public.enrollments for update to authenticated using ((select public.is_admin())) with check ((select public.is_admin()));
create policy enrollments_admin_delete on public.enrollments for delete to authenticated using ((select public.is_admin()));