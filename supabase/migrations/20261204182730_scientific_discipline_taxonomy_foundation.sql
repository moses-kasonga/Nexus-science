-- NEXUS SCIENCE: normalized scientific taxonomy foundation.
-- Additive only: legacy course labels and existing Community rows are preserved.

create table if not exists public.scientific_disciplines (
  slug text primary key,
  kind text not null default 'discipline'
    check (kind in ('discipline', 'interdisciplinary')),
  name_fr text not null check (length(btrim(name_fr)) > 0),
  name_en text not null check (length(btrim(name_en)) > 0),
  name_pt text not null check (length(btrim(name_pt)) > 0),
  name_es text not null check (length(btrim(name_es)) > 0),
  description_fr text,
  description_en text,
  description_pt text,
  description_es text,
  icon text not null default 'book-open',
  sort_order integer not null default 0,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint scientific_disciplines_slug_format
    check (slug ~ '^[a-z][a-z0-9_]{1,63}$')
);

create table if not exists public.scientific_subdisciplines (
  discipline_slug text not null
    references public.scientific_disciplines(slug) on update cascade on delete restrict,
  slug text not null,
  name_fr text not null check (length(btrim(name_fr)) > 0),
  name_en text not null check (length(btrim(name_en)) > 0),
  name_pt text not null check (length(btrim(name_pt)) > 0),
  name_es text not null check (length(btrim(name_es)) > 0),
  sort_order integer not null default 0,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (discipline_slug, slug),
  constraint scientific_subdisciplines_slug_format
    check (slug ~ '^[a-z][a-z0-9_]{1,63}$')
);

insert into public.scientific_disciplines
  (slug, kind, name_fr, name_en, name_pt, name_es, icon, sort_order, is_active)
values
  ('biology', 'discipline', 'Biologie', 'Biology', 'Biologia', 'Biología', 'dna', 10, true),
  ('chemistry', 'discipline', 'Chimie', 'Chemistry', 'Química', 'Química', 'flask-conical', 20, true),
  ('physics', 'discipline', 'Physique', 'Physics', 'Física', 'Física', 'atom', 30, true),
  ('mathematics', 'discipline', 'Mathématiques', 'Mathematics', 'Matemática', 'Matemáticas', 'calculator', 40, true),
  ('health', 'discipline', 'Santé et médecine', 'Health and medicine', 'Saúde e medicina', 'Salud y medicina', 'heart-pulse', 50, true),
  ('computer_science', 'discipline', 'Informatique', 'Computer science', 'Informática', 'Informática', 'computer', 60, true),
  ('engineering', 'discipline', 'Ingénierie', 'Engineering', 'Engenharia', 'Ingeniería', 'cog', 70, true),
  ('earth_sciences', 'discipline', 'Sciences de la Terre', 'Earth sciences', 'Ciências da Terra', 'Ciencias de la Tierra', 'mountain', 80, true),
  ('environmental_science', 'discipline', 'Sciences de l’environnement', 'Environmental science', 'Ciências ambientais', 'Ciencias ambientales', 'leaf', 90, true),
  ('astronomy_space', 'discipline', 'Astronomie et sciences spatiales', 'Astronomy and space sciences', 'Astronomia e ciências espaciais', 'Astronomía y ciencias espaciales', 'telescope', 100, true),
  ('general', 'interdisciplinary', 'Interdisciplinaire', 'Interdisciplinary', 'Interdisciplinar', 'Interdisciplinar', 'orbit', 110, true)
on conflict (slug) do update set
  kind = excluded.kind,
  name_fr = excluded.name_fr,
  name_en = excluded.name_en,
  name_pt = excluded.name_pt,
  name_es = excluded.name_es,
  icon = excluded.icon,
  sort_order = excluded.sort_order,
  is_active = excluded.is_active,
  updated_at = now();

insert into public.scientific_subdisciplines
  (discipline_slug, slug, name_fr, name_en, name_pt, name_es, sort_order, is_active)
