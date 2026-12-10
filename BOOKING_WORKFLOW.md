# Booking system plan: Grand Kampar Hotel

Direct online booking for the website, with full payment at booking, plus the backend and admin panel behind it.

- Room facts come from the room pages in `src/pages/`.
- Hotel decisions were confirmed on 10 Dec 2026 (see section 9).
- Payment follows `STRIPE_PLAN.md` (one-time payment with Stripe Checkout).
- Lines marked **To confirm** are still open. Each has a working default so the build is not blocked.

---

## 1. Rate plans

Every room type is sold under two rate plans. The guest picks one in Step 2.

| | Room Only | Breakfast Package |
|---|---|---|
| Price | Room rate (table below) | Package rate (table below) |
| Breakfast | Not included. Add on for RM 50 per person per morning. | Included for the room's standard guests. An extra-bed guest adds RM 50 per morning. |
| Cancellation | No free cancellation (section 5) | Free until 14 days before arrival (section 5) |

### Prices per night

Package rate = Room Only rate + RM 40 for each standard guest's breakfast. That is RM 10 per person cheaper than the RM 50 add-on, which rewards choosing the package.

| Room | Standard guests | Room Only | Breakfast Package |
|---|---|---|---|
| Standard Deluxe Twin | 2 | RM 188 | RM 268 |
| Standard Deluxe King | 3 | RM 198 | RM 318 |
| Executive Deluxe Twin | 2 | RM 218 | RM 298 |
| Executive Deluxe King | 3 | RM 228 | RM 348 |
| Triple Deluxe | 3 | RM 248 | RM 368 |
| Family Suite | 4 | RM 318 | RM 478 |
| Executive Suite | 2 | RM 398 | RM 478 |

Proposed by the developer; the hotel can change them in the admin panel. Working name: "Breakfast Package".

**To confirm:** whether children under 10 pay for breakfast. Default: free.

---

## 2. Booking flow

The reference flow (Select service, Select date, Select time, Confirm booking) maps to a hotel stay like this:

| Reference step | Hotel step |
|---|---|
| Select service | Step 2: Room and rate plan |
| Select date | Step 1: Dates and guests |
| Select time | Step 4: Estimated arrival time (part of guest details) |
| Confirm booking | Steps 5 to 7: Review, pay, confirmation |

Dates come first because they decide which rooms are free, the price and the cancellation rules.

### Step 1: Dates and guests

The site's search form already has `checkin`, `checkout`, `rooms`, `adults`, `children` and `promo`.

| Field | Rule |
|---|---|
| Check-in date | Today or later. Same-day bookings close at **10:00 pm**. |
| Check-out date | After check-in. Minimum 1 night. Maximum 30 nights online; longer stays go to an enquiry. |
| Rooms | 1 to 5 online. More than 5 is a group booking: send to `inquiry@grandkamparhotel.com.my`. |
| Adults | At least 1 per room. |
| Children | Ask each child's age. **Under 10 stays free.** A child of 10 or over is priced and counted as an adult. |

Show the number of nights, check-in from 3:00 pm and check-out by 12:00 noon. If any night is peak season, say so: "Your dates include peak season. Stricter cancellation applies."

### Step 2: Room and rate plan

List only room types with a free room for every night of the stay. Each room type shows both rate plans side by side.

| Room | Code | Size | Beds | Max guests | Rooms in hotel |
|---|---|---|---|---|---|
| Standard Deluxe Twin | SDT | 33 m² | 2 single | 2 + 1 extra bed | 40 |
| Standard Deluxe King | SDK | 33 m² | 1 king | 3 + 1 extra bed | 30 |
| Executive Deluxe Twin | EDT | 33 m² | 2 single | 2 + 1 extra bed | 25 |
| Executive Deluxe King | EDK | 33 m² | 1 king | 3 + 1 extra bed | 25 |
| Triple Deluxe | TD | 33 m² | 1 king + 1 single | 3 + 1 extra bed | 15 |
| Family Suite | FS | 55 m² | 1 king + 2 single | 4 + 1 extra bed | 10 |
| Executive Suite | ES | 55 m² | 1 king | 2 + 1 extra bed | 10 |
| **Total** | | | | | **155** |

- Rooms per type are placeholder numbers that add up to 155. Replace them with the real count before go-live.
- A guest beyond the standard number needs the extra bed (RM 80 a night).
- Children under 10 do not count toward max guests (**To confirm**).

Each card shows the photo, size, beds, rate per night, stay total before tax, "Excl. taxes and charges", and the cancellation rule for these dates.

