// Local preview of SPARC Admin with a memory store: `node dev-server.mjs [port] [--sample]`.
// Sign in with sparc / dev (or SPARC_ADMIN_PASSWORD). --sample adds a made-up box and made-up accounts
// (a pretend Supabase in memory) to look at.
import { createServer } from 'node:http';
import { readFile } from 'node:fs/promises';
import { createAnalytics } from './api/analytics.js';
import { createHandler } from './api/admin.js';
import { memoryStore, paths } from './lib/admin/store.mjs';
import { merge, nightOf, readReport } from './lib/admin/ingest.mjs';
import { keyHash } from './lib/admin/auth.mjs';

const port = Number(process.argv.find(a => /^\d+$/.test(a)) ?? 8790);
const sample = process.argv.includes('--sample');
const env = { SPARC_ADMIN_PASSWORD: process.env.SPARC_ADMIN_PASSWORD || 'dev',
  ...(sample ? { SUPABASE_URL: 'https://sparcpreview0000.supabase.co', SUPABASE_SECRET_KEY: 'sb_secret_preview' } : {}) };
const store = memoryStore();
const SAMPLE_BOX = 'aee2bb93-ee06-4c3d-b634-194fecb521e4';

// Made-up accounts; the first owns the sample box (linked for remote access and paired with her iPhone).
export function sampleAccounts(now = Date.now()) {
  const at = offset => new Date(now - offset).toISOString();
  const H = 3_600_000, D = 86_400_000;
  return [
    { id: '5b0c2d1e-3f4a-4b5c-8d6e-7f8091a2b3c4', email: 'maya@example.com', createdAt: at(9 * D), lastSignInAt: at(2 * H),
      name: 'Maya Chen', phone: '+1 312 555 0142',
      boxes: [{ id: '0d1e2f3a-4b5c-4d6e-8f70-8192a3b4c5d6', deviceId: SAMPLE_BOX, name: 'Garage box', lastSeen: at(6 * 60_000) }],
      phones: [{ name: 'Maya’s iPhone', appVersion: '0.3.2', lastSeen: at(25 * 60_000), alerts: true, boxDevices: [SAMPLE_BOX] }],
      unread: 1 },
    { id: '6c1d3e2f-4a5b-4c6d-9e7f-8091a2b3c4d5', email: 'k7x2qz@privaterelay.appleid.com', createdAt: at(3 * D), lastSignInAt: at(3 * D),
      name: null, phone: null, boxes: [],
      // Only this iPhone says it's paired with the sample box: shown as not verified.
      phones: [{ name: 'iPhone', appVersion: '0.3.1', lastSeen: at(3 * D), alerts: false, boxDevices: [SAMPLE_BOX] }], unread: 0 },
    { id: '7d2e4f3a-5b6c-4d7e-af80-91a2b3c4d5e6', email: 'jordan@example.com', createdAt: at(21 * D), lastSignInAt: at(30 * H),
      name: 'Jordan Lee', phone: null,
      boxes: [{ id: '1e2f3a4b-5c6d-4e7f-9081-92a3b4c5d6e7', deviceId: '3c4d5e6f-7a8b-4c9d-8e0f-a1b2c3d4e5f6', name: 'SPARC', lastSeen: at(2 * D) }],
      phones: [
        { name: 'Jordan’s iPhone', appVersion: '0.3.2', lastSeen: at(30 * H), alerts: true, boxDevices: ['3c4d5e6f-7a8b-4c9d-8e0f-a1b2c3d4e5f6'] },
        { name: 'iPad', appVersion: '0.3.0', lastSeen: at(12 * D), alerts: false, boxDevices: [] }],
      unread: 0 },
  ];
}

// Answers the few Supabase calls SPARC Admin makes. Notifications sent here only bump the unread count.
function sampleSupabase() {
  const accounts = sampleAccounts();
  const reply = (status, value) => new Response(value === undefined ? null : JSON.stringify(value), { status });
  return async (url, { method = 'GET', body } = {}) => {
    const { pathname } = new URL(url);
    if (pathname === '/rest/v1/rpc/admin_accounts') return reply(200, accounts);
    if (pathname === '/rest/v1/notifications' && method === 'POST') {
      const note = JSON.parse(body);
      const account = accounts.find(a => a.id === note.user_id);
      if (!account) return reply(409, { message: 'no such user' });
      account.unread += 1;
      console.log(`Notification for ${account.name ?? account.email} (${note.source}, ${note.level}): ${note.title}${note.body ? ' — ' + note.body : ''}`);
      return reply(201);
    }
    if (pathname === '/rest/v1/phones') return method === 'GET' ? reply(200, []) : reply(204);
    return reply(404, { message: 'not in the preview' });
  };
}

