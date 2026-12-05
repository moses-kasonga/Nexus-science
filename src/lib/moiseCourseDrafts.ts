import { supabase } from "./supabase";

export type MoiseDraftLesson = {
  title: string;
  content: string;
};

export type MoiseDraftModule = {
  title: string;
  description?: string;
  lessons: MoiseDraftLesson[];
};

export type MoiseCourseDraft = {
  title: string;
  description: string;
  level: string;
  duration_minutes: number | null;
  discipline_slug: string;
  subdiscipline_slug: string | null;
  learning_metadata: Record<string, unknown>;
  modules: MoiseDraftModule[];
};

export async function saveMoiseCourseDraft(draft: MoiseCourseDraft): Promise<string> {
  try {
    const { data: authData, error: authError } = await supabase.auth.getUser();
    if (authError) throw new Error("La session NEXUS n'a pas pu être vérifiée.");
    if (!authData.user) throw new Error("Connectez-vous à NEXUS SCIENCE pour enregistrer ce brouillon.");

    const { data, error } = await supabase.rpc("create_moise_course_draft", {
      p_course: {
        title: draft.title.trim(),
        description: draft.description.trim(),
        level: draft.level.trim(),
        duration_minutes: draft.duration_minutes,
        discipline_slug: draft.discipline_slug,
        subdiscipline_slug: draft.subdiscipline_slug,
        learning_metadata: draft.learning_metadata,
        modules: draft.modules.map((module) => ({
          title: module.title.trim(),
          description: module.description?.trim() || null,
          lessons: module.lessons.map((lesson) => ({
            title: lesson.title.trim(),
            content: lesson.content.trim(),
          })),
        })),
      },
    });

    if (error) throw new Error(error.message || "Le brouillon n'a pas pu être enregistré.");
    if (typeof data !== "string" || !data) throw new Error("La base de données n'a pas retourné l'identifiant du cours.");
    return data;
  } catch (cause) {
    throw cause instanceof Error ? cause : new Error("Échec de l'enregistrement du brouillon.");
  } finally {
    // No persistent client resource is held by this operation.
  }
}
