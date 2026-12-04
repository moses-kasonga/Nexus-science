-- Preserve and normalize legacy subdiscipline labels where they match exactly.

update public.courses c
set subdiscipline_slug = s.slug,
    subcategory = s.name_fr,
    updated_at = now()
from public.scientific_subdisciplines s
where c.discipline_slug = s.discipline_slug
  and c.subdiscipline_slug is null
  and (
    lower(btrim(coalesce(nullif(c.subcategory, ''), c.name))) = lower(s.name_fr)
    or lower(btrim(coalesce(nullif(c.subcategory, ''), c.name))) = lower(s.name_en)
    or lower(btrim(coalesce(nullif(c.subcategory, ''), c.name))) = lower(s.slug)
  );
