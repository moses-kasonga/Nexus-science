-- Append-only audit trail for teacher/course assignments and profile role changes.
-- Active registers stay in public.course_teachers and public.profiles.
-- History deliberately has no foreign keys so records survive hard deletion.

DO $$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM public.profiles
    WHERE role IS NULL OR role NOT IN ('student', 'teacher', 'admin')
  ) THEN
    RAISE EXCEPTION
      'profiles.role contains values outside student, teacher, admin; reconcile them before adding the constraint';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_constraint
    WHERE conrelid = 'public.profiles'::regclass
      AND conname = 'profiles_role_allowed_check'
  ) THEN
    ALTER TABLE public.profiles
      ADD CONSTRAINT profiles_role_allowed_check
      CHECK (role IN ('student', 'teacher', 'admin'));
  END IF;
END;
$$;

CREATE TABLE IF NOT EXISTS private.course_teacher_history (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  course_id uuid NOT NULL,
  teacher_id uuid NOT NULL,
  action text NOT NULL
    CHECK (action IN ('baseline', 'assigned', 'unassigned')),
  actor_id uuid,
  occurred_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
  source text NOT NULL
    CHECK (source IN ('baseline', 'admin_assignment_rpc', 'direct_database_change')),
  reason text NOT NULL
    CHECK (char_length(btrim(reason)) BETWEEN 3 AND 1000)
);

CREATE TABLE IF NOT EXISTS private.profile_role_history (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  profile_id uuid NOT NULL,
  old_role text,
  new_role text NOT NULL,
  event_type text NOT NULL
    CHECK (event_type IN ('baseline', 'profile_created', 'role_changed')),
  actor_id uuid,
  changed_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
  source text NOT NULL
    CHECK (source IN ('baseline', 'profile_created', 'teacher_application_approval', 'direct_database_change')),
  reason text NOT NULL
    CHECK (char_length(btrim(reason)) BETWEEN 3 AND 1000),
  CONSTRAINT profile_role_history_new_role_check
    CHECK (new_role IN ('student', 'teacher', 'admin')),
  CONSTRAINT profile_role_history_old_role_check
    CHECK (old_role IS NULL OR old_role IN ('student', 'teacher', 'admin'))
);

CREATE INDEX IF NOT EXISTS course_teacher_history_course_time_idx
  ON private.course_teacher_history (course_id, occurred_at DESC, id DESC);
CREATE INDEX IF NOT EXISTS course_teacher_history_teacher_time_idx
  ON private.course_teacher_history (teacher_id, occurred_at DESC, id DESC);
CREATE UNIQUE INDEX IF NOT EXISTS course_teacher_history_baseline_uidx
  ON private.course_teacher_history (course_id, teacher_id)
  WHERE action = 'baseline';

CREATE INDEX IF NOT EXISTS profile_role_history_profile_time_idx
  ON private.profile_role_history (profile_id, changed_at DESC, id DESC);
CREATE UNIQUE INDEX IF NOT EXISTS profile_role_history_baseline_uidx
  ON private.profile_role_history (profile_id)
  WHERE event_type = 'baseline';

ALTER TABLE private.course_teacher_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.profile_role_history ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE private.course_teacher_history
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON TABLE private.profile_role_history
  FROM PUBLIC, anon, authenticated, service_role;

-- Baseline rows describe the state when audit capture is enabled;
-- they do not claim to reconstruct changes that happened before that point.
INSERT INTO private.course_teacher_history (
  course_id, teacher_id, action, actor_id, source, reason
)
SELECT
  ct.course_id,
  ct.teacher_id,
  'baseline',
  NULL,
  'baseline',
  'Instantané initial lors de l’activation de la traçabilité; ne reconstitue pas les changements antérieurs.'
FROM public.course_teachers ct
WHERE NOT EXISTS (
  SELECT 1
  FROM private.course_teacher_history h
  WHERE h.course_id = ct.course_id
    AND h.teacher_id = ct.teacher_id
    AND h.action = 'baseline'
)
ON CONFLICT DO NOTHING;

INSERT INTO private.profile_role_history (
  profile_id, old_role, new_role, event_type, actor_id, source, reason
)
SELECT
  p.id,
  NULL,
  p.role,
  'baseline',
  NULL,
  'baseline',
  'Instantané initial du rôle lors de l’activation de la traçabilité; ne reconstitue pas les changements antérieurs.'
FROM public.profiles p
WHERE NOT EXISTS (
  SELECT 1
  FROM private.profile_role_history h
  WHERE h.profile_id = p.id
    AND h.event_type = 'baseline'
)
ON CONFLICT DO NOTHING;

