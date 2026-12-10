-- Grand Kampar Hotel booking database (Supabase project Kampar-Test). Plan: BOOKING_WORKFLOW.md.
-- Money is stored in sen (RM 1.00 = 100) as whole numbers, so totals never drift.
-- The website server (service_role key) creates bookings and confirms Stripe payments through the functions below.
-- Visitors can read only room types, peak dates, settings, availability, and their own booking status (with its token).
-- Admins (rows in admin_users) manage everything from the admin panel.

create schema if not exists private;
revoke all on schema private from public;
grant usage on schema private to anon, authenticated, service_role;

-- ---------------------------------------------------------------- Tables

create table public.hotel_settings (
  id boolean primary key default true check (id), -- exactly one row
  hotel_name text not null default 'Grand Kampar Hotel',
  email text,
  phone text,
  whatsapp text,
  time_zone text not null default 'Asia/Kuala_Lumpur',
  check_in_time time not null default '15:00',
  check_out_time time not null default '12:00',
  same_day_cutoff time not null default '22:00',
  service_tax_rate numeric(5,4) not null default 0.06 check (service_tax_rate between 0 and 0.5),
  cpt_sen integer not null default 300 check (cpt_sen >= 0),                  -- Perak CPT, per room per night
  tourism_tax_sen integer not null default 1000 check (tourism_tax_sen >= 0), -- non-Malaysians, per room per night
  extra_bed_sen integer not null default 8000 check (extra_bed_sen >= 0),     -- per night
  breakfast_sen integer not null default 5000 check (breakfast_sen >= 0),     -- per person per morning
  hold_minutes integer not null default 30 check (hold_minutes between 30 and 120), -- Stripe Checkout lasts at least 30 minutes
  max_nights integer not null default 30 check (max_nights between 1 and 365),
  max_rooms integer not null default 5 check (max_rooms between 1 and 50),
  max_days_ahead integer not null default 365 check (max_days_ahead between 1 and 730),
  holds_per_guest_per_day integer not null default 5 check (holds_per_guest_per_day between 1 and 50),
  holds_per_hour integer not null default 30 check (holds_per_hour between 1 and 1000),
  policy_version text not null default '2026-12-10',
  updated_at timestamptz not null default now()
);

create table public.room_types (
  code text primary key check (code ~ '^[A-Z]{2,4}$'),
  name text not null,
  size_m2 integer check (size_m2 > 0),
  beds text not null,
  standard_guests integer not null check (standard_guests between 1 and 10), -- one more guest fits with the extra bed
  room_count integer not null check (room_count >= 0),
  room_only_sen integer not null check (room_only_sen > 0),
  package_sen integer not null check (package_sen > 0), -- Breakfast Package: breakfast for the standard guests, free cancellation until 14 days out
  cpt_applies boolean not null default true,
  sort_order integer not null default 0,
  is_active boolean not null default true
);

-- Nights from start_date to end_date (both included). Friday and Saturday nights are peak without a row here.
create table public.peak_dates (
  id uuid primary key default gen_random_uuid(),
  label text not null check (char_length(label) between 1 and 100),
  start_date date not null,
  end_date date not null,
  created_at timestamptz not null default now(),
  constraint peak_dates_valid check (end_date >= start_date)
);

-- Rooms taken off sale, for example when the OTAs fill the hotel or for maintenance. Nights both included.
create table public.room_closures (
  id uuid primary key default gen_random_uuid(),
  room_type_code text not null references public.room_types(code) on update cascade on delete cascade,
  start_date date not null,
  end_date date not null,
  rooms_closed integer not null check (rooms_closed > 0),
  reason text check (char_length(reason) <= 200),
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  constraint room_closures_valid check (end_date >= start_date)
);

