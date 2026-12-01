# Security Policy

## Supported branch

Security fixes are developed and validated on the `security/remediation-2026-11` branch before any production release.

## Reporting a vulnerability

Do not publish exploitable vulnerability details in a public issue. Use GitHub's private vulnerability reporting feature for this repository when it is enabled. Otherwise contact the repository maintainer privately through GitHub and provide a concise reproduction, affected component, impact, and suggested mitigation.

Do not include passwords, access tokens, service-role keys, SMTP credentials, personal records, or production database exports in a report.

## Deployment boundaries

- The security remediation workflow deploys Edge Functions only to the staging Supabase project `wxszuziqcbobzzunocyd`.
- Production Supabase project `zggyzsnracscupaigjcs` is not a target of the remediation workflow.
- Production releases require a separately reviewed change and explicit release approval.
- Never place Supabase service-role keys, SMTP credentials, Gemini API keys, or Vercel protection-bypass secrets in frontend variables or source control.

## Required verification

Before merging security changes:
- CI must pass typecheck, production build, and `npm audit`.
- Supabase migrations must be present in source control and reconciled with the target database history.
- RLS, function privileges, Storage policies, and Edge Function authentication must be reviewed for the affected resources.
- Test user access with separate student, teacher, and administrator roles.
