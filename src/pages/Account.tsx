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
  const [cropFile, setCropFile] = useState<File | null>(null);
  const [cropPreviewUrl, setCropPreviewUrl] = useState("");
  const [cropZoom, setCropZoom] = useState(1);
  const [cropX, setCropX] = useState(50);
  const [cropY, setCropY] = useState(35);

  const closeCrop = () => {
    if (cropPreviewUrl) URL.revokeObjectURL(cropPreviewUrl);
    setCropPreviewUrl("");
    setCropFile(null);
    setCropZoom(1);
    setCropX(50);
    setCropY(35);
    if (avatarInput.current) avatarInput.current.value = "";
  };

  const prepareAvatarCrop = (file: File) => {
    setAvatarError("");
    setAvatarNotice("");
    if (!AVATAR_TYPES[file.type]) {
      setAvatarError(t.avatarInvalidType);
      return;
    }
    if (file.size <= 0 || file.size > AVATAR_MAX_BYTES) {
      setAvatarError(t.avatarTooLarge);
      return;
    }
    if (cropPreviewUrl) URL.revokeObjectURL(cropPreviewUrl);
    setCropFile(file);
    setCropPreviewUrl(URL.createObjectURL(file));
    setCropZoom(1);
    setCropX(50);
    setCropY(35);
  };

  const confirmAvatarCrop = async () => {
    if (!cropFile || !cropPreviewUrl) return;
    setAvatarError("");
    setAvatarBusy(true);
    try {
      const image = new Image();
      image.src = cropPreviewUrl;
      await image.decode();
      const size = 512;
      const baseScale = Math.max(size / image.naturalWidth, size / image.naturalHeight);
      const drawWidth = image.naturalWidth * baseScale;
      const drawHeight = image.naturalHeight * baseScale;
      const left = size / 2 + ((size - drawWidth) * cropX / 100 - size / 2) * cropZoom;
      const top = size / 2 + ((size - drawHeight) * cropY / 100 - size / 2) * cropZoom;
      const canvas = document.createElement("canvas");
      canvas.width = size;
      canvas.height = size;
      const context = canvas.getContext("2d");
      if (!context) throw new Error(t.avatarCropError);
      context.fillStyle = "#ffffff";
      context.fillRect(0, 0, size, size);
      context.drawImage(image, left, top, drawWidth * cropZoom, drawHeight * cropZoom);
      const blob = await new Promise<Blob>((resolve, reject) => {
        canvas.toBlob((value) => value ? resolve(value) : reject(new Error(t.avatarCropError)), "image/jpeg", 0.88);
      });
      const croppedFile = new File([blob], "nexus-profile-photo.jpg", {
        type: "image/jpeg",
        lastModified: Date.now()
      });
      closeCrop();
      await uploadAvatar(croppedFile);
    } catch (cause) {
      setAvatarError(cause instanceof Error ? cause.message : t.avatarCropError);
      setAvatarBusy(false);
    }
  };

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
                if (file) prepareAvatarCrop(file);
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

      {cropPreviewUrl && (
        <div className="avatar-crop-backdrop" role="presentation" onClick={(event) => {
          if (event.target === event.currentTarget && !avatarBusy) closeCrop();
        }}>
          <section className="avatar-crop-dialog" role="dialog" aria-modal="true" aria-labelledby="avatar-crop-title">
            <div className="avatar-crop-heading">
              <h2 id="avatar-crop-title">{t.avatarCropTitle}</h2>
              <button className="btn" type="button" disabled={avatarBusy} onClick={closeCrop}>{t.avatarCropCancel}</button>
            </div>
            <p>{t.avatarCropDescription}</p>
            <div className="avatar-crop-preview">
              <img src={cropPreviewUrl} alt={t.avatarCropPreview}
                style={{ objectFit: "cover", objectPosition: cropX + "% " + cropY + "%", transform: "scale(" + cropZoom + ")" }} />
            </div>
            <label className="avatar-crop-control">
              <span>{t.avatarCropZoom}</span>
              <input type="range" min="1" max="3" step="0.05" value={cropZoom} onChange={(event) => setCropZoom(Number(event.target.value))} />
            </label>
            <label className="avatar-crop-control">
              <span>{t.avatarCropHorizontal}</span>
              <input type="range" min="0" max="100" value={cropX} onChange={(event) => setCropX(Number(event.target.value))} />
            </label>
            <label className="avatar-crop-control">
              <span>{t.avatarCropVertical}</span>
              <input type="range" min="0" max="100" value={cropY} onChange={(event) => setCropY(Number(event.target.value))} />
            </label>
            <div className="avatar-crop-actions">
              <button className="btn" type="button" disabled={avatarBusy} onClick={() => { setCropZoom(1); setCropX(50); setCropY(35); }}>{t.avatarCropReset}</button>
              <button className="btn primary" type="button" disabled={avatarBusy} onClick={() => void confirmAvatarCrop()}>
                {avatarBusy ? t.avatarProcessing : t.avatarCropSave}
              </button>
            </div>
          </section>
        </div>
      )}
    </section>
  );
}
