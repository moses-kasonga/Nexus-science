# NEXUS SCIENCE — Staging alignment report (2026-12-02)

## Scope and safety boundary

This work aligned the Staging database with the current Production application schema and security behavior. All database migrations and Edge Function deployments in this work targeted **Staging only**. Production was read-only throughout and remained `ACTIVE_HEALTHY`.

The Staging retention subsystem was preserved. Its cron job `nexus-student-account-retention` remains disabled (`active=false`, schedule `*/10 * * * *`). The existing retention case remains `awaiting_email_confirmation`; no notice was sent and `anonymization_prepared_at` remains NULL.

No student account, course, enrollment, assessment, assessment result, candidate application, or message data was created, deleted, anonymized, or otherwise modified by the alignment. The institution timezone bootstrap inserted only its required default row and one bootstrap history row.

## Verified schema parity

Final live catalog checks:

- Public base tables: 25 in each environment; column fingerprint identical: `c2be233b756a6891d6215bf21bf3d06a`.
- Public RLS policies: 77 in each environment; policy fingerprint identical: `4be1428c708dad47cba656e2f3b1eab3`.
- Storage object policies: 7 in each environment; policy fingerprint identical: `7ccef00045f323739deb425ff9ad2b06`.
- Every table in public/private has RLS enabled.
- No function executable by `anon`; no SECURITY DEFINER function lacks an explicit `search_path`.
- No duplicate indexes remain.
- `lesson_assets` table and Storage policies use the canonical `current_user_is_admin()` guard.
- Storage buckets and settings match Production.
- Staging now has institution timezone `Africa/Luanda`, assessment deadline enforcement, publication/history protections, and reversible course archive support.
- `consume_moise_quota()` now uses 50 messages/day, matching Production.
- Candidate-internal-note and MOÏSE admin RPCs use the canonical admin predicate.

Staging intentionally has three additional private retention tables and retention-only functions/Edge Functions. Production does not have those objects. Staging also has the three private archive/timezone tables now present in Production; this is why Staging has 6 private tables compared with Production's 3.

## Edge Functions

- `send-feedback-reply`: Staging v4, ACTIVE, source SHA-256 `7324dbaed0f46a4bc2e4a9144151e92d53fe9e5e0f6a7b31cf73e4d043cc8e51`, `verify_jwt=false`. The function performs its own Supabase Auth token validation, administrator-role check, and a second role check before SMTP; this setting also permits the OPTIONS preflight path.
- `translate-published-course`: Staging v3, ACTIVE, `verify_jwt=true`. Staging's CORS allowlist remains environment-specific; it was not replaced by the Production-only override.
- `student-account-retention` and `admin-student-retention-list` remain Staging-only and were not redeployed.
- `test-gmail-smtp` remains Production-only.

No external browser-level CORS/SMTP end-to-end test was run in this pass. No live email was sent.

## Supabase advisor results

Security, performance, and health checks all completed. Remaining findings:

- Leaked-password protection is disabled (Auth warning; unchanged).
- 26 authenticated-executable SECURITY DEFINER functions (same count as Production; these are individually guarded application RPCs and must not be revoked indiscriminately).
- 20 multiple-permissive-policy findings (review individually; not an automatic vulnerability).
- 8 RLS-enabled/no-policy notices. These include private tables with direct client privileges revoked, plus server-only public tables such as MOÏSE usage and feedback delivery.
- 49 unused-index notices (informational; indexes were not removed based only on usage counters).

There are no critical findings in the current advisor result.

## Staging migration ledger — generated version mapping

Supabase `apply_migration` assigned Staging-side ledger versions at application time. These are distinct from the original Production source-file timestamps. The following maps the Staging ledger rows to the source files or focused delta that were applied:

