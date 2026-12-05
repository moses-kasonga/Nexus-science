-- A course may belong to a discipline without selecting a subdiscipline.
-- Initialize the optional record before reading it so NULL subcategories are safe.

create or replace function public.enforce_course_scientific_taxonomy()
returns trigger
language plpgsql
set search_path to ''
as $function$
declare
  v_discipline record;
  v_subdiscipline record;
  v_category text := btrim(coalesce(new.category, ''));
  v_subcategory text := btrim(coalesce(new.subcategory, ''));
begin
  select null::text as slug, null::text as name_fr, null::text as name_en
    into v_subdiscipline;

  if new.discipline_slug is null then
    select d.slug, d.name_fr, d.name_en into v_discipline
    from public.scientific_disciplines d
    where d.kind = 'discipline' and d.is_active = true
      and (lower(d.slug) = lower(v_category) or lower(d.name_fr) = lower(v_category) or lower(d.name_en) = lower(v_category))
    limit 1;
  else
    select d.slug, d.name_fr, d.name_en into v_discipline
    from public.scientific_disciplines d
    where d.slug = new.discipline_slug and d.kind = 'discipline' and d.is_active = true;

    if found and v_category <> ''
       and lower(v_category) not in (lower(v_discipline.name_fr), lower(v_discipline.name_en), lower(v_discipline.slug)) then
      select d.slug, d.name_fr, d.name_en into v_discipline
      from public.scientific_disciplines d
      where d.kind = 'discipline' and d.is_active = true
        and (lower(d.slug) = lower(v_category) or lower(d.name_fr) = lower(v_category) or lower(d.name_en) = lower(v_category))
      limit 1;
    end if;
  end if;

  if v_discipline.slug is null then
    raise exception 'A course must be assigned to an active scientific discipline in the NEXUS catalogue.' using errcode = '23514';
  end if;

  new.discipline_slug := v_discipline.slug;
  new.category := v_discipline.name_fr;

  if new.subdiscipline_slug is null then
    if v_subcategory <> '' then
      select s.slug, s.name_fr, s.name_en into v_subdiscipline
      from public.scientific_subdisciplines s
      where s.discipline_slug = new.discipline_slug and s.is_active = true
        and (lower(s.slug) = lower(v_subcategory) or lower(s.name_fr) = lower(v_subcategory) or lower(s.name_en) = lower(v_subcategory))
      limit 1;
    end if;
  else
    select s.slug, s.name_fr, s.name_en into v_subdiscipline
    from public.scientific_subdisciplines s
    where s.discipline_slug = new.discipline_slug and s.slug = new.subdiscipline_slug and s.is_active = true;

    if found and v_subcategory <> ''
       and lower(v_subcategory) not in (lower(v_subdiscipline.name_fr), lower(v_subdiscipline.name_en), lower(v_subdiscipline.slug)) then
      select s.slug, s.name_fr, s.name_en into v_subdiscipline
      from public.scientific_subdisciplines s
      where s.discipline_slug = new.discipline_slug and s.is_active = true
        and (lower(s.slug) = lower(v_subcategory) or lower(s.name_fr) = lower(v_subcategory) or lower(s.name_en) = lower(v_subcategory))
      limit 1;
    end if;
  end if;

  if v_subcategory <> '' then
    if v_subdiscipline.slug is null then
      raise exception 'The course subdiscipline does not belong to its selected scientific discipline.' using errcode = '23514';
    end if;
  end if;

  if v_subdiscipline.slug is null then
    new.subdiscipline_slug := null;
    new.subcategory := null;
  else
    new.subdiscipline_slug := v_subdiscipline.slug;
    new.subcategory := v_subdiscipline.name_fr;
  end if;

  return new;
end;
$function$;
