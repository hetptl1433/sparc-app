import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, mkdirSync, writeFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createHandler } from './api/sparc-diagnostics.js';
import { carForUpload, configuredCars } from './lib/cars.mjs';
import { compare, localTime, parseComEdTable, readReport, shiftDay } from './lib/diagnostics.mjs';

const night = '2026-12-14';
const iso = value => new Date(value).toISOString();
const at = hhmm => iso(localTime(hhmm >= '18:00' ? '2026-12-13' : night, hhmm));
const now = Date.parse(at('07:02'));
const deadline = at('07:00');
const hour = 3_600_000;
const id = 'e02da481-fd06-433a-b7f0-f91c485e50d3';
const vehicleId = '111222333444555';
const sensitive = 'SECRET-DO-NOT-UPLOAD';
const password = 'A'.repeat(43), uploadKey = 'B'.repeat(43);
const folder = mkdtempSync(join(tmpdir(), 'sparc-night-test-'));
const write = (path, value) => writeFileSync(join(folder, path), JSON.stringify(value));
let payload;
try {
  mkdirSync(join(folder, 'history', 'tesla'), { recursive: true });
  mkdirSync(join(folder, 'logs'));
  write('settings.json', { activeConnection: { vehicleId, mode: 'tesla' }, secret: sensitive });
  write('tesla-tokens.json', { token: sensitive });
  write('charging-habits.json', { events: [{ vehicleId, at: at('22:30'), exact: true }] });
  write('tesla-routine-log.json', { events: [
    { at: at('02:16'), event: 'wake', detail: sensitive, vehicleId },
    { at: at('02:33'), event: 'charge_stop_failed', vehicleId, detail: 'SPARC kept charging after checking the latest plan and wake permission.' },
  ] });
  write('history/tesla/' + id + '.json', {
    id, car: { vehicleId, vin: sensitive }, vehicleName: sensitive, start: at('02:17'), end: at('04:18'),
    endReason: 'limit_reached', initialBatteryPercent: 61, targetBatteryPercent: 80,
    energyKWh: 14, energyByHour: { [at('02:00')]: 5, [at('03:00')]: 7, [at('04:00')]: 2 },
    readings: [
      { at: at('02:17'), state: 'paused', batteryPercent: 61, powerKW: 0, name: sensitive },
      { at: at('02:33'), state: 'charging', batteryPercent: 63, powerKW: 7 },
      { at: at('04:18'), state: 'complete', batteryPercent: 80, powerKW: 0 },
    ],
  });
  writeFileSync(join(folder, 'logs/sparc.log'), [
    '2026-12-14 02:17:58.343 INFO api POST localhost:4443/api/1/vehicles/' + vehicleId + '/command/charge_start -> 200 (1253 ms)',
    '2026-12-14 04:54:12.773 WARNING lifecycle Previous run: did NOT stop cleanly. ' + sensitive,
    '2026-12-14 04:54:12.772 INFO lifecycle Pi booted 2026-12-14 04:53:32',
  ].join('\n'));
  writeFileSync(join(folder, 'decisions.jsonl'), JSON.stringify({ vehicleId, recordedAt: at('01:05'), plan: {
    effectiveTargetPercent: 80, chargeNow: false, intervals: [{ start: at('02:15'), end: at('04:17') }],
    forecastHourly: [{ hour: at('02:00'), priceCents: 1.1 }], unrelated: sensitive,
  } }) + '\n');
  const source = fileURLToPath(new URL('../../../sparc-pi/scripts/diagnostics/export-night.py', import.meta.url));
  const output = execFileSync('python3', ['-B', '-c', [
    'import importlib.util, sys, datetime, pathlib, json',
    'spec = importlib.util.spec_from_file_location("night_export", sys.argv[1])',
    'module = importlib.util.module_from_spec(spec)',
    'spec.loader.exec_module(module)',
    'print(json.dumps(module.report(pathlib.Path(sys.argv[2]), module.stamp(sys.argv[3]), module.stamp(sys.argv[4]), module.stamp(sys.argv[5]), sys.argv[6])))',
  ].join('\n'), source, folder, at('18:00'), deadline, iso(now), vehicleId], { encoding: 'utf8' });
  assert(!output.includes(sensitive) && !output.includes(vehicleId));
  payload = readReport(JSON.parse(output), now);
} finally {
  rmSync(folder, { recursive: true, force: true });
}
assert.equal(payload.sessions[0].plugIn, at('22:30'));
assert(payload.events.some(e => e.kind === 'continued_after_recheck' && !e.status));
assert(payload.events.some(e => e.kind === 'command_response' && e.command === 'charge_start' && e.status === 200));
assert(payload.events.some(e => e.kind === 'unclean_restart'));
assert.equal(payload.plans[0].forecastCents[at('02:00')], 1.1);
assert.equal(localTime('2026-11-01', '01:30'), null);
assert.equal(localTime('2026-03-08', '02:30'), null);

