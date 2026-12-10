-- A front-desk payment can never take a booking past its total (stops a double click recording it twice).
create or replace function private.admin_record_payment(p_booking_id uuid, p_amount_sen integer, p_note text)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  b public.bookings;
begin
  if not private.is_admin() then
    raise exception 'Only staff can record payments.';
  end if;
  select * into b from public.bookings where id = p_booking_id for update;
  if not found then
    raise exception 'Booking not found.';
  end if;
  if b.payment_method <> 'pay_at_hotel' then
    raise exception 'This booking was paid online, so its payment is recorded automatically.';
  end if;
  if p_amount_sen is null or p_amount_sen <= 0 then
    raise exception 'Enter the amount received.';
  end if;
  if coalesce(b.paid_sen, 0) + p_amount_sen > b.total_sen then
    raise exception 'That is more than the RM % still due.',
      to_char((b.total_sen - coalesce(b.paid_sen, 0)) / 100.0, 'FM999,999,990.00');
  end if;
  if char_length(coalesce(p_note, '')) > 500 then
    raise exception 'Please keep the payment note under 500 characters.';
  end if;
  update public.bookings set paid_sen = coalesce(paid_sen, 0) + p_amount_sen, paid_at = now() where id = b.id;
  insert into public.booking_events (booking_id, kind, note)
  values (b.id, 'payment', 'Received RM ' || to_char(p_amount_sen / 100.0, 'FM999,999,990.00') || ' at the hotel'
                           || coalesce(': ' || nullif(btrim(p_note), ''), ''));
end;
$$;