CREATE OR REPLACE FUNCTION private.reject_audit_history_mutation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  RAISE EXCEPTION 'Les journaux académiques sont append-only; UPDATE et DELETE sont interdits';
END;
$$;

REVOKE ALL ON FUNCTION private.reject_audit_history_mutation()
  FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS course_teacher_history_no_mutation
  ON private.course_teacher_history;
CREATE TRIGGER course_teacher_history_no_mutation
  BEFORE UPDATE OR DELETE ON private.course_teacher_history
  FOR EACH ROW EXECUTE FUNCTION private.reject_audit_history_mutation();

DROP TRIGGER IF EXISTS profile_role_history_no_mutation
  ON private.profile_role_history;
CREATE TRIGGER profile_role_history_no_mutation
  BEFORE UPDATE OR DELETE ON private.profile_role_history
  FOR EACH ROW EXECUTE FUNCTION private.reject_audit_history_mutation();

CREATE OR REPLACE FUNCTION private.log_course_teacher_history()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_course_id uuid;
  v_teacher_id uuid;
  v_action text;
  v_source text;
  v_reason text;
BEGIN
  IF TG_OP = 'INSERT' THEN
    v_course_id := NEW.course_id;
    v_teacher_id := NEW.teacher_id;
    v_action := 'assigned';
  ELSE
    v_course_id := OLD.course_id;
    v_teacher_id := OLD.teacher_id;
    v_action := 'unassigned';
  END IF;

  v_source := NULLIF(pg_catalog.current_setting('nexus.audit_source', true), '');
  IF v_source IS DISTINCT FROM 'admin_assignment_rpc' THEN
    v_source := 'direct_database_change';
  END IF;

  v_reason := NULLIF(
    pg_catalog.btrim(pg_catalog.current_setting('nexus.audit_reason', true)),
    ''
  );
  IF v_reason IS NULL THEN
    v_reason := 'Affectation modifiée hors du circuit administratif documenté.';
  END IF;
  v_reason := pg_catalog.left(v_reason, 1000);

  INSERT INTO private.course_teacher_history (
    course_id, teacher_id, action, actor_id, source, reason
  )
  VALUES (
    v_course_id, v_teacher_id, v_action, auth.uid(), v_source, v_reason
  );

  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION private.log_course_teacher_history()
  FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS course_teacher_history_capture
  ON public.course_teachers;
CREATE TRIGGER course_teacher_history_capture
  AFTER INSERT OR DELETE ON public.course_teachers
  FOR EACH ROW EXECUTE FUNCTION private.log_course_teacher_history();

CREATE OR REPLACE FUNCTION private.log_profile_role_history()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_old_role text;
  v_new_role text;
  v_event_type text;
  v_source text;
  v_reason text;
BEGIN
  IF TG_OP = 'INSERT' THEN
    v_old_role := NULL;
    v_new_role := NEW.role;
    v_event_type := 'profile_created';
    v_source := 'profile_created';
    v_reason := 'Rôle initial attribué lors de la création du profil.';
  ELSE
    IF OLD.role IS NOT DISTINCT FROM NEW.role THEN
      RETURN NEW;
    END IF;

    v_old_role := OLD.role;
    v_new_role := NEW.role;
    v_event_type := 'role_changed';
    v_source := NULLIF(pg_catalog.current_setting('nexus.audit_source', true), '');
    IF v_source IS DISTINCT FROM 'teacher_application_approval' THEN
      v_source := 'direct_database_change';
    END IF;

    v_reason := NULLIF(
      pg_catalog.btrim(pg_catalog.current_setting('nexus.audit_reason', true)),
      ''
    );
    IF v_reason IS NULL THEN
      v_reason := 'Changement de rôle enregistré par le mécanisme de contrôle administratif.';
    END IF;
    v_reason := pg_catalog.left(v_reason, 1000);
  END IF;

  INSERT INTO private.profile_role_history (
    profile_id, old_role, new_role, event_type, actor_id, source, reason
  )
  VALUES (
    NEW.id, v_old_role, v_new_role, v_event_type, auth.uid(), v_source, v_reason
  );

  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION private.log_profile_role_history()
  FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS profiles_role_history_insert
  ON public.profiles;
CREATE TRIGGER profiles_role_history_insert
  AFTER INSERT ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION private.log_profile_role_history();

DROP TRIGGER IF EXISTS profiles_role_history_update
  ON public.profiles;
