-- Run after `supabase db reset` with:
-- supabase db query --local --file supabase/tests/workflows.sql
-- These assertions do not mutate application data.
do $$
declare v_due numeric; v_advance numeric; v_deposit numeric; v_dates date[];
begin
  select coalesce(sum(amount) filter(where payment_type='Monthly Rent'),0),
    coalesce(sum(amount) filter(where payment_type='Downpayment'),0),
    coalesce(sum(amount) filter(where payment_type='Security Deposit'),0),
    array_agg(due_date order by due_date) filter(where payment_type='Monthly Rent')
  into v_due,v_advance,v_deposit,v_dates
  from public.rent_schedule(1000,3,1500,200,'2027-01-31');
  if v_due<>1500 or v_advance<>1500 or v_deposit<>200
    or v_dates<>array[date '2027-02-28',date '2027-03-31'] then
    raise exception 'Rent schedule double-counted the advance or miscalculated month ends';
  end if;
  if (select coalesce(sum(amount),0) from public.rent_schedule(1000,1,1000,0,'2027-01-01'))<>1000 then
    raise exception 'Full-month downpayment must not create a second rent due';
  end if;
  if has_table_privilege('authenticated','public.contracts','INSERT')
    or has_table_privilege('authenticated','public.contracts','UPDATE')
    or has_table_privilege('authenticated','public.contracts','DELETE')
    or has_table_privilege('authenticated','public.guest_viewing_requests','INSERT') then
    raise exception 'Direct mutation bypasses a guarded workflow';
  end if;
  if has_function_privilege('anon','public.accept_guest_as_tenant(bigint,numeric,integer,numeric,numeric,date,text)','EXECUTE')
    or has_function_privilege('anon','public.submit_guest_viewing(bigint,date,time without time zone)','EXECUTE')
    or has_function_privilege('authenticated','public.bootstrap_superadmin(uuid)','EXECUTE') then
    raise exception 'Privileged function is callable by the wrong role';
  end if;
end;
$$;
