-- Prevent a teacher account that also has an enrollment from being
-- classified as one of its own students by the profile visibility helper.
CREATE OR REPLACE FUNCTION public.teaches_student(p_student uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT EXISTS (
    SELECT 1
    FROM public.enrollments e
    JOIN public.course_teachers ct ON ct.course_id = e.course_id
    JOIN public.profiles teacher_profile ON teacher_profile.id = ct.teacher_id
    JOIN public.profiles student_profile ON student_profile.id = e.student_id
    WHERE e.student_id = p_student
      AND ct.teacher_id = auth.uid()
      AND teacher_profile.role = 'teacher'
      AND student_profile.role = 'student'
      AND e.status = 'active'
  );
$function$;
