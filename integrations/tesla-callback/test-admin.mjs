// SPARC Admin checks: node --test test-admin.mjs
import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createHandler } from './api/admin.js';
import { memoryStore, paths } from './lib/admin/store.mjs';
import { merge, readReport } from './lib/admin/ingest.mjs';
import { nights } from './lib/admin/nights.mjs';
import { keyHash } from './lib/admin/auth.mjs';
import { claimedOwnersOf, cleanNote, verifiedOwnersOf } from './lib/admin/accounts.mjs';

const env = { SPARC_ADMIN_PASSWORD: 'test-login-only-296' };
const NOW = Date.parse('2026-12-14T15:00:00Z');
const BOX = 'aee2bb93-ee06-4c3d-b634-194fecb521e4';
const KEY = 'k'.repeat(43);

function report(extra = {}) {
  return {
    schema: 3, remoteBoxId: '0d1e2f3a-4b5c-4d6e-8f70-8192a3b4c5d6', sentAt: '2026-12-14T14:59:00Z',
    box: { id: BOX, name: 'Garage <b>box</b>', host: 'sparc-zero2w', version: 'abc1234', uptimeS: 3600, tempC: 45 },
    wifi: { connected: true, ssid: 'Home' },
    tesla: { configured: true, authorized: true, status: 'connected', vehicleName: 'CYR', commandsReady: true, keyPaired: true, error: null },
    car: { state: 'charging', batteryPercent: 64, targetPercent: 80, powerKW: 7.2, pluggedIn: true, asleep: false, checkedAt: '2026-12-14T14:50:00Z' },
    log: [{ at: '2026-12-14T08:20:00.123456+00:00', event: 'charge_start', detail: 'at 62% <script>alert(1)</script>', night: null },
      { at: '2026-12-14T09:00:00Z', event: 'charge_stop_failed', detail: 'car asleep' }],
    journal: [{ at: '2026-12-14T09:01:00Z', unit: 'sparc-controller.service', priority: 3, message: 'ComEd timed out' }],
    sessions: [{ id: '7c1f0a52-6a8e-4c56-9d55-6a1c1f1d0a01', start: '2026-12-14T08:20:00Z', end: null, status: 'active',
      initialBatteryPercent: 62, batteryPercent: 64, energyKWh: 1.5, costUSD: 0.04 }],
    ...extra,
  };
}

function call(handler, { method = 'GET', url = '/sparc/admin', headers = {}, body } = {}) {
  return new Promise(resolve => {
    const res = {
      statusCode: 200, headers: {}, body: '',
      setHeader(k, v) { this.headers[k.toLowerCase()] = v; },
      status(code) { this.statusCode = code; return this; },
      send(v) { this.body = v; resolve(this); return this; },
      json(v) { this.body = v; resolve(this); return this; },
      end(v) { if (v !== undefined) this.body = v; resolve(this); return this; },
    };
    handler({ method, url, headers: { host: 'sparc.ipodeskai.com', ...headers }, body }, res);
  });
}
const setup = () => {
  const store = memoryStore();
  return { store, handler: createHandler({ openStore: async () => store, env, now: () => NOW, pause: async () => {} }) };
};
async function signIn(handler, password = 'test-login-only-296') {
  const res = await call(handler, { method: 'POST', url: '/sparc/admin/login', headers: { 'sec-fetch-site': 'same-origin' }, body: { user: 'sparc', password } });
  return res.headers['set-cookie']?.split(';')[0];
}
const upload = (handler, body, key = KEY) => call(handler, { method: 'POST', url: '/sparc/admin/report',
  headers: { authorization: 'Bearer ' + key, 'content-type': 'application/json' }, body });

test('sign in shows a form, rejects a wrong password and accepts the right one', async () => {
  const { handler } = setup();
  const page = await call(handler);
  assert.equal(page.statusCode, 200);
  assert.match(page.body, /<form class="login-card" method="post"/);
  assert.equal(await signIn(handler, 'nope'), undefined);
  const cookie = await signIn(handler);
  assert.match(cookie, /^sparc_admin=\d{13}\./);
  const dash = await call(handler, { headers: { cookie } });
  assert.match(dash.body, /No boxes yet/);
  assert.match(dash.headers['content-security-policy'], /script-src 'self'/);
  const forged = cookie.replace(/.$/, c => (c === 'A' ? 'B' : 'A'));
  assert.match((await call(handler, { headers: { cookie: forged } })).body, /login-card/);
  // Changing the password signs everyone out.
  const other = createHandler({ openStore: async () => memoryStore(), env: { SPARC_ADMIN_PASSWORD: 'new' }, now: () => NOW });
  assert.match((await call(other, { headers: { cookie } })).body, /login-card/);
});

test('a new box waits until added, then its reports show', async () => {
  const { store, handler } = setup();
  assert.equal((await upload(handler, report(), 'short')).statusCode, 401);
  assert.equal((await upload(handler, { schema: 2 })).statusCode, 400);
  const first = await upload(handler, report());
  assert.equal(first.statusCode, 202);
  const writes = store.writes;
  await upload(handler, report());
  assert.equal(store.writes, writes, 'an unchanged pending box writes nothing');

  const cookie = await signIn(handler);
  const dash = await call(handler, { headers: { cookie } });
  assert.match(dash.body, /New box wants to report: Garage &lt;b&gt;box&lt;\/b&gt;/);
  const keyHash = (await store.read(paths.pending)).pending[0].keyHash;

  assert.equal((await call(handler, { method: 'POST', url: '/sparc/admin/boxes', headers: { cookie, 'sec-fetch-site': 'cross-site' },
    body: { action: 'approve', key: keyHash } })).statusCode, 403);
  const added = await call(handler, { method: 'POST', url: '/sparc/admin/boxes', headers: { cookie, 'sec-fetch-site': 'same-origin' },
    body: { action: 'approve', key: keyHash } });
  assert.equal(added.statusCode, 303);
  assert.equal((await store.read(paths.pending)).pending.length, 0);

  const saved = await upload(handler, report({ log: [{ at: '2026-12-14T10:00:00Z', event: 'unplugged', detail: 'at 80%' }] }));
  assert.equal(saved.statusCode, 200);
  const doc = await store.read(paths.box(BOX));
  assert.equal(doc.log.length, 3, 'logs merge across uploads');
  assert.equal(doc.log[0].event, 'unplugged');

  const page = await call(handler, { headers: { cookie } });
  assert.match(page.body, /Started charging/);
  assert.match(page.body, /Charge stop failed/);
  assert.match(page.body, /64<small>%/);
  assert.doesNotMatch(page.body, /<script>alert/);
  const system = await call(handler, { url: '/sparc/admin?tab=system', headers: { cookie } });
  assert.match(system.body, /ComEd timed out/);
  const raw = await call(handler, { url: '/sparc/admin/box.json?box=' + BOX, headers: { cookie } });
  assert.equal(JSON.parse(raw.body).id, BOX);

  // Another key can't write as this box.
  assert.equal((await upload(handler, report(), 'z'.repeat(43))).statusCode, 202);
  assert.equal((await store.read(paths.box(BOX))).uploads, 2);
});

