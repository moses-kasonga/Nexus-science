# Migration history reconciliation — NEXUS SCIENCE

## Safety rule

**Do not run `supabase db push`, `supabase migration up`, or an automated schema deployment against either project until the migration inventory has been reconciled and reviewed.** The original restriction on Production was superseded by the user's explicit deployment authorization on 2026-12-02. Continue to prohibit blind replay and `--include-all`; production changes must remain individually reviewed and recorded.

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

## Production low-risk remediation log (2026-12-02)

The user explicitly authorized a staged rollout to Production, ordered from lowest to highest risk. The following two changes were applied individually and verified:

| Production migration version | Name | Result |
| --- | --- | --- |
| `20261202054759` | `add_feedback_messages_sender_id_index` | Created `public.feedback_messages_sender_id_idx(sender_id)`; the unindexed-FK Advisor finding cleared. |
| `20261202054820` | `optimize_feedback_rls_auth_initplans` | Updated four feedback RLS policies to wrap `auth.uid()` in scalar subqueries; the four auth-initplan findings cleared. |

Both matching SQL files are committed in this branch. No application rows were changed by these two migrations. The index may initially appear as unused until workload exercises it.


## Exact source mapping for the ten staging security migrations

The ten staging entries below are the same SQL changes as these repository files; only the database version prefix differs. This mapping was verified against the migration names and the chronological source files:

| Staging applied version | Repository source file |
| --- | --- |
| `20261123150707` | `20261123000100_revoke_stale_teacher_access.sql` |
| `20261123152158` | `20261123000200_harden_assessment_submission_and_grading.sql` |
| `20261123152727` | `20261123000300_restrict_assessment_review_to_students.sql` |
| `20261123153510` | `20261123000400_preserve_assessment_history_and_publication_integrity.sql` |
| `20261123155509` | `20261123000500_harden_teacher_invitation_lifecycle.sql` |
| `20261123160236` | `20261123000600_protect_candidate_internal_review_notes.sql` |
| `20261123160716` | `20261123000700_harden_moise_quota_and_homepage_publish.sql` |
| `20261123160958` | `20261123000800_harden_enrollment_concurrency.sql` |
| `20261123161800` | `20261123000900_harden_invitation_email_and_storage_assets.sql` |
| `20261123162103` | `20261123001000_close_assessment_submission_after_results.sql` |

The seven `baseline_prod_*` entries are staging snapshot artifacts, not source migrations to replay on a clean database. The two `align_*` entries are staging-specific alignment steps. A clean rebuild should use the repository's ordered source migrations, not these staging-only ledger records.

## Disposable validation run (2026-12-01)

A separate empty Supabase project, `nexus-science-migration-validation` (`dhpvrvjyctmlefqlgnqb`, eu-west-2), was created for this test. Neither Production (`zggyzsnracscupaigjcs`) nor current staging (`wxszuziqcbobzzunocyd`) was modified.

The repository migration contents were applied in chronological blocks to the disposable database. The baseline and later source migrations produced an exact public-schema fingerprint match with staging across table names, function signatures, trigger definitions, RLS policy names/commands/roles, index names, and constraint names. Aggregate counts also match:

| Public-schema object | Staging | Validation |
| --- | ---: | ---: |
| Tables | 24 | 24 |
| Functions | 40 | 40 |
| Triggers | 17 | 17 |
| RLS policies | 78 | 78 |
| Indexes | 75 | 75 |
| Constraints | 109 | 109 |
| Tables with RLS enabled | 24 | 24 |

Function ACLs and PostgreSQL default function privileges also match staging exactly after reproducing the staging privilege baseline. There are zero public functions executable by `anon`, zero `SECURITY DEFINER` functions without an explicit `search_path`, and the retention administrative/worker RPCs are executable only by `service_role`.

The private retention schema contains three RLS-enabled tables without client policies by design. No Auth users, profiles, retention cases, or academic-subject rows were copied or created. Non-destructive checks confirmed that an empty worker claim returns zero rows, deletion authorization rejects an unknown case, the anonymization prepare/finalize functions reject an unknown case, and the Vault-backed cron token verifier accepts its stored test token while rejecting an incorrect token.

### Deliberately not activated in validation

The disposable project has **no scheduled retention job**. The `pg_cron` and `pg_net` extensions were not installed, the staging-specific cron URL was not copied, and the Edge Function worker was not invoked. SMTP and other runtime secrets were not configured. The worker activation portions of the historical SQL were therefore intentionally excluded from this schema-only validation. No account deletion or email notification was run.

The validation database's `schema_migrations` entries use `test_*` labels and include split test steps. This is a test ledger, **not** the canonical migration ledger and must not be used as the target for `supabase db push`.

### Remaining non-schema configuration

The disposable project does not reproduce project-level Auth settings, Storage buckets/policies, Edge Function deployments/secrets, Vercel environment variables, or SMTP configuration. These must be handled separately and verified before any production release. The staging Security Advisor also reports leaked-password protection disabled; that project-level Auth setting is not represented by SQL migrations and remains a manual dashboard action.


## Production Edge Function remediation log (2026-12-02)

The following production-only updates were deployed individually after inspecting the live deployed source. Exact deployed source snapshots are tracked under `supabase/production-overrides/2026-12-02/`.

| Function | Production version | Change | Verification |
| --- | ---: | --- | --- |
| `translate-published-course` | 8 → 9 | Recheck current profile role, published-course status, and teacher assignment after Gemini returns and immediately before each privileged translation upsert. | Retrieved deployed version 9; confirmed JWT verification remains enabled and revalidation precedes the upsert. |
| `send-feedback-reply` | 10 → 11 | Recheck the caller's current admin role immediately before the SMTP send side effect. | Retrieved deployed version 11; confirmed the existing manual bearer-token authentication mode remains unchanged and revalidation precedes SMTP send. |

These are authorization-hardening changes. No database rows were modified by the deployments. Runtime SMTP delivery, browser CORS behavior, and Gemini translation were not invoked as part of this deployment verification. The existing feedback SMTP-before-database persistence/idempotency limitation remains open.


## Production helper-function hardening (2026-12-02)

Three further production-only database migrations were applied and verified:

