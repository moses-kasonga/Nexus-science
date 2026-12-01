import { useCallback, useEffect, useState } from "react";
import { supabase } from "../../lib/supabase";
import { useLanguage } from "../../lib/i18n";

type RetentionCase = {
  case_id: string;
  first_name: string | null;
  last_name: string | null;
  email: string | null;
  status: string;
  last_activity_at: string;
  notice_sent_at: string | null;
  delete_after: string | null;
  last_error_code: string | null;
  notice_attempts: number;
  created_at: string;
};

const statusClass: Record<string, string> = {
  notified: "past",
  notification_failed: "error",
  delete_failed: "error",
  blocked: "pending",
  notice_pending: "pending",
  deleting: "pending",
  auth_deleted_pending_anonymization: "pending",
  awaiting_email_confirmation: "pending",
};

export default function AdminRetention() {
  const language = useLanguage();
  const t = {
    fr: {
      eyebrow: "Protection des comptes",
      title: "Préavis de suppression des comptes étudiants",
      intro: "Cette liste recense les comptes étudiants inactifs depuis au moins six jours. Un compte ne peut être supprimé qu'après l'envoi réussi de l'avertissement et l'écoulement complet des 24 heures de préavis.",
      refresh: "Actualiser",
      loading: "Chargement des comptes…",
      empty: "Aucun compte étudiant n'est actuellement dans le processus de préavis.",
      name: "Étudiant",
      email: "Adresse e-mail",
      activity: "Dernière activité",
      notice: "Avertissement envoyé",
      deadline: "Suppression prévue au plus tôt",
      state: "État",
      attempts: "Tentatives d'envoi",
      error: "Détail technique",
      awaiting_email_confirmation: "E-mail non confirmé — procédure suspendue",
      notice_pending: "Avertissement à envoyer",
      notification_failed: "Échec d'envoi — nouvelle tentative prévue",
      notified: "Préavis envoyé — délai de 24 h en cours",
      blocked: "Vérification administrative requise",
      delete_failed: "Suppression échouée — nouvelle tentative prévue",
      deleting: "Suppression en cours",
      auth_deleted_pending_anonymization: "Compte supprimé — anonymisation à terminer",
      smtp_not_configured: "Configuration SMTP manquante",
      app_origin_invalid: "Origine HTTPS de l'application absente ou invalide",
      email_missing: "Adresse e-mail absente",
      smtp_delivery_failed: "Échec de livraison SMTP",
      notification_delivery_failed: "Échec de livraison de la notification",
      staff_assignment_requires_review: "Compte associé à des responsabilités d'équipe",
      role_changed: "Rôle modifié",
      auth_delete_failed: "La suppression Auth a échoué",
      anonymization_failed: "L'anonymisation a échoué",
      retention_processing_failed: "Échec du traitement",
      none: "Aucun détail supplémentaire",
      errorTitle: "Impossible de charger la liste",
      hours: "Heure affichée selon le fuseau Africa/Luanda.",
      reminder: "Une connexion réussie annule le préavis. Les comptes enseignants, administrateurs et les comptes liés à des responsabilités d'enseignement sont exclus ou bloqués pour vérification.",
    },
    en: {
      eyebrow: "Account protection",
      title: "Student account deletion notices",
      intro: "This list shows student accounts inactive for at least six days. An account cannot be deleted until the warning email has been accepted for delivery and the full 24-hour notice period has elapsed.",
      refresh: "Refresh",
      loading: "Loading accounts…",
      empty: "No student accounts are currently in the notice process.",
      name: "Student",
      email: "Email address",
      activity: "Last activity",
      notice: "Warning sent",
      deadline: "Earliest scheduled deletion",
      state: "Status",
      attempts: "Email attempts",
      error: "Technical detail",
      awaiting_email_confirmation: "Email not confirmed — process on hold",
      notice_pending: "Warning awaiting delivery",
      notification_failed: "Delivery failed — retry scheduled",
      notified: "Notice sent — 24-hour period running",
      blocked: "Administrative review required",
      delete_failed: "Deletion failed — retry scheduled",
      deleting: "Deletion in progress",
      auth_deleted_pending_anonymization: "Account deleted — anonymization pending",
      smtp_not_configured: "SMTP configuration missing",
      app_origin_invalid: "Application HTTPS origin missing or invalid",
      email_missing: "Email address missing",
      smtp_delivery_failed: "SMTP delivery failed",
      notification_delivery_failed: "Notification delivery failed",
      staff_assignment_requires_review: "Account has staff-related responsibilities",
      role_changed: "Role changed",
      auth_delete_failed: "Auth deletion failed",
      anonymization_failed: "Anonymization failed",
      retention_processing_failed: "Processing failed",
      none: "No additional detail",
      errorTitle: "Unable to load the list",
      hours: "Times are displayed in the Africa/Luanda time zone.",
      reminder: "A successful sign-in cancels the notice. Teacher and administrator accounts, and accounts with teaching responsibilities, are excluded or blocked for review.",
    },
    pt: {
      eyebrow: "Proteção de contas",
      title: "Avisos de eliminação de contas de estudantes",
      intro: "Esta lista apresenta contas de estudantes inativas há pelo menos seis dias. Uma conta só pode ser eliminada após o envio bem-sucedido do aviso e o fim do prazo completo de 24 horas.",
      refresh: "Atualizar",
      loading: "A carregar contas…",
      empty: "Não existem contas de estudantes no processo de aviso.",
      name: "Estudante",
      email: "Endereço de e-mail",
      activity: "Última atividade",
      notice: "Aviso enviado",
      deadline: "Eliminação prevista a partir de",
      state: "Estado",
      attempts: "Tentativas de envio",
      error: "Detalhe técnico",
      awaiting_email_confirmation: "E-mail não confirmado — processo suspenso",
      notice_pending: "Aviso por enviar",
      notification_failed: "Falha no envio — nova tentativa prevista",
      notified: "Aviso enviado — prazo de 24 h em curso",
      blocked: "É necessária uma verificação administrativa",
      delete_failed: "Falha na eliminação — nova tentativa prevista",
      deleting: "Eliminação em curso",
      auth_deleted_pending_anonymization: "Conta eliminada — anonimização pendente",
      smtp_not_configured: "Configuração SMTP em falta",
      app_origin_invalid: "Origem HTTPS da aplicação em falta ou inválida",
      email_missing: "Endereço de e-mail em falta",
      smtp_delivery_failed: "Falha na entrega SMTP",
      notification_delivery_failed: "Falha na entrega da notificação",
      staff_assignment_requires_review: "A conta tem responsabilidades de equipa",
      role_changed: "Função alterada",
      auth_delete_failed: "Falha na eliminação Auth",
      anonymization_failed: "Falha na anonimização",
      retention_processing_failed: "Falha no processamento",
      none: "Sem detalhes adicionais",
      errorTitle: "Não foi possível carregar a lista",
      hours: "As horas são apresentadas no fuso horário Africa/Luanda.",
      reminder: "Um início de sessão bem-sucedido cancela o aviso. As contas de professores e administradores, bem como as contas com responsabilidades de ensino, são excluídas ou bloqueadas para verificação.",
    },
    es: {
      eyebrow: "Protección de cuentas",
      title: "Avisos de eliminación de cuentas de estudiantes",
      intro: "Esta lista muestra las cuentas de estudiantes inactivas durante al menos seis días. Una cuenta solo puede eliminarse después de que el aviso se haya enviado correctamente y haya transcurrido el plazo completo de 24 horas.",
      refresh: "Actualizar",
      loading: "Cargando cuentas…",
      empty: "No hay cuentas de estudiantes en el proceso de aviso.",
      name: "Estudiante",
      email: "Correo electrónico",
      activity: "Última actividad",
      notice: "Aviso enviado",
      deadline: "Eliminación prevista a partir de",
      state: "Estado",
      attempts: "Intentos de envío",
      error: "Detalle técnico",
      awaiting_email_confirmation: "Correo no confirmado — proceso suspendido",
      notice_pending: "Aviso pendiente de envío",
      notification_failed: "Error de envío — nuevo intento programado",
      notified: "Aviso enviado — plazo de 24 h en curso",
      blocked: "Se requiere revisión administrativa",
      delete_failed: "Error de eliminación — nuevo intento programado",
      deleting: "Eliminación en curso",
      auth_deleted_pending_anonymization: "Cuenta eliminada — anonimización pendiente",
      smtp_not_configured: "Falta la configuración SMTP",
      app_origin_invalid: "Origen HTTPS de la aplicación ausente o no válido",
      email_missing: "Falta la dirección de correo",
      smtp_delivery_failed: "Error de entrega SMTP",
      notification_delivery_failed: "Error de entrega de la notificación",
      staff_assignment_requires_review: "La cuenta tiene responsabilidades de equipo",
      role_changed: "Rol modificado",
      auth_delete_failed: "Error al eliminar Auth",
      anonymization_failed: "Error de anonimización",
      retention_processing_failed: "Error de procesamiento",
      none: "Sin detalles adicionales",
      errorTitle: "No se pudo cargar la lista",
      hours: "Las horas se muestran en la zona horaria Africa/Luanda.",
      reminder: "Un inicio de sesión correcto cancela el aviso. Las cuentas de profesores y administradores, así como las cuentas con responsabilidades docentes, se excluyen o se bloquean para su revisión.",
    },
  }[language];

  const [rows, setRows] = useState<RetentionCase[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState("");

  const load = useCallback(async () => {
    setLoading(true);
    setError("");
    const { data, error: invokeError } = await supabase.functions.invoke("admin-student-retention-list", { body: {} });
    if (invokeError) {
      setError(invokeError.message);
      setRows([]);
    } else {
      const cases = (data as { cases?: RetentionCase[] } | null)?.cases ?? [];
      setRows(cases);
    }
    setLoading(false);
  }, []);

  useEffect(() => { void load(); }, [load]);

  const locale = language === "en" ? "en-GB" : language === "pt" ? "pt-PT" : language === "es" ? "es-ES" : "fr-FR";
  const formatDate = (value: string | null) => value
    ? new Intl.DateTimeFormat(locale, { dateStyle: "medium", timeStyle: "short", timeZone: "Africa/Luanda" }).format(new Date(value))
    : "—";

  return (
    <section aria-labelledby="retention-title">
      <div className="admin-page-heading">
        <div>
          <p className="eyebrow">{t.eyebrow}</p>
          <h2 id="retention-title">{t.title}</h2>
        </div>
        <button className="btn small" type="button" onClick={() => void load()} disabled={loading}>{t.refresh}</button>
      </div>
      <p className="muted">{t.intro}</p>
      <p className="muted small-text">{t.hours}</p>
      <div className="admin-note"><p>{t.reminder}</p></div>

      {error && <p className="notice error" role="alert">{t.errorTitle}: {error}</p>}
      {loading && <p className="muted" role="status">{t.loading}</p>}
      {!loading && !error && rows.length === 0 && <p className="notice">{t.empty}</p>}

      <div className="stack">
        {rows.map((row) => {
          const name = [row.first_name, row.last_name].filter(Boolean).join(" ").trim() || "—";
          const statusText = t[row.status as keyof typeof t] ?? row.status;
          const errorText = row.last_error_code
            ? t[row.last_error_code as keyof typeof t] ?? row.last_error_code
            : t.none;
          return (
            <article className="panel stack tight" key={row.case_id}>
              <div className="row between">
                <div>
                  <strong>{name}</strong>
                  <p className="muted small-text">{row.email ? <a href={`mailto:${row.email}`}>{row.email}</a> : "—"}</p>
                </div>
                <span className={`pill ${statusClass[row.status] ?? ""}`}>{statusText}</span>
              </div>
              <div className="admin-stats">
                <div><small>{t.activity}</small><strong>{formatDate(row.last_activity_at)}</strong></div>
                <div><small>{t.notice}</small><strong>{formatDate(row.notice_sent_at)}</strong></div>
                <div><small>{t.deadline}</small><strong>{formatDate(row.delete_after)}</strong></div>
              </div>
              <div className="row between small-text">
                <span className="muted">{t.attempts}: {row.notice_attempts}</span>
                {row.last_error_code && <span className="muted">{t.error}: {errorText}</span>}
              </div>
            </article>
          );
        })}
      </div>
    </section>
  );
}
