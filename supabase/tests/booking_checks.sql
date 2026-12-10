-- Self-check for supabase/migrations/20261210120000_booking_schema.sql.
-- Run in the Supabase SQL editor. Everything runs in one block that ends in an error, so all test data is rolled back.
-- Success is the error "ALL BOOKING CHECKS PASSED". Any other error names the check that failed.
do $$
declare
  guest jsonb := '{"full_name":"Test Guest","email":"t1@example.com","phone":"+60 12 345 6789","country":"Malaysia",
                   "is_malaysian":true,"arrival_time":"16:00","accepted_terms":true,"accepted_privacy":true}';
  sdt jsonb := '[{"room_type":"SDT","rate_plan":"room_only","adults":2}]';
  stay jsonb := '{"check_in":"2027-04-19","check_out":"2027-04-21"}'; -- Monday and Tuesday nights in April, not peak
  res jsonb;
  b1 jsonb;
  b2 jsonb;
  fs jsonb;
  admin_id uuid := gen_random_uuid();
begin
  update public.hotel_settings set holds_per_hour = 1000, holds_per_guest_per_day = 50;

  -- Availability, prices and peak nights
  assert (select rooms_left from public.get_availability('2027-04-19', '2027-04-21') where room_type = 'SDT') = 40, 'SDT should start with 40 rooms';
  assert (select room_only_total_sen from public.get_availability('2027-04-19', '2027-04-21') where room_type = 'SDT') = 37600, 'SDT 2 nights should be RM 376';
  assert not (select bool_or(is_peak) from public.get_availability('2027-04-19', '2027-04-21')), 'Mon-Tue in April should not be peak';
  assert (select bool_and(is_peak) from public.get_availability('2027-03-26', '2027-03-27')), 'Friday night should be peak';
  assert (select bool_and(is_peak) from public.get_availability('2027-02-08', '2027-02-09')), 'CNY Monday should be peak';

  -- Prices match BOOKING_WORKFLOW.md section 3
  b1 := public.create_booking(stay || jsonb_build_object('guest', guest, 'rooms', sdt));
  assert (b1->>'total_sen')::integer = 40456, 'Malaysian SDT 2 nights should be RM 404.56, got ' || (b1->>'total_sen');
  b2 := public.create_booking(stay || jsonb_build_object('guest', guest || '{"email":"t2@example.com","is_malaysian":false}', 'rooms', sdt));
  assert (b2->>'total_sen')::integer = 42456, 'Non-Malaysian should add RM 20 tourism tax, got ' || (b2->>'total_sen');
  -- Family Suite package, 5 adults: extra bed RM 80 + one breakfast RM 50 per night
  fs := public.create_booking(stay || jsonb_build_object('guest', guest || '{"email":"t3@example.com"}',
    'rooms', '[{"room_type":"FS","rate_plan":"package","adults":5,"extra_bed":true,"breakfast_guests":1}]'::jsonb));
  assert (fs->>'total_sen')::integer = 129496, 'FS package with extras should be RM 1,294.96, got ' || (fs->>'total_sen');

  -- Children under 10 are free and do not need the extra bed
  perform public.create_booking(stay || jsonb_build_object('guest', guest || '{"email":"t4@example.com"}',
    'rooms', '[{"room_type":"EDT","rate_plan":"room_only","adults":2,"children_ages":[5]}]'::jsonb));

  -- Requests that must be refused
  begin
    perform public.create_booking(stay || jsonb_build_object('guest', guest, 'rooms', '[{"room_type":"SDT","rate_plan":"room_only","adults":2,"children_ages":[12]}]'::jsonb));
    raise exception 'NOT REJECTED: child of 12 without extra bed';
  exception when others then if sqlerrm like 'NOT REJECTED%' then raise; end if;
  end;
  begin
    perform public.create_booking(stay || jsonb_build_object('guest', guest, 'rooms', '[{"room_type":"SDT","rate_plan":"room_only","adults":4,"extra_bed":true}]'::jsonb));
    raise exception 'NOT REJECTED: 4 adults in SDT';
  exception when others then if sqlerrm like 'NOT REJECTED%' then raise; end if;
  end;
  begin
    perform public.create_booking(stay || jsonb_build_object('guest', guest, 'rooms', '[{"room_type":"SDT","rate_plan":"package","adults":2,"breakfast_guests":1}]'::jsonb));
    raise exception 'NOT REJECTED: paid breakfast already in package';
  exception when others then if sqlerrm like 'NOT REJECTED%' then raise; end if;
  end;
  begin
    perform public.create_booking(stay || jsonb_build_object('guest', guest || '{"accepted_privacy":false}', 'rooms', sdt));
    raise exception 'NOT REJECTED: no privacy consent';
  exception when others then if sqlerrm like 'NOT REJECTED%' then raise; end if;
  end;
  begin
    perform public.create_booking('{"check_in":"2020-01-01","check_out":"2020-01-02"}'::jsonb || jsonb_build_object('guest', guest, 'rooms', sdt));
    raise exception 'NOT REJECTED: date in the past';
  exception when others then if sqlerrm like 'NOT REJECTED%' then raise; end if;
  end;

  -- No overbooking: fill the other 38 SDT rooms, then one more must fail
  for i in 1..38 loop
    perform public.create_booking(stay || jsonb_build_object('guest', guest || jsonb_build_object('email', 'fill' || i || '@example.com'), 'rooms', sdt));
  end loop;
  assert (select rooms_left from public.get_availability('2027-04-19', '2027-04-21') where room_type = 'SDT') = 0, 'SDT should be full';
  begin
    perform public.create_booking(stay || jsonb_build_object('guest', guest || '{"email":"extra@example.com"}', 'rooms', sdt));
    raise exception 'NOT REJECTED: overbooking';
  exception when sqlstate '23P01' then null;
  end;

  -- Closures take rooms off sale
  insert into public.room_closures (room_type_code, start_date, end_date, rooms_closed) values ('ES', '2027-04-20', '2027-04-20', 10);
  assert (select rooms_left from public.get_availability('2027-04-19', '2027-04-21') where room_type = 'ES') = 0, 'ES should be closed';

  -- Payment confirmation
  begin
    perform public.confirm_payment(b1->>'reference', 'cs_test_1', 'pi_test_1', 100);
    raise exception 'NOT REJECTED: wrong amount';
  exception when others then if sqlerrm like 'NOT REJECTED%' then raise; end if;
  end;
  update public.bookings set hold_expires_at = now() - interval '1 minute' where reference = b1->>'reference';
  assert public.confirm_payment(b1->>'reference', 'cs_test_1', 'pi_test_1', 40456) = 'confirmed', 'late payment with rooms free should confirm';
  assert public.confirm_payment(b1->>'reference', 'cs_test_1', 'pi_test_1', 40456) = 'already_confirmed', 'repeat webhook should be harmless';
  -- Hold runs out, someone else takes the room, then the payment arrives
  update public.bookings set hold_expires_at = now() - interval '1 minute' where reference = b2->>'reference';
  perform public.create_booking(stay || jsonb_build_object('guest', guest || '{"email":"late@example.com"}', 'rooms', sdt));
  assert public.confirm_payment(b2->>'reference', 'cs_test_2', 'pi_test_2', 42456) = 'refund_needed', 'payment for a lost room should ask for a refund';
  assert (select status from public.bookings where reference = b2->>'reference') = 'expired', 'lost booking should be expired';

  -- Cancellation charges (check-in 19 Apr 2027, normal season)
  assert public.cancellation_charge((b1->>'booking_id')::uuid, '2027-03-29') = 20228, 'Room Only 21 days out should be 50%';
  assert public.cancellation_charge((b1->>'booking_id')::uuid, '2027-04-17') = 40456, 'Room Only 2 days out should be 100%';
  assert public.cancellation_charge((fs->>'booking_id')::uuid, '2027-03-29') = 0, 'Package 21 days out should be free';
  assert public.cancellation_charge((fs->>'booking_id')::uuid, '2027-04-09') = 64748, 'Package 10 days out should be 50%';

  -- Visitors: availability and their own status only
  assert public.get_booking_status(b1->>'reference', (b1->>'access_token')::uuid)->>'status' = 'confirmed', 'guest should see confirmed';
  execute 'set local role anon';
  assert public.get_booking_status(b1->>'reference', gen_random_uuid()) is null, 'wrong token should show nothing';
  assert (select count(*) from public.get_availability('2027-04-19', '2027-04-21')) = 7, 'anon should see availability';
  begin
    perform count(*) from public.bookings;
    raise exception 'NOT REJECTED: anon read bookings';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.create_booking(stay || jsonb_build_object('guest', guest, 'rooms', sdt));
    raise exception 'NOT REJECTED: anon created a booking';
  exception when insufficient_privilege then null;
  end;
  execute 'reset role';

  -- Staff: forward-only status changes, no price edits
  insert into auth.users (id, email) values (admin_id, 'admin-check@example.com');
  insert into public.admin_users (user_id) values (admin_id);
  perform set_config('request.jwt.claims', jsonb_build_object('sub', admin_id, 'role', 'authenticated')::text, true);
  execute 'set local role authenticated';
  begin
    update public.bookings set status = 'checked_out' where reference = b1->>'reference';
    raise exception 'NOT REJECTED: confirmed straight to checked_out';
  exception when others then if sqlerrm like 'NOT REJECTED%' then raise; end if;
  end;
  update public.bookings set status = 'checked_in' where reference = b1->>'reference';
  begin
    update public.bookings set total_sen = 1 where reference = b1->>'reference';
    raise exception 'NOT REJECTED: staff changed a price';
  exception when insufficient_privilege then null;
  end;
  -- Walk-in booked by staff: confirmed at once, paid at the hotel, no email needed
  res := public.admin_create_booking('{"source":"walk_in","check_in":"2027-04-19","check_out":"2027-04-20","rooms":[{"room_type":"TD","rate_plan":"room_only","adults":3}]}'::jsonb
    || jsonb_build_object('guest', guest || '{"email":""}'));
  assert (select status || '/' || payment_method || '/' || source from public.bookings where reference = res->>'reference') = 'confirmed/pay_at_hotel/walk_in', 'walk-in should be confirmed and paid at hotel';
  perform public.admin_record_payment((res->>'booking_id')::uuid, (res->>'total_sen')::integer, 'cash');
  assert (select paid_sen from public.bookings where reference = res->>'reference') = (res->>'total_sen')::integer, 'front desk payment should be recorded';
  begin
    perform public.admin_record_payment((b1->>'booking_id')::uuid, 100, null);
    raise exception 'NOT REJECTED: recorded a desk payment on an online booking';
  exception when others then if sqlerrm like 'NOT REJECTED%' then raise; end if;
  end;
  assert (select sold from public.admin_availability('2027-04-19', 2) where room_type = 'SDT' and night = '2027-04-19') = 40, 'grid should show 40 SDT sold';
  execute 'set local role anon';
  begin
    perform public.admin_create_booking('{}'::jsonb);
    raise exception 'NOT REJECTED: anon used the staff booking function';
  exception when insufficient_privilege then null;
  end;
  execute 'reset role';
  assert (select status from public.bookings where reference = b1->>'reference') = 'checked_in', 'staff check-in should work';
  assert exists (select 1 from public.booking_events e join public.bookings b on b.id = e.booking_id
                 where b.reference = b1->>'reference' and e.note = 'confirmed -> checked_in' and e.actor = admin_id), 'check-in should be logged';

  raise exception 'ALL BOOKING CHECKS PASSED';
end;
$$;
