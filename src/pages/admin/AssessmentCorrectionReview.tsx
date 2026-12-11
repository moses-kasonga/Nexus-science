import { useCallback, useEffect, useState } from "react";
import { supabase } from "../../lib/supabase";

type ProposedQuestion = {
  prompt: string;
  question_type: "multiple_choice" | "written";
  points: number;
  options?: string[];
  correct_option_indexes?: number[];
  expected_text?: string | null;
  explanation?: string | null;
};

type ProposedContent = {
  title: string;
  description: string | null;
  kind: string;
  max_score: number;
  due_date: string | null;
  allow_multiple_choice?: boolean;
  allow_written?: boolean;
  questions: ProposedQuestion[];
};

type ContentRequest = {
  id: string;
  assessment_id: string;
  assessment_title: string;
  requester_first_name: string | null;
  requester_last_name: string | null;
  base_version_number: number;
  reason: string;
  change_summary: string;
  base_content: ProposedContent;
  proposed_content: ProposedContent;
  pause_submissions: boolean;
  submissions_paused: boolean;
  status: string;
  reviewer_note: string | null;
  created_at: string;
};

type ScoreRequest = {
  id: string;
  assessment_id: string;
  assessment_title: string;
  student_first_name: string | null;
  student_last_name: string | null;
  requester_first_name: string | null;
  requester_last_name: string | null;
  base_score: number | null;
  proposed_score: number;
  reason: string;
  status: string;
  reviewer_note: string | null;
  created_at: string;
};

function VersionPreview({ heading, version, number }: { heading: string; version: ProposedContent; number: number }) {
  return (
    <div className="panel stack tight">
      <strong>{heading} · V{number}: {version.title}</strong>
      <p className="small-text">{version.kind} · Barème : {version.max_score} · Échéance : {version.due_date ?? "Aucune"}</p>
      {version.description && <p className="muted small-text">{version.description}</p>}
      {(version.questions ?? []).map((question, index) => (
        <div className="panel tight" key={index}>
          <p><strong>{index + 1}. {question.prompt}</strong></p>
          <p className="muted small-text">{question.points} pt · {question.question_type === "written" ? "Réponse écrite" : "Choix multiples"}</p>
          {question.question_type === "multiple_choice" && (
            <ul className="small-text">
              {(question.options ?? []).map((option, optionIndex) => (
                <li key={optionIndex}>
                  {option}
                  {question.correct_option_indexes?.includes(optionIndex) ? " · Bonne réponse" : ""}
                </li>
              ))}
            </ul>
          )}
          {question.question_type === "written" && question.expected_text && (
            <p className="small-text"><strong>Réponse attendue :</strong> {question.expected_text}</p>
          )}
          {question.explanation && <p className="muted small-text"><strong>Explication :</strong> {question.explanation}</p>}
        </div>
      ))}
    </div>
  );
}

const label: Record<string, string> = {
  pending: "En attente",
  changes_requested: "Modifications demandées",
  approved: "Approuvée",
  rejected: "Refusée"
};