If the party does not fit, suggest more rooms or a larger room. If nothing is free, show the nearest free dates, the phone number `+605 466 2111` and WhatsApp.

### Step 3: Extras

| Extra | Price | Rule |
|---|---|---|
| Extra bed | RM 80 / night | One per room. |
| Breakfast | RM 50 / person / morning | Room Only plan only. Choose how many people. |
| Non-smoking room | Free | A request, "subject to availability". |

### Step 4: Guest details

Section 4 lists every field. This step also collects the estimated arrival time.

### Step 5: Review

One page before payment shows:

- Dates, nights, check-in and check-out times
- Each room: type, rate plan, guests, extras
- Price breakdown (section 3)
- Cancellation rule with exact dates (section 5)
- Guest name, email and phone, with an "Edit" link
- Required checkbox: "I agree to the booking terms and cancellation policy"
- Required checkbox: "I agree to the Privacy Notice" (PDPA 2010)
- Button: "Pay RM X and confirm"

### Step 6: Payment (full amount)

1. The server recalculates the price and never uses a total sent by the browser.
2. The server saves the booking as `pending_payment` and holds the rooms for 30 minutes.
3. The server creates a Stripe Checkout Session in `myr` for the full total, stores its ID, and redirects the browser to it.
4. The guest pays on Stripe's page. Card details never reach the hotel's server.
5. The booking becomes `confirmed` only when the `checkout.session.completed` webhook arrives and the amount matches.
6. If the guest cancels payment or the hold runs out, the booking becomes `expired` and the rooms are released.

### Step 7: Confirmation

- Page: "Booking confirmed", with the reference (format `GKH-YYMMDD-XXXX`), a summary and the amount paid.
- If the webhook has not arrived yet, show "Payment received, confirming your booking" and refresh. Never show "confirmed" before Stripe confirms the payment.
- Email to the guest: reference, stay summary, price breakdown, cancellation rule with dates, address, map link, phone, WhatsApp, and "bring your IC or passport".
- Email to the front desk: the same details plus special requests.

### After booking

| When | What happens |
|---|---|
| Guest wants to change or cancel | Guest contacts the hotel by phone, email or WhatsApp. Staff handle it in the admin panel. |
| Arrival | Front desk checks ID, records the IC or passport number, hands over the key. Status becomes `checked_in`. |
| Departure | Status becomes `checked_out`. |
| No arrival by the next morning (**To confirm** time) | Staff mark `no_show`. Payment is kept as a 100% charge. |

### Booking statuses

```
pending_payment -> confirmed -> checked_in -> checked_out
pending_payment -> expired          (payment cancelled or 30-minute hold ran out)
confirmed       -> cancelled        (refund per section 5)
confirmed       -> no_show
```

---

## 3. Price calculation

```
room total   = nightly rate for each room, each night (Room Only rate or Package rate)
extras       = extra beds x nights x RM 80
             + breakfast add-ons x mornings x RM 50
subtotal     = room total + extras
service tax  = subtotal x 6%
CPT          = RM 3 x rooms x nights      (Perak state charge, see "To confirm")
tourism tax  = RM 10 x rooms x nights     (non-Malaysian guests only)
total        = subtotal + service tax + CPT + tourism tax
```

Example: Standard Deluxe Twin, Room Only, 2 nights, 1 room, Malaysian guest.

| Line | Amount |
|---|---|
| Room: RM 188 x 2 nights | RM 376.00 |
| Service Tax 6% | RM 22.56 |
| Perak CPT: RM 3 x 2 nights | RM 6.00 |
| **Total** | **RM 404.56** |

A non-Malaysian guest adds Tourism Tax of RM 10 x 2 nights = RM 20.00, for a total of RM 424.56.

Calculate in sen (integers) and round each tax line to the nearest sen. Send the total to Stripe in sen (40456 for the example above).

Tax rates, CPT, Tourism Tax, extra bed and breakfast prices are settings in the admin panel, not fixed in code.

**Tax warning:** the hotel chose 6% service tax for all rooms. Published guides say hotel accommodation is still taxed at 8%. The 2026 cut to 6% covers rental and leasing services. Ask the hotel's accountant before go-live. Charging less than the legal rate leaves the hotel paying the difference.

**To confirm:** whether the RM 3 CPT applies to the Family Suite. Its page currently says it does not.

**Website text to fix later:** the room pages still say 8% Service Tax and an RM 85 extra bed.

---

## 4. Guest details collected

Collect only what the stay, the taxes and the law need. IC and passport numbers are recorded at the front desk, never online.

