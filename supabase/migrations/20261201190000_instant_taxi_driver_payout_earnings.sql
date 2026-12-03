alter table public.ride_requests
  add column if not exists payment_status public.payment_status not null default 'unpaid',
  add column if not exists gateway_payment_id text,
  add column if not exists payment_method text;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'ride_requests_payment_method_check'
      and conrelid = 'public.ride_requests'::regclass
  ) then
    alter table public.ride_requests
      add constraint ride_requests_payment_method_check
      check (payment_method is null or payment_method in ('cash','upi'));
  end if;
end $$;

alter table public.driver_earning_ledger
  alter column booking_id drop not null,
  add column if not exists ride_request_id uuid references public.ride_requests(id) on delete restrict;

create unique index if not exists driver_earning_ledger_ride_request_uidx
  on public.driver_earning_ledger(ride_request_id)
  where ride_request_id is not null;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'driver_earning_ledger_one_ride_source'
      and conrelid = 'public.driver_earning_ledger'::regclass
  ) then
    alter table public.driver_earning_ledger
      add constraint driver_earning_ledger_one_ride_source
      check ((booking_id is not null and ride_request_id is null)
          or (booking_id is null and ride_request_id is not null));
  end if;
end $$;

create or replace function private.sync_instant_taxi_earning_ledger()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_fare numeric(12,2);
begin
  if new.status = 'completed'
     and new.payment_status = 'paid'
     and nullif(btrim(new.gateway_payment_id), '') is not null
     and new.driver_id is not null then
    select o.fare into v_fare
    from public.ride_request_offers o
    where o.request_id = new.id and o.status = 'selected'
    order by o.updated_at desc
    limit 1;

    v_fare := coalesce(v_fare, new.estimated_fare);

    if v_fare is not null and v_fare > 0 then
      insert into public.driver_earning_ledger(driver_id, booking_id, ride_request_id, gross_amount, status)
      values (new.driver_id, null, new.id, v_fare, 'available')
      on conflict (ride_request_id) where ride_request_id is not null
      do update set gross_amount = excluded.gross_amount,
        status = case
          when public.driver_earning_ledger.status in ('requested','paid') then public.driver_earning_ledger.status
          else 'available'
        end,
        updated_at = now();
    end if;
  elsif new.status = 'cancelled' or new.payment_status = 'refunded' then
    update public.driver_earning_ledger
    set status = 'reversed', updated_at = now()
    where ride_request_id = new.id and status = 'available';
  end if;
  return new;
end;
$$;

revoke all on function private.sync_instant_taxi_earning_ledger() from public, anon, authenticated;

drop trigger if exists ride_requests_driver_earning_ledger_sync on public.ride_requests;
create trigger ride_requests_driver_earning_ledger_sync
after insert or update of status, payment_status, gateway_payment_id
on public.ride_requests
for each row execute function private.sync_instant_taxi_earning_ledger();