| Production migration version | Name | Change and verification |
| --- | --- | --- |
| `20261202055716` | `harden_teacher_course_access_helpers` | `has_course_access` now relies on the role-aware `is_assigned_teacher` predicate for teacher access; `is_course_teacher` delegates to that same predicate; student course access continues to require an active enrollment. |
| `20261202055750` | `restrict_teaches_student_to_student_profiles` | `teaches_student` now requires an active enrollment, a teacher-role caller with a course assignment, and a target profile whose role is actually `student`. This prevents an enrolled teacher profile from being classified as one of their students. |
| `20261202055816` | `harden_search_path_on_admin_trigger_functions` | Pinned `search_path = ''` on `prevent_role_change` and `publish_homepage_content`; all application object references in these functions are schema-qualified. |

### Production checks

- Before changing the teacher helpers, current Production data showed no course-teacher assignment attached to a non-teacher profile and no non-active enrollments. The two existing enrollments are active.
- Simulated authenticated teacher context: `is_assigned_teacher=true`, `is_course_teacher=true`, `has_course_access=true`, visibility of a real student profile=true, and classifying the teacher's own profile as a student=false.
- Simulated authenticated student context: `has_course_access=true`, `is_assigned_teacher=false`, and `teaches_student=false`.
- The non-admin homepage publication guard was exercised in an authenticated student context; the expected insufficient-privilege exception was caught inside a rollback-only test block. No homepage content was published.
- Catalog review confirms all public `SECURITY DEFINER` functions have an explicit `search_path`; none retains `search_path=public`.
- The Security Advisor still reports 21 authenticated-executable `SECURITY DEFINER` functions. These three helpers remain callable because policies/RLS invoke them; blanket revocation would break authorization checks. The remaining functions require individual authorization review, not bulk ACL changes.

These changes did not delete or rewrite academic records. The test contexts used transaction-local role/JWT settings and were rolled back. Runtime tests through the actual web client are still outstanding.


### Canonical admin-helper alignment (2026-12-02)

Migration `20261202055931_use_current_admin_helper_for_admin_triggers_and_publish` updates `prevent_role_change` and `publish_homepage_content` to call `public.current_user_is_admin()` rather than the invoker helper `public.is_admin()`. Both functions retain `SECURITY DEFINER`, an empty `search_path`, and their previous business checks.

A rollback-only test with a simulated student identity confirmed:
- `current_user_is_admin()` returns false for the student.
- A non-admin role change is rejected by the profile trigger.
- Homepage publication is rejected with SQLSTATE `42501` for a non-admin.
No changes were committed by these test transactions.


## Production teacher-invitation validation fix (2026-12-02)

Migration `20261202060033_fix_teacher_invitation_email_validation` replaces the broken double-escaped domain separator in `create_teacher_invitation(text)` with the explicit character class `[.]`. The replacement also adopts the verified Staging safeguards: reject null and over-254-character addresses, take a transaction-scoped advisory lock by normalized email, and revoke only pending unexpired invitations for the same normalized address before inserting the next invitation.

Verification:
- The former Production pattern rejected a normal `local@domain.tld` address; the corrected pattern accepts it.
- A rollback-only admin-context smoke test successfully generated a valid invitation result and token, then rolled back the insert/revocation changes.
- A rollback-only invalid-address test confirmed malformed input is rejected.
- The final smoke-test invitation row count is zero; Production retains its pre-existing invitation history unchanged.


## Production assessment and timezone protections (2026-12-02)

The following Production migrations were applied:

| Version | Migration | Effect |
| --- | --- | --- |
| `20261202060304` | `add_institution_timezone_settings_and_history` | Creates private institution settings and append-only timezone history. Default timezone is `Africa/Luanda`; administrators can read/change it through guarded RPCs with a reason and audit entry. Direct table grants are denied to client roles; RLS is enabled with no client policies. |
| `20261202060343` | `harden_assessment_submission_with_institution_timezone` | Restricts submissions to student profiles, locks the assessment row in a share-compatible way, rejects unpublished/closed results, enforces active enrollment and a single attempt, preserves existing manually entered results, validates answers/keys, and applies the exclusive next-civil-day deadline in the institution timezone. |
| `20261202060510` | `lock_assessment_grading_and_student_review_after_publication` | Prevents score writes after result publication, requires a published assessment for grading, uses the role-aware teacher assignment check and canonical admin predicate, and restricts review retrieval to student profiles with their own attempt after publication. |

### Verification and data-preservation notes

- Timezone setter/read/history RPCs were exercised in rollback-only admin context. The test verified the new history entry and then rolled back. The effective timezone remains `Africa/Luanda`.
- The invalid timezone name was rejected. No settings or history changes from these test calls remain.
- Direct SELECT/UPDATE privileges on the private settings/history tables are false for `anon`, `authenticated`, and `service_role`; RLS is enabled and there are no client policies.
- For a due date of 2026-12-01, the exclusive Luanda cutoff resolves to `2026-12-01 23:00:00+00`; one microsecond before is open and the exact cutoff is closed.
- A simulated student submission against the current already-published assessment was rejected. The teacher-context tests confirmed that grade/save RPCs reject writes after results publication and that a teacher cannot retrieve the student review.
- A simulated student successfully retrieved their own published review (3 questions).
- Academic table counts remained unchanged after the rollback-only tests: 1 attempt, 3 responses, 2 result rows. The existing result without a corresponding attempt was preserved.
- A successful end-to-end submission against a future-dated, unpublished-results assessment was not attempted because Production currently has no eligible live assessment fixture. Runtime UI testing remains outstanding.


## Production admin RPC alignment (2026-12-02)

Migration `20261202060724_align_admin_application_and_moise_stats_guards` updates `review_candidate_application` and `moise_nexus_admin_stats` to use the canonical `public.current_user_is_admin()` predicate. Both remain `SECURITY DEFINER` with `search_path = ''`; execute remains available to authenticated clients because these are application RPCs, but non-admin calls are rejected internally.

A rollback-only student-context test confirmed:
- Candidate review is denied before the target row can be changed.
- MOÏSE admin statistics return SQLSTATE `42501` for a non-admin.
- Candidate-application row count remained unchanged (zero at test time).


## Production assessment-history integrity guard (2026-12-02)

Migration `20261202060925_preserve_assessment_history_and_publication_integrity` brings the Staging-tested academic-history protections to Production:

- Adds `prevent_assessment_delete_with_history` so an assessment with any attempt or result cannot be physically deleted. This also blocks deleting a course whose cascade would remove such an assessment.
- Expands `validate_assessment_publication` to prevent retracting published results, reject creating already-published assessments, lock an assessment's definition and settings once attempts/results exist, and require all written responses to be graded before publishing results.
- Retains the existing draft-to-publication checks for question completeness, answer options and answer keys.

