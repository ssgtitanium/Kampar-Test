// Shared code for the staff admin pages (/admin). Staff sign in with Supabase Auth; Row Level Security and the
// database functions decide what a signed-in staff member can read and change.
import { createClient, type User } from '@supabase/supabase-js';
import { SUPABASE_URL, KEY, ringgit } from './booking-api';

export const sb = createClient(SUPABASE_URL, KEY, { auth: { persistSession: true, autoRefreshToken: true } });
export const rm = ringgit;
export const FUNCTIONS_URL = `${SUPABASE_URL}/functions/v1`;

// The layout and each page wait for the same check, so it runs once per page load.
let checked: Promise<User> | undefined;
export const staffReady = () => (checked ??= requireStaff());

// Sends anyone who is not signed in as staff to the login page. Resolves with the staff user.
async function requireStaff(): Promise<User> {
  const { data: { session } } = await sb.auth.getSession();
  if (!session) {
    location.replace(`/admin/login.html?next=${encodeURIComponent(location.pathname + location.search)}`);
    return new Promise(() => {});
  }
  const { data } = await sb.from('admin_users').select('user_id').eq('user_id', session.user.id).maybeSingle();
  if (!data) {
    await sb.auth.signOut();
    location.replace('/admin/login.html?denied=1');
    return new Promise(() => {});
  }
  return session.user;
}

// ---------- Dates: always the hotel's calendar (Asia/Kuala_Lumpur), never the computer's
export const today = () => new Intl.DateTimeFormat('en-CA', { timeZone: 'Asia/Kuala_Lumpur' }).format(new Date());
export const addDays = (d: string, n: number) => {
  const t = new Date(d + 'T00:00:00Z');
  t.setUTCDate(t.getUTCDate() + n);
  return t.toISOString().slice(0, 10);
};
export const nightsBetween = (a: string, b: string) => Math.round((Date.parse(b) - Date.parse(a)) / 864e5);
export const fmtDate = (d: string, opts: Intl.DateTimeFormatOptions = { weekday: 'short', day: 'numeric', month: 'short', year: 'numeric' }) =>
  new Date(d + 'T00:00:00Z').toLocaleDateString('en-MY', { ...opts, timeZone: 'UTC' });
export const fmtTime = (ts: string) =>
  new Date(ts).toLocaleString('en-MY', { day: 'numeric', month: 'short', hour: 'numeric', minute: '2-digit', timeZone: 'Asia/Kuala_Lumpur' });

// ---------- Booking status as staff read it
export const STATUS: Record<string, { label: string; cls: string }> = {
  pending_payment: { label: 'Awaiting payment', cls: 'st-wait' },
  confirmed: { label: 'Confirmed', cls: 'st-ok' },
  checked_in: { label: 'In house', cls: 'st-in' },
  checked_out: { label: 'Checked out', cls: 'st-done' },
  cancelled: { label: 'Cancelled', cls: 'st-bad' },
  no_show: { label: 'No-show', cls: 'st-bad' },
  expired: { label: 'Expired, unpaid', cls: 'st-done' },
};
// A payment hold that ran out is shown as expired even before anyone tidies the row.
export const statusOf = (b: { status: string; hold_expires_at?: string | null }) =>
  b.status === 'pending_payment' && b.hold_expires_at && Date.parse(b.hold_expires_at) <= Date.now() ? 'expired' : b.status;
export const badge = (b: { status: string; hold_expires_at?: string | null }) => {
  const s = STATUS[statusOf(b)];
  return `<span class="badge ${s.cls}">${s.label}</span>`;
};
export const PLAN: Record<string, string> = { room_only: 'Room Only', package: 'Breakfast Package' };
export const SOURCE: Record<string, string> = { website: 'Website', phone: 'Phone', walk_in: 'Walk-in' };

export const esc = (s: unknown) =>
  String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]!));

// Search text for PostgREST or() filters: drop the characters that filter syntax uses.
export function searchFilter(q: string) {
  const t = q.replace(/[,()%*\\:"]/g, ' ').trim();
  if (t.length < 2) return null;
  const parts = [`reference.ilike.%${t}%`, `full_name.ilike.%${t}%`, `email.ilike.%${t}%`];
  // Phone numbers match on digits, and "012..." also finds "+6012...".
  const digits = t.replace(/\D/g, '').replace(/^0/, '');
  if (digits.length >= 4) parts.push(`phone_digits.ilike.%${digits}%`);
  return parts.join(',');
}

// ---------- Messages
export function toast(msg: string, kind: 'ok' | 'err' = 'ok') {
  const box = document.getElementById('toasts');
  if (!box) return alert(msg);
  const el = document.createElement('div');
  el.className = `toast toast-${kind}`;
  el.setAttribute('role', kind === 'err' ? 'alert' : 'status');
  el.textContent = msg;
  box.append(el);
  setTimeout(() => el.remove(), kind === 'err' ? 8000 : 4000);
}
// Database checks raise plain-language messages; show those, and a general message for anything else.
export const errText = (e: any) =>
  e?.code === 'P0001' || e?.code === '23P01' ? e.message
  : e?.code === '42501' ? 'You do not have permission to do that.'
  : e?.message?.includes('Failed to fetch') ? 'No connection. Check the internet and try again.'
  : 'Something went wrong. Please try again.';

// Runs a database call and shows its error. Returns null only if it failed (true for calls that return nothing).
export async function run<T>(p: PromiseLike<{ data: T; error: any }>, okMsg?: string): Promise<T | true | null> {
  const { data, error } = await p;
  if (error) {
    console.error(error);
    toast(errText(error), 'err');
    return null;
  }
  if (okMsg) toast(okMsg);
  return data ?? true;
}

// Calls a staff Edge Function with the signed-in session.
export async function callFunction(name: string, body: unknown) {
  const { data: { session } } = await sb.auth.getSession();
  const res = await fetch(`${FUNCTIONS_URL}/${name}`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${session?.access_token ?? ''}` },
    body: JSON.stringify(body),
  });
  const data = await res.json().catch(() => null);
  if (!res.ok) throw new Error(data?.error ?? 'Something went wrong. Please try again.');
  return data;
}

// Turns "123.45" typed by staff into sen. Returns null if it is not a valid amount.
export const toSen = (v: string) => {
  const t = v.replace(/[^\d.]/g, '');
  if (!/^\d+(\.\d{1,2})?$/.test(t)) return null;
  return Math.round(Number(t) * 100);
};
export const toRM = (sen: number) => (sen / 100).toFixed(2);
