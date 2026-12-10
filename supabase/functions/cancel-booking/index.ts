// Staff cancel a confirmed booking and refund the guest in one step.
// Called by the admin panel with the staff member's session: POST { booking_id, refund_sen, reason }.
// Online payments are refunded to the card through Stripe; pay-at-hotel money is recorded as a cash refund
// for the front desk to hand back. verify_jwt is off because this function checks the session and staff row itself.
import { createClient } from "npm:@supabase/supabase-js@2";
import Stripe from "npm:stripe@17";

const stripe = new Stripe(Deno.env.get("STRIPE_SECRET_KEY")!, { httpClient: Stripe.createFetchHttpClient() });
const secretKey = JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") ?? "{}").default ??
  Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const db = createClient(Deno.env.get("SUPABASE_URL")!, secretKey, { auth: { persistSession: false } });

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });
const rm = (sen: number) => "RM " + (sen / 100).toFixed(2);

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  if (req.method !== "POST") return json({ error: "Use POST." }, 405);

  // Who is calling: a signed-in user who is listed in admin_users.
  const token = (req.headers.get("authorization") ?? "").replace(/^Bearer\s+/i, "");
  const { data: auth } = token ? await db.auth.getUser(token) : { data: { user: null } };
  const staff = auth.user;
  if (!staff) return json({ error: "Please sign in again." }, 401);
  const { data: isAdmin } = await db.from("admin_users").select("user_id").eq("user_id", staff.id).maybeSingle();
  if (!isAdmin) return json({ error: "Only staff can cancel bookings." }, 403);

  let input: { booking_id?: unknown; refund_sen?: unknown; reason?: unknown };
  try {
    input = await req.json();
  } catch {
    return json({ error: "Invalid request." }, 400);
  }
  const refund = Number(input.refund_sen);
  const reason = String(input.reason ?? "").trim();
  if (typeof input.booking_id !== "string" || !/^[0-9a-f-]{36}$/i.test(input.booking_id)) {
    return json({ error: "Invalid booking." }, 400);
  }
  if (!Number.isInteger(refund) || refund < 0) return json({ error: "Enter a refund of RM 0.00 or more." }, 400);
  if (reason.length < 3 || reason.length > 500) return json({ error: "Please give a short reason (3 to 500 characters)." }, 400);

  const { data: b, error } = await db.from("bookings")
    .select("id, reference, status, payment_method, paid_sen, refund_sen, stripe_payment_intent_id")
    .eq("id", input.booking_id).maybeSingle();
  if (error || !b) return json({ error: "Booking not found." }, 404);
  if (b.status !== "confirmed") return json({ error: "Only confirmed bookings can be cancelled." }, 409);
  const refundable = (b.paid_sen ?? 0) - (b.refund_sen ?? 0);
  if (refund > refundable) return json({ error: `The most you can refund is ${rm(refundable)}.` }, 400);

  let method = "none";
  if (refund > 0 && b.payment_method === "stripe") {
    if (!b.stripe_payment_intent_id) return json({ error: "This booking has no card payment to refund." }, 409);
    try {
      // Same key for the same cancellation, so a retried click can never refund twice.
      await stripe.refunds.create(
        { payment_intent: b.stripe_payment_intent_id, amount: refund, metadata: { reference: b.reference, staff: staff.id } },
        { idempotencyKey: `cancel-${b.id}-${refund}` },
      );
    } catch (e) {
      console.error("Stripe refund failed", b.reference, e);
      return json({ error: "Stripe could not refund this payment, so the booking was not cancelled. Please try again." }, 502);
    }
    method = "card";
  } else if (refund > 0) {
    method = "cash";
  }

  // Only if it is still confirmed: two staff cancelling at once cannot both record a refund.
  const { data: updated, error: saveError } = await db.from("bookings")
    .update({ status: "cancelled", refund_sen: (b.refund_sen ?? 0) + refund })
    .eq("id", b.id).eq("status", "confirmed").select("id");
  if (saveError || !updated?.length) {
    console.error("cancel not saved", b.reference, saveError);
    return json({ error: method === "card"
      ? "The card was refunded but the booking did not save. Please try again: it will not refund twice."
      : "The booking changed while you were working. Please reload it." }, 409);
  }
  await db.from("booking_events").insert({
    booking_id: b.id, kind: "note", actor: staff.id,
    note: `Cancelled by staff. Refund ${rm(refund)}${method === "card" ? " to the card" : method === "cash" ? " in cash at the desk" : ""}. Reason: ${reason}`,
  });
  return json({ ok: true, reference: b.reference, refund_sen: refund, method });
});
