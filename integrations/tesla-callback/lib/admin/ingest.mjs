// What a SPARC box may send (schema 3, from sparc-pi controller/sparc_controller/admin_report.py).
// Every field is rebuilt here: unknown fields are dropped, text is cut short, numbers are bounded.

export const MAX_BODY = 900_000;
const LIMITS = { log: 1500, journal: 800, sessions: 120, detailed: 60, priceDays: 60, plans: 60 };
const HOUR = 3_600_000;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const ISO = /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,9})?(?:Z|[+-]\d\d:\d\d)$/;

const object = value => value !== null && typeof value === 'object' && !Array.isArray(value);
const text = (value, max) => typeof value === 'string'
  ? value.replace(/[\u0000-\u0008\u000b-\u001f\u007f]/g, ' ').replace(/\s+$/, '').slice(0, max) || null : null;
const word = (value, max = 40) => typeof value === 'string' && /^[a-z][a-z0-9_.-]*$/i.test(value) ? value.slice(0, max) : null;
const num = (value, low, high) => typeof value === 'number' && Number.isFinite(value) && value >= low && value <= high ? value : null;
const bool = value => typeof value === 'boolean' ? value : null;
function stamp(value, now, ahead = 10 * 60_000) {
  if (typeof value !== 'string' || !ISO.test(value)) return null;
  const at = Date.parse(value.replace(/(\.\d{3})\d+/, '$1'));
  return Number.isFinite(at) && at > Date.UTC(2024, 0, 1) && at < now + ahead ? new Date(at).toISOString() : null;
}
const list = (value, max) => Array.isArray(value) ? value.slice(0, max) : [];
function hourMap(value, now) {
  if (!object(value)) return null;
  const out = {};
  for (const [key, kwh] of Object.entries(value).slice(0, 48)) {
    const at = stamp(key, now);
    if (at && Date.parse(at) % HOUR === 0 && num(kwh, 0, 400) !== null) out[at] = (out[at] ?? 0) + kwh;
  }
  return out;
}
function readings(value, now) {
  if (!Array.isArray(value)) return null;
  return value.slice(0, 120).flatMap(r => {
    const at = object(r) ? stamp(r.at, now) : null;
    return at ? [{ at, state: word(r.state), battery: num(r.batteryPercent, 0, 100), kw: num(r.powerKW, 0, 400) }] : [];
  });
}

