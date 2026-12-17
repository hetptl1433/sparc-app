import { createHash, timingSafeEqual } from 'node:crypto';

const HOUR = 3_600_000;
const DAY = 24 * HOUR;
export const ZONE = 'America/Chicago';
const parts = new Intl.DateTimeFormat('en-CA', {
  timeZone: ZONE, year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit',
  minute: '2-digit', hourCycle: 'h23',
});
const wall = epoch => Object.fromEntries(parts.formatToParts(epoch).map(({ type, value }) => [type, value]));
export const chicagoDate = epoch => {
  const { year, month, day } = wall(epoch);
  return [year, month, day].join('-');
};
export const shiftDay = (day, by) => new Date(Date.parse(day + 'T00:00:00Z') + by * DAY).toISOString().slice(0, 10);
export function localTime(day, hhmm) {
  const requested = Date.parse(day + 'T' + hhmm + ':00Z');
  if (!Number.isFinite(requested)) return null;
  // Chicago is UTC−5 or UTC−6. A repeated time is ambiguous, and a spring-forward time may not exist.
  const choices = [requested + 5 * HOUR, requested + 6 * HOUR].filter(epoch => {
    const { hour, minute } = wall(epoch);
    return chicagoDate(epoch) === day && hour + ':' + minute === hhmm;
  });
  return choices.length === 1 ? choices[0] : null;
}

const digest = value => createHash('sha256').update(value).digest();
export function matchesSecret(supplied, config) {
  return typeof config === 'string' && /^[A-Za-z0-9_-]{43,128}$/.test(config)
    && typeof supplied === 'string' && supplied.length <= 128
    && timingSafeEqual(digest(supplied), digest(config));
}
export function adminAuthorized(header, password) {
  if (typeof header !== 'string' || !/^Basic [A-Za-z0-9+/=]{1,256}$/.test(header)) return false;
  const raw = Buffer.from(header.slice(6), 'base64').toString('utf8');
  return raw.startsWith('sparc:') && matchesSecret(raw.slice(6), password);
}

export const parseStamp = value => typeof value === 'string' && /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z$/.test(value)
  ? Date.parse(value) : NaN;
const bounded = (x, low, high) => Number.isFinite(x) && low <= x && x <= high;
const object = x => x && typeof x === 'object' && !Array.isArray(x);
const list = (x, max) => Array.isArray(x) && x.length <= max;
const n = (x, lo, hi) => x === null || bounded(x, lo, hi);
const STATE = new Set(['charging', 'waiting', 'paused', 'complete', 'unplugged', 'offline']);
const REASON = new Set(['limit_reached', 'stopped', 'unplugged', 'no_power', 'not_observed']);
const EVENTS = new Set(['start_accepted', 'stop_accepted', 'start_failed', 'stop_not_sent_or_failed',
  'wake_requested', 'no_answer', 'away', 'start_while_awake', 'kept_charging', 'unplugged', 'unusual_time',
  'limit_reached', 'plug_in_observed', 'plugged_in_estimate', 'plugged_in_observed', 'command_response',
  'continued_after_recheck', 'boot', 'unclean_restart']);
const COMMANDS = new Set(['wake_up', 'charge_start', 'charge_stop', 'set_charge_limit', 'remove_charge_schedule']);
export function validDay(day) {
  return typeof day === 'string' && /^\d{4}-\d\d-\d\d$/.test(day)
    && Number.isFinite(Date.parse(day)) && shiftDay(day, 0) === day;
}

