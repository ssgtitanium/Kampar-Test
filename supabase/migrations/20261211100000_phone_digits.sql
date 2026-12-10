-- Staff search a phone number however it was typed ("012-345 6789", "+60123456789"): compare digits only.
alter table public.bookings
  add column phone_digits text generated always as (regexp_replace(phone, '[^0-9]', '', 'g')) stored;
create index bookings_phone_digits_idx on public.bookings (phone_digits);
