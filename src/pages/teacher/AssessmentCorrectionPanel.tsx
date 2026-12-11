import { useEffect, useState, type FormEvent } from "react";
import { supabase } from "../../lib/supabase";
import { useLanguage } from "../../lib/i18n";

type CorrectionAssessment = {
  id: string;
  title: string;
  published: boolean;
  results_published: boolean;
  max_score: number;
  submissions_paused: boolean;
};

type RosterStudent = { id: string; name: string; email: string; status: string };
type EditableQuestion = {
  prompt: string;
  question_type: "multiple_choice" | "written";
  points: string;
  options: string[];
  correct_option_indexes: number[];
  expected_text: string;
  explanation: string;
};

type CorrectionRequest = {
  id: string;
  status: string;
  reason: string;
  change_summary: string;
  proposed_content: {
    title: string;
    description: string | null;
    kind: "quiz" | "devoir" | "examen";
    max_score: number;
    due_date: string | null;
    allow_multiple_choice: boolean;
    allow_written: boolean;
    questions: Array<{
      prompt: string;
      question_type: "multiple_choice" | "written";
      points: number;
      options?: string[];
      correct_option_indexes?: number[];
      expected_text?: string | null;
      explanation?: string | null;
      position?: number;
    }>;
  };
  pause_submissions: boolean;
  reviewer_note: string | null;
  base_version_number: number;
  created_at: string;
};

type ScoreCorrectionRequest = {
  id: string;
  student_id: string;
  student_first_name: string | null;
  student_last_name: string | null;
  base_score: number | null;
  proposed_score: number;
  proposed_comment: string | null;
  reason: string;
  status: string;
  reviewer_note: string | null;
};

type ResultRow = { student_id: string; score: number | null; comment: string | null; assessment_version_id: string; max_score: number };

