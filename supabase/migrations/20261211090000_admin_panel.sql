-- Admin panel additions: phone and walk-in bookings paid at the hotel, recording those payments,
-- and a per-night availability grid. Plan: BOOKING_WORKFLOW.md section 8.

alter table public.bookings
  add column source text not null default 'website' check (source in ('website', 'phone', 'walk_in')),
  add column payment_method text not null default 'stripe' check (payment_method in ('stripe', 'pay_at_hotel')),
  add column created_by uuid references auth.users(id) on delete set null;

-- The website and staff share one booking routine, so prices, guest limits and room counts follow the same rules.
-- Staff bookings (p_staff): confirmed at once and paid at the hotel, no 10 pm cut-off (walk-ins arrive late),
-- check-in may be yesterday (after midnight), email optional, no request limits.
create function private.create_booking_core(p jsonb, p_staff boolean)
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
  v_source text := case when p_staff then coalesce(p->>'source', '') else 'website' end;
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
  if p_staff then
    if v_check_in is null or v_check_out is null or v_check_out <= v_check_in then
      raise exception 'Check the dates: check-out must be after check-in.';
    end if;
    if v_check_in < (now() at time zone s.time_zone)::date - 1 then
      raise exception 'Check-in cannot be more than one day in the past.';
    end if;
    if v_check_out - v_check_in > 365 then
      raise exception 'A stay can be at most 365 nights.';
    end if;
    if v_source not in ('phone', 'walk_in') then
      raise exception 'Choose whether the booking came by phone or walk-in.';
    end if;
  else
    perform private.check_dates(v_check_in, v_check_out, s);
  end if;
  v_nights := v_check_out - v_check_in;

  -- Lead guest
  if v_title is not null and v_title not in ('Mr', 'Ms', 'Mrs', 'Dr') then
    raise exception 'Please choose Mr, Ms, Mrs or Dr.';
  end if;
  if char_length(v_name) not between 2 and 100 or v_name ~ '[<>]|://' then
    raise exception 'Please enter your full name as shown on your IC or passport.';
  end if;
  if not (p_staff and v_email = '')
     and (char_length(v_email) > 254 or v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$') then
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
  if not p_staff and jsonb_array_length(p->'rooms') > s.max_rooms then
    raise exception 'For more than % rooms, please contact us for a group booking.', s.max_rooms;
  end if;
  if jsonb_array_length(p->'rooms') > 50 then
    raise exception 'A booking can have at most 50 rooms.';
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

  if not p_staff then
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
  v_hold := case when p_staff then null else now() + make_interval(mins => s.hold_minutes) end;

  insert into public.bookings (
    reference, status, source, payment_method, created_by, check_in, check_out, is_peak, title, full_name, email,
    phone, country, is_malaysian, arrival_time, special_requests, marketing_opt_in, terms_accepted_at,
    privacy_accepted_at, policy_version, room_sen, extras_sen, service_tax_sen, cpt_sen, tourism_tax_sen,
    total_sen, hold_expires_at)
  values (
    v_ref, case when p_staff then 'confirmed' else 'pending_payment' end, v_source,
    case when p_staff then 'pay_at_hotel' else 'stripe' end, case when p_staff then auth.uid() end,
    v_check_in, v_check_out, v_peak, v_title, v_name, v_email, v_phone, v_country, v_malaysian, v_arrival,
    v_requests, coalesce((g->>'marketing_opt_in')::boolean, false), now(), now(), s.policy_version,
    v_room_sen, v_extras_sen, v_tax, v_cpt, v_tourism, v_total, v_hold)
  returning id, access_token into v_id, v_token;

  insert into public.booking_rooms (booking_id, room_type_code, rate_plan, guest_name, adults, children_ages,
                                    extra_bed, breakfast_guests, non_smoking, room_sen, extras_sen)
  select v_id, l->>'room_type', l->>'rate_plan', l->>'guest_name', (l->>'adults')::integer,
         array(select x::integer from jsonb_array_elements_text(l->'children_ages') x),
         (l->>'extra_bed')::boolean, (l->>'breakfast_guests')::integer, (l->>'non_smoking')::boolean,
         (l->>'room_sen')::integer, (l->>'extras_sen')::integer
  from jsonb_array_elements(lines) l;

  insert into public.booking_events (booking_id, kind, note)
  values (v_id, 'created', case when p_staff then 'Booked by staff (' || replace(v_source, '_', '-') || '), pay at hotel' end);

  return jsonb_build_object(
    'booking_id', v_id, 'reference', v_ref, 'access_token', v_token, 'hold_expires_at', v_hold,
    'nights', v_nights, 'is_peak', v_peak, 'room_sen', v_room_sen, 'extras_sen', v_extras_sen,
    'service_tax_sen', v_tax, 'cpt_sen', v_cpt, 'tourism_tax_sen', v_tourism, 'total_sen', v_total);
end;
$$;

-- The website's entry point (service_role only) keeps its name and grants.
create or replace function public.create_booking(p jsonb)
returns jsonb
language sql
volatile
security definer
set search_path = ''
as $$
  select private.create_booking_core(p, false);
$$;

-- ---------------------------------------------------------------- Staff functions

create function private.admin_create_booking(p jsonb)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  if not private.is_admin() then
    raise exception 'Only staff can create bookings here.';
  end if;
  return private.create_booking_core(p, true);
end;
$$;

create function public.admin_create_booking(p jsonb)
returns jsonb
language sql
volatile
security invoker
set search_path = ''
as $$
  select private.admin_create_booking(p);
$$;

-- Money received at the front desk for a phone or walk-in booking. Online payments are recorded by the webhook.
create function private.admin_record_payment(p_booking_id uuid, p_amount_sen integer, p_note text)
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
  if char_length(coalesce(p_note, '')) > 500 then
    raise exception 'Please keep the payment note under 500 characters.';
  end if;
  update public.bookings set paid_sen = coalesce(paid_sen, 0) + p_amount_sen, paid_at = now() where id = b.id;
  insert into public.booking_events (booking_id, kind, note)
  values (b.id, 'payment', 'Received RM ' || to_char(p_amount_sen / 100.0, 'FM999,999,990.00') || ' at the hotel'
                           || coalesce(': ' || nullif(btrim(p_note), ''), ''));
end;
$$;

create function public.admin_record_payment(p_booking_id uuid, p_amount_sen integer, p_note text default null)
returns void
language sql
volatile
security invoker
set search_path = ''
as $$
  select private.admin_record_payment(p_booking_id, p_amount_sen, p_note);
$$;

-- Rooms sold, closed and free per room type per night, for the availability calendar (at most 62 nights).
-- Runs as the caller: only staff can read bookings, so it is only useful to them.
create function public.admin_availability(p_from date, p_days integer)
returns table (room_type text, night date, room_count integer, sold integer, closed integer)
language sql
stable
security invoker
set search_path = ''
as $$
  select rt.code, n.d::date, rt.room_count,
    (select count(*)::integer
       from public.booking_rooms br join public.bookings b on b.id = br.booking_id
      where br.room_type_code = rt.code and n.d::date >= b.check_in and n.d::date < b.check_out
        and (b.status in ('confirmed', 'checked_in')
          or (b.status = 'pending_payment' and b.hold_expires_at > now()))),
    (select coalesce(sum(c.rooms_closed), 0)::integer
       from public.room_closures c
      where c.room_type_code = rt.code and n.d::date between c.start_date and c.end_date)
  from public.room_types rt
  cross join generate_series(p_from, p_from + least(greatest(p_days, 1), 62) - 1, interval '1 day') n(d)
  where rt.is_active
  order by rt.sort_order, 2;
$$;

revoke all on function private.create_booking_core(jsonb, boolean), private.admin_create_booking(jsonb),
  private.admin_record_payment(uuid, integer, text) from public, anon, authenticated;
revoke all on function public.admin_create_booking(jsonb), public.admin_record_payment(uuid, integer, text),
  public.admin_availability(date, integer) from public, anon, authenticated;
grant execute on function private.admin_create_booking(jsonb), private.admin_record_payment(uuid, integer, text)
  to authenticated, service_role;
grant execute on function public.admin_create_booking(jsonb), public.admin_record_payment(uuid, integer, text),
  public.admin_availability(date, integer) to authenticated, service_role;