test('rename and remove', async () => {
  const { store, handler } = setup();
  await upload(handler, report());
  const cookie = await signIn(handler);
  const key = (await store.read(paths.pending)).pending[0].keyHash;
  const post = body => call(handler, { method: 'POST', url: '/sparc/admin/boxes', headers: { cookie, 'sec-fetch-site': 'same-origin' }, body });
  await post({ action: 'approve', key });
  await post({ action: 'rename', id: BOX, name: '  Ioan’s box ' });
  assert.equal((await store.read(paths.boxes)).boxes[0].name, 'Ioan’s box');
  await post({ action: 'remove', id: BOX });
  assert.deepEqual((await store.read(paths.boxes)).boxes, []);
  assert.equal(await store.read(paths.box(BOX)), null);
});

test('reports are rebuilt: bounded, trimmed, unknown fields dropped', () => {
  const clean = readReport(report({ extra: 'x', car: { batteryPercent: 140, state: 'charging', hack: 1 },
    log: [{ at: 'yesterday', event: 'x' }, { at: '2026-12-14T09:00:00Z', event: 'a b' }, { at: '2026-12-14T09:00:00Z', event: 'ok', detail: 'x'.repeat(900) }] }), NOW);
  assert.equal(clean.extra, undefined);
  assert.equal(clean.status.car.batteryPercent, null);
  assert.equal(clean.status.car.hack, undefined);
  assert.equal(clean.log.length, 1);
  assert.equal(clean.log[0].detail.length, 400);
  assert.throws(() => readReport(report({ box: { id: 'not-a-uuid' } }), NOW));
});

test('a night is priced hour by hour and compared with charging at plug-in', async () => {
  const hour = h => new Date(Date.UTC(2026, 11, 14, h)).toISOString();
  const prices = [0, 1, 2, 3, 4, 5].map(h => ({ at: hour(h), cents: 10, status: 'settled' }))
    .concat([6, 7, 8].map(h => ({ at: hour(h), cents: 2, status: 'settled' })));
  const session = { id: '7c1f0a52-6a8e-4c56-9d55-6a1c1f1d0a09', start: hour(6), end: hour(8), status: 'complete', endReason: 'limit_reached',
    initialBatteryPercent: 60, batteryPercent: 80, targetBatteryPercent: 80, energyKWh: 14.4, costUSD: 0.288, costFinal: true,
    hours: { [hour(6)]: 7.2, [hour(7)]: 7.2 },
    readings: [6, 6.5, 7, 7.5].map(h => ({ at: new Date(Date.UTC(2026, 11, 14, 0, h * 60)).toISOString(), state: 'charging', batteryPercent: 60 + (h - 6) * 10, powerKW: 7.2 })) };
  const raw = report({ sessions: [session], prices, log: [{ at: hour(0), event: 'plugged_in', detail: 'plugged in at 60%' }],
    plan: { start: hour(0), end: hour(13), intervals: [{ start: hour(6), end: hour(8) }] } });
  const doc = merge(null, readReport(raw, NOW), '2026-12-14T14:00:00Z');
  const [n] = nights(doc);
  assert.equal(n.night, '2026-12-13');
  assert.equal(n.cost, 0.288);
  assert.ok(Math.abs(n.baseline - 1.44) < 1e-9, 'same 14.4 kWh at 7.2 kW from 6 PM, at 10¢');
  assert.ok(Math.abs(n.saved - 1.152) < 1e-9);
  assert.ok(Math.abs(n.percent - 0.8) < 1e-9);
  assert.equal(n.ready, Date.parse(hour(13)));

  for (const extra of [{ energyPartial: true }, { costFinal: false }, { end: null }]) {
    assert.equal(nights({ ...doc, sessions: [{ ...doc.sessions[0], ...extra }] })[0].saved, null);
  }
  const forecast = { ...doc.prices, [hour(0)]: { c: 10, s: 'dayAhead' } };
  assert.equal(nights({ ...doc, prices: forecast })[0].saved, null);
  assert.equal(nights({ ...doc, log: [...doc.log, { at: hour(7), event: 'plugged_in' }] })[0].saved, null);
  // A later upload with a settled price keeps it; a provisional one doesn't overwrite it.
  const bare = { ...session, hours: undefined, readings: undefined };
  const again = merge(doc, readReport(report({ sessions: [bare], prices: [{ at: hour(6), cents: 99, status: 'current' }] }), NOW), '2026-12-14T14:30:00Z');
  assert.equal(again.prices[hour(6)].c, 2);
  assert.equal(again.sessions.find(s => s.id === session.id).readings.length, 4, 'details survive an upload without them');

  const { store, handler } = setup();
  await store.write(paths.boxes, { boxes: [{ id: BOX, name: 'Garage', keyHash: 'x' }] });
  await store.write(paths.box(BOX), doc);
  const cookie = await signIn(handler);
  const dash = await call(handler, { headers: { cookie } });
  assert.match(dash.body, /href="\/sparc\/admin\?box=[^"]+&amp;night=2026-12-13"/);
  const page = await call(handler, { url: `/sparc/admin?box=${BOX}&night=2026-12-13`, headers: { cookie } });
  assert.match(page.body, /When it charged/);
  assert.match(page.body, /\$1\.15/);
  assert.match(page.body, /80% less than/);
  assert.match(page.body, /Plugged in 6:00 PM/);
  assert.match(page.body, /Ready by 7:00 AM/);
  assert.match(page.body, /class="b-charged"/);
  const none = await call(handler, { url: `/sparc/admin?box=${BOX}&night=2026-11-01`, headers: { cookie } });
  assert.match(none.body, /No charging that night/);
});


// SPARC accounts and notifications ---------------------------------------------------------------------
const SUPA = { ...env, SUPABASE_URL: 'https://abcdefghijklmnop.supabase.co', SUPABASE_SECRET_KEY: 'sb_secret_test' };
const MAYA = '5b0c2d1e-3f4a-4b5c-8d6e-7f8091a2b3c4';
const SAM = '6c1d3e2f-4a5b-4c6d-9e7f-8091a2b3c4d5';
const EVE = '7d2e4f3a-5b6c-4d7e-af80-91a2b3c4d5e6';
// Only Eve's iPhone says it's paired with BOX (self-reported; the box never linked to her).
const claimer = { id: EVE, email: 'eve@example.com', createdAt: '2026-12-12T12:00:00Z', lastSignInAt: '2026-12-14T12:00:00Z',
  name: 'Eve', phone: null, boxes: [], phones: [{ name: 'iPhone', appVersion: '0.3.2', lastSeen: '2026-12-14T12:00:00Z', alerts: true, boxDevices: [BOX] }], unread: 0 };