const copy = {
  fr: {
    title: "Correction après publication",
    intro: "Signalez l'erreur et proposez une version complète. L'administration doit valider chaque correction.",
    report: "Signaler une erreur",
    reason: "Motif de l'erreur",
    summary: "Correction proposée (résumé)",
    pause: "Suspendre les nouvelles soumissions pendant l'examen administratif",
    send: "Envoyer la demande",
    cancel: "Annuler",
    load: "Charger la version publiée",
    content: "Contenu proposé",
    titleField: "Titre",
    description: "Consignes",
    max: "Barème maximal",
    due: "Date limite",
    question: "Question",
    points: "Points",
    written: "Réponse écrite",
    choice: "Choix multiples",
    expected: "Réponse attendue",
    explanation: "Explication",
    correct: "Bonne réponse",
    addQuestion: "Ajouter une question",
    addOption: "Ajouter une proposition",
    remove: "Retirer",
    requests: "Historique des demandes",
    pending: "En attente",
    changes_requested: "Modifications demandées",
    approved: "Approuvée",
    rejected: "Refusée",
    scoreTitle: "Réviser une note publiée",
    scoreIntro: "L'enseignant propose une nouvelle note. Seule l'administration peut l'appliquer.",
    scoreRequest: "Demander la révision",
    currentScore: "Note actuelle",
    proposedScore: "Nouvelle note proposée",
    comment: "Commentaire révisé",
    sendScore: "Envoyer la demande de révision",
    scoreRequests: "Demandes de révision des notes",
    loading: "Chargement…",
    success: "Demande envoyée. L'administration a été notifiée.",
    error: "Une erreur est survenue.",
    none: "Aucune demande.",
    resume: "Reprendre et modifier",
    inReview: "Une demande est déjà en cours d’examen."
  },
  en: {
    title: "Correction after publication",
    intro: "Report the error and propose a complete version. Every correction requires administrator approval.",
    report: "Report an error",
    reason: "Reason for the error",
    summary: "Proposed correction summary",
    pause: "Pause new submissions while the administrator reviews the request",
    send: "Send request",
    cancel: "Cancel",
    load: "Load published version",
    content: "Proposed content",
    titleField: "Title",
    description: "Instructions",
    max: "Maximum score",
    due: "Due date",
    question: "Question",
    points: "Points",
    written: "Written answer",
    choice: "Multiple choice",
    expected: "Expected answer",
    explanation: "Explanation",
    correct: "Correct answer",
    addQuestion: "Add question",
    addOption: "Add option",
    remove: "Remove",
    requests: "Request history",
    pending: "Pending",
    changes_requested: "Changes requested",
    approved: "Approved",
    rejected: "Rejected",
    scoreTitle: "Revise a published grade",
    scoreIntro: "The teacher proposes a new grade. Only an administrator can apply it.",
    scoreRequest: "Request revision",
    currentScore: "Current grade",
    proposedScore: "Proposed new grade",
    comment: "Revised comment",
    sendScore: "Send revision request",
    scoreRequests: "Grade revision requests",
    loading: "Loading…",
    success: "Request sent. The administration has been notified.",
    error: "An error occurred.",
    none: "No requests.",
    resume: "Resume and edit",
    inReview: "A request is already under review."
  },
  pt: {
    title: "Correção após publicação",
    intro: "Comunique o erro e proponha uma versão completa. Cada correção exige aprovação administrativa.",
    report: "Comunicar um erro",
    reason: "Motivo do erro",
    summary: "Resumo da correção proposta",
    pause: "Suspender novas submissões durante a análise administrativa",
    send: "Enviar pedido",
    cancel: "Cancelar",
    load: "Carregar versão publicada",
    content: "Conteúdo proposto",
    titleField: "Título",
    description: "Instruções",
    max: "Cotação máxima",
    due: "Prazo",
    question: "Pergunta",
    points: "Pontos",
    written: "Resposta escrita",
    choice: "Escolha múltipla",
    expected: "Resposta esperada",
    explanation: "Explicação",
    correct: "Resposta correta",
    addQuestion: "Adicionar pergunta",
    addOption: "Adicionar opção",
    remove: "Remover",
    requests: "Histórico dos pedidos",
    pending: "Pendente",
    changes_requested: "Alterações solicitadas",
    approved: "Aprovado",
    rejected: "Recusado",
    scoreTitle: "Rever uma nota publicada",
    scoreIntro: "O professor propõe uma nova nota. Apenas a administração pode aplicá-la.",
    scoreRequest: "Pedir revisão",
    currentScore: "Nota atual",
    proposedScore: "Nova nota proposta",
    comment: "Comentário revisto",
    sendScore: "Enviar pedido de revisão",
    scoreRequests: "Pedidos de revisão de notas",
    loading: "A carregar…",
    success: "Pedido enviado. A administração foi notificada.",
    error: "Ocorreu um erro.",
    none: "Não existem pedidos.",
    resume: "Retomar e editar",
    inReview: "Já existe um pedido em análise."
  },
  es: {
    title: "Corrección después de la publicación",
    intro: "Informe del error y proponga una versión completa. Toda corrección requiere aprobación administrativa.",
    report: "Informar de un error",
    reason: "Motivo del error",
    summary: "Resumen de la corrección propuesta",
    pause: "Pausar nuevos envíos mientras se revisa la solicitud",
    send: "Enviar solicitud",
    cancel: "Cancelar",
    load: "Cargar versión publicada",
    content: "Contenido propuesto",
    titleField: "Título",
    description: "Instrucciones",
    max: "Puntuación máxima",
    due: "Fecha límite",
    question: "Pregunta",
    points: "Puntos",
    written: "Respuesta escrita",
    choice: "Opción múltiple",
    expected: "Respuesta esperada",
    explanation: "Explicación",
    correct: "Respuesta correcta",
    addQuestion: "Añadir pregunta",
    addOption: "Añadir opción",
    remove: "Quitar",
    requests: "Historial de solicitudes",
    pending: "Pendiente",
    changes_requested: "Cambios solicitados",
    approved: "Aprobada",
    rejected: "Rechazada",
    scoreTitle: "Revisar una nota publicada",
    scoreIntro: "El profesor propone una nueva nota. Solo la administración puede aplicarla.",
    scoreRequest: "Solicitar revisión",
    currentScore: "Nota actual",
    proposedScore: "Nueva nota propuesta",
    comment: "Comentario revisado",
    sendScore: "Enviar solicitud de revisión",
    scoreRequests: "Solicitudes de revisión de notas",
    loading: "Cargando…",
    success: "Solicitud enviada. La administración ha sido notificada.",
    error: "Se ha producido un error.",
    none: "No hay solicitudes.",
    resume: "Reanudar y editar",
    inReview: "Ya hay una solicitud en revisión."
  }
};

