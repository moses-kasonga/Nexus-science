# NEXUS–MOÏSE × ChatGPT OAuth 2.1 / MCP — Security Design Review

Date: 2026-12-11
Status: design only — no OAuth endpoint, database migration, secret, or deployment has been created.

## 1. Executive decision

Do not connect ChatGPT to the current JSON bridge yet.

The current prototype is a private REST relay protected by a static agent token plus a NEXUS Supabase user access token. ChatGPT's custom MCP connection expects a remote MCP server and an OAuth authorization-code flow with PKCE (S256), resource/audience binding, metadata discovery, and per-request token validation. ChatGPT does not accept a custom API key as a substitute for OAuth in this flow.

The safe target is a dedicated read-only MCP server on NEXUS, using the existing Supabase Auth identity and existing MOÏSE chat backend. The first and only tool should be `moise_chat`. No group, profile, assessment, admin, or write tools are in scope.

## 2. Verified environment facts

- NEXUS repository is React 18 + Vite 5 + React Router 6, not Next.js.
- Vercel Functions are served from `api/**/*.js`; `vercel.json` sets `maxDuration: 60`.
- Existing MOÏSE relay is `server/moise-proxy.js` and `api/moise/nexus/chat.js`. Keep these unchanged.
- The isolated prototype lives on `feature/ai-agent-bridge`; the comparison against the repository base reports six added files and no modified/deleted existing files.
- The staging Supabase project `nexus-science-staging` (ref `wxszuziqcbobzzunocyd`) is active.
- Staging has a `private` schema and `profiles` table with `id`, `first_name`, `last_name`, `email`, `role`, `avatar_url`, `bio`, `created_at`, `updated_at`, and `preferred_language`. RLS is enabled on `profiles`.
- Staging has no OAuth-, agent-, or token-named tables/functions in the inspected schemas. Its current `consume_moise_quota()` is a SECURITY DEFINER function with an empty search_path and no arguments.
- Staging migration history extends through `20261211081828` (2026-12-11), while the Git repository's main/base commit is `0810d9dd839199a92e797359eeef6fb6945ee2db` (2026-11-18). This is material repository/database migration drift.

Because of this drift, do not write or apply an OAuth SQL migration until the staging migration history and repository migration files have been reconciled and backed up.

## 3. ChatGPT protocol requirements

Implement the MCP authorization contract, not a bespoke bearer-token shortcut:

1. HTTPS-only MCP endpoint, for example `POST /api/mcp` (and streaming HTTP response support).
2. Protected-resource metadata at `/.well-known/oauth-protected-resource`.
3. Authorization-server metadata at `/.well-known/oauth-authorization-server` (or the correctly issuer-scoped equivalent).
4. OAuth 2.1 Authorization Code flow with PKCE S256. Reject missing/incorrect `state`, `code_challenge`, `code_verifier`, client, redirect URI, scope, or resource.
5. Preserve the exact `resource` value from authorization through token exchange and bind the issued token audience to that resource.
6. Publish issuer, authorization endpoint, token endpoint, supported response/grant types, token endpoint authentication methods, scopes, and `code_challenge_methods_supported: ["S256"]`.
7. Identify ChatGPT using Client ID Metadata Documents (CIMD) where selected by the ChatGPT connector setup, or use Dynamic Client Registration (DCR) with strict client/redirect validation. Do not accept arbitrary redirect URIs.
8. Return an authorization-response `iss` parameter only if it is consistently supported on success and error responses. The exact redirect URI must be copied from the ChatGPT MCP setup UI; never guess it.
9. Validate issuer, audience/resource, expiry, grant status, and scopes on every MCP request. Return a 401 challenge referencing protected-resource metadata when credentials are absent or invalid.
10. Support refresh-token rotation and revocation; do not rely on a one-hour access token without a refresh strategy.

Reference: OpenAI developer docs, Authentication for MCP plugins and custom MCP servers:
https://developers.openai.com/plugins/build/auth

## 4. Recommended user authorization flow

1. ChatGPT requests protected-resource metadata and discovers NEXUS authorization metadata.
2. ChatGPT redirects the user to NEXUS `/oauth/authorize` with `client_id`, exact `redirect_uri`, `state`, `code_challenge`, `code_challenge_method=S256`, requested `scope`, and `resource`.
3. NEXUS shows its own login/consent screen. If no valid Supabase session exists, the user signs in through the existing NEXUS Supabase Auth UI.
4. The consent screen explains the exact capability: “Allow ChatGPT to send text questions to MOÏSE under your NEXUS account and consume your existing daily MOÏSE quota.” It does not authorize other NEXUS data or actions.
5. Server verifies the session with Supabase Auth `getUser()`; it must not trust a user ID supplied by the browser. The user identity comes from the verified JWT.
6. Server creates a short-lived, single-use authorization code bound to the client, exact redirect URI, PKCE challenge, resource, scopes, and user.
7. ChatGPT exchanges the code at `/oauth/token`. The server verifies PKCE, consumes the code atomically, and issues an opaque access token plus a rotating refresh token.
8. ChatGPT calls the MCP endpoint with `Authorization: Bearer <access_token>`.
9. MCP verifies token state, resource, expiry, and scope. It resolves the associated NEXUS session server-side and calls the existing MOÏSE backend using the user's Supabase JWT. The user's normal MOÏSE role checks and daily quota remain authoritative.
10. The user can revoke the grant from NEXUS account settings. Revocation invalidates access and refresh tokens immediately.