// Rebuild the report at ingress. Unknown fields and free-form text never reach storage.
export function readReport(raw, now = Date.now()) {
  function require(ok) { if (!ok) throw new RangeError('Invalid SPARC report.'); }
  require(object(raw) && raw.schema === 2 && validDay(raw.night));
  const from = parseStamp(raw.from), to = parseStamp(raw.to);
  const collected = parseStamp(raw.collectedAt);
  require(Number.isFinite(from) && Number.isFinite(to) && from < to && to - from <= 2 * DAY
    && raw.night === chicagoDate(to) && to <= collected && collected <= now + 5 * 60_000);
  const inNight = value => bounded(parseStamp(value), from, to);
  const hourMap = (input, low, high) => {
    require(object(input) && Object.keys(input).length <= 49);
    for (const [at, value] of Object.entries(input)) {
      require(bounded(parseStamp(at), Math.floor(from / HOUR) * HOUR, to - 1)
        && parseStamp(at) % HOUR === 0 && bounded(value, low, high));
    }
    return input;
  };
  require(list(raw.sessions, 24) && list(raw.events, 400) && list(raw.plans, 200));
  const sessions = raw.sessions.map(s => {
    require(object(s) && typeof s.id === 'string' && /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(s.id)
      && inNight(s.start) && (s.end === null || inNight(s.end) && s.end >= s.start)
      && (s.reason === null || REASON.has(s.reason)) && typeof s.partial === 'boolean'
      && n(s.fromBattery, 0, 100) && n(s.toBattery, 0, 100) && n(s.target, 0, 100)
      && n(s.energyKWh, 0, 500) && (s.plugIn === null || inNight(s.plugIn) && s.plugIn <= s.start)
      && (s.teslaTimer === null || inNight(s.teslaTimer)) && list(s.observations, 96));
    return { id: s.id, start: s.start, end: s.end, reason: s.reason, partial: s.partial,
      fromBattery: s.fromBattery, toBattery: s.toBattery, target: s.target, energyKWh: s.energyKWh,
      hours: hourMap(s.hours, 0, 350), plugIn: s.plugIn, teslaTimer: s.teslaTimer,
      observations: s.observations.map(o => {
        require(object(o) && inNight(o.at) && STATE.has(o.state) && n(o.battery, 0, 100) && n(o.kw, 0, 350));
        return { at: o.at, state: o.state, battery: o.battery, kw: o.kw };
      }) };
  });
  require(new Set(sessions.map(s => s.id)).size === sessions.length);
  const events = raw.events.map(e => {
    require(object(e) && inNight(e.at) && EVENTS.has(e.kind));
    if (e.kind !== 'command_response') return { at: e.at, kind: e.kind };
    require(COMMANDS.has(e.command) && Number.isInteger(e.status) && bounded(e.status, 100, 599));
    return { at: e.at, kind: e.kind, command: e.command, status: e.status };
  });
  const plans = raw.plans.map(p => {
    require(object(p) && inNight(p.at) && typeof p.charging === 'boolean' && list(p.intervals, 20));
    return { at: p.at, charging: p.charging, forecastCents: hourMap(p.forecastCents, -1000, 5000),
      intervals: p.intervals.map(i => {
        require(object(i) && inNight(i.start) && bounded(parseStamp(i.end), parseStamp(i.start) + 1, to + DAY));
        return { start: i.start, end: i.end };
      }) };
  });
  return { schema: 2, night: raw.night, from: raw.from, to: raw.to, collectedAt: raw.collectedAt,
    sessions, events, plans };
}

