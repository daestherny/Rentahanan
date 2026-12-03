# Implementation checklist

Reviewed December 4, 2026 against the current working tree. Checked items mean the stated source change was inspected, not that deployment or runtime validation passed. Detailed scope follows this checklist.

## Completed source changes

- [x] Add all four role requirements to the plan.
- [x] Confirm current master as the migration baseline.
- [x] Preserve published Android and iOS identifiers.
- [x] Replace Android debug release signing with required production environment variables.
- [x] Update visible app names and redirect README.txt to README.md.
- [x] Generate a migration through Supabase CLI and draft guarded workflow RPCs.
- [x] Add a deterministic welcome-screen test source.

## Release blockers and review findings

- [ ] Replace SQLite passwords, sessions, and data operations with Supabase Auth and authorized database calls.
- [x] Fix direct contract writes that bypass the guarded acceptance RPC (R1; source change, database test pending).
- [x] Reject upgraded tenant accounts in guest request submission (R2; source change, database test pending).
- [x] Create payment dues and define downpayment accounting during contract acceptance (R3; source change, database test pending).
- [x] Add retryable provisioning journal and completion RPC (R4; Edge Function integration and DB validation remain open).
- [ ] Require verified landlord email ownership before enabling sign-in or recovery (R8).
- [x] Align blackout time formats and reject elapsed times on the current date (R5; source change, database test pending).
- [x] Add migration preflight checks that stop on duplicate or unsupported existing records without deleting data (R6; must run against target DB).
- [x] Document bootstrap, RPC contracts, and CLI deployment order (R7; Edge Function deployment remains open).
- [ ] Add tested migration and retention rules for existing device data.
- [x] Add reset journal, resumable task records, phases, and database finalization RPCs (source only; orchestration and failure tests remain open).
- [ ] Provide an actionable configuration-error screen.
- [ ] Reassess EmailJS only if that integration is introduced; it is absent in this checkout.

## Four-role acceptance checklist

- [ ] Superadmin: cloud sign-in and verified email recovery.
- [ ] Superadmin: create/edit landlords, tenant information, and apartment/landlord/tenant totals.
- [ ] Landlord: ID/password login and verified email recovery of ID or password.
- [ ] Landlord: rooms, photos, announcements, and date/time viewing blocks.
- [ ] Landlord: approve/reject viewings and accept verified guests with term, downpayment, and contract image.
- [ ] Landlord: active tenants, payment marking, and paid-only sales reports.
- [ ] Landlord: concern replies, messages, and terminated-tenant reviews/suggestions.
- [ ] Tenant: email/password login, recovery, current unit, payments, and signed contract.
- [ ] Tenant: announcements, concerns, and landlord messages.
- [ ] Guest: public browsing, name/email/password signup, email verification, and request submission.
- [ ] Guest: email/password login through tenant/guest entry point, tracking, and recovery.
- [ ] Define assisted recovery for a forgotten email; email OTP requires a known accessible address.

## Validation and release

- [ ] Start Docker and apply migrations with Supabase CLI to a disposable local database.
- [ ] Run database authorization, concurrency, rollback, and replay tests for every sensitive RPC.
- [ ] Restore Flutter dependency access and writable SDK tooling; pass analyze and tests.
- [ ] Verify all role workflows across two devices.
- [ ] Verify hosted SMTP, OTP templates, signup/recovery, Storage, and deployed functions.
- [ ] Build and verify Android with the existing upload keystore and archive iOS.
- [ ] Extract large files by feature after behavior coverage is established.

## Latest progress

- [x] Add app-facing database workflow documentation in `supabase/WORKFLOWS.md`.
- [x] Add a SQL assertion script for rent schedule arithmetic and privileged table/function grants.
- [x] Add guarded workflows for tenant viewing submission and landlord viewing decisions.
- [x] Tighten role policies for announcements, rooms, messages, reports, reviews, and notification updates.
- [x] Preserve room history through archive instead of destructive deletion.
- [x] Add service-role contract expiration workflow and paid collections view.
- [ ] Validate all migrations and assertions by running Supabase CLI against local Postgres; Docker is unavailable on this host.
- [ ] Rewrite and deploy `admin-manage-landlord` to use provisioning RPCs, remove `email_confirm: true`, and send a verified invite.
- [ ] Implement a service-role reset Edge Function that executes and records Storage/Auth tasks.
- [ ] Wire Flutter client actions to these RPCs and remove SQLite as the live source of truth; app work is being handled in parallel.
- [ ] Resolve each remaining lapse below before release.

