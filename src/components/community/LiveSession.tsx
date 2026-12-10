import { useCallback, useEffect, useMemo, useState, type FormEvent } from "react";
import { useAuth } from "../../lib/auth";
import { useLanguage } from "../../lib/i18n";
import { supabase } from "../../lib/supabase";

type Props = { groupId: string; sessionId: string; onClose: () => void };
type PublicProfile = { first_name: string | null; last_name: string | null; avatar_url: string | null };
type Participant = {
  user_id: string; is_speaker: boolean; joined_at: string; last_seen_at: string;
  profiles?: PublicProfile | null;
};
type LiveMessage = {
  id: string; user_id: string | null; type: string; content: string; created_at: string;
  profiles?: PublicProfile | null;
};
type SessionRow = { id: string; group_id: string; host_id: string | null; title: string; status: "live" | "ended"; started_at: string };

const labels = {
  fr: {
    live: "EN DIRECT", participants: "participants", speaker: "Orateur", spectator: "Spectateur",
    close: "Quitter", end: "Terminer la révision", title: "Révision Live",
    subtitle: "Phase 1 · Questions et réponses en temps réel · Sans audio ni vidéo",
    ask: "Poser une question…", send: "Envoyer", noMessages: "Aucune question pour le moment.",
    noParticipants: "Aucun participant connecté.", ended: "Cette révision est terminée.",
    loading: "Connexion à la révision…", retry: "Réessayer", you: "Moi",
    speakerNote: "Tu peux intervenir comme orateur.", spectatorNote: "Tu es spectateur. Pose ta question dans le chat.",
    error: "Impossible de rejoindre la révision."
  },
  en: {
    live: "LIVE", participants: "participants", speaker: "Speaker", spectator: "Spectator",
    close: "Leave", end: "End revision", title: "Live revision",
    subtitle: "Phase 1 · Real-time questions and answers · No audio or video",
    ask: "Ask a question…", send: "Send", noMessages: "No questions yet.",
    noParticipants: "No participants online.", ended: "This revision has ended.",
    loading: "Connecting to revision…", retry: "Retry", you: "Me",
    speakerNote: "You can contribute as a speaker.", spectatorNote: "You are a spectator. Ask your question in the chat.",
    error: "Unable to join the revision."
  },
  pt: {
    live: "AO VIVO", participants: "participantes", speaker: "Orador", spectator: "Espectador",
    close: "Sair", end: "Terminar revisão", title: "Revisão Live",
    subtitle: "Fase 1 · Perguntas e respostas em tempo real · Sem áudio ou vídeo",
    ask: "Faz uma pergunta…", send: "Enviar", noMessages: "Ainda não há perguntas.",
    noParticipants: "Nenhum participante ligado.", ended: "Esta revisão terminou.",
    loading: "A ligar à revisão…", retry: "Tentar novamente", you: "Eu",
    speakerNote: "Podes participar como orador.", spectatorNote: "És espectador. Coloca a tua pergunta no chat.",
    error: "Não foi possível entrar na revisão."
  },
  es: {
    live: "EN DIRECTO", participants: "participantes", speaker: "Orador", spectator: "Espectador",
    close: "Salir", end: "Terminar revisión", title: "Revisión Live",
    subtitle: "Fase 1 · Preguntas y respuestas en tiempo real · Sin audio ni vídeo",
    ask: "Haz una pregunta…", send: "Enviar", noMessages: "Todavía no hay preguntas.",
    noParticipants: "No hay participantes conectados.", ended: "Esta revisión ha terminado.",
    loading: "Conectando con la revisión…", retry: "Reintentar", you: "Yo",
    speakerNote: "Puedes participar como orador.", spectatorNote: "Eres espectador. Haz tu pregunta en el chat.",
    error: "No se pudo acceder a la revisión."
  }
} as const;