function comedFixture(day) {
  const first = localTime(day, '00:00'), next = localTime(shiftDay(day, 1), '00:00');
  const formatter = new Intl.DateTimeFormat('en-US', { timeZone: 'America/Chicago', hour: 'numeric', hour12: true });
  let rows = '';
  for (let t = first; t < next; t += hour) {
    const [hh, half] = formatter.format(t).split(/\s+/);
    const rate = [at('02:00'), at('03:00'), at('04:00')].includes(iso(t - hour)) ? 2 : 5;
    rows += `<tr><td>${hh}:00 ${half === 'AM' ? 'a.m.' : 'p.m.'}</td><td>1.0&cent;</td><td>${rate}&cent;</td></tr>`;
  }
  return rows;
}
const rates = new Map([...parseComEdTable(comedFixture('2026-12-13'), '2026-12-13'),
                       ...parseComEdTable(comedFixture(night), night)]);
assert.equal(parseComEdTable(comedFixture('2026-11-01'), '2026-11-01').size, 25);
assert.equal(parseComEdTable(comedFixture('2026-03-08'), '2026-03-08').size, 23);
assert.equal(parseComEdTable(comedFixture(night).replace('12:00', '11:00'), night).size, 0);
const cost = compare(payload, rates, Date.parse(at('02:00')));
assert(Math.abs(cost.actual - 0.28) < 1e-8);
assert(Math.abs(cost.baseline - 0.70) < 1e-8);
assert(Math.abs(cost.saved - 0.42) < 1e-8);
assert(Math.abs(cost.fixedSaved) < 1e-8);
const lateTimer = compare(payload, rates, Date.parse(at('06:30')));
assert.equal(lateTimer.scheduled, null);
assert.equal(lateTimer.fixedSaved, null);
rates.delete(Date.parse(at('03:00')));
assert.equal(compare(payload, rates).actual, null);
const withoutPlug = structuredClone(payload);
withoutPlug.sessions[0].plugIn = null;
assert.equal(compare(withoutPlug, rates).baseline, null);

const otherKey = 'C'.repeat(43);
const registry = [
  { id: 'ioan', name: 'Ioan’s Tesla', uploadKeyEnv: 'SPARC_UPLOAD_KEY' },
  { id: 'example', name: 'Second Tesla', uploadKeyEnv: 'SPARC_UPLOAD_KEY_EXAMPLE' },
];
const env = { SPARC_ADMIN_PASSWORD: password, SPARC_UPLOAD_KEY: uploadKey,
  SPARC_UPLOAD_KEY_EXAMPLE: otherKey, SPARC_DIAGNOSTICS_CARS: JSON.stringify(registry) };