export function sampleReport(now = Date.now()) {
  const H = 3_600_000, M = 60_000;
  const at = offset => new Date(now - offset).toISOString();
  const log = [
    [0.4 * H, 'plugged_in', 'plugged in at 82%'],
    [1.2 * H, 'unplugged', 'unplugged at 80%'],
    [3.5 * H, 'charge_stop', 'at 80%: reached the routine’s 80%'],
    [5 * H, 'kept_charging', 'plan paused at 71%, kept charging to finish before 7:00 AM'],
    [6.5 * H, 'charge_start', 'at 58%: cheapest hours 1:00 – 4:30 AM (2.1¢)'],
    [6.5 * H + 40e3, 'wake', 'woke the car (1 of 3 tonight) to charge_start'],
    [11 * H, 'no_answer', 'no answer, so SPARC follows the plan and waits for cheaper hours'],
    [11.3 * H, 'asked', 'plugged in at 6:42 PM: asked whether to wait for cheaper hours'],
    [11.3 * H + 5e3, 'plug_in_time', 'plugged in at 6:42 PM: usual time'],
    [30 * H, 'charge_start_failed', 'The car did not answer; SPARC tries again in 15 minutes.'],
    [29.7 * H, 'charge_start', 'at 61%: cheapest hours 12:00 – 3:00 AM'],
    [35 * H, 'unusual_time', 'plugged in at 12:10 PM, not your usual 6:30 PM'],
    [36 * H, 'away', 'away from home: SPARC leaves charging to the car and to you'],
  ].map(([o, event, detail]) => ({ at: at(o), event, detail, night: null }));
  const journal = [
    [2 * M, 6, 'sparc-controller-app-test.service', 'BLE client connected (iPhone)'],
    [25 * M, 4, 'sparc-controller-app-test.service', 'SPARC could not look at the Tesla; it will try again.'],
    [3.5 * H, 6, 'sparc-controller-app-test.service', 'Tesla charge_stop accepted (HTTP 200)'],
    [6.5 * H, 6, 'sparc-tesla-proxy.service', 'POST /api/1/vehicles/…/command/charge_start 200 412ms'],
    [8 * H, 3, 'sparc-controller-app-test.service', 'ComEd prices could not be fetched: timed out after 10 s'],
    [9 * H, 5, 'sparc-controller-app-test.service', 'Plan refreshed: charge 1:00 AM – 4:30 AM, 2.1¢/kWh average'],
    [30 * H, 3, 'sparc-tesla-proxy.service', 'vehicle unavailable: vehicle is offline or asleep (408)'],
  ].map(([o, priority, unit, message]) => ({ at: at(o), priority, unit, message }));
  const session = (id, startO, endO, from, to, kwh, cost, status = 'complete', reason = 'limit_reached') => ({
    id, start: at(startO), end: endO == null ? null : at(endO), status, endReason: reason, vehicleName: 'CYR',
    initialBatteryPercent: from, batteryPercent: to, targetBatteryPercent: 80, energyKWh: kwh, costUSD: cost, costFinal: true });
  return {
    schema: 3, remoteBoxId: sampleAccounts()[0].boxes[0].id, sentAt: at(0),
    box: { id: SAMPLE_BOX, name: 'Garage box', host: 'sparc-zero2w', version: 'a1b2c3d', uptimeS: 3 * 86400 + 4 * 3600, tempC: 47.2, mode: 'app_test' },
    wifi: { connected: true, ssid: 'Home Wi-Fi' },
    tesla: { configured: true, authorized: true, status: 'connected', vehicleName: 'CYR', commandsReady: true, keyPaired: true, error: null },
    car: { state: 'complete', batteryPercent: 80, targetPercent: 80, powerKW: 0, pluggedIn: true, asleep: true, checkedAt: at(20 * M), virtual: false },
    plug: { status: 'connected', powerW: 3.1, on: true },
    plan: { start: new Date(now + 9 * H).toISOString(), end: new Date(now + 21 * H).toISOString(), source: 'weekly' },
    log, journal,
    sessions: [
      session('7c1f0a52-6a8e-4c56-9d55-6a1c1f1d0a01', 6.5 * H, 3.5 * H, 58, 80, 16.4, 0.38),
      session('7c1f0a52-6a8e-4c56-9d55-6a1c1f1d0a02', 29.7 * H, 27 * H, 61, 80, 14.2, 0.29),
      session('7c1f0a52-6a8e-4c56-9d55-6a1c1f1d0a03', 53 * H, 50 * H, 49, 74, 18.6, 0.51, 'incomplete', 'unplugged'),
    ],
  };
}

