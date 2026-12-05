-- Harden JSON shape validation before calling jsonb_array_length/jsonb_array_elements.
-- This keeps malformed model output from causing opaque SQL errors.

create or replace function public.create_moise_course_draft(p_course jsonb)
returns uuid
language plpgsql
security invoker
set search_path to ''
as $function$
declare
  v_user_id uuid := auth.uid();
  v_course_id uuid;
  v_discipline_slug text;
  v_subdiscipline_slug text;
  v_discipline_name text;
  v_subdiscipline_name text;
  v_title text;
  v_description text;
  v_level text;
  v_duration integer;
  v_metadata jsonb;
  v_module jsonb;
  v_lesson jsonb;
  v_module_id uuid;
  v_module_title text;
  v_module_description text;
  v_lesson_title text;
  v_lesson_content text;
  v_module_order integer := 0;
  v_lesson_order integer;
begin
  if v_user_id is null or not public.current_user_is_admin() then
    raise exception 'Accès réservé à un administrateur.' using errcode = '42501';
  end if;

  if p_course is null or jsonb_typeof(p_course) <> 'object' then
    raise exception 'Le contenu du cours est invalide.' using errcode = '22023';
  end if;

  v_title := nullif(btrim(p_course->>'title'), '');
  v_description := nullif(btrim(p_course->>'description'), '');
  v_level := nullif(btrim(p_course->>'level'), '');
  v_discipline_slug := nullif(btrim(p_course->>'discipline_slug'), '');
  v_subdiscipline_slug := nullif(btrim(p_course->>'subdiscipline_slug'), '');
  v_metadata := coalesce(p_course->'learning_metadata', '{}'::jsonb);

  if p_course ? 'duration_minutes' and p_course->'duration_minutes' <> 'null'::jsonb then
    if coalesce(p_course->>'duration_minutes','') !~ '^[0-9]{1,4}$' then
      raise exception 'La durée du cours est invalide.' using errcode = '22023';
    end if;
    v_duration := (p_course->>'duration_minutes')::integer;
  end if;

  if v_title is null or char_length(v_title) > 150
     or v_description is null or char_length(v_description) > 10000
     or v_level is null or char_length(v_level) > 100
     or v_discipline_slug is null
     or (v_duration is not null and v_duration not between 1 and 10000)
     or jsonb_typeof(v_metadata) <> 'object'
     or pg_column_size(v_metadata) > 100000 then
    raise exception 'Les informations générales du cours sont incomplètes ou invalides.' using errcode = '22023';
  end if;

  if coalesce(jsonb_typeof(p_course->'modules'), '') <> 'array' then
    raise exception 'La liste des modules doit être un tableau.' using errcode = '22023';
  end if;
  if jsonb_array_length(p_course->'modules') not between 1 and 20 then
    raise exception 'Le cours doit contenir entre 1 et 20 modules.' using errcode = '22023';
  end if;

  select d.name_fr into v_discipline_name
  from public.scientific_disciplines d
  where d.slug = v_discipline_slug and d.is_active = true;

  if v_discipline_name is null then
    raise exception 'La discipline scientifique sélectionnée est invalide.' using errcode = '22023';
  end if;

  if v_subdiscipline_slug is not null then
    select s.name_fr into v_subdiscipline_name
    from public.scientific_subdisciplines s
    where s.discipline_slug = v_discipline_slug
      and s.slug = v_subdiscipline_slug
      and s.is_active = true;
    if v_subdiscipline_name is null then
      raise exception 'La sous-discipline ne correspond pas à la discipline sélectionnée.' using errcode = '22023';
    end if;
  end if;

  insert into public.courses (
    admin_id, name, category, description, published,
    subcategory, level, course_type, duration_minutes,
    discipline_slug, subdiscipline_slug, learning_metadata
  ) values (
    v_user_id::text, v_title, v_discipline_name, v_description, false,
    v_subdiscipline_name, v_level, 'Leçon', v_duration,
    v_discipline_slug, v_subdiscipline_slug, v_metadata
  ) returning id into v_course_id;

  for v_module in select value from jsonb_array_elements(p_course->'modules')
  loop
    if jsonb_typeof(v_module) <> 'object' then
      raise exception 'Un module doit être un objet valide.' using errcode = '22023';
    end if;

    v_module_title := nullif(btrim(v_module->>'title'), '');
    v_module_description := nullif(btrim(v_module->>'description'), '');

    if v_module_title is null or char_length(v_module_title) > 200
       or (v_module_description is not null and char_length(v_module_description) > 10000) then
      raise exception 'Le titre ou la description d’un module est invalide.' using errcode = '22023';
    end if;

    if coalesce(jsonb_typeof(v_module->'lessons'), '') <> 'array' then
      raise exception 'La liste des leçons doit être un tableau.' using errcode = '22023';
    end if;
    if jsonb_array_length(v_module->'lessons') not between 1 and 20 then
      raise exception 'Chaque module doit contenir entre 1 et 20 leçons.' using errcode = '22023';
    end if;

    insert into public.course_modules(course_id, title, description, order_index, created_by)
    values (v_course_id, v_module_title, v_module_description, v_module_order, v_user_id)
    returning id into v_module_id;

    v_lesson_order := 0;
    for v_lesson in select value from jsonb_array_elements(v_module->'lessons')
    loop
      if jsonb_typeof(v_lesson) <> 'object' then
        raise exception 'Une leçon doit être un objet valide.' using errcode = '22023';
      end if;

      v_lesson_title := nullif(btrim(v_lesson->>'title'), '');
      v_lesson_content := nullif(btrim(v_lesson->>'content'), '');

      if v_lesson_title is null or char_length(v_lesson_title) > 180
         or v_lesson_content is null or char_length(v_lesson_content) > 50000 then
        raise exception 'Une leçon est vide ou dépasse la taille autorisée.' using errcode = '22023';
      end if;

      insert into public.lessons(course_id, module_id, title, content, order_index, published)
      values (v_course_id, v_module_id, v_lesson_title, v_lesson_content, v_lesson_order, false);

      v_lesson_order := v_lesson_order + 1;
    end loop;

    v_module_order := v_module_order + 1;
  end loop;

  return v_course_id;
end;
$function$;

revoke all on function public.create_moise_course_draft(jsonb) from public, anon;
grant execute on function public.create_moise_course_draft(jsonb) to authenticated;
