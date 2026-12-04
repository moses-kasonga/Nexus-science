import { useEffect, useRef, useState } from "react";
import { Link, Navigate } from "react-router-dom";
import { displayName, useAuth } from "../lib/auth";
import { pendingInvitation } from "../lib/invitation";
import { useT } from "../lib/i18n";
import { pagesText } from "../lib/translations";
import { supabase } from "../lib/supabase";

const AVATAR_BUCKET = "profile-avatars";
const AVATAR_MAX_BYTES = 2 * 1024 * 1024;
const AVATAR_TYPES: Record<string, string> = {
  "image/jpeg": "jpg",
  "image/png": "png",
  "image/webp": "webp",
};

function getOwnedAvatarPath(value: string | null, userId: string): string | null {
  if (!value) return null;
  try {
    const url = new URL(value);
    const marker = "/storage/v1/object/public/profile-avatars/";
    const markerIndex = url.pathname.indexOf(marker);
    if (markerIndex < 0) return null;
    const path = decodeURIComponent(url.pathname.slice(markerIndex + marker.length));
    return path.startsWith(userId + "/") ? path : null;
  } catch {
    return null;
  }
}

export default function Account() {
  const { session, profile, loading } = useAuth();
  const t = useT(pagesText);
  const [avatarUrl, setAvatarUrl] = useState<string | null>(profile?.avatar_url ?? null);
  const [avatarLoadFailed, setAvatarLoadFailed] = useState(false);
  const [avatarBusy, setAvatarBusy] = useState(false);
  const [avatarError, setAvatarError] = useState("");
  const [avatarNotice, setAvatarNotice] = useState("");
  const avatarInput = useRef<HTMLInputElement>(null);

  useEffect(() => {
    setAvatarUrl(profile?.avatar_url ?? null);
    setAvatarLoadFailed(false);
  }, [profile?.avatar_url]);

  const initials = [profile?.first_name, profile?.last_name]
    .map((value) => value?.trim().charAt(0) ?? "")
    .filter(Boolean)
    .join("")
    .toUpperCase() || "NX";

  const uploadAvatar = async (file: File) => {
    setAvatarError("");
    setAvatarNotice("");

    const extension = AVATAR_TYPES[file.type];
    if (!extension) {
      setAvatarError(t.avatarInvalidType);
      return;
    }
    if (file.size <= 0 || file.size > AVATAR_MAX_BYTES) {
      setAvatarError(t.avatarTooLarge);
      return;
    }

    setAvatarBusy(true);
    try {
      const { data: authData, error: authError } = await supabase.auth.getUser();
      if (authError) throw authError;
      if (!authData.user) throw new Error(t.avatarError);

      const ownerId = authData.user.id;
      const objectPath = ownerId + "/avatar-" + Date.now() + "." + extension;
      const { error: uploadError } = await supabase.storage
        .from(AVATAR_BUCKET)
        .upload(objectPath, file, {
          cacheControl: "3600",
          contentType: file.type,
          upsert: false
        });
      if (uploadError) throw uploadError;

      const publicUrl = supabase.storage.from(AVATAR_BUCKET).getPublicUrl(objectPath).data.publicUrl;
      const versionedUrl = publicUrl + "?v=" + Date.now();
      const { data: updatedProfile, error: profileError } = await supabase
        .from("profiles")
        .update({ avatar_url: versionedUrl })
        .eq("id", ownerId)
        .select("avatar_url")
        .maybeSingle();

      if (profileError || !updatedProfile) {
        await supabase.storage.from(AVATAR_BUCKET).remove([objectPath]);
        if (profileError) throw profileError;
        throw new Error(t.avatarError);
      }

      const oldPath = getOwnedAvatarPath(avatarUrl, ownerId);
      setAvatarUrl(updatedProfile.avatar_url ?? versionedUrl);
      setAvatarLoadFailed(false);
      setAvatarNotice(t.avatarSaved);

      if (oldPath && oldPath !== objectPath) {
        const { error: cleanupError } = await supabase.storage.from(AVATAR_BUCKET).remove([oldPath]);
        if (cleanupError) setAvatarNotice(t.avatarSaved + " " + t.avatarCleanupPending);
      }
    } catch (cause) {
      setAvatarError(cause instanceof Error ? cause.message : t.avatarError);
    } finally {
      setAvatarBusy(false);
      if (avatarInput.current) avatarInput.current.value = "";
    }
  };

  const removeAvatar = async () => {
    setAvatarError("");
    setAvatarNotice("");
    setAvatarBusy(true);
    try {
      const { data: authData, error: authError } = await supabase.auth.getUser();
      if (authError) throw authError;
      if (!authData.user) throw new Error(t.avatarError);

      const ownerId = authData.user.id;
      const oldPath = getOwnedAvatarPath(avatarUrl, ownerId);
      const { data: updatedProfile, error: profileError } = await supabase
        .from("profiles")
        .update({ avatar_url: null })
        .eq("id", ownerId)
        .select("avatar_url")
        .maybeSingle();
      if (profileError) throw profileError;
      if (!updatedProfile) throw new Error(t.avatarError);

      setAvatarUrl(null);
      setAvatarLoadFailed(false);
      setAvatarNotice(t.avatarRemoved);

      if (oldPath) {
        const { error: cleanupError } = await supabase.storage.from(AVATAR_BUCKET).remove([oldPath]);
        if (cleanupError) setAvatarNotice(t.avatarRemoved + " " + t.avatarCleanupPending);
      }
    } catch (cause) {
      setAvatarError(cause instanceof Error ? cause.message : t.avatarError);
    } finally {
      setAvatarBusy(false);
    }
  };

  if (loading) return <section className="wrap page"><p className="muted" role="status">{t.loading}</p></section>;
  if (!session) return <Navigate to="/connexion" replace />;

  const invitation = profile?.role === "student" ? pendingInvitation() : null;

  return (
    <section className="wrap page narrow account-page">
      <h1>{t.account}</h1>
      {invitation && <p className="notice">{t.pendingInvite} <Link to={invitation}>{t.continueApplication}</Link>. {t.roleStaysStudent}</p>}

      <section className="account-avatar-card" aria-labelledby="account-avatar-title">
        <div className="account-avatar-preview" aria-label={t.avatarTitle}>
          {avatarUrl && !avatarLoadFailed
            ? <img src={avatarUrl} alt={t.avatarTitle} onError={() => setAvatarLoadFailed(true)} />
            : <span aria-hidden="true">{initials}</span>}
        </div>
        <div className="account-avatar-content">
          <h2 id="account-avatar-title">{t.avatarTitle}</h2>
          <p>{t.avatarDescription}</p>
          <p className="account-avatar-visibility">{t.avatarVisibilityNotice}</p>
          <p className="account-avatar-hint">{t.avatarTypeHint}</p>
          <div className="account-avatar-actions">
            <button className="btn primary" type="button" disabled={avatarBusy} onClick={() => avatarInput.current?.click()}>
              {avatarBusy ? t.avatarProcessing : avatarUrl ? t.avatarReplace : t.avatarChoose}
            </button>
            {avatarUrl && <button className="btn" type="button" disabled={avatarBusy} onClick={() => void removeAvatar()}>{t.avatarRemove}</button>}
            <input
              ref={avatarInput}
              className="account-avatar-input"
              type="file"
              accept="image/jpeg,image/png,image/webp"
              onChange={(event) => {
                const file = event.currentTarget.files?.[0];
                if (file) void uploadAvatar(file);
              }}
              aria-label={t.avatarChoose}
            />
          </div>
          {avatarError && <p className="account-avatar-message error" role="alert">{avatarError}</p>}
          {avatarNotice && <p className="account-avatar-message success" role="status">{avatarNotice}</p>}
        </div>
      </section>

      <dl className="facts">
        <div><dt>{t.name}</dt><dd>{displayName(profile, session.user.email)}</dd></div>
        <div><dt>{t.email}</dt><dd>{session.user.email}</dd></div>
        <div><dt>{t.role}</dt><dd>{profile?.role === "admin" ? t.roleAdmin : profile?.role === "teacher" ? t.roleTeacher : t.roleStudent}</dd></div>
      </dl>
      {profile?.role === "admin" && <p><Link className="btn" to="/admin">{t.goAdmin}</Link></p>}
      {profile?.role === "teacher" && <p><Link className="btn primary" to="/enseignant">{t.goTeacher}</Link></p>}
      {profile?.role === "student" && <p><Link className="btn" to="/espace-etudiant">{t.studentSpace}</Link></p>}
      <p><Link className="btn" to="/">{t.seeCourses}</Link></p>
    </section>
  );
}