Rollback-only admin-context verification attempted to delete the live assessment, delete its parent course (cascade path), change its due date, and retract result publication. All four operations were rejected by the expected guards. After rollback, Production counts remained unchanged: 1 course, 1 assessment, 1 attempt, 3 responses, 2 results. No academic row was changed or deleted.


## Admin interface for institutional timezone and destructive-action restraint (2026-12-02)

The branch now contains:
- `src/pages/admin/AdminInstitutionSettings.tsx`: multilingual (FR/EN/PT/ES) screen for administrators to read/change the institution timezone and review the append-only change history. It uses only the guarded timezone RPCs; it never reads the private tables directly.
- `src/App.tsx` and `src/components/admin/AdminLayout.tsx`: registered `/admin/parametres` and added the navigation link.
- `src/pages/admin/AdminCourses.tsx`: removed the UI's direct permanent course-delete action and replaced it with a notice that physical deletion is suspended pending a proper archive workflow. Existing session/lesson management remains unchanged.

A Vercel Preview deployment for this branch reached `READY`:
- Deployment: `dpl_EsS6qTkL4xSjz9WJSiKsRCrdxg6T`
- Commit: `10f7685732c50b1aec5e6c9c4a0035d699da37b3`
- Preview URL: `https://nexus-science-ag7iu5y6q-mkasongajunior-6102.vercel.app`
- Preview environment variables were inspected without decrypting secrets; `VITE_SUPABASE_URL` and the publishable key are scoped to Staging for Preview. No Production domain was promoted or changed.

The Preview build was verified as READY, but interactive authenticated browser testing of the new admin screen remains outstanding. Production frontend deployment is not yet performed.


## Production enrollment RPC concurrency hardening (2026-12-02)

Migration `20261202061419_make_course_enrollment_concurrency_idempotent` updates `public.enroll_in_course(uuid)` to use the existing unique constraint on `(course_id, student_id)` as the concurrency arbiter:
- The first concurrent insert creates the enrollment.
- A competing insert uses `ON CONFLICT DO NOTHING`, then reads the committed enrollment and returns its existing ID when active.
- A revoked enrollment remains revoked and is still rejected; the RPC never reactivates it.
- The existing student-role and published-course checks are retained.

Before applying the function, Production was checked for duplicate course/student pairs; none existed. A rollback-only student-context test confirmed the RPC returns the existing enrollment ID and does not create a second row. A teacher-context test confirmed non-students are rejected. The post-check found zero duplicate pairs. A two-session load test was not run.


### Published-assessment deletion rule (2026-12-02)

Migration `20261202061529_prevent_deletion_of_published_assessments` extends the database delete guard: a published assessment cannot be physically deleted even when no attempt/result exists yet. Any assessment with attempt or result history remains protected as before. The error directs administrators to archive rather than delete.

A rollback-only admin-context delete attempt against the current published assessment was rejected with SQLSTATE `55000`; no record was removed.


## Production teacher-invitation lifecycle hardening (2026-12-02)

Migration `20261202061844_harden_teacher_invitation_application_lifecycle`:
- Requires an authenticated, email-confirmed **student** profile to submit a teacher application.
- Locks the invitation row while validating its token, normalized email, expiry, and unused/unrevoked state.
- Makes the `mark_invitation_used` trigger fail closed unless the invitation is still valid at the moment of application insertion.
- Requires admin approval to re-check that the applicant remains a student, has a confirmed email matching the invitation, and used a non-revoked invitation.
- Uses the canonical admin predicate for approve/reject RPCs.
- Removes direct client INSERT/UPDATE/DELETE paths on `teacher_applications`; submit/approve/reject remain controlled RPC workflows.
- Removes direct INSERT/DELETE on `teacher_invitations`, while preserving admin SELECT and UPDATE so the existing UI can still list and revoke invitations.
- Drops the now-unused `validate_teacher_invitation(uuid)` helper after removing its RLS dependency.

Fresh Production state before applying the migration contained one teacher application, already approved; its profile was already role `teacher`, email confirmed, and linked invitation already consumed. That row and both historical invitations were not rewritten. Post-apply checks confirm the same one approved application remains. Direct DML grants are false for authenticated on teacher applications; invitation INSERT/DELETE are false while UPDATE remains true. Static function checks confirm the confirmed-email, row-lock, fail-closed trigger, student-role, and canonical admin conditions. A simulated student could not use the admin review RPC, and a teacher account could not start another teacher application. A full positive application lifecycle test using a real user's identity was not performed in Production; no test application or invitation was retained.

## Production candidate-admission internal notes (2026-12-02)

Migration `20261202062002_protect_candidate_internal_review_notes_and_admission_workflow`:
- Adds `public.candidate_application_internal_notes` with a foreign key to the candidate application, decision status, note text, actor and timestamp.
- Enables RLS; direct client INSERT/UPDATE/DELETE and all anon access are revoked. Authenticated users may SELECT only rows allowed by the admin-only policy using `current_user_is_admin()`.
- Preserves legacy internal notes in `under_review`/`accepted` states before clearing those notes from the applicant-visible `candidate_applications.review_note`. Rejection reasons remain applicant-visible in `review_note`.
- Requires a student profile for candidate submission, validates mandatory fields and a minimum motivation length, and rejects future birth dates.
- Review transitions are row-locked and append internal notes for `under_review`/`accepted`; only a rejection reason remains in the applicant-visible field.
- Aligns the candidate-applications admin SELECT policy with the canonical admin predicate.

Production had zero candidate applications and no internal-note table before this migration; therefore the backfill moved zero rows. Post-migration counts remain zero candidate applications and zero internal notes. Privilege/RLS catalog checks confirm the internal-note table is readable only through the authenticated admin policy, with no client write privileges. A simulated student was denied access to the review RPC. A full create/review/visibility positive-path integration test was not run because the Production safety guard blocked creating a test candidate under a real student's identity; no real candidate data was created or altered.


## Production lesson-asset and homepage write-path hardening (2026-12-02)

