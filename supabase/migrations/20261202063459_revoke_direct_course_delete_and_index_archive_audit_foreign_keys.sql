DROP POLICY IF EXISTS courses_admin_delete ON public.courses;
REVOKE DELETE ON TABLE public.courses FROM authenticated;

CREATE INDEX IF NOT EXISTS courses_archived_by_idx
  ON public.courses(archived_by);

CREATE INDEX IF NOT EXISTS course_archive_history_changed_by_idx
  ON private.course_archive_history(changed_by);
