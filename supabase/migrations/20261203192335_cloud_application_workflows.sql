-- Database boundary for the four-role application. Apply through Supabase CLI.
-- Existing records are retained; incompatible data stops the migration.
begin;

create or replace function public.current_profile_id()
returns bigint language sql stable security definer set search_path = '' as $$
  select id from public.profiles where auth_user_id = auth.uid()
    and activated and not account_deleted limit 1
$$;
create or replace function public.current_profile_role()
returns text language sql stable security definer set search_path = '' as $$
  select role from public.profiles where id = public.current_profile_id()
$$;

-- Direct table writes must not bypass contract ownership and financial checks.
drop policy if exists "Landlords manage their contracts" on public.contracts;
revoke insert, update, delete on public.contracts from public, anon, authenticated;

create or replace function public.require_landlord()
returns bigint language plpgsql stable security definer set search_path = '' as $$
declare v_id bigint;
begin
  v_id := public.current_profile_id();
  if v_id is null or public.current_profile_role() <> 'landlord' then
    raise exception 'Active landlord sign-in required' using errcode = '42501';
  end if;
  return v_id;
end;
$$;
revoke all on function public.require_landlord() from public, anon;
grant execute on function public.require_landlord() to authenticated;

-- Use a single canonical time format at both the write and request boundaries.
create or replace function public.canonical_viewing_time(p_value text)
returns text language plpgsql immutable set search_path = '' as $$
declare v_time time;
begin
  if p_value is null or trim(p_value) !~* '^([0-9]{1,2}):[0-9]{2}([:][0-9]{2})?[ ]*(AM|PM)?$' then
    raise exception 'Invalid viewing time' using errcode = '22023';
  end if;
  v_time := trim(p_value)::time;
  if extract(second from v_time) <> 0 then
    raise exception 'Viewing time must use whole minutes' using errcode = '22023';
  end if;
  return to_char(date '2000-01-01' + v_time, 'HH24:MI');
end;
$$;

do $$
begin
  if exists (
    select 1 from public.viewing_blackouts where rule_type = 'time'
    group by landlord_id, public.canonical_viewing_time(rule_value) having count(*) > 1
  ) then
    raise exception 'Preflight: duplicate blackout times after normalization; reconcile before migration';
  end if;
  if exists (
    select 1 from public.guest_viewing_requests where status = 'Pending'
    group by guest_id, room_id, requested_date,
      public.canonical_viewing_time(requested_time) having count(*) > 1
  ) then
    raise exception 'Preflight: duplicate guest slots after normalization; reconcile before migration';
  end if;
end;
$$;
update public.viewing_blackouts set rule_value = public.canonical_viewing_time(rule_value)
where rule_type = 'time';
update public.guest_viewing_requests set requested_time = public.canonical_viewing_time(requested_time);
update public.viewing_requests set requested_time = public.canonical_viewing_time(requested_time);

create or replace function public.validate_blackout()
returns trigger language plpgsql set search_path = '' as $$
begin
  -- The same landlord lock is held when requests and approvals are checked.
  perform pg_catalog.pg_advisory_xact_lock(hashtextextended('landlord:' || new.landlord_id::text, 0));
  if new.rule_type = 'time' then
    new.rule_value := public.canonical_viewing_time(new.rule_value);
  elsif new.rule_type = 'date' then
    if to_char(new.rule_value::date, 'YYYY-MM-DD') <> new.rule_value then
      raise exception 'Use YYYY-MM-DD for blocked dates';
    end if;
  elsif new.rule_type = 'month' then
    if new.rule_value !~ '^[0-9]{4}-(0[1-9]|1[0-2])$' then
      raise exception 'Use YYYY-MM for blocked months';
    end if;
  elsif new.rule_type = 'weekday' then
    if new.rule_value !~ '^[1-7]$' then raise exception 'Use ISO weekday 1 through 7'; end if;
  else
    raise exception 'Unsupported blackout rule';
  end if;
  return new;
end;
$$;
create trigger validate_blackout before insert or update on public.viewing_blackouts
for each row execute function public.validate_blackout();