Migration `20261202062318_harden_lesson_asset_paths_types_and_storage_mutations`:
- Constrains `lesson_assets.object_path` to the exact `course_id/lesson_id/filename` layout and limits its length.
- Enforces matching MIME/type/size pairs: images (JPEG/PNG/WebP/AVIF, up to 5 MiB), PDFs (up to 20 MiB), and videos (MP4/WebM, up to 50 MiB).
- Removes UPDATE on `public.lesson_assets` and removes its teacher UPDATE policy. The existing frontend only reads, inserts and deletes metadata; it never edits metadata rows.
- Replaces Storage insert/delete policies to require both path segments to match a real course and lesson, and to require a current teacher assignment or administrator rights.
- Removes the `lesson-assets` Storage UPDATE policy. The frontend uploads with `upsert: false`; it does not need to replace objects. The global table-level Storage UPDATE grant remains present for other bucket policies, but there is no UPDATE policy for `lesson-assets`, so RLS denies object updates in that bucket.

Prechecks found one lesson asset and one corresponding private Storage object. The asset already matched its course/lesson path and allowed image MIME/size rules. Postchecks confirm one metadata row, one Storage object, one exact pair, zero invalid paths/type-size combinations, no lesson metadata UPDATE grant, no lesson-assets Storage UPDATE policy, and RLS enabled on `storage.objects`. A simulated authenticated teacher attempted a no-op update of the existing lesson object; RLS returned no updated rows, and the transaction was rolled back. Upload/remove UI operations remain supported by INSERT/DELETE policies; live upload/download browser tests remain outstanding.

Migration `20261202062421_revoke_direct_writes_to_published_homepage` revokes direct client INSERT/UPDATE/DELETE and related write privileges on `public.homepage_content_published` from `anon` and `authenticated`, while preserving SELECT. The application already publishes via the SECURITY DEFINER `publish_homepage_content()` RPC, which retains authenticated EXECUTE and its internal canonical admin guard. Production still has its single published homepage row; it was not modified.


## Production MOÏSE daily quota contract (2026-12-02)

Migration `20261202062549_make_moise_daily_quota_server_fixed_without_argument` removes the unused caller-controlled/defaulted `p_limit` argument from `public.consume_moise_quota` and exposes the zero-argument RPC actually called by the Vercel proxy (`POST /rpc/consume_moise_quota` with an empty JSON body). The server-side daily policy remains **50 messages per authenticated user per UTC calendar day**; the Staging-only limit of 10 was not copied to Production. The function retains `SECURITY DEFINER`, `search_path = ''`, rejects missing identity, denies anon EXECUTE, and grants authenticated/service_role EXECUTE.

Verification retrieved the zero-argument function signature and confirmed the fixed limit is 50, anon EXECUTE=false, authenticated/service_role EXECUTE=true. A rollback-only authenticated call returned `is_allowed=true, used_today=1, remaining_today=49`; after rollback, the user's daily usage row remained absent.

The quota is still consumed before the MOÏSE upstream request; failures, timeouts, or interrupted streams may continue to count. No refund/reservation mechanism was added because the Production proxy currently has no dedicated server-side Supabase secret/service key. Exposing a compensating/refund RPC to end-user JWTs would permit quota bypass. The existing quota cap is unchanged.


### Enrollment authorization race hardening (2026-12-02)

Migration `20261202062725_lock_enrollment_authorization_and_pin_is_admin_search_path` adds the two row locks from the Staging-tested enrollment flow:
- Locks the caller's `profiles` row `FOR SHARE` while checking the `student` role, preventing a concurrent role change from crossing the authorization check.
- Locks the course row `FOR SHARE` while checking `published=true`, preventing a concurrent unpublish from crossing the enrollment insert.
- Preserves the idempotent unique-conflict handling and refuses previously revoked enrollments.
- Pins the legacy invoker `public.is_admin()` to `search_path = ''`; all referenced objects are schema-qualified.

Verification confirmed the function contains both authorization locks and preserves anon EXECUTE=false/authenticated EXECUTE=true. A rollback-only student call returned their existing enrollment ID; a simulated teacher call was rejected. A two-session concurrency load test and an actual simultaneous unpublish-vs-enroll test have not been run.


## Production trigger-function RPC exposure closure (2026-12-02)

Migration `20261202062859_revoke_direct_execution_of_assessment_delete_trigger_function` revokes direct `EXECUTE` on `public.prevent_assessment_delete_with_history()` from `PUBLIC`, `anon`, `authenticated`, and `service_role`. This function is only needed as a trigger implementation and does not need to be exposed as a PostgREST RPC. The trigger remains attached to `public.assessments`.

Verification:
- Catalog privilege checks show direct EXECUTE false for anon, authenticated and service_role.
- The assessment DELETE trigger remains attached.
- A rollback-only DELETE attempt against the current published assessment was rejected by the trigger with SQLSTATE `55000`; no data was removed.


## Production audit foreign-key index coverage (2026-12-02)

Migration `20261202062940_index_new_audit_foreign_key_columns` adds B-tree indexes for:
- `private.institution_settings.updated_by`
- `private.institution_timezone_history.changed_by`
- `public.candidate_application_internal_notes.created_by`

These columns reference `auth.users(id)`; indexes support joins and user-delete checks against the referencing rows. All three indexes were confirmed present in `pg_indexes`. The Security Advisor's unindexed-foreign-key finding was cleared. The indexes currently appear as unused because the audit tables are new and sparsely populated; they are retained for the FK workload rather than dropped based on early usage statistics.


### Teacher invitation preview now bound to the signed-in account (2026-12-02)

Migration `20261202063040_bind_teacher_invitation_preview_to_confirmed_account_email` hardens the invitation preview RPC used by the signed-in teacher-invitation page. A preview row is returned only when:
- the caller is authenticated,
- the caller has a confirmed Auth email,
- the caller's profile role is `student`,
- the normalized Auth email matches the invitation email,
- the token is valid, unexpired, unused and unrevoked.

The RPC remains executable by authenticated users because it is used by the application; anonymous execution is denied. A simulated existing teacher account received zero preview rows for a token-shaped input. Production currently has zero active invitations; the existing approved teacher application and consumed historical invitation were untouched, so a positive-path active invitation could not be tested without creating a synthetic invitation under a real user's identity.


## Production reversible course archive workflow (2026-12-02)

Migrations:
- `20261202063302_add_reversible_course_archive_and_block_physical_delete`
- `20261202063459_revoke_direct_course_delete_and_index_archive_audit_foreign_keys`