create table public.bookings (
  id uuid primary key default gen_random_uuid(),
  reference text not null unique,
  access_token uuid not null default gen_random_uuid(), -- goes in the guest's confirmation link
  status text not null default 'pending_payment'
    check (status in ('pending_payment', 'confirmed', 'expired', 'cancelled', 'checked_in', 'checked_out', 'no_show')),
  check_in date not null,
  check_out date not null,
  nights integer generated always as (check_out - check_in) stored,
  is_peak boolean not null,
  title text check (title in ('Mr', 'Ms', 'Mrs', 'Dr')),
  full_name text not null,
  email text not null,
  phone text not null,
  country text not null,
  is_malaysian boolean not null,
  arrival_time text not null,
  special_requests text,
  marketing_opt_in boolean not null default false,
  terms_accepted_at timestamptz not null,
  privacy_accepted_at timestamptz not null,
  policy_version text not null,
  room_sen integer not null check (room_sen >= 0),
  extras_sen integer not null check (extras_sen >= 0),
  service_tax_sen integer not null check (service_tax_sen >= 0),
  cpt_sen integer not null check (cpt_sen >= 0),
  tourism_tax_sen integer not null check (tourism_tax_sen >= 0),
  total_sen integer not null check (total_sen > 0),
  hold_expires_at timestamptz,
  stripe_checkout_session_id text unique,
  stripe_payment_intent_id text,
  paid_sen integer check (paid_sen >= 0),
  paid_at timestamptz,
  refund_sen integer check (refund_sen >= 0 and refund_sen <= coalesce(paid_sen, 0)),
  cancelled_at timestamptz,
  internal_notes text check (char_length(internal_notes) <= 2000),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint bookings_valid_dates check (check_out > check_in),
  constraint bookings_valid_lengths check (
    char_length(full_name) between 2 and 100 and char_length(email) <= 254 and char_length(phone) <= 40
    and char_length(country) <= 60 and char_length(arrival_time) <= 20 and char_length(coalesce(special_requests, '')) <= 500)
);

create table public.booking_rooms (
  id uuid primary key default gen_random_uuid(),
  booking_id uuid not null references public.bookings(id) on delete cascade,
  room_type_code text not null references public.room_types(code) on update cascade on delete restrict,
  rate_plan text not null check (rate_plan in ('room_only', 'package')),
  guest_name text check (char_length(guest_name) <= 100),
  adults integer not null check (adults between 1 and 10),
  children_ages integer[] not null default '{}',
  extra_bed boolean not null default false,
  breakfast_guests integer not null default 0 check (breakfast_guests >= 0), -- paid breakfasts per morning
  non_smoking boolean not null default false,
  room_sen integer not null check (room_sen >= 0),
  extras_sen integer not null check (extras_sen >= 0)
);

create table public.booking_events (
  id bigint generated always as identity primary key,
  booking_id uuid not null references public.bookings(id) on delete cascade,
  kind text not null check (char_length(kind) <= 50),
  note text check (char_length(note) <= 2000),
  actor uuid default auth.uid(),
  created_at timestamptz not null default now()
);

create table public.admin_users (
  user_id uuid primary key references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);

create index booking_rooms_booking_idx on public.booking_rooms (booking_id);
create index booking_rooms_room_type_idx on public.booking_rooms (room_type_code);
create index bookings_dates_idx on public.bookings (check_in, check_out);
create index bookings_status_idx on public.bookings (status);
create index bookings_email_idx on public.bookings (email);
create index room_closures_room_type_idx on public.room_closures (room_type_code);
create index booking_events_booking_idx on public.booking_events (booking_id);

-- ---------------------------------------------------------------- Seed data

insert into public.hotel_settings (email, phone, whatsapp)
values ('inquiry@grandkamparhotel.com.my', '+605 466 2111', '+60 19-997 6998'); -- WhatsApp is a placeholder

-- room_count values are placeholders that add up to 155. Replace them with the real numbers.
insert into public.room_types (code, name, size_m2, beds, standard_guests, room_count, room_only_sen, package_sen, sort_order) values
  ('SDT', 'Standard Deluxe Twin',  33, '2 single beds',              2, 40, 18800, 26800, 1),
  ('SDK', 'Standard Deluxe King',  33, '1 king bed',                 3, 30, 19800, 31800, 2),
  ('EDT', 'Executive Deluxe Twin', 33, '2 single beds',              2, 25, 21800, 29800, 3),
  ('EDK', 'Executive Deluxe King', 33, '1 king bed',                 3, 25, 22800, 34800, 4),
  ('TD',  'Triple Deluxe',         33, '1 king bed + 1 single bed',  3, 15, 24800, 36800, 5),
  ('FS',  'Family Suite',          55, '1 king bed + 2 single beds', 4, 10, 31800, 47800, 6),
  ('ES',  'Executive Suite',       55, '1 king bed',                 2, 10, 39800, 47800, 7);