const accountList = () => [
  { id: MAYA, email: 'maya@example.com', createdAt: '2026-12-01T12:00:00Z', lastSignInAt: '2026-12-14T13:00:00Z',
    name: 'Maya <img src=x onerror=alert(1)>', phone: '+1 312 555 0142',
    boxes: [{ id: '0d1e2f3a-4b5c-4d6e-8f70-8192a3b4c5d6', deviceId: BOX, name: 'Garage', lastSeen: '2026-12-14T14:55:00Z' }],
    phones: [{ name: 'Maya’s iPhone', appVersion: '0.3.2', lastSeen: '2026-12-14T14:30:00Z', alerts: true, boxDevices: [BOX.toUpperCase()] }],
    unread: 2 },
  { id: SAM, email: 'sam@example.com', createdAt: '2026-12-10T12:00:00Z', lastSignInAt: null, name: null, phone: null,
    boxes: [], phones: [], unread: 0 },
];
// A pretend Supabase that records what SPARC Admin asks of it.
function fakeSupabase({ accounts = accountList(), fail = false } = {}) {
  const calls = [];
  const fetchImpl = async (url, init = {}) => {
    const u = new URL(url);
    calls.push({ path: u.pathname, search: u.search, method: init.method ?? 'GET', headers: init.headers, body: init.body ? JSON.parse(init.body) : undefined });
    if (fail) throw new Error('network down');
    if (u.pathname === '/rest/v1/rpc/admin_accounts') return new Response(JSON.stringify(accounts), { status: 200 });
    if (u.pathname === '/rest/v1/notifications') return new Response(null, { status: 201 });
    if (u.pathname === '/rest/v1/phones') return new Response('[]', { status: 200 });
    return new Response('{}', { status: 404 });
  };
  return { calls, fetchImpl, notes: () => calls.filter(c => c.path === '/rest/v1/notifications') };
}
function setupAccounts({ envOverride = SUPA, supabase = fakeSupabase(), store = memoryStore(), clock = { now: NOW } } = {}) {
  const handler = createHandler({ openStore: async () => store, env: envOverride, now: () => clock.now, pause: async () => {}, fetchImpl: supabase.fetchImpl });
  return { handler, store, supabase, clock };
}
const post = (handler, url, cookie, body, site = 'same-origin') => call(handler, { method: 'POST', url, headers: { cookie, 'sec-fetch-site': site }, body });
async function knownBox(store, raw = report()) {
  await store.write(paths.boxes, { boxes: [{ id: BOX, name: 'Garage', keyHash: keyHash(KEY) }] });
  await store.write(paths.box(BOX), merge(null, readReport(raw, NOW), '2026-12-14T14:00:00Z'));
}

test('the users page needs sign-in and says when accounts are not set up', async () => {
  const { handler, supabase } = setupAccounts({ envOverride: env });
  const page = await call(handler, { url: '/sparc/admin/users' });
  assert.match(page.body, /login-card/);
  assert.equal((await call(handler, { method: 'POST', url: '/sparc/admin/notify', body: { user: MAYA, title: 'Hi' } })).statusCode, 401);
  assert.equal((await call(handler, { method: 'POST', url: '/sparc/admin/settings', body: { autoNotify: '1' } })).statusCode, 401);
  const cookie = await signIn(handler);
  const users = await call(handler, { url: '/sparc/admin/users', headers: { cookie } });
  assert.equal(users.statusCode, 200);
  assert.match(users.body, /SUPABASE_URL and SUPABASE_SECRET_KEY/);
  assert.match(users.body, /class="toplink" href="\/sparc\/admin\/users" aria-current="page"/);
  assert.equal(supabase.calls.length, 0);
  // Without accounts set up, the box page shows no owner line at all.
  const store = memoryStore();
  await knownBox(store);
  const plain = setupAccounts({ envOverride: env, store });
  const dash = await call(plain.handler, { headers: { cookie: await signIn(plain.handler) } });
  assert.doesNotMatch(dash.body, /class="owners"|No account/);
});

test('the users page lists accounts, escaped, with their devices and a notification form', async () => {
  const { handler, store, supabase } = setupAccounts();
  await knownBox(store);
  const cookie = await signIn(handler);
  const page = await call(handler, { url: '/sparc/admin/users', headers: { cookie } });
  assert.equal(page.statusCode, 200);
  assert.equal(supabase.calls[0].path, '/rest/v1/rpc/admin_accounts');
  assert.equal(supabase.calls[0].headers.apikey, 'sb_secret_test');
  assert.equal(supabase.calls[0].headers.Authorization, undefined, 'a new secret key is not a JWT');
  assert.match(page.body, /Maya &lt;img src=x onerror=alert\(1\)&gt;/);
  assert.doesNotMatch(page.body, /<img src=x/);
  assert.match(page.body, /No name/);
  assert.match(page.body, /1 box · 1 iPhone/, 'a box linked and paired counts once');
  const claims = setupAccounts({ store, supabase: fakeSupabase({ accounts: [claimer] }) });
  const claimPage = await call(claims.handler, { url: '/sparc/admin/users', headers: { cookie: await signIn(claims.handler) } });
  assert.match(claimPage.body, /0 boxes \(\+1 not verified\) · 1 iPhone/);
  assert.match(claimPage.body, /Garage<\/a><\/b><span><span class="unverified">Paired iPhone · not verified/);
  assert.match(claimPage.body, /<span>Boxes<\/span><b>0<\/b>/, 'only linked boxes count');
  assert.match(page.body, /No devices/);
  assert.match(page.body, /Not signed in/);
  assert.match(page.body, /2 unread/);
  assert.match(page.body, /Alerts on/);
  assert.match(page.body, /href="\/sparc\/admin\?box=aee2bb93[^"]*">Garage<\/a>/);
  assert.match(page.body, /<span>Accounts<\/span><b>2<\/b>/);
  assert.match(page.body, /action="\/sparc\/admin\/notify"/);
  assert.match(page.body, new RegExp(`name="user" value="${MAYA}"`));
  assert.match(page.body, /In-app only/);
  assert.match(page.body, /name="autoNotify" value="1">/, 'automatic alerts start off');
  const withPush = setupAccounts({ envOverride: { ...SUPA, APNS_KEY: 'x', APNS_KEY_ID: 'ABCDEFGHIJ', APNS_TEAM_ID: 'ABCDEFGHIJ' } });
  const pushed = await call(withPush.handler, { url: '/sparc/admin/users', headers: { cookie: await signIn(withPush.handler) } });
  assert.doesNotMatch(pushed.body, /In-app only/);
  assert.match(pushed.body, /Push on/);
  // Supabase down: the page says so instead of failing.
  const down = setupAccounts({ supabase: fakeSupabase({ fail: true }) });
  const broken = await call(down.handler, { url: '/sparc/admin/users', headers: { cookie: await signIn(down.handler) } });
  assert.equal(broken.statusCode, 200);
  assert.match(broken.body, /Couldn’t load accounts/);
  const none = setupAccounts({ supabase: fakeSupabase({ accounts: [] }) });
  assert.match((await call(none.handler, { url: '/sparc/admin/users', headers: { cookie: await signIn(none.handler) } })).body, /No users yet/);
});