Production courses now have `archived_at`, `archived_by`, `archive_reason`, and `published_before_archive`. The private `course_archive_history` journal is RLS-enabled, denies direct client access, and has an append-only trigger. Guard triggers enforce valid archive/unarchive state transitions and prohibit physical course deletion. Archived course content cannot be edited until an administrator restores the course.

Admin RPCs:
- `archive_course(course_id, reason)`: records the prior published state, unpublishes the course, records actor/time/reason.
- `unarchive_course(course_id, reason)`: restores the exact previous published/draft state and records the restoration.
- `get_course_archive_history(course_id, limit)`: admin-only read through a SECURITY DEFINER RPC.

The existing `courses_admin_delete` RLS policy and authenticated DELETE table privilege were removed. Physical course deletion is therefore denied to authenticated clients and independently blocked by a database trigger.

Rollback-only integration test against the existing published course confirmed:
- Archiving sets `published=false` and stamps `archived_at`.
- An already-enrolled student retains access through the active-enrollment access rule during archive.
- The archive event is returned through the admin-only history RPC.
- Unarchive restores the original published state.
- Physical DELETE remains blocked.
All test changes were rolled back. Post-test counts remained 1 course, 1 schedule, 1 lesson, 2 enrollments, 1 attempt and 2 results. No live course was archived or deleted.

The admin UI in `src/pages/admin/AdminCourses.tsx` now offers archive and restore actions with required reasons and displays archived courses separately. The active course list only displays non-archived courses. `src/lib/adminData.ts` uses the RPCs and reads archive status; no direct course delete helper remains.


## Student-account retention worker recovery-order fix (Staging, 2026-12-02)

The Staging Edge Function `student-account-retention` was deployed as version **6** (`verify_jwt=false`, unchanged token-authenticated worker endpoint). The new source is committed at `supabase/functions/student-account-retention/index.ts`.

The delete lifecycle is now:
1. Re-authorize the claimed retention case immediately before deletion.
2. Call `auth.admin.deleteUser(user_id)` without first calling `prepare_student_account_anonymization()`.
3. Confirm that Auth no longer returns the user. Only an explicit 404 or a successful response with no user is treated as proof of absence; network/5xx errors do not count as deletion.
4. Only after confirmed absence, call the recovery-aware `finalize_student_account_anonymization(case_id)`.
5. If deletion or finalization fails, call `mark_student_retention_delete_failed`. That RPC checks whether the Auth user still exists and records either `delete_failed` or `auth_deleted_pending_anonymization`, allowing the claim RPC to retry the correct phase.

Static post-deployment checks confirmed version 6 is active, the prepare call is absent, Auth deletion precedes Auth-absence verification, which precedes finalization, and the finalization/deletion failure markers remain present.

### Rollback-only recovery test

A synthetic retention case with a random UUID that does not exist in Auth was inserted inside a transaction in Staging with status `auth_deleted_pending_anonymization` and `anonymization_prepared_at IS NULL`. The finalizer returned successfully and produced:
- status `anonymized`
- `user_id IS NULL`
- a new pseudonymous ID
- a non-null finalization timestamp
- a registry row with `subject_kind='anonymized'`

The entire test was rolled back. No real Auth user, retention case, or academic record was deleted or changed.

**Cron remains paused:** `nexus-student-account-retention`, job id 1, schedule `*/10 * * * *`, `active=false`. The sole real Staging case remains `awaiting_email_confirmation`, with no notice sent and no anonymization prepared. No worker invocation was made against that real case.

Residual operational limit: Auth deletion and academic finalization are separate systems and cannot be one atomic transaction. The worker now guarantees academic mutation only after Auth absence is confirmed, and retries finalization safely. A narrow sign-in race remains between the final eligibility check and the remote Auth deletion request; the scheduled worker remains paused until additional end-to-end testing and explicit reactivation approval.

## Production translation Edge Function CORS hardening (2026-12-02)

The Production Edge Function `translate-published-course` is deployed as version **10** with `verify_jwt=true` unchanged.

The Production-only source snapshot is `supabase/production-overrides/2026-12-02/translate-published-course/index.ts`. Browser origins are restricted to the two stable Production aliases confirmed by the Vercel deployment:
- `https://nexus-science-rho.vercel.app`
- `https://nexus-science-mkasongajunior-6102.vercel.app`

The function rejects requests carrying any other non-empty Origin, returns `Vary: Origin`, and no longer emits a wildcard `Access-Control-Allow-Origin`. The Preview source at `supabase/functions/translate-published-course/index.ts` remains branch-specific and was not changed or copied into Production.

Post-deployment source verification confirmed version 10, both exact origins, disallowed-origin rejection, dynamic preflight headers, and `verify_jwt=true`. A real browser OPTIONS/POST translation smoke test remains outstanding.

## Vercel Production access scope and Preview protection (2026-12-02)

The NEXUS SCIENCE Vercel project had Vercel Authentication enabled with scope `all_except_custom_domains`. The project had only generated `.vercel.app` deployment domains and no custom Production domain, so the production app URL was also gated by team membership.

The project scope was changed to `ssoProtection.deploymentType = "preview"` while keeping `ssoProtection.enabled = true`. This keeps Preview deployments protected and allows the Production deployment aliases to serve the public student-facing application. Application authentication and Supabase authorization/RLS remain the controls for student and administrator access.

Read-back confirmed the setting is `enabled=true, deploymentType=preview`. The existing Production deployment `dpl_3p2LEizeKNa7GrAVWJAVVXEqZH3c` remained `READY` with alias `nexus-science-rho.vercel.app`; the newer Preview deployment is separately aliased to the branch deployment hostname. External browser login was not tested in this run.

### Vercel Preview secret visibility corrected

The Preview-only environment variable `MOISE_VERCEL_PROTECTION_BYPASS_SECRET` was updated in place without changing its 32-character value. Vercel read-back confirms `type=sensitive`, `visibility=secret`, target `preview`, and an empty `securityIssues` list. The value was never printed or exposed. A fresh protected Preview deployment `dpl_CoRKShfZ82i1BLvKgHJXxxtpaEyb` from commit `00258889e1ae824ea5e39f8a847f4ca1ece2fd5c` reached `READY`, so the new Preview deployment receives the corrected secret configuration.

Staging `send-feedback-reply` was deployed as version **2**, preserving its existing `verify_jwt=true` setting. The protected Preview deployment is separate from the public Production deployment. The Production `send-feedback-reply` remains version **12** with `verify_jwt=false` and manual Bearer-token validation.

