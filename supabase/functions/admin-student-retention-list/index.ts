import { createClient } from "npm:@supabase/supabase-js@2.120.0";

// Production-only allowlist. Preview/Staging origins are intentionally excluded.
const allowedOrigins = new Set([
  "https://nexus-science-rho.vercel.app",
  "https://nexus-science-jyg5frbeb-mkasongajunior-6102.vercel.app",
]);

function corsHeaders(origin: string | null): Headers {
  const headers = new Headers({
    "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    "Vary": "Origin",
  });
  if (origin && allowedOrigins.has(origin)) {
    headers.set("Access-Control-Allow-Origin", origin);
  }
  return headers;
}

const json = (body: unknown, status = 200, origin: string | null = null) => {
  const headers = corsHeaders(origin);
  headers.set("Content-Type", "application/json");
  headers.set("Cache-Control", "no-store");
  return new Response(JSON.stringify(body), { status, headers });
};

Deno.serve(async (request: Request) => {
  const origin = request.headers.get("Origin");
  if (origin && !allowedOrigins.has(origin)) {
    return json({ error: "Origin not allowed" }, 403, null);
  }
  if (request.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders(origin) });
  }
  if (request.method !== "POST") return json({ error: "Method not allowed" }, 405, origin);

  const authorization = request.headers.get("Authorization");
  const url = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!authorization?.startsWith("Bearer ") || !url || !anonKey || !serviceKey) {
    return json({ error: "Authentication or server configuration missing" }, 401, origin);
  }

  const token = authorization.slice(7);
  const caller = createClient(url, anonKey, {
    global: { headers: { Authorization: authorization } },
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const service = createClient(url, serviceKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  const { data: authData, error: authError } = await caller.auth.getUser(token);
  if (authError || !authData.user) return json({ error: "Invalid session" }, 401, origin);

  const { data: profile, error: profileError } = await service
    .from("profiles").select("role").eq("id", authData.user.id).maybeSingle();
  if (profileError || profile?.role !== "admin") {
    return json({ error: "Administrator access required" }, 403, origin);
  }

  const { data: currentProfile, error: currentProfileError } = await service
    .from("profiles").select("role").eq("id", authData.user.id).maybeSingle();
  if (currentProfileError || currentProfile?.role !== "admin") {
    return json({ error: "Administrator privileges are no longer active" }, 403, origin);
  }

  const { data, error } = await service.rpc("admin_list_student_retention_cases");
  if (error) {
    console.error("Admin retention list failed", error.code ?? "database_error");
    return json({ error: "Unable to load account-retention cases" }, 500, origin);
  }

  return json({ cases: data ?? [] }, 200, origin);
});
