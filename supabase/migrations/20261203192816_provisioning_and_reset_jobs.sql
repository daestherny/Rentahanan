begin;

-- No passwords or tokens are persisted in the provisioning journal.
create table public.landlord_provisioning_jobs (
  id uuid primary key,
  actor_id bigint not null references public.profiles(id),
  email text not null unique,
  details jsonb not null,
  status text not null default 'pending' check (status in ('pending','complete','failed')),
  profile_id bigint references public.profiles(id),
  last_error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.landlord_provisioning_jobs enable row level security;
revoke all on public.landlord_provisioning_jobs from anon, authenticated;
grant select, insert, update, delete on public.landlord_provisioning_jobs to service_role;

create or replace function public.reserve_landlord_provision(
  p_request_id uuid, p_actor_id bigint, p_details jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_details jsonb; v_email text; v_job public.landlord_provisioning_jobs%rowtype;
  v_auth uuid;
begin
  if not exists(select 1 from public.profiles where id = p_actor_id
    and role = 'superadmin' and activated and not account_deleted) then
    raise exception 'Superadmin required' using errcode = '42501';
  end if;
  v_email := lower(trim(p_details->>'email'));
  v_details := jsonb_build_object('name', trim(p_details->>'name'), 'email', v_email,
    'contact_number', trim(p_details->>'contact_number'),
    'apartment_name', trim(p_details->>'apartment_name'), 'location', trim(p_details->>'location'),
    'total_floors', (p_details->>'total_floors')::integer,
    'total_rooms', (p_details->>'total_rooms')::integer,
    'monthly_rent', (p_details->>'monthly_rent')::numeric,
    'pet_friendly', coalesce((p_details->>'pet_friendly')::boolean, false),
    'price_tier', coalesce(nullif(trim(p_details->>'price_tier'), ''), 'Standard'));
  if p_request_id is null or v_email is null or v_email !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$'
    or coalesce(v_details->>'name','') = '' or coalesce(v_details->>'contact_number','') = ''
    or coalesce(v_details->>'apartment_name','') = '' or coalesce(v_details->>'location','') = ''
    or coalesce((v_details->>'total_floors')::integer,0) < 1
    or coalesce((v_details->>'total_rooms')::integer,0) < 1
    or coalesce((v_details->>'monthly_rent')::numeric,0) <= 0
    or v_details->>'monthly_rent' in ('NaN','Infinity','-Infinity') then
    raise exception 'Invalid landlord or apartment details' using errcode = '22023';
  end if;
  insert into public.landlord_provisioning_jobs(id, actor_id, email, details)
    values(p_request_id, p_actor_id, v_email, v_details) on conflict(id) do nothing;
  select * into v_job from public.landlord_provisioning_jobs where id = p_request_id for update;
  if v_job.actor_id <> p_actor_id or v_job.details <> v_details then
    raise exception 'Provisioning key was already used with different details';
  end if;
  select id into v_auth from auth.users where lower(email) = v_email
    and raw_app_meta_data->>'provisioning_request' = p_request_id::text;
  return jsonb_build_object('request_id', v_job.id, 'status', v_job.status,
    'auth_user_id', v_auth, 'profile_id', v_job.profile_id);
end;
$$;
revoke all on function public.reserve_landlord_provision(uuid,bigint,jsonb) from public, anon, authenticated;
grant execute on function public.reserve_landlord_provision(uuid,bigint,jsonb) to service_role;

create or replace function public.complete_landlord_provision(p_request_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_job public.landlord_provisioning_jobs%rowtype; v_auth uuid; v_id bigint; v_code text;
begin
  select * into v_job from public.landlord_provisioning_jobs where id = p_request_id for update;
  if not found then raise exception 'Provisioning request not found'; end if;
  if v_job.status = 'complete' then
    select landlord_code into v_code from public.profiles where id = v_job.profile_id;
    return jsonb_build_object('id', v_job.profile_id, 'landlord_code', v_code);
  end if;
  if not exists(select 1 from public.profiles where id = v_job.actor_id and role = 'superadmin'
    and activated and not account_deleted) then raise exception 'Superadmin no longer active'; end if;
  -- Only the Admin API can write app metadata; public signup metadata is ignored.
  select id into v_auth from auth.users where lower(email) = v_job.email
    and raw_app_meta_data->>'provisioning_request' = p_request_id::text;
  if not found then raise exception 'Provisioned Auth user not found'; end if;
  delete from public.guest_accounts where auth_user_id = v_auth;
  insert into public.profiles(auth_user_id,role,name,email,contact_number)
    values(v_auth,'landlord',v_job.details->>'name',v_job.email,v_job.details->>'contact_number')
    returning id into v_id;
  v_code := 'L-' || lpad(v_id::text, greatest(3,length(v_id::text)), '0');
  update public.profiles set landlord_code = v_code where id = v_id;
  insert into public.landlord_apartments(landlord_id,apartment_name,location,total_floors,total_rooms,
    monthly_rent,pet_friendly,price_tier)
  values(v_id,v_job.details->>'apartment_name',v_job.details->>'location',
    (v_job.details->>'total_floors')::integer,(v_job.details->>'total_rooms')::integer,
    (v_job.details->>'monthly_rent')::numeric,(v_job.details->>'pet_friendly')::boolean,
    v_job.details->>'price_tier');
  update public.landlord_provisioning_jobs set status = 'complete', profile_id = v_id,
    last_error = null, updated_at = now() where id = p_request_id;
  return jsonb_build_object('id',v_id,'landlord_code',v_code);
end;
$$;
revoke all on function public.complete_landlord_provision(uuid) from public, anon, authenticated;
grant execute on function public.complete_landlord_provision(uuid) to service_role;

-- Auth email changes are reflected only after GoTrue commits the new email.
create or replace function public.sync_verified_auth_email()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.email is distinct from old.email and new.email_confirmed_at is not null then
    update public.profiles set email = lower(new.email) where auth_user_id = new.id;
    update public.guest_accounts set email = lower(new.email) where auth_user_id = new.id;
  end if;
  return new;
end;
$$;
create trigger sync_verified_auth_email after update of email on auth.users
for each row execute function public.sync_verified_auth_email();

-- Reset is a resumable maintenance operation, not a cross-service transaction.
-- Keep this journal even after deleting the business data.
create table public.reset_runs (
  id uuid primary key default gen_random_uuid(),
  actor_auth_id uuid not null,
  phase text not null default 'storage' check (phase in ('storage','auth','complete')),
  created_at timestamptz not null default now(),
  completed_at timestamptz
);
create unique index one_active_reset on public.reset_runs ((true)) where phase <> 'complete';
create table public.reset_tasks (
  id bigint generated always as identity primary key,
  reset_id uuid not null references public.reset_runs(id),
  kind text not null check (kind in ('storage','auth')),
  bucket text not null default '',
  target text not null,
  done boolean not null default false,
  attempts integer not null default 0,
  last_error text,
  updated_at timestamptz not null default now(),
  unique(reset_id,kind,bucket,target)
);
alter table public.reset_runs enable row level security;
alter table public.reset_tasks enable row level security;
revoke all on public.reset_runs, public.reset_tasks from anon, authenticated;
grant select on public.reset_runs, public.reset_tasks to authenticated;
create policy "Superadmin reads reset progress" on public.reset_runs for select to authenticated using(public.is_superadmin());
create policy "Superadmin reads reset tasks" on public.reset_tasks for select to authenticated using(public.is_superadmin());
grant all on public.reset_runs, public.reset_tasks to service_role;
grant usage, select on sequence public.reset_tasks_id_seq to service_role;

create or replace function public.maintenance_active()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists(select 1 from public.reset_runs where phase <> 'complete')
$$;
revoke all on function public.maintenance_active() from public;
grant execute on function public.maintenance_active() to anon, authenticated;

drop policy "Landlords upload room images into their own folder" on storage.objects;
create policy "Landlords upload room images into their own folder"
on storage.objects for insert to authenticated with check (
  bucket_id='room-images' and not public.maintenance_active()
  and public.current_profile_role()='landlord'
  and (storage.foldername(name))[1]=public.current_profile_id()::text
);
drop policy "Landlords update room images in their own folder" on storage.objects;
create policy "Landlords update room images in their own folder"
on storage.objects for update to authenticated
using (bucket_id='room-images' and not public.maintenance_active()
  and (storage.foldername(name))[1]=public.current_profile_id()::text)
with check (bucket_id='room-images' and not public.maintenance_active()
  and (storage.foldername(name))[1]=public.current_profile_id()::text);
drop policy "Landlords delete room images in their own folder" on storage.objects;
create policy "Landlords delete room images in their own folder"
on storage.objects for delete to authenticated using (
  bucket_id='room-images' and not public.maintenance_active()
  and (storage.foldername(name))[1]=public.current_profile_id()::text
);
drop policy "Landlords upload contract images into their own folder" on storage.objects;
create policy "Landlords upload contract images into their own folder"
on storage.objects for insert to authenticated with check (
  bucket_id='contract-images' and not public.maintenance_active()
  and public.current_profile_role()='landlord'
  and (storage.foldername(name))[1]=public.current_profile_id()::text
);

create or replace function public.guard_reset_writes()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_reset uuid;
begin
  perform pg_catalog.pg_advisory_xact_lock_shared(917432::bigint);
  select id into v_reset from public.reset_runs where phase <> 'complete';
  if v_reset is not null and current_setting('rentahanan.reset_id',true) is distinct from v_reset::text then
    raise exception 'System maintenance in progress; retry after reset completes' using errcode = '55000';
  end if;
  if tg_op = 'DELETE' then return old; end if;
  return new;
end;
$$;
-- Row triggers cover security-definer RPCs as well as normal table writes.
do $$
declare t text;
begin
  foreach t in array array['profiles','guest_accounts','landlord_apartments','rooms','contracts',
    'viewing_requests','guest_viewing_requests','messages','guest_messages','payments','reviews',
    'reports','notifications','announcements','viewing_blackouts','landlord_provisioning_jobs'] loop
    execute format('create trigger reset_write_guard before insert or update or delete on public.%I for each row execute function public.guard_reset_writes()',t);
  end loop;
end;
$$;

create or replace function public.application_status()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('maintenance', exists(select 1 from public.reset_runs where phase <> 'complete'))
$$;
revoke all on function public.application_status() from public;
grant execute on function public.application_status() to anon, authenticated;

create or replace function public.begin_system_reset()
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_reset uuid;
begin
  if not public.is_superadmin() then raise exception 'Superadmin required' using errcode = '42501'; end if;
  perform pg_catalog.pg_advisory_xact_lock(917432::bigint);
  select id into v_reset from public.reset_runs where phase <> 'complete';
  if not found then
    insert into public.reset_runs(actor_auth_id) values(auth.uid()) returning id into v_reset;
  end if;
  insert into public.reset_tasks(reset_id,kind,bucket,target)
    select v_reset,'storage',bucket_id,name from storage.objects
    where bucket_id in ('room-images','contract-images')
    on conflict do nothing;
  insert into public.reset_tasks(reset_id,kind,target)
    select v_reset,'auth',u.id::text from auth.users u
    where exists(select 1 from public.profiles p where p.auth_user_id = u.id and p.role <> 'superadmin')
       or exists(select 1 from public.guest_accounts g where g.auth_user_id = u.id)
    on conflict do nothing;
  return v_reset;
end;
$$;
revoke all on function public.begin_system_reset() from public, anon;
grant execute on function public.begin_system_reset() to authenticated;

-- Called by the service worker only after the Storage/Auth API operation succeeds.
-- A failed response records the error and leaves the task pending for retry.
create or replace function public.record_reset_task(p_task_id bigint,p_succeeded boolean,p_error text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare v_task public.reset_tasks%rowtype; v_phase text;
begin
  select * into v_task from public.reset_tasks where id = p_task_id for update;
  if not found then raise exception 'Reset task not found'; end if;
  select phase into v_phase from public.reset_runs where id = v_task.reset_id;
  if v_task.done then return; end if;
  if v_phase <> v_task.kind then raise exception 'Wrong reset phase'; end if;
  if p_succeeded is null then raise exception 'Task result required'; end if;
  update public.reset_tasks set done=p_succeeded,attempts=attempts+1,
    last_error=case when p_succeeded then null else left(coalesce(p_error,'Operation failed'),1000) end,
    updated_at=now() where id=p_task_id;
end;
$$;
revoke all on function public.record_reset_task(bigint,boolean,text) from public, anon, authenticated;
grant execute on function public.record_reset_task(bigint,boolean,text) to service_role;

create or replace function public.finalize_reset_database(p_reset_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_phase text;
begin
  perform pg_catalog.pg_advisory_xact_lock(917432::bigint);
  select phase into v_phase from public.reset_runs where id=p_reset_id for update;
  if not found then raise exception 'Reset not found'; end if;
  if v_phase in ('auth','complete') then return; end if;
  if exists(select 1 from public.reset_tasks where reset_id=p_reset_id and kind='storage' and not done) then
    raise exception 'Storage cleanup is incomplete';
  end if;
  if exists(select 1 from storage.objects where bucket_id in ('room-images','contract-images')) then
    raise exception 'Storage objects still exist';
  end if;
  perform set_config('rentahanan.reset_id',p_reset_id::text,true);
  delete from public.notifications;
  delete from public.reviews;
  delete from public.reports;
  delete from public.payments;
  delete from public.messages;
  delete from public.guest_messages;
  delete from public.viewing_requests;
  delete from public.guest_viewing_requests;
  delete from public.contracts;
  delete from public.rooms;
  delete from public.announcements;
  delete from public.viewing_blackouts;
  delete from public.landlord_apartments;
  delete from public.landlord_provisioning_jobs;
  update public.profiles set guest_id=null where guest_id is not null;
  delete from public.guest_accounts;
  delete from public.profiles where role <> 'superadmin';
  update public.reset_runs set phase='auth' where id=p_reset_id;
end;
$$;
revoke all on function public.finalize_reset_database(uuid) from public, anon, authenticated;
grant execute on function public.finalize_reset_database(uuid) to service_role;

create or replace function public.complete_system_reset(p_reset_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform pg_catalog.pg_advisory_xact_lock(917432::bigint);
  perform 1 from public.reset_runs where id=p_reset_id and phase in ('auth','complete') for update;
  if not found then raise exception 'Database reset is incomplete'; end if;
  if exists(select 1 from public.reset_tasks where reset_id=p_reset_id and not done) then
    raise exception 'External cleanup is incomplete';
  end if;
  if exists(select 1 from auth.users u join public.reset_tasks t on t.target=u.id::text
    where t.reset_id=p_reset_id and t.kind='auth') then
    raise exception 'Auth accounts still exist';
  end if;
  update public.reset_runs set phase='complete',completed_at=coalesce(completed_at,now()) where id=p_reset_id;
end;
$$;
revoke all on function public.complete_system_reset(uuid) from public, anon, authenticated;
grant execute on function public.complete_system_reset(uuid) to service_role;

commit;
