import { useEffect, useMemo, useState, type FormEvent } from "react";
import {
  fetchScientificTaxonomy,
  localizedDisciplineName,
  localizedSubdisciplineName,
  type ScientificDiscipline,
  type ScientificSubdiscipline,
  type ScientificLanguage,
} from "../lib/scientificTaxonomy";
import type { MoiseCourseDraft } from "../lib/moiseCourseDrafts";
import MarkdownContent from "./MarkdownContent";
import "./moise-course-preview.css";

type Props = {
  draft: Omit<MoiseCourseDraft, "discipline_slug" | "subdiscipline_slug">;
  language: ScientificLanguage;
  saving: boolean;
  error: string;
  onClose: () => void;
  onSave: (draft: MoiseCourseDraft) => void;
};

const labels = {
  fr: { title:"Aperçu du cours", subtitle:"Brouillon privé — rien n'est publié", courseTitle:"Titre", description:"Description", level:"Niveau", duration:"Durée (minutes)", discipline:"Discipline", subdiscipline:"Sous-discipline", objectives:"Objectifs pédagogiques", prerequisites:"Prérequis", modules:"Modules", moduleTitle:"Titre du module", moduleDescription:"Description du module", lessons:"Leçons", lessonTitle:"Titre de la leçon", lessonContent:"Contenu pédagogique (Markdown)", renderPreview:"Voir le rendu pédagogique", close:"Fermer", save:"Enregistrer le brouillon", saving:"Enregistrement…", loading:"Chargement des disciplines…", choose:"Choisir…", error:"Impossible de charger le catalogue scientifique." },
  en: { title:"Course preview", subtitle:"Private draft — nothing is published", courseTitle:"Title", description:"Description", level:"Level", duration:"Duration (minutes)", discipline:"Discipline", subdiscipline:"Subdiscipline", objectives:"Learning objectives", prerequisites:"Prerequisites", modules:"Modules", moduleTitle:"Module title", moduleDescription:"Module description", lessons:"Lessons", lessonTitle:"Lesson title", lessonContent:"Learning content (Markdown)", renderPreview:"Preview formatted content", close:"Close", save:"Save draft", saving:"Saving…", loading:"Loading disciplines…", choose:"Choose…", error:"Unable to load the scientific catalogue." },
  pt: { title:"Pré-visualização do curso", subtitle:"Rascunho privado — nada será publicado", courseTitle:"Título", description:"Descrição", level:"Nível", duration:"Duração (minutos)", discipline:"Disciplina", subdiscipline:"Subdisciplina", objectives:"Objetivos de aprendizagem", prerequisites:"Pré-requisitos", modules:"Módulos", moduleTitle:"Título do módulo", moduleDescription:"Descrição do módulo", lessons:"Aulas", lessonTitle:"Título da aula", lessonContent:"Conteúdo pedagógico (Markdown)", renderPreview:"Pré-visualizar conteúdo formatado", close:"Fechar", save:"Guardar rascunho", saving:"A guardar…", loading:"A carregar disciplinas…", choose:"Escolher…", error:"Não foi possível carregar o catálogo científico." },
  es: { title:"Vista previa del curso", subtitle:"Borrador privado — nada se publica", courseTitle:"Título", description:"Descripción", level:"Nivel", duration:"Duración (minutos)", discipline:"Disciplina", subdiscipline:"Subdisciplina", objectives:"Objetivos de aprendizaje", prerequisites:"Requisitos previos", modules:"Módulos", moduleTitle:"Título del módulo", moduleDescription:"Descripción del módulo", lessons:"Lecciones", lessonTitle:"Título de la lección", lessonContent:"Contenido didáctico (Markdown)", renderPreview:"Ver contenido formateado", close:"Cerrar", save:"Guardar borrador", saving:"Guardando…", loading:"Cargando disciplinas…", choose:"Elegir…", error:"No se pudo cargar el catálogo científico." },
};

