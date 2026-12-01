import { createClient } from "https://esm.sh/@supabase/supabase-js@2.45.4";
import nodemailer from "npm:nodemailer@10.6.1";

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store" },
  });

const escapeHtml = (value: string) => value.replace(/[&<>"']/g, (char) => ({
  "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;",
}[char] ?? char));

const copy = {
  fr: {
    subject: "Action requise : votre compte NEXUS SCIENCE sera supprimé",
    greeting: (name: string) => `Bonjour ${name},`,
    intro: "Nous n'avons détecté aucune activité récente sur votre compte étudiant NEXUS SCIENCE.",
    deadline: "Date limite pour conserver votre compte",
    instruction: "Connectez-vous à votre espace étudiant avant cette échéance. Une connexion réussie annulera automatiquement la suppression programmée.",
    button: "Conserver mon compte",
    details: "Sans nouvelle connexion avant la date indiquée, votre compte sera supprimé et vos données personnelles seront effacées. Les résultats et statistiques académiques qui doivent être conservés seront anonymisés.",
    footer: "Message automatique de NEXUS SCIENCE. Pour toute question, contactez l'administration depuis la plateforme.",
  },
  en: {
    subject: "Action required: your NEXUS SCIENCE account is scheduled for deletion",
    greeting: (name: string) => `Hello ${name},`,
    intro: "We have not detected recent activity on your NEXUS SCIENCE student account.",
    deadline: "Deadline to keep your account",
    instruction: "Sign in to your student area before this deadline. A successful sign-in automatically cancels the scheduled deletion.",
    button: "Keep my account",
    details: "If you do not sign in before the stated deadline, your account will be deleted and personal data erased. Academic results and statistics that must be retained will be anonymized.",
    footer: "Automated message from NEXUS SCIENCE. For help, contact the administration through the platform.",
  },
  pt: {
    subject: "Ação necessária: a sua conta NEXUS SCIENCE será eliminada",
    greeting: (name: string) => `Olá ${name},`,
    intro: "Não detetámos atividade recente na sua conta de estudante NEXUS SCIENCE.",
    deadline: "Prazo para manter a sua conta",
    instruction: "Inicie sessão na sua área de estudante antes deste prazo. Um início de sessão bem-sucedido cancela automaticamente a eliminação programada.",
    button: "Manter a minha conta",
    details: "Se não iniciar sessão antes da data indicada, a sua conta será eliminada e os dados pessoais apagados. Os resultados e estatísticas académicas que devam ser conservados serão anonimizados.",
    footer: "Mensagem automática da NEXUS SCIENCE. Para obter ajuda, contacte a administração através da plataforma.",
  },
  es: {
    subject: "Acción necesaria: tu cuenta de NEXUS SCIENCE será eliminada",
    greeting: (name: string) => `Hola ${name},`,
    intro: "No hemos detectado actividad reciente en tu cuenta de estudiante de NEXUS SCIENCE.",
    deadline: "Fecha límite para conservar tu cuenta",
    instruction: "Inicia sesión en tu espacio de estudiante antes de esta fecha. Un inicio de sesión correcto cancela automáticamente la eliminación programada.",
    button: "Conservar mi cuenta",
    details: "Si no inicias sesión antes de la fecha indicada, tu cuenta será eliminada y los datos personales borrados. Los resultados y estadísticas académicas que deban conservarse serán anonimizados.",
    footer: "Mensaje automático de NEXUS SCIENCE. Para obtener ayuda, contacta con la administración desde la plataforma.",
  },
} as const;

type Language = keyof typeof copy;

function getLanguage(value: string | null | undefined): Language {
  return value === "en" || value === "pt" || value === "es" ? value : "fr";
}

function toSafeErrorCode(error: unknown): string {
  const value = error instanceof Error ? error.message.toLowerCase() : "";
  if (value.includes("smtp") || value.includes("connect") || value.includes("auth")) return "smtp_delivery_failed";
  return "retention_processing_failed";
}