assert.equal(configuredCars({ SPARC_UPLOAD_KEY: uploadKey })[0].name, 'Ioan’s Tesla');
assert.equal(carForUpload('Bearer ' + otherKey, configuredCars(env)).id, 'example');
assert.throws(() => configuredCars({ ...env, SPARC_UPLOAD_KEY_EXAMPLE: uploadKey }));
assert.throws(() => configuredCars({ ...env, SPARC_UPLOAD_KEY: password }));
assert.throws(() => configuredCars({ ...env, SPARC_DIAGNOSTICS_CARS: JSON.stringify([
  { ...registry[0], id: '../second' },
]) }));
const stores = new Map();
let storeReads = 0;
const handler = createHandler({
  env,
  now: () => now,
  openStore: async car => {
    storeReads += 1;
    if (!stores.has(car)) stores.set(car, new Map());
    const entries = stores.get(car);
    return { put: async (day, cutoff, report) => entries.set(day + cutoff, report),
      get: async (day, cutoff) => entries.get(day + cutoff),
      departures: async day => [...entries.keys()].filter(key => key.startsWith(day)).map(key => key.slice(10)),
      nights: async () => [...entries.keys()].map(key => key.slice(0, 10)) };
  },
  fetchPrice: async url => {
    const d = url.searchParams.get('date');
    return new Response(comedFixture(`${d.slice(0, 4)}-${d.slice(4, 6)}-${d.slice(6)}`));
  },
});
async function request(method, authorization, body, url = '/sparc/admin') {
  const out = { headers: {}, setHeader(k, v) { this.headers[k] = v; }, status(code) { this.code = code; return this; },
    json(value) { this.body = value; }, send(value) { this.body = value; } };
  await handler({ url, method, headers: { authorization, 'content-type': 'application/json' }, body }, out);
  return out;
}
const admin = 'Basic ' + Buffer.from('sparc:' + password).toString('base64');
assert.equal((await request('GET', 'Bearer ' + uploadKey)).code, 401);
assert.equal((await request('POST', admin, payload)).code, 401);
assert.equal(storeReads, 0);
assert.equal((await request('POST', 'Bearer ' + uploadKey, { ...payload, night: '2026-02-30' })).code, 400);
payload.secret = sensitive;
payload.sessions[0].vehicleId = vehicleId;
const posted = await request('POST', 'Bearer ' + uploadKey, payload);
assert.equal(posted.body.savedNight, night);
assert.equal(posted.body.savedDeadline, deadline);
await request('POST', 'Bearer ' + uploadKey, { ...payload, events: [] });
const entries = stores.get('ioan');
assert(entries.get(night + deadline).report.events.length > 0);
assert(!JSON.stringify(entries.get(night + deadline)).includes(sensitive));
assert(!JSON.stringify(entries.get(night + deadline)).includes(vehicleId));
const page = await request('GET', admin, undefined, '/sparc/admin?night=2026-12-14&timer=02%3A00');
assert.equal(page.code, 200);
assert(page.body.includes('Scheduled unplug Dec 14 · 7:00 AM CST'));
assert(page.body.includes('Start charging') && page.body.includes('HTTP 200') && page.body.includes('$0.42'));
assert.equal(page.headers['Cache-Control'], 'private, no-store');
assert.equal((await request('GET', admin, undefined, '/sparc/admin?night=2026-12-11')).code, 200);
assert(page.body.includes('<option value="ioan" selected>Ioan’s Tesla</option>'));
assert(page.body.includes('name="car" value="ioan"'));
assert(!page.body.includes(otherKey) && !page.body.includes(uploadKey));
const otherEmpty = await request('GET', admin, undefined, '/sparc/admin?car=example');
assert(otherEmpty.body.includes('SPARC has no departure report for Second Tesla'));
assert(!otherEmpty.body.includes('$0.42'));
const other = structuredClone(payload);
other.car = 'ioan'; // The body cannot choose which car's history is written.
other.sessions = [];
other.events = [{ at: at('04:55'), kind: 'unclean_restart' }];
assert.equal((await request('POST', 'Bearer ' + otherKey, other)).body.savedDeadline, deadline);
const secondPage = await request('GET', admin, undefined, '/sparc/admin?car=example');
assert(secondPage.body.includes('<option value="example" selected>Second Tesla</option>'));
assert(secondPage.body.includes('Pi reported previous unclean shutdown'));
assert(!secondPage.body.includes('Start charging'));
assert(!secondPage.body.includes('$0.42'));
assert(entries.get(night + deadline).report.sessions.length === 1);
assert(stores.get('example').get(night + deadline).report.sessions.length === 0);
assert.equal((await request('GET', admin, undefined, '/sparc/admin?car=unknown')).code, 404);
console.log('SPARC export, private ingest, ComEd billing, and multi-car admin checks passed.');