| Staging ledger version | Ledger name | Source |
|---|---|---|
| 20261202125103 | harden_teacher_course_access_helpers | 20261202055716_harden_teacher_course_access_helpers.sql |
| 20261202125106 | restrict_teaches_student_to_student_profiles | 20261202055750_restrict_teaches_student_to_student_profiles.sql |
| 20261202125109 | harden_search_path_on_admin_trigger_functions | 20261202055816_harden_search_path_on_admin_trigger_functions.sql |
| 20261202125112 | use_current_admin_helper_for_admin_triggers_and_publish | 20261202055931_use_current_admin_helper_for_admin_triggers_and_publish.sql |
| 20261202125116 | fix_teacher_invitation_email_validation | 20261202060033_fix_teacher_invitation_email_validation.sql |
| 20261202125125 | add_institution_timezone_settings_and_history | 20261202060304_add_institution_timezone_settings_and_history.sql |
| 20261202125128 | harden_assessment_submission_with_institution_timezone | 20261202060343_harden_assessment_submission_with_institution_timezone.sql |
| 20261202125132 | lock_assessment_grading_and_student_review_after_publication | 20261202060510_lock_assessment_grading_and_student_review_after_publication.sql |
| 20261202125137 | preserve_assessment_history_and_publication_integrity | 20261202060925_preserve_assessment_history_and_publication_integrity.sql |
| 20261202125155 | make_course_enrollment_concurrency_idempotent | 20261202061419_make_course_enrollment_concurrency_idempotent.sql |
| 20261202125158 | prevent_deletion_of_published_assessments | 20261202061529_prevent_deletion_of_published_assessments.sql |
| 20261202125202 | harden_teacher_invitation_application_lifecycle | 20261202061844_harden_teacher_invitation_application_lifecycle.sql |
| 20261202125205 | make_moise_daily_quota_server_fixed_without_argument | 20261202062549_make_moise_daily_quota_server_fixed_without_argument.sql |
| 20261202125208 | lock_enrollment_authorization_and_pin_is_admin_search_path | 20261202062725_lock_enrollment_authorization_and_pin_is_admin_search_path.sql |
| 20261202125212 | revoke_direct_execution_of_assessment_delete_trigger_function | 20261202062859_revoke_direct_execution_of_assessment_delete_trigger_function.sql |
| 20261202125215 | bind_teacher_invitation_preview_to_confirmed_account_email | 20261202063040_bind_teacher_invitation_preview_to_confirmed_account_email.sql |
| 20261202125219 | add_reversible_course_archive_and_block_physical_delete | 20261202063302_add_reversible_course_archive_and_block_physical_delete.sql |
| 20261202125222 | revoke_direct_course_delete_and_index_archive_audit_foreign_keys | 20261202063459_revoke_direct_course_delete_and_index_archive_audit_foreign_keys.sql |
| 20261202125226 | index_new_audit_foreign_key_columns | 20261202062940_index_new_audit_foreign_key_columns.sql |
| 20261202125403 | align_remaining_admin_guard_functions | 20261202125350_align_remaining_admin_guard_functions.sql |
| 20261202125505 | drop_duplicate_candidate_internal_note_index | 20261202125501_drop_duplicate_candidate_internal_note_index.sql |
| 20261202125847 | align_lesson_asset_admin_policies | 20261202125843_align_lesson_asset_admin_policies.sql |

Some Production source migrations were already represented in Staging's November 23 baseline and were not replayed: feedback sender index, feedback policy initplan optimizations, candidate internal-notes table/workflow (the existing table was empty and there were no legacy notes to transfer), lesson-asset constraints/policy hardening, and idempotent feedback delivery.

**Important migration-history limitation:** the Staging ledger versions above were generated by the remote migration service and do not equal the original Production migration timestamps. Production and Staging have intentionally separate baselines, and Staging also contains retention-only migrations. Do not run `supabase db push`, `supabase migration up`, `--include-all`, or rewrite either ledger until a separate clean migration-chain/archive reconciliation has been completed. The live schema and policies are aligned; this report does not claim that the two migration ledgers are interchangeable.

## Final project state

- Production: `ACTIVE_HEALTHY`, unchanged.
- Staging: `ACTIVE_HEALTHY`, aligned public schema, RLS, and Storage policies.
- Migration-validation: `INACTIVE`.
- Staging retention cron: disabled.
