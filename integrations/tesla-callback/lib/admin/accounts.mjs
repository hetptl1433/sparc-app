// SPARC accounts as SPARC Admin sees them, read from Supabase with the project's secret key (never sent to a
// browser). Needs SUPABASE_URL and SUPABASE_SECRET_KEY in Vercel; without them the Users page says so.
import { sendPush } from './apns.mjs';

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const PROJECT = /^https:\/\/[a-z0-9]{10,40}\.supabase\.co$/;

const projectURL = env => (env.SUPABASE_URL ?? '').trim().replace(/\/+$/, '');
export const accountsConfigured = env => PROJECT.test(projectURL(env)) && !!env.SUPABASE_SECRET_KEY?.trim();

function headers(env, extra = {}) {
  const key = env.SUPABASE_SECRET_KEY.trim();
  // New secret keys (sb_secret_…) go in apikey only; a legacy service_role key is a JWT and goes in both.
  const base = { apikey: key, 'Content-Type': 'application/json', Accept: 'application/json' };
  if (!key.startsWith('sb_secret_')) base.Authorization = 'Bearer ' + key;
  return { ...base, ...extra };
}

async function call(env, path, { method = 'GET', body, prefer, fetchImpl = fetch } = {}) {
  const base = projectURL(env);
  if (!accountsConfigured(env)) throw new Error('Invalid account configuration');
  const res = await fetchImpl(base + path, {
    method, redirect: 'error', headers: headers(env, prefer ? { Prefer: prefer } : {}),
    body: body === undefined ? undefined : JSON.stringify(body), signal: AbortSignal.timeout(8000),
  });
  if (!res.ok) throw Object.assign(new Error('Supabase request failed'), { status: res.status });
  const text = await res.text();
  return text ? JSON.parse(text) : null;
}

/** Every account: profile, boxes linked for remote access, iPhones (with the boxes each is paired with). */
export async function listAccounts(env, fetchImpl) {
  const rows = await call(env, '/rest/v1/rpc/admin_accounts', { method: 'POST', body: {}, fetchImpl });
  if (!Array.isArray(rows)) throw new Error('Invalid account response');
  return rows;
}

const sameDevice = id => value => String(value ?? '').toLowerCase() === id;

/** A box's verified owners: accounts the box linked itself to, with a one-time code from the owner's iPhone. */
export function verifiedOwnersOf(accounts, deviceId, link) {
  const id = String(deviceId ?? '').toLowerCase();
  if (!UUID.test(id)) return [];
  return accounts.filter(a => (a.boxes ?? []).some(b => sameDevice(id)(b.deviceId) &&
    (link === undefined || (link && sameDevice(link)(b.id)))));
}

/** Accounts whose iPhone only says it's paired with the box (and the box hasn't linked to them). The app reports
 * this itself and a box's id can be learned over Bluetooth, so it's a claim: never used for automatic alerts. */
export function claimedOwnersOf(accounts, deviceId) {
  const id = String(deviceId ?? '').toLowerCase();
  if (!UUID.test(id)) return [];
  const verified = new Set(verifiedOwnersOf(accounts, id).map(a => a.id));
  return accounts.filter(a => !verified.has(a.id) && (a.phones ?? []).some(p => (p.boxDevices ?? []).some(sameDevice(id))));
}

export async function linkedOwner(env, device, link, fetchImpl) {
  if (!UUID.test(device) || !UUID.test(link)) return null;
  const rows = await call(env, '/rest/v1/boxes?select=owner_id&id=eq.' + link + '&device_id=eq.' + device, { fetchImpl });
  return rows?.length === 1 ? rows[0].owner_id : null;
}

export function cleanNote(input) {
  // Cut by characters, not UTF-16 units, so an emoji at the limit isn't split in half (Postgres counts characters too).
  const line = (value, max) => Array.from(String(value ?? '').replace(/[\u0000-\u001f\u007f]/g, ' ').replace(/\s+/g, ' ').trim()).slice(0, max).join('').trim();
  const title = line(input.title, 80);
  const body = line(input.body, 400);
  const level = input.level === 'warning' ? 'warning' : 'info';
  return title ? { title, body: body || null, level } : null;
}

// A charging alert belongs to one opted-in installation. Older apps share the account inbox,
// so its deduplication receipt must never appear as an unread account-wide message.
export async function chargingPhone(env, userId, device, installation, fetchImpl) {
  if (!UUID.test(installation) || !UUID.test(userId)) return null;
  const rows = await call(env, '/rest/v1/phones?select=id,app_version,box_devices,push_token,push_sandbox'
    + '&user_id=eq.' + userId + '&installation=eq.' + installation + '&push_token=not.is.null', { fetchImpl });
  const phone = rows?.[0];
  if (!phone?.box_devices?.includes(device) || !/^\d+\.\d+\.\d+$/.test(phone.app_version)) return null;
  const [major, minor, patch] = phone.app_version.split('.').map(Number);
  return major > 0 || minor > 3 || (minor === 3 && patch >= 4) ? phone : null;
}