## Re-audit findings

Reviewed December 4, 2026. This remains a source review, not a fresh runtime result. `git diff --check` passes. Supabase CLI migration application fails because Docker's socket is absent. The app client and Edge Function orchestration are not yet connected to the new workflows.

- **R1 — Source addressed, database test pending.** Direct contract writes are revoked; acceptance and termination use guarded RPCs. Verify grants after applying migrations.
- **R2 — Source addressed, database test pending.** Guest identity lookup excludes promoted tenants, with row locking during promotion and request submission.
- **R3 — Source addressed, database test pending.** Acceptance writes payment schedule rows atomically. Downpayment is tracked as pending credit applied to earliest rent installments; deposits are separate. Confirm this accounting with business records before production.
- **R4 — Partially addressed.** Added idempotent provisioning journal RPCs. The Edge Function still uses the old count and sequential-write flow; replace it and clarify the two-landlord cap.
- **R5 — Source addressed, database test pending.** Added canonical time normalization, blackout serialization, and same-day elapsed-time rejection.
- **R6 — Source addressed.** Preflight checks stop the migration before unique constraints if duplicate rows or unsupported payment statuses exist. Run them on a safe copy of the target database and reconcile conflicts manually.
- **R7 — Partially addressed.** Added workflow and bootstrap documentation. README setup and deployed Edge Function ordering still need reconciliation.
- **R8 — High: landlord email is preconfirmed.** `admin-manage-landlord` still calls the Admin API with `email_confirm: true`. That marks the address verified without the recipient completing an OTP challenge. Replace this with an invite or confirmation flow, then gate landlord access and recovery on a verified address.

The app still initializes SQLite in `lib/main.dart`; `lib/database_service.dart` stores and compares plaintext passwords. Most original findings about the later cloud implementation do not describe this baseline. The unvalidated migration does not make the app production-ready.

---

# Rentahanan system lapse remediation plan

Based on `SYSTEM_LAPSE_ANALYSIS.md` and the current `master` checkout (`762f9de`).

## Required product behavior

The release target is a shared Supabase-backed system with four roles. Authentication, authorization, and state changes must be enforced by Supabase Auth, RLS, and server-side functions, not only by Flutter screens.

| Role | Required workflows |
| --- | --- |
| Superadmin | Sign in; provision and edit landlord accounts; see apartment, landlord, and tenant totals and current tenant details; recover access through a verified email OTP. |
| Landlord | Sign in with assigned landlord ID and password; recover ID or password through verified email; manage units, photos, announcements, viewing availability, and guest requests; accept a guest as tenant with down payment, term, and signed contract image; view active tenants; record payments as paid for sales reports; reply to concerns; view terminated-tenant reviews and suggestions. |
| Tenant | Sign in with email and password; recover account through verified email; see current unit, due and paid payments, contract and signed document, and announcements; report concerns and message the landlord. |
| Guest | Browse available units; register with name, email, and password and verify email before submitting a viewing request; sign in through the tenant/guest entry point to track requests; recover access through verified email. The last guest bullet in the request says "landlord ID"; the surrounding guest flow specifies email and password, so this plan uses email and password. |

Use Supabase CLI for local database lifecycle, migration generation and application, schema checks, and function deployment checks. Keep migrations in `supabase/migrations/`; do not make dashboard-only schema edits.

## First: reconcile the report with this checkout

The analysis describes a later Supabase-backed application, but the chosen source is the original SQLite-based `master` checkout. It has no EmailJS service, guest viewing Edge Function, reset RPC, or most of the migrations cited in the analysis. Its startup calls `SupabaseConfig.initializeIfConfigured()`, so the reported unconditional Supabase startup failure does not apply here. Do not treat the report's test results as a baseline for this checkout.

1. Record the `master` commit SHA and rerun `flutter analyze` and `flutter test` as a new baseline once the Flutter SDK and dependencies are available.
2. Use the Supabase-backed application as the release target. Do not publish the current SQLite prototype as a multi-user rental system; its account and authorization data are device-local.
3. Update the analysis with a finding-by-finding status: confirmed, changed, absent, or fixed. Use that status to scope the remaining work.

**Exit criterion:** the report, source tree, and test results all refer to the same commit and release target.

## Priority 0: finish the Supabase client migration