test('notify checks its input and origin, saves the note in Supabase and goes back', async () => {
  const { handler, supabase } = setupAccounts();
  const cookie = await signIn(handler);
  const send = (body, site) => post(handler, '/sparc/admin/notify', cookie, body, site);
  assert.equal((await send({ user: MAYA, title: 'Hi' }, 'cross-site')).statusCode, 403);
  assert.equal((await call(handler, { url: '/sparc/admin/notify', headers: { cookie } })).statusCode, 403);
  const bad = await send({ user: 'not-a-uuid', title: 'Hi', back: '/sparc/admin/users' });
  assert.equal(bad.statusCode, 303);
  assert.equal(bad.headers.location, '/sparc/admin/users?error=1');
  assert.equal((await send({ user: MAYA, title: '   ' })).headers.location, '/sparc/admin/users?error=1');
  assert.equal(supabase.notes().length, 0);

  const ok = await send({ user: MAYA.toUpperCase(), title: ' Check\nthe   plug ', body: 'x'.repeat(500), level: 'warning', box: BOX, back: `/sparc/admin?box=${BOX}&sent=1` });
  assert.equal(ok.statusCode, 303);
  assert.equal(ok.headers.location, `/sparc/admin?box=${BOX}&sent=1&pushed=0`);
  const [note] = supabase.notes();
  assert.equal(note.method, 'POST');
  assert.equal(note.headers.Prefer, 'return=minimal');
  assert.deepEqual(note.body, { user_id: MAYA, box_device: BOX, title: 'Check the plug', body: 'x'.repeat(400), level: 'warning', source: 'admin' });
  const phones = supabase.calls.find(c => c.path === '/rest/v1/phones');
  assert.match(phones.search, new RegExp(`user_id=eq.${MAYA}`));

  // Only SPARC Admin pages are allowed to come back to; the level is info unless it says warning.
  for (const back of ['https://evil.example/x', '//evil.example/sparc/admin', '/sparc/admin/../../x', '/sparc/adminx', '/\\evil.example']) {
    assert.equal((await send({ user: MAYA, title: 'Hi', level: 'loud', back })).headers.location, '/sparc/admin/users?sent=1&pushed=0', back);
  }
  assert.equal(supabase.notes().at(-1).body.level, 'info');
  assert.equal(supabase.notes().at(-1).body.box_device, null);
  assert.equal((await send({ user: SAM, title: 'Hi', back: `/sparc/admin/users#u-${SAM}` })).headers.location, `/sparc/admin/users?sent=1&pushed=0#u-${SAM}`);

  const page = await call(handler, { url: '/sparc/admin/users?sent=1&pushed=0', headers: { cookie } });
  assert.match(page.body, /class="flash good"[^>]*>.*Sent/);
  const down = setupAccounts({ supabase: fakeSupabase({ fail: true }) });
  const failed = await post(down.handler, '/sparc/admin/notify', await signIn(down.handler), { user: MAYA, title: 'Hi', back: '/sparc/admin/users' });
  assert.equal(failed.headers.location, '/sparc/admin/users?error=1');
  assert.match((await call(down.handler, { url: '/sparc/admin/users?error=1', headers: { cookie } })).body, /Couldn’t send/);
});

