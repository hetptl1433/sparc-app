// Nights: a box's charges grouped by the evening they start, priced hour by hour with ComEd's supply
// prices the box sent, and compared with charging the same energy right at plug-in.
import { nightOf } from './ingest.mjs';

const HOUR = 3_600_000;
const ms = at => Date.parse(at);
const floorHour = t => Math.floor(t / HOUR) * HOUR;
const iso = t => new Date(t).toISOString();
const median = values => {
  const sorted = values.filter(Number.isFinite).sort((a, b) => a - b);
  return sorted.length ? sorted[Math.floor(sorted.length / 2)] : null;
};
const PLUG_EVENTS = new Set(['plugged_in', 'plug_in_time']);

// Same energy, delivered from `start` at `kw` until done.
function immediate(start, energy, kw) {
  const buckets = new Map();
  if (!(kw > 0.5) || !(energy > 0) || energy / kw > 30) return buckets;
  let at = start, left = energy;
  while (left > 1e-9) {
    const hour = floorHour(at);
    const take = Math.min(left, (hour + HOUR - at) / HOUR * kw);
    buckets.set(hour, (buckets.get(hour) ?? 0) + take);
    left -= take;
    at = hour + HOUR;
  }
  return buckets;
}
function priced(buckets, prices) {
  let cost = 0;
  for (const [hour, kwh] of buckets) {
    const price = prices.get(hour);
    if (price === undefined) return null;
    cost += kwh * price / 100;
  }
  return buckets.size ? cost : null;
}

export function nights(doc) {
  const prices = new Map(Object.entries(doc?.prices ?? {}).map(([at, p]) => [ms(at), p.c]));
  const settled = new Map(Object.entries(doc?.prices ?? {}).filter(([, p]) => p.s === 'settled').map(([at, p]) => [ms(at), p.c]));
  const groups = new Map();
  for (const s of doc?.sessions ?? []) {
    const key = nightOf(s.start);
    groups.set(key, [...(groups.get(key) ?? []), s]);
  }
  const plugs = (doc?.log ?? []).filter(e => PLUG_EVENTS.has(e.event)).map(e => ms(e.at));
  const result = [];
  for (const [night, list] of groups) {
    const sessions = list.sort((a, b) => ms(a.start) - ms(b.start));
    const first = ms(sessions[0].start);
    const last = Math.max(...sessions.map(s => ms(s.end ?? s.readings?.at(-1)?.at ?? s.start)));
    // Plug-in: the last plug-in the box logged before SPARC first started charging, the same evening.
    const plugIn = plugs.filter(t => t <= first && first - t < 16 * HOUR).sort((a, b) => b - a)[0] ?? null;
    const plan = doc?.plans?.[night] ?? null;
    const energy = sessions.every(s => s.energyKWh != null) ? sessions.reduce((a, s) => a + s.energyKWh, 0) : null;

    // Energy by hour: what the car reported; cost: the box's own figure, else hours × prices.
    const hours = new Map();
    for (const s of sessions) for (const [at, kwh] of Object.entries(s.hours ?? {})) hours.set(ms(at), (hours.get(ms(at)) ?? 0) + kwh);
    const boxCost = sessions.every(s => s.costUSD != null) ? sessions.reduce((a, s) => a + s.costUSD, 0) : null;
    const cost = boxCost ?? (energy !== null && Math.abs([...hours.values()].reduce((a, b) => a + b, 0) - energy) < 0.05 ? priced(hours, prices) : null);
    const final = sessions.every(s => s.end && !s.energyPartial && s.costFinal === true && s.costUSD != null);

    const kw = median(sessions.flatMap(s => (s.readings ?? []).filter(r => r.state === 'charging' && r.kw > 0.5).map(r => r.kw)));
    const replugged = plugs.some(t => first < t && t <= last) ||
      (doc.log ?? []).some(e => e.event === 'unplugged' && plugIn < ms(e.at) && ms(e.at) < last);
    const baseline = final && !replugged && plugIn !== null && energy !== null
      ? priced(immediate(plugIn, energy, kw), settled) : null;
    const saved = baseline !== null && cost !== null ? baseline - cost : null;

    const readings = sessions.flatMap(s => s.readings ?? []);
    const battery = {
      from: sessions[0].fromPercent ?? readings[0]?.battery ?? null,
      to: sessions.at(-1).toPercent ?? readings.at(-1)?.battery ?? null,
      target: sessions.at(-1).targetPercent ?? null,
    };
    const ready = plan?.end ? ms(plan.end) : null;
    // The chart's window: from 4 PM (or plug-in) to 9 AM (or ready-by / the last reading), whole hours.
    const evening = ms(night + 'T22:00:00Z'); // 4 PM in Chicago during CST, 5 PM in CDT: close enough to start on
    const from = floorHour(Math.min(evening, plugIn ?? Infinity, first));
    const to = floorHour(Math.max(evening + 17 * HOUR, ready ?? 0, last) + HOUR - 1);
    result.push({
      night, sessions, plugIn, ready, plan, energy, cost, final, baseline, saved, kw,
      percent: saved !== null && baseline > 0 ? saved / baseline : null,
      avgCents: cost !== null && energy ? cost / energy * 100 : null,
      baselineCents: baseline !== null && energy ? baseline / energy * 100 : null,
      start: first, end: last, battery, readings, hours,
      chargedFrom: first, chargedTo: last,
      window: { from, to: Math.min(to, from + 36 * HOUR) },
      prices,
    });
  }
  return result.sort((a, b) => (a.night < b.night ? 1 : -1));
}

export function totals(list) {
  const sum = key => list.every(n => n[key] !== null) ? list.reduce((a, n) => a + n[key], 0) : null;
  const known = list.filter(n => n.saved !== null);
  return {
    nights: list.length, energy: sum('energy'), cost: sum('cost'),
    saved: known.length ? known.reduce((a, n) => a + n.saved, 0) : null, savedNights: known.length,
  };
}
export { iso as isoTime };