values
  ('biology', 'cell_biology', 'Biologie cellulaire', 'Cell biology', 'Biologia celular', 'Biología celular', 10, true),
  ('biology', 'genetics', 'Génétique', 'Genetics', 'Genética', 'Genética', 20, true),
  ('biology', 'microbiology', 'Microbiologie', 'Microbiology', 'Microbiologia', 'Microbiología', 30, true),
  ('biology', 'botany', 'Botanique', 'Botany', 'Botânica', 'Botánica', 40, true),
  ('biology', 'zoology', 'Zoologie', 'Zoology', 'Zoologia', 'Zoología', 50, true),

  ('chemistry', 'organic_chemistry', 'Chimie organique', 'Organic chemistry', 'Química orgânica', 'Química orgánica', 10, true),
  ('chemistry', 'inorganic_chemistry', 'Chimie inorganique', 'Inorganic chemistry', 'Química inorgânica', 'Química inorgánica', 20, true),
  ('chemistry', 'analytical_chemistry', 'Chimie analytique', 'Analytical chemistry', 'Química analítica', 'Química analítica', 30, true),
  ('chemistry', 'physical_chemistry', 'Chimie physique', 'Physical chemistry', 'Físico-química', 'Fisicoquímica', 40, true),
  ('chemistry', 'biochemistry', 'Biochimie', 'Biochemistry', 'Bioquímica', 'Bioquímica', 50, true),

  ('physics', 'mechanics', 'Mécanique', 'Mechanics', 'Mecânica', 'Mecánica', 10, true),
  ('physics', 'thermodynamics', 'Thermodynamique', 'Thermodynamics', 'Termodinâmica', 'Termodinámica', 20, true),
  ('physics', 'electromagnetism', 'Électromagnétisme', 'Electromagnetism', 'Eletromagnetismo', 'Electromagnetismo', 30, true),
  ('physics', 'optics', 'Optique', 'Optics', 'Óptica', 'Óptica', 40, true),
  ('physics', 'quantum_physics', 'Physique quantique', 'Quantum physics', 'Física quântica', 'Física cuántica', 50, true),

  ('mathematics', 'algebra', 'Algèbre', 'Algebra', 'Álgebra', 'Álgebra', 10, true),
  ('mathematics', 'mathematical_analysis', 'Analyse mathématique', 'Mathematical analysis', 'Análise matemática', 'Análisis matemático', 20, true),
  ('mathematics', 'geometry', 'Géométrie', 'Geometry', 'Geometria', 'Geometría', 30, true),
  ('mathematics', 'statistics', 'Statistiques', 'Statistics', 'Estatística', 'Estadística', 40, true),
  ('mathematics', 'probability', 'Probabilités', 'Probability', 'Probabilidade', 'Probabilidad', 50, true),

  ('health', 'anatomy', 'Anatomie', 'Anatomy', 'Anatomia', 'Anatomía', 10, true),
  ('health', 'physiology', 'Physiologie', 'Physiology', 'Fisiologia', 'Fisiología', 20, true),
  ('health', 'cardiology', 'Cardiologie', 'Cardiology', 'Cardiologia', 'Cardiología', 30, true),
  ('health', 'pharmacology', 'Pharmacologie', 'Pharmacology', 'Farmacologia', 'Farmacología', 40, true),
  ('health', 'public_health', 'Santé publique', 'Public health', 'Saúde pública', 'Salud pública', 50, true),

  ('computer_science', 'programming', 'Programmation', 'Programming', 'Programação', 'Programación', 10, true),
  ('computer_science', 'artificial_intelligence', 'Intelligence artificielle', 'Artificial intelligence', 'Inteligência artificial', 'Inteligencia artificial', 20, true),
  ('computer_science', 'cybersecurity', 'Cybersécurité', 'Cybersecurity', 'Cibersegurança', 'Ciberseguridad', 30, true),
  ('computer_science', 'computer_networks', 'Réseaux informatiques', 'Computer networks', 'Redes de computadores', 'Redes informáticas', 40, true),
  ('computer_science', 'databases', 'Bases de données', 'Databases', 'Bases de dados', 'Bases de datos', 50, true),

  ('engineering', 'electrical_engineering', 'Génie électrique', 'Electrical engineering', 'Engenharia elétrica', 'Ingeniería eléctrica', 10, true),
  ('engineering', 'mechanical_engineering', 'Génie mécanique', 'Mechanical engineering', 'Engenharia mecânica', 'Ingeniería mecánica', 20, true),
  ('engineering', 'civil_engineering', 'Génie civil', 'Civil engineering', 'Engenharia civil', 'Ingeniería civil', 30, true),
  ('engineering', 'electronics', 'Électronique', 'Electronics', 'Eletrónica', 'Electrónica', 40, true),
  ('engineering', 'biomedical_engineering', 'Génie biomédical', 'Biomedical engineering', 'Engenharia biomédica', 'Ingeniería biomédica', 50, true),

  ('earth_sciences', 'geology', 'Géologie', 'Geology', 'Geologia', 'Geología', 10, true),
  ('earth_sciences', 'geophysics', 'Géophysique', 'Geophysics', 'Geofísica', 'Geofísica', 20, true),
  ('earth_sciences', 'hydrology', 'Hydrologie', 'Hydrology', 'Hidrologia', 'Hidrología', 30, true),
  ('earth_sciences', 'meteorology', 'Météorologie', 'Meteorology', 'Meteorologia', 'Meteorología', 40, true),
  ('earth_sciences', 'oceanography', 'Océanographie', 'Oceanography', 'Oceanografia', 'Oceanografía', 50, true),

  ('environmental_science', 'ecology', 'Écologie', 'Ecology', 'Ecologia', 'Ecología', 10, true),
  ('environmental_science', 'climatology', 'Climatologie', 'Climatology', 'Climatologia', 'Climatología', 20, true),
  ('environmental_science', 'biodiversity', 'Biodiversité', 'Biodiversity', 'Biodiversidade', 'Biodiversidad', 30, true),
  ('environmental_science', 'environmental_chemistry', 'Chimie environnementale', 'Environmental chemistry', 'Química ambiental', 'Química ambiental', 40, true),
  ('environmental_science', 'sustainability', 'Développement durable', 'Sustainability', 'Sustentabilidade', 'Sostenibilidad', 50, true),

  ('astronomy_space', 'astrophysics', 'Astrophysique', 'Astrophysics', 'Astrofísica', 'Astrofísica', 10, true),
  ('astronomy_space', 'cosmology', 'Cosmologie', 'Cosmology', 'Cosmologia', 'Cosmología', 20, true),
  ('astronomy_space', 'planetary_science', 'Sciences planétaires', 'Planetary science', 'Ciências planetárias', 'Ciencias planetarias', 30, true),
  ('astronomy_space', 'space_exploration', 'Exploration spatiale', 'Space exploration', 'Exploração espacial', 'Exploración espacial', 40, true),
  ('astronomy_space', 'observational_astronomy', 'Astronomie observationnelle', 'Observational astronomy', 'Astronomia observacional', 'Astronomía observacional', 50, true)