-- Proposed 2027 peak dates (BOOKING_WORKFLOW.md section 6). Festival dates are estimates: check the gazette.
insert into public.peak_dates (label, start_date, end_date) values
  ('New Year',                                '2026-12-31', '2027-01-02'),
  ('Chinese New Year',                        '2027-02-04', '2027-02-10'),
  ('Hari Raya Aidilfitri and school break',   '2027-03-06', '2027-03-14'),
  ('Mid-year school break',                   '2027-05-15', '2027-06-06'),
  ('Merdeka and school break',                '2027-08-28', '2027-09-05'),
  ('Malaysia Day',                            '2027-09-16', '2027-09-16'),
  ('Deepavali',                               '2027-10-27', '2027-10-29'),
  ('Sultan of Perak''s Birthday',             '2027-11-05', '2027-11-06'),
  ('Year-end school holidays and Christmas',  '2027-12-04', '2027-12-31');

-- ---------------------------------------------------------------- Helpers

create function private.is_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.admin_users u where u.user_id = auth.uid());
$$;

-- The hotel time zone must be a real time zone name, such as Asia/Kuala_Lumpur.
create function private.check_settings()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.time_zone := btrim(new.time_zone);
  if new.time_zone ~ '^(posix/|right/|Factory$)' or not exists (
    select 1 from pg_catalog.pg_timezone_names z where z.name = new.time_zone
  ) then
    raise exception 'Please choose a valid time zone, such as Asia/Kuala_Lumpur.';
  end if;
  new.updated_at := now();
  return new;
end;
$$;

create trigger check_settings
before insert or update on public.hotel_settings
for each row execute function private.check_settings();

-- Rooms of one type still free on every night from p_from to the night before p_to.
-- Counts confirmed and in-house bookings, payment holds that have not run out, and closures.
create function private.rooms_left(p_code text, p_from date, p_to date, p_exclude uuid)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(min(rt.room_count - used.n - closed.n), 0)::integer
  from public.room_types rt
  cross join generate_series(p_from, p_to - 1, interval '1 day') night(d)
  cross join lateral (
    select count(*) as n
    from public.booking_rooms br
    join public.bookings b on b.id = br.booking_id
    where br.room_type_code = rt.code
      and b.id is distinct from p_exclude
      and night.d::date >= b.check_in and night.d::date < b.check_out
      and (b.status in ('confirmed', 'checked_in')
        or (b.status = 'pending_payment' and b.hold_expires_at > now()))
  ) used
  cross join lateral (
    select coalesce(sum(c.rooms_closed), 0) as n
    from public.room_closures c
    where c.room_type_code = rt.code and night.d::date between c.start_date and c.end_date
  ) closed
  where rt.code = p_code;
$$;

-- A stay is peak if any night is a Friday, a Saturday or inside peak_dates.
create function private.is_peak(p_from date, p_to date)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from generate_series(p_from, p_to - 1, interval '1 day') night(d)
    where extract(isodow from night.d) in (5, 6)
       or exists (select 1 from public.peak_dates p where night.d::date between p.start_date and p.end_date)
  );
$$;

create function private.check_dates(p_check_in date, p_check_out date, s public.hotel_settings)
returns void
language plpgsql
stable
set search_path = ''
as $$
declare
  local_now timestamp := now() at time zone s.time_zone; -- the hotel's clock, never the visitor's
begin
  if p_check_in is null or p_check_out is null then
    raise exception 'Choose your check-in and check-out dates.';
  end if;
  if p_check_out <= p_check_in then
    raise exception 'Check-out must be after check-in.';
  end if;
  if p_check_in < local_now::date then
    raise exception 'Check-in cannot be in the past.';
  end if;
  if p_check_in = local_now::date and local_now::time >= s.same_day_cutoff then
    raise exception 'Online booking for tonight has closed. Please call us or choose another date.';
  end if;
  if p_check_out - p_check_in > s.max_nights then
    raise exception 'For stays longer than % nights, please contact us.', s.max_nights;
  end if;
  if p_check_in > local_now::date + s.max_days_ahead then
    raise exception 'Please choose a check-in date within the next % days.', s.max_days_ahead;
  end if;
end;
$$;

-- ---------------------------------------------------------------- Visitor functions

create function private.availability(p_check_in date, p_check_out date)
returns table (room_type text, name text, standard_guests integer, rooms_left integer,
               room_only_total_sen integer, package_total_sen integer, is_peak boolean)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  s public.hotel_settings;
