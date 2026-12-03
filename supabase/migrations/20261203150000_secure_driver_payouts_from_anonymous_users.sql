-- Restrict Tip Car payout data and privileged payout RPCs to permanent accounts.
-- Supabase anonymous sign-ins also use the authenticated database role.
create policy "permanent users only payout methods"
on public.driver_payout_methods
as restrictive
for all
to authenticated
using (coalesce((select (auth.jwt()->>'is_anonymous')::boolean), false) is false)
with check (coalesce((select (auth.jwt()->>'is_anonymous')::boolean), false) is false);

create policy "permanent users only payout requests"
on public.driver_payout_requests
as restrictive
for all
to authenticated
using (coalesce((select (auth.jwt()->>'is_anonymous')::boolean), false) is false)
with check (coalesce((select (auth.jwt()->>'is_anonymous')::boolean), false) is false);

create policy "permanent users only earning ledger"
on public.driver_earning_ledger
as restrictive
for all
to authenticated
using (coalesce((select (auth.jwt()->>'is_anonymous')::boolean), false) is false)
with check (coalesce((select (auth.jwt()->>'is_anonymous')::boolean), false) is false);

create or replace function private.request_driver_payout()
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_driver_id uuid := auth.uid();
  v_upi text;
  v_amount numeric(12,2);
  v_request_id uuid;
begin
  if v_driver_id is null then raise exception 'Sign in required'; end if;
  if coalesce((auth.jwt()->>'is_anonymous')::boolean, false) then
    raise exception 'Permanent driver account required for payouts';
  end if;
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
$function$;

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
as $function$
declare
  v_request public.driver_payout_requests%rowtype;
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  if coalesce((auth.jwt()->>'is_anonymous')::boolean, false) then
    raise exception 'Permanent admin account required';
  end if;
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
$function$;