on conflict (discipline_slug, slug) do update set
  name_fr = excluded.name_fr,
  name_en = excluded.name_en,
  name_pt = excluded.name_pt,
  name_es = excluded.name_es,
  sort_order = excluded.sort_order,
  is_active = excluded.is_active,
  updated_at = now();

alter table public.courses
  add column if not exists discipline_slug text,
  add column if not exists subdiscipline_slug text;

alter table public.courses
  drop constraint if exists courses_subdiscipline_requires_discipline,
  drop constraint if exists courses_discipline_slug_fkey,
  drop constraint if exists courses_subdiscipline_fkey;

alter table public.courses
  add constraint courses_discipline_slug_fkey
    foreign key (discipline_slug)
    references public.scientific_disciplines(slug)
    on update cascade on delete restrict,
  add constraint courses_subdiscipline_fkey
    foreign key (discipline_slug, subdiscipline_slug)
    references public.scientific_subdisciplines(discipline_slug, slug)
    on update cascade on delete restrict,
  add constraint courses_subdiscipline_requires_discipline
    check (subdiscipline_slug is null or discipline_slug is not null);

create index if not exists courses_discipline_slug_idx
  on public.courses (discipline_slug, subdiscipline_slug);

-- Backfill known legacy category labels without changing their displayed text.
update public.courses c
set discipline_slug = d.slug
from public.scientific_disciplines d
where d.kind = 'discipline'
  and c.discipline_slug is null
  and (
    lower(btrim(c.category)) = lower(d.name_fr)
    or lower(btrim(c.category)) = lower(d.name_en)
  );