test('cleanNote keeps notes short, on one line and whole characters', () => {
  assert.equal(cleanNote({ title: '' }), null);
  assert.deepEqual(cleanNote({ title: 'a\u0000b', body: '  ', level: 'warning' }), { title: 'a b', body: null, level: 'warning' });
  const emoji = cleanNote({ title: 'a' + '😀'.repeat(100) });
  assert.equal(Array.from(emoji.title).length, 80);
  assert.doesNotMatch(JSON.stringify(emoji.title), /\\ud83d"$/);
});

test('the box page shows its owner and a notify form filled in with the newest problem', async () => {
  const { handler, store } = setupAccounts();
  await knownBox(store);
  const cookie = await signIn(handler);
  const dash = await call(handler, { headers: { cookie } });
  assert.equal(dash.statusCode, 200);
  assert.match(dash.body, new RegExp(`class="owner" href="/sparc/admin/users#u-${MAYA}"`));
  assert.match(dash.body, /Maya &lt;img src=x onerror=alert\(1\)&gt;<\/b><span>1 box · 1 iPhone/);
  assert.match(dash.body, /Notify owner/);
  assert.match(dash.body, /name="title" maxlength="80" required value="SPARC needs a look"/);
  assert.match(dash.body, /<textarea name="body" maxlength="400" rows="3">Charge stop failed: car asleep<\/textarea>/);
  assert.match(dash.body, /value="warning" checked/);
  assert.match(dash.body, new RegExp(`name="box" value="${BOX}"`));
  assert.match(dash.body, new RegExp(`name="back" value="/sparc/admin\\?box=${BOX}"`));
  assert.match(dash.body, new RegExp(`name="user" value="${MAYA}"`));

  // A Tesla error is the newest problem; it wins.
  const store2 = memoryStore();
  await knownBox(store2, report({ tesla: { configured: true, authorized: false, status: 'authorization_required', error: 'Token <expired>' } }));
  const t = setupAccounts({ store: store2 });
  assert.match((await call(t.handler, { headers: { cookie: await signIn(t.handler) } })).body, /rows="3">Tesla: Token &lt;expired&gt;<\/textarea>/);

  assert.deepEqual(verifiedOwnersOf([...accountList(), claimer], BOX.toUpperCase()).map(a => a.id), [MAYA]);
  assert.deepEqual(claimedOwnersOf([...accountList(), claimer], BOX).map(a => a.id), [EVE], 'Maya is verified, so not a claim too');

  const both = setupAccounts({ store, supabase: fakeSupabase({ accounts: [...accountList(), claimer] }) });
  const mixed = (await call(both.handler, { headers: { cookie: await signIn(both.handler) } })).body;
  assert.match(mixed, /class="owner" href="[^"]+"><svg[\s\S]*?<b>Maya &lt;img/);
  assert.match(mixed, new RegExp(`class="owner unverified" href="/sparc/admin/users#u-${EVE}">[\\s\\S]*?<b>Eve</b><span>Paired iPhone · not verified`));
  assert.match(mixed, new RegExp(`<select name="user" required><option value="${MAYA}">Maya[^<]*</option><option value="${EVE}">Eve · not verified</option></select>`),
    'the verified owner comes first and is the default');

  const onlyClaim = setupAccounts({ store, supabase: fakeSupabase({ accounts: [claimer] }) });
  const claimed = (await call(onlyClaim.handler, { headers: { cookie: await signIn(onlyClaim.handler) } })).body;
  assert.doesNotMatch(claimed, /No account/);
  assert.match(claimed, new RegExp(`<select name="user" required><option value="" disabled selected>Choose</option><option value="${EVE}">Eve · not verified</option>`),
    'nobody is picked for the admin when no one is verified');

  const nobody = setupAccounts({ store, supabase: fakeSupabase({ accounts: [accountList()[1]] }) });
  const alone = await call(nobody.handler, { headers: { cookie: await signIn(nobody.handler) } });
  assert.match(alone.body, /No account/);
  assert.doesNotMatch(alone.body, /Notify owner/);

  const down = setupAccounts({ store, supabase: fakeSupabase({ fail: true }) });
  const still = await call(down.handler, { headers: { cookie: await signIn(down.handler) } });
  assert.equal(still.statusCode, 200);
  assert.match(still.body, /Charge stop failed/);
  assert.doesNotMatch(still.body, /class="owners"|Notify owner/);
});

test('settings: automatic alerts toggle on and off', async () => {
  const { handler, store } = setupAccounts();
  const cookie = await signIn(handler);
  assert.equal((await post(handler, '/sparc/admin/settings', cookie, { autoNotify: '1' }, 'cross-site')).statusCode, 403);
  assert.equal(await store.read(paths.settings), null);
  const on = await post(handler, '/sparc/admin/settings', cookie, { autoNotify: '1' });
  assert.equal(on.statusCode, 303);
  assert.equal(on.headers.location, '/sparc/admin/users?saved=1');
  assert.deepEqual(await store.read(paths.settings), { autoNotify: true });
  const page = await call(handler, { url: '/sparc/admin/users?saved=1', headers: { cookie } });
  assert.match(page.body, /name="autoNotify" value="1" checked/);
  assert.match(page.body, /Saved/);
  await post(handler, '/sparc/admin/settings', cookie, {});
  assert.deepEqual(await store.read(paths.settings), { autoNotify: false });
});

test('automatic alerts: once per new failure, at most every 6 hours, only when on, never breaking a report', async () => {
  const failure = (at, detail = 'car asleep') => report({ log: [{ at, event: 'charge_start_failed', detail }] });
  const clock = { now: NOW };
  const store = memoryStore();
  await knownBox(store);
  const { handler, supabase } = setupAccounts({ store, clock });

  // Off (the default): nothing is sent.
  const off = await upload(handler, failure('2026-12-14T14:10:00Z'));
  assert.equal(off.statusCode, 200);
  assert.equal(supabase.calls.length, 0, 'no new problem check asks Supabase while off');

  await store.write(paths.settings, { autoNotify: true });
  const writes = store.writes;
  const first = await upload(handler, failure('2026-12-14T14:20:00Z'));
  assert.deepEqual([first.statusCode, first.body], [200, { saved: true }]);
  assert.equal(store.writes, writes + 1, 'one Blob write per report');
  const [note, ...rest] = supabase.notes();
  assert.equal(rest.length, 0);
  assert.deepEqual(note.body, { user_id: MAYA, box_device: BOX, title: 'Charging didn’t start', body: 'SPARC couldn’t start charging your car.', level: 'warning', source: 'auto' });
  assert.equal((await store.read(paths.box(BOX))).autoNotifiedAt, new Date(NOW).toISOString());

  // The same failure again, and a new one an hour later: nothing (already said / too soon).
  await upload(handler, failure('2026-12-14T14:20:00Z'));
  clock.now = NOW + 3_600_000;
  await upload(handler, failure('2026-12-14T15:30:00Z'));
  assert.equal(supabase.notes().length, 1);
  assert.equal((await store.read(paths.box(BOX))).autoNotifiedAt, new Date(NOW).toISOString(), 'kept across merges');

  // Seven hours on, two new problems: one note, with the count.
  clock.now = NOW + 7 * 3_600_000;
  await upload(handler, report({ log: [{ at: '2026-12-14T21:50:00Z', event: 'charge_stop_failed', detail: 'x' }, { at: '2026-12-14T21:40:00Z', event: 'proxy_error', detail: 'y' }] }));
  assert.equal(supabase.notes().length, 2);
  assert.equal(supabase.notes()[1].body.body, 'SPARC couldn’t stop charging your car. (+1 more)');

  // A box nobody verifiably owns (only an iPhone claims it): nothing to send, nothing marked.
  const orphan = memoryStore();
  await knownBox(orphan);
  await orphan.write(paths.settings, { autoNotify: true });
  const o = setupAccounts({ store: orphan, supabase: fakeSupabase({ accounts: [accountList()[1], claimer] }) });
  assert.equal((await upload(o.handler, failure('2026-12-14T14:20:00Z'))).statusCode, 200);
  assert.ok(o.supabase.calls.some(c => c.path === '/rest/v1/rpc/admin_accounts'), 'it did look for owners');
  assert.equal(o.supabase.notes().length, 0, 'a phone-only claim never gets automatic alerts');
  assert.equal((await orphan.read(paths.box(BOX))).autoNotifiedAt, undefined);

  // With a verified owner and a claimer, only the verified owner hears about it.
  const shared = memoryStore();
  await knownBox(shared);
  await shared.write(paths.settings, { autoNotify: true });
  const sh = setupAccounts({ store: shared, supabase: fakeSupabase({ accounts: [claimer, ...accountList()] }) });
  await upload(sh.handler, failure('2026-12-14T14:20:00Z'));
  assert.deepEqual(sh.supabase.notes().map(n => n.body.user_id), [MAYA]);

  // Supabase down: the report is still saved.
  const flaky = memoryStore();
  await knownBox(flaky);
  await flaky.write(paths.settings, { autoNotify: true });
  const f = setupAccounts({ store: flaky, supabase: fakeSupabase({ fail: true }) });
  const saved = await upload(f.handler, failure('2026-12-14T14:20:00Z'));
  assert.deepEqual([saved.statusCode, saved.body], [200, { saved: true }]);
  const doc = await flaky.read(paths.box(BOX));
  assert.equal(doc.uploads, 2);
  assert.equal(doc.autoNotifiedAt, undefined);
  assert.ok(f.supabase.calls.length > 0);
});

test('two cars on one box have isolated activity, nights, downloads and idempotent receipts', async () => {
  const { handler, store } = setup();
  const cookie = await signIn(handler);
  const [a, b] = ['a'.repeat(32), 'b'.repeat(32)];
  const deadline = '2026-12-14T13:00:00.000Z';
  const make = (carId, detail, due = deadline) => report({ carId, deadline: due,
    log: [{ at: '2026-12-14T08:20:00Z', event: 'charge_start', detail }],
    sessions: [{ ...report().sessions[0], energyKWh: carId === a ? 8 : 18 }] });
  const first = make(a, 'first-only');
  assert.equal((await upload(handler, first)).statusCode, 202);
  await post(handler, '/sparc/admin/boxes', cookie, { action: 'approve', key: keyHash(KEY) });
  const ack = await upload(handler, first);
  assert.deepEqual(ack.body, { saved: true, savedDeadline: deadline, carId: a });
  assert.equal((await store.read(paths.box(BOX))).uploads, 1);
  assert.equal((await upload(handler, make(b, 'second-only'))).statusCode, 200);
  const page = url => call(handler, { url: '/sparc/admin' + url, headers: { cookie } });
  for (const car of [a, b]) {
    const raw = await page('/box.json?box=' + BOX + '&car=' + car);
    const doc = JSON.parse(raw.body);
    assert.equal(doc.otherCars, undefined);
    assert.equal(doc.log.length, 1);
    assert.equal(doc.log[0].detail, car === a ? 'first-only' : 'second-only');
    assert.equal(nights(doc)[0].energy, car === a ? 8 : 18);
    const dash = await page('?box=' + BOX + '&car=' + car);
    assert.match(dash.body, /aria-label="Car history"/);
    assert.ok(dash.body.includes('car=' + car + '&amp;night='));
    assert.ok(!dash.body.includes(car === a ? 'second-only' : 'first-only'));
  }
  assert.equal((await page('/box.json?box=' + BOX + '&car=invalid')).statusCode, 404);
  assert.equal((await upload(handler, make('bad', 'irrelevant'))).statusCode, 400);
  const stale = make(a, 'delayed', '2026-12-13T13:00:00.000Z');
  stale.car.batteryPercent = 2;
  await upload(handler, stale);
  const doc = JSON.parse((await page('/box.json?box=' + BOX + '&car=' + a)).body);
  assert.equal(doc.status.car.batteryPercent, 64);
  assert.equal(doc.deadline, deadline);
});

test('a replacement upload key starts clean and an obsolete account link cannot receive alerts', async () => {
  const { handler, store } = setup();
  await knownBox(store);
  const other = 'z'.repeat(43);
  await upload(handler, report({ log: [], sessions: [] }), other);
  await post(handler, '/sparc/admin/boxes', await signIn(handler), { action: 'approve', key: keyHash(other) });
  const doc = await store.read(paths.box(BOX));
  assert.deepEqual(doc.sessions, []);
  assert.deepEqual(doc.log, []);
  assert.deepEqual(verifiedOwnersOf(accountList(), BOX, BOX), []);
  assert.deepEqual(verifiedOwnersOf(accountList(), BOX, null), []);
});

test('account lookup trims configuration and distinguishes rejected credentials from timeouts', async () => {
  const ok = setupAccounts({ envOverride: { ...SUPA, SUPABASE_URL: ' ' + SUPA.SUPABASE_URL + '/ ', SUPABASE_SECRET_KEY: ' sb_secret_test\n' } });
  await call(ok.handler, { url: '/sparc/admin/users', headers: { cookie: await signIn(ok.handler) } });
  assert.equal(ok.supabase.calls[0].headers.apikey, 'sb_secret_test');
  assert.equal(ok.supabase.calls[0].headers.Authorization, undefined);
  for (const [status, expected] of [[401, /rejected the server key/], [403, /denied access/],
                                    [404, /could not find admin_accounts/], [0, /eight seconds/], [200, /unavailable/]]) {
    const { handler } = setupAccounts({ supabase: { fetchImpl: async () => {
      if (!status) throw new DOMException('sensitive detail', 'TimeoutError');
      return new Response('{"detail":"sensitive detail"}', { status });
    } } });
    const page = await call(handler, { url: '/sparc/admin/users', headers: { cookie: await signIn(handler) } });
    assert.match(page.body, expected);
    assert.doesNotMatch(page.body, /sensitive detail|sb_secret_test|No users yet/);
  }
});

// Charging analytics uses the same authenticated browser and a separate billing document.
import { createAnalytics } from './api/analytics.js';
import { analytics, periodOf } from './lib/admin/analytics.mjs';
import { nightOf } from './lib/admin/ingest.mjs';

const CAR_A = 'a'.repeat(32), CAR_B = 'b'.repeat(32);
const evening = '2026-12-13';
const hr = n => new Date(Date.UTC(2026,11,14)+n*3600000).toISOString();
function charged(extra = {}) {
  return report({carId:CAR_A, deadline:hr(5),
    log:[{at:hr(0.5),event:'plug_in_time'}], journal:[],
    prices:[8,1,9,2,3].map((cents,i) => ({at:hr(i),cents,status:i===4?'observed':'settled'})),
    sessions:[{...report().sessions[0], start:hr(2.25), end:hr(4.25), costUSD:0.8, costFinal:true,
      energyKWh:16,energyPartial:false, hours:{[hr(2)]:6,[hr(3)]:8,[hr(4)]:2}}],
    ...extra });
}
function summarize(raw, costs = {}) {
  const doc = merge(null,readReport(raw,NOW),hr(6));
  return analytics(doc,costs,evening,'night',NOW);
}

test('hindsight clips partial hours, optimizes continuous and split windows and prices equal energy', () => {
  const a = summarize(charged(),{[evening]:0.025});
  const r = a.rows[0];
  assert.equal(r.n.chargedFrom,Date.parse(hr(2.25)));
  assert.equal(r.best.from,Date.parse(hr(.5)));
  assert.equal(r.best.until,Date.parse(hr(5)));
  assert.deepEqual(r.best.split,[[1,2],[3,4]].map(pair=>pair.map(t=>Date.parse(hr(t)))));
  assert.deepEqual(r.best.continuous.intervals,[[Date.parse(hr(3)),Date.parse(hr(5))]]);
  assert.ok(Math.abs(a.continuous.cost-0.40)<1e-8);
  assert.ok(Math.abs(a.optimum.cost-0.24)<1e-8);
  assert.ok(Math.abs(a.immediate.cost-0.76)<1e-8);
  assert.ok(Math.abs(a.fixed.cost-16*0.08413)<1e-8);
  assert.ok(Math.abs(a.net-(16*0.08413-.8-.025))<1e-8);
  const cheap = charged();
  cheap.prices[0].cents = -10;
  assert.ok(summarize(cheap).optimum.cost < 0);
});

test('unknown and provisional inputs do not become free power or a hindsight result', () => {
  const raw = charged();
  for (const patch of [{deadline:null}, {log:[]}, {prices:raw.prices.slice(0,-1)},
      {prices:raw.prices.map(p=>({...p,status:'dayAhead'}))},
      {log:[...raw.log,{event:'unplugged',at:hr(3)}]},
      {sessions:raw.sessions.map(s=>({...s,energyPartial:true}))}]) {
    const a = summarize(charged(patch));
    assert.equal(a.optimum.cost,null);
    assert.equal(a.api,null);
    assert.equal(a.net,null);
  }
  assert.equal(summarize(charged({sessions:raw.sessions.map(s=>({...s,costFinal:false}))})).fixed.cost,null);
  assert.equal(summarize(raw,{[evening]:0}).api,0);
});

test('week and month cover Chicago evenings, DST and year boundaries, including error-only nights', () => {
  assert.equal(nightOf('2026-03-08T17:00:00Z'),'2026-03-08');
  assert.equal(nightOf('2026-11-01T17:59:00Z'),'2026-10-31');
  assert.deepEqual(periodOf('2027-01-01','week'),{first:'2026-12-28',last:'2027-01-03',prev:'2026-12-27',next:'2027-01-04'});
  assert.equal(periodOf('2024-02-12','month').last,'2024-02-29');
  const raw = charged();
  raw.log.push({at:hr(-24),event:'charge_stop_failed'}, {at:hr(-48),event:'charge_start_failed'});
  const s = raw.sessions[0];
  raw.sessions.push({...s,id:BOX,start:hr(-22),end:hr(-20),energyKWh:5,costUSD:0.21});
  const doc=merge(null,readReport(raw,NOW),hr(6));
  for(const period of ['week','month']){
    const a=analytics(doc,{[evening]:0.02},evening,period,NOW);
    assert.equal(a.count,2);
    assert.equal(a.energy,21);
    assert.equal(a.cost,1.01);
    assert.equal(a.optimum.count,1);
    assert.equal(a.optimum.actual,.8);
    assert.equal(a.billed,1);
    assert.equal(a.netCount,1);
    assert.equal(a.events.length,2);
    assert.equal(a.rows.length,3);
  }
});

test('ranks errors and requires evidence of a matching same-night recovery', () => {
  const a = summarize(charged({log:['charge_start_failed','charge_start','no_answer','charge_stop_failed',
    'charge_start_failed','unplugged','charge_stop','charge_start','wake_exhausted'].map((event,i)=>({event,at:hr(i)})),
    journal:[{priority:3,at:hr(2),message:'DNS timeout'},{priority:4,at:hr(2),message:'warning'}]}));
  assert.equal(a.events.length,5);
  assert.equal(a.groups[0][0],'charge_start_failed');
  assert.deepEqual(a.groups[0][1].map(e=>e.outcome),['unknown','recovered']);
  assert.equal(a.events.filter(e=>e.outcome === 'failed').length,1);
  assert.equal(a.events.find(e=>e.type === 'charge_stop_failed').outcome,'unknown');
});

test('analytics isolates accounts, boxes, cars and saved billing, with sign-in and origin protection', async () => {
  const {handler,store,supabase}=setupAccounts();
  const run=createAnalytics({openStore:async()=>store,env:SUPA,now:()=>NOW,fetchImpl:supabase.fetchImpl});
  const cookie=await signIn(handler);
  const base='/sparc/admin/analytics', url=base+'?user='+MAYA+'&box='+BOX+'&car='+CAR_A+'&date='+evening;
  const get=url=>call(run,{url,headers:{cookie}});
  assert.equal((await call(run,{url})).statusCode,303);
  assert.equal((await post(run,url,'',{usd:'1'})).statusCode,401);
  assert.match((await get(base)).body,/Choose a user/);
  assert.match((await get(base+'?user='+SAM)).body,/No verified box/);
  assert.equal((await get(url.replace(MAYA,SAM))).statusCode,404);
  await knownBox(store,charged({log:[{at:hr(1),event:'charge_start_failed',detail:'<img src=x>'}]}));
  const doc=await store.read(paths.box(BOX));
  await store.write(paths.box(BOX),merge(doc,readReport(charged({carId:CAR_B}),NOW),hr(7)));
  assert.match((await get(url)).body,/&lt;img src=x&gt;/);
  assert.doesNotMatch((await get(url)).body,/<img src=x/);
  const before=await store.read(paths.box(BOX));
  assert.equal((await post(run,url,cookie,{usd:'1'},'cross-site')).statusCode,403);
  assert.equal((await post(run,url,cookie,{usd:'-1'})).statusCode,400);
  assert.equal((await post(run,url,cookie,{usd:'0.00623'})).statusCode,303);
  assert.match((await get(url)).body,/\$0\.00623/);
  assert.doesNotMatch((await get(url.replace(CAR_A,CAR_B))).body,/\$0\.00623/);
  assert.equal((await post(run,url,cookie,{usd:''})).statusCode,303);
  assert.doesNotMatch((await get(url)).body,/\$0\.00623/);
  assert.deepEqual(await store.read(paths.box(BOX)),before);
  assert.equal(supabase.notes().length,0);
});

test('a pending preview requires an exact matching remote link and never approves a box',async()=>{
  const {handler,store,supabase}=setupAccounts();
  const run=createAnalytics({openStore:async()=>store,env:SUPA,now:()=>NOW,fetchImpl:supabase.fetchImpl});
  const cookie=await signIn(handler);
  const get=()=>call(run,{url:'/sparc/admin/analytics?user='+MAYA,headers:{cookie}});
  const pending={id:BOX,report:readReport(charged(),NOW),keyHash:keyHash(KEY),lastSeenAt:hr(6)};
  await store.write(paths.pending,{pending:[pending]});
  const preview=await get();
  assert.match(preview.body,/Pending approval/);
  assert.match(preview.body,/16.00 kWh/);
  assert.doesNotMatch(preview.body,new RegExp(pending.keyHash));
  assert.equal(store.writes,1);
  for (const entries of [[pending,pending],[{...pending,ignored:true}],[{...pending,report:{...pending.report,remoteBoxId:SAM}}]]) {
    await store.write(paths.pending,{pending:entries});
    assert.doesNotMatch((await get()).body,/16.00 kWh/);
  }
});

test('standalone admin preview of an unlinked upload is read-only and never attached to a user',async()=>{
  const {handler,store,supabase}=setupAccounts();
  const run=createAnalytics({openStore:async()=>store,env:SUPA,now:()=>NOW,fetchImpl:supabase.fetchImpl});
  const cookie=await signIn(handler);
  const get=url=>call(run,{url,headers:{cookie}});
  const entry={id:BOX,report:readReport(charged({remoteBoxId:null}),NOW),keyHash:keyHash(KEY),host:'<box>',lastSeenAt:hr(6)};
  await store.write(paths.pending,{pending:[entry]});
  const base='/sparc/admin/analytics';
  const account=await get(base+'?user='+MAYA);
  assert.doesNotMatch(account.body,/16.00 kWh/);
  assert.match(account.body,/Preview &lt;box&gt;/);
  const url=account.body.match(/href="([^"]+\?preview=[a-f0-9]+)"/)[1];
  assert.equal((await call(run,{url})).statusCode,303);
  const preview=await get(url);
  assert.match(preview.body,/16.00 kWh/);
  assert.doesNotMatch(preview.body,/Save cost|maya@example|undefined/);
  assert.equal((await get(url+'&user='+MAYA)).statusCode,404);
  assert.equal((await post(run,url,cookie,{usd:'0.001'})).statusCode,404);
  assert.equal(store.writes,1);
});