CREATE TRIGGER profiles_role_history_update
  AFTER UPDATE OF role ON public.profiles
  FOR EACH ROW
  WHEN (OLD.role IS DISTINCT FROM NEW.role)
  EXECUTE FUNCTION private.log_profile_role_history();

-- Course-teacher membership mutations go through an audited RPC.
REVOKE ALL ON public.course_teachers FROM PUBLIC, anon;
REVOKE INSERT, UPDATE, DELETE ON public.course_teachers FROM authenticated;
GRANT SELECT ON public.course_teachers TO authenticated;

DROP POLICY IF EXISTS course_teachers_admin_insert ON public.course_teachers;
DROP POLICY IF EXISTS course_teachers_admin_update ON public.course_teachers;
DROP POLICY IF EXISTS course_teachers_admin_delete ON public.course_teachers;

CREATE OR REPLACE FUNCTION public.set_course_teacher_assignment(
  p_course_id uuid,
  p_teacher_id uuid,
  p_assigned boolean,
  p_reason text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_reason text := pg_catalog.btrim(p_reason);
  v_previous_source text;
  v_previous_reason text;
  v_rows integer;
BEGIN
  IF NOT public.current_user_is_admin() THEN
    RAISE EXCEPTION 'Accès réservé à l’administration'
      USING ERRCODE = '42501';
  END IF;

  IF p_course_id IS NULL OR p_teacher_id IS NULL OR p_assigned IS NULL THEN
    RAISE EXCEPTION 'Formation, enseignant et opération sont obligatoires';
  END IF;

  IF v_reason IS NULL OR pg_catalog.length(v_reason) < 3 OR pg_catalog.length(v_reason) > 1000 THEN
    RAISE EXCEPTION 'Le motif doit contenir entre 3 et 1000 caractères';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.courses c WHERE c.id = p_course_id
  ) THEN
    RAISE EXCEPTION 'Formation introuvable';
  END IF;

  IF p_assigned AND NOT EXISTS (
    SELECT 1
    FROM public.profiles p
    WHERE p.id = p_teacher_id
      AND p.role = 'teacher'
  ) THEN
    RAISE EXCEPTION 'Seul un compte ayant le rôle enseignant peut être attribué à une formation';
  END IF;

  v_previous_source := COALESCE(
    pg_catalog.current_setting('nexus.audit_source', true), ''
  );
  v_previous_reason := COALESCE(
    pg_catalog.current_setting('nexus.audit_reason', true), ''
  );

  PERFORM pg_catalog.set_config('nexus.audit_source', 'admin_assignment_rpc', true);
  PERFORM pg_catalog.set_config('nexus.audit_reason', v_reason, true);

  IF p_assigned THEN
    INSERT INTO public.course_teachers (course_id, teacher_id)
    VALUES (p_course_id, p_teacher_id)
    ON CONFLICT (course_id, teacher_id) DO NOTHING;
    GET DIAGNOSTICS v_rows = ROW_COUNT;
  ELSE
    DELETE FROM public.course_teachers
    WHERE course_id = p_course_id
      AND teacher_id = p_teacher_id;
    GET DIAGNOSTICS v_rows = ROW_COUNT;
  END IF;

  PERFORM pg_catalog.set_config('nexus.audit_source', v_previous_source, true);
  PERFORM pg_catalog.set_config('nexus.audit_reason', v_previous_reason, true);
END;
$$;

