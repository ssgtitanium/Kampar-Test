// Creates a booking (rooms held for 30 minutes) and a Stripe Checkout Session for its full total.
// Called by the booking form with JSON { check_in, check_out, guest, rooms } (fields: see public.create_booking).
// Returns { url, reference }; the page then sends the guest's browser to url.
// Public on purpose (verify_jwt off): the database checks every field, prices the stay and limits requests.
import { createClient } from "npm:@supabase/supabase-js@2";
import Stripe from "npm:stripe@17";

const stripe = new Stripe(Deno.env.get("STRIPE_SECRET_KEY")!, { httpClient: Stripe.createFetchHttpClient() });
const secretKey = JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") ?? "{}").default ??
  Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const db = createClient(Deno.env.get("SUPABASE_URL")!, secretKey, { auth: { persistSession: false } });

// Stripe sends guests back only to these sites, so this function cannot redirect anywhere else.
const SITES = [Deno.env.get("SITE_URL"), "http://localhost:4321"].filter(Boolean) as string[];

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  if (req.method !== "POST") return json({ error: "Use POST." }, 405);

  const raw = await req.text();
  if (raw.length > 20_000) return json({ error: "Request too large." }, 413);
  let input: Record<string, unknown>;
  try {
    input = JSON.parse(raw);
  } catch {
    return json({ error: "Please check your booking details." }, 400);
  }
  if (!input || typeof input !== "object" || Array.isArray(input)) {
    return json({ error: "Please check your booking details." }, 400);
  }

  const origin = req.headers.get("origin") ?? "";
  const site = SITES.includes(origin) ? origin : SITES[0];

  // Only these four fields reach the database. Prices always come from the database, never from the browser.
  const { data: booking, error } = await db.rpc("create_booking", {
    p: { check_in: input.check_in, check_out: input.check_out, guest: input.guest, rooms: input.rooms },
  });
  if (error) {
    // P0001 (a check failed) and 23P01 (no rooms left) carry messages written for guests.
    if (error.code === "P0001") return json({ error: error.message }, 400);
    if (error.code === "23P01") return json({ error: error.message }, 409);
    if (error.code?.startsWith("22")) return json({ error: "Please check your booking details." }, 400);
    console.error("create_booking failed", error);
    return json({ error: "Online booking is unavailable right now. Please try again or call us." }, 500);
  }

  try {
    const guest = input.guest as Record<string, unknown>;
    const session = await stripe.checkout.sessions.create({
      mode: "payment",
      client_reference_id: booking.reference,
      customer_email: String(guest.email).trim().toLowerCase(),
      line_items: [{
        quantity: 1,
        price_data: {
          currency: "myr",
          unit_amount: booking.total_sen,
          product_data: {
            name: `Grand Kampar Hotel booking ${booking.reference}`,
            description: `${booking.nights} night(s) from ${input.check_in} to ${input.check_out}. ` +
              "Includes rooms, extras, service tax and Perak CPT" +
              (booking.tourism_tax_sen > 0 ? ", and Tourism Tax." : "."),
          },
        },
      }],
      metadata: { booking_id: booking.booking_id, reference: booking.reference },
      payment_intent_data: {
        description: `Grand Kampar Hotel booking ${booking.reference}`,
        metadata: { booking_id: booking.booking_id, reference: booking.reference },
      },
      // Stripe's minimum is 30 minutes. A payment after the room hold runs out is re-checked by confirm_payment.
      expires_at: Math.floor(Date.now() / 1000) + 31 * 60,
      success_url: `${site}/booking-confirmed.html?ref=${encodeURIComponent(booking.reference)}&token=${booking.access_token}`,
      cancel_url: `${site}/rooms.html?payment=cancelled`,
    }, { idempotencyKey: `checkout-${booking.booking_id}` });

    const { error: saveError } = await db.from("bookings")
      .update({ stripe_checkout_session_id: session.id })
      .eq("id", booking.booking_id);
    // Not fatal: the webhook finds the booking by its reference and stores the session then.
    if (saveError) console.error("could not store Checkout Session", booking.reference, saveError);

    return json({ url: session.url, reference: booking.reference });
  } catch (e) {
    console.error("Stripe Checkout failed", booking.reference, e);
    // Free the rooms now instead of holding them for 30 minutes.
    await db.from("bookings").update({ status: "expired" }).eq("id", booking.booking_id);
    return json({ error: "Payment is unavailable right now. Please try again or call us." }, 502);
  }
});