### Lead guest

| Field | Required | Validation and notes |
|---|---|---|
| Title | No | Mr / Ms / Mrs / Dr. |
| Full name | Yes | As on IC or passport, because it is checked at arrival. 2 to 100 characters. |
| Email | Yes | Valid email format. The confirmation goes here. |
| Phone | Yes | Country code picker, default +60. |
| Country of residence | Yes | Drop-down list. |
| Nationality | Yes | Malaysian / Non-Malaysian. Decides the Tourism Tax. |
| Estimated arrival time | Yes | 3:00 pm to midnight, "After midnight" or "Not sure". |
| Special requests | No | Free text, maximum 500 characters. Shown as "Requests are not guaranteed". |

### Per room

| Field | Required | Notes |
|---|---|---|
| Guest name for this room | Only when booking more than 1 room | Defaults to the lead guest. |
| Adults | Yes | From Step 1. |
| Children's ages | Yes, if any | From Step 1. |
| Rate plan | Yes | From Step 2. |
| Non-smoking | No | Checkbox. |
| Extra bed, breakfast add-ons | No | From Step 3. |

### Consents

| Field | Required | Notes |
|---|---|---|
| Booking terms and cancellation policy | Yes | Store the time and policy version accepted. |
| Privacy Notice (PDPA 2010) | Yes | Store the time and notice version accepted. |
| Marketing emails | No | Unticked by default. |

### Not stored by the hotel

- Card details: collected by Stripe. The hotel stores only the Checkout Session ID, PaymentIntent ID, amount and status.
- IC or passport number: recorded at the front desk on the registration card.

---

## 5. Cancellation policy

A booking is peak season if any night of the stay is a peak night. Weekend nights (Friday and Saturday) use the peak rules too, as the website's current policy says.

| Rate plan and season | Free cancellation | 50% charge | 100% charge |
|---|---|---|---|
| Breakfast Package, normal | More than 14 days before arrival | Within 7 days | Within 3 days |
| Breakfast Package, peak / weekend | More than 14 days before arrival | Within 14 days | Within 7 days |
| Room Only, normal | None | Any time until 3 days before arrival | Within 3 days |
| Room Only, peak / weekend | None | Any time until 7 days before arrival | Within 7 days |

- Cancelling long before arrival is charged the same as the other cancellations: 50% (decided 10 Dec 2026).
- By the same rule, a Breakfast Package cancelled 8 to 14 days before arrival in normal season is charged 50%.
- A no-show is charged 100%.
- Refunds go back to the original card through Stripe. Admin staff start them (section 8).
- The review page and emails show the exact dates, for example "Free cancellation until 3 Jan 2027. 50% charge from 4 Jan. 100% charge from 8 Jan."

---

## 6. Peak season dates 2027 (proposed)

Peak dates are stored in the admin panel so staff can add, change or remove them. Below is the proposed seed list for 2027. Kampar is in Perak, which follows the Group B school calendar.

| Period | Dates (nights) | Why |
|---|---|---|
| New Year | 31 Dec 2026 to 2 Jan 2027 | New Year holiday |
| Chinese New Year | 4 to 10 Feb 2027 | CNY 6 to 7 Feb, plus homecoming travel |
| Hari Raya Aidilfitri and school break | 6 to 14 Mar 2027 | Raya about 10 to 11 Mar; school term 1 break 6 to 14 Mar |
| Mid-year school break | 15 May to 6 Jun 2027 | Hari Raya Haji, Wesak and the school break 22 May to 6 Jun |
| Merdeka and school break | 28 Aug to 5 Sep 2027 | Term 2 break, including Merdeka Day 31 Aug |
| Malaysia Day | 16 Sep 2027 | Public holiday |
| Deepavali | 27 to 29 Oct 2027 | Deepavali about 28 Oct |
| Sultan of Perak's Birthday | 5 to 6 Nov 2027 | Perak state holiday (Friday) |
| Year-end school holidays and Christmas | 4 to 31 Dec 2027 | Year-end break, Christmas 25 Dec |

The CNY, Hari Raya, Hari Raya Haji and Deepavali dates are estimates: published lists disagree by a day or two until the official gazette is out. Check the gazette and the KPM 2027 academic calendar before loading these dates.

**To confirm:** whether peak season also has higher room rates. Default: same rates, stricter cancellation only.

---

## 7. Backend (to build later)

The site stays static (`output: 'static'` in `astro.config.mjs`). The server side is Supabase: the database plus Edge Functions.