REVOKE ALL ON FUNCTION public.set_course_teacher_assignment(uuid, uuid, boolean, text)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_course_teacher_assignment(uuid, uuid, boolean, text)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.get_course_teacher_history(
  p_course_id uuid DEFAULT NULL,
  p_teacher_id uuid DEFAULT NULL,
  p_limit integer DEFAULT 100
)
RETURNS TABLE (
  id bigint,
  course_id uuid,
  teacher_id uuid,
  action text,
  actor_id uuid,
  occurred_at timestamptz,
  source text,
  reason text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NOT public.current_user_is_admin() THEN
    RAISE EXCEPTION 'Accès réservé à l’administration'
      USING ERRCODE = '42501';
  END IF;

  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 200 THEN
    RAISE EXCEPTION 'La limite doit être comprise entre 1 et 200';
  END IF;

  RETURN QUERY
  SELECT h.id, h.course_id, h.teacher_id, h.action, h.actor_id,
         h.occurred_at, h.source, h.reason
  FROM private.course_teacher_history h
  WHERE (p_course_id IS NULL OR h.course_id = p_course_id)
    AND (p_teacher_id IS NULL OR h.teacher_id = p_teacher_id)
  ORDER BY h.occurred_at DESC, h.id DESC
  LIMIT p_limit;
END;
$$;

REVOKE ALL ON FUNCTION public.get_course_teacher_history(uuid, uuid, integer)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_course_teacher_history(uuid, uuid, integer)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.get_profile_role_history(
  p_profile_id uuid DEFAULT NULL,
  p_limit integer DEFAULT 100
)
RETURNS TABLE (
  id bigint,
  profile_id uuid,
  old_role text,
  new_role text,
  event_type text,
  actor_id uuid,
  changed_at timestamptz,
  source text,
  reason text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NOT public.current_user_is_admin() THEN
    RAISE EXCEPTION 'Accès réservé à l’administration'
      USING ERRCODE = '42501';
  END IF;

  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 200 THEN
    RAISE EXCEPTION 'La limite doit être comprise entre 1 et 200';
  END IF;

  RETURN QUERY
  SELECT h.id, h.profile_id, h.old_role, h.new_role, h.event_type,
         h.actor_id, h.changed_at, h.source, h.reason
  FROM private.profile_role_history h
  WHERE p_profile_id IS NULL OR h.profile_id = p_profile_id
  ORDER BY h.changed_at DESC, h.id DESC
  LIMIT p_limit;
END;
$$;

REVOKE ALL ON FUNCTION public.get_profile_role_history(uuid, integer)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_profile_role_history(uuid, integer)
  TO authenticated;

-- Preserve the existing approval checks and capture the administrator context
-- around the role update so the trigger can write a meaningful audit record.
CREATE OR REPLACE FUNCTION public.approve_teacher_application(p_application_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_app public.teacher_applications%rowtype;
  v_role text;
  v_inv_email text;
  v_inv_used_at timestamptz;
  v_inv_revoked_at timestamptz;
  v_user_email text;
  v_previous_source text;
  v_previous_reason text;
BEGIN
  IF NOT public.current_user_is_admin() THEN
    RAISE EXCEPTION 'Réservé aux administrateurs';
  END IF;

  SELECT *
    INTO v_app
    FROM public.teacher_applications
   WHERE id = p_application_id
   FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Candidature introuvable';
  END IF;

  IF v_app.status <> 'pending' THEN
    RAISE EXCEPTION 'Candidature déjà traitée (statut : %)', v_app.status;
  END IF;

  SELECT p.role
    INTO v_role
    FROM public.profiles p
   WHERE p.id = v_app.user_id
   FOR UPDATE;

  IF v_role IS DISTINCT FROM 'student' THEN
    RAISE EXCEPTION 'Seul un compte élève peut être promu enseignant';
  END IF;

  SELECT lower(btrim(ti.email)), ti.used_at, ti.revoked_at
    INTO v_inv_email, v_inv_used_at, v_inv_revoked_at
    FROM public.teacher_invitations ti
   WHERE ti.id = v_app.invitation_id
   FOR SHARE;

  SELECT lower(btrim(u.email))
    INTO v_user_email
    FROM auth.users u
   WHERE u.id = v_app.user_id
     AND u.email_confirmed_at IS NOT NULL;

  IF v_inv_email IS NULL
     OR v_user_email IS NULL
     OR v_inv_email <> v_user_email
     OR v_inv_used_at IS NULL
     OR v_inv_revoked_at IS NOT NULL THEN
    RAISE EXCEPTION 'L’adresse e-mail confirmée du compte ne correspond pas à une invitation valide et consommée';
  END IF;

  v_previous_source := COALESCE(
    pg_catalog.current_setting('nexus.audit_source', true), ''
  );
  v_previous_reason := COALESCE(
    pg_catalog.current_setting('nexus.audit_reason', true), ''
  );

  PERFORM pg_catalog.set_config('nexus.audit_source', 'teacher_application_approval', true);
  PERFORM pg_catalog.set_config(
    'nexus.audit_reason',
    'Promotion après approbation de la candidature enseignant.',
    true
  );

  UPDATE public.profiles
     SET role = 'teacher',
         updated_at = pg_catalog.now()
   WHERE id = v_app.user_id;

  PERFORM pg_catalog.set_config('nexus.audit_source', v_previous_source, true);
  PERFORM pg_catalog.set_config('nexus.audit_reason', v_previous_reason, true);

  UPDATE public.teacher_applications
     SET status = 'approved',
         reviewed_by = auth.uid(),
         reviewed_at = pg_catalog.now(),
         rejection_reason = NULL,
         updated_at = pg_catalog.now()
   WHERE id = p_application_id;
END;
$$;
