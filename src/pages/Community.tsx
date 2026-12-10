import { useCallback, useEffect, useMemo, useRef, useState, type FormEvent, type PointerEvent } from "react";
import { Navigate } from "react-router-dom";
import { useAuth } from "../lib/auth";
import { useLanguage } from "../lib/i18n";
import { supabase } from "../lib/supabase";
import LiveSession from "../components/community/LiveSession";
import "./community.css";

type EducationLevel = "high_school" | "university" | "professional" | "self_taught";
type Subject = "biology" | "chemistry" | "mathematics" | "physics" | "health";
type GroupSubject = Subject | "general";
type CommunityGroup = {
  id: string; name: string; description: string; visibility: "public" | "private";
  subject: GroupSubject; education_level: EducationLevel | null; course_id: string | null;
  owner_id: string; created_at: string; deletion_state: "active" | "deleting";
};
type Membership = { group_id: string; user_id: string; role: "member" | "owner_moderator"; status: "pending" | "active" | "rejected" | "blocked" };
type Course = { id: string; name: string; category: string | null; level: string | null };
type CommunityMessage = {
  id: string; group_id: string; session_id: string | null; user_id: string | null;
  type: string; content: string; created_at: string;
  edited_at: string | null; deleted_at: string | null; deleted_by: string | null;
  profiles?: { first_name: string | null; last_name: string | null; avatar_url: string | null } | null;
  community_message_attachments?: { id: string; original_filename: string; storage_path: string; mime_type: string; byte_size: number }[];
};
type RosterMember = {
  user_id: string; role: "member" | "owner_moderator"; status: string; created_at: string;
  profiles?: { first_name: string | null; last_name: string | null } | null;
};
type LiveSessionInfo = { id: string; host_id: string | null; title: string; status: "live"; started_at: string };

const COMMUNITY_MESSAGE_PAGE_SIZE = 50;
const COMMUNITY_AUDIO_MAX_BYTES = 10 * 1024 * 1024;
const COMMUNITY_AUDIO_MAX_DURATION_MS = 3 * 60 * 1000;
const COMMUNITY_AUDIO_HOLD_THRESHOLD_MS = 350;
const COMMUNITY_AUDIO_EXTENSIONS: Record<string, string> = {
  "audio/webm": "webm",
  "audio/ogg": "ogg",
  "audio/mp4": "m4a"
};

function isCommunityAudioMime(mimeType?: string | null) {
  return Boolean(mimeType && Object.prototype.hasOwnProperty.call(COMMUNITY_AUDIO_EXTENSIONS, mimeType));
}

function isCommunityImageMime(mimeType?: string | null) {
  return mimeType === "image/jpeg" || mimeType === "image/png" || mimeType === "image/webp";
}

function isCommunityPdfMime(mimeType?: string | null) {
  return mimeType === "application/pdf";
}


const COMMUNITY_SIGNED_URL_TTL_SECONDS = 60 * 60;
const COMMUNITY_SIGNED_URL_CACHE_MARGIN_MS = 60 * 1000;
const COMMUNITY_SIGNED_URL_CACHE = new Map<string, { url: string; expiresAt: number }>();
const COMMUNITY_SIGNED_URL_PENDING = new Map<string, Array<{
  resolve: (url: string) => void;
  reject: (error: Error) => void;
}>>();
let communitySignedUrlFlushScheduled = false;

function getCommunitySignedUrl(storagePath: string): Promise<string> {
  const cached = COMMUNITY_SIGNED_URL_CACHE.get(storagePath);
  if (cached && cached.expiresAt > Date.now() + COMMUNITY_SIGNED_URL_CACHE_MARGIN_MS) {
    return Promise.resolve(cached.url);
  }

  return new Promise((resolve, reject) => {
    const waiters = COMMUNITY_SIGNED_URL_PENDING.get(storagePath) ?? [];
    waiters.push({ resolve, reject });
    COMMUNITY_SIGNED_URL_PENDING.set(storagePath, waiters);

    if (communitySignedUrlFlushScheduled) return;
    communitySignedUrlFlushScheduled = true;
    void Promise.resolve().then(async () => {
      communitySignedUrlFlushScheduled = false;
      const batch = Array.from(COMMUNITY_SIGNED_URL_PENDING.entries());
      COMMUNITY_SIGNED_URL_PENDING.clear();
      if (!batch.length) return;

      const paths = batch.map(([path]) => path);
      try {
        const { data, error } = await supabase.storage
          .from("community-attachments")
          .createSignedUrls(paths, COMMUNITY_SIGNED_URL_TTL_SECONDS);
        if (error) throw error;

        const results = new Map((data ?? []).map((item) => [
          item.path ?? "",
          item.error ? null : item.signedUrl
        ]));

        for (const [path, pending] of batch) {
          const url = results.get(path);
          if (typeof url === "string" && url.length > 0) {
            COMMUNITY_SIGNED_URL_CACHE.set(path, {
              url,
              expiresAt: Date.now() + COMMUNITY_SIGNED_URL_TTL_SECONDS * 1000
            });
            pending.forEach((waiter) => waiter.resolve(url));
          } else {
            const failure = new Error("Signed attachment URL unavailable");
            pending.forEach((waiter) => waiter.reject(failure));
          }
        }
      } catch (cause) {
        const failure = cause instanceof Error ? cause : new Error("Unable to load attachments");
        batch.forEach(([, pending]) => pending.forEach((waiter) => waiter.reject(failure)));
      }
    });
  });
}

function formatAttachmentSize(bytes: number) {
  if (bytes < 1024 * 1024) return Math.max(1, Math.round(bytes / 1024)) + " Ko";
  return (bytes / (1024 * 1024)).toFixed(1) + " Mo";
}


const COMMUNITY_TUS_CHUNK_BYTES = 6 * 1024 * 1024;
const COMMUNITY_TUS_RETRY_DELAYS_MS = [0, 1500, 3000, 5000, 10000];

function encodeTusMetadata(value: string) {
  const bytes = new TextEncoder().encode(value);
  let binary = "";
  bytes.forEach((byte) => { binary += String.fromCharCode(byte); });
  return btoa(binary);
}

async function fetchTusRequest(url: string, init: RequestInit, timeoutMs = 45000) {
  const controller = new AbortController();
  const timeout = window.setTimeout(() => controller.abort(), timeoutMs);
  try {
    return await fetch(url, { ...init, signal: controller.signal });
  } finally {
    window.clearTimeout(timeout);
  }
}

async function uploadCommunityFileResumable(
  file: File,
  storagePath: string,
  onProgress: (percentage: number) => void
) {
  const { data: sessionData, error: sessionError } = await supabase.auth.getSession();
  if (sessionError) throw sessionError;
  const accessToken = sessionData.session?.access_token;
  if (!accessToken) throw new Error("Session utilisateur expirée. Reconnecte-toi.");

  const configuredSupabaseUrl = import.meta.env.VITE_SUPABASE_URL as string | undefined;
  if (!configuredSupabaseUrl) throw new Error("Configuration Supabase absente.");
  const projectUrl = new URL(configuredSupabaseUrl);
  if (!projectUrl.hostname.endsWith(".supabase.co")) {
    throw new Error("Domaine Supabase Storage direct indisponible pour ce projet.");
  }
  const projectRef = projectUrl.hostname.slice(0, -".supabase.co".length);
  const endpoint = `https://${projectRef}.storage.supabase.co/storage/v1/upload/resumable`;
  const headers = {
    apikey: import.meta.env.VITE_SUPABASE_PUBLISHABLE_KEY as string,
    authorization: `Bearer ${accessToken}`,
    "Tus-Resumable": "1.0.0"
  };

  let uploadUrl = "";
  let lastCreateError: Error | null = null;
  for (const delay of COMMUNITY_TUS_RETRY_DELAYS_MS) {
    if (delay) await new Promise((resolve) => window.setTimeout(resolve, delay));
    try {
      const response = await fetchTusRequest(endpoint, {
        method: "POST",
        headers: {
          ...headers,
          "Upload-Length": String(file.size),
          "Upload-Metadata": [
            `bucketName ${encodeTusMetadata("community-attachments")}`,
            `objectName ${encodeTusMetadata(storagePath)}`,
            `contentType ${encodeTusMetadata(file.type || "application/octet-stream")}`,
            `cacheControl ${encodeTusMetadata("3600")}`
          ].join(",")
        }
      });
      if (response.status !== 201) {
        if (response.status >= 500) throw new Error(`Storage TUS create failed: HTTP ${response.status}`);
        throw new Error(`Storage TUS create failed: HTTP ${response.status} ${await response.text()}`);
      }
      const location = response.headers.get("Location");
      if (!location) throw new Error("Supabase Storage n'a pas retourné l'URL de reprise TUS.");
      uploadUrl = new URL(location, endpoint).toString();
      break;
    } catch (cause) {
      lastCreateError = cause instanceof Error ? cause : new Error(String(cause));
    }
  }
  if (!uploadUrl) throw lastCreateError ?? new Error("Impossible de démarrer l'envoi résumable.");

  let offset = 0;
  let retries = 0;
  while (offset < file.size) {
    try {
      const headResponse = await fetchTusRequest(uploadUrl, {
        method: "HEAD",
        headers: { ...headers, "Cache-Control": "no-store" }
      });
      if (!headResponse.ok) {
        if (headResponse.status >= 500) throw new Error(`Storage TUS status failed: HTTP ${headResponse.status}`);
        throw new Error(`Storage TUS status failed: HTTP ${headResponse.status}`);
      }
      const serverOffset = Number(headResponse.headers.get("Upload-Offset"));
      if (!Number.isFinite(serverOffset) || serverOffset < 0 || serverOffset > file.size) {
        throw new Error("Offset de reprise TUS invalide.");
      }
      offset = serverOffset;
      onProgress(Math.round((offset / file.size) * 100));
      if (offset >= file.size) break;

      const chunk = file.slice(offset, Math.min(offset + COMMUNITY_TUS_CHUNK_BYTES, file.size));
      const patchResponse = await fetchTusRequest(uploadUrl, {
        method: "PATCH",
        headers: {
          ...headers,
          "Content-Type": "application/offset+octet-stream",
          "Upload-Offset": String(offset)
        },
        body: chunk
      });
      if (patchResponse.status !== 204) {
        if (patchResponse.status >= 500) throw new Error(`Storage TUS chunk failed: HTTP ${patchResponse.status}`);
        throw new Error(`Storage TUS chunk failed: HTTP ${patchResponse.status} ${await patchResponse.text()}`);
      }
      const nextOffset = Number(patchResponse.headers.get("Upload-Offset"));
      if (!Number.isFinite(nextOffset) || nextOffset <= offset || nextOffset > file.size) {
        throw new Error("Supabase Storage a retourné un offset TUS invalide.");
      }
      offset = nextOffset;
      retries = 0;
      onProgress(Math.round((offset / file.size) * 100));
    } catch (cause) {
      if (retries >= COMMUNITY_TUS_RETRY_DELAYS_MS.length - 1) {
        throw cause instanceof Error ? cause : new Error(String(cause));
      }
      const delay = COMMUNITY_TUS_RETRY_DELAYS_MS[++retries];
      await new Promise((resolve) => window.setTimeout(resolve, delay));
      // Re-read the server offset on the next iteration: a PATCH may have
      // completed even when its response was lost by an unstable connection.
    }
  }
}

function formatAudioDuration(milliseconds: number) {
  const totalSeconds = Math.max(0, Math.floor(milliseconds / 1000));
  const minutes = Math.floor(totalSeconds / 60);
  const seconds = totalSeconds % 60;
  return minutes + ":" + String(seconds).padStart(2, "0");
}
type CommunityMessageCursor = Pick<CommunityMessage, "created_at" | "id">;
type CommunitySharedFile = {
  id: string;
  messageId: string;
  createdAt: string;
  original_filename: string;
  storage_path: string;
  mime_type: string;
  byte_size: number;
};
type CommunityMessageRead = { message_id: string; user_id: string };
type CommunityMessageReadDetail = {
  user_id: string;
  read_at: string;
  profiles?: { first_name: string | null; last_name: string | null } | null;
};