create or replace function public.validate_viewing_slot(p_landlord bigint, p_date date, p_time time)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform pg_catalog.pg_advisory_xact_lock(hashtextextended('landlord:' || p_landlord::text, 0));
  if p_date is null or p_time is null or extract(second from p_time) <> 0
     or p_date + p_time <= (now() at time zone 'Asia/Manila')
     or p_time < time '08:00' or p_time > time '18:00' then
    raise exception 'Invalid or elapsed viewing slot' using errcode = '22023';
  end if;
  if exists (select 1 from public.viewing_blackouts b where b.landlord_id = p_landlord
    and ((b.rule_type = 'time' and b.rule_value = to_char(date '2000-01-01' + p_time, 'HH24:MI'))
      or (b.rule_type = 'date' and b.rule_value = to_char(p_date, 'YYYY-MM-DD'))
      or (b.rule_type = 'month' and b.rule_value = to_char(p_date, 'YYYY-MM'))
      or (b.rule_type = 'weekday' and b.rule_value = extract(isodow from p_date)::text))) then
    raise exception 'Viewing slot is blocked' using errcode = '22023';
  end if;
end;
$$;
revoke all on function public.validate_viewing_slot(bigint, date, time) from public, anon, authenticated;

create or replace function public.submit_guest_viewing(p_room_id bigint, p_date date, p_time time)
returns bigint language plpgsql security definer set search_path = '' as $$
declare v_guest bigint; v_landlord bigint; v_request bigint; v_time text;
begin
  v_guest := public.current_guest_id();
  if v_guest is null or not exists (select 1 from auth.users
      where id = auth.uid() and email_confirmed_at is not null) then
    raise exception 'Verified guest sign-in required' using errcode = '42501';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(hashtextextended('guest:' || v_guest::text, 0));
  -- Promotion takes the same row lock, so a tenant cannot race a new guest request.
  perform 1 from public.guest_accounts where id = v_guest
    and tenant_id is null and not account_deleted for update;
  if not found then raise exception 'Guest account required' using errcode = '42501'; end if;
  v_time := public.canonical_viewing_time(p_time::text);
  select id into v_request from public.guest_viewing_requests
    where guest_id = v_guest and room_id = p_room_id and requested_date = p_date
      and requested_time = v_time and status = 'Pending';
  if found then return v_request; end if;
  select r.landlord_id into v_landlord from public.rooms r
    join public.profiles p on p.id = r.landlord_id
    where r.id = p_room_id and r.available and p.role = 'landlord'
      and p.activated and not p.account_deleted for update of r;
  if not found then raise exception 'Room is unavailable'; end if;
  perform public.validate_viewing_slot(v_landlord, p_date, p_time);
  if (select count(*) from public.guest_viewing_requests where guest_id = v_guest
      and created_at >= (date_trunc('day', now() at time zone 'Asia/Manila') at time zone 'Asia/Manila')) >= 3 then
    raise exception 'Daily viewing request limit reached';
  end if;
  insert into public.guest_viewing_requests(guest_id, landlord_id, room_id, requested_date, requested_time)
    values(v_guest, v_landlord, p_room_id, p_date, v_time) returning id into v_request;
  insert into public.notifications(user_id, title, message)
    values(v_landlord, 'New viewing request', 'A verified guest requested a viewing.');
  return v_request;
end;
$$;

-- Pure calculation, shared with tests. The downpayment offsets earliest rent
-- installments; a refundable deposit is separate. Nothing is marked paid here.
create or replace function public.rent_schedule(p_rent numeric, p_months integer,
  p_downpayment numeric, p_deposit numeric, p_first_due date)
returns table(amount numeric, payment_type text, due_date date)
language plpgsql immutable set search_path = '' as $$
declare i integer; v_amount numeric;
begin
  if p_rent is null or p_rent::text in ('NaN','Infinity','-Infinity') or p_rent <= 0
     or p_months is null or p_months not between 1 and 120
     or p_downpayment is null or p_downpayment::text in ('NaN','Infinity','-Infinity')
     or p_downpayment < 0 or p_downpayment > p_rent * p_months
     or p_deposit is null or p_deposit::text in ('NaN','Infinity','-Infinity') or p_deposit < 0
     or p_first_due is null or not isfinite(p_first_due)
     or p_rent <> round(p_rent, 2) or p_downpayment <> round(p_downpayment, 2)
     or p_deposit <> round(p_deposit, 2) then
    raise exception 'Invalid rental financial terms' using errcode = '22023';
  end if;
  if p_deposit > 0 then return query select p_deposit, 'Security Deposit'::text, p_first_due; end if;
  if p_downpayment > 0 then return query select p_downpayment, 'Downpayment'::text, p_first_due; end if;
  for i in 0..p_months-1 loop
    v_amount := greatest(0, p_rent - greatest(0, p_downpayment - i * p_rent));
    if v_amount > 0 then
      return query select v_amount, 'Monthly Rent'::text, (p_first_due + make_interval(months => i))::date;
    end if;
  end loop;
