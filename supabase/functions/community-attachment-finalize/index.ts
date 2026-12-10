import { createClient } from "npm:@supabase/supabase-js@2.120.0";

const appOrigin = Deno.env.get("APP_ORIGIN") ?? "";
const allowedOrigins = new Set(
  (Deno.env.get("APP_ALLOWED_ORIGINS") ?? appOrigin)
    .split(",").map((value) => value.trim()).filter(Boolean),
);

const corsHeaders = (origin: string | null) => ({
  ...(origin && allowedOrigins.has(origin) ? { "Access-Control-Allow-Origin": origin } : {}),
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Vary": "Origin",
});

const json = (body: unknown, status = 200, origin: string | null = null) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders(origin), "Content-Type": "application/json", "Cache-Control": "no-store" },
  });

function detectMime(bytes: Uint8Array): string | null {
  if (bytes.length >= 3 && bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff) return "image/jpeg";
  if (
    bytes.length >= 8 &&
    bytes[0] === 0x89 && bytes[1] === 0x50 && bytes[2] === 0x4e && bytes[3] === 0x47 &&
    bytes[4] === 0x0d && bytes[5] === 0x0a && bytes[6] === 0x1a && bytes[7] === 0x0a
  ) return "image/png";
  if (
    bytes.length >= 12 &&
    String.fromCharCode(...bytes.slice(0, 4)) === "RIFF" &&
    String.fromCharCode(...bytes.slice(8, 12)) === "WEBP"
  ) return "image/webp";
  if (bytes.length >= 5 && String.fromCharCode(...bytes.slice(0, 5)) === "%PDF-") return "application/pdf";
  if (bytes.length >= 4 && bytes[0] === 0x1a && bytes[1] === 0x45 && bytes[2] === 0xdf && bytes[3] === 0xa3) {
    return "audio/webm";
  }
  if (bytes.length >= 4 && String.fromCharCode(...bytes.slice(0, 4)) === "OggS") {
    return "audio/ogg";
  }
  if (
    bytes.length >= 12 &&
    String.fromCharCode(...bytes.slice(4, 8)) === "ftyp"
  ) {
    return "audio/mp4";
  }
  return null;
}

async function rejectPendingReservation(
  service: ReturnType<typeof createClient>,
  caller: ReturnType<typeof createClient>,
  storagePath: string | null,
  attachmentId: string,
): Promise<boolean> {
  try {
    if (storagePath) {
      const { error: removeError } = await service.storage
        .from("community-attachments")
        .remove([storagePath]);
      if (removeError) {
        console.error("Community attachment object cleanup failed:", removeError.message);
        return false;
      }
    }

    const { error: failError } = await caller.rpc("community_fail_message_attachment", {
      p_attachment_id: attachmentId,
    });
    if (failError) {
      console.error("Community attachment reservation failure update failed:", failError.message);
      return false;
    }
    return true;
  } catch (error) {
    console.error("Community attachment rejection cleanup failed:", error);
    return false;
  }
}

