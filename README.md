# RENtahanan

RENtahanan is a Flutter apartment-management prototype backed by on-device
SQLite.

## Run

```powershell
flutter pub get
flutter run
```

## Supabase migration status

The Supabase schema and the server-side landlord provisioning function are
prepared under `supabase/`, and the Flutter Supabase dependency is installed.
The app's current account and rental operations still use SQLite; the migration
to Supabase-backed operations is not complete yet.

After creating a Supabase project:

1. Apply `supabase/migrations/20261126193000_initial_schema.sql` in the
   Supabase SQL Editor.
2. Create the first Superadmin user in Supabase Auth, then promote the matching
   row in `public.profiles` to `superadmin` from the SQL Editor.
3. Deploy `supabase/functions/admin-manage-landlord` and configure its
   Supabase URL, anon key, and service-role key as Edge Function secrets. Never
   put the service-role key in the Flutter app.
4. Configure the Flutter app with `SUPABASE_URL` and
   `SUPABASE_PUBLISHABLE_KEY` using `--dart-define`. The publishable key is
   intended for client use; row-level security is required for data access.

Existing SQLite records and images have not been imported. Existing passwords
should not be copied; users will need to establish Supabase Auth passwords.

## Current account flows

- **Landlord:** Create the local superadmin password on first use from
  **Login > Superadmin Login**. The superadmin can provision at most
  two landlord accounts, set each landlord's password, assign each a landlord
  ID, and save the apartment name, address, floor count, and unit count.
  The Superadmin dashboard summarizes users, properties, and room occupancy,
  provides account and property monitoring, and lets the superadmin edit
  landlord names, contact details, email addresses, and passwords. Landlords
  sign in with their assigned ID and password.
- **Guest:** Browse available rooms without signing in, choose **View**, and
  submit a request with a name, password, and viewing schedule. The request
  creates a Guest ID and opens the limited Guest dashboard. Guests can browse
  again while signed in and submit more requests under that same Guest ID; the
  Home, My Request, and Profile tabs show room-request updates and schedules
  only. Guest ID login is available from **Login > Tenant > Guest? Track a
  viewing request**. When the guest completes tenant activation, Guest ID
  access is removed while viewing history is retained; the tenant signs in
  with their tenant email and password.
- **Landlord review:** Review guest and tenant viewing requests in separate
  tabs under **Viewing Requests**. Approving a guest viewing request does not
  make them a tenant; accepting them as a tenant requires a separate
  confirmation and contract setup. Active tenant
  profiles and payment records are available in Explore; landlords can record
  rent dues and mark payments as paid. Landlords can attach up to five room
  photos when
  adding a listing and attach a contract image when accepting a tenant.
  Announcements are shown at the top of the dashboard, and landlords can review
  monthly sales and annual net collected payments from the dashboard.
  The landlord dashboard places announcements first, editable property cards
  second, and a monthly collections graph with financial summary third. Room
  photos are stored as app-managed files to avoid oversized SQLite rows.
  Tenant ratings, feedback, and suggestions are also available on the landlord
  dashboard after a contract ends. The landlord Messages inbox combines tenant
  conversations with guest viewing requests and messages, with unread, current
  tenant, and viewing guest filters. Landlord and tenant bottom navigation is
  role-specific; management tools remain grouped on each role's management tab.
- **Tenant:** When a landlord confirms a rental, the guest completes their
  tenant profile and accepts the Terms & Conditions. Their guest account is
  linked to the tenant profile rather than deleted, so the existing Guest ID
  and password continue to access the upgraded account. Tenants can view their
  contract image in My Contract.
  Tenant dashboards show announcements from their landlord near the top. When
  a contract expires, the tenant is notified and prompted to leave a rating,
  feedback, and optional suggestions. Tenants with no active contract can keep
  their account to browse rooms and message landlords, or deactivate it while
  retaining historical rental records.
- **Confirmations:** Superadmin logout requires two confirmations. Guest
  viewing approval and accepting a guest as a tenant each require two
  confirmations. Removing a room or announcement and terminating a contract
  also require confirmation.
- **Account email addresses:** New tenant and landlord accounts must use a
  Gmail, Yahoo, or Outlook address.
- **Viewing schedules:** Landlords can block recurring weekdays, specific
  dates, or entire months in Explore > Viewing Availability. Guests and tenants
  can request viewings only on available dates and between 8:00 AM and 6:00 PM.

The sales report counts paid payment records only; outstanding dues are
excluded. Operating expenses are not tracked, so the annual net collected
value is not a profit-after-expenses calculation.

## Prototype security and storage

This project stores accounts, passwords, requests, and rental data in a local
SQLite database. The first-run superadmin setup is not a secure identity or
authorization service: anyone with access to the app/device can reach local
setup and data. Passwords are not protected by a production-grade server-side
authentication system. Before real deployment, use a trusted backend, secure
password hashing, and server-enforced landlord/superadmin authorization.

The app no longer seeds demo landlord or tenant accounts on a fresh database.
Existing local databases are migrated when the app is upgraded.

The local Superadmin dashboard supports landlord provisioning and editing.
Landlord account activation/deactivation controls are not available in this
prototype.