export default function AssessmentCorrectionReview() {
  const [contentRequests, setContentRequests] = useState<ContentRequest[]>([]);
  const [scoreRequests, setScoreRequests] = useState<ScoreRequest[]>([]);
  const [notes, setNotes] = useState<Record<string, string>>({});
  const [busyKey, setBusyKey] = useState<string | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState("");
  const [notice, setNotice] = useState("");

  const load = useCallback(async () => {
    setLoading(true);
    setError("");
    try {
      const [content, scores] = await Promise.all([
        supabase.rpc("get_assessment_correction_requests", { p_assessment_id: null }),
        supabase.rpc("get_assessment_score_correction_requests", { p_assessment_id: null })
      ]);
      if (content.error) throw content.error;
      if (scores.error) throw scores.error;
      setContentRequests((content.data ?? []) as ContentRequest[]);
      setScoreRequests((scores.data ?? []) as ScoreRequest[]);
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : "Impossible de charger les demandes de correction.");
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => {
    void load();
  }, [load]);

  async function decide(kind: "content" | "score", requestId: string, decision: "approved" | "rejected" | "changes_requested") {
    const note = (notes[requestId] ?? "").trim();
    if (decision !== "approved" && note.length < 3) {
      setError("Ajoutez un commentaire administratif d’au moins 3 caractères pour cette décision.");
      return;
    }

    setBusyKey(requestId);
    setError("");
    setNotice("");
    try {
      const rpc = kind === "content"
        ? await supabase.rpc("review_assessment_correction", {
            p_request_id: requestId,
            p_decision: decision,
            p_admin_note: note || null
          })
        : await supabase.rpc("review_assessment_score_correction", {
            p_request_id: requestId,
            p_decision: decision,
            p_admin_note: note || null
          });

      if (rpc.error) throw rpc.error;
      setNotice(decision === "approved"
        ? "Décision enregistrée. La correction a été appliquée et les notifications ont été créées."
        : "Décision administrative enregistrée.");
      await load();
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : "La décision n’a pas pu être enregistrée.");
    } finally {
      setBusyKey(null);
    }
  }

  const contentOpen = contentRequests.filter((request) =>
    request.status === "pending" || request.status === "changes_requested"
  );
  const scoreOpen = scoreRequests.filter((request) =>
    request.status === "pending" || request.status === "changes_requested"
  );

  return (
    <section className="stack">
      <div className="row between">
        <div>
          <h3>Validation des corrections d’évaluation</h3>
          <p className="muted small-text">Toute correction d’un sujet publié ou d’une note publiée attend une décision administrative.</p>
        </div>
        <button className="btn small" type="button" disabled={loading} onClick={() => void load()}>Actualiser</button>
      </div>

      {error && <p className="notice error" role="alert">{error}</p>}
      {notice && <p className="notice" role="status">{notice}</p>}
      {loading && <p className="muted" role="status">Chargement…</p>}

      <div className="panel stack">
        <h4>Corrections du contenu des évaluations ({contentOpen.length})</h4>
        {contentOpen.length === 0 && !loading && <p className="muted small-text">Aucune demande en attente.</p>}
        {contentOpen.map((request) => {
          const proposed = request.proposed_content;
          const requester = [request.requester_first_name, request.requester_last_name].filter(Boolean).join(" ");
          return (
            <article className="panel stack tight" key={request.id}>
              <div className="row between">
                <strong>{request.assessment_title}</strong>
                <span className="tag">{label[request.status] ?? request.status}</span>
              </div>
              <p className="muted small-text">
                {requester || "Enseignant"} · Version de base {request.base_version_number}
                {request.submissions_paused ? " · Soumissions suspendues" : ""}
              </p>
              <p><strong>Motif :</strong> {request.reason}</p>
              <p><strong>Résumé :</strong> {request.change_summary}</p>
              <div className="grid-2">
                <VersionPreview
                  heading="Version publiée"
                  version={request.base_content}
                  number={request.base_version_number}
                />
                <VersionPreview
                  heading="Version proposée"
                  version={proposed}
                  number={request.base_version_number + 1}
                />
              </div>
              {request.reviewer_note && <p className="muted small-text">Dernière note : {request.reviewer_note}</p>}
              <label>Commentaire administratif
                <textarea
                  rows={2}
                  maxLength={2000}
                  value={notes[request.id] ?? ""}
                  onChange={(event) => setNotes((current) => ({ ...current, [request.id]: event.target.value }))}
                />
              </label>
              <div className="row wrap">
                <button className="btn primary small" type="button" disabled={busyKey === request.id} onClick={() => void decide("content", request.id, "approved")}>Approuver et publier V{request.base_version_number + 1}</button>
                <button className="btn small" type="button" disabled={busyKey === request.id} onClick={() => void decide("content", request.id, "changes_requested")}>Demander des modifications</button>
                <button className="btn danger small" type="button" disabled={busyKey === request.id} onClick={() => void decide("content", request.id, "rejected")}>Refuser</button>
              </div>
            </article>
          );
        })}
      </div>

      <div className="panel stack">
        <h4>Révisions des notes publiées ({scoreOpen.length})</h4>
        {scoreOpen.length === 0 && !loading && <p className="muted small-text">Aucune demande en attente.</p>}
        {scoreOpen.map((request) => {
          const student = [request.student_first_name, request.student_last_name].filter(Boolean).join(" ");
          const requester = [request.requester_first_name, request.requester_last_name].filter(Boolean).join(" ");
          return (
            <article className="panel stack tight" key={request.id}>
              <div className="row between">
                <strong>{request.assessment_title}</strong>
                <span className="tag">{label[request.status] ?? request.status}</span>
              </div>
              <p className="small-text">Élève : {student || "Compte étudiant"} · Demande : {requester || "Enseignant"}</p>
              <p><strong>Note :</strong> {request.base_score ?? "—"} → {request.proposed_score}</p>
              <p><strong>Motif :</strong> {request.reason}</p>
              {request.reviewer_note && <p className="muted small-text">Dernière note : {request.reviewer_note}</p>}
              <label>Commentaire administratif
                <textarea
                  rows={2}
                  maxLength={2000}
                  value={notes[request.id] ?? ""}
                  onChange={(event) => setNotes((current) => ({ ...current, [request.id]: event.target.value }))}
                />
              </label>
              <div className="row wrap">
                <button className="btn primary small" type="button" disabled={busyKey === request.id} onClick={() => void decide("score", request.id, "approved")}>Approuver la nouvelle note</button>
                <button className="btn small" type="button" disabled={busyKey === request.id} onClick={() => void decide("score", request.id, "changes_requested")}>Demander des précisions</button>
                <button className="btn danger small" type="button" disabled={busyKey === request.id} onClick={() => void decide("score", request.id, "rejected")}>Refuser</button>
              </div>
            </article>
          );
        })}
      </div>
    </section>
  );
}
