drop policy if exists courses_select_authenticated on public.courses;
create policy courses_select_authenticated on public.courses for select to authenticated
  using (published = true or (select public.has_course_access(id)));