function statusLabel(status: string, t: typeof copy.fr) {
  return t[status as keyof typeof t] ?? status;
}

export default function AssessmentCorrectionPanel({
  assessment,
  students
}: {
  assessment: CorrectionAssessment;
  students: RosterStudent[];
}) {
  const language = useLanguage() as keyof typeof copy;
  const t = copy[language] ?? copy.fr;

  const [showContentForm, setShowContentForm] = useState(false);
  const [editingRequestId, setEditingRequestId] = useState<string | null>(null);
  const [loadingSnapshot, setLoadingSnapshot] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [notice, setNotice] = useState("");

  const [title, setTitle] = useState("");
  const [description, setDescription] = useState("");
  const [kind, setKind] = useState<"quiz" | "devoir" | "examen">("devoir");
  const [maxScore, setMaxScore] = useState("20");
  const [dueDate, setDueDate] = useState("");
  const [allowMultipleChoice, setAllowMultipleChoice] = useState(true);
  const [allowWritten, setAllowWritten] = useState(false);
  const [questions, setQuestions] = useState<EditableQuestion[]>([]);
  const [reason, setReason] = useState("");
  const [changeSummary, setChangeSummary] = useState("");
  const [pauseSubmissions, setPauseSubmissions] = useState(true);

  const [requests, setRequests] = useState<CorrectionRequest[]>([]);
  const [scoreRequests, setScoreRequests] = useState<ScoreCorrectionRequest[]>([]);
  const [results, setResults] = useState<ResultRow[]>([]);
  const [scoreStudentId, setScoreStudentId] = useState("");
  const [editingScoreRequestId, setEditingScoreRequestId] = useState<string | null>(null);
  const [scoreReason, setScoreReason] = useState("");
  const [proposedScore, setProposedScore] = useState("");
  const [scoreMaxScore, setScoreMaxScore] = useState(assessment.max_score);
  const [proposedComment, setProposedComment] = useState("");

  async function refresh() {
    try {
      const correctionResult = await supabase.rpc("get_assessment_correction_requests", {
        p_assessment_id: assessment.id
      });
      if (correctionResult.error) throw correctionResult.error;
      setRequests((correctionResult.data ?? []) as CorrectionRequest[]);

      if (assessment.results_published) {
        const [scoreResult, resultRows] = await Promise.all([
          supabase.rpc("get_assessment_score_correction_requests", { p_assessment_id: assessment.id }),
          supabase.from("assessment_results")
            .select("student_id,score,comment,assessment_version_id")
            .eq("assessment_id", assessment.id)
        ]);
        if (scoreResult.error) throw scoreResult.error;
        if (resultRows.error) throw resultRows.error;
        const rawResults = (resultRows.data ?? []) as Array<Omit<ResultRow, "max_score">>;
        const versionIds = [...new Set(rawResults.map((result) => result.assessment_version_id))];
        const versions = versionIds.length
          ? await supabase.from("assessment_versions").select("id,max_score").in("id", versionIds)
          : { data: [], error: null };
        if (versions.error) throw versions.error;
        const maxByVersion = new Map((versions.data ?? []).map((version) => [version.id, Number(version.max_score)]));
        setScoreRequests((scoreResult.data ?? []) as ScoreCorrectionRequest[]);
        setResults(rawResults.map((result) => ({
          ...result,
          max_score: maxByVersion.get(result.assessment_version_id) ?? 0
        })));
      }
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : t.error);
    }
  }

  useEffect(() => {
    void refresh();
    // The assessment id and publication state define which request queue is loaded.
  }, [assessment.id, assessment.results_published]);

  async function loadSnapshot() {
    setLoadingSnapshot(true);
    setError("");
    try {
      const { data: assessmentRow, error: assessmentError } = await supabase
        .from("assessments")
        .select("title,description,kind,max_score,due_date,allow_multiple_choice,allow_written,current_version_id")
        .eq("id", assessment.id)
        .maybeSingle();

      if (assessmentError) throw assessmentError;
      if (!assessmentRow || !assessmentRow.current_version_id) {
        throw new Error("La version actuellement publiée est introuvable.");
      }

      const { data: questionRows, error: questionError } = await supabase
        .from("assessment_questions")
        .select("id,prompt,question_type,points,position")
        .eq("assessment_id", assessment.id)
        .eq("version_id", assessmentRow.current_version_id)
        .order("position");

      if (questionError) throw questionError;
      const qRows = questionRows ?? [];
      const questionIds = qRows.map((row) => row.id);

      const [optionRows, keyRows] = questionIds.length
        ? await Promise.all([
            supabase.from("assessment_options")
              .select("id,question_id,label,position")
              .in("question_id", questionIds)
              .order("position"),
            supabase.from("assessment_answer_keys")
              .select("question_id,correct_option_ids,expected_text,explanation")
              .in("question_id", questionIds)
          ])
        : [{ data: [], error: null }, { data: [], error: null }];

      if (optionRows.error) throw optionRows.error;
      if (keyRows.error) throw keyRows.error;

      const optionList = optionRows.data ?? [];
      const keyByQuestion = new Map((keyRows.data ?? []).map((item) => [item.question_id, item]));

      setTitle(assessmentRow.title);
      setDescription(assessmentRow.description ?? "");
      setKind(assessmentRow.kind as "quiz" | "devoir" | "examen");
      setMaxScore(String(assessmentRow.max_score));
      setDueDate(assessmentRow.due_date ?? "");
      setAllowMultipleChoice(assessmentRow.allow_multiple_choice);
      setAllowWritten(assessmentRow.allow_written);
      setQuestions(qRows.map((row) => {
        const rowOptions = optionList.filter((option) => option.question_id === row.id);
        const key = keyByQuestion.get(row.id);
        return {
          prompt: row.prompt,
          question_type: row.question_type as "multiple_choice" | "written",
          points: String(row.points),
          options: rowOptions.map((option) => option.label),
          correct_option_indexes: rowOptions.flatMap((option, index) =>
            key?.correct_option_ids?.includes(option.id) ? [index] : []
          ),
          expected_text: key?.expected_text ?? "",
          explanation: key?.explanation ?? ""
        };
      }));
      setReason("");
      setChangeSummary("");
      setPauseSubmissions(true);
      setEditingRequestId(null);
      setShowContentForm(true);
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : t.error);
    } finally {
      setLoadingSnapshot(false);
    }
  }

  function updateQuestion(index: number, patch: Partial<EditableQuestion>) {
    setQuestions((current) => current.map((question, i) =>
      i === index ? { ...question, ...patch } : question
    ));
  }

  async function submitContentCorrection(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const parsedMax = Number(maxScore.replace(",", "."));
    if (!Number.isFinite(parsedMax) || parsedMax <= 0) {
      setError("Le barème maximal doit être un nombre positif.");
      return;
    }

    const payload = {
      title: title.trim(),
      description: description.trim() || null,
      kind,
      max_score: parsedMax,
      due_date: dueDate || null,
      allow_multiple_choice: allowMultipleChoice,
      allow_written: allowWritten,
      questions: questions.map((question, index) => ({
        prompt: question.prompt.trim(),
        question_type: question.question_type,
        points: Number(question.points.replace(",", ".")),
        position: index,
        options: question.question_type === "multiple_choice" ? question.options : [],
        correct_option_indexes: question.question_type === "multiple_choice" ? question.correct_option_indexes : [],
        expected_text: question.question_type === "written" ? question.expected_text.trim() || null : null,
        explanation: question.explanation.trim() || null
      }))
    };

    setBusy(true);
    setError("");
    setNotice("");
    try {
      const result = editingRequestId
        ? await supabase.rpc("revise_assessment_correction_request", {
            p_request_id: editingRequestId,
            p_reason: reason.trim(),
            p_change_summary: changeSummary.trim(),
            p_proposed_content: payload,
            p_pause_submissions: pauseSubmissions
          })
        : await supabase.rpc("request_assessment_correction", {
            p_assessment_id: assessment.id,
            p_reason: reason.trim(),
            p_change_summary: changeSummary.trim(),
            p_proposed_content: payload,
            p_pause_submissions: pauseSubmissions
          });
      if (result.error) throw result.error;
      setNotice(t.success);
      setShowContentForm(false);
      setEditingRequestId(null);
      await refresh();
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : t.error);
    } finally {
      setBusy(false);
    }
  }

  async function submitScoreCorrection(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const parsedScore = Number(proposedScore.replace(",", "."));
    if (!Number.isFinite(parsedScore) || parsedScore < 0 || parsedScore > scoreMaxScore) {
      setError("La nouvelle note doit être comprise entre 0 et " + scoreMaxScore + ".");
      return;
    }

    setBusy(true);
    setError("");
    setNotice("");
    try {
      const result = editingScoreRequestId
        ? await supabase.rpc("revise_assessment_score_correction_request", {
            p_request_id: editingScoreRequestId,
            p_reason: scoreReason.trim(),
            p_proposed_score: parsedScore,
            p_proposed_comment: proposedComment.trim() || null
          })
        : await supabase.rpc("request_assessment_score_correction", {
            p_assessment_id: assessment.id,
            p_student_id: scoreStudentId,
            p_reason: scoreReason.trim(),
            p_proposed_score: parsedScore,
            p_proposed_comment: proposedComment.trim() || null
          });
      if (result.error) throw result.error;
      setNotice(t.success);
      setScoreStudentId("");
      setEditingScoreRequestId(null);
      setScoreReason("");
      setProposedScore("");
      setProposedComment("");
      await refresh();
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : t.error);
    } finally {
      setBusy(false);
    }
  }

  if (!assessment.published) return null;

  return (
    <section className="panel stack">
      {error && <p className="notice error" role="alert">{error}</p>}
      {notice && <p className="notice" role="status">{notice}</p>}

      {!assessment.results_published ? (
        <>
          <div>
            <h4>{t.title}</h4>
            <p className="muted small-text">{t.intro}</p>
            {assessment.submissions_paused && <p className="notice small-text" role="status">{t.inReview}</p>}
            {!requests.some((request) => request.status === "pending" || request.status === "changes_requested") && (
              <button
                className="btn small"
                type="button"
                disabled={busy || loadingSnapshot}
                onClick={() => void loadSnapshot()}
              >
                {loadingSnapshot ? t.loading : t.report}
              </button>
            )}
            {requests.some((request) => request.status === "pending") && <p className="notice small-text">{t.inReview}</p>}
          </div>

          {showContentForm && (
            <form className="panel form" onSubmit={submitContentCorrection}>
              <h4>{t.content}</h4>
              <label>{t.titleField}<input value={title} maxLength={200} onChange={(event) => setTitle(event.target.value)} required /></label>
              <label>{t.description}<textarea rows={3} value={description} onChange={(event) => setDescription(event.target.value)} /></label>
              <div className="grid-2">
                <label>Type
                  <select value={kind} onChange={(event) => setKind(event.target.value as typeof kind)}>
                    <option value="quiz">Quiz</option>
                    <option value="devoir">Devoir</option>
                    <option value="examen">Examen</option>
                  </select>
                </label>
                <label>{t.max}<input inputMode="decimal" value={maxScore} onChange={(event) => setMaxScore(event.target.value)} required /></label>
              </div>
              <label>{t.due}<input type="date" value={dueDate} onChange={(event) => setDueDate(event.target.value)} /></label>
              <div className="row wrap">
                <label className="check"><input type="checkbox" checked={allowMultipleChoice} onChange={(event) => setAllowMultipleChoice(event.target.checked)} />{t.choice}</label>
                <label className="check"><input type="checkbox" checked={allowWritten} onChange={(event) => setAllowWritten(event.target.checked)} />{t.written}</label>
              </div>

              {questions.map((question, index) => (
                <fieldset key={index}>
                  <legend>{t.question} {index + 1}</legend>
                  <label>Énoncé<textarea rows={3} value={question.prompt} onChange={(event) => updateQuestion(index, { prompt: event.target.value })} required /></label>
                  <div className="grid-2">
                    <label>Type
                      <select value={question.question_type} onChange={(event) => updateQuestion(index, { question_type: event.target.value as EditableQuestion["question_type"] })}>
                        <option value="written">{t.written}</option>
                        <option value="multiple_choice">{t.choice}</option>
                      </select>
                    </label>
                    <label>{t.points}<input inputMode="decimal" value={question.points} onChange={(event) => updateQuestion(index, { points: event.target.value })} required /></label>
                  </div>
                  {question.question_type === "multiple_choice" ? (
                    <div className="stack tight">
                      <strong>{t.correct}</strong>
                      {question.options.map((option, optionIndex) => (
                        <div className="row wrap" key={optionIndex}>
                          <input
                            aria-label={t.choice + " " + (optionIndex + 1)}
                            value={option}
                            onChange={(event) => updateQuestion(index, { options: question.options.map((item, i) => i === optionIndex ? event.target.value : item) })}
                          />
                          <label className="check">
                            <input
                              type="checkbox"
                              checked={question.correct_option_indexes.includes(optionIndex)}
                              onChange={(event) => updateQuestion(index, {
                                correct_option_indexes: event.target.checked
                                  ? [...question.correct_option_indexes, optionIndex]
                                  : question.correct_option_indexes.filter((i) => i !== optionIndex)
                              })}
                            />
                            {t.correct}
                          </label>
                          <button
                            className="btn small"
                            type="button"
                            onClick={() => updateQuestion(index, {
                              options: question.options.filter((_, i) => i !== optionIndex),
                              correct_option_indexes: question.correct_option_indexes
                                .filter((i) => i !== optionIndex)
                                .map((i) => i > optionIndex ? i - 1 : i)
                            })}
                          >
                            {t.remove}
                          </button>
                        </div>
                      ))}
                      <button className="btn small" type="button" onClick={() => updateQuestion(index, { options: [...question.options, ""] })}>{t.addOption}</button>
                    </div>
                  ) : (
                    <label>{t.expected}<textarea rows={2} value={question.expected_text} onChange={(event) => updateQuestion(index, { expected_text: event.target.value })} /></label>
                  )}
                  <label>{t.explanation}<textarea rows={2} value={question.explanation} onChange={(event) => updateQuestion(index, { explanation: event.target.value })} /></label>
                  <button className="btn small danger" type="button" onClick={() => setQuestions((current) => current.filter((_, i) => i !== index))}>{t.remove} {t.question.toLowerCase()}</button>
                </fieldset>
              ))}
              <button
                className="btn small"
                type="button"
                onClick={() => setQuestions((current) => [...current, {
                  prompt: "",
                  question_type: allowWritten ? "written" : "multiple_choice",
                  points: "1",
                  options: ["", ""],
                  correct_option_indexes: [],
                  expected_text: "",
                  explanation: ""
                }])}
              >
                {t.addQuestion}
              </button>

              <label>{t.reason}<textarea rows={3} maxLength={1000} value={reason} onChange={(event) => setReason(event.target.value)} required minLength={3} /></label>
              <label>{t.summary}<textarea rows={2} maxLength={2000} value={changeSummary} onChange={(event) => setChangeSummary(event.target.value)} required minLength={3} /></label>
              <label className="check"><input type="checkbox" checked={pauseSubmissions} onChange={(event) => setPauseSubmissions(event.target.checked)} />{t.pause}</label>
              <div className="row wrap">
                <button className="btn primary" type="submit" disabled={busy}>{busy ? t.loading : t.send}</button>
                <button className="btn" type="button" disabled={busy} onClick={() => setShowContentForm(false)}>{t.cancel}</button>
              </div>
            </form>
          )}
          <div>
            <strong>{t.requests}</strong>
            {requests.length === 0 && <p className="muted small-text">{t.none}</p>}
            {requests.map((request) => (
              <article className="panel" key={request.id}>
                <div className="row between">
                  <strong>{statusLabel(request.status, t)}</strong>
                  <span className="muted small-text">V{request.base_version_number}</span>
                </div>
                <p className="small-text">{request.change_summary}</p>
                {request.reviewer_note && <p className="muted small-text">{request.reviewer_note}</p>}
                {request.status === "changes_requested" && (
                  <button className="btn small" type="button" onClick={() => {
                    const proposed = request.proposed_content;
                    setTitle(proposed.title);
                    setDescription(proposed.description ?? "");
                    setKind(proposed.kind);
                    setMaxScore(String(proposed.max_score));
                    setDueDate(proposed.due_date ?? "");
                    setAllowMultipleChoice(proposed.allow_multiple_choice);
                    setAllowWritten(proposed.allow_written);
                    setQuestions((proposed.questions ?? []).map((question) => ({
                      prompt: question.prompt,
                      question_type: question.question_type,
                      points: String(question.points),
                      options: question.options ?? [],
                      correct_option_indexes: question.correct_option_indexes ?? [],
                      expected_text: question.expected_text ?? "",
                      explanation: question.explanation ?? ""
                    })));
                    setReason(request.reason);
                    setChangeSummary(request.change_summary);
                    setPauseSubmissions(request.pause_submissions);
                    setEditingRequestId(request.id);
                    setShowContentForm(true);
                  }}>{t.resume}</button>
                )}
              </article>
            ))}
          </div>
        </>
      ) : (
        <>
          <div>
            <h4>{t.scoreTitle}</h4>
            <p className="muted small-text">{t.scoreIntro}</p>
          </div>
          {results.map((result) => {
            const student = students.find((item) => item.id === result.student_id);
            return (
              <article className="panel" key={result.student_id}>
                <div className="row between">
                  <strong>{student?.name ?? result.student_id}</strong>
                  <span className="tag">{t.currentScore}: {result.score ?? "—"} / {result.max_score}</span>
                </div>
                {scoreStudentId === result.student_id ? (
                  <form className="form" onSubmit={submitScoreCorrection}>
                    <label>{t.reason}<textarea rows={2} maxLength={1000} value={scoreReason} onChange={(event) => setScoreReason(event.target.value)} required minLength={3} /></label>
                    <label>{t.proposedScore}<input inputMode="decimal" value={proposedScore} onChange={(event) => setProposedScore(event.target.value)} required /></label>
                    <label>{t.comment}<textarea rows={2} maxLength={1000} value={proposedComment} onChange={(event) => setProposedComment(event.target.value)} /></label>
                    <div className="row wrap">
                      <button className="btn primary small" type="submit" disabled={busy}>{t.sendScore}</button>
                      <button className="btn small" type="button" onClick={() => setScoreStudentId("")}>{t.cancel}</button>
                    </div>
                  </form>
                ) : (
                  !scoreRequests.some((request) => request.student_id === result.student_id && request.status === "pending") && (
                    <button className="btn small" type="button" onClick={() => {
                      const revision = scoreRequests.find((request) => request.student_id === result.student_id && request.status === "changes_requested");
                      setScoreStudentId(result.student_id);
                      setScoreMaxScore(result.max_score);
                      setEditingScoreRequestId(revision?.id ?? null);
                      setScoreReason(revision?.reason ?? "");
                      setProposedScore(revision ? String(revision.proposed_score) : result.score === null ? "" : String(result.score));
                      setProposedComment(revision?.proposed_comment ?? result.comment ?? "");
                    }}>
                      {scoreRequests.some((request) => request.student_id === result.student_id && request.status === "changes_requested") ? t.resume : t.scoreRequest}
                    </button>
                  )
                )}
                {scoreRequests.some((request) => request.student_id === result.student_id && request.status === "pending") && <p className="muted small-text">{t.inReview}</p>}
              </article>
            );
          })}
          <div>
            <strong>{t.scoreRequests}</strong>
            {scoreRequests.length === 0 && <p className="muted small-text">{t.none}</p>}
            {scoreRequests.map((request) => (
              <article className="panel" key={request.id}>
                <div className="row between">
                  <strong>{[request.student_first_name, request.student_last_name].filter(Boolean).join(" ") || request.student_id}</strong>
                  <span className="tag">{statusLabel(request.status, t)}</span>
                </div>
                <p className="small-text">{request.base_score ?? "—"} → {request.proposed_score}</p>
                <p className="muted small-text">{request.reason}</p>
                {request.reviewer_note && <p className="muted small-text">{request.reviewer_note}</p>}
              </article>
            ))}
          </div>
        </>
      )}
    </section>
  );
}
