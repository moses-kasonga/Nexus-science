import { useEffect, useRef, useState } from "react";
import { supabase } from "../lib/supabase";
import type { Language } from "../lib/courses";
import AssessmentCorrectionNotifications from "./AssessmentCorrectionNotifications";

type Item = { id: string; title: string; description: string | null; kind: string; max_score: number; due_date: string | null; results_published: boolean; allow_multiple_choice: boolean; allow_written: boolean; current_version_id: string | null; submissions_paused: boolean };
type Question = { id: string; prompt: string; question_type: "multiple_choice" | "written"; points: number; position: number };
type Option = { id: string; question_id: string; label: string; position: number };
type Review = { question_id: string; prompt: string; question_type: "multiple_choice" | "written"; points: number; options: {id:string;label:string}[]; selected_option_ids: string[]; written_answer: string | null; points_awarded: number | null; teacher_feedback: string | null; correct_option_ids: string[]; expected_text: string | null; explanation: string | null };
type Result = { assessment_id: string; score: number | null; comment: string | null; assessment_version_id: string; max_score: number };
type Attempt = { id: string; assessment_id: string; status: "in_progress" | "submitted"; assessment_version_id: string };

const text: Record<Language, Record<string,string>> = {
  fr: { title:"Évaluations", none:"Aucune évaluation publiée pour l'instant.", due:"À rendre pour le", pending:"Résultat à venir", grade:"Note", comment:"Commentaire de l'enseignant", of:"sur", start:"Commencer", submit:"Soumettre mes réponses", submitted:"Réponses envoyées", already:"Vous avez déjà remis votre copie.", review:"Consulter le corrigé détaillé", hide:"Masquer le corrigé", written:"Votre réponse", choose:"Sélectionnez la ou les bonnes réponses", expected:"Réponse attendue", explanation:"Explication", points:"Points obtenus", kinds:"Choix multiples", writtenKind:"Réponse écrite", confirm:"Après soumission, vous ne pourrez plus modifier vos réponses.", resume:"Reprendre ma tentative", saveDraft:"Enregistrer le brouillon", draftSaved:"Brouillon enregistré.", inProgress:"Tentative en cours", paused:"Les nouvelles tentatives sont suspendues. Vous pouvez continuer la tentative déjà commencée." },
  en: { title:"Assessments", none:"No assessments have been published yet.", due:"Due on", pending:"Result pending", grade:"Grade", comment:"Teacher's comment", of:"out of", start:"Start", submit:"Submit my answers", submitted:"Answers submitted", already:"You have already submitted your work.", review:"View detailed answer key", hide:"Hide answer key", written:"Your answer", choose:"Select the correct answer(s)", expected:"Expected answer", explanation:"Explanation", points:"Points earned", kinds:"Multiple choice", writtenKind:"Written answer", confirm:"You cannot change your answers after submission.", resume:"Resume my attempt", saveDraft:"Save draft", draftSaved:"Draft saved.", inProgress:"In progress", paused:"New attempts are paused. You can continue an attempt you already started." },
  pt: { title:"Avaliações", none:"Ainda não há avaliações publicadas.", due:"Entrega até", pending:"Resultado pendente", grade:"Nota", comment:"Comentário do professor", of:"em", start:"Começar", submit:"Enviar as minhas respostas", submitted:"Respostas enviadas", already:"Já enviou a sua prova.", review:"Consultar correção detalhada", hide:"Ocultar correção", written:"A sua resposta", choose:"Selecione a(s) resposta(s) correta(s)", expected:"Resposta esperada", explanation:"Explicação", points:"Pontos obtidos", kinds:"Escolha múltipla", writtenKind:"Resposta escrita", confirm:"Não poderá alterar as respostas depois de enviar.", resume:"Retomar a minha tentativa", saveDraft:"Guardar rascunho", draftSaved:"Rascunho guardado.", inProgress:"Em andamento", paused:"Novas tentativas suspensas. Pode continuar a tentativa já iniciada." },
  es: { title:"Evaluaciones", none:"Todavía no hay evaluaciones publicadas.", due:"Fecha límite", pending:"Resultado pendiente", grade:"Nota", comment:"Comentario del profesor", of:"sobre", start:"Comenzar", submit:"Enviar mis respuestas", submitted:"Respuestas enviadas", already:"Ya has enviado tu prueba.", review:"Consultar corrección detallada", hide:"Ocultar corrección", written:"Tu respuesta", choose:"Selecciona la(s) respuesta(s) correcta(s)", expected:"Respuesta esperada", explanation:"Explicación", points:"Puntos obtenidos", kinds:"Opción múltiple", writtenKind:"Respuesta escrita", confirm:"No podrás modificar tus respuestas después de enviarlas.", resume:"Reanudar mi intento", saveDraft:"Guardar borrador", draftSaved:"Borrador guardado.", inProgress:"En curso", paused:"Los nuevos intentos están suspendidos. Puedes continuar el intento que ya comenzaste." },
};
const locale: Record<Language,string> = { fr:"fr-FR", en:"en-GB", pt:"pt-PT", es:"es-ES" };

