# Rentahanan System Lapse Analysis

Audit date: December 4, 2026

## Scope

This review covered the Flutter application, Android and iOS configuration,
Supabase migrations and Edge Functions, EmailJS integration, documentation,
tests, and static analyzer/build results.

## Overall assessment

The system has a substantial feature set and uses Supabase RLS and security-
definer RPCs for many workflows. However, it is not ready for a production
release without addressing the test-suite failure, release-signing and
identification issues, EmailJS configuration mismatch, public guest-account
endpoint controls, startup configuration behavior, stale documentation, and
the lack of reliable end-to-end verification.

## Findings

### 1. High - The widget test suite contains an obsolete test

The default widget test references `MyApp`, but the application entry widget is
`RENTahananApp`.

Evidence:
- `test/widget_test.dart:16`
- `lib/main.dart:56` defines `RENTahananApp`

Impact:
- `flutter test` fails.
- There is no clean automated test baseline to detect regressions.

Recommendation:
- Replace the counter smoke test with a test of `RENTahananApp` or the welcome
  flow, and remove the obsolete counter assumptions.

### 2. High - EmailJS configuration names do not match the documented API

The README instructs builds to use `EMAILJS_SERVICE_ID`,
`EMAILJS_TEMPLATE_ID`, and `EMAILJS_PUBLIC_KEY`, but the implementation reads
three unrelated literal names:
`service_si1q248`, `template_1hc82f7`, and `eDQ4GYyk9x3HYUKg8`.

Evidence:
- `lib/services/email_service.dart:4-7`
- `lib/services/email_service.dart:19-24`
- `README.md:83-96`

Impact:
- Ordinary notification email delivery will normally remain unconfigured
  unless the build system happens to define the literal strings used by the
  class.
- Configuration errors are likely to be diagnosed as missing credentials even
  when the documented values were supplied.

Recommendation:
- Read `EMAILJS_SERVICE_ID`, `EMAILJS_TEMPLATE_ID`, and `EMAILJS_PUBLIC_KEY`
  exactly as documented, then add a test or startup diagnostic for configuration
  state.

### 3. High - The public guest viewing Edge Function creates confirmed accounts

`guest-viewing-request` is unauthenticated and uses the service-role client.
It calls `auth.admin.createUser` with `email_confirm: true`, so guest accounts
are created and confirmed without the normal signup OTP verification flow.

Evidence:
- `supabase/functions/guest-viewing-request/index.ts:49-65`
- `supabase/functions/guest-viewing-request/index.ts:151-158`
- `supabase/functions/guest-viewing-request/index.ts:160-180`
- `test/guest_login_test.dart:50-67`
- `README.md:66-72`

Impact:
- Anyone who can call the endpoint may create guest accounts and viewing
  requests.
- Email ownership is not independently verified for this guest flow.
- Service-role misuse or endpoint abuse may create large numbers of accounts,
  requests, or database triggers.

Recommendation:
- Require an application-authenticated/verified guest identity or implement a
  server-side OTP challenge before account creation.
- Add rate limiting, abuse protection, duplicate-request throttling, and
  idempotency.
- Remove `email_confirm: true` unless intentionally confirmed guest signup is
  approved and documented.

### 4. Medium - Plain `flutter run` fails instead of presenting setup guidance

`main()` unconditionally calls `SupabaseConfig.initialize()`. When the required
compile-time values are absent, the app throws `StateError` before `runApp`.

Evidence:
- `lib/main.dart:13-18`
- `lib/supabase_config.dart:12-23`
- `lib/database_service.dart:14-20`

Impact:
- Developers and testers cannot open the app with a normal run command unless
  they know and pass two Dart defines.
- Widget tests that instantiate pages relying on Supabase can emit configuration
  errors and perform unnecessary network/setup work.

Recommendation:
- Provide a visible configuration-error screen or a formal development fallback.
- Make test widgets independent of live Supabase initialization.
- Document one-command development launch configuration.

### 5. High - Release Android configuration still uses a SQLite/placeholder identity

The Android namespace and application ID retain
`com.example.rentahanan_sqlite_final`, and the app label remains
`rentahanan_sqlite_final`. iOS also retains `rentahananSqliteFinal` bundle
identifiers.

