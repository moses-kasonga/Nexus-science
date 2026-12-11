# Staging migration-history reconciliation — final classification (read-only)

## Verdict

The 101 Staging ledger entries are now classified. **Nine of the ten apparent source gaps are not missing application migrations:** seven are baseline snapshot markers and two are Staging-only alignment entries. **One actual source gap remains:** `20261211051614_ns13_prevent_self_grading_and_standardize_authorization`.

This is a completed inventory/classification pass, **not approval for a canonical migration replay**.

## Verified inventory

- Supabase Staging project: `wxszuziqcbobzzunocyd`
- Remote migration ledger entries: **101**
- Repository SQL files matched by normalized migration name: **91 candidate matches**
- Baseline snapshot records: **7**
- Staging-only alignment records: **2**
- Unresolved source SQL: **1**
- SQL migration files on this recovery branch: **120**

The 10 candidate SQL files previously restored to this recovery branch came from historical taxonomy, MOÏSE course-draft, and retention/attachment branches. The recovery workspace was created from `perf/community-batch-signed-urls-staging` at `1d62026ab396118a597f69d209bf4d8f6ff21935`. Twelve files are added on this branch (10 SQL files and two reconciliation documents); no existing application file was modified or deleted.

## Classification of the nine Staging-specific entries

The security-branch migration inventory explicitly classifies the following as Staging ledger artifacts, not source migrations to replay on a clean database:

- Seven `baseline_*` / `baseline_prod_*` entries: generated schema, functions, policies, triggers, Storage, Auth-trigger, and privilege baseline markers.
- `align_wrappers_extension_for_staging` and `align_public_default_privileges_with_production`: Staging-only alignment steps.

The historical inventory is documented in:
- [Security migration reconciliation README](https://github.com/moses-kasonga/Nexus-science/blob/security/remediation-2026-11/supabase/migrations/README.md)
- [Staging alignment report](https://github.com/moses-kasonga/Nexus-science/blob/security/remediation-2026-11/supabase/migrations/STAGING_ALIGNMENT_2026-12-02.md)
- [Security remediation PR #13](https://github.com/moses-kasonga/Nexus-science/pull/13)

That README also maps ten November 23 Staging security ledger entries to their corresponding repository SQL files. The two alignment records and seven baseline markers must not be confused with missing application source migrations.

## The one unresolved source

`20261211051614_ns13_prevent_self_grading_and_standardize_authorization`

The exact expected filename was not found in the inspected repository branches, including the current Staging, security-remediation, assessment-workflow, and recent feature branches. No replacement SQL has been invented.

Recover this script from the original SQL authoring session/export, a retained database backup, or the commit/branch that first introduced the change. If its original SQL cannot be recovered, document that limitation and compare the live function/trigger/policy definitions against the intended authorization behavior before designing any replacement.

## Critical qualification

The 91 candidate matches are **name-based candidates**, not byte-level proof that each file is identical to the SQL executed on Staging. The remote migration ledger stores version/name metadata, not the original SQL payload or its checksum. A canonical rebuild still requires ordered SQL review and schema/function/trigger/RLS/grant/Storage comparison in a disposable database.

Do not use `supabase db push`, `supabase migration repair`, `supabase db reset`, or `--include-all` to silence this history mismatch.

## Final safety state

- No SQL was applied by this recovery task.
- No Staging or Production database setting, schema, migration ledger, row, or secret was changed.
- No PR, merge, Vercel deployment, or Production release was created.
- Recovery branch only: `recovery/staging-migration-history`.

**Final conclusion:** the apparent ten-file gap has been reduced to one genuinely unresolved SQL source. The other nine records are classified as Staging baseline/alignment metadata and should not be replayed as application migrations. The 91 candidate scripts remain subject to content/effect verification before any canonical migration chain can be certified.
