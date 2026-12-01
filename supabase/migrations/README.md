# Migration history reconciliation — NEXUS SCIENCE

## Safety rule

**Do not run `supabase db push`, `supabase migration up`, or an automated schema deployment against either the staging or production project until this inventory has been reconciled and reviewed.** Production project `zggyzsnracscupaigjcs` is outside the remediation workflow and must remain untouched.

The staging database was initialized from a production-derived schema baseline and a set of staged migrations whose database version identifiers do not all match the historical SQL filenames committed in this repository. The mismatch is not evidence that the SQL files are safe to replay.

## Staging snapshot (2026-12-01)

The staging migration inventory contains **31 applied entries**. This branch contains **42 SQL migration files**.

Two recent retention migrations have exact timestamp-aligned filenames:
- `20261201073348_fix_student_retention_finalizer_recovery_identity_check.sql`
- `20261201073531_restrict_profile_self_update_to_preferred_language.sql`

### Applied in staging, but without an exact matching filename

The following entries exist in `supabase_migrations.schema_migrations` in staging, but the repository does not contain a file with the same version prefix:

| Applied version | Staging name | Notes |
| --- | --- | --- |
| `20261123143951` | `baseline_prod_structure_tables` | Staging baseline snapshot |
| `20261123144007` | `baseline_prod_public_functions` | Staging baseline snapshot |
| `20261123144011` | `baseline_prod_rls_policies` | Staging baseline snapshot |
| `20261123144016` | `baseline_prod_public_triggers` | Staging baseline snapshot |
| `20261123144022` | `baseline_storage_object_policies` | Staging baseline snapshot |
| `20261123144025` | `baseline_auth_user_trigger` | Staging baseline snapshot |
| `20261123144045` | `baseline_prod_function_privileges` | Staging baseline snapshot |
| `20261123144850` | `align_wrappers_extension_for_staging` | Staging-only alignment |
| `20261123145644` | `align_public_default_privileges_with_production` | Staging-only alignment |
| `20261123150707` | `revoke_stale_teacher_access` | Historical SQL exists with another prefix |
| `20261123152158` | `harden_assessment_submission_and_grading` | Historical SQL exists with another prefix |
| `20261123152727` | `restrict_assessment_review_to_students` | Historical SQL exists with another prefix |
| `20261123153510` | `preserve_assessment_history_and_publication_integrity` | Historical SQL exists with another prefix |
| `20261123155509` | `harden_teacher_invitation_lifecycle` | Historical SQL exists with another prefix |
| `20261123160236` | `protect_candidate_internal_review_notes` | Historical SQL exists with another prefix |
| `20261123160716` | `harden_moise_quota_and_homepage_publish` | Historical SQL exists with another prefix |
| `20261123160958` | `harden_enrollment_concurrency` | Historical SQL exists with another prefix |
| `20261123161800` | `harden_invitation_email_and_storage_assets` | Historical SQL exists with another prefix |
| `20261123162103` | `close_assessment_submission_after_results` | Historical SQL exists with another prefix |

### SQL files present locally but not recorded as applied by the staging migration ledger

The repository contains historical migration files whose version prefixes are absent from the staging ledger. Some are represented in the later staging baseline; others may be source history only. Do not infer that they should be replayed.

The pre-staging historical set includes the original baseline, schema changes through `20261113000100`, feedback-history migrations `20261116190716`, `20261117204700`, `20261117220500`, and the security remediation files `20261123000100` through `20261123001000`.

## Reconciliation procedure

1. Export and retain a fresh schema-only snapshot of staging and a separate schema-only snapshot of Production (read-only).
2. Compare each migration's SQL effect against the current deployed schema, function definitions, constraints, triggers, indexes, grants, RLS policies, and Storage policies.
3. For each applied staging entry, identify its exact source SQL and preserve its original execution order and checksum where available.
4. For each local-only file, classify it as already represented by the staging baseline, superseded by a later migration, intentionally unapplied, or still pending.
5. Produce one canonical migration history for a *new disposable database* and validate a complete clean build there.
6. Only after reconciliation and separate approval should a production migration plan be prepared. Never use `--include-all` to silence history mismatches.

No migration-history rows have been rewritten by the security remediation. This README is an inventory and a guardrail, not a database migration.