export function readReport(raw, now = Date.now()) {
  if (!object(raw) || raw.schema !== 3 || !object(raw.box) || !UUID.test(raw.box.id ?? '')) {
    throw new RangeError('Invalid SPARC report.');
  }
  const b = raw.box;
  const carId = raw.carId ?? 'legacy';
  const deadline = stamp(raw.deadline, now);
  if ((raw.carId != null && (typeof carId !== 'string' || !/^[0-9a-f]{32}$/.test(carId))) ||
      (raw.deadline != null && (!deadline || carId === 'legacy'))) throw new RangeError('Invalid car or departure.');
  const remoteBoxId = typeof raw.remoteBoxId === 'string' && UUID.test(raw.remoteBoxId) ? raw.remoteBoxId.toLowerCase() : null;
  const box = {
    id: raw.box.id.toLowerCase(), name: text(b.name, 60) ?? 'SPARC', host: text(b.host, 63),
    version: text(b.version, 40), uptimeS: num(b.uptimeS, 0, 10 * 365 * 86_400), tempC: num(b.tempC, -40, 130),
    mode: word(b.mode),
  };
  const w = object(raw.wifi) ? raw.wifi : null;
  const t = object(raw.tesla) ? raw.tesla : null;
  const c = object(raw.car) ? raw.car : null;
  const p = object(raw.plug) ? raw.plug : null;
  const plan = object(raw.plan) ? raw.plan : null;
  const status = {
    sentAt: stamp(raw.sentAt, now),
    wifi: w && { connected: bool(w.connected), ssid: text(w.ssid, 64) },
    tesla: t && {
      configured: bool(t.configured), authorized: bool(t.authorized), status: word(t.status),
      vehicleName: text(t.vehicleName, 60), commandsReady: bool(t.commandsReady), keyPaired: bool(t.keyPaired),
      error: text(t.error, 200),
    },
    car: c && {
      state: word(c.state), batteryPercent: num(c.batteryPercent, 0, 100), targetPercent: num(c.targetPercent, 0, 100),
      powerKW: num(c.powerKW, 0, 400), pluggedIn: bool(c.pluggedIn), asleep: bool(c.asleep),
      checkedAt: stamp(c.checkedAt, now), virtual: bool(c.virtual),
    },
    plug: p && { status: word(p.status), powerW: num(p.powerW, 0, 20_000), on: bool(p.on), error: text(p.error, 200) },
    plan: plan && {
      start: stamp(plan.start, now, 3 * 86_400_000), end: stamp(plan.end, now, 3 * 86_400_000), source: word(plan.source),
      intervals: list(plan.intervals, 20).flatMap(i => {
        const start = object(i) ? stamp(i.start, now, 3 * 86_400_000) : null, end = object(i) ? stamp(i.end, now, 3 * 86_400_000) : null;
        return start && end && end > start ? [{ start, end }] : [];
      }),
    },
  };
  const log = list(raw.log, 400).flatMap(e => {
    const at = object(e) ? stamp(e.at, now) : null;
    const event = object(e) ? word(e.event) : null;
    return at && event ? [{ at, event, detail: text(e.detail, 400), night: text(e.night, 64) }] : [];
  });
  const journal = list(raw.journal, 400).flatMap(e => {
    const at = object(e) ? stamp(e.at, now) : null;
    const message = object(e) ? text(e.message, 600) : null;
    return at && message ? [{ at, unit: text(e.unit, 80), priority: num(e.priority, 0, 7) ?? 6, message }] : [];
  });
  const sessions = list(raw.sessions, 60).flatMap(s => {
    if (!object(s) || typeof s.id !== 'string' || !UUID.test(s.id)) return [];
    const start = stamp(s.start, now);
    if (!start) return [];
    return [{
      id: s.id.toLowerCase(), start, end: stamp(s.end, now), status: word(s.status), endReason: word(s.endReason),
      vehicleName: text(s.vehicleName, 60), fromPercent: num(s.initialBatteryPercent, 0, 100),
      toPercent: num(s.batteryPercent, 0, 100), targetPercent: num(s.targetBatteryPercent, 0, 100),
      energyPartial: bool(s.energyPartial), energyKWh: num(s.energyKWh, 0, 500), costUSD: num(s.costUSD, -500, 500), costFinal: bool(s.costFinal),
      hours: hourMap(s.hours, now), readings: readings(s.readings, now),
    }];
  });
  const prices = list(raw.prices, 300).flatMap(p => {
    const at = object(p) ? stamp(p.at, now, 2 * 86_400_000) : null;
    const cents = object(p) ? num(p.cents, -1000, 5000) : null;
    return at && cents !== null && Date.parse(at) % HOUR === 0 ? [{ at, cents, status: word(p.status) ?? 'observed' }] : [];
  });
  return { box, carId, deadline, remoteBoxId, status, log, journal, sessions, prices };
}

const newestFirst = (a, b) => (a.at < b.at ? 1 : a.at > b.at ? -1 : 0);
function union(old, fresh, id, limit) {
  const seen = new Map();
  for (const entry of [...fresh, ...(old ?? [])]) {
    const k = id(entry);
    if (!seen.has(k)) seen.set(k, entry);
  }
  return [...seen.values()].sort(newestFirst).slice(0, limit);
}

