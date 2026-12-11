# NEXUS–MOÏSE Agent Bridge (prototype)

## Scope

This prototype adds two isolated Vercel Functions. It does not modify the existing MOÏSE proxy, the React/Vite frontend, Supabase schema, or any existing API route.

- GET /api/agents/bridge/status — authenticated, non-sensitive readiness information.
- POST /api/agents/bridge/chat — sends a bounded text conversation to the existing MOÏSE chat route and converts its SSE response to JSON.

The bridge is read-only. It does not execute tools, access user records beyond session verification, write to Supabase, alter GitHub, or deploy applications.

## Required server-side environment variables

Configure these only in a non-production Vercel Preview environment after review:

- NEXUS_AGENT_BRIDGE_TOKEN — random secret with at least 32 bytes of entropy. It is supplied in the x-nexus-agent-token header.
- NEXUS_AGENT_BRIDGE_MOISE_URL — the dedicated MOÏSE STAGING origin.
- NEXUS_AGENT_BRIDGE_MOISE_BYPASS_SECRET — the bypass secret for that STAGING deployment only.
- NEXUS_AGENT_BRIDGE_SUPABASE_URL — the dedicated NEXUS STAGING Supabase URL.
- NEXUS_AGENT_BRIDGE_SUPABASE_PUBLISHABLE_KEY — the publishable key for that same STAGING Supabase project.

All four endpoint values must refer to STAGING resources. Do not point them at production. The code deliberately does not fall back to the existing MOISE_PREVIEW_URL, production bypass secret, or general VITE Supabase variables. Never put secrets in browser code, a public .env file, a prompt, or a Git commit. Do not configure production values during this prototype stage.

## Authentication model

Every chat request requires both:

1. x-nexus-agent-token: identifies the approved agent integration.
2. Authorization: Bearer <NEXUS user access token>: delegates the request to a real signed-in NEXUS user.

The user access token is verified with Supabase Auth. The existing consume_moise_quota RPC is called using that same user's JWT. MOÏSE then performs its own JWT and profile-role checks using its existing middleware.

Do not ask a user to paste a session token into a ChatGPT conversation. A production ChatGPT connection still needs a secure OAuth/session-delegation mechanism so the user token is obtained without exposing it to the model. Until that is implemented and reviewed, this endpoint is a backend prototype, not a live ChatGPT connection.

## Request contract

POST /api/agents/bridge/chat
Content-Type: application/json
x-nexus-agent-token: <configured-agent-secret>
Authorization: Bearer <nexus-user-access-token>

Example JSON body:

{
  "language": "fr",
  "messages": [
    { "role": "user", "content": "Analyse cette proposition technique." }
  ]
}

Limits: JSON body 32 KB; 1–12 messages; 4,000 characters per message; text only; final message must be from the user; output capped at 32,000 characters; upstream timeout 45 seconds (below the Vercel 60-second function limit). Supported interface languages: fr, en, pt, es.

## Response contract

{
  "ok": true,
  "content": "...",
  "provider": "Gemini",
  "model": "..."
}

The endpoint returns generic errors and does not forward raw upstream provider errors or secrets.

## Verification checklist before Preview deployment

1. Run node --check on the new JavaScript files.
2. Run the unit tests in server/agent-bridge.test.js with node --test.
3. Deploy only a Preview deployment from feature/ai-agent-bridge.
4. Configure a Preview-only bridge token and verify wrong/missing token, expired user token, missing role, quota rejection, provider failure, size limits, and successful text response.
5. Confirm existing /api/moise/nexus/chat and /api/moise/nexus/chat/status routes remain unchanged.
6. Do not merge to main or deploy Production without a separate explicit approval.

## Known limitations

- No persistent shared transcript; each request supplies its bounded conversation history.
- No MCP server or OAuth delegation is implemented yet. The reviewed target architecture is documented in [chatgpt-oauth-security-design.md](./chatgpt-oauth-security-design.md). No tool execution, database writes, or autonomous actions are enabled.
- This prototype depends on the existing MOÏSE route and quota RPC. It is not a claim that ChatGPT and MOÏSE are already connected.
