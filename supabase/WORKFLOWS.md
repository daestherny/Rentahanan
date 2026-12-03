# Cloud workflow contract

These migrations are draft source changes. Apply them to a disposable local stack with `supabase start`, `supabase db reset`, then run `supabase db query --local --file supabase/tests/workflows.sql`. Do not deploy until the CLI run and role tests pass.

## App calls

The Flutter client must use a Supabase Auth session. An unauthenticated browser can read available rooms. Signup creates a guest account through the Auth trigger; email confirmation is required before a viewing request. Supabase `verifyOTP` or the confirmation link establishes the session. Password recovery uses Supabase Auth recovery, then `updateUser` after OTP verification.

| Action | RPC / table | Required inputs and result |
| --- | --- | --- |
| Guest viewing | `submit_guest_viewing` | `p_room_id`, `p_date` (`YYYY-MM-DD`), `p_time` (`HH:MM`); returns request ID. Same pending slot returns its existing ID. |
| Tenant viewing | `submit_tenant_viewing` | Same slot inputs and optional `p_message`; returns request ID. |
| Landlord review | `review_guest_viewing` or `review_tenant_viewing` | `p_request_id`, `p_approve`; returns whether a pending request changed. |
| Accept guest | `accept_guest_as_tenant` | `p_request_id`, `p_monthly_rent`, `p_duration_months`, `p_downpayment`, `p_security_deposit`, `p_first_due_date`, `p_contract_image` (Storage object path); returns tenant and contract IDs. |
| End contract | `terminate_contract` | `p_contract_id`; returns whether it changed. |
| Change end date | `set_contract_end_date` | `p_contract_id`, `p_end_date`; returns whether it changed. |
| Mark payment paid | `mark_payment_paid` | `p_payment_id`; returns whether a pending payment changed. |
| Archive room | `archive_room` | `p_room_id`; retains historic contracts and payments. |
| Read collections | `landlord_monthly_collections` | Read only, paid records only; `rent_collected` excludes refundable deposits. |
| Maintenance status | `application_status` | Returns `{ "maintenance": true/false }`; pause app writes while true. |

The downpayment is a rent credit. The schedule records it as one pending `Downpayment` and subtracts it from the first rent dues. A security deposit is separate and appears in the `deposits` column of the collections view. A landlord still marks each record paid after receiving money; contract acceptance never marks payments paid.

Room listing images use the `room-images` bucket. Signed contracts use `contract-images` and must be uploaded below `<landlord profile id>/` before acceptance. The client stores the Storage object path, not a local file path or Base64 image, in `contract_image`. Use authenticated Storage downloads for private contracts.

## Admin and reset calls

Provisioning is a two-step server workflow. The Edge Function must call `reserve_landlord_provision(request_id, actor_id, details)` with the service role, create or recover the Auth user using Admin API app metadata `provisioning_request=request_id`, then call `complete_landlord_provision(request_id)`. The request ID is a stable UUID for retries. Do not store the password in the provisioning journal. The Auth user is recoverable by the request ID after an interrupted call. A job remains `pending` until completion and can be retried. The existing `admin-manage-landlord` function must be updated before this migration is deployed.

The provisioned landlord must confirm control of the email address before privileged login. The current Edge Function passes `email_confirm: true`; remove that bypass and use an invitation or email confirmation flow. Password recovery must require the verified address.

The first superadmin signs up and verifies email, then a service-role CLI session calls `bootstrap_superadmin(auth_user_id)`. An OTP cannot recover an unknown email address; use a verified alternate address or an administrator identity check for that case.

Run `expire_contracts()` from a scheduled service-role job. It ends past-due contracts and releases their rooms. Keep the job outside the client so users cannot trigger a full-table maintenance pass.

Reset orchestration must call `begin_system_reset`, delete pending Storage objects through the Storage API, and record each result with `record_reset_task`. Call `begin_system_reset` again to discover objects uploaded during cleanup. `finalize_reset_database` checks Storage is empty and removes business data in one transaction. Delete the journaled Auth users through the Admin API, record each result, then call `complete_system_reset`. A failed external task stays pending with its attempt count and error. The app must observe `application_status` and stop writes during the reset. The existing Flutter reset button must be rewired to this workflow before release.

## Deployment order

1. Inspect duplicate active contracts, payment dues and pending viewing slots. The migrations abort with a preflight error when they find a conflict; reconcile records manually without deleting history.
2. Run `supabase db reset` locally and execute `supabase/tests/workflows.sql`. Exercise anonymous, guest, tenant, landlord and superadmin calls through real Auth tokens.
3. Update and deploy Edge Functions that use the new RPCs. Configure SMTP and OTP templates, then verify guest signup, password recovery and landlord provisioning.
4. Link the intended hosted project with Supabase CLI and apply migrations using the CLI. Coordinate app release with the database and function deployment.
5. Run cross-device flows and reset failure recovery on a disposable project before applying them to live data.

Existing SQLite device records require a separate owner-verified import path. Never upload locally stored plaintext passwords; users must establish Supabase Auth credentials. Keep the device database intact until each record is imported and reconciled.