**Stack:**
- Static Astro booking pages that call Supabase Edge Functions (see "Server code" below).
- Postgres database: Supabase project **Kampar-Test** (ref `bwanrhokjspfhfcijlaq`, region ap-northeast-1 Tokyo), chosen 10 Dec 2026. Staff log in with Supabase Auth.
- Stripe Checkout for payment, as in `STRIPE_PLAN.md`.
- A transactional email service for confirmations.

### Data

| Table | Holds |
|---|---|
Built: `supabase/migrations/20261210120000_booking_schema.sql`, applied to Kampar-Test on 11 Dec 2026. Self-check: `supabase/tests/booking_checks.sql`.

| `room_types` | Name, size, beds, standard guests, number of rooms, Room Only and Breakfast Package rates |
| `peak_dates` | Date ranges with a label |
| `room_closures` | Dates when staff take rooms off sale, for example when OTAs fill the hotel or for maintenance |
| `bookings` | Reference, dates, guest details, status, totals, policy version, consents, Stripe IDs |
| `booking_rooms` | One row per room in a booking: room type, rate plan, guests, extras, price per night |
| `hotel_settings` | Tax rate, CPT, Tourism Tax, extra bed and breakfast prices, same-day cut-off, hold time, limits |
| `admin_users` | Which Supabase Auth users are staff |
| `booking_events` | Who changed what and when (status changes, refunds, notes) |

### Rules the backend must enforce

- **No double booking:** for each room type and night, confirmed bookings plus active holds must not exceed the room count minus closures. The check and the insert run in one database transaction.
- **Price on the server only:** recalculate every total from the database.
- **Stripe webhooks:** verify the signature, check the amount, and handle duplicate or late events (see "Production requirements" in `STRIPE_PLAN.md`).
- **Expire holds:** release `pending_payment` bookings after 30 minutes.
- **Secrets:** Stripe and email keys live in Supabase Edge Function secrets, never in the browser or in git.
- **Guest data:** only staff can read it. Delete or anonymise old bookings after a set period (**To confirm**: how long the hotel must keep records).

**OTA risk:** the hotel also sells on Traveloka, Trip.com and Hotels.com. Without a channel manager, the website and the OTAs can sell the same last room. For the first version, staff close dates in the admin panel when the OTAs fill up. Connecting a channel manager comes later.

**Hosting: Cloudflare, static only** (decided 11 Dec 2026). The whole Astro site, booking pages included, builds to static files. Cloudflare holds no secrets.

**Booking pages** (built 11 Dec 2026): `src/pages/book.astro` (steps 1 to 6) and `src/pages/booking-confirmed.astro` (step 7). A full Stripe sandbox payment was tested end to end on 11 Dec 2026 (booking `GKH-261211-EAEB`, kept as sample data). The site's Book Now buttons and search form still go to the hotel's current IDB booking engine; switch them to `book.html` at launch.

**Server code: Supabase Edge Functions** (decided 11 Dec 2026), in `supabase/functions/`. `create-booking` and `stripe-webhook` were deployed to Kampar-Test on 11 Dec 2026:

| Function | Called by | Does |
|---|---|---|
| `create-booking` | The booking form | Calls `create_booking`, creates the Stripe Checkout Session, stores its ID, redirects the guest to Stripe |
| `stripe-webhook` | Stripe | Checks the signature, calls `confirm_payment`, refunds in Stripe when it returns `refund_needed` |
| `refund` (with the admin panel) | Admin panel | Checks the caller is an admin, refunds in Stripe, records it |

Secrets live in Supabase (Edge Functions → Secrets), never in git:

| Secret | Value |
|---|---|
| `STRIPE_SECRET_KEY` | `sk_test_...` while testing, `sk_live_...` at launch |
| `STRIPE_WEBHOOK_SECRET` | `whsec_...` from the Stripe webhook endpoint |
| `SITE_URL` | The live site address, for example `https://grandkamparhotel.com.my`. Until set, Stripe returns guests to `http://localhost:4321` only. |
| `SUPABASE_SERVICE_ROLE_KEY` | Supplied to Edge Functions by Supabase automatically |

Stripe webhook endpoint: `https://bwanrhokjspfhfcijlaq.supabase.co/functions/v1/stripe-webhook`, events `checkout.session.completed`, `checkout.session.async_payment_succeeded` and `checkout.session.async_payment_failed` (FPX and other bank payments can confirm later).

---

## 8. Admin panel

Built and tested on 11 Dec 2026, at `/admin.html` on this site (pages in `src/pages/admin/`, styles in `public/admin.css`). Decisions: one staff role; refunds go through Stripe from the panel; phone and walk-in bookings included.