Deno.serve(async (request) => {
  const origin = request.headers.get("Origin");
  if (request.method === "OPTIONS") return new Response("ok", { headers: corsHeaders(origin) });
  if (request.method !== "POST") return json({ error: "Méthode non autorisée." }, 405, origin);

  const authorization = request.headers.get("Authorization") ?? "";
  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!authorization.startsWith("Bearer ") || !supabaseUrl || !anonKey || !serviceKey) {
    return json({ error: "Session ou configuration manquante." }, 401, origin);
  }

  if (!appOrigin || !allowedOrigins.has(appOrigin) || ![...allowedOrigins].every((value) => {
    try { const parsed = new URL(value); return parsed.protocol === "https:" && parsed.origin === value; }
    catch { return false; }
  })) {
    return json({ error: "Origines autorisées non configurées." }, 503, origin);
  }
  if (origin && !allowedOrigins.has(origin)) return json({ error: "Origine non autorisée." }, 403, origin);

  const caller = createClient(supabaseUrl, anonKey, {
    global: { headers: { Authorization: authorization } },
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const service = createClient(supabaseUrl, serviceKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  const token = authorization.slice(7);
  const { data: authData, error: authError } = await caller.auth.getUser(token);
  if (authError || !authData.user) return json({ error: "Session invalide." }, 401, origin);

  let payload: { attachment_id?: string };
  try { payload = await request.json(); }
  catch { return json({ error: "Corps de requête invalide." }, 400, origin); }
  const attachmentId = payload.attachment_id?.trim() ?? "";
  if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(attachmentId)) {
    return json({ error: "Identifiant de pièce jointe invalide." }, 400, origin);
  }

  const { data: reservation, error: reservationError } = await service
    .from("community_message_attachments")
    .select("id,uploaded_by,storage_path,mime_type,byte_size,status")
    .eq("id", attachmentId)
    .eq("uploaded_by", authData.user.id)
    .maybeSingle();

  if (reservationError) {
    console.error("Community attachment reservation lookup failed:", reservationError.code, reservationError.message);
    return json({ error: "Lecture de la réservation impossible. Réessaie plus tard.", code: reservationError.code }, 500, origin);
  }
  if (!reservation) return json({ error: "Réservation introuvable." }, 404, origin);
  if (reservation.status === "finalized") return json({ ok: true, status: "finalized" }, 200, origin);
  if (reservation.status !== "pending") return json({ error: "Réservation non active." }, 409, origin);

  const { data: file, error: downloadError } = await service.storage
    .from("community-attachments")
    .download(reservation.storage_path);

  if (downloadError || !file) {
    const cleaned = await rejectPendingReservation(service, caller, null, attachmentId);
    if (!cleaned) {
      return json({ error: "Fichier introuvable, mais la réservation n'a pas pu être libérée.", cleanup_pending: true }, 503, origin);
    }
    return json({ error: "Fichier téléversé introuvable. La réservation a été libérée." }, 422, origin);
  }

  if (file.size !== Number(reservation.byte_size) || file.size < 1 || file.size > 10 * 1024 * 1024) {
    const cleaned = await rejectPendingReservation(service, caller, reservation.storage_path, attachmentId);
    if (!cleaned) {
      return json({ error: "Fichier rejeté, mais le nettoyage doit être réessayé.", cleanup_pending: true }, 503, origin);
    }
    return json({ error: "La taille réelle du fichier ne correspond pas à la réservation." }, 422, origin);
  }

  const bytes = new Uint8Array(await file.arrayBuffer());
  const actualMime = detectMime(bytes);
  if (!actualMime || actualMime !== reservation.mime_type) {
    const cleaned = await rejectPendingReservation(service, caller, reservation.storage_path, attachmentId);
    if (!cleaned) {
      return json({ error: "Type de fichier rejeté, mais le nettoyage doit être réessayé.", cleanup_pending: true }, 503, origin);
    }
    return json({ error: "Le contenu réel du fichier ne correspond pas au type annoncé." }, 422, origin);
  }

  const { error: finalizeError } = await caller.rpc("community_finalize_message_attachment", {
    p_attachment_id: attachmentId,
  });
  if (finalizeError) {
    if (finalizeError.code === "42501") {
      const cleaned = await rejectPendingReservation(service, caller, reservation.storage_path, attachmentId);
      if (!cleaned) {
        return json({
          error: "L'accès au groupe a été refusé, mais le nettoyage du fichier doit être réessayé.",
          code: finalizeError.code,
          cleanup_pending: true,
        }, 503, origin);
      }
      return json({
        error: "L'accès au groupe a été retiré. Le fichier téléversé a été supprimé et la réservation libérée.",
        code: finalizeError.code,
      }, 403, origin);
    }
    return json({ error: "Vérification réussie, mais publication impossible. Tu peux réessayer.", code: finalizeError.code }, 409, origin);
  }

  return json({ ok: true, status: "finalized" }, 200, origin);
});