function personName(person?: PublicProfile | null) {
  return [person?.first_name, person?.last_name].filter(Boolean).join(" ").trim() || "NEXUS member";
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

function avatarInitials(person?: PublicProfile | null) {
  const initials = [person?.first_name, person?.last_name]
    .map((value) => value?.trim().charAt(0) ?? "")
    .filter(Boolean)
    .join("")
    .toLocaleUpperCase();
  return initials || "NX";
}

async function fetchCommunityProfiles(groupId: string, userIds: string[]) {
  const uniqueIds = Array.from(new Set(userIds.filter(Boolean)));
  if (uniqueIds.length === 0) return new Map<string, PublicProfile>();
  const { data, error } = await supabase.rpc("get_community_message_authors", {
    p_group_id: groupId,
    p_user_ids: uniqueIds
  });
  if (error) throw error;
  const profiles = new Map<string, PublicProfile>();
  for (const row of (data ?? []) as (PublicProfile & { user_id: string })[]) {
    profiles.set(row.user_id, {
      first_name: row.first_name,
      last_name: row.last_name,
      avatar_url: row.avatar_url
    });
  }
  return profiles;
}

export default function LiveSession({ groupId, sessionId, onClose }: Props) {
  const { userId, loading: authLoading } = useAuth();
  const language = useLanguage();
  const t = labels[language];
  const [groupName, setGroupName] = useState("");
  const [liveSession, setLiveSession] = useState<SessionRow | null>(null);
  const [participants, setParticipants] = useState<Participant[]>([]);
  const [messages, setMessages] = useState<LiveMessage[]>([]);
  const [draft, setDraft] = useState("");
  const [isModerator, setIsModerator] = useState(false);
  const [joined, setJoined] = useState(false);
  const [loading, setLoading] = useState(true);
  const [sending, setSending] = useState(false);
  const [error, setError] = useState("");

  const isSpeaker = useMemo(
    () => participants.some((participant) => participant.user_id === userId && participant.is_speaker),
    [participants, userId],
  );
  const canEnd = Boolean(userId && liveSession && (liveSession.host_id === userId || isModerator));

  const loadParticipants = useCallback(async () => {
    try {
      const cutoff = new Date(Date.now() - 90_000).toISOString();
      const { data, error: loadError } = await supabase.from("live_participants")
        .select("user_id,is_speaker,joined_at,last_seen_at")
        .eq("session_id", sessionId).is("left_at", null).gt("last_seen_at", cutoff)
        .order("joined_at", { ascending: true });
      if (loadError) throw loadError;
      const rows = (data ?? []) as Omit<Participant, "profiles">[];
      const profiles = await fetchCommunityProfiles(groupId, rows.map((row) => row.user_id));
      setParticipants(rows.map((row) => ({ ...row, profiles: profiles.get(row.user_id) ?? null })));
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : "Unable to load participants.");
    }
  }, [groupId, sessionId]);

  const loadMessages = useCallback(async () => {
    try {
      const { data, error: loadError } = await supabase.from("community_messages")
        .select("id,user_id,type,content,created_at")
        .eq("group_id", groupId).eq("session_id", sessionId)
        .order("created_at", { ascending: true }).limit(100);
      if (loadError) throw loadError;
      const rows = (data ?? []) as LiveMessage[];
      const profiles = await fetchCommunityProfiles(groupId, rows.map((row) => row.user_id ?? ""));
      setMessages(rows.map((row) => ({ ...row, profiles: row.user_id ? profiles.get(row.user_id) ?? null : null })));
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : "Unable to load live messages.");
    }
  }, [groupId, sessionId]);

  const refreshSession = useCallback(async () => {
    try {
      const { data, error: sessionError } = await supabase.from("live_sessions")
        .select("id,group_id,host_id,title,status,started_at")
        .eq("id", sessionId)
        .maybeSingle();
      if (sessionError) throw sessionError;
      setLiveSession(data as SessionRow | null);
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : t.error);
    } finally {
      // Realtime refresh does not own a separate loading state.
    }
  }, [sessionId, t.error]);

  useEffect(() => {
    if (authLoading) return;
    let active = true;
    let channel: ReturnType<typeof supabase.channel> | null = null;

    const init = async () => {
      if (!userId) {
        setError(t.error);
        setLoading(false);
        return;
      }

      setLoading(true);
      setError("");
      try {
        const [groupResult, sessionResult, membershipResult] = await Promise.all([
          supabase.from("community_groups").select("name").eq("id", groupId).maybeSingle(),
          supabase.from("live_sessions").select("id,group_id,host_id,title,status,started_at").eq("id", sessionId).maybeSingle(),
          supabase.from("community_members").select("role,status").eq("group_id", groupId).eq("user_id", userId).maybeSingle()
        ]);

        if (groupResult.error) throw groupResult.error;
        if (sessionResult.error) throw sessionResult.error;
        if (membershipResult.error) throw membershipResult.error;
        if (!groupResult.data || !sessionResult.data || membershipResult.data?.status !== "active") {
          throw new Error(t.error);
        }
        if (sessionResult.data.status !== "live" || sessionResult.data.group_id !== groupId) {
          throw new Error(t.ended);
        }
        if (!active) return;

        setGroupName(groupResult.data.name);
        setLiveSession(sessionResult.data as SessionRow);
        setIsModerator(membershipResult.data.role === "owner_moderator");

        const { error: joinError } = await supabase.rpc("community_join_live_session", { p_session_id: sessionId });
        if (joinError) throw joinError;
        if (!active) return;

        setJoined(true);
        await Promise.all([loadParticipants(), loadMessages()]);
        if (!active) return;

        channel = supabase.channel("live-room-" + sessionId)
          .on("postgres_changes", {
            event: "*", schema: "public", table: "community_messages",
            filter: "group_id=eq." + groupId
          }, async (payload) => {
            const row = payload.new as { id?: string } | null;
            if (!row?.id) return;
            try {
              const { data, error: messageError } = await supabase.from("community_messages")
                .select("id,session_id,user_id,type,content,created_at")
                .eq("id", row.id).maybeSingle();
              if (messageError) throw messageError;
              if (!data || data.session_id !== sessionId) return;
              const profiles = await fetchCommunityProfiles(groupId, data.user_id ? [data.user_id] : []);
              const message = {
                ...data,
                profiles: data.user_id ? profiles.get(data.user_id) ?? null : null
              } as LiveMessage;
              setMessages((previous) => {
                const next = previous.filter((item) => item.id !== message.id);
                return [...next, message].sort((a, b) => a.created_at.localeCompare(b.created_at));
              });
            } catch (cause) {
              setError(cause instanceof Error ? cause.message : t.error);
            }
          })
          .on("postgres_changes", {
            event: "*", schema: "public", table: "live_participants",
            filter: "session_id=eq." + sessionId
          }, () => { void loadParticipants(); })
          .on("postgres_changes", {
            event: "*", schema: "public", table: "live_sessions",
            filter: "id=eq." + sessionId
          }, () => { void refreshSession(); })
          .subscribe();
      } catch (cause) {
        if (active) {
          setError(cause instanceof Error ? cause.message : t.error);
          if (joined) setJoined(false);
        }
      } finally {
        if (active) setLoading(false);
      }
    };

    void init();
    return () => {
      active = false;
      if (channel) void supabase.removeChannel(channel);
    };
  }, [authLoading, userId, groupId, sessionId, t.error, loadParticipants, loadMessages, refreshSession]);

  useEffect(() => {
    if (!joined || !liveSession || liveSession.status !== "live") return;
    const heartbeat = async () => {
      try {
        const { error: pingError } = await supabase.rpc("community_ping_live_session", {
          p_session_id: sessionId
        });
        if (pingError) throw pingError;
        await loadParticipants();
      } catch (cause) {
        setError(cause instanceof Error ? cause.message : t.error);
      } finally {
        // Presence is refreshed on the next heartbeat if the connection is interrupted.
      }
    };
    const interval = window.setInterval(() => { void heartbeat(); }, 30_000);
    return () => window.clearInterval(interval);
  }, [joined, liveSession?.status, sessionId, loadParticipants]);

  const sendQuestion = async (event: FormEvent) => {
    event.preventDefault();
    const content = draft.trim();
    if (!content || content.length > 4000 || !userId || !joined || liveSession?.status !== "live" || sending) return;
    setSending(true);
    setError("");
    try {
      const { error: sendError } = await supabase.from("community_messages").insert({
        group_id: groupId, session_id: sessionId, user_id: userId, type: "question", content
      });
      if (sendError) throw sendError;
      setDraft("");
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : t.error);
    } finally {
      setSending(false);
    }
  };

  const leave = async () => {
    try {
      if (joined) {
        const { error: leaveError } = await supabase.rpc("community_leave_live_session", {
          p_session_id: sessionId
        });
        if (leaveError) throw leaveError;
      }
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : t.error);
    } finally {
      setJoined(false);
      onClose();
    }
  };

  const endSession = async () => {
    try {
      const { error: endError } = await supabase.rpc("community_end_live_session", {
        p_session_id: sessionId
      });
      if (endError) throw endError;
      await refreshSession();
      await loadParticipants();
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : t.error);
    } finally {
      // Keep the revision panel open so the host can retry after a transient failure.
    }
  };

  if (loading) return (
    <div className="community-live-overlay">
      <div className="community-live-loading">{t.loading}</div>
    </div>
  );

  return (
    <div className="community-live-overlay" role="dialog" aria-modal="true" aria-label={t.title}>
      <section className="community-live-shell">
        <header className="community-live-header">
          <div>
            <p className="community-live-kicker">{liveSession?.status === "live" ? "● " + t.live : t.ended}</p>
            <h2>{liveSession?.title || t.title}</h2>
            <p>{groupName} · {participants.length} {t.participants}</p>
          </div>
          <div className="community-live-header-actions">
            {canEnd && liveSession?.status === "live" && <button type="button" className="community-live-end" onClick={() => void endSession()}>{t.end}</button>}
            <button type="button" className="community-live-close" onClick={() => void leave()}>{t.close} ×</button>
          </div>
        </header>

        {error && <div className="community-alert error" role="alert">{error}</div>}

        <div className="community-live-body">
          <main className="community-live-stage">
            <div className="community-live-stage-content">
              <span className="community-live-icon">🎓</span>
              <h3>{t.title}</h3>
              <p>{t.subtitle}</p>
              <p className="community-live-role">
                {isSpeaker ? "🎙 " + t.speaker : "👀 " + t.spectator}
              </p>
              <p className="community-live-role-note">{isSpeaker ? t.speakerNote : t.spectatorNote}</p>
              {liveSession?.status === "ended" && <p className="community-alert">{t.ended}</p>}
            </div>
            <div className="community-live-roster">
              <strong>{participants.length} {t.participants}</strong>
              {participants.length === 0 ? <span>{t.noParticipants}</span> : participants.map((participant) => (
                <span className="community-live-person" key={participant.user_id}>
                  <span className="community-live-avatar" aria-hidden="true">
                    <span>{avatarInitials(participant.profiles)}</span>
                    {safeAvatarUrl(participant.profiles?.avatar_url) && (
                      <img src={safeAvatarUrl(participant.profiles?.avatar_url) ?? undefined} alt="" loading="lazy" onError={(event) => { event.currentTarget.style.display = "none"; }} />
                    )}
                  </span>
                  <span>{personName(participant.profiles)}{participant.user_id === userId ? " · " + t.you : ""}{participant.is_speaker ? " · " + t.speaker : ""}</span>
                </span>
              ))}
            </div>
          </main>

          <aside className="community-live-chat">
            <div className="community-live-chat-title"><strong>💬 {t.title}</strong></div>
            <div className="community-live-messages" aria-live="polite">
              {messages.length === 0 ? <p className="community-muted">{t.noMessages}</p> : messages.map((message) => (
                <article className={"community-live-message" + (message.user_id === userId ? " mine" : "")} key={message.id}>
                  <div className="community-live-message-author">
                    <span className="community-live-avatar" aria-hidden="true">
                      <span>{avatarInitials(message.profiles)}</span>
                      {safeAvatarUrl(message.profiles?.avatar_url) && (
                        <img src={safeAvatarUrl(message.profiles?.avatar_url) ?? undefined} alt="" loading="lazy" onError={(event) => { event.currentTarget.style.display = "none"; }} />
                      )}
                    </span>
                    <strong>{message.user_id === userId ? t.you : personName(message.profiles)}</strong>
                  </div>
                  <p>{message.content}</p>
                  <time>{new Date(message.created_at).toLocaleTimeString(language === "fr" ? "fr-FR" : language === "pt" ? "pt-PT" : language === "es" ? "es-ES" : "en-GB", { hour: "2-digit", minute: "2-digit" })}</time>
                </article>
              ))}
            </div>
            <form className="community-live-compose" onSubmit={(event) => void sendQuestion(event)}>
              <input value={draft} onChange={(event) => setDraft(event.target.value)} maxLength={4000} placeholder={t.ask} disabled={liveSession?.status !== "live"} />
              <button type="submit" disabled={!draft.trim() || sending || liveSession?.status !== "live"}>{t.send}</button>
            </form>
          </aside>
        </div>
      </section>
    </div>
  );
}