begin
  select * into s from public.hotel_settings;
  perform private.check_dates(p_check_in, p_check_out, s);
  return query
    select rt.code, rt.name, rt.standard_guests,
      greatest(private.rooms_left(rt.code, p_check_in, p_check_out, null), 0),
      rt.room_only_sen * (p_check_out - p_check_in),
      rt.package_sen * (p_check_out - p_check_in),
      private.is_peak(p_check_in, p_check_out)
    from public.room_types rt
    where rt.is_active
    order by rt.sort_order;
end;
$$;

create function public.get_availability(p_check_in date, p_check_out date)
returns table (room_type text, name text, standard_guests integer, rooms_left integer,
               room_only_total_sen integer, package_total_sen integer, is_peak boolean)
language sql
stable
security invoker
set search_path = ''
as $$
  select * from private.availability(p_check_in, p_check_out);
$$;

-- What the confirmation page shows. Needs the reference and the token from the guest's link; no contact details.
create function private.booking_status(p_reference text, p_token uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'reference', b.reference,
    'status', case when b.status = 'pending_payment' and b.hold_expires_at <= now() then 'expired' else b.status end,
    'check_in', b.check_in,
    'check_out', b.check_out,
    'nights', b.nights,
    'total_sen', b.total_sen,
    'paid_sen', b.paid_sen,
    'rooms', (select jsonb_agg(jsonb_build_object('room_type', rt.name, 'rate_plan', br.rate_plan) order by rt.sort_order)
              from public.booking_rooms br join public.room_types rt on rt.code = br.room_type_code
              where br.booking_id = b.id))
  from public.bookings b
  where b.reference = p_reference and b.access_token = p_token;
$$;

