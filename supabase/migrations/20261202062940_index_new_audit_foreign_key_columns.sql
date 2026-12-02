CREATE INDEX IF NOT EXISTS institution_settings_updated_by_idx
  ON private.institution_settings(updated_by);

CREATE INDEX IF NOT EXISTS institution_timezone_history_changed_by_idx
  ON private.institution_timezone_history(changed_by);

CREATE INDEX IF NOT EXISTS candidate_app_internal_notes_created_by_idx
  ON public.candidate_application_internal_notes(created_by);
