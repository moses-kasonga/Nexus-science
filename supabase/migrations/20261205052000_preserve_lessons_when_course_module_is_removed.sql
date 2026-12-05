-- Deleting a module must not delete its lessons. Detach the module reference;
-- course deletion still cascades through lessons.course_id.

alter table public.lessons
  drop constraint lessons_module_course_fkey;

alter table public.lessons
  add constraint lessons_module_course_fkey
  foreign key (module_id, course_id)
  references public.course_modules(id, course_id)
  on delete set null (module_id);
