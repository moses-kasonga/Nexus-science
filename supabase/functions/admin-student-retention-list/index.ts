import { createClient } from "npm:@supabase/supabase-js@2.120.0";

// Staging Preview branch alias only. Production uses a separately configured Edge Function deployment.
const corsHeaders = {
  "Access-Control-Allow-Origin": "https://nexus-science-git-security-remediati-7fcd3f-mkasongajunior-6102.vercel.app",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Vary": "Origin",
};

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json", "Cache-Control": "no-store" },
  });

Deno.serve(async (request: Request) => {
  if (request.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (request.method !== "POST") return json({ error: "Method not allowed" }, 405);

  const authorization = request.headers.get("Authorization");
  const url = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!authorization?.startsWith("Bearer ") || !url || !anonKey || !serviceKey) {
    return json({ error: "Authentication or server configuration missing" }, 401);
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
  if (authError || !authData.user) return json({ error: "Invalid session" }, 401);

  const { data: profile, error: profileError } = await service
    .from("profiles").select("role").eq("id", authData.user.id).maybeSingle();
  if (profileError || profile?.role !== "admin") {
    return json({ error: "Administrator access required" }, 403);
  }

  const { data: currentProfile, error: currentProfileError } = await service
    .from("profiles").select("role").eq("id", authData.user.id).maybeSingle();
  if (currentProfileError || currentProfile?.role !== "admin") {
    return json({ error: "Administrator privileges are no longer active" }, 403);
  }

  const { data, error } = await service.rpc("admin_list_student_retention_cases");
  if (error) {
    console.error("Admin retention list failed", error.code ?? "database_error");
    return json({ error: "Unable to load account-retention cases" }, 500);
  }

  return json({ cases: data ?? [] });
});
