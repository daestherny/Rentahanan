-- Abort with an actionable error before enforcing uniqueness on existing data.
-- Resolve conflicts explicitly; this migration never deletes historical rows.
do $$
begin
  if exists (select 1 from public.contracts where status = 'Active'
             group by room_id having count(*) > 1) then
    raise exception 'Preflight: multiple active contracts per room; reconcile before migration';
  end if;
  if exists (select 1 from public.payments
             group by contract_id, due_date, payment_type having count(*) > 1)
     or exists (select 1 from public.payments where status not in ('Pending', 'Paid')) then
    raise exception 'Preflight: duplicate payment dues or unsupported statuses; reconcile before migration';
  end if;
  if exists (select 1 from public.guest_viewing_requests where status = 'Pending'
             group by guest_id, room_id, requested_date, requested_time having count(*) > 1) then
    raise exception 'Preflight: duplicate pending guest requests; reconcile before migration';
  end if;
end;
$$;

-- Guest registration is handled by Supabase Auth with email confirmation.
-- A request can only be written through this function after confirmation.
-- Public signup metadata cannot select an elevated role.
create or replace function public.handle_new_auth_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_guest_id bigint;
  v_name text;
begin
  v_name := coalesce(
    nullif(trim(new.raw_user_meta_data ->> 'name'), ''),
    split_part(new.email, '@', 1)
  );
  insert into public.guest_accounts (auth_user_id, name, email)
  values (new.id, v_name, lower(new.email))
  returning id into v_guest_id;

  update public.guest_accounts
  set guest_code = 'G-' || lpad(v_guest_id::text, greatest(3, length(v_guest_id::text)), '0')
  where id = v_guest_id;
  return new;
end;
$$;

create or replace function public.current_guest_id()
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
  select id from public.guest_accounts
  where auth_user_id = auth.uid()
    and account_deleted = false
    and tenant_id is null
  limit 1
$$;

-- The initial administrator is promoted only by a service-role CLI call after
-- completing normal email verification. Never expose this function to clients.
create or replace function public.bootstrap_superadmin(p_auth_user_id uuid)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_guest public.guest_accounts%rowtype;
  v_profile_id bigint;
begin
  perform pg_catalog.pg_advisory_xact_lock(917431);
  if exists (select 1 from public.profiles where role = 'superadmin') then
    raise exception 'Superadmin already exists';
  end if;

  select g.* into v_guest
  from public.guest_accounts g
  join auth.users u on u.id = g.auth_user_id
  where g.auth_user_id = p_auth_user_id
    and g.account_deleted = false and u.email_confirmed_at is not null
  for update of g;
  if not found then
    raise exception 'Verified account required';
  end if;

  delete from public.guest_accounts where id = v_guest.id;
  insert into public.profiles (auth_user_id, role, name, email)
  values (p_auth_user_id, 'superadmin', v_guest.name, v_guest.email)
  returning id into v_profile_id;
  return v_profile_id;
end;
$$;

revoke all on function public.bootstrap_superadmin(uuid)
from public, anon, authenticated;
grant execute on function public.bootstrap_superadmin(uuid) to service_role;

revoke insert on public.guest_viewing_requests from public, anon, authenticated;

create unique index guest_pending_viewing_slot_unique
on public.guest_viewing_requests (guest_id, room_id, requested_date, requested_time)
where status = 'Pending';