Evidence:
- `android/app/build.gradle.kts:8,19`
- `android/app/src/main/AndroidManifest.xml:3`
- `ios/Runner/Info.plist:18`
- `ios/Runner.xcodeproj/project.pbxproj:386,402,419,434,567,589`

Impact:
- App/store identity is inconsistent with the current product.
- Package/bundle IDs appear placeholder-style and may make publication,
  upgrades, signing, deep links, or account migration difficult.
- A release cannot be confidently distributed under a stable production
  identity.

Recommendation:
- Choose a final reverse-DNS package/bundle ID.
- Replace Android and iOS labels and identifiers consistently.
- Publish once the final application ID is stable.

### 6. High - Android release builds use the debug signing key

The release build type is explicitly configured with
`signingConfigs.getByName("debug")`.

Evidence:
- `android/app/build.gradle.kts:28-31`

Impact:
- A release APK/AAB is not signed with a protected production upload key.
- Play Store releases, key rotation, and future signed updates cannot be
  managed reliably.

Recommendation:
- Create or import a production keystore outside source control.
- Configure release signing with environment-backed Gradle properties.
- Never commit keystore passwords or keystore files.

### 7. Medium - Cloud reset is only partially transactional

The reset Edge Function removes room and contract storage objects before
invoking the database reset RPC. The RPC may fail after some or all storage
objects have been deleted.

Evidence:
- `supabase/functions/admin-manage-landlord/index.ts:93-129`
- `supabase/functions/admin-manage-landlord/index.ts:131-143`
- `supabase/migrations/20261201161355_shared_cloud_reset.sql`
- `supabase/migrations/20261201175559_first_admin_bootstrap_and_full_reset.sql:157-205`

Impact:
- A failed reset can leave storage and database state inconsistent.
- It can be difficult to tell whether a partial reset succeeded.
- Rollback is not available across Storage and PostgreSQL operations.

Recommendation:
- Report the exact reset phase and preserve a reset audit record.
- Prefer server-side orchestration with compensating cleanup or an explicit
  resumable reset workflow.
- Delete database rows only after storage operations have been validated, or
  reverse storage deletion if the RPC fails.

### 8. Medium - README.txt still describes the original insecure SQLite prototype

`README.txt` says account data is stored on-device and that backend authorization
is required. The README and implementation now describe an online Supabase
architecture.

Evidence:
- `README.txt:1-6`
- `README.md:1-17`
- `README.md:38-63`

Impact:
- Maintainers, testers, and evaluators can receive contradictory setup,
  architecture, and security guidance.
- Stale instructions may cause legacy data or insecure deployment assumptions
  to be reused.

Recommendation:
- Replace or remove `README.txt`, or make it redirect to the maintained
  `README.md`.
- Keep only one canonical setup document.

### 9. Medium - Core application and data access are concentrated in very large files

The primary UI and application state logic is in a 13,000-line `main.dart`,
and all Supabase data operations are in a large `database_service.dart`.

Evidence:
- `lib/main.dart`
- `lib/database_service.dart`

Impact:
- Changes are harder to review and test.
- Dependency cycles and accidental behavior changes are more likely.
- Small UI changes require loading a very large file and analysis scope.

Recommendation:
- Split pages and state by role/feature: auth, guest, tenant, landlord,
  superadmin, and shared widgets.
- Introduce repositories or controllers for role-specific workflows.
- Preserve behavior through focused tests during extraction.

### 10. Medium - Automated coverage is shallow and has inconsistent intent

The suite mostly checks static labels and widgets. It does not verify database
mutations, RPC authorization, Edge Function behavior, OTP flows, payment
calculations, or reset behavior. The guest tests also depend on uninitialized
Supabase and print configuration errors.

Evidence:
- `test/email_validation_test.dart`
- `test/guest_login_test.dart`
- `test/widget_test.dart`
- `flutter test` result: 8 tests pass; 1 test file fails to compile

Impact:
- Critical workflows can regress without CI detection.
- Tests do not validate server authorization or cross-device behavior.

