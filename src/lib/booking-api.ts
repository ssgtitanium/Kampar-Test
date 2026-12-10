// Browser calls to the booking backend (Supabase project Kampar-Test).
// The publishable key is public by design: Row Level Security and the database functions decide what it can do.
export const SUPABASE_URL = 'https://bwanrhokjspfhfcijlaq.supabase.co';
export const KEY = 'sb_publishable_PT8J7kCeHX7v6SVRipq6EQ_2av6fdRy';

async function call(path: string, body?: unknown) {
  const res = await fetch(`${SUPABASE_URL}${path}`, {
    method: body === undefined ? 'GET' : 'POST',
    headers: { apikey: KEY, 'Content-Type': 'application/json' },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const data = await res.json().catch(() => null);
  // Database checks raise messages written for guests; anything else gets a generic message.
  if (!res.ok) throw new Error(data?.code === 'P0001' && data.message ? data.message : 'Something went wrong. Please try again or call us.');
  return data;
}

export const rpc = (fn: string, args: Record<string, unknown>) => call(`/rest/v1/rpc/${fn}`, args);
export const select = (table: string, query: string) => call(`/rest/v1/${table}?${query}`);

export async function createBooking(payload: unknown): Promise<{ url: string; reference: string }> {
  const res = await fetch(`${SUPABASE_URL}/functions/v1/create-booking`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(payload),
  });
  const data = await res.json().catch(() => null);
  if (!res.ok || !data?.url) throw new Error(data?.error ?? 'Online booking is unavailable right now. Please try again or call us.');
  return data;
}

export const ringgit = (sen: number) =>
  'RM ' + (sen / 100).toLocaleString('en-MY', { minimumFractionDigits: 2, maximumFractionDigits: 2 });
