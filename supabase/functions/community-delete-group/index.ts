import { createClient } from "npm:@supabase/supabase-js@2.120.0";

const appOrigin = Deno.env.get("APP_ORIGIN") ?? "";
const configuredOrigins = (Deno.env.get("APP_ALLOWED_ORIGINS") ?? appOrigin)
  .split(",").map((value) => value.trim()).filter(Boolean);
const allowedOrigins = new Set([
  ...configuredOrigins,
  "https://nexus-science-7wtz2gu6o-mkasongajunior-6102.vercel.app",
  "https://nexus-science-git-feat-community-res-70a619-mkasongajunior-6102.vercel.app"
]);
const cors = (origin: string | null) => ({
  ...(origin && allowedOrigins.has(origin) ? { "Access-Control-Allow-Origin": origin } : {}),
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Vary": "Origin",
});
const json = (body: unknown, status = 200, origin: string | null = null) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { ...cors(origin), "Content-Type": "application/json", "Cache-Control": "no-store" },
  });
const validOrigin = (value: string) => {
  try { const parsed = new URL(value); return parsed.protocol === "https:" && parsed.origin === value; }
  catch { return false; }
};
const validUuid = (value: string) =>
  /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(value);

Deno.serve(async (request) => {
  const origin = request.headers.get("Origin");
  if (request.method === "OPTIONS") return new Response("ok", { headers: cors(origin) });
  if (request.method !== "POST") return json({ error: "Méthode non autorisée." }, 405, origin);

  const authorization = request.headers.get("Authorization") ?? "";
  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!authorization.startsWith("Bearer ") || !supabaseUrl || !anonKey || !serviceKey) {
    return json({ error: "Session ou configuration manquante." }, 401, origin);
  }
  if (allowedOrigins.size === 0 || ![...allowedOrigins].every(validOrigin)) {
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

  let payload: { group_id?: string };
  try { payload = await request.json(); }
  catch { return json({ error: "Corps de requête invalide." }, 400, origin); }
  const groupId = payload.group_id?.trim() ?? "";
  if (!validUuid(groupId)) return json({ error: "Identifiant de groupe invalide." }, 400, origin);

  const { data: deletion, error: beginError } = await caller.rpc("community_begin_group_deletion", {
    p_group_id: groupId,
  });
  if (beginError || !deletion) {
    return json({ error: beginError?.message ?? "Suppression non autorisée." }, beginError?.code === "42501" ? 403 : 404, origin);
  }

  const bucket = service.storage.from("community-attachments");
  const paths: string[] = [];

  const collectFiles = async (prefix: string, depth = 0): Promise<string[]> => {
    if (depth > 4) throw new Error("Profondeur de stockage inattendue.");
    const collected: string[] = [];
    let offset = 0;
    const pageSize = 100;
    while (true) {
      const { data, error } = await bucket.list(prefix, {
        limit: pageSize,
        offset,
        sortBy: { column: "name", order: "asc" },
      });
      if (error) throw error;
      for (const item of data ?? []) {
        const path = prefix ? prefix + "/" + item.name : item.name;
        if (item.id === null) collected.push(...await collectFiles(path, depth + 1));
        else collected.push(path);
      }
      if (!data || data.length < pageSize) break;
      offset += pageSize;
    }
    return collected;
  };

  try {
    paths.push(...await collectFiles(groupId));
    for (let offset = 0; offset < paths.length; offset += 100) {
      const batch = paths.slice(offset, offset + 100);
      if (batch.length === 0) continue;
      const { error: removeError } = await bucket.remove(batch);
      if (removeError) throw removeError;
    }
  } catch (error) {
    console.error("Community group storage cleanup failed", error instanceof Error ? error.message : "storage_error");
    return json({ error: "Le nettoyage des pièces jointes a échoué. La suppression peut être relancée." }, 503, origin);
  }

  const { error: finalizeError } = await caller.rpc("community_finalize_group_deletion", {
    p_group_id: groupId,
  });
  if (finalizeError) {
    console.error("Community group database finalization failed", finalizeError.code ?? "database_error");
    return json({ error: "Les fichiers ont été nettoyés, mais la suppression finale doit être relancée." }, 409, origin);
  }

  return json({ ok: true, deleted: true, removed_files: paths.length }, 200, origin);
});