### MOÏSE quota migration version reconciliation (2026-12-02)

The Production migration ledger records this change as version `20261202062549`. The SQL file had initially been committed with prefix `20261202062612`, creating a filename/ledger mismatch. The source file has now been renamed to `20261202062549_make_moise_daily_quota_server_fixed_without_argument.sql` to match the applied Production ledger entry. The live function definition and ACLs were read back and match the SQL: zero-argument RPC, fixed 50-per-UTC-day limit, anon EXECUTE denied, authenticated and service_role EXECUTE granted.

No migration-history rows were rewritten, and no SQL was reapplied. This is a repository filename reconciliation only.

## Idempotent administrator feedback email replies (2026-12-02)

Migration `20261202064130_add_idempotent_feedback_reply_delivery` was applied individually to Staging and Production. It creates the RLS-enabled, client-inaccessible `feedback_reply_deliveries` ledger and three SECURITY DEFINER RPCs. Only `service_role` can execute the RPCs; the role guard fails closed when no JWT role claim is present. The delivery ledger has no cascade FK to feedback messages, so account/message retention cascades are not blocked by the audit record.

Lifecycle:
1. The admin UI generates one UUID idempotency key per exact reply payload and retains it across transport retries. Editing the subject/body or changing the selected conversation resets the key.
2. The Edge Function rechecks the caller's admin role and reserves the key before SMTP.
3. A repeated key returns the existing sent reply, reports an in-progress reservation, or blocks on an uncertain result; it never sends a second SMTP message automatically.
4. SMTP errors are treated as uncertain because the remote server may have accepted a message before the connection failed.
5. After SMTP acceptance, one database RPC inserts the reply row and marks the delivery sent in the same transaction. Repeating finalization returns the same reply row.
6. Pending reservations older than two minutes are changed to `uncertain`, not resent.

Rollback-only Staging and Production database tests covered first reservation, duplicate reservation rejection, idempotent finalization, retry after sent, stale-pending uncertainty, and exactly one reply row. The service-role RPC guard was separately tested with no JWT role claim and denied access. Synthetic Production tests used an existing admin/root message only inside a transaction that was rolled back. Production's feedback message count remained unchanged at 8 and the delivery ledger has 0 persistent rows.

Production Edge Function `send-feedback-reply` was deployed as version **12**, retaining `verify_jwt=false` and the existing manual Bearer-token validation. No SMTP message was sent during implementation or testing. The admin UI now transmits and retains the idempotency key. In addition, the database computes a stable payload fingerprint from the administrator, root conversation, subject and body. A repeated exact payload is therefore deduplicated even if the browser reloads and generates a new UUID. The fingerprint is an idempotency key only, not an authentication or integrity primitive. A rollback-only test confirmed that a second UUID for the same payload returns the existing pending/sent operation and does not create a second reply. The Production frontend was deployed successfully from commit `84385a2fe0f63459387118fecfe32e3745a335fe`; Vercel reports `READY`, `aliasError=null`, and the stable alias `https://nexus-science-rho.vercel.app`. The first build caught a TypeScript literal-widening error in the new reply state; this was corrected before the successful deployment. An authenticated browser end-to-end send remains to be verified; no live e-mail delivery test has been run.

Operational trade-off: an uncertain SMTP result is intentionally not retried automatically. It requires checking the recipient mailbox/provider delivery record before an administrator can resolve the reservation. This favors avoiding duplicate student e-mails over automatic retry availability.

## Migration-history reconciliation checkpoint (2026-12-02)

The Production repository branch contains 68 timestamped SQL migration files. Production `supabase_migrations.schema_migrations` currently contains 37 rows; 41 repository file versions are not present as exact version values. Staging contains 32 rows, including its own baseline and November 23 / December 1 migration history. Several Staging rows use version timestamps different from the corresponding repository filenames while retaining the same migration names.

The discrepancy is not equivalent to 41 unapplied migrations:
- The 10 December 1 student-retention migrations and their worker setup are Staging-only; Production intentionally has no retention schema or cron.
- Staging's November 23 history records include the teacher-access, assessment, invitation, candidate, quota and storage hardening chain. Production's history does not contain those exact file versions; Production was hardened through a separately reviewed set of individually applied December 2 migrations, many of which supersede or reimplement those effects.
- Older November 8–13 repository files and the historical October Production versions also use different migration naming/version histories.

The newly applied `20261202064130_add_idempotent_feedback_reply_delivery` migration was individually recorded in `schema_migrations` on both Production and Staging only after its DDL and rollback-only tests succeeded. No bulk history repair was performed. `supabase db push`, `migration up`, and `--include-all` remain blocked until the older histories are reconciled file-by-file against live schema, function definitions, policies, triggers and actual deployment scope.


## Production legacy migration entries without exact repository files (2026-12-02)

A fresh read-only comparison of Production's `supabase_migrations.schema_migrations` against the complete, non-truncated recursive Git tree of `security/remediation-2026-11` found 37 applied ledger rows and 68 SQL migration files.

The 27 applied entries from `20261116190716` onward have exact version-and-name-matched SQL files in the branch. The following ten earlier Production ledger entries do not have exact matching SQL files in the current branch:

| Production version | Recorded name | Current classification |
| --- | --- | --- |
| `20261001044847` | `step1_security_rls_and_profile_trigger` | Historical Production entry; source file not present under this exact path/version |
| `20261001060912` | `create_teacher_invitations_table` | Historical Production entry; source file not present under this exact path/version |
| `20261001211331` | `fix_teacher_application_self_approval_gap` | Historical Production entry; source file not present under this exact path/version |
| `20261002044722` | `course_and_lesson_access_control` | Historical Production entry; source file not present under this exact path/version |
| `20261002044757` | `fix_courses_select_enrollment` | Historical Production entry; source file not present under this exact path/version |
| `20261002052039` | `secure_teacher_invitation_link` | Historical Production entry; source file not present under this exact path/version |
| `20261002052117` | `fix_create_invitation_ambiguous_column` | Historical Production entry; source file not present under this exact path/version |
| `20261002114817` | `teacher_application_approval_chain` | Historical Production entry; source file not present under this exact path/version |
| `20261002183559` | `teacher_write_rights_courses_lessons` | Historical Production entry; source file not present under this exact path/version |
| `20261115104239` | `moise_nexus_admin_stats` | Historical Production entry; source file not present under this exact path/version |