The Supabase access/refresh tokens must never be returned to ChatGPT, placed in a prompt, or stored in browser-visible OAuth token claims.

## 5. Persistence and database security

A robust implementation needs persistent, atomic one-time code consumption and refresh-token rotation. In-memory maps are not acceptable on Vercel because instances are ephemeral and requests can land on different instances.

Candidate private tables (names are provisional; do not create until migration drift is reconciled):

- `private.agent_oauth_clients`: approved client identifiers, client metadata/redirect allowlist, status, timestamps.
- `private.agent_oauth_authorization_codes`: hash of a high-entropy one-time code, user ID, client ID, redirect URI, PKCE challenge, resource, scopes, expiry, consumed timestamp.
- `private.agent_oauth_grants`: user ID, client ID, approved scopes, encrypted Supabase refresh token/session material, grant/revocation timestamps.
- `private.agent_oauth_tokens`: hashes of opaque access/refresh tokens, grant ID, expiry, rotation/revocation metadata.

Security constraints:

- No plaintext Supabase access/refresh token, OAuth access token, or OAuth refresh token in database rows, logs, telemetry, or browser storage.
- Encrypt Supabase session material at rest with AES-256-GCM and a dedicated server-only key; store nonce and authentication tag. Key rotation and recovery must be documented.
- Store only hashes of OAuth authorization codes and OAuth bearer/refresh tokens.
- Generate tokens with cryptographically secure random bytes (at least 256 bits).
- Use short-lived authorization codes (about 2 minutes), short-lived access tokens (about 10 minutes), rotating refresh tokens, reuse detection, and grant revocation.
- Atomic SQL functions must consume codes and rotate refresh tokens exactly once. SECURITY DEFINER functions must use `SET search_path = ''`, fully qualify all objects, validate every input, and have explicit EXECUTE grants. No general table privileges for anon/authenticated.
- Keep private tables outside the Data API exposed schemas. Do not use service_role in the browser. Prefer narrow, audited RPCs and the verified user JWT for consent creation.
- Use the existing MOÏSE role checks and `consume_moise_quota()`; never grant ChatGPT a teacher/admin role or direct database access.
- Redact Authorization headers, cookies, codes, refresh tokens, and session material from logs.

## 6. Initial tool policy

Only one tool is approved for the first release:

- `moise_chat`: sends text to MOÏSE as the currently authorized NEXUS user; respects the user's MOÏSE quota and role; returns MOÏSE's text response.

Not allowed in the first release:

- reading profiles, emails, student lists, courses, assessments, scores, messages, or private community data;
- joining groups, sending community messages, changing profiles, grading, deleting, publishing, or admin actions;
- arbitrary SQL, arbitrary URL fetch, shell, GitHub write, Vercel deployment, or general-purpose HTTP proxy tools.

ChatGPT must not receive a static NEXUS agent secret. The OAuth access token is the MCP credential. Any internal relay secret stays server-side and is not a substitute for OAuth.

## 7. Required environment variables (Preview only)

Dedicated names; no fallback to production or existing shared variables:

- `NEXUS_OAUTH_ISSUER`
- `NEXUS_MCP_RESOURCE_URL`
- `NEXUS_OAUTH_ENCRYPTION_KEY`
- `NEXUS_OAUTH_SIGNING_KEY` (only if signed access tokens are selected; opaque tokens are preferred)
- `NEXUS_AGENT_BRIDGE_MOISE_URL`
- `NEXUS_AGENT_BRIDGE_MOISE_BYPASS_SECRET`
- `NEXUS_AGENT_BRIDGE_SUPABASE_URL`
- `NEXUS_AGENT_BRIDGE_SUPABASE_PUBLISHABLE_KEY`

Do not create these in Vercel or add secret values to Git in this review stage.

## 8. Blocking issues before implementation

1. Reconcile Git migrations with the staging database migration history. Staging is substantially ahead of the repository baseline.
2. Obtain the exact ChatGPT redirect URI and decide CIMD vs DCR from the ChatGPT MCP connection setup. Do not guess a callback.
3. Confirm the canonical NEXUS staging URL and the separate MOÏSE staging URL; ensure neither points to production.
4. Design and review the consent UI and grant-revocation UX.
5. Write and review the SQL migration, RPC grants, and RLS/security tests before applying anything to staging.
6. Implement OAuth metadata, authorize/token/revoke endpoints, and MCP streaming HTTP endpoint on the feature branch.
7. Test with two separate NEXUS accounts, wrong client, wrong redirect URI, wrong PKCE verifier, replayed code, wrong resource/audience, expired/revoked token, refresh-token reuse, quota exhaustion, and upstream failure.
8. Only after all tests pass, deploy a Preview build. Production remains out of scope and requires separate explicit approval.

## 9. Safety status

- No Supabase migration applied.
- No Supabase table/function/policy changed.
- No Vercel environment variable changed.
- No deployment or merge to main.
- This document is an implementation plan, not a claim that ChatGPT is connected.