async function sendNotice(
  transporter: ReturnType<typeof nodemailer.createTransport>,
  task: {
    recipient_email: string;
    first_name: string | null;
    preferred_language: string | null;
    delete_after: string;
  },
  appOrigin: string,
  fromEmail: string,
) {
  const language = getLanguage(task.preferred_language);
  const message = copy[language];
  const name = task.first_name?.trim() || (language === "en" ? "student" : language === "pt" ? "estudante" : language === "es" ? "estudiante" : "étudiant");
  const deadline = new Date(task.delete_after);
  const deadlineText = new Intl.DateTimeFormat(
    language === "fr" ? "fr-FR" : language === "pt" ? "pt-PT" : language === "es" ? "es-ES" : "en-GB",
    { dateStyle: "long", timeStyle: "short", timeZone: "Africa/Luanda" },
  ).format(deadline);
  const loginUrl = new URL("/connexion?retour=%2Fespace-etudiant&nouvelle_session=1", appOrigin).toString();
  const html = `
    <div style="font-family:Arial,sans-serif;line-height:1.65;color:#172b3a;max-width:640px;margin:0 auto">
      <p>${escapeHtml(message.greeting(name))}</p>
      <p>${escapeHtml(message.intro)}</p>
      <div style="margin:24px 0;padding:18px;border:1px solid #dbe4ea;border-radius:12px">
        <p style="margin:0 0 8px;color:#526575;font-size:13px;font-weight:700">${escapeHtml(message.deadline)}</p>
        <strong>${escapeHtml(deadlineText)}</strong>
      </div>
      <p>${escapeHtml(message.instruction)}</p>
      <p style="margin:24px 0">
        <a href="${escapeHtml(loginUrl)}" style="display:inline-block;padding:12px 20px;background:#173b58;color:#fff;text-decoration:none;border-radius:8px;font-weight:700">${escapeHtml(message.button)}</a>
      </p>
      <p>${escapeHtml(message.details)}</p>
      <p style="color:#64748b;font-size:12px">${escapeHtml(message.footer)}</p>
      <p>NEXUS SCIENCE</p>
    </div>`;
  const text = [
    message.greeting(name), "", message.intro, "",
    message.deadline + ": " + deadlineText, "",
    message.instruction, loginUrl, "",
    message.details, "", message.footer, "NEXUS SCIENCE",
  ].join("\n");

  await transporter.sendMail({
    from: { name: "NEXUS SCIENCE | NO REPLY", address: fromEmail },
    to: task.recipient_email,
    subject: message.subject,
    text,
    html,
  });
}