import { withObservedPrices } from './lib/admin/analytics.mjs';
test('fills only complete public price hours, leaving the original report and settled prices intact',async()=>{
  const raw=charged();
  raw.prices.at(-1).status='provisional';
  const doc=merge(null,readReport(raw,NOW),hr(6));
  const rows=Array.from({length:12},(_,i)=>({millisUTC:String(Date.parse(hr(4))+i*300000),price:'3'}));
  const calculate=data=>withObservedPrices(doc,{},evening,'night',NOW,async url=>{
    assert.equal(url,'https://hourlypricing.comed.com/api?type=5minutefeed&datestart=202612130000&dateend=202612132359');
    return new Response(JSON.stringify(data));
  });
  const full=await calculate([...rows,...rows.map(r=>({...r,millisUTC:String(+r.millisUTC-3600000),price:'90'}))]);
  assert.equal(full.added,1);
  assert.ok(Math.abs(full.optimum.cost-.24)<1e-8);
  assert.equal(doc.prices[hr(4)].s,'provisional');
  assert.equal((await calculate(rows.slice(1))).optimum.cost,null);
  assert.equal((await calculate([...rows,{...rows[0],price:'100'}])).optimum.cost,null);
  const offline=await withObservedPrices(doc,{},evening,'night',NOW,async()=>{throw Error('offline')});
  assert.equal(offline.optimum.cost,null);
  assert.equal(offline.count,1);
});

