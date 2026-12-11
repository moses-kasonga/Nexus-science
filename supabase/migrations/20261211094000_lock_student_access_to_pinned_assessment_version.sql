-- A student who already owns an attempt must not read a later current version.
-- They can only read their own pinned in-progress version, or their own version
-- after results are published.

drop policy if exists assessment_questions_read_access on public.assessment_questions;
create policy assessment_questions_read_access
on public.assessment_questions
for select to authenticated
using (
  exists (
    select 1
    from public.assessments a
    where a.id = assessment_questions.assessment_id
      and (
        public.current_user_is_admin()
        or public.is_assigned_teacher(a.course_id)
        or (
          a.published
          and assessment_questions.version_id = a.current_version_id
          and public.has_course_access(a.course_id)
          and not exists (
            select 1
            from public.assessment_attempts owned
            where owned.assessment_id = a.id
              and owned.student_id = (select auth.uid())
          )
        )
        or exists (
          select 1
          from public.assessment_attempts aa
          where aa.assessment_id = a.id
            and aa.assessment_version_id = assessment_questions.version_id
            and aa.student_id = (select auth.uid())
            and (
              aa.status = 'in_progress'
              or (aa.status = 'submitted' and a.results_published)
            )
        )
      )
  )
);

drop policy if exists assessment_options_read_access on public.assessment_options;
create policy assessment_options_read_access
on public.assessment_options
for select to authenticated
using (
  exists (
    select 1
    from public.assessment_questions q
    join public.assessments a on a.id = q.assessment_id
    where q.id = assessment_options.question_id
      and (
        public.current_user_is_admin()
        or public.is_assigned_teacher(a.course_id)
        or (
          a.published
          and q.version_id = a.current_version_id
          and public.has_course_access(a.course_id)
          and not exists (
            select 1
            from public.assessment_attempts owned
            where owned.assessment_id = a.id
              and owned.student_id = (select auth.uid())
          )
        )
        or exists (
          select 1
          from public.assessment_attempts aa
          where aa.assessment_id = a.id
            and aa.assessment_version_id = q.version_id
            and aa.student_id = (select auth.uid())
            and (
              aa.status = 'in_progress'
              or (aa.status = 'submitted' and a.results_published)
            )
        )
      )
  )
);