1. Start a disposable local stack with Supabase CLI, apply the checked-in migration, and inspect the resulting schema, policies, functions, and Storage buckets. Add migrations for gaps in the four-role workflows.
2. Replace local password storage and SQLite account sessions with Supabase Auth. Store role and landlord/guest/tenant IDs in server-managed profiles. Resolve landlord ID to the account email through a rate-limited server endpoint; never expose a public list of landlord emails.
3. Move the current `DatabaseService` workflows to Supabase queries and guarded RPCs by role. Move photos and signed contracts to Storage with appropriate policies. Migrate existing device records only through an explicit, tested upgrade path.
4. Wire password recovery to Supabase's email OTP or recovery flow. Verify the OTP before accepting a new password. For a forgotten email, require an alternative verified recovery method or a superadmin-assisted identity check; an OTP cannot be delivered to an unknown email address.
5. Wire guest signup, email verification, viewing submission and tracking, landlord acceptance, tenant activation, and the tenant and superadmin dashboards end to end.

**Exit criterion:** all four roles work across two devices with the same backend, and no password or authorization decision depends on device-local data.

## Priority 1: remove release blockers

1. **Identity and signing (findings 5–6; confirmed here).** The app has already been published, so preserve its existing Android application ID and iOS bundle ID to retain update compatibility. Update visible app names where safe. Configure Android release signing with the existing protected upload key supplied outside source control; a new key may prevent updates to the published app.
2. **Account and endpoint security (findings 3 and 12; only after the audited Supabase code is available).** Require verified guest identity before account creation or viewing requests. Remove implicit email confirmation, add server-side rate limiting and duplicate protection, and test anonymous, guest, tenant, landlord, and admin access to each sensitive Edge Function and RPC. Add database uniqueness or locking where duplicate financial or destructive actions are possible.
3. **Startup configuration (finding 4; revalidate).** On the chosen Supabase release branch, show a useful setup error when required configuration is missing. Keep widget tests independent of live services.

**Exit criterion:** release artifacts use the intended identity and signing key; guest signup and privileged operations reject unauthorized or repeated requests; missing configuration produces an actionable screen.

## Priority 2: establish a trustworthy test and configuration baseline

1. **Tests (findings 1 and 10).** Replace the obsolete `MyApp` counter test if it exists on the release branch. Add a small, deterministic welcome or app smoke test. Make `flutter analyze` and `flutter test` pass in CI.
2. **EmailJS (finding 2; only if present).** Read the documented `EMAILJS_SERVICE_ID`, `EMAILJS_TEMPLATE_ID`, and `EMAILJS_PUBLIC_KEY` names. Test configured and missing-value behavior without sending email.
3. **Backend integration tests (findings 10 and 12; Supabase branch).** Use a disposable local Supabase stack to exercise role authorization, guest verification, viewing availability, tenant activation, payment calculations, room deletion, and reset. Include denied and duplicate-request cases.

**Exit criterion:** automated checks pass from a clean checkout, and critical state changes have tests that exercise the server boundary.

## Priority 3: make destructive operations recoverable

1. **Cloud reset (finding 7; Supabase branch).** Specify and record each reset phase, preserve an audit trail, and make retries safe after partial Storage deletion or RPC failure. Test failures at each phase and verify the resulting database and Storage state.
2. **Legacy SQLite migration (finding 11).** Once real device migration is complete, move cleanup behind a one-time migration marker and remove SQLite code and dependencies only after verifying retained user data and upgrade paths.

**Exit criterion:** an interrupted reset can be diagnosed and resumed safely; upgrades do not lose device data.

## Priority 4: documentation and maintainability

1. **Documentation (findings 8 and 14).** Make `README.md` the single source of truth; remove or redirect `README.txt`. Document the actual architecture, development launch command, required secrets, deployment order, and a hosted smoke check for migrations, SMTP/OTP, Edge Functions, signup, and recovery.
2. **Email validation (finding 13).** Use one validator across account flows and test malformed domains, consecutive dots, plus-addressing, and allowed custom domains. Keep server validation authoritative.
3. **Large files (finding 9).** Split `main.dart` and `database_service.dart` only as features are changed. Extract one role or workflow at a time with behavior tests; avoid a standalone mass refactor before release blockers are resolved.

**Exit criterion:** setup documentation matches the release branch, hosted dependencies are verified, and subsequent changes can be reviewed in focused units.

## Release gate

Do not release until priorities 1–3 that apply to the chosen branch are complete, CI passes, a signed Android release build and iOS archive use the intended IDs, and the hosted signup, recovery, viewing, payment, and reset smoke checks pass. Treat large-file extraction as follow-up maintenance if its current structure does not block a safe release.
