import { supabase } from "./supabase";

export type ScientificLanguage = "fr" | "en" | "pt" | "es";

export type ScientificDiscipline = {
  slug: string;
  kind: "discipline" | "interdisciplinary";
  name_fr: string;
  name_en: string;
  name_pt: string;
  name_es: string;
  sort_order: number;
  is_active: boolean;
};

export type ScientificSubdiscipline = {
  discipline_slug: string;
  slug: string;
  name_fr: string;
  name_en: string;
  name_pt: string;
  name_es: string;
  sort_order: number;
  is_active: boolean;
};

export function localizedDisciplineName(
  discipline: ScientificDiscipline,
  language: ScientificLanguage,
): string {
  return discipline[`name_${language}`] || discipline.name_en || discipline.name_fr;
}

export function localizedSubdisciplineName(
  subdiscipline: ScientificSubdiscipline,
  language: ScientificLanguage,
): string {
  return subdiscipline[`name_${language}`] || subdiscipline.name_en || subdiscipline.name_fr;
}

export async function fetchScientificTaxonomy(): Promise<{
  disciplines: ScientificDiscipline[];
  subdisciplines: ScientificSubdiscipline[];
}> {
  try {
    const [disciplineResult, subdisciplineResult] = await Promise.all([
      supabase
        .from("scientific_disciplines")
        .select("slug,kind,name_fr,name_en,name_pt,name_es,sort_order,is_active")
        .eq("kind", "discipline")
        .eq("is_active", true)
        .order("sort_order", { ascending: true }),
      supabase
        .from("scientific_subdisciplines")
        .select("discipline_slug,slug,name_fr,name_en,name_pt,name_es,sort_order,is_active")
        .eq("is_active", true)
        .order("sort_order", { ascending: true }),
    ]);

    if (disciplineResult.error) throw disciplineResult.error;
    if (subdisciplineResult.error) throw subdisciplineResult.error;

    return {
      disciplines: (disciplineResult.data ?? []) as ScientificDiscipline[],
      subdisciplines: (subdisciplineResult.data ?? []) as ScientificSubdiscipline[],
    };
  } catch (cause) {
    throw cause instanceof Error
      ? cause
      : new Error("Unable to load the scientific taxonomy.");
  }
}
