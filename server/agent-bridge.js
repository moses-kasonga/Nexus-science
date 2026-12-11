import { timingSafeEqual } from "node:crypto";

const JSON_HEADERS = {
  "Content-Type": "application/json; charset=utf-8",
  "Cache-Control": "no-store",
  "X-Content-Type-Options": "nosniff",
};

const MAX_BODY_BYTES = 32 * 1024;
const MAX_MESSAGES = 12;
const MAX_MESSAGE_CHARS = 4_000;
const MAX_RESPONSE_CHARS = 32_000;
const UPSTREAM_TIMEOUT_MS = 45_000; // Vercel route maxDuration is 60 seconds.

function sendJson(res, status, payload, extraHeaders = {}) {
  res.statusCode = status;
  for (const [name, value] of Object.entries({ ...JSON_HEADERS, ...extraHeaders })) {
    res.setHeader(name, value);
  }
  res.end(JSON.stringify(payload));
}

function getSupabaseConfig() {
  const url = process.env.NEXUS_AGENT_BRIDGE_SUPABASE_URL;
  const key = process.env.NEXUS_AGENT_BRIDGE_SUPABASE_PUBLISHABLE_KEY;
  return url && key ? { url: url.replace(/\/$/, ""), key } : null;
}

function getBridgeConfig() {
  const upstreamOrigin = process.env.NEXUS_AGENT_BRIDGE_MOISE_URL;
  const bypassSecret = process.env.NEXUS_AGENT_BRIDGE_MOISE_BYPASS_SECRET;
  const agentToken = process.env.NEXUS_AGENT_BRIDGE_TOKEN;
  const supabase = getSupabaseConfig();

  return {
    upstreamOrigin: typeof upstreamOrigin === "string" ? upstreamOrigin.replace(/\/$/, "") : "",
    bypassSecret: typeof bypassSecret === "string" ? bypassSecret : "",
    agentToken: typeof agentToken === "string" ? agentToken : "",
    supabase,
    ready: Boolean(upstreamOrigin && bypassSecret && agentToken && supabase) && Buffer.byteLength(agentToken || "", "utf8") >= 32,
  };
}

export function safeSecretEquals(expected, received) {
  if (typeof expected !== "string" || typeof received !== "string" || !expected || !received) {
    return false;
  }
  const expectedBytes = Buffer.from(expected, "utf8");
  const receivedBytes = Buffer.from(received, "utf8");
  if (expectedBytes.length < 32 || expectedBytes.length !== receivedBytes.length) return false;
  return timingSafeEqual(expectedBytes, receivedBytes);
}

export function validateBridgePayload(value) {
  if (!value || typeof value !== "object" || Array.isArray(value)) return false;

  const messages = value.messages;
  const language = value.language;
  if (!Array.isArray(messages) || messages.length < 1 || messages.length > MAX_MESSAGES) return false;
  if (!messages[messages.length - 1] || messages[messages.length - 1].role !== "user") return false;

  const validMessages = messages.every((message) => (
    message &&
    typeof message === "object" &&
    !Array.isArray(message) &&
    (message.role === "user" || message.role === "assistant") &&
    typeof message.content === "string" &&
    message.content.trim().length > 0 &&
    message.content.length <= MAX_MESSAGE_CHARS &&
    message.attachment === undefined
  ));

  if (!validMessages) return false;
  if (language !== undefined && (
    typeof language !== "string" ||
    !["fr", "en", "pt", "es", "français", "anglais", "portugais", "espagnol"].includes(language.toLowerCase())
  )) return false;

  return true;
}

async function readJsonBody(req) {
  const chunks = [];
  let size = 0;

  for await (const chunk of req) {
    size += chunk.length;
    if (size > MAX_BODY_BYTES) {
      const error = new Error("Request body too large.");
      error.code = "body_too_large";
      throw error;
    }
    chunks.push(Buffer.from(chunk));
  }

  try {
    return JSON.parse(Buffer.concat(chunks).toString("utf8"));
  } catch {
    const error = new Error("Invalid JSON request body.");
    error.code = "invalid_json";
    throw error;
  }
}

function bearerToken(value) {
  if (typeof value !== "string") return null;
  const match = value.match(/^Bearer\s+([^\s]+)$/i);
  return match ? match[1] : null;
}

async function fetchWithTimeout(url, options, timeoutMs = 5_000) {
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), timeoutMs);

  try {
    return await fetch(url, { ...options, signal: controller.signal });
  } finally {
    clearTimeout(timeout);
  }
}