create or replace function public.submit_guest_viewing(
  p_room_id bigint,
  p_date date,
  p_time time without time zone
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_guest_id bigint;
  v_landlord_id bigint;
  v_request_id bigint;
  v_time_text text := to_char(current_date + p_time, 'HH24:MI');
begin
  if auth.uid() is null or not exists (
    select 1 from auth.users
    where id = auth.uid() and email_confirmed_at is not null
  ) then
    raise exception 'Verified guest sign-in required';
  end if;

  select id into v_guest_id
  from public.guest_accounts
  where auth_user_id = auth.uid() and account_deleted = false and tenant_id is null;
  if v_guest_id is null then
    raise exception 'Guest account required';
  end if;

  if p_date is null or (p_date + p_time) <= (now() at time zone 'Asia/Manila')
     or p_time is null or p_time < time '08:00' or p_time > time '18:00' then
    raise exception 'Invalid viewing date or time';
  end if;

  -- Serialize requests from this guest before checking daily limits.
  perform pg_catalog.pg_advisory_xact_lock(v_guest_id);
  select id into v_request_id from public.guest_viewing_requests
  where guest_id = v_guest_id and room_id = p_room_id
    and requested_date = p_date and requested_time = v_time_text
    and status = 'Pending';
  if v_request_id is not null then
    return v_request_id;
  end if;

  if (
    select count(*) from public.guest_viewing_requests
    where guest_id = v_guest_id
      and created_at >= date_trunc('day', now() at time zone 'Asia/Manila')
                        at time zone 'Asia/Manila'
  ) >= 3 then
    raise exception 'Daily viewing request limit reached';
  end if;

  select landlord_id into v_landlord_id
  from public.rooms
  where id = p_room_id and available = true
  for update;
  if v_landlord_id is null then
    raise exception 'Room is unavailable';
  end if;

  if exists (
    select 1 from public.viewing_blackouts
    where landlord_id = v_landlord_id
      and (
        (rule_type = 'date' and rule_value = to_char(p_date, 'YYYY-MM-DD'))
        or (rule_type = 'month' and rule_value = to_char(p_date, 'YYYY-MM'))
        or (rule_type = 'weekday' and rule_value = extract(isodow from p_date)::text)
        or (rule_type = 'time' and rule_value = v_time_text)
      )
  ) then
    raise exception 'Viewing slot is blocked';
  end if;

  insert into public.guest_viewing_requests (
    guest_id, landlord_id, room_id, requested_date, requested_time
  ) values (
    v_guest_id, v_landlord_id, p_room_id, p_date, v_time_text
  ) returning id into v_request_id;

  return v_request_id;
end;
$$;

revoke all on function public.submit_guest_viewing(bigint, date, time without time zone)
from public, anon;
grant execute on function public.submit_guest_viewing(bigint, date, time without time zone)
to authenticated;

-- A room can have one active contract at a time, even under concurrent requests.
create unique index contracts_one_active_per_room
on public.contracts (room_id) where status = 'Active';

create or replace function public.accept_guest_as_tenant(
  p_request_id bigint,
  p_downpayment numeric,
  p_duration_months integer,
  p_contract_image text
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_landlord_id bigint;
  v_guest public.guest_accounts%rowtype;
  v_request public.guest_viewing_requests%rowtype;
  v_room public.rooms%rowtype;
  v_tenant_id bigint;
  v_tenant_code text;
begin
  select id into v_landlord_id from public.profiles
  where auth_user_id = auth.uid() and role = 'landlord'
    and activated = true and account_deleted = false;
  if v_landlord_id is null then
    raise exception 'Active landlord sign-in required';
  end if;

  if p_downpayment is null or p_downpayment < 0
     or p_duration_months is null or p_duration_months < 1 or p_duration_months > 120
     or p_contract_image is null or p_contract_image = '' then
    raise exception 'Invalid contract details';
  end if;

  select * into v_request from public.guest_viewing_requests
  where id = p_request_id and landlord_id = v_landlord_id
  for update;
  if not found or v_request.status <> 'Approved'
     or v_request.requested_date > (now() at time zone 'Asia/Manila')::date then
    raise exception 'Approved completed viewing required';
  end if;

  select * into v_guest from public.guest_accounts
  where id = v_request.guest_id and account_deleted = false
    and tenant_id is null for update;
  if not found or not exists (
    select 1 from auth.users
    where id = v_guest.auth_user_id and email_confirmed_at is not null
  ) then
    raise exception 'Verified guest required';
  end if;

  select * into v_room from public.rooms
  where id = v_request.room_id and landlord_id = v_landlord_id
    and available = true for update;
  if not found then
    raise exception 'Room is unavailable';
  end if;

  if left(p_contract_image, length(v_landlord_id::text) + 1)
     <> v_landlord_id::text || '/'
     or not exists (
       select 1 from storage.objects
       where bucket_id = 'contract-images' and name = p_contract_image
     ) then
    raise exception 'Contract image upload required';
  end if;

  insert into public.profiles (auth_user_id, role, name, email, guest_id)
  values (v_guest.auth_user_id, 'tenant', v_guest.name, v_guest.email, v_guest.id)
  returning id into v_tenant_id;
  v_tenant_code := 'T-' || lpad(v_tenant_id::text, 3, '0');
  update public.profiles set tenant_code = v_tenant_code where id = v_tenant_id;

  insert into public.contracts (
    tenant_id, landlord_id, room_id, start_date, end_date,
    contract_end_date, monthly_rent, duration_months,
    advance_amount, total_contract_amount, contract_image, status
  ) values (
    v_tenant_id, v_landlord_id, v_room.id, now(),
    now() + make_interval(months => p_duration_months),
    now() + make_interval(months => p_duration_months), v_room.price,
    p_duration_months, p_downpayment,
    v_room.price * p_duration_months, p_contract_image, 'Active'
  );

  update public.rooms set available = false where id = v_room.id;
  update public.guest_accounts set tenant_id = v_tenant_id where id = v_guest.id;
  update public.guest_viewing_requests
  set status = 'Tenant', tenant_code = v_tenant_code, status_updated_at = now()
  where id = v_request.id;

  return v_tenant_id;
end;
$$;

revoke all on function public.accept_guest_as_tenant(bigint, numeric, integer, text)
from public, anon;
grant execute on function public.accept_guest_as_tenant(bigint, numeric, integer, text)
to authenticated;

-- Restrict clients to the columns they are allowed to change.
revoke update on public.messages from authenticated;
grant update (is_read) on public.messages to authenticated;
revoke update on public.reports from authenticated;
grant update (status, landlord_reply, replied_at) on public.reports to authenticated;
revoke update on public.viewing_requests from authenticated;
grant update (status) on public.viewing_requests to authenticated;
revoke update on public.guest_viewing_requests from authenticated;

create or replace function public.review_guest_viewing(
  p_request_id bigint,
  p_approve boolean
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_landlord_id bigint;
  v_changed bigint;
begin
  select id into v_landlord_id from public.profiles
  where auth_user_id = auth.uid() and role = 'landlord'
    and activated = true and account_deleted = false;
  if v_landlord_id is null or p_approve is null then
    raise exception 'Active landlord decision required';
  end if;

  update public.guest_viewing_requests
  set status = case when p_approve then 'Approved' else 'Rejected' end,
      status_updated_at = now()
  where id = p_request_id and landlord_id = v_landlord_id
    and status = 'Pending';
  get diagnostics v_changed = row_count;
  return v_changed = 1;
end;
$$;

revoke all on function public.review_guest_viewing(bigint, boolean)
from public, anon;
grant execute on function public.review_guest_viewing(bigint, boolean)
to authenticated;

alter table public.payments
  add constraint payments_status_valid check (status in ('Pending', 'Paid'));
create unique index payments_one_due_per_contract
on public.payments (contract_id, due_date, payment_type);

drop policy "Landlords manage payment records" on public.payments;
create policy "Landlords create payments for their contracts"
on public.payments for insert to authenticated
with check (
  landlord_id = public.current_profile_id()
  and public.current_profile_role() = 'landlord'
  and status = 'Pending'
  and paid_at is null
  and exists (
    select 1 from public.contracts c
    where c.id = contract_id and c.landlord_id = payments.landlord_id
      and c.tenant_id = payments.tenant_id
  )
);

revoke update, delete on public.payments from public, anon, authenticated;

create or replace function public.mark_payment_paid(p_payment_id bigint)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_landlord_id bigint;
  v_changed bigint;
begin
  select id into v_landlord_id from public.profiles
  where auth_user_id = auth.uid() and role = 'landlord'
    and activated = true and account_deleted = false;
  if v_landlord_id is null then
    raise exception 'Active landlord sign-in required';
  end if;

  update public.payments
  set status = 'Paid', paid_at = now()
  where id = p_payment_id and landlord_id = v_landlord_id
    and status = 'Pending';
  get diagnostics v_changed = row_count;
  return v_changed = 1;
end;
$$;

revoke all on function public.mark_payment_paid(bigint) from public, anon;
grant execute on function public.mark_payment_paid(bigint) to authenticated;