// A software update alert goes to one installation: in the box owner's account, paired with this box, with an app
// that has the Software Update screen (0.3.5 and later). The box lists the installations that want these alerts.
export async function updatePhone(env, userId, device, installation, fetchImpl) {
  if (!UUID.test(installation) || !UUID.test(userId)) return null;
  const rows = await call(env, '/rest/v1/phones?select=id,app_version,box_devices,push_token,push_sandbox'
    + '&user_id=eq.' + userId + '&installation=eq.' + installation + '&push_token=not.is.null', { fetchImpl });
  const phone = rows?.[0];
  if (!phone?.box_devices?.includes(device) || !/^\d+\.\d+\.\d+$/.test(phone.app_version)) return null;
  const [major, minor, patch] = phone.app_version.split('.').map(Number);
  return major > 0 || minor > 3 || (minor === 3 && patch >= 5) ? phone : null;
}

/** Account messages go to all registered phones. A charging alert has a single verified recipient. */
export async function notify(env, { id, expires, recipient, userId, boxDevice = null, title, body = null, level = 'info', source = 'admin', data }, fetchImpl, deliver = sendPush) {
  if (!UUID.test(String(userId))) throw new Error('No such account.');
  const device = boxDevice && UUID.test(String(boxDevice)) ? String(boxDevice).toLowerCase() : null;
  try {
    await call(env, '/rest/v1/notifications', {
      method: 'POST', prefer: 'return=minimal', fetchImpl,
      body: { id, user_id: userId, box_device: device, title, body, level, source,
        read_at: recipient ? new Date().toISOString() : undefined },
    });
  } catch (error) {
    if (id && error.status === 409) return { saved: true, pushed: 0 };
    throw error;
  }
  // The note is saved now; a failed lookup only means no buzz (throwing here would invite a duplicate resend).
  const phones = recipient ? [recipient] : await call(env, `/rest/v1/phones?select=id,push_token,push_sandbox&user_id=eq.${userId}&push_token=not.is.null`, { fetchImpl })
    .catch(() => []);
  let sent = 0;
  for (const phone of phones ?? []) {
    const result = await deliver(env, { token: phone.push_token, sandbox: phone.push_sandbox, title, body, level, expires, data });
    if (result === 'sent') sent += 1;
    if (recipient && result !== 'sent') {
      // Release the claim so a subsequent Pi retry can pick up a recovered provider or token.
      await call(env, '/rest/v1/notifications?id=eq.' + id + '&user_id=eq.' + userId,
        { method: 'DELETE', prefer: 'return=minimal', fetchImpl });
    }
    // Apple says this token is dead (app deleted, or alerts turned off for good).
    if (result === 'gone') {
      await call(env, `/rest/v1/phones?id=eq.${phone.id}`, { method: 'PATCH', prefer: 'return=minimal', body: { push_token: null }, fetchImpl })
        .catch(() => {});
    }
  }
  return { saved: !recipient || sent > 0, pushed: sent, phones: (phones ?? []).length };
}

// Box log events worth telling the owner about, with the words the owner sees.
const AUTO = [
  [/^charge_start_failed$/, 'Charging didn’t start', 'SPARC couldn’t start charging your car.'],
  [/^charge_stop_failed$/, 'Charging didn’t stop', 'SPARC couldn’t stop charging your car.'],
  [/^tesla.*(auth|token).*fail|tesla_signed_out/, 'Sign in to Tesla again', 'SPARC can’t reach your Tesla until you sign in.'],
  [/_failed$|error/, 'SPARC needs a look', null],
];

/** New problems in a box report (not seen in the saved page), as notifications for the owner. */
export function newProblems(saved, report) {
  const seen = new Set((saved?.log ?? []).map(e => e.at + '|' + e.event + '|' + e.detail));
  const out = [];
  for (const e of report.log ?? []) {
    if (seen.has(e.at + '|' + e.event + '|' + e.detail)) continue;
    const rule = AUTO.find(([pattern]) => pattern.test(e.event));
    if (!rule) continue;
    out.push({ title: rule[1], body: rule[2] ?? (e.detail ? String(e.detail).slice(0, 200) : 'Open SPARC to check your box.'), level: 'warning' });
  }
  const oldError = saved?.status?.tesla?.error ?? null, newError = report.status?.tesla?.error ?? null;
  if (newError && newError !== oldError) {
    out.push({ title: 'Tesla needs attention', body: String(newError).slice(0, 200), level: 'warning' });
  }
  return out;
}