end;
$$;
revoke all on function public.rent_schedule(numeric, integer, numeric, numeric, date) from public;
grant execute on function public.rent_schedule(numeric, integer, numeric, numeric, date) to authenticated, service_role;

drop function public.accept_guest_as_tenant(bigint, numeric, integer, text);
create or replace function public.accept_guest_as_tenant(p_request_id bigint,
  p_monthly_rent numeric, p_duration_months integer, p_downpayment numeric,
  p_security_deposit numeric, p_first_due_date date, p_contract_image text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_landlord bigint; v_guest public.guest_accounts%rowtype;
  v_request public.guest_viewing_requests%rowtype; v_room public.rooms%rowtype;
  v_tenant bigint; v_contract bigint; v_code text;
begin
  v_landlord := public.require_landlord();
  -- Validate all financial inputs even if no schedule rows would be emitted.
  perform * from public.rent_schedule(p_monthly_rent, p_duration_months, p_downpayment,
    p_security_deposit, p_first_due_date);
  if p_first_due_date < (now() at time zone 'Asia/Manila')::date then
    raise exception 'First payment date has passed';
  end if;
  select * into v_request from public.guest_viewing_requests
    where id = p_request_id and landlord_id = v_landlord for update;
  if not found then raise exception 'Viewing request not found' using errcode = '42501'; end if;
  if v_request.status = 'Accepted as Tenant' then
    select id into v_tenant from public.profiles where tenant_code = v_request.tenant_code;
    return jsonb_build_object('tenant_id', v_tenant, 'tenant_code', v_request.tenant_code);
  end if;
  if v_request.status <> 'Approved' or
     v_request.requested_date + v_request.requested_time::time > (now() at time zone 'Asia/Manila') then
    raise exception 'Approved completed viewing required';
  end if;
  select * into v_guest from public.guest_accounts where id = v_request.guest_id for update;
  if v_guest.tenant_id is not null or v_guest.account_deleted or not exists (
    select 1 from auth.users where id = v_guest.auth_user_id and email_confirmed_at is not null
  ) then raise exception 'Verified guest required'; end if;
  select * into v_room from public.rooms where id = v_request.room_id
    and landlord_id = v_landlord and available for update;
  if not found then raise exception 'Room is unavailable'; end if;
  if p_contract_image is null or split_part(p_contract_image, '/', 1) <> v_landlord::text
    or not exists(select 1 from storage.objects where bucket_id = 'contract-images' and name = p_contract_image) then
    raise exception 'Contract image upload required';
  end if;
  insert into public.profiles(auth_user_id, role, name, email, guest_id)
    values(v_guest.auth_user_id, 'tenant', v_guest.name, v_guest.email, v_guest.id)
    returning id into v_tenant;
  v_code := 'T-' || lpad(v_tenant::text, greatest(3,length(v_tenant::text)), '0');
  update public.profiles set tenant_code = v_code where id = v_tenant;
  insert into public.contracts(tenant_id, landlord_id, room_id, start_date, contract_end_date,
    monthly_rent, duration_months, security_deposit, advance_amount, total_contract_amount, contract_image, status)
    values(v_tenant, v_landlord, v_room.id, now(), now() + make_interval(months => p_duration_months),
      p_monthly_rent, p_duration_months, p_security_deposit, p_downpayment,
      p_monthly_rent * p_duration_months, p_contract_image, 'Active') returning id into v_contract;
  insert into public.payments(tenant_id, landlord_id, contract_id, amount, payment_type, due_date, status)
    select v_tenant, v_landlord, v_contract, s.amount, s.payment_type, s.due_date, 'Pending'
    from public.rent_schedule(p_monthly_rent, p_duration_months, p_downpayment,
      p_security_deposit, p_first_due_date) s;
  update public.rooms set available = false where id = v_room.id;
  update public.guest_accounts set tenant_id = v_tenant where id = v_guest.id;
  update public.guest_viewing_requests set status = 'Accepted as Tenant', tenant_code = v_code,
    status_updated_at = now() where id = v_request.id;
  insert into public.notifications(user_id, title, message)
    values(v_tenant, 'Rental confirmed', 'Your contract and payment schedule are ready. Sign in with your verified email.');
  return jsonb_build_object('tenant_id', v_tenant, 'tenant_code', v_code,
    'contract_id', v_contract, 'guest_id', v_guest.id, 'tenant_name', v_guest.name,
    'room_name', v_room.name, 'monthly_rent', p_monthly_rent, 'duration_months', p_duration_months,
    'security_deposit', p_security_deposit, 'advance_amount', p_downpayment,
    'total_contract_amount', p_monthly_rent * p_duration_months, 'first_due_date', p_first_due_date);
end;
$$;
revoke all on function public.accept_guest_as_tenant(bigint,numeric,integer,numeric,numeric,date,text) from public, anon;
grant execute on function public.accept_guest_as_tenant(bigint,numeric,integer,numeric,numeric,date,text) to authenticated;

create or replace function public.terminate_contract(p_contract_id bigint)
returns boolean language plpgsql security definer set search_path = '' as $$
declare v_landlord bigint; v_contract public.contracts%rowtype;
begin
  v_landlord := public.require_landlord();
  select * into v_contract from public.contracts where id = p_contract_id
    and landlord_id = v_landlord for update;
  if not found then raise exception 'Contract not found' using errcode = '42501'; end if;
  if v_contract.status = 'Terminated' then return false; end if;
  if v_contract.status <> 'Active' then raise exception 'Contract is not active'; end if;
  update public.contracts set status = 'Terminated', end_date = now() where id = p_contract_id;
  update public.rooms set available = true where id = v_contract.room_id;
  insert into public.notifications(user_id, title, message)
    values(v_contract.tenant_id, 'Contract ended', 'Your landlord has ended your rental contract.');
  return true;
end;
$$;
revoke all on function public.terminate_contract(bigint) from public, anon;
grant execute on function public.terminate_contract(bigint) to authenticated;

create or replace function public.set_contract_end_date(p_contract_id bigint, p_end_date timestamptz)
returns boolean language plpgsql security definer set search_path = '' as $$
declare v_landlord bigint; v_contract public.contracts%rowtype;
begin
  v_landlord := public.require_landlord();
  select * into v_contract from public.contracts where id = p_contract_id
    and landlord_id = v_landlord and status = 'Active' for update;
  if not found then raise exception 'Active contract not found' using errcode = '42501'; end if;
  if p_end_date is not null and p_end_date <= v_contract.start_date then raise exception 'End must follow start'; end if;
  update public.contracts set contract_end_date = p_end_date where id = p_contract_id;
  return true;
end;
$$;
revoke all on function public.set_contract_end_date(bigint,timestamptz) from public, anon;
grant execute on function public.set_contract_end_date(bigint,timestamptz) to authenticated;

-- Reviews and concerns must refer to the caller's actual rental, not arbitrary IDs.
drop policy "Tenants write their own reviews" on public.reviews;
create policy "Ended tenants write reviews" on public.reviews for insert to authenticated with check (
  tenant_id = public.current_profile_id() and public.current_profile_role() = 'tenant'
  and exists(select 1 from public.contracts c where c.tenant_id = reviews.tenant_id
    and c.landlord_id = reviews.landlord_id and c.room_id = reviews.room_id and c.status = 'Terminated')
);
drop policy "Tenants create their own reports" on public.reports;
create policy "Current tenants submit concerns" on public.reports for insert to authenticated with check (
  tenant_id = public.current_profile_id() and public.current_profile_role() = 'tenant'
  and status = 'Submitted' and landlord_reply is null and replied_at is null
  and exists(select 1 from public.contracts c where c.tenant_id = reports.tenant_id
    and c.landlord_id = reports.landlord_id and c.status = 'Active'
    and (reports.room_id is null or c.room_id = reports.room_id))
);

-- Retain historical rooms; soft deletion avoids destroying contracts and payments.
alter table public.rooms add column archived boolean not null default false;
revoke delete on public.rooms from public, anon, authenticated;
create or replace function public.archive_room(p_room_id bigint)
returns boolean language plpgsql security definer set search_path = '' as $$
declare v_landlord bigint;
begin
  v_landlord := public.require_landlord();
  perform 1 from public.rooms where id = p_room_id and landlord_id = v_landlord for update;
  if not found then raise exception 'Room not found' using errcode = '42501'; end if;
  if exists(select 1 from public.contracts where room_id = p_room_id and status = 'Active') then
    raise exception 'End the active contract before removing this room';
  end if;
  update public.rooms set archived = true, available = false where id = p_room_id;
  return true;
end;
$$;
revoke all on function public.archive_room(bigint) from public, anon;
grant execute on function public.archive_room(bigint) to authenticated;

-- A listed room cannot be made available while occupied, even through direct updates.
create or replace function public.guard_room_availability()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.available and (new.archived or exists (
    select 1 from public.contracts where room_id = new.id and status = 'Active')) then
    raise exception 'Archived or occupied rooms cannot be listed';
  end if;
  if tg_op = 'UPDATE' and new.landlord_id <> old.landlord_id then
    raise exception 'Room ownership cannot be reassigned';
  end if;
  return new;
end;
$$;
create trigger guard_room_availability before insert or update on public.rooms
for each row execute function public.guard_room_availability();

-- Close role gaps in the original permissive policies.
create or replace function public.current_guest_id()
returns bigint language sql stable security definer set search_path = '' as $$
  select g.id from public.guest_accounts g join auth.users u on u.id=g.auth_user_id
  where g.auth_user_id=auth.uid() and not g.account_deleted and g.tenant_id is null
    and u.email_confirmed_at is not null limit 1
$$;

drop policy "Landlords manage their apartment" on public.landlord_apartments;
create policy "Landlords manage their apartment" on public.landlord_apartments for all to authenticated
using (landlord_id=public.current_profile_id() and public.current_profile_role()='landlord')
with check (landlord_id=public.current_profile_id() and public.current_profile_role()='landlord');
drop policy "Landlords manage their announcements" on public.announcements;
create policy "Landlords manage their announcements" on public.announcements for all to authenticated
using (landlord_id=public.current_profile_id() and public.current_profile_role()='landlord')
with check (landlord_id=public.current_profile_id() and public.current_profile_role()='landlord');
drop policy "Announcements are readable by authenticated users" on public.announcements;
create policy "Tenants read their landlord announcements" on public.announcements for select to authenticated
using (public.is_superadmin() or exists(select 1 from public.contracts c
  where c.landlord_id=announcements.landlord_id and c.tenant_id=public.current_profile_id() and c.status='Active'));
drop policy "Landlords manage their viewing schedules" on public.viewing_blackouts;
create policy "Landlords manage their viewing schedules" on public.viewing_blackouts for all to authenticated
using (landlord_id=public.current_profile_id() and public.current_profile_role()='landlord')
with check (landlord_id=public.current_profile_id() and public.current_profile_role()='landlord');

-- Security-definer helper exposes only public availability of the landlord,
-- avoiding a profiles-RLS restriction on anonymous room browsing.
create or replace function public.listing_landlord_active(p_landlord_id bigint)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists(select 1 from public.profiles where id=p_landlord_id and role='landlord'
    and activated and not account_deleted)
$$;
revoke all on function public.listing_landlord_active(bigint) from public;
grant execute on function public.listing_landlord_active(bigint) to anon,authenticated;
drop policy "Available rooms are public" on public.rooms;
create policy "Available rooms are public" on public.rooms for select to anon,authenticated
using (available and not archived and public.listing_landlord_active(landlord_id));
create policy "Tenants can read their contracted rooms" on public.rooms for select to authenticated
using (exists(select 1 from public.contracts c where c.room_id=rooms.id and c.tenant_id=public.current_profile_id()));
create policy "Applicants can read requested rooms" on public.rooms for select to authenticated
using (exists(select 1 from public.guest_viewing_requests v where v.room_id=rooms.id and v.guest_id=public.current_guest_id())
  or exists(select 1 from public.viewing_requests v where v.room_id=rooms.id and v.tenant_id=public.current_profile_id()));

drop policy "Users send messages as themselves" on public.messages;
create policy "Rental counterparts send messages" on public.messages for insert to authenticated with check (
  sender_id=public.current_profile_id() and public.current_profile_role() in ('tenant','landlord')
  and length(trim(message)) between 1 and 10000
  and (exists(select 1 from public.contracts c where
    ((c.tenant_id=messages.sender_id and c.landlord_id=messages.receiver_id)
      or (c.landlord_id=messages.sender_id and c.tenant_id=messages.receiver_id))
    and (messages.room_id is null or c.room_id=messages.room_id))
    or exists(select 1 from public.viewing_requests v where
    ((v.tenant_id=messages.sender_id and v.landlord_id=messages.receiver_id)
      or (v.landlord_id=messages.sender_id and v.tenant_id=messages.receiver_id))
    and (messages.room_id is null or v.room_id=messages.room_id)))
);
drop policy "Guests and landlords send guest messages" on public.guest_messages;
create policy "Viewing counterparts send guest messages" on public.guest_messages for insert to authenticated with check (
  ((guest_id=public.current_guest_id() and sender_role='guest')
    or (landlord_id=public.current_profile_id() and public.current_profile_role()='landlord' and sender_role='landlord'))
  and length(trim(message)) between 1 and 10000
  and exists(select 1 from public.guest_viewing_requests v where v.guest_id=guest_messages.guest_id
    and v.landlord_id=guest_messages.landlord_id and v.room_id=guest_messages.room_id)
);
revoke update on public.guest_messages, public.notifications from authenticated;
grant update(is_read) on public.guest_messages, public.notifications to authenticated;
create policy "Guest message recipients mark read" on public.guest_messages for update to authenticated
using ((sender_role='guest' and landlord_id=public.current_profile_id())
  or (sender_role='landlord' and guest_id=public.current_guest_id()))
with check ((sender_role='guest' and landlord_id=public.current_profile_id())
  or (sender_role='landlord' and guest_id=public.current_guest_id()));

do $$
begin
  if exists(select 1 from public.reviews group by tenant_id,room_id having count(*)>1) then
    raise exception 'Preflight: duplicate tenant/room reviews require reconciliation';
  end if;
end;
$$;
create unique index one_review_per_tenant_room on public.reviews(tenant_id,room_id);

-- Tenants use the same server-side slot validation as guests.
revoke insert, update on public.viewing_requests from public, anon, authenticated;
revoke update(status) on public.viewing_requests from public, anon, authenticated;
create or replace function public.submit_tenant_viewing(p_room_id bigint,p_date date,p_time time,p_message text default '')
returns bigint language plpgsql security definer set search_path = '' as $$
declare v_tenant bigint; v_landlord bigint; v_id bigint; v_time text;
begin
  v_tenant:=public.current_profile_id();
  if v_tenant is null or public.current_profile_role()<>'tenant' then
    raise exception 'Tenant sign-in required' using errcode='42501';
  end if;
  if length(p_message)>10000 then raise exception 'Message too long'; end if;
  perform pg_catalog.pg_advisory_xact_lock(hashtextextended('tenant:'||v_tenant::text,0));
  v_time:=public.canonical_viewing_time(p_time::text);
  select id into v_id from public.viewing_requests where tenant_id=v_tenant and room_id=p_room_id
    and requested_date=p_date and requested_time=v_time and status='Pending';
  if found then return v_id; end if;
  select landlord_id into v_landlord from public.rooms where id=p_room_id and available and not archived
    and public.listing_landlord_active(landlord_id) for update;
  if not found then raise exception 'Room is unavailable'; end if;
  perform public.validate_viewing_slot(v_landlord,p_date,p_time);
  if (select count(*) from public.viewing_requests where tenant_id=v_tenant
    and created_at>=date_trunc('day',now() at time zone 'Asia/Manila') at time zone 'Asia/Manila')>=3 then
    raise exception 'Daily viewing request limit reached';
  end if;
  insert into public.viewing_requests(tenant_id,landlord_id,room_id,requested_date,requested_time,message)
    values(v_tenant,v_landlord,p_room_id,p_date,v_time,p_message) returning id into v_id;
  return v_id;
end;
$$;
revoke all on function public.submit_tenant_viewing(bigint,date,time,text) from public,anon;
grant execute on function public.submit_tenant_viewing(bigint,date,time,text) to authenticated;

create or replace function public.review_tenant_viewing(p_request_id bigint,p_approve boolean)
returns boolean language plpgsql security definer set search_path = '' as $$
declare v_landlord bigint; v_request public.viewing_requests%rowtype;
begin
  v_landlord:=public.require_landlord();
  if p_approve is null then raise exception 'Decision required'; end if;
  select * into v_request from public.viewing_requests where id=p_request_id and landlord_id=v_landlord for update;
  if not found then raise exception 'Request not found' using errcode='42501'; end if;
  if v_request.status<>'Pending' then return false; end if;
  if p_approve then perform public.validate_viewing_slot(v_landlord,v_request.requested_date,v_request.requested_time::time); end if;
  update public.viewing_requests set status=case when p_approve then 'Approved' else 'Rejected' end where id=p_request_id;
  return true;
end;
$$;
revoke all on function public.review_tenant_viewing(bigint,boolean) from public,anon;
grant execute on function public.review_tenant_viewing(bigint,boolean) to authenticated;

create or replace function public.review_guest_viewing(p_request_id bigint,p_approve boolean)
returns boolean language plpgsql security definer set search_path = '' as $$
declare v_landlord bigint; v_request public.guest_viewing_requests%rowtype;
begin
  v_landlord:=public.require_landlord();
  if p_approve is null then raise exception 'Decision required'; end if;
  select * into v_request from public.guest_viewing_requests where id=p_request_id and landlord_id=v_landlord for update;
  if not found then raise exception 'Request not found' using errcode='42501'; end if;
  if v_request.status<>'Pending' then return false; end if;
  if p_approve then perform public.validate_viewing_slot(v_landlord,v_request.requested_date,v_request.requested_time::time); end if;
  update public.guest_viewing_requests set status=case when p_approve then 'Approved' else 'Rejected' end,
    status_updated_at=now() where id=p_request_id;
  return true;
end;
$$;

-- Expiration is deterministic and can be called before dashboard queries or by a scheduler.
create or replace function public.expire_contracts()
returns integer language plpgsql security definer set search_path = '' as $$
declare c record; n integer:=0;
begin
  for c in select * from public.contracts where status='Active' and contract_end_date<=now()
    order by id for update skip locked loop
    update public.contracts set status='Terminated',end_date=contract_end_date where id=c.id;
    update public.rooms set available=not archived where id=c.room_id;
    insert into public.notifications(user_id,title,message) values(c.tenant_id,'Contract expired','Your rental term has ended. You can submit a review.');
    n:=n+1;
  end loop;
  return n;
end;
$$;
revoke all on function public.expire_contracts() from public,anon,authenticated;
grant execute on function public.expire_contracts() to service_role;

create or replace function public.deactivate_tenant_account()
returns void language plpgsql security definer set search_path = '' as $$
declare v_id bigint;
begin
  v_id:=public.current_profile_id();
  if v_id is null or public.current_profile_role()<>'tenant' then raise exception 'Tenant required' using errcode='42501'; end if;
  perform 1 from public.profiles where id=v_id for update;
  if exists(select 1 from public.contracts where tenant_id=v_id and status='Active') then
    raise exception 'Active contract must end first';
  end if;
  update public.profiles set account_deleted=true,activated=false where id=v_id;
end;
$$;
revoke all on function public.deactivate_tenant_account() from public,anon;
grant execute on function public.deactivate_tenant_account() to authenticated;

create view public.landlord_monthly_collections with (security_invoker=true) as
select landlord_id,extract(year from paid_at at time zone 'Asia/Manila')::integer as year,
  extract(month from paid_at at time zone 'Asia/Manila')::integer as month,
  sum(amount) as total,
  coalesce(sum(amount) filter(where payment_type='Security Deposit'),0) as deposits,
  coalesce(sum(amount) filter(where payment_type<>'Security Deposit'),0) as rent_collected
from public.payments where status='Paid' and paid_at is not null
  and landlord_id=public.current_profile_id() and public.current_profile_role()='landlord'
 group by landlord_id,year,month;
grant select on public.landlord_monthly_collections to authenticated;

commit;
