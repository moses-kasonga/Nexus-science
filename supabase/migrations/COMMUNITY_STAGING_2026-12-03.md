# NEXUS COMMUNITY — Staging implementation (2026-12-03)

## Scope

NEXUS COMMUNITY is an integrated module in the existing NEXUS SCIENCE application. It reuses the existing Supabase Auth users and profiles. Phase 1 is text-first and does not use Daily.co, audio, or video.

## Database deployment

Applied to Supabase Staging only: \`wxszuziqcbobzzunocyd\` (eu-west-2).

Community migration versions:

- 20261203163109 — community foundation
- 20261203163132 — foundation hardening
- 20261203163302 — membership requests, moderation, ownership transfer
- 20261203163359 — joined_at lifecycle fix
- 20261203163459 — group messages and text Live sessions
- 20261203163617 — private attachments and upload reservation/finalization
- 20261203163641 — restrict direct message types and enable full Realtime updates
- 20261203163921 — exclude group owners and active moderators from student retention
- 20261203164020 — enforce access to linked courses
- 20261203164153 — heartbeat-backed Live presence
- 20261203164615 — prevent NULL-host authorization bypass
- 20261203164659 — preserve finalized attachment metadata on account deletion
- 20261203164751 — safe group deletion and Storage cleanup lifecycle
- 20261203164808 — allow the requester to retry a pending group deletion

## Implemented

- FR / EN / PT / ES community route and navigation.
- Community preferences: education level and exactly two subjects.
- Public/private groups, optional course linking, join requests and active membership.
- Group-local \`owner_moderator\` role, moderation actions and ownership transfer.
- Group chat with private attachments (JPEG, PNG, WEBP, PDF; 10 MB limit).
- Server-side file-signature validation before an attachment message is published.
- Text-only Révision Live with one active session per group, participant join/leave, controlled speaker promotion, and 90-second heartbeat expiry.
- Group deletion through a JWT-protected Edge Function; Storage objects are removed before the database cascade.
- Retention exclusions for group owners and active moderators.

## Security and verification

- RLS enabled on all Community tables.
- Direct client writes to Live session/participant state are revoked; state changes use authenticated RPCs.
- Direct group deletion is revoked; the deletion workflow is owner/admin-controlled and retryable.
- Community attachments use a private bucket and reservation-specific Storage paths.
- Both Community Edge Functions are ACTIVE on Staging with \`verify_jwt=true\`.
- Security Advisor returned no findings matching Community or Live objects.
- Transactional checks passed for public group creation, private membership approval, ownership transfer, Live session lifecycle and heartbeat, attachment reservation visibility, retention exclusion, and safe group deletion.
- A direct \`authenticated\`-role RLS test passed for group creation and message insertion.
- GitHub CI passed; Vercel Preview build reached READY.

## Not yet verified

- Full browser walkthrough with multiple real user accounts (owner, moderator, ordinary member, non-member).
- End-to-end file upload and signed download through the deployed Preview.
- Visual/accessibility review on mobile devices.
- Automated cleanup of abandoned pending uploads after a long interruption.

## Release boundary

- Source branch: \`feat/community-foundation\`.
- Draft PR: https://github.com/moses-kasonga/Nexus-science/pull/19
- PR base: \`security/remediation-2026-11\` (the deployed source line); \`main\` is stale and was not used as the base.
- Vercel Preview uses the dedicated Staging Supabase URL.
- No Production Supabase migration, Edge Function deployment, or Production Vercel alias change was performed.
- Do not merge the PR or deploy to Production until the multi-user browser and attachment tests pass.