async function verifyNexusSession(config, authorization) {
  try {
    const response = await fetchWithTimeout(config.url + "/auth/v1/user", {
      method: "GET",
      headers: {
        Authorization: authorization,
        apikey: config.key,
        Accept: "application/json",
      },
    });

    if (response.status === 401 || response.status === 403) return "invalid";
    if (!response.ok) return "unavailable";

    const user = await response.json().catch(() => null);
    return user && typeof user.id === "string" ? "valid" : "invalid";
  } catch {
    return "unavailable";
  } finally {
    // fetchWithTimeout clears its timer; this finally keeps the Supabase boundary explicit.
  }
}

async function consumeUserQuota(config, authorization) {
  try {
    const response = await fetchWithTimeout(config.url + "/rest/v1/rpc/consume_moise_quota", {
      method: "POST",
      headers: {
        Authorization: authorization,
        apikey: config.key,
        "Content-Type": "application/json",
        Accept: "application/json",
      },
      // The production RPC currently has no arguments. Do not send p_limit.
      body: "{}",
    });

    if (response.status === 401 || response.status === 403) return "invalid";
    if (!response.ok) return "unavailable";

    const result = await response.json().catch(() => null);
    const row = Array.isArray(result) ? result[0] : result;
    if (!row || typeof row.is_allowed !== "boolean") return "unavailable";
    return row.is_allowed ? "allowed" : "exceeded";
  } catch {
    return "unavailable";
  } finally {
    // fetchWithTimeout clears its timer; this finally keeps the Supabase boundary explicit.
  }
}

function parseSseEvent(line, state) {
  if (!line.startsWith("data:")) return;
  const raw = line.slice(5).trim();
  if (!raw || raw === "[DONE]") return;

  let event;
  try {
    event = JSON.parse(raw);
  } catch {
    return;
  }

  if (event.type === "delta" && typeof event.text === "string") {
    state.content += event.text;
    if (state.content.length > MAX_RESPONSE_CHARS) {
      const error = new Error("MOÏSE response exceeded the bridge limit.");
      error.code = "response_too_large";
      throw error;
    }
  } else if (event.type === "done") {
    const content = typeof event.content === "string" ? event.content : state.content;
    if (!content.trim()) {
      const error = new Error("MOÏSE returned an empty response.");
      error.code = "empty_response";
      throw error;
    }
    if (content.length > MAX_RESPONSE_CHARS) {
      const error = new Error("MOÏSE response exceeded the bridge limit.");
      error.code = "response_too_large";
      throw error;
    }
    state.result = {
      content,
      provider: typeof event.provider === "string" ? event.provider.slice(0, 40) : "MOÏSE",
      model: typeof event.model === "string" ? event.model.slice(0, 80) : null,
    };
  } else if (event.type === "error") {
    const error = new Error("MOÏSE reported an upstream error.");
    error.code = "upstream_error";
    throw error;
  }
}

async function readMoiseStream(response) {
  if (!response.body) throw new Error("MOÏSE returned no response stream.");

  const reader = response.body.getReader();
  const decoder = new TextDecoder();
  const state = { content: "", result: null };
  let buffer = "";

  try {
    while (true) {
      const result = await reader.read();
      if (result.done) break;

      buffer += decoder.decode(result.value, { stream: true });
      const lines = buffer.split("\n");
      buffer = lines.pop() ?? "";
      for (const line of lines) parseSseEvent(line.trimEnd(), state);
    }

    buffer += decoder.decode();
    if (buffer.trim()) parseSseEvent(buffer.trimEnd(), state);
    if (!state.result) throw new Error("MOÏSE stream ended without a completion event.");
    return state.result;
  } catch (error) {
    await reader.cancel().catch(() => {});
    throw error;
  } finally {
    reader.releaseLock();
  }
}

function agentTokenFromRequest(req) {
  const value = req.headers["x-nexus-agent-token"];
  return typeof value === "string" ? value : null;
}

export async function handleAgentBridgeStatus(req, res) {
  if (req.method !== "GET") {
    sendJson(res, 405, { error: "Method not allowed.", code: "method_not_allowed" }, { Allow: "GET" });
    return;
  }

  const config = getBridgeConfig();
  if (!config.agentToken || Buffer.byteLength(config.agentToken, "utf8") < 32) {
    sendJson(res, 503, { error: "The agent bridge is not configured.", code: "not_configured" });
    return;
  }
  if (!safeSecretEquals(config.agentToken, agentTokenFromRequest(req))) {
    sendJson(res, 401, { error: "Agent authentication is required.", code: "invalid_agent" });
    return;
  }

  sendJson(res, 200, {
    ok: true,
    bridge: "nexus-moise",
    protocol: "https-json",
    access: "read-only",
    capabilities: ["moise.text_chat"],
    requiresNexusUserSession: true,
    configured: config.ready,
  });
}