const copy = {
  fr: {
    eyebrow: "NEXUS COMMUNITY", title: "Étudie avec le monde", intro: "Apprends, échange et progresse avec une communauté scientifique.",
    profile: "Ton parcours communautaire", level: "Niveau d'étude", subjects: "Choisis exactement deux matières",
    save: "Enregistrer mes préférences", saved: "Préférences enregistrées.", chooseTwo: "Sélectionne deux matières exactement.",
    high_school: "Lycée", university: "Université", professional: "Professionnel", self_taught: "Autodidacte",
    biology: "Biologie", chemistry: "Chimie", mathematics: "Mathématiques", physics: "Physique", health: "Santé", general: "Général",
    discover: "Découvrir les groupes", groupsPanel: "Mes groupes", detailsPanel: "Infos et modération", closePanel: "Fermer le panneau", groupInformation: "Informations du groupe", create: "Créer un groupe", groupName: "Nom du groupe", description: "Description",
    visibility: "Visibilité", public: "Public", private: "Privé", subject: "Matière principale", linkedCourse: "Formation associée (facultatif)",
    noCourse: "Aucune formation", createButton: "Créer le groupe", groupsEmpty: "Aucun groupe disponible pour le moment.",
    join: "Rejoindre", request: "Demander à rejoindre", pending: "Demande en attente", joined: "Membre", blocked: "Accès bloqué", membershipRevoked: "Ton accès à ce groupe a été retiré.",
    open: "Ouvrir", chat: "Conversation du groupe", messagePlaceholder: "Écris un message…", send: "Envoyer",
    noMessages: "Aucun message. Lance la conversation.", live: "Révision Live", startLive: "Démarrer une révision", joinLive: "Rejoindre la révision en direct",
    noLive: "Aucune révision en cours.", deleting: "Suppression du groupe en cours.", deleteGroup: "Supprimer le groupe", retryDeletion: "Relancer le nettoyage", deleteConfirm: "Supprimer définitivement ce groupe et ses pièces jointes ?", deleted: "Groupe supprimé.", members: "Membres et modération", requests: "Demandes à examiner", approve: "Accepter", reject: "Refuser",
    activeMembers: "Membres actifs", transfer: "Transférer la propriété", transferButton: "Transférer", transferConfirm: "Confirmer le transfert de propriété ?",
    owner: "Propriétaire / modérateur", member: "Membre", privateLabel: "Groupe privé", publicLabel: "Groupe public",
    loading: "Chargement de NEXUS COMMUNITY…", signIn: "Connecte-toi pour accéder à NEXUS COMMUNITY.",
    error: "Une erreur est survenue.", retry: "Réessayer", course: "Formation", groupCreated: "Groupe créé.",
    joinedNotice: "Tu as rejoint le groupe.", requestedNotice: "Demande envoyée au propriétaire.",
    moderationDone: "Action de modération effectuée.", transferred: "Propriété transférée.",
    noGroups: "Choisis un groupe pour voir ses échanges.", profileSaved: "Configure ton niveau et tes deux matières pour commencer.",
    sessionError: "Impossible d'ouvrir la Révision Live.", pendingCount: "en attente", allSubjects: "Toutes les matières",
    titleLive: "Révision", livePhase: "Phase 1 · Questions et réponses en temps réel · Sans audio ni vidéo",
    attachmentComing: "Images, PDF et vocaux · 10 Mo maximum", voiceRecordLabel: "Enregistrer un vocal", voiceStopLabel: "Arrêter et envoyer", voiceStarting: "Activation du microphone…", voiceRecording: "Enregistrement vocal", voiceHoldHint: "Relâche pour envoyer · maximum 3 min", voiceTapHint: "Appuie pour arrêter et envoyer", voiceSending: "Envoi du vocal…", voiceMessage: "Message vocal", voicePermissionError: "Autorise l’accès au microphone pour enregistrer.", voiceUnsupported: "Ce navigateur ne prend pas en charge l’enregistrement audio.", voiceTooLarge: "Vocal trop volumineux (10 Mo maximum).", voiceTooShort: "Le vocal est trop court.", attach: "Joindre", uploading: "Envoi…", retryUpload: "Finaliser l’envoi", imageAttachment: "Image", pdfAttachment: "Document PDF", fileAttachment: "Fichier", openAttachment: "Ouvrir",
    messageActions: "Actions du message", editMessage: "Modifier", deleteForMe: "Supprimer pour moi", deleteForEveryone: "Supprimer pour tout le monde", cancel: "Annuler", saveEdit: "Enregistrer", editedTag: "modifié", deletedMessage: "Ce message a été supprimé.", confirmDeleteMessage: "Supprimer ce message pour tout le monde ?", messageEdited: "Message modifié pour tous.", messageDeletedForMe: "Message supprimé de ta discussion.", messageDeletedForEveryone: "Message supprimé pour tout le monde.", deletedAttachmentCleanupPending: "Message supprimé pour tous. Le fichier privé est inaccessible, mais son nettoyage doit être réessayé.", sentStatus: "Envoyé", readByMembers: "Lu par {count}", readByTitle: "Vu par", readByEmpty: "Personne n’a encore lu ce message.", loadingReaders: "Chargement des lecteurs…", closeReaders: "Fermer", readAt: "Lu le"
  },
  en: {
    eyebrow: "NEXUS COMMUNITY", title: "Study with the world", intro: "Learn, exchange ideas and grow with a scientific community.",
    profile: "Your community profile", level: "Education level", subjects: "Choose exactly two subjects",
    save: "Save my preferences", saved: "Preferences saved.", chooseTwo: "Select exactly two subjects.",
    high_school: "High school", university: "University", professional: "Professional", self_taught: "Self-taught",
    biology: "Biology", chemistry: "Chemistry", mathematics: "Mathematics", physics: "Physics", health: "Health", general: "General",
    discover: "Discover groups", groupsPanel: "My groups", detailsPanel: "Info and moderation", closePanel: "Close panel", groupInformation: "Group information", create: "Create a group", groupName: "Group name", description: "Description",
    visibility: "Visibility", public: "Public", private: "Private", subject: "Main subject", linkedCourse: "Linked course (optional)",
    noCourse: "No course", createButton: "Create group", groupsEmpty: "No groups are available yet.",
    join: "Join", request: "Request to join", pending: "Request pending", joined: "Member", blocked: "Access blocked", membershipRevoked: "Your access to this group has been removed.",
    open: "Open", chat: "Group conversation", messagePlaceholder: "Write a message…", send: "Send",
    noMessages: "No messages yet. Start the conversation.", live: "Live revision", startLive: "Start a revision", joinLive: "Join live revision",
    noLive: "No revision is running.", deleting: "Group deletion in progress.", deleteGroup: "Delete group", retryDeletion: "Retry cleanup", deleteConfirm: "Permanently delete this group and its attachments?", deleted: "Group deleted.", members: "Members and moderation", requests: "Requests to review", approve: "Approve", reject: "Reject",
    activeMembers: "Active members", transfer: "Transfer ownership", transferButton: "Transfer", transferConfirm: "Confirm ownership transfer?",
    owner: "Owner / moderator", member: "Member", privateLabel: "Private group", publicLabel: "Public group",
    loading: "Loading NEXUS COMMUNITY…", signIn: "Sign in to access NEXUS COMMUNITY.",
    error: "Something went wrong.", retry: "Retry", course: "Course", groupCreated: "Group created.",
    joinedNotice: "You joined the group.", requestedNotice: "Request sent to the owner.",
    moderationDone: "Moderation action completed.", transferred: "Ownership transferred.",
    noGroups: "Choose a group to view its conversations.", profileSaved: "Set your level and two subjects to get started.",
    sessionError: "Unable to open Live revision.", pendingCount: "pending", allSubjects: "All subjects",
    titleLive: "Revision", livePhase: "Phase 1 · Real-time questions and answers · No audio or video",
    attachmentComing: "Images, PDF and voice notes · 10 MB maximum", voiceRecordLabel: "Record a voice message", voiceStopLabel: "Stop and send", voiceStarting: "Starting microphone…", voiceRecording: "Recording voice message", voiceHoldHint: "Release to send · 3 min maximum", voiceTapHint: "Tap to stop and send", voiceSending: "Sending voice message…", voiceMessage: "Voice message", voicePermissionError: "Allow microphone access to record.", voiceUnsupported: "This browser does not support audio recording.", voiceTooLarge: "Voice message is too large (10 MB maximum).", voiceTooShort: "The voice message is too short.", attach: "Attach", uploading: "Uploading…", retryUpload: "Finalize upload", imageAttachment: "Image", pdfAttachment: "PDF document", fileAttachment: "File", openAttachment: "Open",
    messageActions: "Message actions", editMessage: "Edit", deleteForMe: "Delete for me", deleteForEveryone: "Delete for everyone", cancel: "Cancel", saveEdit: "Save", editedTag: "edited", deletedMessage: "This message was deleted.", confirmDeleteMessage: "Delete this message for everyone?", messageEdited: "Message updated for everyone.", messageDeletedForMe: "Message removed from your chat.", messageDeletedForEveryone: "Message deleted for everyone.", deletedAttachmentCleanupPending: "Message deleted for everyone. The private file is inaccessible, but its cleanup must be retried.", sentStatus: "Sent", readByMembers: "Read by {count}", readByTitle: "Seen by", readByEmpty: "No one has read this message yet.", loadingReaders: "Loading readers…", closeReaders: "Close", readAt: "Read at"
  },
  pt: {
    eyebrow: "NEXUS COMMUNITY", title: "Estuda com o mundo", intro: "Aprende, partilha ideias e evolui com uma comunidade científica.",
    profile: "O teu perfil comunitário", level: "Nível de estudos", subjects: "Escolhe exatamente duas disciplinas",
    save: "Guardar preferências", saved: "Preferências guardadas.", chooseTwo: "Seleciona exatamente duas disciplinas.",
    high_school: "Ensino secundário", university: "Universidade", professional: "Profissional", self_taught: "Autodidata",
    biology: "Biologia", chemistry: "Química", mathematics: "Matemática", physics: "Física", health: "Saúde", general: "Geral",
    discover: "Descobrir grupos", groupsPanel: "Os meus grupos", detailsPanel: "Informações e moderação", closePanel: "Fechar painel", groupInformation: "Informações do grupo", create: "Criar um grupo", groupName: "Nome do grupo", description: "Descrição",
    visibility: "Visibilidade", public: "Público", private: "Privado", subject: "Disciplina principal", linkedCourse: "Curso associado (opcional)",
    noCourse: "Nenhum curso", createButton: "Criar grupo", groupsEmpty: "Ainda não há grupos disponíveis.",
    join: "Aderir", request: "Pedir para aderir", pending: "Pedido pendente", joined: "Membro", blocked: "Acesso bloqueado", membershipRevoked: "O teu acesso a este grupo foi removido.",
    open: "Abrir", chat: "Conversa do grupo", messagePlaceholder: "Escreve uma mensagem…", send: "Enviar",
    noMessages: "Ainda não há mensagens. Começa a conversa.", live: "Revisão Live", startLive: "Iniciar revisão", joinLive: "Entrar na revisão ao vivo",
    noLive: "Não há nenhuma revisão em curso.", deleting: "A eliminação do grupo está em curso.", deleteGroup: "Eliminar grupo", retryDeletion: "Repetir limpeza", deleteConfirm: "Eliminar permanentemente este grupo e os seus anexos?", deleted: "Grupo eliminado.", members: "Membros e moderação", requests: "Pedidos para analisar", approve: "Aceitar", reject: "Recusar",
    activeMembers: "Membros ativos", transfer: "Transferir propriedade", transferButton: "Transferir", transferConfirm: "Confirmar a transferência de propriedade?",
    owner: "Proprietário / moderador", member: "Membro", privateLabel: "Grupo privado", publicLabel: "Grupo público",
    loading: "A carregar NEXUS COMMUNITY…", signIn: "Inicia sessão para aceder ao NEXUS COMMUNITY.",
    error: "Ocorreu um erro.", retry: "Tentar novamente", course: "Curso", groupCreated: "Grupo criado.",
    joinedNotice: "Aderiste ao grupo.", requestedNotice: "Pedido enviado ao proprietário.",
    moderationDone: "Ação de moderação concluída.", transferred: "Propriedade transferida.",
    noGroups: "Escolhe um grupo para ver as conversas.", profileSaved: "Define o teu nível e duas disciplinas para começar.",
    sessionError: "Não foi possível abrir a Revisão Live.", pendingCount: "pendentes", allSubjects: "Todas as disciplinas",
    titleLive: "Revisão", livePhase: "Fase 1 · Perguntas e respostas em tempo real · Sem áudio ou vídeo",
    attachmentComing: "Imagens, PDF e mensagens de voz · máximo de 10 MB", voiceRecordLabel: "Gravar mensagem de voz", voiceStopLabel: "Parar e enviar", voiceStarting: "A iniciar o microfone…", voiceRecording: "A gravar mensagem de voz", voiceHoldHint: "Solta para enviar · máximo 3 min", voiceTapHint: "Toca para parar e enviar", voiceSending: "A enviar mensagem de voz…", voiceMessage: "Mensagem de voz", voicePermissionError: "Permite o acesso ao microfone para gravar.", voiceUnsupported: "Este navegador não suporta gravação de áudio.", voiceTooLarge: "Mensagem de voz demasiado grande (máximo 10 MB).", voiceTooShort: "A mensagem de voz é demasiado curta.", attach: "Anexar", uploading: "A enviar…", retryUpload: "Finalizar envio", imageAttachment: "Imagem", pdfAttachment: "Documento PDF", fileAttachment: "Ficheiro", openAttachment: "Abrir",
    messageActions: "Ações da mensagem", editMessage: "Editar", deleteForMe: "Eliminar para mim", deleteForEveryone: "Eliminar para todos", cancel: "Cancelar", saveEdit: "Guardar", editedTag: "editada", deletedMessage: "Esta mensagem foi eliminada.", confirmDeleteMessage: "Eliminar esta mensagem para todos?", messageEdited: "Mensagem atualizada para todos.", messageDeletedForMe: "Mensagem removida da tua conversa.", messageDeletedForEveryone: "Mensagem eliminada para todos.", deletedAttachmentCleanupPending: "Mensagem eliminada para todos. O ficheiro privado está inacessível, mas a limpeza deve ser repetida.", sentStatus: "Enviada", readByMembers: "Lida por {count}", readByTitle: "Visto por", readByEmpty: "Ainda ninguém leu esta mensagem.", loadingReaders: "A carregar leitores…", closeReaders: "Fechar", readAt: "Lida em"
  },
  es: {
    eyebrow: "NEXUS COMMUNITY", title: "Estudia con el mundo", intro: "Aprende, comparte ideas y progresa con una comunidad científica.",
    profile: "Tu perfil comunitario", level: "Nivel de estudios", subjects: "Elige exactamente dos materias",
    save: "Guardar preferencias", saved: "Preferencias guardadas.", chooseTwo: "Selecciona exactamente dos materias.",
    high_school: "Secundaria", university: "Universidad", professional: "Profesional", self_taught: "Autodidacta",
    biology: "Biología", chemistry: "Química", mathematics: "Matemáticas", physics: "Física", health: "Salud", general: "General",
    discover: "Descubrir grupos", groupsPanel: "Mis grupos", detailsPanel: "Información y moderación", closePanel: "Cerrar panel", groupInformation: "Información del grupo", create: "Crear un grupo", groupName: "Nombre del grupo", description: "Descripción",
    visibility: "Visibilidad", public: "Público", private: "Privado", subject: "Materia principal", linkedCourse: "Curso asociado (opcional)",
    noCourse: "Ningún curso", createButton: "Crear grupo", groupsEmpty: "Todavía no hay grupos disponibles.",
    join: "Unirse", request: "Solicitar unirse", pending: "Solicitud pendiente", joined: "Miembro", blocked: "Acceso bloqueado", membershipRevoked: "Se ha eliminado tu acceso a este grupo.",
    open: "Abrir", chat: "Conversación del grupo", messagePlaceholder: "Escribe un mensaje…", send: "Enviar",
    noMessages: "Todavía no hay mensajes. Inicia la conversación.", live: "Revisión Live", startLive: "Iniciar revisión", joinLive: "Unirse a la revisión en directo",
    noLive: "No hay ninguna revisión en curso.", deleting: "La eliminación del grupo está en curso.", deleteGroup: "Eliminar grupo", retryDeletion: "Reintentar limpieza", deleteConfirm: "¿Eliminar permanentemente este grupo y sus archivos adjuntos?", deleted: "Grupo eliminado.", members: "Miembros y moderación", requests: "Solicitudes para revisar", approve: "Aceptar", reject: "Rechazar",
    activeMembers: "Miembros activos", transfer: "Transferir propiedad", transferButton: "Transferir", transferConfirm: "¿Confirmar la transferencia de propiedad?",
    owner: "Propietario / moderador", member: "Miembro", privateLabel: "Grupo privado", publicLabel: "Grupo público",
    loading: "Cargando NEXUS COMMUNITY…", signIn: "Inicia sesión para acceder a NEXUS COMMUNITY.",
    error: "Se ha producido un error.", retry: "Reintentar", course: "Curso", groupCreated: "Grupo creado.",
    joinedNotice: "Te has unido al grupo.", requestedNotice: "Solicitud enviada al propietario.",
    moderationDone: "Acción de moderación completada.", transferred: "Propiedad transferida.",
    noGroups: "Elige un grupo para ver sus conversaciones.", profileSaved: "Configura tu nivel y dos materias para empezar.",
    sessionError: "No se pudo abrir la Revisión Live.", pendingCount: "pendientes", allSubjects: "Todas las materias",
    titleLive: "Revisión", livePhase: "Fase 1 · Preguntas y respuestas en tiempo real · Sin audio ni vídeo",
    attachmentComing: "Imágenes, PDF y mensajes de voz · máximo de 10 MB", voiceRecordLabel: "Grabar un mensaje de voz", voiceStopLabel: "Detener y enviar", voiceStarting: "Activando el micrófono…", voiceRecording: "Grabando mensaje de voz", voiceHoldHint: "Suelta para enviar · máximo 3 min", voiceTapHint: "Toca para detener y enviar", voiceSending: "Enviando mensaje de voz…", voiceMessage: "Mensaje de voz", voicePermissionError: "Permite el acceso al micrófono para grabar.", voiceUnsupported: "Este navegador no admite la grabación de audio.", voiceTooLarge: "El mensaje de voz es demasiado grande (máximo 10 MB).", voiceTooShort: "El mensaje de voz es demasiado corto.", attach: "Adjuntar", uploading: "Subiendo…", retryUpload: "Finalizar envío", imageAttachment: "Imagen", pdfAttachment: "Documento PDF", fileAttachment: "Archivo", openAttachment: "Abrir",
    messageActions: "Acciones del mensaje", editMessage: "Editar", deleteForMe: "Eliminar para mí", deleteForEveryone: "Eliminar para todos", cancel: "Cancelar", saveEdit: "Guardar", editedTag: "editado", deletedMessage: "Este mensaje fue eliminado.", confirmDeleteMessage: "¿Eliminar este mensaje para todos?", messageEdited: "Mensaje actualizado para todos.", messageDeletedForMe: "Mensaje eliminado de tu conversación.", messageDeletedForEveryone: "Mensaje eliminado para todos.", deletedAttachmentCleanupPending: "Mensaje eliminado para todos. El archivo privado no es accesible, pero su limpieza debe reintentarse.", sentStatus: "Enviado", readByMembers: "Leído por {count}", readByTitle: "Visto por", readByEmpty: "Nadie ha leído este mensaje todavía.", loadingReaders: "Cargando lectores…", closeReaders: "Cerrar", readAt: "Leído el"
  }
} as const;

