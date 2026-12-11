-- A teacher cannot create a manual result while the student still has
-- an in-progress attempt. Such a result must follow the submitted copy.

create or replace function private.prevent_result_write_for_in_progress_attempt()
returns trigger
language plpgsql
security definer
set search_path to ''
as $function$
begin
  if exists (
    select 1
    from public.assessment_attempts aa
    where aa.assessment_id = new.assessment_id
      and aa.student_id = new.student_id
      and aa.status = 'in_progress'
  ) then
    raise exception 'L’élève possède une tentative en cours. Attendez sa soumission avant d’enregistrer une note.';
  end if;

  return new;
end;
$function$;

revoke all on function private.prevent_result_write_for_in_progress_attempt()
  from public, anon, authenticated;

drop trigger if exists prevent_result_write_for_in_progress_attempt
  on public.assessment_results;
create trigger prevent_result_write_for_in_progress_attempt
before insert or update of assessment_id, student_id, score, comment
on public.assessment_results
for each row
execute function private.prevent_result_write_for_in_progress_attempt();
