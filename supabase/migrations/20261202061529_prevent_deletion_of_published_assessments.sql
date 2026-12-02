CREATE OR REPLACE FUNCTION public.prevent_assessment_delete_with_history()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  IF OLD.published
     OR EXISTS (
       SELECT 1
       FROM public.assessment_attempts aa
       WHERE aa.assessment_id = OLD.id
     )
     OR EXISTS (
       SELECT 1
       FROM public.assessment_results ar
       WHERE ar.assessment_id = OLD.id
     ) THEN
    RAISE EXCEPTION
      'Cette évaluation est publiée ou possède un historique ; elle ne peut pas être supprimée. Archivez-la plutôt.'
      USING ERRCODE = '55000';
  END IF;

  RETURN OLD;
END;
$function$;
