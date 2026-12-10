CREATE OR REPLACE FUNCTION public.submit_assessment_answers(
  p_assessment_id uuid,
  p_answers jsonb
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_student uuid := auth.uid();
  v_role text;
  v_attempt uuid;
  v_assessment public.assessments%rowtype;
  v_timezone text;
  v_answer jsonb;
  v_question public.assessment_questions%rowtype;
  v_selected uuid[];
  v_correct uuid[];
  v_awarded numeric(6,2);
BEGIN
  IF v_student IS NULL THEN
    RAISE EXCEPTION 'Connexion requise';
  END IF;

  SELECT p.role
    INTO v_role
    FROM public.profiles p
   WHERE p.id = v_student;

  IF v_role IS DISTINCT FROM 'student' THEN
    RAISE EXCEPTION 'Seuls les comptes étudiants peuvent soumettre une évaluation';
  END IF;

  -- SHARE locks allow concurrent student submissions but prevent an admin
  -- from publishing results or changing the due date mid-submission.
  SELECT a.*
    INTO v_assessment
    FROM public.assessments a
   WHERE a.id = p_assessment_id
   FOR SHARE;

  IF NOT FOUND OR NOT v_assessment.published THEN
    RAISE EXCEPTION 'Évaluation indisponible';
  END IF;

  IF v_assessment.results_published THEN
    RAISE EXCEPTION 'La soumission est fermée car les résultats de cette évaluation ont été publiés';
  END IF;

  SELECT s.timezone_name
    INTO v_timezone
    FROM private.institution_settings s
   WHERE s.singleton IS TRUE;

  IF v_timezone IS NULL
     OR NOT EXISTS (
       SELECT 1
       FROM pg_catalog.pg_timezone_names tz
       WHERE tz.name = v_timezone
     ) THEN
    RAISE EXCEPTION 'Le fuseau horaire institutionnel est invalide ou non configuré';
  END IF;

  -- A due_date is a civil date. The deadline is exclusive midnight of
  -- the following civil day in the institution's configured timezone.
  IF v_assessment.due_date IS NOT NULL
     AND pg_catalog.now() >= (
       (v_assessment.due_date + 1)::timestamp AT TIME ZONE v_timezone
     ) THEN
    RAISE EXCEPTION 'La date limite de cette évaluation est dépassée';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.enrollments e
    WHERE e.course_id = v_assessment.course_id
      AND e.student_id = v_student
      AND e.status = 'active'
  ) THEN
    RAISE EXCEPTION 'Inscription active requise';
  END IF;

  IF jsonb_typeof(p_answers) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'Format des réponses invalide';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.assessment_questions q
    WHERE q.assessment_id = p_assessment_id
  ) THEN
    RAISE EXCEPTION 'Cette évaluation ne contient aucune question';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.assessment_attempts aa
    WHERE aa.assessment_id = p_assessment_id
      AND aa.student_id = v_student
  ) THEN
    RAISE EXCEPTION 'Cette évaluation a déjà été soumise';
  END IF;

  -- Preserve manually recorded historical results rather than overwriting them.
  IF EXISTS (
    SELECT 1
    FROM public.assessment_results ar
    WHERE ar.assessment_id = p_assessment_id
      AND ar.student_id = v_student
  ) THEN
    RAISE EXCEPTION 'Un résultat est déjà enregistré pour cette évaluation; contactez l’administration';
  END IF;

  INSERT INTO public.assessment_attempts (assessment_id, student_id)
  VALUES (p_assessment_id, v_student)
  ON CONFLICT (assessment_id, student_id) DO NOTHING
  RETURNING id INTO v_attempt;

  IF v_attempt IS NULL THEN
    RAISE EXCEPTION 'Cette évaluation a déjà été soumise';
  END IF;

  FOR v_answer IN
    SELECT value FROM jsonb_array_elements(p_answers)
  LOOP
    IF jsonb_typeof(v_answer) IS DISTINCT FROM 'object' THEN
      RAISE EXCEPTION 'Format de réponse invalide';
    END IF;

    IF nullif(v_answer->>'question_id','') IS NULL THEN
      RAISE EXCEPTION 'Identifiant de question manquant';
    END IF;

    SELECT q.*
      INTO v_question
      FROM public.assessment_questions q
     WHERE q.id = (v_answer->>'question_id')::uuid
       AND q.assessment_id = p_assessment_id;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Question invalide';
    END IF;

    IF v_question.question_type = 'multiple_choice' THEN
      IF NOT v_assessment.allow_multiple_choice THEN
        RAISE EXCEPTION 'Les choix multiples sont désactivés';
      END IF;

      SELECT coalesce(array_agg(value::uuid ORDER BY value::uuid), '{}'::uuid[])
        INTO v_selected
        FROM jsonb_array_elements_text(
          coalesce(v_answer->'selected_option_ids', '[]'::jsonb)
        );

      IF EXISTS (
        SELECT 1
        FROM unnest(v_selected) x
        WHERE NOT EXISTS (
          SELECT 1
          FROM public.assessment_options o
          WHERE o.id = x
            AND o.question_id = v_question.id
        )
      ) THEN
        RAISE EXCEPTION 'Option invalide';
      END IF;

      SELECT k.correct_option_ids
        INTO v_correct
        FROM public.assessment_answer_keys k
       WHERE k.question_id = v_question.id;

      IF NOT FOUND OR v_correct IS NULL THEN
        RAISE EXCEPTION 'Clé de correction indisponible pour une question';
      END IF;

      IF (
        SELECT coalesce(array_agg(x ORDER BY x), '{}'::uuid[])
        FROM unnest(v_correct) x
      ) = (
        SELECT coalesce(array_agg(x ORDER BY x), '{}'::uuid[])
        FROM unnest(v_selected) x
      ) THEN
        v_awarded := v_question.points;
      ELSE
        v_awarded := 0;
      END IF;

      INSERT INTO public.assessment_responses (
        attempt_id, question_id, selected_option_ids, points_awarded
      )
      VALUES (
        v_attempt, v_question.id, v_selected, v_awarded
      );
    ELSE
      IF NOT v_assessment.allow_written THEN
        RAISE EXCEPTION 'Les réponses écrites sont désactivées';
      END IF;

      INSERT INTO public.assessment_responses (
        attempt_id, question_id, written_answer
      )
      VALUES (
        v_attempt,
        v_question.id,
        left(coalesce(v_answer->>'written_answer', ''), 10000)
      );
    END IF;
  END LOOP;

  IF EXISTS (
    SELECT 1
    FROM public.assessment_questions q
    WHERE q.assessment_id = p_assessment_id
      AND NOT EXISTS (
        SELECT 1
        FROM public.assessment_responses r
        WHERE r.attempt_id = v_attempt
          AND r.question_id = q.id
      )
  ) THEN
    RAISE EXCEPTION 'Toutes les questions doivent recevoir une réponse';
  END IF;

  INSERT INTO public.assessment_results (
    assessment_id, student_id, score, comment
  )
  SELECT
    p_assessment_id,
    v_student,
    CASE
      WHEN EXISTS (
        SELECT 1
        FROM public.assessment_responses r
        WHERE r.attempt_id = v_attempt
          AND r.points_awarded IS NULL
      ) THEN NULL
      ELSE coalesce(sum(r.points_awarded), 0)
    END,
    NULL
  FROM public.assessment_responses r
  WHERE r.attempt_id = v_attempt;
END;
$function$;
