# Staging migration-history recovery (read-only)

## Scope and safety

This branch is a recovery workspace only. It does not apply SQL and does not alter Supabase staging or production. No migration history repair, database push, reset, merge, or deployment has been performed.

## Verified inventory

- Supabase staging project: `wxszuziqcbobzzunocyd`
- Remote migration history entries: **101**
- First remote version: `20261123143951` (`baseline_prod_structure_tables`)
- Last remote version: `20261211081828` (`include_base_assessment_snapshot_in_review`)
- SQL migration files on this recovery branch: **120**
- Remote entries with a candidate SQL file matched by normalized migration name: **91**
- Remote entries with no source SQL found in the inspected Git branches: **10**

The recovery branch was created from `perf/community-batch-signed-urls-staging` at commit `1d62026ab396118a597f69d209bf4d8f6ff21935`. Ten candidate migration files were restored from their historical Git branches (scientific taxonomy, MOÏSE course drafts, and retention/attachment hardening). Existing files were not modified or deleted.

## Critical qualification

A name match is **not proof** that the SQL bytes are identical to the SQL that was executed on staging. Supabase's migration history stores version/name metadata, not the original SQL source. The candidate files therefore must be reviewed against the live schema, function definitions, triggers, policies, grants, and the historical PR/commit context before they can be declared canonical.

Do not run `supabase db push`, `migration repair`, `db reset`, or any migration from this branch yet.

## Unrecovered source SQL

The following remote history entries still have no source SQL in the inspected Git branches:

- `20261123143951` — `baseline_prod_structure_tables`
- `20261123144007` — `baseline_prod_public_functions`
- `20261123144011` — `baseline_prod_rls_policies`
- `20261123144016` — `baseline_prod_public_triggers`
- `20261123144022` — `baseline_storage_object_policies`
- `20261123144025` — `baseline_auth_user_trigger`
- `20261123144045` — `baseline_prod_function_privileges`
- `20261123144850` — `align_wrappers_extension_for_staging`
- `20261123145644` — `align_public_default_privileges_with_production`
- `20261211051614` — `ns13_prevent_self_grading_and_standardize_authorization`

## Next verification gate

1. Recover the exact source for the missing entries from the original migration authoring environment, backups, or SQL exports.
2. Review all candidate scripts in chronological order and compare their effects with the current staging catalog.
3. Determine which old main-branch migrations are already represented by the staging baseline and later migrations; do not replay them blindly.
4. Build a canonical timestamp mapping and test a clean local database reset before considering any staging change.
5. Only after independent review, propose a separate, explicit staging-only reconciliation plan.

## Manifest

See `staging-manifest.csv` for all 101 remote versions, their names, candidate file paths, and recovery status.
