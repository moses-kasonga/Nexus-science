ALTER TABLE public.courses
  ADD COLUMN archived_at timestamptz NULL,
  ADD COLUMN archived_by uuid NULL REFERENCES auth.users(id) ON DELETE SET NULL,
  ADD COLUMN archive_reason text NULL,
  ADD COLUMN published_before_archive boolean NULL;

CREATE INDEX courses_active_archive_order_idx
  ON public.courses(archived_at, published, name);

CREATE TABLE private.course_archive_history (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  course_id uuid NOT NULL,
  action text NOT NULL CHECK (action IN ('archived','unarchived')),
  was_published boolean NOT NULL,
  reason text NOT NULL CHECK (length(btrim(reason)) BETWEEN 3 AND 1000),
  changed_by uuid NULL REFERENCES auth.users(id) ON DELETE SET NULL,
  changed_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);

CREATE INDEX course_archive_history_course_idx
  ON private.course_archive_history(course_id, changed_at DESC, id DESC);

ALTER TABLE private.course_archive_history ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.course_archive_history
  FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION private.prevent_course_archive_history_mutation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  RAISE EXCEPTION 'Course archive history is append-only';
END;
$function$;

REVOKE ALL ON FUNCTION private.prevent_course_archive_history_mutation()
  FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER course_archive_history_no_mutation
BEFORE UPDATE OR DELETE ON private.course_archive_history
FOR EACH ROW EXECUTE FUNCTION private.prevent_course_archive_history_mutation();

CREATE OR REPLACE FUNCTION public.guard_course_archive_state()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  IF OLD.archived_at IS NULL AND NEW.archived_at IS NOT NULL THEN
    IF NOT public.current_user_is_admin() THEN
      RAISE EXCEPTION 'Seule l’administration peut archiver une formation'
        USING ERRCODE='42501';
    END IF;

    IF NEW.published IS DISTINCT FROM false
       OR NEW.published_before_archive IS DISTINCT FROM OLD.published
       OR NEW.archived_by IS DISTINCT FROM auth.uid()
       OR NEW.archive_reason IS NULL
       OR length(btrim(NEW.archive_reason)) NOT BETWEEN 3 AND 1000 THEN
      RAISE EXCEPTION 'État d’archivage invalide';
    END IF;

    INSERT INTO private.course_archive_history(
      course_id, action, was_published, reason, changed_by
    )
    VALUES (
      OLD.id, 'archived', OLD.published, btrim(NEW.archive_reason), auth.uid()
    );

    RETURN NEW;
  END IF;

  IF OLD.archived_at IS NOT NULL AND NEW.archived_at IS NULL THEN
    IF NOT public.current_user_is_admin() THEN
      RAISE EXCEPTION 'Seule l’administration peut restaurer une formation archivée'
        USING ERRCODE='42501';
    END IF;

    IF NEW.published IS DISTINCT FROM OLD.published_before_archive
       OR NEW.published_before_archive IS NOT NULL
       OR NEW.archived_by IS DISTINCT FROM auth.uid()
       OR NEW.archive_reason IS NULL
       OR length(btrim(NEW.archive_reason)) NOT BETWEEN 3 AND 1000 THEN
      RAISE EXCEPTION 'État de restauration invalide';
    END IF;

    INSERT INTO private.course_archive_history(
      course_id, action, was_published, reason, changed_by
    )
    VALUES (
      OLD.id, 'unarchived', coalesce(OLD.published_before_archive,false),
      btrim(NEW.archive_reason), auth.uid()
    );

    RETURN NEW;
  END IF;

  IF OLD.archived_at IS NOT NULL THEN
    IF ROW(
      NEW.name, NEW.category, NEW.description, NEW.teacher_id,
      NEW.published, NEW.subcategory, NEW.level, NEW.course_type,
      NEW.duration_minutes
    ) IS DISTINCT FROM ROW(
      OLD.name, OLD.category, OLD.description, OLD.teacher_id,
      OLD.published, OLD.subcategory, OLD.level, OLD.course_type,
      OLD.duration_minutes
    ) THEN
      RAISE EXCEPTION 'Une formation archivée ne peut pas être modifiée avant sa restauration'
        USING ERRCODE='55000';
    END IF;
  ELSIF ROW(
      NEW.archived_by, NEW.archive_reason, NEW.published_before_archive
    ) IS DISTINCT FROM ROW(
      OLD.archived_by, OLD.archive_reason, OLD.published_before_archive
    ) THEN
    RAISE EXCEPTION 'Les métadonnées d’archivage ne peuvent être modifiées que par la transition dédiée'
      USING ERRCODE='55000';
  END IF;

  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION public.guard_course_archive_state()
  FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS guard_course_archive_state ON public.courses;