The branch contains a later `20261108000000_baseline_schema.sql` and subsequent source migrations, but this comparison alone does **not** prove that every effect of these ten Production entries is fully represented by that baseline. Their original SQL must be recovered from Git history/backups or reconstructed and checked against the live catalog before a canonical clean-history rebuild is declared complete. Do not fabricate replacement files, rewrite ledger rows, or replay these entries.

The other 41 repository files absent as exact Production ledger versions are not automatically pending Production migrations. They include historical source migrations, Staging-specific work (including the December 1 retention system, which remains Staging-only), and source changes whose effects were separately applied or superseded in Production. Classify each against its target environment and deployed schema before considering any migration action.

The Staging ledger was separately re-read and contains 32 rows; it includes the 10 December 1 retention migrations and the shared `20261202064130_add_idempotent_feedback_reply_delivery` entry. Production and Staging both record the latter migration. No migration was applied or migration-history row changed during this inventory.


## Production content-level migration verification (2026-12-02)

### Recorded SQL versus repository files

The 27 Production ledger entries from `20261116190716` through `20261202064130` were compared against their matching branch files. Production contains a non-empty `statements[1]` payload for 26 entries; `20261202064130_add_idempotent_feedback_reply_delivery` has no recorded statement payload.

For the 26 entries with recorded SQL:
- Six repository files are identical to the recorded SQL after trimming outer whitespace and normalizing line endings: `20261202060304`, `20261202060343`, `20261202060510`, `20261202060724`, `20261202060925`, and `20261202062549`.
- Fifteen additional files are token-equivalent after removing SQL comments and formatting differences: `20261202054820`, `20261202055716`, `20261202055750`, `20261202055816`, `20261202055931`, `20261202060033`, `20261202061419`, `20261202061529`, `20261202061844`, `20261202062421`, `20261202062725`, `20261202062859`, `20261202062940`, `20261202063040`, and `20261202063459`.
- Five files retain differences requiring an explicit note:
  - `20261116190716_feedback_message_individual_deletions.sql`: the recorded payload includes transaction `BEGIN/COMMIT` wrappers absent from the repository file; the substantive SQL tokens otherwise match.
  - `20261202054759_add_feedback_messages_sender_id_index.sql`: the recorded payload includes `SET LOCAL lock_timeout = '3s'` and `SET LOCAL statement_timeout = '30s'`, which are absent from the file. The index definition itself matches.
  - `20261202062002_protect_candidate_internal_review_notes_and_admission_workflow.sql`: the repository file also copies legacy review notes into the internal-notes table and clears the applicant-visible note field. Those two data-migration statements are absent from the recorded Production payload. A read-only count found zero Production candidate applications in `under_review` or `accepted`, zero non-empty legacy notes on such applications, and zero internal-note rows. The live `submit_candidate_application` and `review_candidate_application` function definitions are present, including the internal-note behavior. No current data migration is pending based on the observed data.
  - `20261202062318_harden_lesson_asset_paths_types_and_storage_mutations.sql`: the recorded payload includes an additional `REVOKE UPDATE ON TABLE storage.objects FROM authenticated` not present in the repository file. The current effective ACL still reports UPDATE for `authenticated`, granted by `supabase_storage_admin`; `storage.objects` is owned by that same role, and `postgres` is not a member of it. Thus the recorded REVOKE does not remove the owner's grant. Current Storage RLS has no UPDATE policy for the `lesson-assets` bucket; the only UPDATE policy found is for `homepage-assets` and is admin-only. Direct UPDATE on `public.lesson_assets` is denied to `authenticated`. The difference between the recorded statement and effective ACL is explained by Storage ownership/grant provenance; do not apply a blanket privilege revoke, which could break admin homepage asset updates.
  - `20261202063302_add_reversible_course_archive_and_block_physical_delete.sql`: the repository file contains one unused local variable declaration (`v_action text`) not present in the recorded payload; the executable statements otherwise match.
- The 20261202064130 idempotent-feedback migration has no SQL text in the ledger row, so it was verified against the live catalog instead. Its table exists with RLS enabled, zero client policies, five constraints and four indexes. Its three server-side functions exist; their function bodies are token-equivalent to the repository source, and EXECUTE is denied to `anon` and `authenticated`, granted to `service_role` only.

### November 8–13 feature object inventory

The 16 feature migrations dated November 8–13 were inspected against the current Production catalog. All declared table, function, index, policy, and trigger names were found, except for the two obsolete UPDATE policies on lesson assets and their Storage objects. Those two policies are deliberately absent after the Production hardening recorded in `20261202062318`. This is a name-level inventory; it does not assert that every historical definition remains byte-identical after later hardening.

Production currently has 25 public base tables, and RLS is enabled on all 25. This read-only inventory made no schema or data changes.

### Current reconciliation decision

The remaining differences do not justify bulk migration replay or migration-ledger rewriting. Keep the Production and Staging histories separate. Before declaring a canonical rebuild ready, preserve the recovered historical SQL payloads as non-executable archive material, resolve the Storage ACL provenance discrepancy, and validate the clean-build chain against a disposable project. `db push`, `migration up`, and `--include-all` remain blocked pending that work.


## November 17–23 historical remediation inventory (2026-12-02)

The remaining 13 historical SQL files from November 17–23 were compared with the Production catalog:
- The two feedback-history migrations are represented by the current feedback deletion policies, grants and the `hide_feedback_conversation` / `hide_all_feedback_history` functions.
- All declared function names from the ten November 23 remediation files are present in Production, including course-access helpers, assessment submission/review/grading functions, teacher-application lifecycle functions, candidate internal-note workflows, enrollment authorization, and the fixed MOÏSE quota RPC.
- The declared candidate internal-note index, feedback sender index, feedback policies, lesson-assets Storage policies, and assessment protection triggers are present.
- The only intentionally absent objects among the combined November feature/security inventory remain the two lesson-assets UPDATE policies removed by the Storage mutation hardening.

A focused ACL/function configuration inspection of the security-sensitive functions in this group found:
- All inspected functions have `search_path = ''`.
- None is executable by `anon`.
- The feedback-history hiding RPCs are `SECURITY INVOKER` and executable by `authenticated`.
- Trigger guard functions such as `prevent_assessment_delete_with_history` and `mark_invitation_used` are not directly executable by `authenticated`.
- Privileged application RPCs remain executable by `authenticated` where the application requires them; their current definitions retain internal authorization checks and are not exposed to `anon`.