Recommendation:
- Make widget tests deterministic and Supabase-independent.
- Add integration tests against a disposable Supabase local stack.
- Prioritize authorization, tenant activation, rent/payment calculations,
  viewing availability, room deletion, and reset workflows.

### 11. Medium - Legacy local database compatibility remains embedded in runtime startup

Startup calls legacy cleanup on every launch, and `database_service.dart`
still imports and defines SQLite-opened cleanup operations even though Supabase
is the only datastore.

Evidence:
- `lib/main.dart:15`
- `lib/database_service.dart:1938-1985`
- `README.md:22-26`

Impact:
- Legacy SQLite code adds attack surface and maintenance burden.
- Cleanup error handling is tightly coupled with application startup.
- The schema is not fully removed from the source tree, despite the "retired"
  description.

Recommendation:
- Move cleanup behind a migration gate and remove it after the transition
  window.
- Remove unused database dependencies and legacy code once device migration is
  complete.

### 12. Medium - Edge and RPC functions contain broad authorization trust plus limited replay controls

RLS and security-definer functions are used extensively, but granted RPC
execution is broad to `authenticated`, and callers rely on function-internal
role checks. This is defensible but makes every function a sensitive boundary
that requires exhaustive tests.

Evidence:
- `supabase/migrations/20261201161132_cloud_workflow_rpcs.sql:997-1047`
- `supabase/migrations/20261201161132_cloud_workflow_rpcs.sql:242-330`
- `supabase/migrations/20261201175559_first_admin_bootstrap_and_full_reset.sql:99-198`

Impact:
- A missed internal check or migration-grant mistake could expose destructive
  or tenant/landlord operations.
- Race conditions and duplicate submissions may be possible for workflows that
  do not lock or enforce uniqueness.

Recommendation:
- Add migration-level authorization tests for every RPC.
- Add uniqueness constraints and explicit row locks where workflow state changes
  are financial or account-destructive.
- Minimize function privileges and return only required fields.

### 13. Low/Medium - Email validation is weaker than its described intended behavior

The regex accepts addresses that local email providers or the `emailjs`/Supabase
validation stack may reject, such as repeated dots or invalid domain labels.

Evidence:
- `lib/email_validation.dart:1-3`
- `test/email_validation_test.dart:1-16`

Impact:
- The UI may accept malformed or unsafe-looking input that fails later or
  inconsistently across providers.
- Validation behavior differs by provider and may produce confusing errors.

Recommendation:
- Use a shared, testable validator across the app.
- Validate length, domain labels, consecutive dots, and final domain structure,
  while preserving valid plus-addressing and custom domains.

### 14. Low - README claims complete reset behavior that has operational prerequisites

The README explains that reset and provisioning depend on deployed Edge
Functions, secrets, email templates, and SMTP. The repository cannot verify
these hosted settings automatically.

Evidence:
- `README.md:38-63`
- `README.md:106-111`

Impact:
- Local/source validation can pass while hosted deployment remains unusable.
- First-admin setup and recovery flows may fail because of dashboard-only
  configuration.

Recommendation:
- Add a deployment verification checklist script or CI smoke test.
- Verify hosted migration history, SMTP, OTP templates, Edge Functions, and
  test signup/recovery before release.

## Validation performed

- `flutter analyze`: failed with 1 issue: `test/widget_test.dart` uses a
  nonexistent `MyApp`.
- `flutter test`: 8 tests passed; 1 test file failed to compile for the obsolete
  `MyApp` constructor.
- Repository status confirmed that multiple files and migrations are modified
  or newly untracked, so this analysis reflects the current workspace rather
  than only tracked baseline code.

## Recommended priority order

1. Fix the release signing, identifiers, and app labels.
2. Fix EmailJS environment variable names.
3. Replace the obsolete widget test and establish a passing test baseline.
4. Secure the unauthenticated guest account Edge Function with OTP/verification,
   rate limits, and duplicate protection.
5. Make Supabase setup failures visible and testable.
6. Add authorization and workflow tests for RPCs and reset operations.
7. Make reset operations resumable or transactional across Storage/Postgres.
8. Update stale documentation and reduce monolithic source files.
