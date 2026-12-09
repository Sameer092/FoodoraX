import Stripe from 'https://esm.sh/stripe@14.21.0?target=deno';
import { serve } from 'https://deno.land/std@0.177.0/http/server.ts';
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';

// Creates a Stripe PaymentIntent for one of the caller's own orders.
// The request carries only { orderId }. The amount is read from the order
// in the database, never from the request, so the caller cannot choose
// what they pay. Not called by the mobile app yet (see README, Payments).

const stripe = new Stripe(Deno.env.get('STRIPE_SECRET_KEY') ?? '', {
  apiVersion: '2023-10-16',
  httpClient: Stripe.createFetchHttpClient(),
});

const CURRENCY = 'usd';

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } });

serve(async (req) => {
  if (req.method !== 'POST') return json({ error: 'Method not allowed' }, 405);

  const authorization = req.headers.get('Authorization');
  if (!authorization) return json({ error: 'Unauthorized' }, 401);

  // A client that acts as the caller: row level security applies.
  const supabase = createClient(
    Deno.env.get('SUPABASE_URL') ?? '',
    Deno.env.get('SUPABASE_ANON_KEY') ?? '',
    { global: { headers: { Authorization: authorization } } },
  );

  const { data: { user }, error: authError } = await supabase.auth.getUser();
  if (authError || !user) return json({ error: 'Unauthorized' }, 401);

  let orderId: unknown;
  try {
    ({ orderId } = await req.json());
  } catch {
    return json({ error: 'Invalid JSON' }, 400);
  }
  if (typeof orderId !== 'string') return json({ error: 'orderId is required' }, 400);

  const { data: order } = await supabase
    .from('orders')
    .select('id, customer_id, total_amount, status, payment_method, payment_status')
    .eq('id', orderId)
    .maybeSingle();

  if (!order || order.customer_id !== user.id) return json({ error: 'Order not found' }, 404);
  if (order.payment_method === 'cash') return json({ error: 'This order is paid in cash' }, 400);
  if (order.payment_status !== 'pending' || ['cancelled', 'refunded'].includes(order.status)) {
    return json({ error: 'This order cannot be paid' }, 400);
  }

  const amount = Math.round(Number(order.total_amount) * 100);
  if (!Number.isFinite(amount) || amount <= 0) return json({ error: 'Nothing to pay' }, 400);

  try {
    const { data: profile } = await supabase.from('users').select('email, full_name').eq('id', user.id).single();

    const existing = await stripe.customers.search({ query: `metadata['supabase_uid']:'${user.id}'`, limit: 1 });
    const customerId = existing.data.length > 0
      ? existing.data[0].id
      : (await stripe.customers.create({
        email: profile?.email,
        name: profile?.full_name,
        metadata: { supabase_uid: user.id },
      })).id;

    const ephemeralKey = await stripe.ephemeralKeys.create({ customer: customerId }, { apiVersion: '2023-10-16' });

    const paymentIntent = await stripe.paymentIntents.create(
      {
        amount,
        currency: CURRENCY,
        customer: customerId,
        automatic_payment_methods: { enabled: true },
        metadata: { order_id: order.id, supabase_uid: user.id },
      },
      // The same order never creates two charges.
      { idempotencyKey: `order-${order.id}` },
    );

    return json({
      paymentIntent: paymentIntent.client_secret,
      ephemeralKey: ephemeralKey.secret,
      customer: customerId,
      publishableKey: Deno.env.get('STRIPE_PUBLISHABLE_KEY'),
    });
  } catch {
    // Stripe errors can carry account details; do not pass them on.
    return json({ error: 'Payment could not be started' }, 502);
  }
});