This confirms object presence and selected ACL/configuration invariants; it is not a byte-for-byte reconstruction of every historical function body. Later Production migrations intentionally replace several November 23 definitions with stricter versions. No migration was reapplied and no application data was changed.


## Academic assignment and role history — Production deployment (2026-12-03)

The feature in PR #15 was deployed to Production after its schema migration and rollback-only authorization checks succeeded.

- Repository source: `20261203055119_add_academic_assignment_role_history.sql` at commit `ac8eee1d863604515d3371aebcb87aca358cd9c6` (blob `9d01d80c094d7f4f868cb6979bd34d0a5f4bce24`).
- Staging ledger version: `20261203055119`.
- Production ledger version recorded by the remote migration application: `20261203073545`, name `add_academic_assignment_role_history`. Production now has 38 migration ledger rows. This is a mapping note; neither ledger was rewritten to force version equality.
- Initial Production snapshots: 1 course-teacher assignment baseline and 3 profile-role baselines. These snapshots mark activation of audit capture; they do not reconstruct earlier history.
- Production permissions: authenticated retains SELECT on `public.course_teachers`, but direct INSERT/UPDATE/DELETE are revoked. Assignment changes now use `public.set_course_teacher_assignment(uuid,uuid,boolean,text)`.
- The three public history/assignment RPCs are SECURITY DEFINER with `search_path = ''`; `anon` cannot execute them; authenticated callers are subject to the internal administrator check. Both private history tables have RLS enabled and no direct table privileges for client roles.
- Rollback-only Production checks verified administrator assignment/unassignment, history retrieval, rejection of a non-administrator, and rejection of UPDATE against append-only history. The test transaction was rolled back. Final persisted counts remained 1 assignment row, 1 course-teacher baseline row, 3 role-baseline rows, and zero non-baseline assignment events.
- PR #15 was merged as commit `3af36d65f2ce0da5b411a7fa123591104d2fce46`. Vercel Production deployment `dpl_6wcicieQwRg1ukBC3oToQ64vonwG` is `READY`, with stable alias `https://nexus-science-rho.vercel.app`. `tsc --noEmit` and `vite build` succeeded. Vite emitted the existing large-chunk warning for the 727.24 kB minified JavaScript bundle.

The Production migration file prefix and the remote Production ledger version differ because the remote migration tool recorded its execution timestamp. Preserve this mapping and do not rename/replay the source migration or rewrite ledger rows as a quick fix. `supabase db push`, `migration up`, and `--include-all` remain blocked until the independent Production and Staging migration histories are reconciled file-by-file.


## Production-only application — academic identity protection (2026-12-03)

The targeted migration `20261203083056_protect_academic_identity_from_auth_deletion.sql` was applied directly to Supabase Production project `zggyzsnracscupaigjcs`.

- Production migration ledger: version `20261203083056`, name `protect_academic_identity_from_auth_deletion`.
- The source migration filename is aligned with the exact Production ledger version. Do not replay or rename this migration, and do not run `supabase db push` until the existing Staging/Production migration histories have been reconciled file by file.
- `private.student_retention_subjects` was created with RLS enabled and direct table privileges revoked from `PUBLIC`, `anon`, `authenticated`, and `service_role`.
- The existing Auth identities and academic subject IDs were registered before changing constraints. The initial registry contains 4 subjects.
- `assessment_attempts.student_id`, `assessment_results.student_id`, and `enrollments.student_id` now reference the private registry with validated `ON DELETE RESTRICT` constraints instead of cascading from `auth.users`.
- Nullable attribution references for graders, assessment creators, enrollment grantors, and application reviewers now use validated `ON DELETE SET NULL` constraints.
- Profile and academic-record triggers maintain the subject registry and reject academic references without a registered subject.
- Post-application verification: 1 assessment attempt, 2 assessment results, and 2 enrollments remain present; no row in those three tables lacks a matching private subject. All replacement constraints are validated. Direct SELECT is denied to `anon`, `authenticated`, and `service_role`.
- No Auth user was deleted, no academic record was modified or anonymized, no retention case table or worker was installed by this migration, and no cron was created or activated. This migration only establishes the prerequisite academic-identity protection.

Staging was not modified by this Production-only application. The retention worker, admin Edge Function, SMTP configuration, Vault credentials, and scheduled job remain separate deployment steps and must not be considered active.


## Production-only application — student retention database core (2026-12-03)

The targeted migration `20261203083802_install_student_retention_core_without_scheduler.sql` was applied directly to Supabase Production project `zggyzsnracscupaigjcs`.

- Production ledger version: `20261203083802`; name: `install_student_retention_core_without_scheduler`.
- This is a Production adaptation of the staged retention database logic. It deliberately does **not** install `pg_cron` or `pg_net`, schedule any job, seed any Staging publishable key, or call Auth deletion.
- Created `private.student_retention_cases` and `private.student_retention_cron_credentials`; both have RLS enabled and direct table privileges revoked from `PUBLIC`, `anon`, `authenticated`, and `service_role`.
- Installed activity tracking, work-claim, notice status, delete-failure, deletion-authorization, recovery-aware finalization, and admin-list RPCs. All public retention RPCs use `SECURITY DEFINER` with empty `search_path`; operational RPCs and the PII admin accessor are service-role-only.
- The finalizer uses the validated private academic-subject registry established by `20261203083056_protect_academic_identity_from_auth_deletion.sql`, and is based on the later recovery-aware implementation.
- Deletion authorization checks current activity, student role, at least 24 hours since notice and the recorded deadline, active course-teacher assignments, course ownership, teacher-invitation creation, and teacher applications.
- A BEFORE INSERT trigger blocks cases for users who already have teacher applications; an AFTER INSERT/UPDATE trigger blocks an open case when a teacher application is subsequently created.
- Post-application verification: retention case table is empty; academic subject registry remains at 4 rows; both private retention tables have RLS; no direct table SELECT is granted to client/service roles; retention RPCs are executable by `service_role` only; teacher-application guards are present.
- No Auth account was deleted, no email was sent, no retention cases were created, and no automated schedule was installed or enabled. The inactivity scanner is not running.

Staging was not modified. Edge Functions, Production Vault credentials, SMTP secrets, and any Production-only cron job remain separate steps. Do not run `supabase db push` until Staging/Production migration histories have been reconciled file by file.
