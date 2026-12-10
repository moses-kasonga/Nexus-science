CREATE OR REPLACE FUNCTION public.save_assessment_result(
  p_assessment_id uuid,
  p_student_id uuid,
  p_score numeric,
  p_comment text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_course uuid;
  v_max numeric;
  v_results_published boolean;
  v_published boolean;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Connexion requise';
  END IF;

  SELECT a.course_id, a.max_score, a.results_published, a.published
    INTO v_course, v_max, v_results_published, v_published
    FROM public.assessments a
   WHERE a.id = p_assessment_id
   FOR SHARE;

  IF v_course IS NULL THEN
    RAISE EXCEPTION 'Évaluation introuvable';
  END IF;

  IF NOT v_published THEN
    RAISE EXCEPTION 'L’évaluation doit être publiée avant la saisie des résultats';
  END IF;

  IF v_results_published THEN
    RAISE EXCEPTION 'Les résultats publiés sont verrouillés';
  END IF;

  IF NOT (
    public.current_user_is_admin()
    OR public.is_assigned_teacher(v_course)
  ) THEN
    RAISE EXCEPTION 'Réservé à l’enseignant titulaire de la formation ou à l’administration';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.enrollments e
    WHERE e.course_id = v_course
      AND e.student_id = p_student_id
      AND e.status = 'active'
  ) THEN
    RAISE EXCEPTION 'Cet élève n’est pas inscrit à cette formation';
  END IF;

  IF p_score IS NOT NULL AND (p_score < 0 OR p_score > v_max) THEN
    RAISE EXCEPTION 'La note doit être comprise entre 0 et %', v_max;
  END IF;

  INSERT INTO public.assessment_results (
    assessment_id, student_id, score, comment, graded_by, graded_at
  )
  VALUES (
    p_assessment_id,
    p_student_id,
    p_score,
    left(nullif(btrim(p_comment), ''), 1000),
    auth.uid(),
    now()
  )
  ON CONFLICT (assessment_id, student_id) DO UPDATE
    SET score = excluded.score,
        comment = excluded.comment,
        graded_by = auth.uid(),
        graded_at = now();
END;
$function$;

CREATE OR REPLACE FUNCTION public.grade_assessment_written_response(
  p_response_id uuid,
  p_points numeric,
  p_feedback text DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_course uuid;
  v_question_points numeric;
  v_attempt uuid;
  v_assessment uuid;
  v_student uuid;
  v_results_published boolean;
  v_assessment_published boolean;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Connexion requise';
  END IF;

  SELECT
    a.course_id,
    q.points,
    r.attempt_id,
    at.assessment_id,
    at.student_id,
    a.results_published,
    a.published
  INTO
    v_course,
    v_question_points,
    v_attempt,
    v_assessment,
    v_student,
    v_results_published,
    v_assessment_published
  FROM public.assessment_responses r
  JOIN public.assessment_questions q ON q.id = r.question_id
  JOIN public.assessment_attempts at ON at.id = r.attempt_id
  JOIN public.assessments a ON a.id = at.assessment_id
  WHERE r.id = p_response_id
    AND q.question_type = 'written'
  FOR SHARE OF a;

  IF v_course IS NULL THEN
    RAISE EXCEPTION 'Réponse écrite introuvable';
  END IF;

  IF NOT v_assessment_published THEN
    RAISE EXCEPTION 'L’évaluation doit être publiée avant sa correction';
  END IF;

  IF v_results_published THEN
    RAISE EXCEPTION 'Les résultats publiés sont verrouillés';
  END IF;

  IF NOT (
    public.current_user_is_admin()
    OR public.is_assigned_teacher(v_course)
  ) THEN
    RAISE EXCEPTION 'Correction réservée à l’enseignant titulaire';
  END IF;

  IF p_points IS NULL OR p_points < 0 OR p_points > v_question_points THEN
    RAISE EXCEPTION 'La note doit être comprise entre 0 et %', v_question_points;
  END IF;

  UPDATE public.assessment_responses
     SET points_awarded = p_points,
         teacher_feedback = left(nullif(btrim(p_feedback), ''), 2000),
         graded_by = auth.uid(),
         graded_at = now()
   WHERE id = p_response_id;

  UPDATE public.assessment_results ar
     SET score = (
           SELECT coalesce(sum(r.points_awarded), 0)
           FROM public.assessment_responses r
           WHERE r.attempt_id = v_attempt
         ),
         graded_by = auth.uid(),
         graded_at = now()
   WHERE ar.assessment_id = v_assessment
     AND ar.student_id = v_student
     AND NOT EXISTS (
       SELECT 1
       FROM public.assessment_responses r
       WHERE r.attempt_id = v_attempt
         AND r.points_awarded IS NULL
     );
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_my_assessment_review(p_assessment_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_student uuid := auth.uid();
  v_role text;
  v_attempt uuid;
  v_data jsonb;
BEGIN
  IF v_student IS NULL THEN
    RAISE EXCEPTION 'Connexion requise';
  END IF;

  SELECT p.role
    INTO v_role
    FROM public.profiles p
   WHERE p.id = v_student;

  IF v_role IS DISTINCT FROM 'student' THEN
    RAISE EXCEPTION 'Le corrigé est réservé aux comptes étudiants';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.assessments a
    WHERE a.id = p_assessment_id
      AND a.published
      AND a.results_published
  ) THEN
    RAISE EXCEPTION 'Le corrigé n’est pas encore disponible';
  END IF;

  SELECT aa.id
    INTO v_attempt
    FROM public.assessment_attempts aa
   WHERE aa.assessment_id = p_assessment_id
     AND aa.student_id = v_student;

  IF v_attempt IS NULL THEN
    RAISE EXCEPTION 'Aucune copie trouvée';
  END IF;

  SELECT coalesce(
    jsonb_agg(
      jsonb_build_object(
        'question_id', q.id,
        'prompt', q.prompt,
        'question_type', q.question_type,
        'points', q.points,
        'options', (
          SELECT coalesce(
            jsonb_agg(jsonb_build_object('id', o.id, 'label', o.label) ORDER BY o.position),
            '[]'::jsonb
          )
          FROM public.assessment_options o
          WHERE o.question_id = q.id
        ),
        'selected_option_ids', r.selected_option_ids,
        'written_answer', r.written_answer,
        'points_awarded', r.points_awarded,
        'teacher_feedback', r.teacher_feedback,
        'correct_option_ids', k.correct_option_ids,
        'expected_text', k.expected_text,
        'explanation', k.explanation
      )
      ORDER BY q.position
    ),
    '[]'::jsonb
  )
  INTO v_data
  FROM public.assessment_questions q
  LEFT JOIN public.assessment_responses r
    ON r.question_id = q.id
   AND r.attempt_id = v_attempt
  LEFT JOIN public.assessment_answer_keys k
    ON k.question_id = q.id
  WHERE q.assessment_id = p_assessment_id;

  RETURN v_data;
END;
$function$;