alter table public.community_groups
  drop constraint if exists community_groups_subject_check,
  drop constraint if exists community_groups_subject_fkey;

alter table public.community_groups
  add constraint community_groups_subject_fkey
    foreign key (subject)
    references public.scientific_disciplines(slug)
    on update cascade on delete restrict;

alter table public.community_preferences
  drop constraint if exists community_preferences_exactly_two_subjects;

alter table public.community_preferences
  add constraint community_preferences_exactly_two_subjects
  check (
    cardinality(subjects) = 2
    and array_ndims(subjects) = 1
    and array_lower(subjects, 1) = 1
    and array_position(subjects, null::text) is null
    and subjects[1] <> subjects[2]
  );

create or replace function public.validate_community_preference_disciplines()
returns trigger
language plpgsql
set search_path = ''
as $function$
declare
  v_invalid_slug text;
begin
  if new.subjects is null
     or cardinality(new.subjects) <> 2
     or array_ndims(new.subjects) <> 1
     or array_lower(new.subjects, 1) <> 1
     or array_position(new.subjects, null::text) is not null
     or new.subjects[1] = new.subjects[2] then
    raise exception 'Exactly two distinct scientific disciplines are required'
      using errcode = '23514';
  end if;

  select preference.slug
    into v_invalid_slug
  from unnest(new.subjects) as preference(slug)
  left join public.scientific_disciplines discipline
    on discipline.slug = preference.slug
   and discipline.kind = 'discipline'
   and discipline.is_active = true
  where discipline.slug is null
  limit 1;

  if v_invalid_slug is not null then
    raise exception 'Unknown or inactive scientific discipline: %', v_invalid_slug
      using errcode = '23503';
  end if;

  return new;
end;
$function$;

revoke all on function public.validate_community_preference_disciplines()
  from public, anon, authenticated;

drop trigger if exists community_preferences_validate_disciplines
  on public.community_preferences;

create trigger community_preferences_validate_disciplines
before insert or update of subjects
on public.community_preferences
for each row
execute function public.validate_community_preference_disciplines();

alter table public.scientific_disciplines enable row level security;
alter table public.scientific_subdisciplines enable row level security;

revoke all on public.scientific_disciplines, public.scientific_subdisciplines
  from public, anon, authenticated;

grant select on public.scientific_disciplines, public.scientific_subdisciplines
  to anon, authenticated;

drop policy if exists scientific_disciplines_read_active
  on public.scientific_disciplines;
create policy scientific_disciplines_read_active
  on public.scientific_disciplines
  for select to anon, authenticated
  using (is_active = true);

drop policy if exists scientific_subdisciplines_read_active
  on public.scientific_subdisciplines;
create policy scientific_subdisciplines_read_active
  on public.scientific_subdisciplines
  for select to anon, authenticated
  using (
    is_active = true
    and exists (
      select 1
      from public.scientific_disciplines discipline
      where discipline.slug = scientific_subdisciplines.discipline_slug
        and discipline.is_active = true
    )
  );