// Two weeks of made-up nights for the charts: evening prices high, overnight low, SPARC charging in the cheap hours.
function sampleNights(now = Date.now()) {
  const H = 3_600_000;
  let seed = 7;
  const rand = () => ((seed = (seed * 16807) % 2147483647) / 2147483647);
  const chicagoMidnight = t => { const d = new Date(t - 6 * H); return Date.UTC(d.getUTCFullYear(), d.getUTCMonth(), d.getUTCDate()) + 6 * H; };
  const today = chicagoMidnight(now);
  const prices = [], sessions = [], log = [], plans = {};
  for (let k = 13; k >= 1; k--) {
    const evening = today - k * 86_400_000 + 18 * H; // 6 PM the evening the night starts
    for (let h = -2; h < 16; h++) {
      const at = evening + h * H;
      const local = (18 + h) % 24;
      const base = local >= 16 && local < 21 ? 6.5 : local >= 21 || local < 1 ? 4.2 : local < 5 ? 2.2 : local < 8 ? 3.4 : 4.8;
      prices.push({ at: new Date(at).toISOString(), cents: Math.round((base + (rand() - .5) * 2.4 + (k === 4 ? 1.5 : 0)) * 10) / 10, status: 'settled' });
    }
    const plugIn = evening + (0.3 + rand() * 1.2) * H;
    log.push({ at: new Date(plugIn).toISOString(), event: 'plugged_in', detail: `plugged in at ${40 + Math.round(rand() * 25)}%` });
    const startH = k === 4 ? 0.6 : 6 + Math.round(rand() * 3); // night 4: charged right away (no savings)
    const start = k === 4 ? plugIn + 0.05 * H : evening + startH * H + 5 * 60_000;
    const kw = 7.2, from = 45 + Math.round(rand() * 15), to = 80;
    const energy = Math.round((to - from) / 100 * 75 * 10) / 10;
    const end = start + energy / kw * H;
    const hours = {};
    for (let at = start; at < end - 1;) { const hour = Math.floor(at / H) * H; const next = Math.min(end, hour + H); hours[new Date(hour).toISOString()] = Math.round((next - at) / H * kw * 1000) / 1000; at = next; }
    const readings = [];
    for (let at = start; at <= end + 1; at += 15 * 60_000) readings.push({ at: new Date(Math.min(at, end)).toISOString(), state: at >= end ? 'complete' : 'charging', batteryPercent: Math.round(from + (to - from) * Math.min(1, (at - start) / (end - start))), powerKW: at >= end ? 0 : kw });
    const cost = Object.entries(hours).reduce((a, [at, kwh]) => a + kwh * prices.find(p => p.at === at).cents / 100, 0);
    sessions.push({ id: `7c1f0a52-6a8e-4c56-9d55-${String(100000000000 + k).slice(-12)}`, start: new Date(start).toISOString(), end: new Date(end).toISOString(),
      status: 'complete', endReason: 'limit_reached', vehicleName: 'CYR', initialBatteryPercent: from, batteryPercent: to, targetBatteryPercent: 80,
      energyKWh: energy, costUSD: Math.round(cost * 10000) / 10000, costFinal: true, hours, readings });
    log.push({ at: new Date(start).toISOString(), event: 'charge_start', detail: `at ${from}%` });
    log.push({ at: new Date(end).toISOString(), event: 'charge_stop', detail: `at ${to}%: reached the routine’s 80%` });
    const ready = evening + 13 * H;
    plans[nightOf(new Date(ready).toISOString())] = { start: new Date(evening).toISOString(), end: new Date(ready).toISOString(), intervals: [] };
  }
  return { prices, sessions, log, plans };
}

if (sample) {
  const report = readReport(sampleReport());
  const extra = sampleNights();
  report.sessions = [...report.sessions.slice(0, 0), ...extra.sessions.map(s => readReport({ ...sampleReport(), sessions: [s] }).sessions[0])];
  report.log = [...report.log.filter(e => !/plug/.test(e.event)), ...extra.log.map(e => ({ ...e, night: null }))];
  report.prices = extra.prices;
  await store.write(paths.boxes, { boxes: [{ id: report.box.id, name: report.box.name, keyHash: keyHash('x'.repeat(43)), addedAt: new Date().toISOString() }] });
  const doc = merge(null, report, new Date(Date.now() - 4 * 60_000).toISOString());
  doc.plans = { ...doc.plans, ...extra.plans };
  await store.write(paths.box(report.box.id), doc);
}

const options = { openStore: async () => store, env, ...(sample ? { fetchImpl: sampleSupabase() } : {}) };
const handler = createHandler(options);
const analyticsHandler = createAnalytics(options);
const types = { '.css': 'text/css; charset=utf-8', '.js': 'text/javascript; charset=utf-8' };
createServer(async (req, res) => {
  // The helpers Vercel adds to a function's response.
  res.status = code => { res.statusCode = code; return res; };
  res.send = value => { res.end(value); return res; };
  res.json = value => { res.setHeader('Content-Type', 'application/json'); res.end(JSON.stringify(value)); return res; };
  const { pathname } = new URL(req.url, 'http://localhost');
  if (pathname === '/sparc/admin/analytics') return analyticsHandler(req,res);
  if (pathname.startsWith('/sparc/admin')) return handler(req, res);
  const name = { '/sparc-admin.css': 'public/sparc-admin.css', '/sparc-admin.js': 'public/sparc-admin.js' }[pathname];
  if (!name) { res.statusCode = 404; return res.end('Use /sparc/admin'); }
  res.setHeader('Content-Type', types[name.slice(name.lastIndexOf('.'))]);
  res.end(await readFile(new URL(name, import.meta.url)));
}).listen(port, '127.0.0.1', () => console.log(`SPARC Admin preview: http://localhost:${port}/sparc/admin`));