CREATE TRIGGER guard_course_archive_state
BEFORE UPDATE ON public.courses
FOR EACH ROW EXECUTE FUNCTION public.guard_course_archive_state();

CREATE OR REPLACE FUNCTION public.prevent_course_physical_delete()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  RAISE EXCEPTION 'La suppression physique des formations est désactivée. Archivez la formation.'
    USING ERRCODE='55000';
END;
$function$;

REVOKE ALL ON FUNCTION public.prevent_course_physical_delete()
  FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS prevent_course_physical_delete ON public.courses;
CREATE TRIGGER prevent_course_physical_delete
BEFORE DELETE ON public.courses
FOR EACH ROW EXECUTE FUNCTION public.prevent_course_physical_delete();

CREATE OR REPLACE FUNCTION public.archive_course(
  p_course_id uuid,
  p_reason text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_course public.courses%rowtype;
  v_reason text := btrim(p_reason);
BEGIN
  IF NOT public.current_user_is_admin() THEN
    RAISE EXCEPTION 'Réservé aux administrateurs'
      USING ERRCODE='42501';
  END IF;

  IF v_reason IS NULL OR length(v_reason) NOT BETWEEN 3 AND 1000 THEN
    RAISE EXCEPTION 'Le motif doit contenir entre 3 et 1000 caractères';
  END IF;

  SELECT * INTO v_course
  FROM public.courses
  WHERE id=p_course_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Formation introuvable';
  END IF;

  IF v_course.archived_at IS NOT NULL THEN
    RAISE EXCEPTION 'Cette formation est déjà archivée';
  END IF;

  UPDATE public.courses
     SET published_before_archive=v_course.published,
         published=false,
         archived_at=pg_catalog.now(),
         archived_by=auth.uid(),
         archive_reason=v_reason,
         updated_at=pg_catalog.now()
   WHERE id=p_course_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.unarchive_course(
  p_course_id uuid,
  p_reason text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_course public.courses%rowtype;
  v_reason text := btrim(p_reason);
BEGIN
  IF NOT public.current_user_is_admin() THEN
    RAISE EXCEPTION 'Réservé aux administrateurs'
      USING ERRCODE='42501';
  END IF;

  IF v_reason IS NULL OR length(v_reason) NOT BETWEEN 3 AND 1000 THEN
    RAISE EXCEPTION 'Le motif doit contenir entre 3 et 1000 caractères';
  END IF;

  SELECT * INTO v_course
  FROM public.courses
  WHERE id=p_course_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Formation introuvable';
  END IF;

  IF v_course.archived_at IS NULL THEN
    RAISE EXCEPTION 'Cette formation n’est pas archivée';
  END IF;

  UPDATE public.courses
     SET published=coalesce(v_course.published_before_archive,false),
         published_before_archive=NULL,
         archived_at=NULL,
         archived_by=auth.uid(),
         archive_reason=v_reason,
         updated_at=pg_catalog.now()
   WHERE id=p_course_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_course_archive_history(
  p_course_id uuid DEFAULT NULL,
  p_limit integer DEFAULT 50
)
RETURNS TABLE(
  id bigint,
  course_id uuid,
  action text,
  was_published boolean,
  reason text,
  changed_by uuid,
  changed_at timestamptz
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  IF NOT public.current_user_is_admin() THEN
    RAISE EXCEPTION 'Réservé aux administrateurs'
      USING ERRCODE='42501';
  END IF;

  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 100 THEN
    RAISE EXCEPTION 'La limite doit être comprise entre 1 et 100';
  END IF;

  RETURN QUERY
  SELECT h.id,h.course_id,h.action,h.was_published,h.reason,h.changed_by,h.changed_at
  FROM private.course_archive_history h
  WHERE p_course_id IS NULL OR h.course_id=p_course_id
  ORDER BY h.changed_at DESC,h.id DESC
  LIMIT p_limit;
END;
$function$;

REVOKE ALL ON FUNCTION public.archive_course(uuid,text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.unarchive_course(uuid,text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.get_course_archive_history(uuid,integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.archive_course(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.unarchive_course(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_course_archive_history(uuid,integer) TO authenticated;