import { SOURCES, SNAPSHOT, teslaRates, supplyRates, publishedRates, comedTable, fixedCost } from './lib/admin/rates.mjs';
import { pricedAnalytics } from './lib/admin/analytics.mjs';
const pricingPage = 'Streaming Signals 150,000 signals/$1 Commands <b>1,000 requests/ $1</b> Data 500 requests/$1 Wakes 50 requests/$1';
const illinoisPage = 'Price to compare (October 1, 2026 - May 31, 2027) 10.103 cents per kWh <h2>A. Electric Supply</h2> Non-Summer (October 1, 2026 - May 31, 2027) 8.413 cents per kWh <h2>B. Transmission Services</h2>';
const comedHTML = labels => labels.map(h=>`<tr><td>${h%12||12}:00 <small>${h<12?'a':'p'}.m.</small></td><td>12&cent;</td><td>${h===0?'n/a':'-0.5&cent;'}</td></tr>`).join('');
const fullDay = Array.from({length:24},(_,h)=>h);
test('US rate pages exclude transmission, signals and unrelated content and reject incomplete pricing',async()=>{
  assert.deepEqual(teslaRates(pricingPage),SNAPSHOT.tesla);
  assert.deepEqual(supplyRates(illinoisPage),SNAPSHOT.supply);
  assert.equal(teslaRates(pricingPage.replace('Wakes','Unknown')),null);
  assert.equal(supplyRates(illinoisPage.split('<h2>')[0]),null);
  const offline=await publishedRates(async()=>new Response('no prices'),NOW);
  assert.equal(offline.teslaOnline,false);
  assert.equal(offline.supplyOnline,false);
  assert.deepEqual(offline.tesla,SNAPSHOT.tesla);
  assert.equal(fixedCost({start:Date.UTC(2027,5,8),end:Date.UTC(2027,5,9),final:true,energy:5,hours:new Map()},offline.supply),null);
});
test('ComEd hour-ending tables accept negative rates, validate DST, and ignore forecasts and gaps',()=>{
  const day=comedTable(comedHTML(fullDay),'2026-12-14',NOW);
  assert.equal(day[hr(5)],undefined);
  assert.equal(day[hr(6)].c,-0.5);
  assert.equal(day[hr(15)],undefined);
  assert.equal(comedTable(comedHTML(fullDay.slice(1)),'2026-12-14',NOW),null);
  assert.equal(comedTable(comedHTML(fullDay),'2026-11-01',NOW),null);
  assert.equal(Object.keys(comedTable(comedHTML([0,1,...fullDay.slice(1)]),'2026-11-01',NOW)).length,24);
  assert.equal(Object.keys(comedTable(comedHTML(fullDay.filter(h=>h!==2)),'2026-03-08',NOW)).length,22);
});
test('automatic cost uses unique session readings, avoids counting duplicate starts, and allows a zero override',async()=>{
  const raw=charged();
  raw.sessions[0].readings=[2.25,2.25,3,4].map(t=>({at:hr(t),powerKW:8,state:'charging'}));
  raw.log.push(...['wake','charge_start','charge_stop_failed','charge_stop'].map((event,i)=>({at:hr(1+i),event})));
  const doc=merge(null,readReport(raw,NOW),hr(6));
  const before=structuredClone(doc);
  const a=analytics(doc,{},evening,'night',NOW);
  assert.deepEqual(a.usage,{commands:2,data:3,wakes:1});
  assert.equal(a.api,0.028);
  assert.equal(a.net,a.fixed.gain-0.028);
  assert.equal(a.estimatedNet,true);
  const manual=analytics(doc,{[evening]:0},evening,'night',NOW);
  assert.equal(manual.net,a.fixed.gain);
  assert.equal(manual.estimated,0);
  const urls=[];
  const fetchRates=async(url,options)=>{
    urls.push(url);
    assert.equal(options.body,undefined);
    if(url===SOURCES.supply)return new Response(illinoisPage.replace('8.413','8.5'));
    if(url===SOURCES.tesla)return new Response(pricingPage.replace('500 requests','250 requests'));
    if(url===SOURCES.table+'20261213')return new Response(comedHTML(fullDay));
    throw Error('unexpected address');
  };
  const priced=await pricedAnalytics(doc,{},evening,'month',NOW,fetchRates);
  assert.equal(priced.checked,5);
  assert.deepEqual(urls.sort(),[SOURCES.tesla,SOURCES.supply,SOURCES.table+'20261213'].sort());
  assert.equal(priced.cost,-0.08);
  assert.ok(Math.abs(priced.api-.034)<1e-10);
  assert.equal(priced.fixed.cost,1.36);
  assert.equal(priced.rates.supplyOnline,true);
  assert.equal(priced.rates.teslaOnline,true);
  await pricedAnalytics(doc,{},evening,'week',NOW+5000,fetchRates);
  assert.equal(urls.length,3);
  assert.deepEqual(doc,before);
});
test('period sums handle overrides, estimates and missing usage independently',()=>{
  const raw=charged();
  raw.sessions[0].readings=[{at:hr(3),state:'charging'}];
  raw.sessions.push({...raw.sessions[0],id:BOX,start:hr(-21),end:hr(-20),readings:[{at:hr(-21),state:'charging'}]});
  raw.log.push({at:hr(-48),event:'no_answer'});
  const doc=merge(null,readReport(raw,NOW),hr(6));
  const a=analytics(doc,{[evening]:0.04},evening,'month',NOW);
  assert.equal(a.rows.length,3);
  assert.equal(a.billed,2);
  assert.equal(a.estimated,1);
  assert.equal(a.overrides,1);
  assert.equal(a.netCount,2);
  assert.ok(Math.abs(a.api-.043)<1e-9);
  assert.equal(a.usage.data,1);
});

