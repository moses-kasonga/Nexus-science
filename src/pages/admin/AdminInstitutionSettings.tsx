import { useCallback, useEffect, useState, type FormEvent } from "react";
import { supabase } from "../../lib/supabase";
import { dateLocale, useLanguage, useT } from "../../lib/i18n";

type TimezoneHistoryRow = {
  id: number;
  old_timezone_name: string | null;
  new_timezone_name: string;
  changed_at: string;
  reason: string;
  source: "bootstrap" | "admin_rpc";
};

const timezoneOptions = [
  "Africa/Luanda",
  "Africa/Maputo",
  "Africa/Johannesburg",
  "Africa/Lagos",
  "Africa/Nairobi",
  "Europe/Lisbon",
  "Europe/London",
  "UTC",
];

export default function AdminInstitutionSettings() {
  const language = useLanguage();
  const locale = dateLocale[language];
  const t = useT({
    fr: {
      eyebrow: "Configuration institutionnelle",
      title: "Paramètres de l’institution",
      intro: "Le fuseau horaire détermine l’heure de fermeture des évaluations à partir de leur date civile.",
      timezone: "Fuseau horaire institutionnel",
      current: "Fuseau actuellement appliqué",
      reason: "Motif du changement",
      reasonPlaceholder: "Expliquez pourquoi ce fuseau doit être modifié…",
      save: "Enregistrer le fuseau horaire",
      loading: "Chargement des paramètres…",
      history: "Historique des changements",
      noHistory: "Aucun changement enregistré.",
      initial: "Configuration initiale",
      adminChange: "Modification administrateur",
      from: "Ancien fuseau",
      to: "Nouveau fuseau",
      date: "Date",
      source: "Origine",
      reasonLabel: "Motif",
      saved: "Le fuseau horaire institutionnel a été mis à jour.",
      reasonRequired: "Veuillez saisir un motif d’au moins 3 caractères.",
      error: "Impossible de charger ou d’enregistrer les paramètres.",
      note: "Les dates limites déjà enregistrées ne sont pas réécrites. Seule leur interprétation horaire change avec le fuseau institutionnel.",
    },
    en: {
      eyebrow: "Institution configuration",
      title: "Institution settings",
      intro: "The timezone determines the closing time of assessments from their civil due date.",
      timezone: "Institution timezone",
      current: "Currently applied timezone",
      reason: "Reason for the change",
      reasonPlaceholder: "Explain why this timezone should be changed…",
      save: "Save timezone",
      loading: "Loading settings…",
      history: "Change history",
      noHistory: "No changes recorded.",
      initial: "Initial configuration",
      adminChange: "Administrator change",
      from: "Previous timezone",
      to: "New timezone",
      date: "Date",
      source: "Source",
      reasonLabel: "Reason",
      saved: "The institution timezone has been updated.",
      reasonRequired: "Enter a reason of at least 3 characters.",
      error: "Unable to load or save the settings.",
      note: "Existing due dates are not rewritten. Only their time interpretation follows the institution timezone.",
    },
    pt: {
      eyebrow: "Configuração institucional",
      title: "Definições da instituição",
      intro: "O fuso horário determina a hora de encerramento das avaliações a partir da sua data civil.",
      timezone: "Fuso horário institucional",
      current: "Fuso horário atualmente aplicado",
      reason: "Motivo da alteração",
      reasonPlaceholder: "Explique por que motivo este fuso horário deve ser alterado…",
      save: "Guardar fuso horário",
      loading: "A carregar definições…",
      history: "Histórico de alterações",
      noHistory: "Não existem alterações registadas.",
      initial: "Configuração inicial",
      adminChange: "Alteração do administrador",
      from: "Fuso anterior",
      to: "Novo fuso",
      date: "Data",
      source: "Origem",
      reasonLabel: "Motivo",
      saved: "O fuso horário institucional foi atualizado.",
      reasonRequired: "Introduza um motivo com pelo menos 3 caracteres.",
      error: "Não foi possível carregar ou guardar as definições.",
      note: "As datas limite existentes não são reescritas. Apenas a sua interpretação horária segue o fuso institucional.",
    },
    es: {
      eyebrow: "Configuración institucional",
      title: "Ajustes de la institución",
      intro: "La zona horaria determina la hora de cierre de las evaluaciones a partir de su fecha civil.",
      timezone: "Zona horaria institucional",
      current: "Zona horaria aplicada actualmente",
      reason: "Motivo del cambio",
      reasonPlaceholder: "Explica por qué debe cambiarse esta zona horaria…",
      save: "Guardar zona horaria",
      loading: "Cargando ajustes…",
      history: "Historial de cambios",
      noHistory: "No hay cambios registrados.",
      initial: "Configuración inicial",
      adminChange: "Cambio del administrador",
      from: "Zona horaria anterior",
      to: "Nueva zona horaria",
      date: "Fecha",
      source: "Origen",
      reasonLabel: "Motivo",
      saved: "Se ha actualizado la zona horaria institucional.",
      reasonRequired: "Introduce un motivo de al menos 3 caracteres.",
      error: "No se pudieron cargar o guardar los ajustes.",
      note: "Las fechas límite existentes no se reescriben. Solo cambia su interpretación horaria según la zona institucional.",
    },
  });

  const [timezone, setTimezone] = useState("Africa/Luanda");
  const [selectedTimezone, setSelectedTimezone] = useState("Africa/Luanda");
  const [reason, setReason] = useState("");
  const [history, setHistory] = useState<TimezoneHistoryRow[]>([]);
  const [loading, setLoading] = useState(true);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState("");
  const [notice, setNotice] = useState("");

  const load = useCallback(async () => {
    setLoading(true);
    setError("");
    try {
      const [timezoneResult, historyResult] = await Promise.all([
        supabase.rpc("get_institution_timezone"),
        supabase.rpc("get_institution_timezone_history", { p_limit: 50 }),
      ]);
      if (timezoneResult.error) throw timezoneResult.error;
      if (historyResult.error) throw historyResult.error;
      const current = String(timezoneResult.data || "Africa/Luanda");
      setTimezone(current);
      setSelectedTimezone(current);
      setHistory((historyResult.data ?? []) as TimezoneHistoryRow[]);
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : t.error);
    } finally {
      setLoading(false);
    }
  }, [t.error]);

  useEffect(() => { void load(); }, [load]);

  async function save(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (reason.trim().length < 3) {
      setError(t.reasonRequired);
      return;
    }
    setSaving(true);
    setError("");
    setNotice("");
    try {
      const { error: saveError } = await supabase.rpc("set_institution_timezone", {
        p_timezone: selectedTimezone,
        p_reason: reason.trim(),
      });
      if (saveError) throw saveError;
      setReason("");
      setNotice(t.saved);
      await load();
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : t.error);
    } finally {
      setSaving(false);
    }
  }

  return (
    <section aria-labelledby="admin-institution-settings-title">
      <div className="admin-page-heading">
        <div>
          <p className="eyebrow">{t.eyebrow}</p>
          <h2 id="admin-institution-settings-title">{t.title}</h2>
        </div>
        <p className="muted">{t.intro}</p>
      </div>

      {loading && <p className="muted" role="status">{t.loading}</p>}
      {error && <p className="notice error" role="alert">{error}</p>}
      {notice && <p className="notice" role="status">{notice}</p>}

      {!loading && (
        <>
          <div className="panel">
            <p className="muted">{t.current}</p>
            <strong>{timezone}</strong>
            <form className="form" onSubmit={(event) => void save(event)}>
              <label>
                {t.timezone}
                <select
                  value={selectedTimezone}
                  onChange={(event) => setSelectedTimezone(event.target.value)}
                  disabled={saving}
                >
                  {timezoneOptions.map((option) => (
                    <option key={option} value={option}>{option}</option>
                  ))}
                  {!timezoneOptions.includes(timezone) && <option value={timezone}>{timezone}</option>}
                </select>
              </label>
              <label>
                {t.reason}
                <textarea
                  value={reason}
                  onChange={(event) => setReason(event.target.value)}
                  rows={3}
                  maxLength={1000}
                  minLength={3}
                  required
                  placeholder={t.reasonPlaceholder}
                  disabled={saving}
                />
              </label>
              <button className="btn primary" type="submit" disabled={saving || selectedTimezone === timezone}>
                {saving ? "…" : t.save}
              </button>
            </form>
          </div>

          <p className="notice">{t.note}</p>

          <section className="panel" aria-labelledby="institution-timezone-history-title">
            <h3 id="institution-timezone-history-title">{t.history}</h3>
            {history.length === 0 ? (
              <p className="muted">{t.noHistory}</p>
            ) : (
              <ul className="stack tight">
                {history.map((entry) => (
                  <li key={entry.id} className="panel">
                    <p className="tag">{entry.source === "bootstrap" ? t.initial : t.adminChange}</p>
                    <p><strong>{t.from} :</strong> {entry.old_timezone_name || "—"}</p>
                    <p><strong>{t.to} :</strong> {entry.new_timezone_name}</p>
                    <p><strong>{t.date} :</strong> {new Date(entry.changed_at).toLocaleString(locale, { dateStyle: "medium", timeStyle: "short" })}</p>
                    <p><strong>{t.reasonLabel} :</strong> {entry.reason}</p>
                  </li>
                ))}
              </ul>
            )}
          </section>
        </>
      )}
    </section>
  );
}