Deno.serve(async (request: Request) => {
  if (request.method !== "POST") return json({ error: "Method not allowed" }, 405);

  const url = Deno.env.get("SUPABASE_URL");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  const suppliedToken = request.headers.get("x-retention-cron-secret") ?? "";
  if (!url || !serviceKey || suppliedToken.length !== 64) {
    return json({ error: "Worker configuration unavailable" }, 503);
  }

  const service = createClient(url, serviceKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  const { data: validToken, error: tokenError } = await service.rpc(
    "verify_student_retention_cron_token",
    { p_token: suppliedToken },
  );
  if (tokenError || validToken !== true) return json({ error: "Unauthorized" }, 401);

  const { data: tasks, error: claimError } = await service.rpc(
    "claim_student_retention_work",
    { p_batch_size: 20 },
  );
  if (claimError) {
    console.error("Retention claim failed", claimError.code ?? "database_error");
    return json({ error: "Unable to claim retention work" }, 500);
  }

  const appOrigin = Deno.env.get("APP_ORIGIN") ?? "";
  const smtpHost = Deno.env.get("SMTP_HOST") ?? "smtp.gmail.com";
  const smtpPort = Number(Deno.env.get("SMTP_PORT") ?? "465");
  const smtpUser = Deno.env.get("SMTP_USER") ?? "";
  const smtpPass = Deno.env.get("SMTP_PASS") ?? "";
  const fromEmail = Deno.env.get("FEEDBACK_FROM_EMAIL") ?? smtpUser;
  let transporter: ReturnType<typeof nodemailer.createTransport> | null = null;

  const originIsValid = (() => {
    try {
      const parsed = new URL(appOrigin);
      return parsed.protocol === "https:" && parsed.origin === appOrigin;
    } catch {
      return false;
    }
  })();

  const smtpIsValid = Boolean(
    smtpHost && smtpUser && smtpPass && fromEmail &&
    fromEmail.toLowerCase() === smtpUser.toLowerCase() &&
    [465, 587].includes(smtpPort)
  );

  let notified = 0;
  let deleted = 0;
  let anonymized = 0;
  let failed = 0;

  for (const task of (tasks ?? []) as Array<{
    case_id: string;
    action: "notify" | "delete" | "finalize";
    user_id: string;
    recipient_email: string | null;
    first_name: string | null;
    preferred_language: string | null;
    last_activity_at: string;
    delete_after: string | null;
  }>) {
    if (task.action === "notify") {
      if (!task.recipient_email || !originIsValid || !smtpIsValid) {
        await service.rpc("mark_student_retention_notice_failed", {
          p_case_id: task.case_id,
          p_error_code: !task.recipient_email ? "email_missing" : !originIsValid ? "app_origin_invalid" : "smtp_not_configured",
        });
        failed += 1;
        continue;
      }

      try {
        if (!transporter) {
          transporter = nodemailer.createTransport({
            host: smtpHost,
            port: smtpPort,
            secure: smtpPort === 465,
            auth: { user: smtpUser, pass: smtpPass },
            connectionTimeout: 15000,
            greetingTimeout: 15000,
            socketTimeout: 20000,
          });
        }
        const lastActivityMs = new Date(task.last_activity_at).getTime();
        const provisionalDeadline = new Date(Math.max(
          Date.now() + 24 * 60 * 60 * 1000 + 10 * 60 * 1000,
          lastActivityMs + 7 * 24 * 60 * 60 * 1000,
        )).toISOString();
        await sendNotice(transporter, {
          recipient_email: task.recipient_email,
          first_name: task.first_name,
          preferred_language: task.preferred_language,
          // The stored deadline is finalized only after SMTP accepts the email.
          // This conservative preview is never earlier than the actual deadline.
          delete_after: task.delete_after ?? provisionalDeadline,
        }, appOrigin, fromEmail);

        const { data: marked, error: markError } = await service.rpc(
          "mark_student_retention_notice_sent",
          { p_case_id: task.case_id },
        );
        if (markError || marked !== true) {
          // A fresh sign-in may have cancelled the warning while SMTP was sending.
          failed += 1;
          continue;
        }
        notified += 1;
      } catch (error) {
        console.error("Retention notice delivery failed", error instanceof Error ? error.name : "unknown");
        await service.rpc("mark_student_retention_notice_failed", {
          p_case_id: task.case_id,
          p_error_code: toSafeErrorCode(error),
        });
        failed += 1;
      }
      continue;
    }

    if (task.action === "delete") {
      const { data: deletionAuthorized, error: authorizationError } = await service.rpc(
        "authorize_student_account_deletion",
        { p_case_id: task.case_id },
      );
      if (authorizationError || deletionAuthorized !== true) {
        // A newer sign-in, role change, or staff assignment stopped deletion.
        failed += authorizationError ? 1 : 0;
        continue;
      }
      const { data: prepared, error: prepareError } = await service.rpc(
        "prepare_student_account_anonymization",
        { p_case_id: task.case_id },
      );
      if (prepareError || prepared !== true) {
        if (prepareError) {
          console.error("Retention anonymization preparation failed", prepareError.code ?? "database_error");
          await service.rpc("mark_student_retention_delete_failed", {
            p_case_id: task.case_id, p_error_code: "anonymization_failed",
          });
          failed += 1;
        }
        // A role/activity/staff safeguard may have moved the case to a terminal
        // or blocked state. Never delete Auth without successful preparation.
        continue;
      }

      const { data: userData, error: userError } = await service.auth.admin.getUserById(task.user_id);
      if (userError || !userData.user) {
        const { error: finalizeError } = await service.rpc(
          "finalize_student_account_anonymization",
          { p_case_id: task.case_id },
        );
        if (finalizeError) {
          await service.rpc("mark_student_retention_delete_failed", {
            p_case_id: task.case_id, p_error_code: "anonymization_failed",
          });
          failed += 1;
        } else anonymized += 1;
        continue;
      }

      const { error: deleteError } = await service.auth.admin.deleteUser(task.user_id);
      if (deleteError) {
        const { data: afterDelete } = await service.auth.admin.getUserById(task.user_id);
        if (afterDelete.user) {
          await service.rpc("mark_student_retention_delete_failed", {
            p_case_id: task.case_id, p_error_code: "auth_delete_failed",
          });
          failed += 1;
          continue;
        }
      } else {
        deleted += 1;
      }

      const { error: finalizeError } = await service.rpc(
        "finalize_student_account_anonymization",
        { p_case_id: task.case_id },
      );
      if (finalizeError) {
        console.error("Retention anonymization failed", finalizeError.code ?? "database_error");
        await service.rpc("mark_student_retention_delete_failed", {
          p_case_id: task.case_id, p_error_code: "anonymization_failed",
        });
        failed += 1;
      } else anonymized += 1;
      continue;
    }

    if (task.action === "finalize") {
      const { error: finalizeError } = await service.rpc(
        "finalize_student_account_anonymization",
        { p_case_id: task.case_id },
      );
      if (finalizeError) {
        await service.rpc("mark_student_retention_delete_failed", {
          p_case_id: task.case_id, p_error_code: "anonymization_failed",
        });
        failed += 1;
      } else anonymized += 1;
    }
  }

  transporter?.close();
  return json({ ok: true, processed: tasks?.length ?? 0, notified, deleted, anonymized, failed });
});
