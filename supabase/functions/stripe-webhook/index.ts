// Stripe webhook: confirms a booking when its Checkout Session is paid, and refunds if the rooms were lost.
// Stripe endpoint: https://bwanrhokjspfhfcijlaq.supabase.co/functions/v1/stripe-webhook
// Events: checkout.session.completed, checkout.session.async_payment_succeeded, checkout.session.async_payment_failed
// verify_jwt is off: Stripe proves itself with the signature checked below.
import { createClient } from "npm:@supabase/supabase-js@2";
import Stripe from "npm:stripe@17";

const stripe = new Stripe(Deno.env.get("STRIPE_SECRET_KEY")!, { httpClient: Stripe.createFetchHttpClient() });
const secretKey = JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") ?? "{}").default ??
  Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const db = createClient(Deno.env.get("SUPABASE_URL")!, secretKey, { auth: { persistSession: false } });
const cryptoProvider = Stripe.createSubtleCryptoProvider();

Deno.serve(async (req) => {
  if (req.method !== "POST") return new Response("Use POST", { status: 405 });
  const webhookSecret = Deno.env.get("STRIPE_WEBHOOK_SECRET");
  if (!webhookSecret) {
    console.error("STRIPE_WEBHOOK_SECRET is not set");
    return new Response("Not configured", { status: 500 });
  }

  const body = await req.text(); // the raw body: the signature is over these exact bytes
  let event: Stripe.Event;
  try {
    event = await stripe.webhooks.constructEventAsync(
      body, req.headers.get("stripe-signature") ?? "", webhookSecret, undefined, cryptoProvider);
  } catch {
    return new Response("Bad signature", { status: 400 });
  }
  if (!event.type.startsWith("checkout.session.")) return new Response("ignored");

  // Read the session fresh from Stripe, so a late or repeated event can never apply an old state.
  const session = await stripe.checkout.sessions.retrieve((event.data.object as Stripe.Checkout.Session).id);
  const reference = session.client_reference_id;
  // Unpaid (a bank payment still pending, or failed): nothing to do. The room hold simply runs out.
  if (!reference || session.payment_status !== "paid") return new Response("nothing to do");
  if (session.currency !== "myr") {
    console.error("wrong currency", reference, session.currency);
    return new Response("Wrong currency", { status: 400 });
  }
  const paymentIntent = typeof session.payment_intent === "string"
    ? session.payment_intent
    : session.payment_intent?.id ?? null;

  const { data: result, error } = await db.rpc("confirm_payment", {
    p_reference: reference,
    p_session_id: session.id,
    p_payment_intent: paymentIntent,
    p_amount_sen: session.amount_total,
  });
  if (error) {
    console.error("confirm_payment failed", reference, error);
    // P0001: the database refused a mismatch (other session, other amount, no such booking). Retrying will not help.
    return new Response(error.code === "P0001" ? "Rejected" : "Retry", { status: error.code === "P0001" ? 400 : 500 });
  }

  if (result === "refund_needed" && paymentIntent) {
    // Same key every time, so a repeated event can never refund twice.
    const refund = await stripe.refunds.create(
      { payment_intent: paymentIntent, metadata: { reference } },
      { idempotencyKey: `refund-unavailable-${session.id}` },
    );
    const { error: saveError } = await db.from("bookings").update({ refund_sen: refund.amount }).eq("reference", reference);
    if (saveError) {
      console.error("refund done but not recorded", reference, saveError);
      return new Response("Retry", { status: 500 }); // Stripe retries; the refund itself will not repeat
    }
  }
  return new Response(String(result));
});