export default function MoiseCourseDraftPreview({ draft, language, saving, error, onClose, onSave }: Props) {
  const t = labels[language];
  const [form, setForm] = useState<MoiseCourseDraft>({
    ...draft,
    discipline_slug: "",
    subdiscipline_slug: null,
  });
  const [disciplines, setDisciplines] = useState<ScientificDiscipline[]>([]);
  const [subdisciplines, setSubdisciplines] = useState<ScientificSubdiscipline[]>([]);
  const [taxonomyLoading, setTaxonomyLoading] = useState(true);
  const [taxonomyError, setTaxonomyError] = useState("");
  const [objectivesText, setObjectivesText] = useState(
    Array.isArray(draft.learning_metadata.objectives) ? (draft.learning_metadata.objectives as string[]).join("\n") : "",
  );
  const [prerequisitesText, setPrerequisitesText] = useState(
    Array.isArray(draft.learning_metadata.prerequisites) ? (draft.learning_metadata.prerequisites as string[]).join("\n") : "",
  );

  useEffect(() => {
    let active = true;
    void (async () => {
      try {
        const result = await fetchScientificTaxonomy();
        if (!active) return;
        setDisciplines(result.disciplines);
        setSubdisciplines(result.subdisciplines);
        const preferred = result.disciplines.find((item) => item.slug === "biology") ?? result.disciplines[0];
        if (preferred) setForm((current) => ({ ...current, discipline_slug: preferred.slug }));
      } catch {
        if (active) setTaxonomyError(t.error);
      } finally {
        if (active) setTaxonomyLoading(false);
      }
    })();
    return () => { active = false; };
  }, [t.error]);

  const availableSubdisciplines = useMemo(
    () => subdisciplines.filter((item) => item.discipline_slug === form.discipline_slug),
    [subdisciplines, form.discipline_slug],
  );

  function updateModule(moduleIndex: number, patch: Partial<MoiseCourseDraft["modules"][number]>) {
    setForm((current) => ({
      ...current,
      modules: current.modules.map((module, index) => index === moduleIndex ? { ...module, ...patch } : module),
    }));
  }

  function updateLesson(moduleIndex: number, lessonIndex: number, patch: Partial<MoiseCourseDraft["modules"][number]["lessons"][number]>) {
    setForm((current) => ({
      ...current,
      modules: current.modules.map((module, index) => index !== moduleIndex ? module : ({
        ...module,
        lessons: module.lessons.map((lesson, index) => index === lessonIndex ? { ...lesson, ...patch } : lesson),
      })),
    }));
  }

  function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    onSave({
      ...form,
      learning_metadata: {
        ...form.learning_metadata,
        objectives: objectivesText.split("\n").map((item) => item.trim()).filter(Boolean),
        prerequisites: prerequisitesText.split("\n").map((item) => item.trim()).filter(Boolean),
      },
    });
  }

  return (
    <div className="moise-course-overlay" role="presentation">
      <section className="moise-course-dialog" role="dialog" aria-modal="true" aria-labelledby="moise-course-title">
        <header className="moise-course-header">
          <div><p className="moise-course-kicker">NEXUS SCIENCE · MOÏSE</p><h2 id="moise-course-title">{t.title}</h2><p>{t.subtitle}</p></div>
          <button type="button" className="moise-course-close" onClick={onClose} aria-label={t.close}>×</button>
        </header>
        <form onSubmit={submit} className="moise-course-form">
          <div className="moise-course-grid">
            <label>{t.courseTitle}<input required maxLength={150} value={form.title} onChange={(event) => setForm((current) => ({ ...current, title: event.target.value }))} /></label>
            <label>{t.level}<input required maxLength={100} value={form.level} onChange={(event) => setForm((current) => ({ ...current, level: event.target.value }))} /></label>
            <label>{t.duration}<input type="number" min="1" max="10000" value={form.duration_minutes ?? ""} onChange={(event) => setForm((current) => ({ ...current, duration_minutes: event.target.value ? Number(event.target.value) : null }))} /></label>
            <label>{t.discipline}
              <select required value={form.discipline_slug} disabled={taxonomyLoading || disciplines.length === 0} onChange={(event) => setForm((current) => ({ ...current, discipline_slug: event.target.value, subdiscipline_slug: null }))}>
                <option value="">{t.choose}</option>
                {disciplines.map((item) => <option key={item.slug} value={item.slug}>{localizedDisciplineName(item, language)}</option>)}
              </select>
            </label>
            <label>{t.subdiscipline}
              <select value={form.subdiscipline_slug ?? ""} disabled={taxonomyLoading || !form.discipline_slug} onChange={(event) => setForm((current) => ({ ...current, subdiscipline_slug: event.target.value || null }))}>
                <option value="">{t.choose}</option>
                {availableSubdisciplines.map((item) => <option key={item.slug} value={item.slug}>{localizedSubdisciplineName(item, language)}</option>)}
              </select>
            </label>
          </div>
          {taxonomyLoading && <p className="moise-course-muted">{t.loading}</p>}
          {taxonomyError && <p className="moise-course-error" role="alert">{taxonomyError}</p>}
          <label>{t.description}<textarea required rows={3} maxLength={10000} value={form.description} onChange={(event) => setForm((current) => ({ ...current, description: event.target.value }))} /></label>
          <div className="moise-course-grid">
            <label>{t.objectives}<textarea rows={4} value={objectivesText} onChange={(event) => setObjectivesText(event.target.value)} /></label>
            <label>{t.prerequisites}<textarea rows={4} value={prerequisitesText} onChange={(event) => setPrerequisitesText(event.target.value)} /></label>
          </div>
          <h3>{t.modules} ({form.modules.length})</h3>
          {form.modules.map((module, moduleIndex) => (
            <fieldset className="moise-course-module" key={moduleIndex}>
              <legend>{moduleIndex + 1}. {module.title}</legend>
              <label>{t.moduleTitle}<input required maxLength={200} value={module.title} onChange={(event) => updateModule(moduleIndex, { title: event.target.value })} /></label>
              <label>{t.moduleDescription}<textarea rows={2} maxLength={10000} value={module.description ?? ""} onChange={(event) => updateModule(moduleIndex, { description: event.target.value })} /></label>
              <h4>{t.lessons} ({module.lessons.length})</h4>
              {module.lessons.map((lesson, lessonIndex) => (
                <div className="moise-course-lesson" key={lessonIndex}>
                  <label>{t.lessonTitle}<input required maxLength={180} value={lesson.title} onChange={(event) => updateLesson(moduleIndex, lessonIndex, { title: event.target.value })} /></label>
                  <label>{t.lessonContent}<textarea required rows={8} maxLength={50000} value={lesson.content} onChange={(event) => updateLesson(moduleIndex, lessonIndex, { content: event.target.value })} /></label>
                  <details className="moise-course-rendered"><summary>{t.renderPreview}</summary><MarkdownContent content={lesson.content} /></details>
                </div>
              ))}
            </fieldset>
          ))}
          {error && <p className="moise-course-error" role="alert">{error}</p>}
          <footer className="moise-course-footer">
            <button type="button" className="moise-course-secondary" onClick={onClose} disabled={saving}>{t.close}</button>
            <button type="submit" className="moise-course-primary" disabled={saving || taxonomyLoading || !!taxonomyError || !form.discipline_slug || form.modules.length === 0}>{saving ? t.saving : t.save}</button>
          </footer>
        </form>
      </section>
    </div>
  );
}