export const COMED = 'https://hourlypricing.comed.com/rrtp/ServletFeed';
export function parseComEdTable(body, day) {
  const text = body.replaceAll('&cent;', '¢').replace(/&#(?:162|x0*a2);/gi, '¢')
    .replaceAll('&nbsp;', ' ').replace(/<[^>]*>/g, ' ');
  const cents = '(n/a|-?\\d+(?:\\.\\d+)?\\s*¢)';
  const rows = [...text.matchAll(new RegExp('(\\d{1,2}):00\\s*([ap])\\.m\\.\\s*' + cents + '\\s*' + cents, 'gi'))];
  const midnight = localTime(day, '00:00');
  const count = (localTime(shiftDay(day, 1), '00:00') - midnight) / HOUR;
  if (rows.length !== count) return new Map();
  const prices = new Map();
  for (const [index, [, label, half, , realtime]] of rows.entries()) {
    const ending = midnight + index * HOUR;
    const hour = Number(wall(ending).hour);
    if (Number(label) % 12 !== hour % 12 || half.toLowerCase() !== (hour < 12 ? 'a' : 'p')) return new Map();
    if (realtime.toLowerCase() === 'n/a') continue;
    const price = Number.parseFloat(realtime);
    if (bounded(price, -1000, 5000)) prices.set(ending - HOUR, price);
  }
  return prices;
}
export async function comedPrices(report, fetchPrice = fetch) {
  const first = chicagoDate(parseStamp(report.from)), through = shiftDay(report.night, 1);
  const days = [];
  for (let day = first; day <= through; day = shiftDay(day, 1)) days.push(day);
  const results = await Promise.allSettled(days.map(async day => {
    const url = new URL(COMED);
    url.searchParams.set('type', 'pricingtabledual');
    url.searchParams.set('date', day.replaceAll('-', ''));
    const response = await fetchPrice(url, { signal: AbortSignal.timeout(6500), redirect: 'error' });
    if (!response.ok) return new Map();
    const body = await response.text();
    return body.length <= 131072 ? parseComEdTable(body, day) : new Map();
  }));
  return new Map(results.flatMap(r => r.status === 'fulfilled' ? [...r.value] : []));
}

const allCost = (buckets, prices) => buckets.size > 0 && [...buckets.keys()].every(at => prices.has(at))
  ? [...buckets].reduce((sum, [hour, kwh]) => sum + kwh * prices.get(hour) / 100, 0) : null;

function immediate(at, energy, kw) {
  const buckets = new Map();
  if (!Number.isFinite(at) || !bounded(kw, 0.5, 80) || energy / kw > 24) return buckets;
  while (energy > 1e-7) {
    const hour = Math.floor(at / HOUR) * HOUR;
    const take = Math.min(energy, (hour + HOUR - at) / HOUR * kw);
    buckets.set(hour, take);
    energy -= take;
    at = hour + HOUR;
  }
  return buckets;
}
const chargePower = session => {
  const readings = session.observations.filter(o => o.state === 'charging' && bounded(o.kw, 0.5, 80))
    .map(o => o.kw).sort((a, b) => a - b);
  return readings[Math.floor(readings.length / 2)] ?? null;
};
function priceSession(session, prices) {
  const energy = session.energyKWh;
  const buckets = new Map(Object.entries(session.hours).map(([at, kwh]) => [parseStamp(at), kwh]));
  const total = [...buckets.values()].reduce((a, b) => a + b, 0);
  const cost = !session.partial && energy > 0 && Math.abs(total - energy) < 0.01
    ? allCost(buckets, prices) : null;
  return { cost, buckets, power: chargePower(session), energy };
}

export function compare(report, rates, fixedTime = null) {
  const sessions = report.sessions.map(session => ({ session, ...priceSession(session, rates) }));
  const sum = values => values.reduce((a, b) => a + b, 0);
  const allPriced = sessions.length > 0 && sessions.every(s => s.cost !== null);
  const actual = allPriced ? sum(sessions.map(s => s.cost)) : null;
  const energy = sessions.length && sessions.every(s => s.energy !== null) ? sum(sessions.map(s => s.energy)) : null;
  const canModel = allPriced && sessions.every(s => s.power !== null);
  const groupCost = (at, group) => {
    const groupEnergy = sum(group.map(s => s.energy));
    const rate = groupEnergy / sum(group.map(s => s.energy / s.power));
    // Compare the same delivered energy within the recorded departure window.
    if (at + groupEnergy / rate * HOUR > parseStamp(report.to) + 1) return null;
    return allCost(immediate(at, groupEnergy, rate), rates);
  };
  const byPlug = new Map();
  for (const entry of sessions) {
    const at = entry.session.plugIn;
    if (at) byPlug.set(at, [...(byPlug.get(at) ?? []), entry]);
  }
  const plugCosts = canModel && sessions.every(s => s.session.plugIn)
    ? [...byPlug].map(([at, group]) => groupCost(parseStamp(at), group)) : [];
  const baseline = plugCosts.length > 0 && plugCosts.every(cost => cost !== null) ? sum(plugCosts) : null;
  const timers = new Set(sessions.map(s => s.session.teslaTimer).filter(Boolean));
  const configured = timers.size === 1 ? parseStamp(timers.values().next().value) : null;
  const fixed = Number.isFinite(fixedTime) ? fixedTime : configured;
  const lastPlug = Math.max(-Infinity, ...sessions.map(s => parseStamp(s.session.plugIn)).filter(Number.isFinite));
  // Model the fixed timer only for a single connection and a start that does not predate a known plug-in.
  const scheduled = canModel && byPlug.size <= 1 && Number.isFinite(fixed) && fixed >= lastPlug
    ? groupCost(fixed, sessions) : null;
  return { sessions, actual, energy, baseline, scheduled, fixed, saved: baseline === null ? null : baseline - actual,
    fixedSaved: scheduled === null ? null : scheduled - actual };
}
