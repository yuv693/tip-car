create schema if not exists private;

create table if not exists public.driver_payout_methods (
  driver_id uuid primary key references public.profiles(id) on delete cascade,
  method text not null default 'upi' check (method = 'upi'),
  upi_id text not null check (length(btrim(upi_id)) between 3 and 120),
  account_holder_name text,
  updated_at timestamptz not null default now()
);

create table if not exists public.driver_payout_requests (
  id uuid primary key default gen_random_uuid(),
  driver_id uuid not null references public.profiles(id) on delete restrict,
  amount numeric(12,2) not null check (amount > 0),
  payout_method text not null check (payout_method = 'upi'),
  payout_destination text not null,
  status text not null default 'pending' check (status in ('pending','paid','rejected')),
  requested_at timestamptz not null default now(),
  processed_at timestamptz,
  payment_reference text,
  rejection_reason text,
  processed_by uuid references public.profiles(id)
);

create table if not exists public.driver_earning_ledger (
  id uuid primary key default gen_random_uuid(),
  driver_id uuid not null references public.profiles(id) on delete restrict,
  booking_id uuid not null unique references public.bookings(id) on delete restrict,
  gross_amount numeric(12,2) not null check (gross_amount > 0),
  currency text not null default 'INR' check (currency = 'INR'),
  status text not null default 'available' check (status in ('available','requested','paid','reversed')),
  payout_request_id uuid references public.driver_payout_requests(id) on delete restrict,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists driver_payout_requests_status_idx
  on public.driver_payout_requests(status, requested_at desc);
create index if not exists driver_earning_ledger_driver_status_idx
  on public.driver_earning_ledger(driver_id, status, created_at desc);

alter table public.driver_payout_methods enable row level security;
alter table public.driver_payout_requests enable row level security;
alter table public.driver_earning_ledger enable row level security;

revoke all on public.driver_payout_methods, public.driver_payout_requests, public.driver_earning_ledger from anon, authenticated;
grant select, insert, update on public.driver_payout_methods to authenticated;
grant select on public.driver_payout_requests, public.driver_earning_ledger to authenticated;

drop policy if exists "drivers manage own payout method" on public.driver_payout_methods;
create policy "drivers manage own payout method"
on public.driver_payout_methods for all to authenticated
using (driver_id = (select auth.uid()) and exists (
  select 1 from public.profiles p where p.id = (select auth.uid()) and p.role = 'driver'::public.app_role
))
with check (driver_id = (select auth.uid()) and exists (
  select 1 from public.profiles p where p.id = (select auth.uid()) and p.role = 'driver'::public.app_role
));

drop policy if exists "admins read payout methods" on public.driver_payout_methods;
create policy "admins read payout methods"
on public.driver_payout_methods for select to authenticated
using ((select private.is_tipcar_admin()));

drop policy if exists "drivers read own payout requests" on public.driver_payout_requests;
create policy "drivers read own payout requests"
on public.driver_payout_requests for select to authenticated
using (driver_id = (select auth.uid()));

drop policy if exists "admins read payout requests" on public.driver_payout_requests;
create policy "admins read payout requests"
on public.driver_payout_requests for select to authenticated
using ((select private.is_tipcar_admin()));

drop policy if exists "drivers read own earning ledger" on public.driver_earning_ledger;
create policy "drivers read own earning ledger"
on public.driver_earning_ledger for select to authenticated
using (driver_id = (select auth.uid()));

drop policy if exists "admins read earning ledger" on public.driver_earning_ledger;
create policy "admins read earning ledger"
on public.driver_earning_ledger for select to authenticated
using ((select private.is_tipcar_admin()));

create or replace function private.sync_driver_earning_ledger()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_driver_id uuid;
begin
  if new.status = 'completed'
     and new.payment_status = 'paid'
     and nullif(btrim(new.gateway_payment_id), '') is not null then
    select r.driver_id into v_driver_id
    from public.rides r
    where r.id = new.ride_id;

    if v_driver_id is not null and new.total_amount > 0 then
      insert into public.driver_earning_ledger(driver_id, booking_id, gross_amount, status)
      values (v_driver_id, new.id, new.total_amount, 'available')
      on conflict (booking_id) do update
      set gross_amount = excluded.gross_amount,
          status = case
            when public.driver_earning_ledger.status in ('requested','paid') then public.driver_earning_ledger.status
            else 'available'
          end,
          updated_at = now();
    end if;
  elsif new.status = 'cancelled' or new.payment_status = 'refunded' then
    update public.driver_earning_ledger
    set status = 'reversed', updated_at = now()
    where booking_id = new.id and status = 'available';
  end if;
  return new;
end;
$$;

revoke all on function private.sync_driver_earning_ledger() from public, anon, authenticated;

drop trigger if exists bookings_driver_earning_ledger_sync on public.bookings;
create trigger bookings_driver_earning_ledger_sync
after insert or update of status, payment_status, gateway_payment_id
on public.bookings
for each row execute function private.sync_driver_earning_ledger();

create or replace function private.request_driver_payout()
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_driver_id uuid := auth.uid();
  v_upi text;
  v_amount numeric(12,2);
  v_request_id uuid;
begin
  if v_driver_id is null then raise exception 'Sign in required'; end if;
  if not exists (
    select 1 from public.profiles p
    where p.id = v_driver_id and p.role = 'driver'::public.app_role
  ) then raise exception 'Only registered drivers can request payout'; end if;

  select m.upi_id into v_upi
  from public.driver_payout_methods m
  where m.driver_id = v_driver_id;

  if nullif(btrim(v_upi), '') is null then
    raise exception 'Save your UPI ID before requesting payout';
  end if;

  perform 1 from public.driver_earning_ledger l
  where l.driver_id = v_driver_id and l.status = 'available'
  for update;

  select coalesce(sum(l.gross_amount), 0)::numeric(12,2)
  into v_amount
  from public.driver_earning_ledger l
  where l.driver_id = v_driver_id and l.status = 'available';

  if v_amount <= 0 then
    raise exception 'No Tip Car-collected online earnings are currently available for payout';
  end if;

  insert into public.driver_payout_requests(driver_id, amount, payout_method, payout_destination)
  values (v_driver_id, v_amount, 'upi', v_upi)
  returning id into v_request_id;

  update public.driver_earning_ledger
  set status = 'requested', payout_request_id = v_request_id, updated_at = now()
  where driver_id = v_driver_id and status = 'available';

  return v_request_id;
end;
$$;

revoke all on function private.request_driver_payout() from public, anon;
grant execute on function private.request_driver_payout() to authenticated;

create or replace function public.request_driver_payout()
returns uuid
language sql
security invoker
set search_path = ''
as $$
  select private.request_driver_payout();
$$;
revoke all on function public.request_driver_payout() from public, anon;
grant execute on function public.request_driver_payout() to authenticated;

create or replace function private.admin_process_driver_payout(
  p_request_id uuid,
  p_action text,
  p_payment_reference text default null,
  p_rejection_reason text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_request public.driver_payout_requests%rowtype;
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  if not exists (
    select 1 from public.profiles p
    where p.id = auth.uid() and p.role = 'admin'::public.app_role
  ) then raise exception 'Only Tip Car admins can process payouts'; end if;

  if p_action not in ('paid','rejected') then raise exception 'Invalid payout action'; end if;
  if p_action = 'paid' and nullif(btrim(p_payment_reference), '') is null then
    raise exception 'UPI transaction reference is required to mark payout paid';
  end if;
  if p_action = 'rejected' and nullif(btrim(p_rejection_reason), '') is null then
    raise exception 'A reason is required to reject a payout';
  end if;

  select * into v_request
  from public.driver_payout_requests
  where id = p_request_id
  for update;

  if not found then raise exception 'Payout request not found'; end if;
  if v_request.status <> 'pending' then raise exception 'This payout request has already been processed'; end if;

  update public.driver_payout_requests
  set status = p_action,
      payment_reference = case when p_action = 'paid' then btrim(p_payment_reference) else null end,
      rejection_reason = case when p_action = 'rejected' then btrim(p_rejection_reason) else null end,
      processed_by = auth.uid(),
      processed_at = now()
  where id = p_request_id;

  if p_action = 'paid' then
    update public.driver_earning_ledger
    set status = 'paid', updated_at = now()
    where payout_request_id = p_request_id and status = 'requested';
  else
    update public.driver_earning_ledger
    set status = 'available', payout_request_id = null, updated_at = now()
    where payout_request_id = p_request_id and status = 'requested';
  end if;
end;
$$;
revoke all on function private.admin_process_driver_payout(uuid,text,text,text) from public, anon;
grant execute on function private.admin_process_driver_payout(uuid,text,text,text) to authenticated;

create or replace function public.admin_process_driver_payout(
  p_request_id uuid,
  p_action text,
  p_payment_reference text default null,
  p_rejection_reason text default null
)
returns void
language sql
security invoker
set search_path = ''
as $$
  select private.admin_process_driver_payout(p_request_id, p_action, p_payment_reference, p_rejection_reason);
$$;
revoke all on function public.admin_process_driver_payout(uuid,text,text,text) from public, anon;
grant execute on function public.admin_process_driver_payout(uuid,text,text,text) to authenticated;