const subjectKeys: Subject[] = ["biology", "chemistry", "mathematics", "physics", "health"];
const levelKeys: EducationLevel[] = ["high_school", "university", "professional", "self_taught"];

function displayPerson(person?: { first_name: string | null; last_name: string | null } | null) {
  return [person?.first_name, person?.last_name].filter(Boolean).join(" ").trim() || "Membre NEXUS";
}

function avatarInitials(person?: { first_name: string | null; last_name: string | null } | null) {
  const initials = [person?.first_name, person?.last_name]
    .map((value) => value?.trim().charAt(0) ?? "")
    .filter(Boolean)
    .join("")
    .toLocaleUpperCase();
  return initials || "NX";
}

function safeAvatarUrl(value?: string | null) {
  if (!value) return null;
  try {
    const url = new URL(value);
    return url.protocol === "https:" || url.protocol === "http:" ? url.toString() : null;
  } catch {
    return null;
  }
}

type CommunityAuthor = NonNullable<CommunityMessage["profiles"]>;

async function attachMessageAuthors(
  groupId: string,
  rows: CommunityMessage[]
): Promise<CommunityMessage[]> {
  const userIds = Array.from(
    new Set(rows.map((row) => row.user_id).filter((id): id is string => Boolean(id)))
  );
  if (userIds.length === 0) return rows;

  const { data, error } = await supabase.rpc("get_community_message_authors", {
    p_group_id: groupId,
    p_user_ids: userIds
  });
  if (error) throw error;

  const authorRows = (data ?? []) as {
    user_id: string;
    first_name: string | null;
    last_name: string | null;
    avatar_url: string | null;
  }[];
  const authors = new Map<string, CommunityAuthor>();
  for (const author of authorRows) {
    authors.set(author.user_id, {
      first_name: author.first_name,
      last_name: author.last_name,
      avatar_url: author.avatar_url
    });
  }

  return rows.map((row): CommunityMessage => ({
    ...row,
    profiles: row.user_id ? authors.get(row.user_id) ?? null : null
  }));
}


function compareCommunityMessages(a: CommunityMessage, b: CommunityMessage) {
  return a.created_at.localeCompare(b.created_at) || a.id.localeCompare(b.id);
}

function mergeLatestCommunityPage(
  previous: CommunityMessage[],
  latestPage: CommunityMessage[]
): CommunityMessage[] {
  if (latestPage.length === 0) return [];
  const oldestLatest = latestPage[0];
  const olderCached = previous.filter(
    (message) => compareCommunityMessages(message, oldestLatest) < 0
  );
  const unique = new Map<string, CommunityMessage>();
  for (const message of [...olderCached, ...latestPage]) unique.set(message.id, message);
  return Array.from(unique.values()).sort(compareCommunityMessages);
}

async function fetchCommunityMessagePage(
  groupId: string,
  userId: string,
  cursor?: CommunityMessageCursor
): Promise<{ rows: CommunityMessage[]; hasMore: boolean; cursor: CommunityMessageCursor | null }> {
  let query = supabase.from("community_messages")
    .select("id,group_id,session_id,user_id,type,content,created_at,edited_at,deleted_at,deleted_by,publication_status,community_message_attachments(id,original_filename,storage_path,mime_type,byte_size)")
    .eq("group_id", groupId)
    .is("session_id", null);

  if (cursor) {
    query = query.or(
      `created_at.lt.${cursor.created_at},and(created_at.eq.${cursor.created_at},id.lt.${cursor.id})`
    );
  }

  const { data, error } = await query
    .order("created_at", { ascending: false })
    .order("id", { ascending: false })
    .limit(COMMUNITY_MESSAGE_PAGE_SIZE + 1);

  if (error) throw error;

  const rawRows = (data ?? []) as unknown as CommunityMessage[];
  const hasMore = rawRows.length > COMMUNITY_MESSAGE_PAGE_SIZE;
  const selectedRows = rawRows.slice(0, COMMUNITY_MESSAGE_PAGE_SIZE);
  const lastRawRow = selectedRows[selectedRows.length - 1];
  const pageCursor = lastRawRow
    ? { created_at: lastRawRow.created_at, id: lastRawRow.id }
    : null;
  const pageRows = selectedRows.reverse();
  if (pageRows.length === 0) return { rows: [], hasMore: false, cursor: null };

  const enrichedRows = await attachMessageAuthors(groupId, pageRows);
  const { data: hiddenRows, error: hiddenError } = await supabase
    .from("community_message_user_hides")
    .select("message_id")
    .eq("user_id", userId)
    .in("message_id", pageRows.map((message) => message.id));

  if (hiddenError) throw hiddenError;

  const hiddenIds = new Set((hiddenRows ?? []).map((row) => row.message_id as string));
  return {
    rows: enrichedRows.filter((message) => !hiddenIds.has(message.id) && !message.deleted_at),
    hasMore,
    cursor: pageCursor
  };
}


function CommunityAudioPlayer({ storagePath, label, unavailableLabel }: { storagePath: string; label: string; unavailableLabel: string }) {
  const audioRef = useRef<HTMLAudioElement | null>(null);
  const [signedUrl, setSignedUrl] = useState("");
  const [loading, setLoading] = useState(true);
  const [playing, setPlaying] = useState(false);
  const [duration, setDuration] = useState(0);
  const [currentTime, setCurrentTime] = useState(0);

  useEffect(() => {
    let cancelled = false;
    const loadSignedUrl = async () => {
      try {
        const url = await getCommunitySignedUrl(storagePath);
        if (!cancelled) setSignedUrl(url);
      } catch {
        if (!cancelled) setSignedUrl("");
      } finally {
        if (!cancelled) setLoading(false);
      }
    };
    void loadSignedUrl();
    return () => { cancelled = true; };
  }, [storagePath]);

  useEffect(() => {
    if (!playing) return;
    let frame = 0;
    const syncProgress = () => {
      const audio = audioRef.current;
      if (audio) {
        setCurrentTime(audio.currentTime || 0);
        if (Number.isFinite(audio.duration) && audio.duration > 0) setDuration(audio.duration);
      }
      frame = window.requestAnimationFrame(syncProgress);
    };
    frame = window.requestAnimationFrame(syncProgress);
    return () => window.cancelAnimationFrame(frame);
  }, [playing]);

  const syncAudioDuration = (audio: HTMLAudioElement) => {
    if (Number.isFinite(audio.duration) && audio.duration > 0) {
      setDuration(audio.duration);
      return;
    }
    if (audio.seekable.length > 0) {
      const seekableEnd = audio.seekable.end(audio.seekable.length - 1);
      if (Number.isFinite(seekableEnd) && seekableEnd > 0) setDuration(seekableEnd);
    }
  };

  const togglePlayback = async () => {
    const audio = audioRef.current;
    if (!audio) return;
    try {
      if (audio.paused) {
        audio.load();
        await audio.play();
      } else audio.pause();
    } catch {
      setPlaying(false);
    }
  };

  return (
    <div className="community-audio-player">
      <span className="community-audio-label">🎙 {label}</span>
      {loading ? <span className="community-audio-loading">…</span>
        : signedUrl ? (
          <>
            <audio
              ref={audioRef}
              src={signedUrl}
              preload="none"
              onLoadedMetadata={(event) => syncAudioDuration(event.currentTarget)}
              onDurationChange={(event) => syncAudioDuration(event.currentTarget)}
              onLoadedData={(event) => syncAudioDuration(event.currentTarget)}
              onCanPlay={(event) => syncAudioDuration(event.currentTarget)}
              onTimeUpdate={(event) => {
                setCurrentTime(event.currentTarget.currentTime);
                syncAudioDuration(event.currentTarget);
              }}
              onPlay={() => setPlaying(true)}
              onPause={() => setPlaying(false)}
              onEnded={() => { setPlaying(false); setCurrentTime(0); }}
            />
            <button type="button" className="community-audio-play" onClick={() => void togglePlayback()} aria-label={playing ? "Pause" : "Lecture"}>
              {playing ? "Ⅱ" : "▶"}
            </button>
            <input
              className="community-audio-progress"
              type="range"
              min={0}
              max={duration || 1}
              step={0.1}
              value={Math.min(currentTime, duration || 0)}
              onChange={(event) => {
                const next = Number(event.target.value);
                if (audioRef.current) audioRef.current.currentTime = next;
                setCurrentTime(next);
              }}
              aria-label="Progression du message vocal"
            />
            <span className="community-audio-duration">{formatAudioDuration((duration > 0 ? duration : currentTime) * 1000)}</span>
          </>
        ) : <span className="community-audio-unavailable">{unavailableLabel}</span>}
    </div>
  );
}

type CommunityAttachment = {
  original_filename: string;
  storage_path: string;
  mime_type: string;
  byte_size: number;
};

function CommunityAttachmentPreview({
  attachment,
  imageLabel,
  pdfLabel,
  fileLabel,
  openLabel,
  onOpen
}: {
  attachment: CommunityAttachment;
  imageLabel: string;
  pdfLabel: string;
  fileLabel: string;
  openLabel: string;
  onOpen: () => void;
}) {
  const [previewUrl, setPreviewUrl] = useState("");
  const [previewLoading, setPreviewLoading] = useState(isCommunityImageMime(attachment.mime_type));
  const isImage = isCommunityImageMime(attachment.mime_type);
  const isPdf = isCommunityPdfMime(attachment.mime_type);

  useEffect(() => {
    let cancelled = false;
    if (!isImage) {
      setPreviewUrl("");
      setPreviewLoading(false);
      return () => { cancelled = true; };
    }

    const loadPreview = async () => {
      try {
        const url = await getCommunitySignedUrl(attachment.storage_path);
        if (!cancelled) setPreviewUrl(url);
      } catch {
        if (!cancelled) setPreviewUrl("");
      } finally {
        if (!cancelled) setPreviewLoading(false);
      }
    };

    void loadPreview();
    return () => { cancelled = true; };
  }, [attachment.storage_path, isImage]);

  const typeLabel = isImage ? imageLabel : isPdf ? pdfLabel : fileLabel;

  return (
    <button
      className={`community-attachment-card ${isImage ? "is-image" : "is-document"}`}
      type="button"
      onClick={onOpen}
      aria-label={openLabel + ": " + attachment.original_filename}
    >
      {isImage ? (
        <span className="community-attachment-image-wrap">
          {previewUrl ? (
            <img src={previewUrl} alt={attachment.original_filename} loading="lazy" />
          ) : (
            <span className="community-attachment-image-placeholder">
              {previewLoading ? "…" : "IMG"}
            </span>
          )}
        </span>
      ) : (
        <span className={`community-attachment-file-icon ${isPdf ? "is-pdf" : ""}`}>
          {isPdf ? "PDF" : "FILE"}
        </span>
      )}
      <span className="community-attachment-meta">
        <span className="community-attachment-type">{typeLabel}</span>
        <strong title={attachment.original_filename}>{attachment.original_filename}</strong>
        <small>{formatAttachmentSize(attachment.byte_size)}</small>
      </span>
      <span className="community-attachment-open">{openLabel} ↗</span>
    </button>
  );
}

