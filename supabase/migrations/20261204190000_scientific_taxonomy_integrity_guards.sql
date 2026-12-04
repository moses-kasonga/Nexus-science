-- Enforce consistent course and Community discipline links at database level.

do $preflight$
begin
  if exists (
    select 1 from public.courses where discipline_slug is null
  ) then
    raise exception 'Cannot enforce course discipline: some course categories have not been mapped to the scientific taxonomy.';
  end if;
end;
$preflight$;

alter table public.courses
  alter column discipline_slug set not null;

create or replace function public.enforce_course_scientific_taxonomy()
returns trigger
language plpgsql
set search_path = ''
as $function$
declare
  v_discipline record;
  v_subdiscipline record;
  v_category text := btrim(coalesce(new.category, ''));
  v_subcategory text := btrim(coalesce(new.subcategory, ''));
begin
  if new.discipline_slug is null then
    select d.slug, d.name_fr, d.name_en
      into v_discipline
    from public.scientific_disciplines d
    where d.kind = 'discipline'
      and d.is_active = true
      and (
        lower(d.slug) = lower(v_category)
        or lower(d.name_fr) = lower(v_category)
        or lower(d.name_en) = lower(v_category)
      )
    limit 1;
  else
    select d.slug, d.name_fr, d.name_en
      into v_discipline
    from public.scientific_disciplines d
    where d.slug = new.discipline_slug
      and d.kind = 'discipline'
      and d.is_active = true;

    if found and v_category <> ''
       and lower(v_category) not in (lower(v_discipline.name_fr), lower(v_discipline.name_en), lower(v_discipline.slug)) then
      select d.slug, d.name_fr, d.name_en
        into v_discipline
      from public.scientific_disciplines d
      where d.kind = 'discipline'
        and d.is_active = true
        and (
          lower(d.slug) = lower(v_category)
          or lower(d.name_fr) = lower(v_category)
          or lower(d.name_en) = lower(v_category)
        )
      limit 1;
    end if;
  end if;

  if v_discipline.slug is null then
    raise exception 'A course must be assigned to an active scientific discipline in the NEXUS catalogue.'
      using errcode = '23514';
  end if;

  new.discipline_slug := v_discipline.slug;
  new.category := v_discipline.name_fr;

  if new.subdiscipline_slug is null then
    if v_subcategory <> '' then
      select s.slug, s.name_fr, s.name_en
        into v_subdiscipline
      from public.scientific_subdisciplines s
      where s.discipline_slug = new.discipline_slug
        and s.is_active = true
        and (
          lower(s.slug) = lower(v_subcategory)
          or lower(s.name_fr) = lower(v_subcategory)
          or lower(s.name_en) = lower(v_subcategory)
        )
      limit 1;
    end if;
  else
    select s.slug, s.name_fr, s.name_en
      into v_subdiscipline
    from public.scientific_subdisciplines s
    where s.discipline_slug = new.discipline_slug
      and s.slug = new.subdiscipline_slug
      and s.is_active = true;

    if found and v_subcategory <> ''
       and lower(v_subcategory) not in (lower(v_subdiscipline.name_fr), lower(v_subdiscipline.name_en), lower(v_subdiscipline.slug)) then
      select s.slug, s.name_fr, s.name_en
        into v_subdiscipline
      from public.scientific_subdisciplines s
      where s.discipline_slug = new.discipline_slug
        and s.is_active = true
        and (
          lower(s.slug) = lower(v_subcategory)
          or lower(s.name_fr) = lower(v_subcategory)
          or lower(s.name_en) = lower(v_subcategory)
        )
      limit 1;
    end if;
  end if;

  if v_subcategory <> '' and v_subdiscipline.slug is null then
    raise exception 'The course subdiscipline does not belong to its selected scientific discipline.'
      using errcode = '23514';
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

revoke all on function public.enforce_course_scientific_taxonomy()
  from public, anon, authenticated;

drop trigger if exists courses_enforce_scientific_taxonomy
  on public.courses;

create trigger courses_enforce_scientific_taxonomy
before insert or update of category, subcategory, discipline_slug, subdiscipline_slug
on public.courses
for each row
execute function public.enforce_course_scientific_taxonomy();

create or replace function public.enforce_community_group_scientific_taxonomy()
returns trigger
language plpgsql
set search_path = ''
as $function$
declare
  v_kind text;
  v_is_active boolean;
  v_course_discipline text;
  v_course_archived_at timestamptz;
begin
  select d.kind, d.is_active
    into v_kind, v_is_active
  from public.scientific_disciplines d
  where d.slug = new.subject;

  if not found or v_is_active is distinct from true
     or v_kind not in ('discipline', 'interdisciplinary') then
    raise exception 'Choose an active NEXUS scientific discipline for this group.'
      using errcode = '23514';
  end if;

  if new.course_id is not null then
    select c.discipline_slug, c.archived_at
      into v_course_discipline, v_course_archived_at
    from public.courses c
    where c.id = new.course_id;

    if not found or v_course_archived_at is not null then
      raise exception 'The linked course is unavailable or archived.'
        using errcode = '23503';
    end if;

    if v_kind <> 'discipline' or v_course_discipline is distinct from new.subject then
      raise exception 'A group linked to a course must use the course scientific discipline.'
        using errcode = '23514';
    end if;
  end if;

  return new;
end;
$function$;

revoke all on function public.enforce_community_group_scientific_taxonomy()
  from public, anon, authenticated;

drop trigger if exists community_groups_enforce_scientific_taxonomy
  on public.community_groups;

create trigger community_groups_enforce_scientific_taxonomy
before insert or update of subject, course_id
on public.community_groups
for each row
execute function public.enforce_community_group_scientific_taxonomy();
