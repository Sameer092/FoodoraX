import { serve } from 'https://deno.land/std@0.177.0/http/server.ts';
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';

// Server-to-server only. This function writes with the service role key, so
// it must not be callable with the public anon key or a user's token: the
// caller has to present the service role key itself. Order notifications do
// not use it; they are written by the notify_order_events() database
// trigger. Use this for pushes sent from your own backend or a cron job.

interface NotificationPayload {
  userId: string;
  type: string;
  title: string;
  body: string;
  data?: Record<string, unknown>;
}

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } });

serve(async (req) => {
  if (req.method !== 'POST') return json({ error: 'Method not allowed' }, 405);

  const serviceKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? '';
  const presented = (req.headers.get('Authorization') ?? '').replace(/^Bearer\s+/i, '');
  if (!serviceKey || presented !== serviceKey) return json({ error: 'Forbidden' }, 403);

  let payload: NotificationPayload;
  try {
    payload = await req.json();
  } catch {
    return json({ error: 'Invalid JSON' }, 400);
  }

  const { userId, type, title, body, data } = payload;
  if (
    typeof userId !== 'string' || typeof type !== 'string' ||
    typeof title !== 'string' || typeof body !== 'string' ||
    title.length === 0 || title.length > 120 || body.length === 0 || body.length > 500
  ) {
    return json({ error: 'userId, type, title (max 120) and body (max 500) are required' }, 400);
  }

  const supabase = createClient(Deno.env.get('SUPABASE_URL') ?? '', serviceKey);

  const { error: insertError } = await supabase.from('notifications').insert({
    user_id: userId,
    type,
    title,
    body,
    data: data ?? null,
    sent_at: new Date().toISOString(),
  });
  if (insertError) return json({ error: 'Could not store the notification' }, 400);

  const { data: user } = await supabase.from('users').select('push_token').eq('id', userId).single();

  if (user?.push_token) {
    await fetch('https://exp.host/--/api/v2/push/send', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        to: user.push_token,
        sound: 'default',
        title,
        body,
        data: data ?? {},
        priority: 'high',
      }),
    });
  }

  return json({ success: true });
});