| Screen | Page | What staff can do |
|---|---|---|
| Login | `/admin/login.html` | Staff sign in with email and password (Supabase Auth, plus a row in `admin_users`). |
| Today | `/admin.html` | Arrivals, departures, in-house guests and rooms free tonight; one-click check-in and check-out; a "Needs attention" list for late arrivals, money still to collect and payments for lost rooms. |
| Bookings | `/admin/bookings.html` | Search as you type; filter by status, arrival or staying dates, room type, rate, booked by and payment. Filters are kept in the address. |
| Quick search | Every page | Press `/`, type a reference, name, phone or email, pick a booking with the arrow keys. |
| Booking detail | `/admin/booking.html?id=` | Check in, check out, no-show, record a payment at the desk, cancel with a suggested refund (card through Stripe, or cash), call/WhatsApp/email, staff notes and the activity log. |
| New booking | `/admin/new.html` | Phone and walk-in bookings with rooms free and the price as you go; confirmed at once, paid at the hotel. |
| Availability | `/admin/availability.html` | 2- or 4-week grid of rooms free per night; click a night to close rooms; reopen closures. |
| Rates & peak dates | `/admin/rates.html` | Room Only and package prices, room counts, CPT, on sale; add, edit and delete peak date ranges. |
| Settings | `/admin/settings.html` | Contact details, times, taxes and charges, online booking limits, policy version. |

Every change that affects money or status is recorded in `booking_events` with the staff member and time.

Backend for the panel: migrations `20261211090000_admin_panel.sql` (staff bookings, desk payments, availability grid), `20261211100000_phone_digits.sql` (phone search on digits) and `20261211110000_payment_cap.sql` (a desk payment can never exceed what is due); Edge Function `cancel-booking` (cancel and refund).

**Test data to delete before launch:** `GKH-261211-D587` (expired), `GKH-261211-EAEB` (cancelled, RM 287.08 refunded in Stripe test mode), `GKH-261211-4F14` (walk-in, in house), `GKH-261211-B67A` (phone, cancelled, RM 50 cash refund recorded).

**Not in this version:** undoing a check-in or no-show, password reset from the panel (the manager resets it in Supabase), closing more rooms than are unsold is allowed (the grid shows 0 free).

**Later, not in the first version:** promo codes, staff roles and permissions, reports and exports, guest self-service changes, reminder and review emails, company invoices, channel manager sync.

---

## 9. Decisions and open questions

### Confirmed by the hotel (10 Dec 2026)

| Topic | Decision |
|---|---|
| Peak season | Defined separately from normal season. Proposed 2027 dates are in section 6. |
| Children | Under 10 stay free. |
| Breakfast | Included only in the Breakfast Package. Otherwise RM 50 per person. |
| Payment | Full amount at booking. |
| Same-day cut-off | 10:00 pm. |
| Service tax and extra bed | 6% service tax and RM 80 extra bed. |
| Free cancellation | Until 14 days before arrival, Breakfast Package only. |
| WhatsApp | Placeholder `019-997 6998` (`https://wa.me/60199976998`), now linked on the site. |
| Breakfast Package prices | Set by the developer (section 1). |
| Max guests | SDT 2+1, SDK 3+1, EDT 2+1, EDK 3+1, TD 3+1, FS 4+1, ES 2+1 (+1 is the extra bed). |
| Rooms per type | Placeholder split of 155 rooms (section 2). |
| Cancelling long before arrival | Charged the same as other cancellations: 50%. |
| Database | Supabase project Kampar-Test (`bwanrhokjspfhfcijlaq`). Not the older "Hotel Booking Test" project. |
| Hosting | Cloudflare, static site only. |
| Server code and secrets | Supabase Edge Functions; Stripe keys stored as Supabase secrets. |
| Build order | Stripe and the guest booking flow first, then the admin panel. |
| Cancellation payments (11 Dec 2026) | Charge in full at booking; on cancellation, refund the policy amount through Stripe (no card holds, no saved cards). Stripe keeps its fee (3% + RM 1.00) on refunded payments. |

### Still open

1. Real number of rooms of each type (placeholders now).
2. Whether peak season has higher rates (default: no).
3. RM 3 CPT for the Family Suite.
4. Service tax rate: check 6% against 8% with the accountant.
5. Whether children under 10 pay for breakfast (default: free) and count toward max guests (default: no).
6. No-show cut-off time.
7. How long guest records must be kept.
8. The real WhatsApp number to replace the placeholder.