// A box's saved page: its latest status, plus logs merged across uploads (the Pi itself keeps only the last few).
// Settled prices win over anything provisional; a later upload fills hours that weren't known yet.
const RANK = { settled: 4, observed: 3, provisional: 2, current: 1, dayAhead: 0 };
function mergePrices(saved, fresh, receivedAt) {
  const prices = { ...(saved ?? {}) };
  for (const p of fresh) {
    const old = prices[p.at];
    if (!old || (RANK[p.status] ?? 1) >= (RANK[old.s] ?? 1)) prices[p.at] = { c: p.cents, s: p.status };
  }
  const cutoff = Date.parse(receivedAt) - LIMITS.priceDays * 86_400_000;
  return Object.fromEntries(Object.entries(prices).filter(([at]) => Date.parse(at) >= cutoff).sort());
}
// A night is named by the evening it starts: a charge from noon Dec 13 to noon Dec 14 belongs to Dec 13.
const nightFmt = new Intl.DateTimeFormat('en-CA', { timeZone: 'America/Chicago', year: 'numeric', month: '2-digit', day: '2-digit' });
const localHour = new Intl.DateTimeFormat('en-US', { timeZone: 'America/Chicago', hour: '2-digit', hourCycle: 'h23' });
export const nightOf = at => {
  const time = Date.parse(at);
  const date = nightFmt.format(time);
  return Number(localHour.format(time)) < 12 ? new Date(Date.parse(date) - 24 * HOUR).toISOString().slice(0, 10) : date;
};

// One independent history per box-scoped car. Pre-upgrade reports stay unassigned.
export function histories(record) {
  if (!record) return {};
  const { otherCars = {}, ...current } = record;
  return { [current.carId ?? 'legacy']: current, ...otherCars };
}

export function merge(record, report, receivedAt) {
  const cars = histories(record);
  const carId = report.carId ?? 'legacy';
  const saved = cars[carId];
  const deadline = report.deadline;
  if (deadline && saved?.receipts?.includes(deadline)) return record;
  const doc = mergeCar(saved, report, receivedAt);
  doc.carId = carId;
  doc.remoteBoxId = report.remoteBoxId ?? null;
  if (deadline) {
    doc.receipts = [...(saved?.receipts ?? []), deadline].slice(-120);
    doc.deadline = deadline;
  }
  if (saved?.deadline && (!deadline || deadline < saved.deadline)) {
    for (const k of ['box', 'status', 'receivedAt', 'deadline', 'remoteBoxId']) doc[k] = saved[k];
    doc.receipts ??= saved.receipts;
  }
  cars[carId] = doc;
  // A delayed delivery must not replace a newer car's status.
  const latest = Object.keys(cars).sort((a, b) => (cars[b].deadline ?? '').localeCompare(cars[a].deadline ?? ''))[0];
  const current = cars[latest];
  delete cars[latest];
  return { ...current, otherCars: cars };
}

function mergeCar(saved, report, receivedAt) {
  const stale = saved?.deadline && (!report.deadline || saved.deadline > report.deadline);
  const sessions = new Map((saved?.sessions ?? []).map(s => [s.id, s]));
  for (const s of report.sessions) {
    const old = sessions.get(s.id);
    if (stale && old) continue;
    // An upload without details (older session) keeps the details an earlier upload sent.
    sessions.set(s.id, { ...s, hours: s.hours ?? old?.hours ?? null, readings: s.readings ?? old?.readings ?? null });
  }
  const plans = { ...(saved?.plans ?? {}) };
  const plan = report.status.plan;
  if (plan?.start && plan?.end && (!stale || !plans[nightOf(plan.end)])) plans[nightOf(plan.end)] = { ...plan, seenAt: receivedAt };
  return {
    id: report.box.id,
    receivedAt,
    firstSeenAt: saved?.firstSeenAt ?? receivedAt,
    uploads: (saved?.uploads ?? 0) + 1,
    box: report.box,
    status: report.status,
    log: union(saved?.log, report.log, e => e.at + '|' + e.event + '|' + e.detail, LIMITS.log),
    journal: union(saved?.journal, report.journal, e => e.at + '|' + e.unit + '|' + e.message, LIMITS.journal),
    sessions: [...sessions.values()].sort((a, b) => (a.start < b.start ? 1 : -1)).slice(0, LIMITS.sessions)
      .map((s, i) => (i < LIMITS.detailed ? s : { ...s, readings: null })),
    prices: mergePrices(saved?.prices, report.prices ?? [], receivedAt),
    plans: Object.fromEntries(Object.entries(plans).sort().slice(-LIMITS.plans)),
    // When SPARC last told the owner about a problem on its own (see api/admin.js).
    ...(saved?.autoNotifiedAt ? { autoNotifiedAt: saved.autoNotifiedAt } : {}),
  };
}