test('charging alerts require enrollment, a current owner link and one inbox insert per period', async () => {
  const store = memoryStore({ [paths.boxes]: { boxes: [{ id: BOX, keyHash: keyHash(KEY) }] } });
  const inbox = new Map();
  const pushes = [];
  let provider = 'sent';
  const deliver = async (_, push) => {
    pushes.push(push);
    return provider;
  };
  let version = '0.3.4';
  let time = NOW;
  const link = report().remoteBoxId;
  const fetchImpl = async (url, options) => {
    if (url.includes('/boxes?')) {
      assert.ok(url.endsWith('device_id=eq.' + BOX));
      return Response.json(url.includes('id=eq.' + link) ? [{ owner_id: link }] : []);
    }
    if (url.endsWith('/notifications')) {
      const entry = JSON.parse(options.body);
      assert.equal(entry.user_id, link);
      assert.equal(entry.box_device, BOX);
      assert.ok(entry.read_at);
      if (inbox.has(entry.id)) return new Response('', { status: 409 });
      inbox.set(entry.id, entry);
      return new Response('', { status: 201 });
    }
    if (url.includes('/notifications?') && options.method === 'DELETE') {
      inbox.delete(new URL(url).searchParams.get('id').slice(3));
      return new Response('', { status: 200 });
    }
    assert.ok(url.includes('installation=eq.' + BOX));
    return Response.json([{ id: link, box_devices: [BOX], app_version: version, push_token: 'test' }]);
  };
  const handler = createHandler({ openStore: async () => store, now: () => time, fetchImpl, deliver,
    env: { SUPABASE_URL: 'https://exampleproject.supabase.co', SUPABASE_SECRET_KEY: 'test' } });
  const send = (changes = {}, key = KEY) => call(handler, {
    url: '/sparc/admin/charging-alert', method: 'POST',
    headers: { authorization: 'Bearer ' + key, 'content-type': 'application/json' },
    body: { alert: 'weekly', installation: BOX, remoteBoxId: link, sentAt: new Date(time).toISOString(),
      values: { energyKWh: 87, savedUSD: -1.12, costUSD: 4.13, weeklyKWh: 91 }, ...changes },
  });
  assert.equal((await send({}, 'x'.repeat(43))).statusCode, 403);
  assert.equal((await send({ remoteBoxId: BOX })).statusCode, 403);
  assert.equal((await send({ sentAt: '2026-12-13T12:00:00Z' })).statusCode, 400);
  assert.equal((await send({ alert: 'other' })).statusCode, 400);
  assert.equal(inbox.size, 0);
  assert.equal((await send()).body.accepted, true);
  assert.equal((await send()).body.accepted, true);
  assert.equal(inbox.size, 1);
  assert.equal(pushes.length, 1);
  version = '0.3.3';
  assert.equal((await send({ alert: 'daily' })).statusCode, 403);
  version = '0.3.4';
  assert.match([...inbox.values()][0].body, /1.12 extra.*91.0 kWh/);
  provider = 'failed';
  assert.equal((await send({ alert: 'daily', values: { energyKWh: 10 } })).statusCode, 503);
  assert.equal(inbox.size, 1);
  provider = 'sent';
  assert.equal((await send({ alert: 'daily', values: { energyKWh: 10 } })).statusCode, 200);
  assert.equal([...inbox.values()][1].body, '10.0 kWh added.');
  time += 10 * 3600000;
  const tip = { alert: 'advice', values: { batteryPercent: 61, tomorrowPercent: 20, reservePercent: 20,
    canSkip: true, lowCents: 9, observedAt: new Date(time).toISOString() } };
  assert.equal((await send(tip)).statusCode, 200);
  assert.match([...inbox.values()][2].body, /61%.*20%.*9.0¢/);
  assert.equal(pushes.at(-1).expires, 0);
  tip.values.batteryPercent = 34;
  assert.equal((await send(tip)).statusCode, 400);
  time += 31 * 60000;
  tip.values.canSkip = false;
  assert.equal((await send(tip)).statusCode, 400);
});