export default function CommunityPage() {
  const { userId, profile, loading: authLoading } = useAuth();
  const language = useLanguage();
  const t = copy[language];

  const [loading, setLoading] = useState(true);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState("");
  const [notice, setNotice] = useState("");
  const [groups, setGroups] = useState<CommunityGroup[]>([]);
  const [memberships, setMemberships] = useState<Membership[]>([]);
  const [courses, setCourses] = useState<Course[]>([]);
  const [selectedGroupId, setSelectedGroupId] = useState("");
  const [preferencesReady, setPreferencesReady] = useState(false);
  const [educationLevel, setEducationLevel] = useState<EducationLevel>("university");
  const [subjects, setSubjects] = useState<Subject[]>([]);
  const [showPreferences, setShowPreferences] = useState(false);

  const [groupName, setGroupName] = useState("");
  const [groupDescription, setGroupDescription] = useState("");
  const [groupVisibility, setGroupVisibility] = useState<"public" | "private">("public");
  const [groupSubject, setGroupSubject] = useState<GroupSubject>("general");
  const [groupLevel, setGroupLevel] = useState<EducationLevel | "">("");
  const [courseId, setCourseId] = useState("");
  const [creatingGroup, setCreatingGroup] = useState(false);

  const [messages, setMessages] = useState<CommunityMessage[]>([]);
  const [messageReadCounts, setMessageReadCounts] = useState<Record<string, number>>({});
  const [readDetailsMessage, setReadDetailsMessage] = useState<CommunityMessage | null>(null);
  const [readDetails, setReadDetails] = useState<CommunityMessageReadDetail[]>([]);
  const [loadingReadDetails, setLoadingReadDetails] = useState(false);
  const messageListRef = useRef<HTMLDivElement | null>(null);
  const messagesRef = useRef<CommunityMessage[]>([]);
  const observedReadMessageIds = useRef<Set<string>>(new Set());
  const [hasMoreMessages, setHasMoreMessages] = useState(false);
  const [olderMessageCursor, setOlderMessageCursor] = useState<CommunityMessageCursor | null>(null);
  const [loadingMessages, setLoadingMessages] = useState(false);
  const [loadingOlderMessages, setLoadingOlderMessages] = useState(false);
  const messageLoadSequence = useRef(0);
  const activeMessageGroupId = useRef("");
  const [messageDraft, setMessageDraft] = useState("");
  const [messageMenu, setMessageMenu] = useState<CommunityMessage | null>(null);
  const [editingMessageId, setEditingMessageId] = useState<string | null>(null);
  const [editingDraft, setEditingDraft] = useState("");
  const [messageActionBusy, setMessageActionBusy] = useState(false);
  const longPressTimer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const [sending, setSending] = useState(false);
  const [attachmentFile, setAttachmentFile] = useState<File | null>(null);
  const [pendingAttachmentId, setPendingAttachmentId] = useState<string | null>(null);
  const [uploadingAttachment, setUploadingAttachment] = useState(false);
  const [startingAudio, setStartingAudio] = useState(false);
  const [isRecording, setIsRecording] = useState(false);
  const [recordingMode, setRecordingMode] = useState<"hold" | "tap" | "idle">("idle");
  const [recordingElapsedMs, setRecordingElapsedMs] = useState(0);
  const audioRecorderRef = useRef<MediaRecorder | null>(null);
  const audioStreamRef = useRef<MediaStream | null>(null);
  const audioChunksRef = useRef<Blob[]>([]);
  const audioStartedAtRef = useRef(0);
  const audioGroupIdRef = useRef("");
  const audioGestureRef = useRef<{
    action: "start" | "stop";
    startedAt: number;
    released: boolean;
    durationMs: number;
  } | null>(null);
  const audioStartTokenRef = useRef(0);
  const audioDiscardRef = useRef(false);
  const isRecordingRef = useRef(false);
  const [liveSession, setLiveSession] = useState<LiveSessionInfo | null>(null);
  const [liveModalOpen, setLiveModalOpen] = useState(false);
  const [openingLive, setOpeningLive] = useState(false);
  const [deletingGroup, setDeletingGroup] = useState(false);
  const [pendingMembers, setPendingMembers] = useState<RosterMember[]>([]);
  const [activeMembers, setActiveMembers] = useState<RosterMember[]>([]);
  const [newOwnerId, setNewOwnerId] = useState("");
  const [mobileDrawer, setMobileDrawer] = useState<"groups" | "details" | null>(null);
  const [mobileChatOpen, setMobileChatOpen] = useState(false);
  const [showCreateGroup, setShowCreateGroup] = useState(false);
  const [mobileSearch, setMobileSearch] = useState("");
  const [mobileGroupFilter, setMobileGroupFilter] = useState<"all" | "public" | "private" | "joined">("all");
  const [activeGroupTab, setActiveGroupTab] = useState<"discussion" | "files" | "members">("discussion");
  const [groupFiles, setGroupFiles] = useState<CommunitySharedFile[]>([]);
  const [groupFilesLoading, setGroupFilesLoading] = useState(false);
  const [attachmentMenuOpen, setAttachmentMenuOpen] = useState(false);
  const [composerToast, setComposerToast] = useState("");
  const imageAttachmentInputRef = useRef<HTMLInputElement | null>(null);
  const pdfAttachmentInputRef = useRef<HTMLInputElement | null>(null);

  const membershipByGroup = useMemo(
    () => new Map(memberships.map((membership) => [membership.group_id, membership])),
    [memberships],
  );
  const selectedGroup = groups.find((group) => group.id === selectedGroupId) ?? null;
  const groupAttachments = groupFiles;
  useEffect(() => { setActiveGroupTab("discussion"); }, [selectedGroupId]);
  useEffect(() => {
    let cancelled = false;
    const loadAllGroupFiles = async () => {
      if (!selectedGroupId || !userId) {
        setGroupFiles([]);
        return;
      }
      setGroupFilesLoading(true);
      try {
        const collected: CommunitySharedFile[] = [];
        const pageSize = 500;
        for (let offset = 0; ; offset += pageSize) {
          const { data, error: filesError } = await supabase
            .from("community_messages")
            .select("id,created_at,community_message_attachments(id,original_filename,storage_path,mime_type,byte_size)")
            .eq("group_id", selectedGroupId)
            .is("session_id", null)
            .eq("type", "attachment")
            .is("deleted_at", null)
            .order("created_at", { ascending: false })
            .range(offset, offset + pageSize - 1);
          if (filesError) throw filesError;
          const rows = (data ?? []) as unknown as Array<{
            id: string;
            created_at: string;
            community_message_attachments?: CommunitySharedFile[] | null;
          }>;
          const messageIds = rows.map((row) => row.id);
          let hiddenIds = new Set<string>();
          if (messageIds.length) {
            const { data: hiddenRows, error: hiddenError } = await supabase
              .from("community_message_user_hides")
              .select("message_id")
              .eq("user_id", userId)
              .in("message_id", messageIds);
            if (hiddenError) throw hiddenError;
            hiddenIds = new Set((hiddenRows ?? []).map((row) => String(row.message_id)));
          }
          for (const row of rows) {
            if (hiddenIds.has(row.id)) continue;
            for (const attachment of row.community_message_attachments ?? []) {
              if (isCommunityImageMime(attachment.mime_type) || isCommunityPdfMime(attachment.mime_type)) {
                collected.push({ ...attachment, messageId: row.id, createdAt: row.created_at });
              }
            }
          }
          if (rows.length < pageSize) break;
        }
        if (!cancelled) setGroupFiles(collected);
      } catch (cause) {
        if (!cancelled) setError(cause instanceof Error ? cause.message : t.error);
      } finally {
        if (!cancelled) setGroupFilesLoading(false);
      }
    };
    void loadAllGroupFiles();
    return () => { cancelled = true; };
  }, [selectedGroupId, userId, t.error]);
  useEffect(() => {
    if (!composerToast) return;
    const timer = window.setTimeout(() => setComposerToast(""), 3200);
    return () => window.clearTimeout(timer);
  }, [composerToast]);
  const mobileFilteredGroups = groups.filter((group) => {
    const query = mobileSearch.trim().toLocaleLowerCase();
    const matchesSearch = !query || [group.name, group.description ?? "", t[group.subject]]
      .some((value) => value.toLocaleLowerCase().includes(query));
    const membership = membershipByGroup.get(group.id);
    const matchesFilter = mobileGroupFilter === "all"
      || (mobileGroupFilter === "public" && group.visibility === "public")
      || (mobileGroupFilter === "private" && group.visibility === "private")
      || (mobileGroupFilter === "joined" && membership?.status === "active");
    return matchesSearch && matchesFilter;
  });
  const selectedMembership = selectedGroup ? membershipByGroup.get(selectedGroup.id) ?? null : null;
  const isMember = selectedGroup?.deletion_state === "active" && selectedMembership?.status === "active";
  const isModerator = isMember && selectedMembership?.role === "owner_moderator";

  const loadCommunity = useCallback(async () => {
    if (!userId) {
      setGroups([]);
      setMemberships([]);
      setCourses([]);
      setSelectedGroupId("");
      setLoading(false);
      return;
    }

    setLoading(true);
    setError("");
    try {
      const [groupResult, membershipResult, preferenceResult, courseResult] = await Promise.all([
        supabase.from("community_groups")
          .select("id,name,description,visibility,subject,education_level,course_id,owner_id,created_at,deletion_state")
          .order("created_at", { ascending: false }).limit(100),
        supabase.from("community_members")
          .select("group_id,user_id,role,status").eq("user_id", userId),
        supabase.from("community_preferences")
          .select("user_id,education_level,subjects").eq("user_id", userId).maybeSingle(),
        supabase.from("courses")
          .select("id,name,category,level").eq("published", true).is("archived_at", null).order("name")
      ]);

      const failedResult = [groupResult, membershipResult, preferenceResult, courseResult]
        .find((result) => result.error);
      if (failedResult?.error) throw failedResult.error;

      const visibleGroups = (groupResult.data ?? []) as CommunityGroup[];
      const ownMemberships = (membershipResult.data ?? []) as Membership[];
      setGroups(visibleGroups);
      setMemberships(ownMemberships);
      setCourses((courseResult.data ?? []) as Course[]);

      if (preferenceResult.data) {
        setEducationLevel(preferenceResult.data.education_level as EducationLevel);
        setSubjects((preferenceResult.data.subjects ?? []) as Subject[]);
        setPreferencesReady(true);
        setShowPreferences(false);
      } else {
        setPreferencesReady(false);
        setShowPreferences(false);
      }

      setSelectedGroupId((current) => {
        if (current && visibleGroups.some((group) => group.id === current)) return current;
        const firstActive = ownMemberships.find((membership) => membership.status === "active");
        return firstActive?.group_id ?? visibleGroups[0]?.id ?? "";
      });
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : t.error);
    } finally {
      setLoading(false);
    }
  }, [userId, t.error]);

  const loadMessages = useCallback(async (groupId: string, merge = false) => {
    const requestSequence = ++messageLoadSequence.current;
    if (!userId) {
      setMessages([]);
      setHasMoreMessages(false);
      setLoadingMessages(false);
      return;
    }

    setLoadingMessages(true);
    setError("");
    try {
      const { rows, hasMore, cursor } = await fetchCommunityMessagePage(groupId, userId);
      if (
        requestSequence !== messageLoadSequence.current ||
        activeMessageGroupId.current !== groupId
      ) return;

      setMessages((previous) => merge ? mergeLatestCommunityPage(previous, rows) : rows);
      setHasMoreMessages((previous) => merge ? previous || hasMore : hasMore);
      setOlderMessageCursor((previous) => merge ? previous ?? cursor : cursor);
    } catch (cause) {
      if (requestSequence === messageLoadSequence.current) {
        setError(cause instanceof Error ? cause.message : t.error);
      }
    } finally {
      if (
        requestSequence === messageLoadSequence.current &&
        activeMessageGroupId.current === groupId
      ) setLoadingMessages(false);
    }
  }, [userId, t.error]);

  useEffect(() => {
    messagesRef.current = messages;
  }, [messages]);

  const loadMessageReadCounts = useCallback(async (groupId: string, messageIds: string[]) => {
    if (!userId || messageIds.length === 0) {
      setMessageReadCounts({});
      return;
    }
    try {
      const { data, error: readsError } = await supabase
        .from("community_message_reads")
        .select("message_id,user_id")
        .eq("group_id", groupId)
        .in("message_id", messageIds)
        .neq("user_id", userId);
      if (readsError) throw readsError;
      const counts: Record<string, number> = {};
      for (const row of (data ?? []) as CommunityMessageRead[]) {
        counts[row.message_id] = (counts[row.message_id] ?? 0) + 1;
      }
      setMessageReadCounts(counts);
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : t.error);
    } finally {
      // Keep the chat responsive; receipt counts are supplementary metadata.
    }
  }, [userId, t.error]);

  const openMessageReadDetails = useCallback(async (message: CommunityMessage) => {
    if (!userId || message.user_id !== userId || message.group_id !== selectedGroupId) return;
    setReadDetailsMessage(message);
    setReadDetails([]);
    setLoadingReadDetails(true);
    try {
      const { data, error: detailsError } = await supabase
        .from("community_message_reads")
        .select("user_id,read_at")
        .eq("group_id", message.group_id)
        .eq("message_id", message.id)
        .neq("user_id", userId)
        .order("read_at", { ascending: false });
      if (detailsError) throw detailsError;

      const receipts = (data ?? []) as { user_id: string; read_at: string }[];
      const readerIds = Array.from(new Set(receipts.map((receipt) => receipt.user_id)));
      const { data: readerProfiles, error: profilesError } = await supabase.rpc("get_community_message_authors", {
        p_group_id: message.group_id,
        p_user_ids: readerIds
      });
      if (profilesError) throw profilesError;

      const profilesById = new Map(
        ((readerProfiles ?? []) as { user_id: string; first_name: string | null; last_name: string | null }[])
          .map((person) => [person.user_id, { first_name: person.first_name, last_name: person.last_name }])
      );
      setReadDetails(receipts.map((receipt) => ({
        ...receipt,
        profiles: profilesById.get(receipt.user_id) ?? null
      })));
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : t.error);
      setReadDetails([]);
    } finally {
      setLoadingReadDetails(false);
    }
  }, [userId, selectedGroupId, t.error]);

  useEffect(() => {
    if (!selectedGroupId) {
      setMessageReadCounts({});
      return;
    }
    void loadMessageReadCounts(selectedGroupId, messages.map((message) => message.id));
  }, [selectedGroupId, messages, loadMessageReadCounts]);

  const markMessagesRead = useCallback(async (groupId: string, messageIds: string[]) => {
    if (!userId || messageIds.length === 0) return;
    const uniqueIds = Array.from(new Set(messageIds)).filter((id) => !observedReadMessageIds.current.has(id));
    if (uniqueIds.length === 0) return;
    uniqueIds.forEach((id) => observedReadMessageIds.current.add(id));
    try {
      const { data: existing, error: existingError } = await supabase
        .from("community_message_reads")
        .select("message_id")
        .eq("user_id", userId)
        .in("message_id", uniqueIds);
      if (existingError) throw existingError;
      const alreadyRead = new Set((existing ?? []).map((row) => row.message_id as string));
      const pending = uniqueIds
        .filter((id) => !alreadyRead.has(id))
        .map((messageId) => ({ group_id: groupId, message_id: messageId, user_id: userId }));
      if (pending.length > 0) {
        const { error: insertError } = await supabase.from("community_message_reads").insert(pending);
        if (insertError && insertError.code !== "23505") throw insertError;
      }
      await loadMessageReadCounts(groupId, messagesRef.current.map((message) => message.id));
    } catch (cause) {
      uniqueIds.forEach((id) => observedReadMessageIds.current.delete(id));
      setError(cause instanceof Error ? cause.message : t.error);
    } finally {
      // The observer may fire again after a failed insert; the IDs are released above.
    }
  }, [userId, loadMessageReadCounts, t.error]);

  useEffect(() => {
    if (!selectedGroupId || !isMember || !userId || !messageListRef.current) return;
    const root = messageListRef.current;
    const observer = new IntersectionObserver((entries) => {
      const visibleIds = entries
        .filter((entry) => entry.isIntersecting && entry.intersectionRatio >= 0.6)
        .map((entry) => (entry.target as HTMLElement).dataset.communityMessageId)
        .filter((id): id is string => Boolean(id));
      if (visibleIds.length > 0) void markMessagesRead(selectedGroupId, visibleIds);
    }, { root, threshold: [0.6] });

    root.querySelectorAll<HTMLElement>("[data-community-message-id]").forEach((element) => {
      const messageId = element.dataset.communityMessageId;
      const message = messages.find((item) => item.id === messageId);
      if (message && message.user_id !== userId && !observedReadMessageIds.current.has(message.id)) {
        observer.observe(element);
      }
    });
    return () => observer.disconnect();
  }, [messages, selectedGroupId, isMember, userId, markMessagesRead]);

  const loadOlderMessages = useCallback(async () => {
    const cursor = olderMessageCursor;
    if (
      !selectedGroupId ||
      !userId ||
      !cursor ||
      !hasMoreMessages ||
      loadingOlderMessages
    ) return;

    const groupId = selectedGroupId;
    const requestSequence = messageLoadSequence.current;
    setLoadingOlderMessages(true);
    setError("");
    try {
      const { rows, hasMore, cursor: nextCursor } = await fetchCommunityMessagePage(groupId, userId, cursor);
      if (
        requestSequence !== messageLoadSequence.current ||
        activeMessageGroupId.current !== groupId
      ) return;

      setMessages((previous) => {
        const unique = new Map(previous.map((message) => [message.id, message]));
        for (const message of rows) unique.set(message.id, message);
        return Array.from(unique.values()).sort(compareCommunityMessages);
      });
      setHasMoreMessages(hasMore);
      setOlderMessageCursor(nextCursor);
    } catch (cause) {
      if (requestSequence === messageLoadSequence.current) {
        setError(cause instanceof Error ? cause.message : t.error);
      }
    } finally {
      setLoadingOlderMessages(false);
    }
  }, [
    olderMessageCursor,
    selectedGroupId,
    userId,
    hasMoreMessages,
    loadingOlderMessages,
    t.error
  ]);

  const loadLiveSession = useCallback(async (groupId: string) => {
    try {
      const { data, error: liveError } = await supabase.from("live_sessions")
        .select("id,host_id,title,status,started_at")
        .eq("group_id", groupId).eq("status", "live")
        .order("started_at", { ascending: false }).limit(1).maybeSingle();
      if (liveError) throw liveError;
      setLiveSession(data as LiveSessionInfo | null);
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : t.error);
    } finally {
      // This read does not own a separate loading flag.
    }
  }, [t.error]);

  const loadRoster = useCallback(async (groupId: string) => {
    try {
      const [pendingResult, activeResult] = await Promise.all([
        supabase.from("community_members")
          .select("user_id,role,status,created_at,profiles!community_members_user_id_fkey(first_name,last_name)")
          .eq("group_id", groupId).eq("status", "pending").order("created_at"),
        supabase.from("community_members")
          .select("user_id,role,status,created_at,profiles!community_members_user_id_fkey(first_name,last_name)")
          .eq("group_id", groupId).eq("status", "active").order("created_at")
      ]);
      if (pendingResult.error) throw pendingResult.error;
      if (activeResult.error) throw activeResult.error;
      setPendingMembers((pendingResult.data ?? []) as unknown as RosterMember[]);
      setActiveMembers((activeResult.data ?? []) as unknown as RosterMember[]);
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : t.error);
    } finally {
      // The roster has no separate loading indicator; the panel remains usable.
    }
  }, [t.error]);

  useEffect(() => {
    if (authLoading) return;
    if (!userId) { setLoading(false); return; }
    void loadCommunity();
  }, [authLoading, userId, loadCommunity]);

  useEffect(() => {
    activeMessageGroupId.current = selectedGroupId;
    messageLoadSequence.current += 1;
    setMessages([]);
    setHasMoreMessages(false);
    setOlderMessageCursor(null);
    setMessageReadCounts({});
    observedReadMessageIds.current.clear();
    setLoadingMessages(false);
    setLoadingOlderMessages(false);
  }, [selectedGroupId]);

  useEffect(() => { setLiveModalOpen(false); }, [selectedGroupId]);

  useEffect(() => {
    setMessageMenu(null);
    setEditingMessageId(null);
    setEditingDraft("");
  }, [selectedGroupId]);

  useEffect(() => () => {
    if (longPressTimer.current) window.clearTimeout(longPressTimer.current);
  }, []);

  useEffect(() => {
    if (!mobileDrawer) return;
    const previousOverflow = document.body.style.overflow;
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === "Escape") setMobileDrawer(null);
    };
    document.body.style.overflow = "hidden";
    window.addEventListener("keydown", onKeyDown);
    return () => {
      document.body.style.overflow = previousOverflow;
      window.removeEventListener("keydown", onKeyDown);
    };
  }, [mobileDrawer]);

  useEffect(() => {
    if (!selectedGroupId || !isMember) {
      setLiveModalOpen(false);
      setMessages([]);
      setLiveSession(null);
      setPendingMembers([]);
      setActiveMembers([]);
      return;
    }
    void loadMessages(selectedGroupId);
    void loadLiveSession(selectedGroupId);
    if (isModerator) void loadRoster(selectedGroupId);

    const channel = supabase.channel("community-group-" + selectedGroupId)
      .on("postgres_changes", {
        event: "*", schema: "public", table: "community_messages",
        filter: "group_id=eq." + selectedGroupId
      }, async (payload) => {
        const row = payload.new as {
          id?: string;
          session_id?: string | null;
          deleted_at?: string | null;
          publication_status?: string;
        } | null;
        const oldRow = payload.old as { id?: string } | null;
        const messageId = row?.id ?? oldRow?.id;
        if (!messageId) return;

        if (
          payload.eventType === "DELETE" ||
          row?.session_id ||
          row?.deleted_at ||
          row?.publication_status === "pending" ||
          row?.publication_status === "failed"
        ) {
          setMessages((previous) => previous.filter((message) => message.id !== messageId));
          return;
        }
        if (!userId) return;

        try {
          const { data, error: refreshedError } = await supabase.from("community_messages")
            .select("id,group_id,session_id,user_id,type,content,created_at,edited_at,deleted_at,deleted_by,publication_status,community_message_attachments(id,original_filename,storage_path,mime_type,byte_size)")
            .eq("id", messageId)
            .maybeSingle();
          if (refreshedError) throw refreshedError;
          if (
            !data ||
            data.session_id ||
            data.deleted_at ||
            data.publication_status !== "published"
          ) {
            setMessages((previous) => previous.filter((message) => message.id !== messageId));
            return;
          }

          const [enrichedMessage] = await attachMessageAuthors(
            selectedGroupId,
            [data as unknown as CommunityMessage]
          );
          const { data: hiddenRow, error: hiddenError } = await supabase
            .from("community_message_user_hides")
            .select("message_id")
            .eq("user_id", userId)
            .eq("message_id", data.id)
            .maybeSingle();
          if (hiddenError) throw hiddenError;

          setMessages((previous) => {
            if (hiddenRow) return previous.filter((message) => message.id !== data.id);
            const next = new Map(previous.map((message) => [message.id, message]));
            next.set(data.id, enrichedMessage);
            return Array.from(next.values()).sort(compareCommunityMessages);
          });
        } catch (cause) {
          setError(cause instanceof Error ? cause.message : t.error);
        }
      })
      .on("postgres_changes", {
        event: "INSERT",
        schema: "public",
        table: "community_membership_revocations",
        filter: "user_id=eq." + userId
      }, (payload) => {
        const revocation = payload.new as { group_id?: string; user_id?: string } | null;
        if (
          !revocation ||
          revocation.user_id !== userId ||
          revocation.group_id !== selectedGroupId
        ) return;

        setLiveModalOpen(false);
        setMessages([]);
        setLiveSession(null);
        setPendingMembers([]);
        setActiveMembers([]);
        setMemberships((previous) => previous.filter((membership) => !(
          membership.group_id === selectedGroupId && membership.user_id === userId
        )));
        setSelectedGroupId("");
        setError(t.membershipRevoked);
      })
      .on("postgres_changes", {
        event: "INSERT", schema: "public", table: "community_message_reads",
        filter: "group_id=eq." + selectedGroupId
      }, () => {
        void loadMessageReadCounts(selectedGroupId, messagesRef.current.map((message) => message.id));
      })
      .on("postgres_changes", {
        event: "*", schema: "public", table: "live_sessions",
        filter: "group_id=eq." + selectedGroupId
      }, () => { void loadLiveSession(selectedGroupId); })
      .subscribe((status) => {
        // Reconcile the latest page after initial connection and every Realtime reconnect.
        if (status === "SUBSCRIBED") {
          void loadMessages(selectedGroupId, true);
          void loadMessageReadCounts(selectedGroupId, messagesRef.current.map((message) => message.id));
        }
      });

    return () => { void supabase.removeChannel(channel); };
  }, [selectedGroupId, isMember, isModerator, userId, loadMessages, loadLiveSession, loadRoster, loadMessageReadCounts]);

  const toggleSubject = (subject: Subject) => {
    setSubjects((current) => current.includes(subject)
      ? current.filter((item) => item !== subject)
      : current.length < 2 ? [...current, subject] : current);
  };

  const savePreferences = async (event: FormEvent) => {
    event.preventDefault();
    if (!userId || subjects.length !== 2) { setError(t.chooseTwo); return; }
    setSaving(true); setError(""); setNotice("");
    try {
      const { error: saveError } = await supabase.from("community_preferences").upsert({
        user_id: userId, education_level: educationLevel, subjects, updated_at: new Date().toISOString()
      }, { onConflict: "user_id" });
      if (saveError) throw saveError;
      setPreferencesReady(true);
      setShowPreferences(false);
      setNotice(t.saved);
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : t.error);
    } finally {
      setSaving(false);
    }
  };

  const createGroup = async (event: FormEvent) => {
    event.preventDefault();
    if (!userId || groupName.trim().length < 3) return;
    setCreatingGroup(true);
    setError("");
    setNotice("");
    try {
      const { data, error: createError } = await supabase
        .from("community_groups")
        .insert({
          name: groupName.trim(),
          description: groupDescription.trim(),
          visibility: groupVisibility,
          subject: groupSubject,
          education_level: groupLevel || null,
          course_id: courseId || null,
          owner_id: userId,
          created_by: userId,
        })
        .select("id")
        .maybeSingle();

      if (createError) throw createError;
      if (!data?.id) throw new Error("Group creation returned no identifier.");

      setGroupName("");
      setGroupDescription("");
      setCourseId("");
      setGroupLevel("");
      setShowCreateGroup(false);
      await loadCommunity();
      setSelectedGroupId(data.id);
      setNotice(t.groupCreated);
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : t.error);
    } finally {
      setCreatingGroup(false);
    }
  };

  const joinGroup = async (group: CommunityGroup) => {
    setError(""); setNotice("");
    setSaving(true);
    try {
      const { data, error: joinError } = await supabase.rpc("community_join_group", { p_group_id: group.id });
      if (joinError) throw joinError;
      await loadCommunity();
      setSelectedGroupId(group.id);
      setNotice(data === "requested" || data === "request_pending" ? t.requestedNotice : t.joinedNotice);
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : t.error);
    } finally {
      setSaving(false);
    }
  };

  const stopMessageLongPress = () => {
    if (longPressTimer.current) {
      window.clearTimeout(longPressTimer.current);
      longPressTimer.current = null;
    }
  };

  const startMessageLongPress = (message: CommunityMessage) => {
    stopMessageLongPress();
    if (message.deleted_at || editingMessageId === message.id) return;
    longPressTimer.current = window.setTimeout(() => {
      setMessageMenu(message);
      longPressTimer.current = null;
    }, 550);
  };

  const beginMessageEdit = (message: CommunityMessage) => {
    setEditingMessageId(message.id);
    setEditingDraft(message.content);
    setMessageMenu(null);
  };

  const saveMessageEdit = async (event: FormEvent) => {
    event.preventDefault();
    const content = editingDraft.trim();
    if (!editingMessageId || !content || !userId || messageActionBusy) return;
    setMessageActionBusy(true);
    setError("");
    try {
      const { error: editError } = await supabase.rpc("community_edit_message", {
        p_message_id: editingMessageId,
        p_content: content
      });
      if (editError) throw editError;
      setMessages((previous) => previous.map((message) => message.id === editingMessageId
        ? { ...message, content, edited_at: new Date().toISOString() }
        : message));
      setEditingMessageId(null);
      setEditingDraft("");
      setNotice(t.messageEdited);
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : t.error);
    } finally {
      setMessageActionBusy(false);
    }
  };

  const deleteMessageForMe = async (message: CommunityMessage) => {
    if (!userId || messageActionBusy) return;
    setMessageActionBusy(true);
    setError("");
    try {
      const { error: hideError } = await supabase.from("community_message_user_hides").insert({
        user_id: userId,
        message_id: message.id
      });
      if (hideError && hideError.code !== "23505") throw hideError;
      setMessages((previous) => previous.filter((item) => item.id !== message.id));
      setMessageMenu(null);
      setNotice(t.messageDeletedForMe);
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : t.error);
    } finally {
      setMessageActionBusy(false);
    }
  };

  const deleteMessageForEveryone = async (message: CommunityMessage) => {
    if (!userId || messageActionBusy) return;
    setMessageMenu(null);
    if (!window.confirm(t.confirmDeleteMessage)) return;
    setMessageActionBusy(true);
    setError("");
    try {
      const { data, error: deleteError } = await supabase.rpc("community_delete_message_everyone", {
        p_message_id: message.id
      });
      if (deleteError) throw deleteError;

      const storagePaths = Array.isArray(data?.storage_paths)
        ? (data.storage_paths as string[])
        : [];
      let cleanupFailed = false;
      if (storagePaths.length > 0) {
        const { error: storageError } = await supabase.storage
          .from("community-attachments")
          .remove(storagePaths);
        cleanupFailed = Boolean(storageError);
      }

      if (selectedGroupId) await loadMessages(selectedGroupId);
      setNotice(cleanupFailed ? t.deletedAttachmentCleanupPending : t.messageDeletedForEveryone);
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : t.error);
    } finally {
      setMessageActionBusy(false);
    }
  };

  const sendMessage = async (event?: FormEvent) => {
    event?.preventDefault();
    const content = messageDraft.trim();
    if (!content || content.length > 4000 || !userId || !selectedGroup || !isMember || sending) return;
    setSending(true);
    setError("");
    try {
      const { error: sendError } = await supabase.from("community_messages").insert({
        group_id: selectedGroup.id, user_id: userId, type: "text", content
      });
      if (sendError) throw sendError;
      setMessageDraft("");
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : t.error);
    } finally {
      setSending(false);
    }
  };

  const finalizeAttachment = async (attachmentId: string) => {
    setUploadingAttachment(true);
    setError("");
    try {
      const { error: finalizeError } = await supabase.functions.invoke("community-attachment-finalize", {
        body: { attachment_id: attachmentId }
      });
      if (finalizeError) throw finalizeError;
      setPendingAttachmentId(null);
      setAttachmentFile(null);
      // The finalize RPC publishes the message; the existing Realtime UPDATE
      // handler loads that single message. Avoid a second full 50-message refresh.
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : t.error);
    } finally {
      setUploadingAttachment(false);
    }
  };

  const uploadAttachment = async () => {
    if (!selectedGroup || !userId || !attachmentFile || uploadingAttachment) return;
    const allowed = ["image/jpeg", "image/png", "image/webp", "application/pdf"];
    if (!allowed.includes(attachmentFile.type) || attachmentFile.size < 1 || attachmentFile.size > 10 * 1024 * 1024) {
      setError("Format non pris en charge ou fichier supérieur à 10 Mo.");
      return;
    }

    setUploadingAttachment(true);
    setError("");
    let reservationId: string | null = null;

    try {
      const { data: reservation, error: reserveError } = await supabase.rpc("community_reserve_message_attachment", {
        p_group_id: selectedGroup.id,
        p_request_key: crypto.randomUUID(),
        p_filename: attachmentFile.name,
        p_mime_type: attachmentFile.type,
        p_byte_size: attachmentFile.size,
        p_caption: ""
      });
      if (reserveError) throw reserveError;
      if (!reservation?.attachment_id || !reservation?.storage_path) {
        throw new Error(t.error);
      }

      reservationId = reservation.attachment_id;
      setPendingAttachmentId(reservationId);
      await uploadCommunityFileResumable(attachmentFile, reservation.storage_path, () => {
        // Progress is kept local to the upload operation; the UI remains unchanged.
      });

      const { error: finalizeError } = await supabase.functions.invoke("community-attachment-finalize", {
        body: { attachment_id: reservationId }
      });
      if (finalizeError) throw finalizeError;

      setPendingAttachmentId(null);
      setAttachmentFile(null);
      if (selectedGroupId) await loadMessages(selectedGroupId);
    } catch (cause) {
      const message = cause instanceof Error ? cause.message : t.error;
      setError(message);
      if (reservationId) {
        try {
          const { error: cleanupError } = await supabase.rpc("community_fail_message_attachment", {
            p_attachment_id: reservationId
          });
          if (cleanupError) setError(message + " · Nettoyage à réessayer : " + cleanupError.message);
          else setPendingAttachmentId(null);
        } catch (cleanupCause) {
          setError(message + " · Nettoyage à réessayer : " + (cleanupCause instanceof Error ? cleanupCause.message : t.error));
        }
      }
    } finally {
      setUploadingAttachment(false);
    }
  };

  const uploadAudioBlob = async (
    blob: Blob,
    mimeType: string,
    groupId: string,
    durationMs: number
  ) => {
    setUploadingAttachment(true);
    setError("");

    try {
      if (!userId || !isCommunityAudioMime(mimeType)) {
        throw new Error(t.voiceUnsupported);
      }
      if (blob.size < 1 || blob.size > COMMUNITY_AUDIO_MAX_BYTES) {
        throw new Error(t.voiceTooLarge);
      }
      if (durationMs < 500) throw new Error(t.voiceTooShort);

      const extension = COMMUNITY_AUDIO_EXTENSIONS[mimeType];
      const filename = "voice-message-" + crypto.randomUUID() + "." + extension;
      const caption = t.voiceMessage + " · " + formatAudioDuration(durationMs);
      const { data: reservation, error: reserveError } = await supabase.rpc(
        "community_reserve_message_attachment",
        {
          p_group_id: groupId,
          p_request_key: crypto.randomUUID(),
          p_filename: filename,
          p_mime_type: mimeType,
          p_byte_size: blob.size,
          p_caption: caption
        }
      );

      if (reserveError) throw reserveError;
      if (!reservation?.attachment_id || !reservation?.storage_path) {
        throw new Error(t.error);
      }

      setPendingAttachmentId(reservation.attachment_id);
      const { error: uploadError } = await supabase.storage
        .from("community-attachments")
        .upload(reservation.storage_path, blob, {
          upsert: false,
          contentType: mimeType,
          cacheControl: "3600"
        });

      if (uploadError) {
        const { error: failError } = await supabase.rpc(
          "community_fail_message_attachment",
          { p_attachment_id: reservation.attachment_id }
        );
        if (failError) throw failError;
        setPendingAttachmentId(null);
        throw uploadError;
      }

      const { error: finalizeError } = await supabase.functions.invoke(
        "community-attachment-finalize",
        { body: { attachment_id: reservation.attachment_id } }
      );
      if (finalizeError) throw finalizeError;

      setPendingAttachmentId(null);
      if (selectedGroupId === groupId) await loadMessages(groupId);
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : t.error);
    } finally {
      setUploadingAttachment(false);
    }
  };

  const stopAudioRecording = useCallback(() => {
    const recorder = audioRecorderRef.current;
    if (!recorder || recorder.state === "inactive") return;
    try {
      recorder.stop();
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : t.error);
    }
  }, [t.error]);

  const cancelAudioRecording = () => {
    audioStartTokenRef.current += 1;
    audioGestureRef.current = null;
    audioDiscardRef.current = true;
    const recorder = audioRecorderRef.current;

    if (recorder && recorder.state !== "inactive") {
      try {
        recorder.stop();
      } catch {
        audioStreamRef.current?.getTracks().forEach((track) => track.stop());
        audioStreamRef.current = null;
        audioRecorderRef.current = null;
        isRecordingRef.current = false;
        setIsRecording(false);
      }
    } else {
      audioStreamRef.current?.getTracks().forEach((track) => track.stop());
      audioStreamRef.current = null;
      audioRecorderRef.current = null;
      isRecordingRef.current = false;
      setIsRecording(false);
      setRecordingMode("idle");
    }

    setStartingAudio(false);
  };

  const startAudioRecording = async () => {
    if (!selectedGroup || !isMember || !userId || isRecordingRef.current || startingAudio) return;

    const startToken = ++audioStartTokenRef.current;
    let stream: MediaStream | null = null;
    try {
      if (!window.isSecureContext || !navigator.mediaDevices?.getUserMedia || typeof MediaRecorder === "undefined") {
        throw new Error(t.voiceUnsupported);
      }

      // Request permission immediately inside the user's mic-button gesture.
      // Do this before React state updates so Android/Chrome can show its native prompt.
      const permissionRequest = navigator.mediaDevices.getUserMedia({ audio: true });
      setStartingAudio(true);
      setError("");
      audioDiscardRef.current = false;
      stream = await permissionRequest;

      if (startToken !== audioStartTokenRef.current) {
        stream.getTracks().forEach((track) => track.stop());
        return;
      }

      const mimeCandidates = [
        "audio/webm;codecs=opus",
        "audio/ogg;codecs=opus",
        "audio/mp4"
      ];
      const supportedMime = mimeCandidates.find((candidate) => {
        try { return MediaRecorder.isTypeSupported(candidate); }
        catch { return false; }
      });
      const recorder = supportedMime
        ? new MediaRecorder(stream, { mimeType: supportedMime })
        : new MediaRecorder(stream);
      const mimeType = (recorder.mimeType || supportedMime || "").split(";")[0].trim().toLowerCase();

      if (!isCommunityAudioMime(mimeType)) {
        stream.getTracks().forEach((track) => track.stop());
        throw new Error(t.voiceUnsupported);
      }

      audioStreamRef.current = stream;
      audioRecorderRef.current = recorder;
      audioChunksRef.current = [];
      audioStartedAtRef.current = Date.now();
      audioGroupIdRef.current = selectedGroup.id;

      recorder.ondataavailable = (event) => {
        if (event.data && event.data.size > 0) audioChunksRef.current.push(event.data);
      };
      recorder.onerror = () => {
        setError(t.error);
        audioDiscardRef.current = true;
        if (recorder.state !== "inactive") recorder.stop();
      };
      recorder.onstop = () => {
        const durationMs = Math.min(
          Date.now() - audioStartedAtRef.current,
          COMMUNITY_AUDIO_MAX_DURATION_MS
        );
        const audioBlob = new Blob(audioChunksRef.current, { type: mimeType });
        const groupId = audioGroupIdRef.current;

        audioStreamRef.current?.getTracks().forEach((track) => track.stop());
        audioStreamRef.current = null;
        audioRecorderRef.current = null;
        audioChunksRef.current = [];
        isRecordingRef.current = false;
        setIsRecording(false);
        setRecordingMode("idle");
        setRecordingElapsedMs(0);

        const discard = audioDiscardRef.current;
        audioDiscardRef.current = false;
        if (!discard) void uploadAudioBlob(audioBlob, mimeType, groupId, durationMs);
      };

      recorder.start(1000);
      isRecordingRef.current = true;
      setIsRecording(true);
      setRecordingMode(audioGestureRef.current ? "hold" : "tap");

      const releasedGesture = audioGestureRef.current;
      if (releasedGesture?.action === "start" && releasedGesture.released) {
        audioGestureRef.current = null;
        setRecordingMode("tap");
        if (releasedGesture.durationMs >= COMMUNITY_AUDIO_HOLD_THRESHOLD_MS) {
          stopAudioRecording();
        }
      }
    } catch (cause) {
      stream?.getTracks().forEach((track) => track.stop());
      audioStreamRef.current = null;
      audioRecorderRef.current = null;
      isRecordingRef.current = false;
      audioGestureRef.current = null;
      setIsRecording(false);
      setRecordingMode("idle");

      const errorName = cause instanceof DOMException ? cause.name : cause instanceof Error ? cause.name : "UnknownError";
      const errorMessage = cause instanceof Error ? cause.message : String(cause);
      const errorConstraint = cause instanceof DOMException && "constraint" in cause
        ? String((cause as DOMException & { constraint?: string }).constraint || "")
        : "";
      let permissionState = "unknown";
      try {
        if (navigator.permissions?.query) {
          const permission = await navigator.permissions.query({ name: "microphone" as PermissionName });
          permissionState = permission.state;
        }
      } catch {
        permissionState = "unsupported";
      }
      let audioInputCount = "unknown";
      try {
        if (navigator.mediaDevices?.enumerateDevices) {
          const devices = await navigator.mediaDevices.enumerateDevices();
          audioInputCount = String(devices.filter((device) => device.kind === "audioinput").length);
        }
      } catch {
        audioInputCount = "unavailable";
      }
      const diagnostics = [
        "name=" + errorName,
        "permission=" + permissionState,
        "audioInputs=" + audioInputCount,
        "secureContext=" + String(window.isSecureContext),
        errorConstraint ? "constraint=" + errorConstraint : "",
        errorMessage ? "detail=" + errorMessage : ""
      ].filter(Boolean).join(" · ");
      setError(
        (errorName === "NotAllowedError" || errorName === "SecurityError"
          ? t.voicePermissionError
          : cause instanceof Error ? cause.message : t.error) + " [" + diagnostics + "]"
      );
    } finally {
      if (startToken === audioStartTokenRef.current) setStartingAudio(false);
    }
  };

  const handleMicPointerDown = (event: PointerEvent<HTMLButtonElement>) => {
    if (event.button !== 0 || startingAudio || uploadingAttachment || sending) return;
    event.preventDefault();
    try { event.currentTarget.setPointerCapture(event.pointerId); } catch { /* Pointer capture is optional. */ }

    const action = isRecordingRef.current ? "stop" : "start";
    audioGestureRef.current = {
      action,
      startedAt: Date.now(),
      released: false,
      durationMs: 0
    };
    if (action === "start") void startAudioRecording();
  };

  const handleMicPointerUp = () => {
    const gesture = audioGestureRef.current;
    if (!gesture) return;

    gesture.released = true;
    gesture.durationMs = Date.now() - gesture.startedAt;

    if (gesture.action === "stop") {
      audioGestureRef.current = null;
      stopAudioRecording();
      return;
    }

    if (isRecordingRef.current) {
      audioGestureRef.current = null;
      setRecordingMode("tap");
      if (gesture.durationMs >= COMMUNITY_AUDIO_HOLD_THRESHOLD_MS) {
        stopAudioRecording();
      }
    }
  };

  const handleMicPointerCancel = () => {
    if (audioGestureRef.current?.action === "start") cancelAudioRecording();
    else audioGestureRef.current = null;
  };

  const openAttachment = async (storagePath: string) => {
    try {
      const signedUrl = await getCommunitySignedUrl(storagePath);
      window.open(signedUrl, "_blank", "noopener,noreferrer");
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : t.error);
    } finally {
      // Signed URLs are short-lived and are not retained in component state.
    }
  };

  const openLive = async (start: boolean) => {
    if (!selectedGroup || !userId || openingLive) return;
    setOpeningLive(true);
    setError("");
    try {
      if (start) {
        const { data: sessionId, error: startError } = await supabase.rpc("community_start_live_session", {
          p_group_id: selectedGroup.id,
          p_title: t.titleLive + " — " + selectedGroup.name
        });
        if (startError) throw startError;
        if (!sessionId) throw new Error(t.sessionError);

        const { data: sessionData, error: sessionError } = await supabase.from("live_sessions")
          .select("id,host_id,title,status,started_at")
          .eq("id", sessionId)
          .maybeSingle();
        if (sessionError) throw sessionError;
        if (!sessionData) throw new Error(t.sessionError);
        setLiveSession(sessionData as LiveSessionInfo);
      } else if (liveSession) {
        const { error: joinError } = await supabase.rpc("community_join_live_session", {
          p_session_id: liveSession.id
        });
        if (joinError) throw joinError;
      } else {
        throw new Error(t.sessionError);
      }

      setLiveModalOpen(true);
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : t.sessionError);
    } finally {
      setOpeningLive(false);
    }
  };

  const moderate = async (targetUserId: string, action: "approve" | "reject" | "block" | "remove") => {
    if (!selectedGroup || saving) return;
    setSaving(true);
    setError("");
    try {
      const { error: moderationError } = await supabase.rpc("community_review_membership", {
        p_group_id: selectedGroup.id, p_user_id: targetUserId, p_action: action
      });
      if (moderationError) throw moderationError;
      await loadRoster(selectedGroup.id);
      await loadCommunity();
      setNotice(t.moderationDone);
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : t.error);
    } finally {
      setSaving(false);
    }
  };

  const deleteGroup = async () => {
    if (!selectedGroup || deletingGroup || (selectedGroup.owner_id !== userId && profile?.role !== "admin")) return;
    if (!window.confirm(t.deleteConfirm)) return;
    setDeletingGroup(true);
    setError("");
    setNotice("");
    try {
      const { error: deleteError } = await supabase.functions.invoke("community-delete-group", {
        body: { group_id: selectedGroup.id }
      });
      if (deleteError) throw deleteError;
      setNotice(t.deleted);
      setLiveModalOpen(false);
      setSelectedGroupId("");
      await loadCommunity();
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : t.error);
    } finally {
      setDeletingGroup(false);
    }
  };

  const transferOwnership = async () => {
    if (!selectedGroup || !newOwnerId || saving || !window.confirm(t.transferConfirm)) return;
    setSaving(true);
    setError("");
    try {
      const { error: transferError } = await supabase.rpc("community_transfer_ownership", {
        p_group_id: selectedGroup.id, p_new_owner_id: newOwnerId
      });
      if (transferError) throw transferError;
      setNewOwnerId("");
      await loadCommunity();
      await loadRoster(selectedGroup.id);
      setNotice(t.transferred);
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : t.error);
    } finally {
      setSaving(false);
    }
  };


  useEffect(() => {
    if (!isRecording) return;
    const timer = window.setInterval(() => {
      const elapsed = Date.now() - audioStartedAtRef.current;
      setRecordingElapsedMs(Math.min(elapsed, COMMUNITY_AUDIO_MAX_DURATION_MS));
      if (elapsed >= COMMUNITY_AUDIO_MAX_DURATION_MS) stopAudioRecording();
    }, 250);
    return () => window.clearInterval(timer);
  }, [isRecording, stopAudioRecording]);

  useEffect(() => () => {
    audioStartTokenRef.current += 1;
    const recorder = audioRecorderRef.current;
    if (recorder && recorder.state !== "inactive") {
      audioDiscardRef.current = true;
      try { recorder.stop(); } catch { /* Stream tracks are stopped below. */ }
    }
    audioStreamRef.current?.getTracks().forEach((track) => track.stop());
  }, []);

  if (authLoading || loading) return <section className={"community-page wrap" + (mobileChatOpen ? " mobile-chat-open" : "") + (showCreateGroup ? " show-create-group" : "")}><p>{t.loading}</p></section>;
  if (!userId) return <Navigate to="/connexion" replace state={{ from: "/community" }} />;

  return (
    <section className={"community-page wrap" + (mobileChatOpen ? " mobile-chat-open" : "") + (showCreateGroup ? " show-create-group" : "") + (showPreferences ? " show-preferences" : "")}>
      <header className="community-hero">
        <div>
          <p className="community-eyebrow">{t.eyebrow}</p>
          <h1>{t.title}</h1>
          <p className="community-intro">{t.intro}</p>
        </div>
        <div className="community-hero-actions">
          <button className="community-button secondary community-profile-entry" type="button" onClick={() => setShowPreferences(true)}>{t.profile}</button>
          <div className="community-hero-mark" aria-hidden="true">🌍</div>
        </div>
      </header>

      {error && <div className="community-alert error" role="alert">{error}</div>}
      {notice && <div className="community-alert success" role="status">{notice}</div>}

      {!preferencesReady && !showPreferences && (
        <section className="community-preferences-prompt" aria-live="polite">
          <span>{t.profileSaved}</span>
        </section>
      )}

      {showPreferences && (
        <section className="community-panel community-preferences">
          <div className="community-section-heading">
            <div><p className="community-eyebrow">{t.profile}</p><p className="community-muted">{t.profileSaved}</p></div>
            {preferencesReady
              ? <button className="community-link-button" type="button" onClick={() => setShowPreferences(false)} aria-label={t.closePanel}>×</button>
              : <button className="community-link-button community-mobile-preferences-close" type="button" onClick={() => setShowPreferences(false)} aria-label={t.closePanel}>×</button>}
          </div>
          <form onSubmit={savePreferences} className="community-form">
            <label>{t.level}
              <select value={educationLevel} onChange={(event) => setEducationLevel(event.target.value as EducationLevel)}>
                {levelKeys.map((level) => <option key={level} value={level}>{t[level]}</option>)}
              </select>
            </label>
            <fieldset className="community-subjects">
              <legend>{t.subjects} ({subjects.length}/2)</legend>
              <div className="community-subject-grid">
                {subjectKeys.map((subject) => (
                  <label key={subject} className={"community-subject-option" + (subjects.includes(subject) ? " selected" : "")}>
                    <input type="checkbox" checked={subjects.includes(subject)} onChange={() => toggleSubject(subject)} />
                    <span>{t[subject]}</span>
                  </label>
                ))}
              </div>
            </fieldset>
            <button className="community-button primary" type="submit" disabled={saving || subjects.length !== 2}>
              {saving ? "…" : t.save}
            </button>
          </form>
        </section>
      )}
      {showPreferences && <button className="community-preferences-backdrop" type="button" aria-label={t.closePanel} onClick={() => setShowPreferences(false)} />}

      <div className="community-layout">
        <aside className={"community-sidebar" + (mobileDrawer === "groups" ? " is-open" : "")} id="community-group-sidebar" aria-label={t.groupsPanel}>
          <section className="community-panel">
            <div className="community-section-heading">
              <h2>{t.discover}</h2><span className="community-count">{groups.length}</span>
            </div>
            <div className="community-mobile-search">
              <span aria-hidden="true">⌕</span>
              <input value={mobileSearch} onChange={(event) => setMobileSearch(event.target.value)} placeholder={language === "fr" ? "Rechercher un groupe" : language === "pt" ? "Pesquisar grupos" : language === "es" ? "Buscar grupos" : "Search groups"} aria-label={language === "fr" ? "Rechercher un groupe" : "Search groups"} />
            </div>
            <div className="community-mobile-filters" role="group" aria-label={language === "fr" ? "Filtres des groupes" : "Group filters"}>
              {([
                ["all", language === "fr" ? "Tous" : language === "pt" ? "Todos" : language === "es" ? "Todos" : "All"],
                ["public", language === "fr" ? "Publics" : language === "pt" ? "Públicos" : language === "es" ? "Públicos" : "Public"],
                ["private", language === "fr" ? "Privés" : language === "pt" ? "Privados" : language === "es" ? "Privados" : "Private"],
                ["joined", language === "fr" ? "Mes groupes" : language === "pt" ? "Meus grupos" : language === "es" ? "Mis grupos" : "Joined"],
              ] as const).map(([value, label]) => (
                <button key={value} type="button" className={mobileGroupFilter === value ? "active" : ""} onClick={() => setMobileGroupFilter(value)}>{label}</button>
              ))}
            </div>
            <button className="community-button primary community-mobile-create" type="button" onClick={() => setShowCreateGroup(true)}>{t.create}</button>
            {mobileFilteredGroups.length === 0 ? <p className="community-muted">{groups.length === 0 ? t.groupsEmpty : (language === "fr" ? "Aucun groupe ne correspond à cette recherche." : "No groups match this search.")}</p> : (
              <div className="community-group-list">
                {mobileFilteredGroups.map((group) => {
                  const membership = membershipByGroup.get(group.id);
                  const active = group.deletion_state === "active" && membership?.status === "active";
                  return (
                    <article key={group.id} className={"community-group-item" + (selectedGroupId === group.id ? " active" : "")}>
                      <button className="community-group-select" type="button" onClick={() => { setSelectedGroupId(group.id); setMobileDrawer(null); setMobileChatOpen(true); }}>
                        <span className="community-group-icon">✦</span>
                        <span className="community-group-copy">
                          <strong>{group.name}</strong>
                          <small>{t[group.subject]} · {group.visibility === "private" ? t.privateLabel : t.publicLabel}</small>
                        </span>
                      </button>
                      {group.deletion_state === "deleting"
                        ? <span className="community-status pending">{t.deleting}</span>
                        : active
                        ? <span className="community-status">{membership?.role === "owner_moderator" ? t.owner : t.joined}</span>
                        : membership?.status === "pending"
                          ? <span className="community-status pending">{t.pending}</span>
                          : membership?.status === "blocked"
                            ? <span className="community-status blocked">{t.blocked}</span>
                            : <button className="community-small-button" type="button" onClick={() => void joinGroup(group)}>
                                {group.visibility === "private" ? t.request : t.join}
                              </button>}
                    </article>
                  );
                })}
              </div>
            )}
          </section>

          <section className="community-panel community-create-panel">
            <div className="community-section-heading"><h2>{t.create}</h2><button className="community-link-button community-create-close" type="button" onClick={() => setShowCreateGroup(false)} aria-label={t.closePanel}>×</button></div>
            <form onSubmit={createGroup} className="community-form">
              <label>{t.groupName}<input value={groupName} onChange={(event) => setGroupName(event.target.value)} minLength={3} maxLength={80} required /></label>
              <label>{t.description}<textarea value={groupDescription} onChange={(event) => setGroupDescription(event.target.value)} maxLength={2000} rows={3} /></label>
              <label>{t.visibility}
                <select value={groupVisibility} onChange={(event) => setGroupVisibility(event.target.value as "public" | "private")}>
                  <option value="public">{t.public}</option><option value="private">{t.private}</option>
                </select>
              </label>
              <label>{t.subject}
                <select value={groupSubject} onChange={(event) => setGroupSubject(event.target.value as GroupSubject)}>
                  <option value="general">{t.general}</option>
                  {subjectKeys.map((subject) => <option key={subject} value={subject}>{t[subject]}</option>)}
                </select>
              </label>
              <label>{t.level}
                <select value={groupLevel} onChange={(event) => setGroupLevel(event.target.value as EducationLevel | "")}>
                  <option value="">—</option>{levelKeys.map((level) => <option key={level} value={level}>{t[level]}</option>)}
                </select>
              </label>
              <label>{t.linkedCourse}
                <select value={courseId} onChange={(event) => setCourseId(event.target.value)}>
                  <option value="">{t.noCourse}</option>
                  {courses.map((course) => <option key={course.id} value={course.id}>{course.name}</option>)}
                </select>
              </label>
              <button className="community-button primary" type="submit" disabled={creatingGroup || groupName.trim().length < 3}>
                {creatingGroup ? "…" : t.createButton}
              </button>
            </form>
          </section>
        </aside>
        {!mobileChatOpen && <nav className="community-mobile-bottom-nav" aria-label={language === "fr" ? "Navigation communautaire" : "Community navigation"}>
          <button type="button" className="active" onClick={() => { setMobileChatOpen(false); setShowPreferences(false); }}>{language === "fr" ? "Groupes" : language === "pt" ? "Grupos" : language === "es" ? "Grupos" : "Groups"}</button>
          <button type="button" onClick={() => setShowPreferences(true)}>{language === "fr" ? "Mon parcours" : language === "pt" ? "Meu perfil" : language === "es" ? "Mi perfil" : "My profile"}</button>
        </nav>}
        {showCreateGroup && <button className="community-create-backdrop" type="button" aria-label={t.closePanel} onClick={() => setShowCreateGroup(false)} />}
        <main className="community-main">
          <div className="community-mobile-toolbar" aria-label={t.groupsPanel}>
            <button
              className="community-mobile-nav-button"
              type="button"
              aria-controls="community-group-sidebar"
              aria-expanded={mobileDrawer === "groups"}
              onClick={() => setMobileDrawer((current) => current === "groups" ? null : "groups")}
            >
              <span aria-hidden="true">☰</span>{t.groupsPanel}
            </button>
            {(selectedGroup?.owner_id === userId || profile?.role === "admin" || isModerator) && (
              <button
                className="community-mobile-nav-button community-admin-gear"
                type="button"
                aria-controls="community-group-details"
                aria-expanded={mobileDrawer === "details"}
                aria-label={t.detailsPanel}
                onClick={() => setMobileDrawer((current) => current === "details" ? null : "details")}
              >
                <span aria-hidden="true">⚙</span>
              </button>
            )}
          </div>

          {!selectedGroup ? (
            <section className="community-panel community-empty"><span>🌱</span><p>{t.noGroups}</p></section>
          ) : selectedGroup.deletion_state === "deleting" ? (
            <section className="community-panel community-empty">
              <span>🧹</span><h2>{selectedGroup.name}</h2><p>{t.deleting}</p>
              {(selectedGroup.owner_id === userId || profile?.role === "admin") && <button className="community-button primary" type="button" disabled={deletingGroup} onClick={() => void deleteGroup()}>{deletingGroup ? t.uploading : t.retryDeletion}</button>}
            </section>
          ) : !isMember ? (
            <section className="community-panel community-empty">
              <span>🔒</span><h2>{selectedGroup.name}</h2>
              <p>{selectedGroup.description}</p>
              <p className="community-muted">{selectedGroup.visibility === "private" ? t.privateLabel : t.publicLabel}</p>
              {membershipByGroup.get(selectedGroup.id)?.status === "pending"
                ? <span className="community-status pending">{t.pending}</span>
                : membershipByGroup.get(selectedGroup.id)?.status === "blocked"
                  ? <span className="community-status blocked">{t.blocked}</span>
                  : <button className="community-button primary" type="button" onClick={() => void joinGroup(selectedGroup)}>
                      {selectedGroup.visibility === "private" ? t.request : t.join}
                    </button>}
            </section>
          ) : (
            <>
              <section className="community-panel community-group-header">
                <button className="community-back-button" type="button" onClick={() => setMobileChatOpen(false)} aria-label={t.groupsPanel}>‹</button>
                <div>
                  <p className="community-eyebrow">{selectedGroup.visibility === "private" ? t.privateLabel : t.publicLabel}</p>
                  <h2>{selectedGroup.name}</h2>
                  <p className="community-muted">{selectedGroup.description || t[selectedGroup.subject]}</p>
                  {selectedGroup.course_id && <span className="community-course-tag">{t.course}: {courses.find((course) => course.id === selectedGroup.course_id)?.name ?? selectedGroup.course_id.slice(0, 8)}</span>}
                </div>
                <div className="community-live-actions">
                  {(selectedGroup.owner_id === userId || profile?.role === "admin") && (
                    <button className="community-admin-gear" type="button" aria-label={t.detailsPanel} title={t.detailsPanel} onClick={() => setMobileDrawer("details")}>⚙</button>
                  )}
                  {liveSession
                    ? <button className="community-button live" type="button" disabled={openingLive} onClick={() => void openLive(false)}>{t.joinLive}</button>
                    : isModerator
                      ? <button className="community-button live" type="button" disabled={openingLive} onClick={() => void openLive(true)}>{t.startLive}</button>
                      : <span className="community-muted">{t.noLive}</span>}
                  
                </div>
              </section>

              <nav className="community-group-tabs" role="tablist" aria-label={t.groupInformation}>
                <button type="button" role="tab" aria-selected={activeGroupTab === "discussion"} className={activeGroupTab === "discussion" ? "active" : ""} onClick={() => setActiveGroupTab("discussion")}>{language === "fr" ? "Discussion" : language === "pt" ? "Conversa" : language === "es" ? "Conversación" : "Discussion"}</button>
                <button type="button" role="tab" aria-selected={activeGroupTab === "files"} className={activeGroupTab === "files" ? "active" : ""} onClick={() => setActiveGroupTab("files")}>{language === "fr" ? "Fichiers" : language === "pt" ? "Ficheiros" : language === "es" ? "Archivos" : "Files"} <span>({groupAttachments.length})</span></button>
                <button type="button" role="tab" aria-selected={activeGroupTab === "members"} className={activeGroupTab === "members" ? "active" : ""} onClick={() => setActiveGroupTab("members")}>{t.members} <span>({activeMembers.length})</span></button>
              </nav>
              {activeGroupTab === "discussion" ? (
              <section className="community-panel community-chat">
                <div className="community-section-heading">
                  <h2>{t.chat}</h2><span className="community-count">{messages.length}</span>
                </div>
                <div className="community-message-list" aria-live="polite" ref={messageListRef}>
                  {hasMoreMessages && (
                    <button
                      className="community-small-button community-history-load"
                      type="button"
                      onClick={() => void loadOlderMessages()}
                      disabled={loadingOlderMessages || loadingMessages}
                    >
                      {loadingOlderMessages
                        ? t.uploading
                        : language === "fr"
                          ? "Charger les messages précédents"
                          : language === "pt"
                            ? "Carregar mensagens anteriores"
                            : language === "es"
                              ? "Cargar mensajes anteriores"
                              : "Load earlier messages"}
                    </button>
                  )}
                  {messages.length === 0
                    ? <p className="community-muted">{loadingMessages ? t.loading : t.noMessages}</p>
                    : messages.map((message) => (
                    <article
                      className={"community-message" + (message.user_id === userId ? " mine" : "") + (message.deleted_at ? " deleted" : "")}
                      key={message.id}
                      data-community-message-id={message.id}
                      onTouchStart={() => startMessageLongPress(message)}
                      onTouchEnd={stopMessageLongPress}
                      onTouchMove={stopMessageLongPress}
                      onTouchCancel={stopMessageLongPress}
                    >
                      <div className="community-message-author">
                        <span className="community-avatar" aria-hidden="true">
                          <span>{avatarInitials(message.profiles)}</span>
                          {safeAvatarUrl(message.profiles?.avatar_url) && (
                            <img
                              src={safeAvatarUrl(message.profiles?.avatar_url) ?? undefined}
                              alt=""
                              loading="lazy"
                              onError={(event) => { event.currentTarget.style.display = "none"; }}
                            />
                          )}
                        </span>
                        <strong>{displayPerson(message.profiles)}</strong>
                      </div>
                      {editingMessageId === message.id ? (
                        <form className="community-edit-message-form" onSubmit={(event) => void saveMessageEdit(event)}>
                          <textarea
                            value={editingDraft}
                            onChange={(event) => setEditingDraft(event.target.value)}
                            maxLength={4000}
                            autoFocus
                            aria-label={t.editMessage}
                          />
                          <div>
                            <button className="community-small-button" type="submit" disabled={messageActionBusy || !editingDraft.trim()}>{messageActionBusy ? t.uploading : t.saveEdit}</button>
                            <button className="community-small-button" type="button" onClick={() => { setEditingMessageId(null); setEditingDraft(""); }}>{t.cancel}</button>
                          </div>
                        </form>
                      ) : message.deleted_at ? (
                        <p className="community-message-deleted">{t.deletedMessage}</p>
                      ) : message.type === "attachment" && message.community_message_attachments?.[0] && isCommunityAudioMime(message.community_message_attachments[0].mime_type) ? (
                        <CommunityAudioPlayer
                          storagePath={message.community_message_attachments[0].storage_path}
                          label={message.content}
                          unavailableLabel={language === "fr" ? "Audio indisponible" : language === "pt" ? "Áudio indisponível" : language === "es" ? "Audio no disponible" : "Audio unavailable"}
                        />
                      ) : message.type === "attachment" && message.community_message_attachments?.[0] ? (
                        <CommunityAttachmentPreview
                          attachment={message.community_message_attachments[0]}
                          imageLabel={t.imageAttachment}
                          pdfLabel={t.pdfAttachment}
                          fileLabel={t.fileAttachment}
                          openLabel={t.openAttachment}
                          onOpen={() => void openAttachment(message.community_message_attachments![0].storage_path)}
                        />
                      ) : <p>{message.content}</p>}
                      {message.edited_at && !message.deleted_at && <small className="community-message-edited">{t.editedTag}</small>}
                      <time>{new Date(message.created_at).toLocaleTimeString(language === "fr" ? "fr-FR" : language === "pt" ? "pt-PT" : language === "es" ? "es-ES" : "en-GB", { hour: "2-digit", minute: "2-digit" })}</time>
                      {message.user_id === userId && (
                        <button
                          className="community-message-read-status community-message-read-trigger"
                          type="button"
                          aria-label={t.readByTitle}
                          aria-haspopup="dialog"
                          onClick={() => void openMessageReadDetails(message)}
                        >
                          <span
                            className={"community-read-checks" + (messageReadCounts[message.id] ? " is-read" : "")}
                            aria-hidden="true"
                          >
                            ✓✓
                          </span>
                          {messageReadCounts[message.id] > 0 && (
                            <span className="community-message-read-count">
                              {t.readByMembers.replace("{count}", String(messageReadCounts[message.id]))}
                            </span>
                          )}
                          {!messageReadCounts[message.id] && (
                            <span className="community-message-read-count">{t.sentStatus}</span>
                          )}
                        </button>
                      )}
                    </article>
                  ))}
                </div>
                {attachmentFile && (
                  <div className="community-composer-file">
                    <span>{attachmentFile.name}</span>
                    <button type="button" disabled={uploadingAttachment} onClick={() => void uploadAttachment()}>{uploadingAttachment ? t.uploading : t.attach}</button>
                    <button type="button" disabled={uploadingAttachment} aria-label={t.cancel} onClick={() => setAttachmentFile(null)}>×</button>
                  </div>
                )}
                {pendingAttachmentId && <button className="community-small-button" type="button" disabled={uploadingAttachment} onClick={() => void finalizeAttachment(pendingAttachmentId)}>{t.retryUpload}</button>}
                {isRecording && (
                  <div className="community-recording-status">
                    <span className="community-recording-dot" />
                    {t.voiceRecording} · {formatAudioDuration(recordingElapsedMs)}
                    <button type="button" onClick={cancelAudioRecording}>{t.cancel}</button>
                  </div>
                )}
                <form className="community-message-form community-composer" onSubmit={(event) => void sendMessage(event)}>
                  <div className="community-composer-plus-wrap">
                    <button className="community-composer-plus" type="button" aria-label={t.attach} aria-expanded={attachmentMenuOpen} onClick={() => setAttachmentMenuOpen((value) => !value)}>+</button>
                    {attachmentMenuOpen && (
                      <div className="community-composer-menu">
                        <button type="button" onClick={() => imageAttachmentInputRef.current?.click()}>🖼 {t.imageAttachment}</button>
                        <button type="button" onClick={() => pdfAttachmentInputRef.current?.click()}>📄 {t.pdfAttachment}</button>
                      </div>
                    )}
                    <input ref={imageAttachmentInputRef} type="file" accept="image/jpeg,image/png,image/webp" hidden onChange={(event) => {
                      const file = event.target.files?.[0] ?? null;
                      if (file && file.size > COMMUNITY_AUDIO_MAX_BYTES) setComposerToast(language === "fr" ? "Fichier supérieur à 10 Mo." : "File exceeds 10 MB.");
                      else if (file) setAttachmentFile(file);
                      setAttachmentMenuOpen(false);
                      event.currentTarget.value = "";
                    }} />
                    <input ref={pdfAttachmentInputRef} type="file" accept="application/pdf" hidden onChange={(event) => {
                      const file = event.target.files?.[0] ?? null;
                      if (file && file.size > COMMUNITY_AUDIO_MAX_BYTES) setComposerToast(language === "fr" ? "Fichier supérieur à 10 Mo." : "File exceeds 10 MB.");
                      else if (file) setAttachmentFile(file);
                      setAttachmentMenuOpen(false);
                      event.currentTarget.value = "";
                    }} />
                  </div>
                  <input value={messageDraft} onChange={(event) => setMessageDraft(event.target.value)} maxLength={4000} placeholder={t.messagePlaceholder} aria-label={t.messagePlaceholder} />
                  {messageDraft.trim() ? (
                    <button className="community-composer-send" type="submit" aria-label={t.send} disabled={sending || uploadingAttachment}>➤</button>
                  ) : (
                    <button
                      className={"community-composer-mic" + (isRecording ? " is-recording" : "")}
                      type="button"
                      disabled={!selectedGroup || !isMember || sending || uploadingAttachment}
                      aria-label={isRecording ? t.voiceStopLabel : t.voiceRecordLabel}
                      aria-pressed={isRecording}
                      onPointerDown={handleMicPointerDown}
                      onPointerUp={handleMicPointerUp}
                      onPointerCancel={handleMicPointerCancel}
                      onContextMenu={(event) => event.preventDefault()}
                      onClick={(event) => {
                        if (event.detail !== 0) return;
                        if (isRecordingRef.current) stopAudioRecording();
                        else void startAudioRecording();
                      }}
                    >
                      {isRecording ? "■" : "🎙"}
                    </button>
                  )}
                </form>
                {composerToast && <div className="community-composer-toast" role="status">{composerToast}</div>}
                <div className="community-composer-upload-status">
                  {startingAudio ? t.voiceStarting : uploadingAttachment ? t.voiceSending : ""}
                </div>
              </section>
              ) : activeGroupTab === "files" ? (
                <section className="community-panel community-tab-panel">
                  <div className="community-section-heading"><h2>{language === "fr" ? "Fichiers partagés" : "Shared files"}</h2><span className="community-count">{groupAttachments.length}</span></div>
                  {groupFilesLoading ? <p className="community-muted">{t.loading}</p> : groupAttachments.length === 0 ? <p className="community-muted">{language === "fr" ? "Aucun fichier partagé." : "No shared files yet."}</p> : (
                    <div className="community-files-grid">
                      {groupAttachments.map((attachment) => (
                        <div key={attachment.id} className="community-file-entry">
                          <CommunityAttachmentPreview
                            attachment={attachment}
                            imageLabel={t.imageAttachment}
                            pdfLabel={t.pdfAttachment}
                            fileLabel={t.fileAttachment}
                            openLabel={t.openAttachment}
                            onOpen={() => void openAttachment(attachment.storage_path)}
                          />
                          <small>{new Date(attachment.createdAt).toLocaleDateString()}</small>
                        </div>
                      ))}
                    </div>
                  )}
                </section>
              ) : (
                <section className="community-panel community-tab-panel">
                  <div className="community-section-heading"><h2>{t.activeMembers}</h2><span className="community-count">{activeMembers.length}</span></div>
                  <div className="community-members-grid">
                    {activeMembers.map((member) => (
                      <div className="community-roster-row" key={member.user_id}>
                        <span>{displayPerson(member.profiles)}{member.role === "owner_moderator" ? " · " + t.owner : ""}</span>
                        {member.role === "member" && isModerator && <button className="community-small-button danger" type="button" onClick={() => void moderate(member.user_id, "remove")}>×</button>}
                      </div>
                    ))}
                  </div>
                </section>
              )}
            </>
          )}

        </main>

        <aside
          className={"community-details" + (mobileDrawer === "details" ? " is-open" : "")}
          id="community-group-details"
          aria-label={t.detailsPanel}
        >
          <div className="community-details-heading">
            <h2>{t.detailsPanel}</h2>
            <button className="community-link-button" type="button" onClick={() => setMobileDrawer(null)} aria-label={t.closePanel}>×</button>
          </div>
          <section className="community-panel community-info">
            <div className="community-section-heading"><h2>{t.groupInformation}</h2></div>
            {selectedGroup ? (
              <>
                <h3>{selectedGroup.name}</h3>
                <p className="community-muted">{selectedGroup.description || t[selectedGroup.subject]}</p>
                <dl className="community-info-meta">
                  <div><dt>{t.subject}</dt><dd>{t[selectedGroup.subject]}</dd></div>
                  <div><dt>{t.visibility}</dt><dd>{selectedGroup.visibility === "private" ? t.privateLabel : t.publicLabel}</dd></div>
                  {selectedGroup.education_level && (
                    <div><dt>{t.level}</dt><dd>{t[selectedGroup.education_level]}</dd></div>
                  )}
                  {selectedGroup.course_id && (
                    <div>
                      <dt>{t.linkedCourse}</dt>
                      <dd>{courses.find((course) => course.id === selectedGroup.course_id)?.name ?? selectedGroup.course_id.slice(0, 8)}</dd>
                    </div>
                  )}
                </dl>
              </>
            ) : <p className="community-muted">{t.noGroups}</p>}
          </section>
          {(selectedGroup?.owner_id === userId || profile?.role === "admin") && (
            <section className="community-panel community-owner-actions">
              <div className="community-section-heading"><h2>⚙ {language === "fr" ? "Administration" : "Administration"}</h2></div>
              <button className="community-button secondary" type="button" disabled={deletingGroup} onClick={() => {
                if (window.confirm(t.deleteConfirm)) void deleteGroup();
              }}>{deletingGroup ? t.uploading : t.deleteGroup}</button>
            </section>
          )}
                        {isModerator && (
                <section className="community-panel community-moderation">
                  <div className="community-section-heading"><h2>{t.members}</h2><span className="community-count">{activeMembers.length}</span></div>
                  <h3>{t.requests} ({pendingMembers.length} {t.pendingCount})</h3>
                  {pendingMembers.length === 0 ? <p className="community-muted">—</p> : pendingMembers.map((member) => (
                    <div className="community-roster-row" key={member.user_id}>
                      <span>{displayPerson(member.profiles)}</span>
                      <div>
                        <button className="community-small-button" type="button" onClick={() => void moderate(member.user_id, "approve")}>{t.approve}</button>
                        <button className="community-small-button danger" type="button" onClick={() => void moderate(member.user_id, "reject")}>{t.reject}</button>
                      </div>
                    </div>
                  ))}
                  <h3>{t.activeMembers}</h3>
                  {activeMembers.map((member) => (
                    <div className="community-roster-row" key={member.user_id}>
                      <span>{displayPerson(member.profiles)}{member.role === "owner_moderator" ? " · " + t.owner : ""}</span>
                      {member.role === "member" && <button className="community-small-button danger" type="button" onClick={() => void moderate(member.user_id, "remove")}>×</button>}
                    </div>
                  ))}
                  {(selectedGroup.owner_id === userId || profile?.role === "admin") && (
                    <div className="community-transfer">
                      <label>{t.transfer}
                        <select value={newOwnerId} onChange={(event) => setNewOwnerId(event.target.value)}>
                          <option value="">—</option>
                          {activeMembers.filter((member) => member.role === "member").map((member) => (
                            <option key={member.user_id} value={member.user_id}>{displayPerson(member.profiles)}</option>
                          ))}
                        </select>
                      </label>
                      <button className="community-button secondary" type="button" disabled={!newOwnerId} onClick={() => void transferOwnership()}>{t.transferButton}</button>
                    </div>
                  )}
                </section>
              )}
        </aside>
        {mobileDrawer && (
          <button
            className="community-drawer-backdrop"
            type="button"
            aria-label={t.closePanel}
            onClick={() => setMobileDrawer(null)}
          />
        )}
      </div>
      {readDetailsMessage && (
        <div className="community-read-details-backdrop" role="presentation" onClick={() => setReadDetailsMessage(null)}>
          <section
            className="community-read-details"
            role="dialog"
            aria-modal="true"
            aria-label={t.readByTitle}
            onClick={(event) => event.stopPropagation()}
          >
            <div className="community-read-details-heading">
              <div>
                <span className="community-eyebrow">{t.readByTitle}</span>
                <h2>{t.readByTitle}</h2>
              </div>
              <button className="community-link-button" type="button" onClick={() => setReadDetailsMessage(null)} aria-label={t.closeReaders}>×</button>
            </div>
            {loadingReadDetails ? (
              <p className="community-muted">{t.loadingReaders}</p>
            ) : readDetails.length === 0 ? (
              <p className="community-muted">{t.readByEmpty}</p>
            ) : (
              <ul className="community-read-details-list">
                {readDetails.map((reader) => (
                  <li key={reader.user_id}>
                    <span className="community-read-details-avatar" aria-hidden="true">
                      {avatarInitials(reader.profiles)}
                    </span>
                    <span className="community-read-details-person">
                      <strong>{displayPerson(reader.profiles)}</strong>
                      <small>{t.readAt} {new Date(reader.read_at).toLocaleString(
                        language === "fr" ? "fr-FR" : language === "pt" ? "pt-PT" : language === "es" ? "es-ES" : "en-GB",
                        { dateStyle: "short", timeStyle: "short" }
                      )}</small>
                    </span>
                  </li>
                ))}
              </ul>
            )}
            <button className="community-button secondary" type="button" onClick={() => setReadDetailsMessage(null)}>{t.closeReaders}</button>
          </section>
        </div>
      )}
      {messageMenu && (
        <div className="community-message-menu-backdrop" role="presentation" onClick={() => setMessageMenu(null)}>
          <section
            className="community-message-menu"
            role="dialog"
            aria-modal="true"
            aria-label={t.messageActions}
            onClick={(event) => event.stopPropagation()}
          >
            <div className="community-message-menu-heading">
              <strong>{t.messageActions}</strong>
              <button className="community-link-button" type="button" onClick={() => setMessageMenu(null)} aria-label={t.closePanel}>×</button>
            </div>
            {messageMenu.user_id === userId && messageMenu.type === "text" && !messageMenu.deleted_at && (
              <button type="button" onClick={() => beginMessageEdit(messageMenu)} disabled={messageActionBusy}>{t.editMessage}</button>
            )}
            <button type="button" onClick={() => void deleteMessageForMe(messageMenu)} disabled={messageActionBusy}>{t.deleteForMe}</button>
            {(messageMenu.user_id === userId || isModerator || profile?.role === "admin") && !messageMenu.deleted_at && (
              <button className="danger" type="button" onClick={() => void deleteMessageForEveryone(messageMenu)} disabled={messageActionBusy}>{t.deleteForEveryone}</button>
            )}
            <button className="secondary" type="button" onClick={() => setMessageMenu(null)}>{t.cancel}</button>
          </section>
        </div>
      )}
      {liveSession && isMember && liveModalOpen && (
        <LiveSession
          key={liveSession.id}
          groupId={selectedGroupId}
          sessionId={liveSession.id}
          onClose={() => { setLiveModalOpen(false); if (selectedGroupId) void loadLiveSession(selectedGroupId); }}
        />
      )}
    </section>
  );
}