export default function CourseAssessments({ courseId, language }: { courseId: string; language: Language }) {
  const [items,setItems] = useState<Item[] | null>(null);
  const [results,setResults] = useState<Map<string,Result>>(new Map());
  const [attempts,setAttempts] = useState<Map<string,Attempt>>(new Map());
  const [savingDraft,setSavingDraft] = useState(false);
  const draftQueue = useRef<Promise<void>>(Promise.resolve());
  const draftTimer = useRef<number | null>(null);
  const [opened,setOpened] = useState<string | null>(null);
  const [questions,setQuestions] = useState<Question[]>([]);
  const [options,setOptions] = useState<Option[]>([]);
  const [answers,setAnswers] = useState<Record<string,{selected_option_ids:string[];written_answer:string}>>({});
  const [reviews,setReviews] = useState<Record<string,Review[]>>({});
  const [reviewOpen,setReviewOpen] = useState<Set<string>>(new Set());
  const [busy,setBusy] = useState(false);
  const [error,setError] = useState("");
  const [notice,setNotice] = useState("");
  const t = text[language];

  useEffect(() => {
    let active=true;
    (async()=>{
      const list=await supabase.from("assessments").select("id,title,description,kind,max_score,due_date,results_published,allow_multiple_choice,allow_written,current_version_id,submissions_paused").eq("course_id",courseId).eq("published",true).order("created_at");
      if(list.error) throw list.error;
      const ids=(list.data??[]).map((x)=>x.id);
      const [own,tries]=ids.length ? await Promise.all([
        supabase.from("assessment_results").select("assessment_id,score,comment,assessment_version_id").in("assessment_id",ids),
        supabase.from("assessment_attempts").select("id,assessment_id,status,assessment_version_id").in("assessment_id",ids),
      ]) : [{data:[],error:null},{data:[],error:null}];
      if(own.error) throw own.error;
      if(tries.error) throw tries.error;

      const resultRows=(own.data??[]) as Array<Omit<Result,"max_score">>;
      const attemptRows=(tries.data??[]) as Attempt[];
      const versionIds=[...new Set([
        ...(list.data??[]).map((item)=>item.current_version_id),
        ...resultRows.map((result)=>result.assessment_version_id),
        ...attemptRows.map((attempt)=>attempt.assessment_version_id)
      ].filter((id):id is string=>Boolean(id)))];
      const versionRows=versionIds.length
        ? await supabase.from("assessment_versions")
            .select("id,title,description,max_score,due_date,allow_multiple_choice,allow_written")
            .in("id",versionIds)
        : {data:[],error:null};
      if(versionRows.error) throw versionRows.error;

      const versionsById=new Map((versionRows.data??[]).map((version)=>[version.id,version]));
      const attemptsByAssessment=new Map(attemptRows.map((attempt)=>[attempt.assessment_id,attempt]));
      const resultsByAssessment=new Map(resultRows.map((result)=>[result.assessment_id,{
        ...result,
        max_score:versionsById.get(result.assessment_version_id)?.max_score??0
      }]));
      const versionedItems=(list.data??[]).map((item)=>{
        const attempt=attemptsByAssessment.get(item.id);
        const pinnedVersion=attempt
          ? versionsById.get(attempt.assessment_version_id)
          : versionsById.get(item.current_version_id??"");
        return pinnedVersion
          ? {
              ...item,
              title:pinnedVersion.title,
              description:pinnedVersion.description,
              max_score:Number(pinnedVersion.max_score),
              due_date:pinnedVersion.due_date,
              allow_multiple_choice:pinnedVersion.allow_multiple_choice,
              allow_written:pinnedVersion.allow_written
            }
          : item;
      });

      if(active){
        setItems(versionedItems as Item[]);
        setResults(resultsByAssessment as Map<string,Result>);
        setAttempts(attemptsByAssessment);
      }
    })().catch((cause)=>{if(active){setItems([]);setError(cause.message??"Impossible de charger les évaluations.");}});
    return ()=>{active=false;};
  },[courseId]);

  async function openAssessment(item:Item) {
    setBusy(true);setError("");setNotice("");
    try {
      const {data: attemptData,error:attemptError}=await supabase.rpc("start_assessment_attempt",{p_assessment_id:item.id});
      if(attemptError) throw attemptError;
      const started=attemptData as {
        attempt_id:string;
        assessment_version_id:string;
        status:"in_progress"|"submitted";
        responses:Array<{question_id:string;selected_option_ids:string[];written_answer:string|null}>;
      };
      if(!started?.attempt_id||!started.assessment_version_id||started.status!=="in_progress") {
        throw new Error("La tentative n’a pas pu être ouverte.");
      }
      const activeAttempt:Attempt={id:started.attempt_id,assessment_id:item.id,status:started.status,assessment_version_id:started.assessment_version_id};
      setAttempts((old)=>new Map(old).set(item.id,activeAttempt));

      const q=await supabase.from("assessment_questions")
        .select("id,prompt,question_type,points,position")
        .eq("assessment_id",item.id)
        .eq("version_id",started.assessment_version_id)
        .order("position");
      if(q.error) throw q.error;
      const qrows=(q.data??[]) as Question[];
      const o=qrows.length
        ? await supabase.from("assessment_options").select("id,question_id,label,position").in("question_id",qrows.map((row)=>row.id)).order("position")
        : {data:[],error:null};
      if(o.error) throw o.error;

      const savedByQuestion=new Map((started.responses??[]).map((response)=>[response.question_id,response]));
      setQuestions(qrows);
      setOptions((o.data??[]) as Option[]);
      setAnswers(Object.fromEntries(qrows.map((qrow)=> {
        const saved=savedByQuestion.get(qrow.id);
        return [qrow.id,{
          selected_option_ids:saved?.selected_option_ids??[],
          written_answer:saved?.written_answer??""
        }];
      })));
      setOpened(item.id);
    } catch(cause) {
      setError(cause instanceof Error?cause.message:"Impossible d’ouvrir l’évaluation.");
      setOpened(null);
    } finally {
      setBusy(false);
    }
  }

  async function persistDraft(assessmentId:string,snapshot=answers) {
    const attempt=attempts.get(assessmentId);
    if(!attempt||attempt.status!=="in_progress") return;
    const payload=questions.map((q)=>({
      question_id:q.id,
      selected_option_ids:snapshot[q.id]?.selected_option_ids??[],
      written_answer:snapshot[q.id]?.written_answer??""
    }));
    setSavingDraft(true);
    const task=draftQueue.current.then(async()=>{
      const {error:failure}=await supabase.rpc("save_assessment_draft_answers",{
        p_attempt_id:attempt.id,
        p_answers:payload
      });
      if(failure) throw failure;
    });
    draftQueue.current=task.catch(()=>{});
    try {
      await task;
      setNotice(t.draftSaved);
      setError("");
    } catch(cause) {
      setError(cause instanceof Error?cause.message:"Impossible d’enregistrer le brouillon.");
    } finally {
      setSavingDraft(false);
    }
  }

  async function submit(item:Item) {
    if(!window.confirm(t.confirm)) return;
    if(draftTimer.current!==null){window.clearTimeout(draftTimer.current);draftTimer.current=null;}
    setBusy(true);setError("");setNotice("");
    try {
      await draftQueue.current;
      const payload=questions.map((q)=>({question_id:q.id,selected_option_ids:answers[q.id]?.selected_option_ids??[],written_answer:answers[q.id]?.written_answer??""}));
      const {error:failure}=await supabase.rpc("submit_assessment_answers",{p_assessment_id:item.id,p_answers:payload});
      if(failure) throw failure;
      setAttempts((old)=>new Map(old).set(item.id,{...(old.get(item.id) as Attempt),status:"submitted"}));setOpened(null);setNotice(t.submitted);
    } catch(cause) {
      setError(cause instanceof Error?cause.message:"Impossible d’envoyer les réponses.");
    } finally {
      setBusy(false);
    }
  }

  async function toggleReview(item:Item) {
    if(reviewOpen.has(item.id)){setReviewOpen((old)=>{const next=new Set(old);next.delete(item.id);return next;});return;}
    setBusy(true);setError("");
    try {
      const {data,error:failure}=await supabase.rpc("get_my_assessment_review",{p_assessment_id:item.id});
      if(failure) throw failure;
      setReviews((old)=>({...old,[item.id]:(data??[]) as Review[]}));
      setReviewOpen((old)=>new Set(old).add(item.id));
    } catch(cause) {
      setError(cause instanceof Error?cause.message:"Impossible de charger le corrigé.");
    } finally {
      setBusy(false);
    }
  }

  useEffect(() => {
    if (!opened) return;
    const attempt = attempts.get(opened);
    if (!attempt || attempt.status !== "in_progress") return;
    draftTimer.current = window.setTimeout(() => {
      draftTimer.current = null;
      void persistDraft(opened, answers);
    }, 900);
    return () => {
      if(draftTimer.current!==null){window.clearTimeout(draftTimer.current);draftTimer.current=null;}
    };
  }, [answers, opened, attempts]);

  if(items===null) return null;
  return (
    <>
      <h2>{t.title}</h2>
      <AssessmentCorrectionNotifications />
      {error&&<p className="notice error" role="alert">{error}</p>}
      {notice&&<p className="notice" role="status">{notice}</p>}
      {items.length===0&&<p className="notice">{t.none}</p>}
      <ul className="stack tight">
        {items.map((item)=>{
          const result=results.get(item.id);
          const attempt=attempts.get(item.id);
          const submitted=attempt?.status==="submitted";
          const inProgress=attempt?.status==="in_progress";
          return <li key={item.id} className="panel">
            <strong>{item.title}</strong> <span className="tag">{item.kind}</span>
            {item.due_date&&<p className="muted small-text">{t.due} {new Intl.DateTimeFormat(locale[language],{day:"numeric",month:"long",year:"numeric",timeZone:"UTC"}).format(new Date(item.due_date+"T00:00:00Z"))}</p>}
            {item.description&&<p>{item.description}</p>}
            {item.results_published&&result?.score!==null&&result?.score!==undefined
              ? <p><strong>{t.grade}: {result.score} {t.of} {result.max_score}</strong>{result.comment&&<span className="muted small-text"> · {t.comment}: {result.comment}</span>}</p>
              : <p className="muted small-text">{submitted?t.submitted:inProgress?t.inProgress:t.pending}</p>}
            {item.submissions_paused&&!submitted&&!inProgress&&<p className="notice" role="status">{t.paused}</p>}
            {!submitted&&(!item.submissions_paused||inProgress)&&<button className="btn primary small" type="button" disabled={busy} onClick={()=>void openAssessment(item)}>{inProgress?t.resume:t.start}</button>}
            {submitted&&item.results_published&&<button className="btn small" type="button" disabled={busy} onClick={()=>void toggleReview(item)}>{reviewOpen.has(item.id)?t.hide:t.review}</button>}
            {opened===item.id&&!submitted&&<div className="panel form">
              <p className="muted small-text">{item.allow_multiple_choice?t.kinds:""}{item.allow_multiple_choice&&item.allow_written?" · ":""}{item.allow_written?t.writtenKind:""}</p>
              {questions.map((q,index)=>{
                const response=answers[q.id]??{selected_option_ids:[],written_answer:""};
                const qOptions=options.filter((o)=>o.question_id===q.id);
                return <fieldset key={q.id}>
                  <legend>{index+1}. {q.prompt} ({q.points} pt)</legend>
                  {q.question_type==="multiple_choice"?<>
                    <p className="muted small-text">{t.choose}</p>
                    {qOptions.map((option)=><label className="check" key={option.id}>
                      <input type="checkbox" checked={response.selected_option_ids.includes(option.id)} onChange={(event)=>{
                        const next={...answers,[q.id]:{...response,selected_option_ids:event.target.checked?[...response.selected_option_ids,option.id]:response.selected_option_ids.filter((id)=>id!==option.id)}};
                        setAnswers(next);void persistDraft(item.id,next);
                      }}/>
                      {option.label}
                    </label>)}
                  </>:<label>{t.written}<textarea rows={4} maxLength={10000} value={response.written_answer} onChange={(event)=>setAnswers((old)=>({...old,[q.id]:{...response,written_answer:event.target.value}}))} onBlur={()=>void persistDraft(item.id)}/></label>}
                </fieldset>;
              })}
              <div className="row wrap">
                <button className="btn" type="button" disabled={savingDraft||busy} onClick={()=>void persistDraft(item.id)}>{savingDraft?"…":t.saveDraft}</button>
                <button className="btn primary" type="button" disabled={busy||savingDraft||questions.length===0} onClick={()=>void submit(item)}>{busy?"…":t.submit}</button>
                <button className="btn" type="button" onClick={()=>{void persistDraft(item.id);setOpened(null);}}>Annuler</button>
              </div>
            </div>}
            {reviewOpen.has(item.id)&&<div className="panel">
              {(reviews[item.id]??[]).map((review,index)=><article key={review.question_id} className="panel">
                <strong>{index+1}. {review.prompt}</strong>
                <p className="muted small-text">{t.points}: {review.points_awarded??"—"} / {review.points}</p>
                {review.question_type==="multiple_choice"?review.options.map((option)=><p key={option.id}>
                  {review.correct_option_ids.includes(option.id)?"✓ ":""}{review.selected_option_ids?.includes(option.id)?"Votre choix : ":""}{option.label}
                </p>):<>
                  <p><strong>{t.written} :</strong> {review.written_answer||"—"}</p>
                  {review.expected_text&&<p><strong>{t.expected} :</strong> {review.expected_text}</p>}
                </>}
                {review.teacher_feedback&&<p><strong>{t.comment} :</strong> {review.teacher_feedback}</p>}
                {review.explanation&&<p><strong>{t.explanation} :</strong> {review.explanation}</p>}
              </article>)}
            </div>}
          </li>;
        })}
      </ul>
    </>
  );
}