export async function handleAgentBridgeChat(req, res) {
  if (req.method !== "POST") {
    sendJson(res, 405, { error: "Method not allowed.", code: "method_not_allowed" }, { Allow: "POST" });
    return;
  }

  const config = getBridgeConfig();
  if (!config.agentToken || Buffer.byteLength(config.agentToken, "utf8") < 32) {
    sendJson(res, 503, { error: "The agent bridge is not configured.", code: "not_configured" });
    return;
  }
  if (!safeSecretEquals(config.agentToken, agentTokenFromRequest(req))) {
    sendJson(res, 401, { error: "Agent authentication is required.", code: "invalid_agent" });
    return;
  }
  if (!config.ready) {
    sendJson(res, 503, { error: "The agent bridge dependencies are not configured.", code: "dependencies_not_configured" });
    return;
  }

  const token = bearerToken(req.headers.authorization);
  if (!token) {
    sendJson(res, 401, { error: "A valid NEXUS user session is required.", code: "invalid_session" });
    return;
  }

  const contentType = req.headers["content-type"] || "";
  if (!String(contentType).toLowerCase().includes("application/json")) {
    sendJson(res, 415, { error: "Content-Type must be application/json.", code: "unsupported_media_type" });
    return;
  }

  let payload;
  try {
    payload = await readJsonBody(req);
  } catch (error) {
    const code = error?.code === "body_too_large" ? "body_too_large" : "invalid_json";
    const status = code === "body_too_large" ? 413 : 400;
    sendJson(res, status, { error: code === "body_too_large" ? "Request body too large." : "Invalid JSON request body.", code });
    return;
  }

  if (!validateBridgePayload(payload)) {
    sendJson(res, 400, {
      error: "The request must contain 1–12 text messages, with a user message last.",
      code: "invalid_payload",
    });
    return;
  }

  try {
    const authorization = "Bearer " + token;
    const session = await verifyNexusSession(config.supabase, authorization);
    if (session === "invalid") {
      sendJson(res, 401, { error: "A valid NEXUS user session is required.", code: "invalid_session" });
      return;
    }
    if (session === "unavailable") {
      sendJson(res, 503, { error: "NEXUS session verification is temporarily unavailable.", code: "auth_unavailable" });
      return;
    }

    const quota = await consumeUserQuota(config.supabase, authorization);
    if (quota === "invalid") {
      sendJson(res, 401, { error: "A valid NEXUS user session is required.", code: "invalid_session" });
      return;
    }
    if (quota === "exceeded") {
      sendJson(res, 429, { error: "Daily MOÏSE message limit reached.", code: "quota_exceeded" });
      return;
    }
    if (quota === "unavailable") {
      sendJson(res, 503, { error: "The usage quota is temporarily unavailable.", code: "quota_unavailable" });
      return;
    }

    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), UPSTREAM_TIMEOUT_MS);

    try {
      const upstream = await fetch(config.upstreamOrigin + "/api/nexus/chat", {
        method: "POST",
        headers: {
          Authorization: authorization,
          "x-vercel-protection-bypass": config.bypassSecret,
          "Content-Type": "application/json",
          Accept: "text/event-stream",
        },
        body: JSON.stringify({
          messages: payload.messages,
          ...(payload.language ? { language: payload.language } : {}),
        }),
        redirect: "manual",
        signal: controller.signal,
      });

      if (!upstream.ok) {
        const status = [401, 403, 429, 503].includes(upstream.status) ? upstream.status : 502;
        sendJson(res, status, {
          error: "The MOÏSE service could not complete the request.",
          code: "moise_unavailable",
        });
        return;
      }

      const result = await readMoiseStream(upstream);
      sendJson(res, 200, { ok: true, ...result });
    } catch (error) {
      const code = error?.code === "response_too_large"
        ? "response_too_large"
        : controller.signal.aborted
          ? "upstream_timeout"
          : "upstream_unavailable";
      sendJson(res, 502, {
        error: code === "upstream_timeout"
          ? "MOÏSE did not respond within the allowed time."
          : "The MOÏSE service is temporarily unavailable.",
        code,
      });
    } finally {
      clearTimeout(timeout);
    }
  } catch {
    sendJson(res, 503, {
      error: "The NEXUS agent bridge could not complete the request.",
      code: "bridge_unavailable",
    });
  }
}