create function public.get_booking_status(p_reference text, p_token uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select private.booking_status(p_reference, p_token);
$$;

-- ---------------------------------------------------------------- Server functions (service_role only)

-- Checks the request, prices it from the database, holds the rooms and returns what the server needs for Stripe.
-- p: {check_in, check_out, guest: {...}, rooms: [{room_type, rate_plan, adults, children_ages, extra_bed,
--     breakfast_guests, non_smoking, guest_name}]}
create function public.create_booking(p jsonb)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  s public.hotel_settings;
  g jsonb := coalesce(p->'guest', '{}'::jsonb);
  v_check_in date := (p->>'check_in')::date;
  v_check_out date := (p->>'check_out')::date;
  v_nights integer;
  v_title text := nullif(btrim(coalesce(g->>'title', '')), '');
  v_name text := btrim(coalesce(g->>'full_name', ''));
  v_email text := lower(btrim(coalesce(g->>'email', '')));
  v_phone text := btrim(coalesce(g->>'phone', ''));
  v_country text := btrim(coalesce(g->>'country', ''));
  v_malaysian boolean := (g->>'is_malaysian')::boolean;
  v_arrival text := btrim(coalesce(g->>'arrival_time', ''));
  v_requests text := nullif(btrim(coalesce(g->>'special_requests', '')), '');
  r jsonb;
  rt public.room_types;
  v_plan text;
  v_adults integer;
  v_ages integer[];
  v_counted integer;
  v_extra_bed boolean;
  v_breakfast integer;
  v_line_room integer;
  v_line_extras integer;
  lines jsonb := '[]'::jsonb;
  v_room_sen integer := 0;
  v_extras_sen integer := 0;
  v_cpt_rooms integer := 0;
  v_tax integer;
  v_cpt integer;
  v_tourism integer;
  v_total integer;
  v_code text;
  v_count integer;
  v_ref text;
  v_id uuid;
  v_token uuid;
  v_hold timestamptz;
  v_peak boolean;
begin
  select * into s from public.hotel_settings;
  perform private.check_dates(v_check_in, v_check_out, s);
  v_nights := v_check_out - v_check_in;

  -- Lead guest
  if v_title is not null and v_title not in ('Mr', 'Ms', 'Mrs', 'Dr') then
    raise exception 'Please choose Mr, Ms, Mrs or Dr.';
  end if;
  if char_length(v_name) not between 2 and 100 or v_name ~ '[<>]|://' then
    raise exception 'Please enter your full name as shown on your IC or passport.';
  end if;
  if char_length(v_email) > 254 or v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then
    raise exception 'Please enter a valid email address.';
  end if;
  if v_phone !~ '^[0-9+(). -]+$' or char_length(regexp_replace(v_phone, '[^0-9]', '', 'g')) not between 7 and 15 then
    raise exception 'Please enter a valid phone number.';
  end if;
  if char_length(v_country) not between 2 and 60 then
    raise exception 'Please choose your country of residence.';
  end if;
  if v_malaysian is null then
    raise exception 'Please tell us whether you are Malaysian.';
  end if;
  if char_length(v_arrival) not between 1 and 20 then
    raise exception 'Please choose your estimated arrival time.';
  end if;
  if char_length(coalesce(v_requests, '')) > 500 then
    raise exception 'Please keep special requests under 500 characters.';
  end if;
  if coalesce((g->>'accepted_terms')::boolean, false) is not true then
    raise exception 'Please agree to the booking terms and cancellation policy.';
  end if;
  if coalesce((g->>'accepted_privacy')::boolean, false) is not true then
    raise exception 'Please agree to the Privacy Notice.';
  end if;

  -- Rooms
  if jsonb_typeof(p->'rooms') is distinct from 'array' or jsonb_array_length(p->'rooms') = 0 then
    raise exception 'Choose at least one room.';
  end if;
  if jsonb_array_length(p->'rooms') > s.max_rooms then
    raise exception 'For more than % rooms, please contact us for a group booking.', s.max_rooms;
  end if;

  for r in select value from jsonb_array_elements(p->'rooms') loop
    select * into rt from public.room_types where code = r->>'room_type' and is_active;
    if not found then
      raise exception 'This room type is not available.';
    end if;
    v_plan := coalesce(r->>'rate_plan', '');
    if v_plan not in ('room_only', 'package') then
      raise exception 'Choose Room Only or Breakfast Package.';
    end if;
    v_adults := coalesce((r->>'adults')::integer, 0);
    v_ages := array(select x::integer from jsonb_array_elements_text(coalesce(r->'children_ages', '[]'::jsonb)) x);
    if v_adults not between 1 and 10 then
      raise exception 'Each room needs at least one adult.';
    end if;
    if cardinality(v_ages) > 4 or exists (select 1 from unnest(v_ages) a where a not between 0 and 17) then
      raise exception 'Please check the children''s ages (0 to 17, up to 4 children per room).';
    end if;
    -- Children under 10 stay free and do not count toward the room's guests.
    v_counted := v_adults + (select count(*) from unnest(v_ages) a where a >= 10)::integer;
    v_extra_bed := coalesce((r->>'extra_bed')::boolean, false);
    if v_counted > rt.standard_guests + 1 then
      raise exception 'The % takes up to % guests, including an extra bed.', rt.name, rt.standard_guests + 1;
    end if;
    if v_counted > rt.standard_guests and not v_extra_bed then
      raise exception 'The % sleeps %. Add an extra bed for one more guest.', rt.name, rt.standard_guests;
    end if;
    v_breakfast := coalesce((r->>'breakfast_guests')::integer, 0);
    -- The package covers the standard guests, so only the extra-bed guest can add breakfast to it.
    if v_breakfast < 0 or v_breakfast > (case when v_plan = 'package'
                                              then greatest(v_counted - rt.standard_guests, 0) else v_counted end) then
      raise exception 'Breakfast add-ons cannot be more than the guests who need breakfast.';
    end if;
    if char_length(coalesce(r->>'guest_name', '')) > 100 then
      raise exception 'Please keep the room guest name under 100 characters.';
    end if;

    v_line_room := v_nights * case when v_plan = 'package' then rt.package_sen else rt.room_only_sen end;
    v_line_extras := v_nights * (case when v_extra_bed then s.extra_bed_sen else 0 end + v_breakfast * s.breakfast_sen);
    v_room_sen := v_room_sen + v_line_room;
    v_extras_sen := v_extras_sen + v_line_extras;
    if rt.cpt_applies then
      v_cpt_rooms := v_cpt_rooms + 1;
    end if;
    lines := lines || jsonb_build_object(
      'room_type', rt.code, 'rate_plan', v_plan, 'guest_name', nullif(btrim(coalesce(r->>'guest_name', '')), ''),
      'adults', v_adults, 'children_ages', to_jsonb(v_ages), 'extra_bed', v_extra_bed,
      'breakfast_guests', v_breakfast, 'non_smoking', coalesce((r->>'non_smoking')::boolean, false),
      'room_sen', v_line_room, 'extras_sen', v_line_extras);
  end loop;

  v_tax := round((v_room_sen + v_extras_sen) * s.service_tax_rate);
  v_cpt := s.cpt_sen * v_cpt_rooms * v_nights;
  v_tourism := case when v_malaysian then 0 else s.tourism_tax_sen * jsonb_array_length(lines) * v_nights end;
  v_total := v_room_sen + v_extras_sen + v_tax + v_cpt + v_tourism;
  v_peak := private.is_peak(v_check_in, v_check_out);

  -- One booking at a time, so two guests can never take the same last room.
  perform pg_advisory_xact_lock(hashtext('public.bookings'));

  if (select count(*) from public.bookings b
      where b.status = 'pending_payment' and b.created_at > now() - interval '1 day'
        and (b.email = v_email
          or regexp_replace(b.phone, '[^0-9]', '', 'g') = regexp_replace(v_phone, '[^0-9]', '', 'g'))
     ) >= s.holds_per_guest_per_day then
    raise exception 'You already have bookings waiting for payment. Please finish one or contact us.';
  end if;
  if (select count(*) from public.bookings b
      where b.status = 'pending_payment' and b.created_at > now() - interval '1 hour'
     ) >= s.holds_per_hour then
    raise exception 'We are receiving many bookings right now. Please try again in a few minutes.';
  end if;

  for v_code, v_count in
    select l->>'room_type', count(*)::integer from jsonb_array_elements(lines) l group by 1
  loop
    if private.rooms_left(v_code, v_check_in, v_check_out, null) < v_count then
      raise exception 'Sorry, there are not enough % rooms left for these dates.',
        (select name from public.room_types where code = v_code)
        using errcode = '23P01';
    end if;
  end loop;

  loop
    v_ref := 'GKH-' || to_char(now() at time zone s.time_zone, 'YYMMDD') || '-'
             || upper(substr(md5(gen_random_uuid()::text), 1, 4));
    exit when not exists (select 1 from public.bookings where reference = v_ref);
  end loop;
  v_hold := now() + make_interval(mins => s.hold_minutes);

  insert into public.bookings (
    reference, check_in, check_out, is_peak, title, full_name, email, phone, country, is_malaysian,
    arrival_time, special_requests, marketing_opt_in, terms_accepted_at, privacy_accepted_at, policy_version,
    room_sen, extras_sen, service_tax_sen, cpt_sen, tourism_tax_sen, total_sen, hold_expires_at)
  values (
    v_ref, v_check_in, v_check_out, v_peak, v_title, v_name, v_email, v_phone, v_country, v_malaysian,
    v_arrival, v_requests, coalesce((g->>'marketing_opt_in')::boolean, false), now(), now(), s.policy_version,
    v_room_sen, v_extras_sen, v_tax, v_cpt, v_tourism, v_total, v_hold)
  returning id, access_token into v_id, v_token;

  insert into public.booking_rooms (booking_id, room_type_code, rate_plan, guest_name, adults, children_ages,
                                    extra_bed, breakfast_guests, non_smoking, room_sen, extras_sen)
  select v_id, l->>'room_type', l->>'rate_plan', l->>'guest_name', (l->>'adults')::integer,
         array(select x::integer from jsonb_array_elements_text(l->'children_ages') x),
         (l->>'extra_bed')::boolean, (l->>'breakfast_guests')::integer, (l->>'non_smoking')::boolean,
         (l->>'room_sen')::integer, (l->>'extras_sen')::integer
  from jsonb_array_elements(lines) l;

  insert into public.booking_events (booking_id, kind) values (v_id, 'created');

  return jsonb_build_object(
    'booking_id', v_id, 'reference', v_ref, 'access_token', v_token, 'hold_expires_at', v_hold,
    'nights', v_nights, 'is_peak', v_peak, 'room_sen', v_room_sen, 'extras_sen', v_extras_sen,
    'service_tax_sen', v_tax, 'cpt_sen', v_cpt, 'tourism_tax_sen', v_tourism, 'total_sen', v_total);
end;
$$;

-- Called from the checkout.session.completed webhook. Safe to call again for the same payment.
-- Returns 'confirmed', 'already_confirmed', or 'refund_needed' (paid, but the hold ran out and the rooms are gone,
-- or the booking was cancelled first): the server must then refund the payment in Stripe.
create function public.confirm_payment(p_reference text, p_session_id text, p_payment_intent text, p_amount_sen integer)
returns text
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  b public.bookings;
  v_code text;
  v_count integer;
begin
  perform pg_advisory_xact_lock(hashtext('public.bookings'));
  select * into b from public.bookings where reference = p_reference for update;
  if not found then
    raise exception 'Booking % was not found.', p_reference;
  end if;
  if b.stripe_checkout_session_id is not null and b.stripe_checkout_session_id <> p_session_id then
    raise exception 'This Checkout Session does not belong to booking %.', p_reference;
  end if;
  if p_amount_sen is distinct from b.total_sen then
    raise exception 'Paid amount % does not match the booking total % for %.', p_amount_sen, b.total_sen, p_reference;
  end if;
  if b.status in ('confirmed', 'checked_in', 'checked_out', 'no_show') then
    return 'already_confirmed';
  end if;

  update public.bookings
  set stripe_checkout_session_id = p_session_id, stripe_payment_intent_id = p_payment_intent,
      paid_sen = p_amount_sen, paid_at = coalesce(paid_at, now())
  where id = b.id;

  if b.status <> 'pending_payment' then
    insert into public.booking_events (booking_id, kind, note)
    values (b.id, 'refund_needed', 'Payment arrived after the booking was ' || b.status || '.');
    return 'refund_needed';
  end if;

  if b.hold_expires_at <= now() then
    for v_code, v_count in
      select room_type_code, count(*)::integer from public.booking_rooms where booking_id = b.id group by 1
    loop
      if private.rooms_left(v_code, b.check_in, b.check_out, b.id) < v_count then
        update public.bookings set status = 'expired' where id = b.id;
        insert into public.booking_events (booking_id, kind, note)
        values (b.id, 'refund_needed', 'Payment arrived after the hold ran out and the rooms were taken.');
        return 'refund_needed';
      end if;
    end loop;
  end if;

  update public.bookings set status = 'confirmed', hold_expires_at = null where id = b.id;
  return 'confirmed';
end;
$$;

-- ---------------------------------------------------------------- Admin functions

-- What a cancellation costs on a given day (default: today, hotel time), in sen. See BOOKING_WORKFLOW.md section 5.
-- Breakfast Package: free more than 14 days out. Then 50%, and 100% within 3 days (normal) or 7 days (peak).
create function public.cancellation_charge(p_booking_id uuid, p_on date default null)
returns integer
language sql
stable
security invoker
set search_path = ''
as $$
  with b as (
    select bk.*, coalesce(p_on, (now() at time zone s.time_zone)::date) as on_date
    from public.bookings bk cross join public.hotel_settings s
    where bk.id = p_booking_id
  ), lines as (
    select br.room_sen + br.extras_sen as pre_tax,
      case
        when br.rate_plan = 'package' and b.check_in - b.on_date > 14 then 0
        when b.check_in - b.on_date > case when b.is_peak then 7 else 3 end then 0.5
        else 1
      end as share
    from public.booking_rooms br join b on br.booking_id = b.id
  )
  select case
    when (select status from b) = 'no_show' then (select total_sen from b)
    else round((select total_sen from b) * sum(pre_tax * share) / nullif(sum(pre_tax), 0))::integer
  end
  from lines;
$$;

-- Staff may only move a booking forward, so a cancelled or expired booking can never take a room back.
-- The server (service_role) and the SQL editor are not limited. Every status or refund change is logged.
create function private.check_booking_update()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  is_server boolean := coalesce(current_setting('role', true), 'none') not in ('anon', 'authenticated');
begin
  if new.status is distinct from old.status then
    if not is_server and (old.status, new.status) not in (
      ('pending_payment', 'expired'), ('confirmed', 'checked_in'), ('confirmed', 'cancelled'),
      ('confirmed', 'no_show'), ('checked_in', 'checked_out')
    ) then
      raise exception 'A booking cannot go from % to %.', old.status, new.status;
    end if;
    if new.status = 'cancelled' then
      new.cancelled_at := now();
    end if;
    insert into public.booking_events (booking_id, kind, note)
    values (new.id, 'status', old.status || ' -> ' || new.status);
  end if;
  if new.refund_sen is distinct from old.refund_sen then
    insert into public.booking_events (booking_id, kind, note)
    values (new.id, 'refund_set', 'Refund set to ' || coalesce(new.refund_sen::text, 'none') || ' sen');
  end if;
  new.updated_at := now();
  return new;
end;
$$;

create trigger check_booking_update
before update on public.bookings
for each row execute function private.check_booking_update();

-- ---------------------------------------------------------------- Row Level Security

alter table public.hotel_settings enable row level security;
alter table public.room_types enable row level security;
alter table public.peak_dates enable row level security;
alter table public.room_closures enable row level security;
alter table public.bookings enable row level security;
alter table public.booking_rooms enable row level security;
alter table public.booking_events enable row level security;
alter table public.admin_users enable row level security;

create policy "Anyone can read hotel settings" on public.hotel_settings
for select to anon, authenticated using (true);
create policy "Admins can update hotel settings" on public.hotel_settings
for update to authenticated using ((select private.is_admin())) with check ((select private.is_admin()));

create policy "Anyone can read active room types" on public.room_types
for select to anon, authenticated using (is_active or (select private.is_admin()));
create policy "Admins can manage room types" on public.room_types
for all to authenticated using ((select private.is_admin())) with check ((select private.is_admin()));

create policy "Anyone can read peak dates" on public.peak_dates
for select to anon, authenticated using (true);
create policy "Admins can manage peak dates" on public.peak_dates
for all to authenticated using ((select private.is_admin())) with check ((select private.is_admin()));

create policy "Admins can manage room closures" on public.room_closures
for all to authenticated using ((select private.is_admin())) with check ((select private.is_admin()));

create policy "Admins can read bookings" on public.bookings
for select to authenticated using ((select private.is_admin()));
create policy "Admins can update bookings" on public.bookings
for update to authenticated using ((select private.is_admin())) with check ((select private.is_admin()));

create policy "Admins can read booking rooms" on public.booking_rooms
for select to authenticated using ((select private.is_admin()));

create policy "Admins can read booking events" on public.booking_events
for select to authenticated using ((select private.is_admin()));
create policy "Admins can add notes" on public.booking_events
for insert to authenticated with check ((select private.is_admin()) and kind = 'note' and actor = auth.uid());

create policy "Users can read their own admin row" on public.admin_users
for select to authenticated using (user_id = (select auth.uid()));

-- ---------------------------------------------------------------- API access
-- Row Level Security above still decides which rows each role sees.

revoke all on table public.hotel_settings, public.room_types, public.peak_dates, public.room_closures,
  public.bookings, public.booking_rooms, public.booking_events, public.admin_users
  from anon, authenticated, service_role;

grant select on table public.hotel_settings, public.room_types, public.peak_dates to anon, authenticated;
grant update on table public.hotel_settings to authenticated;
grant insert, update, delete on table public.room_types, public.peak_dates to authenticated;
grant select, insert, update, delete on table public.room_closures to authenticated;
grant select on table public.bookings, public.booking_rooms, public.booking_events, public.admin_users to authenticated;
grant update (status, refund_sen, internal_notes) on table public.bookings to authenticated; -- never prices or guest data
grant insert (booking_id, kind, note) on table public.booking_events to authenticated;
grant select, insert, update, delete on table public.hotel_settings, public.room_types, public.peak_dates,
  public.room_closures, public.bookings, public.booking_rooms, public.booking_events, public.admin_users to service_role;

revoke all on function private.is_admin(), private.check_settings(), private.rooms_left(text, date, date, uuid),
  private.is_peak(date, date), private.check_dates(date, date, public.hotel_settings),
  private.availability(date, date), private.booking_status(text, uuid), private.check_booking_update()
  from public, anon, authenticated;
revoke all on function public.get_availability(date, date), public.get_booking_status(text, uuid),
  public.create_booking(jsonb), public.confirm_payment(text, text, text, integer),
  public.cancellation_charge(uuid, date)
  from public, anon, authenticated;

grant execute on function private.is_admin() to anon, authenticated, service_role;
grant execute on function private.availability(date, date), private.booking_status(text, uuid)
  to anon, authenticated, service_role;
grant execute on function public.get_availability(date, date), public.get_booking_status(text, uuid)
  to anon, authenticated, service_role;
grant execute on function public.cancellation_charge(uuid, date) to authenticated, service_role;
grant execute on function public.create_booking(jsonb), public.confirm_payment(text, text, text, integer)
  to service_role;

-- First admin: create the user in Supabase Auth, then run with their user id:
--   insert into public.admin_users (user_id) values ('<auth user id>');
