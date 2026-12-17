// Chicago evening dates, with calendar arithmetic independent of the server's time zone.
import { nightOf } from './ingest.mjs';
import { nights } from './nights.mjs';
import { fixedCost, SNAPSHOT, localDay, officialHours, publishedRates } from './rates.mjs';

const H = 3600000;
const isoDay = ms => new Date(ms).toISOString().slice(0, 10);
const shift = (date, days) => isoDay(Date.parse(date) + days * 86400000);
export const validDay = d => /^20\d\d-\d\d-\d\d$/.test(d) && Number.isFinite(Date.parse(d)) && isoDay(d) === d;

export function periodOf(date, period) {
  const monthly = period === 'month', weekly = period === 'week';
  const first = monthly ? date.slice(0, 7) + '-01' : weekly ? shift(date, -(new Date(date).getUTCDay() + 6) % 7) : date;
  const next = monthly ? shift(first, 32).slice(0, 7) + '-01' : shift(first, weekly ? 7 : 1);
  return { first, last: shift(next, -1), prev: shift(first, -1), next };
}

// The current upload contains sampled readings, not an HTTP request ledger.
// A session opens on an accepted start, which can also appear in the routine log.
function usageFor(n, events, rates) {
  const data = new Set((n?.readings ?? []).map(r=>r.at)).size;
  const count = name => events.filter(e=>e.event===name).length;
  const starts = Math.max(count('charge_start'), (n?.sessions ?? []).filter(s=>s.readings?.length).length);
  const commands = starts + count('charge_stop') + count('set_charge_limit');
  const wakes = count('wake');
  if (!data && !commands && !wakes) return null;
  return { data, commands, wakes, cost:data/rates.data + commands/rates.commands + wakes/rates.wakes };
}

function calculatedSupply(n, doc) {
  if (!n || !(n.energy>0) || !n.sessions.every(s=>s.end && !s.energyPartial)) return n;
  let kwh = 0, cost = 0, observed = false;
  for (const [hour,energy] of n.hours) {
    if (!energy) continue;
    const price = doc.prices?.[new Date(hour).toISOString()];
    if (!['settled','observed'].includes(price?.s)) return n;
    if (price.s==='observed') observed = true;
    kwh += energy;
    cost += energy*price.c/100;
  }
  if (!kwh || Math.abs(kwh-n.energy) > 0.000001) return n;
  // A recomputed cost requires settlement for every charged hour.
  if (observed) return n;
  return { ...n, cost, final:true, calculated:true, observed };
}

function hindsight(n, doc) {
  const intervals = n.sessions.map(s => [Date.parse(s.start), Date.parse(s.end)]);
  const from = n.plugIn;
  const deadline = (doc.receipts ?? []).filter(d => nightOf(d) === n.night)
    .map(Date.parse).filter(t => t >= n.end).sort((a,b) => a-b)[0] ?? n.ready;
  const changes = (doc.log ?? []).filter(e => ['unplugged','plugged_in','plug_in_time'].includes(e.event)
    && Date.parse(e.at) > from && Date.parse(e.at) < deadline).sort((a,b) => Date.parse(a.at) - Date.parse(b.at));
  const until = changes[0]?.event === 'unplugged' ? Date.parse(changes[0].at) : deadline;
  const fail = reason => ({ reason, from, until, intervals });
  if (!n.final || !(n.energy > 0)) return fail('Waiting for final energy and cost');
  if (from == null || until == null) return fail('Missing plug-in or departure time');
  if (changes.some(e => e.event !== 'unplugged' && Date.parse(e.at) < until) || n.end > until ||
      until - from > 36 * H || intervals.some(([a,b],i) => !(b > a) || (i && intervals[i-1][1] > a)))
    return fail('No single verified charging window');
  const duration = intervals.reduce((total,[a,b]) => total + b-a, 0);
  const slots = [];
  for (let t = from; t < until;) {
    const hour = Math.floor(t / H) * H, end = Math.min(until, hour + H);
    const price = doc.prices?.[new Date(hour).toISOString()];
    if (!price || !['observed','settled'].includes(price.s)) return fail('Incomplete hourly prices');
    slots.push({ start: t, end, cents: price.c });
    t = end;
  }

  // Piecewise-constant rates: a continuous minimum touches an hour or window boundary at one end.
  const costAt = start => slots.reduce((sum, s) => sum + s.cents *
    Math.max(0, Math.min(start + duration, s.end) - Math.max(start, s.start)), 0) * n.energy / duration / 100;
  const continuous = slots.flatMap(s => [s.start, s.end - duration])
    .filter(t => t >= from && t + duration <= until).sort((a,b) => a-b)
    .map(t => ({ cost: costAt(t), intervals: [[t,t+duration]] }))
    .reduce((a,b) => a.cost <= b.cost ? a : b);
  const parts = [];
  let left = duration, cost = 0;
  for (const s of [...slots].sort((a,b) => a.cents - b.cents)) {
    if (!left) break;
    const take = Math.min(left, s.end - s.start);
    parts.push([s.start, s.start + take]);
    cost += take / duration * n.energy * s.cents / 100;
    left -= take;
  }
  const split = [];
  for (const [a,b] of parts.sort(([a],[b]) => a-b)) {
    if (split.at(-1)?.[1] === a) split.at(-1)[1] = b;
    else split.push([a,b]);
  }
  return { from, until, intervals, slots, continuous, split, cost, immediate: costAt(from), duration };
}

function issues(doc) {
  const logs = (doc.log ?? []).slice().sort((a,b) => Date.parse(a.at)-Date.parse(b.at));
  const result = [];
  for (const [i,e] of logs.entries()) {
    if (!/(^|[_.-])(fail(ed|ure)?|error|timeout|unrecoverable|aborted|exhausted|no_power)([_.-]|$)/i.test(e.event)) continue;
    const night = nightOf(e.at);
    const action = e.event.replace(/_(failed|error|timeout|unrecoverable|aborted|exhausted)$/, '');
    const match = logs.slice(i+1).find(l => {
      if (nightOf(l.at) !== night || l.at <= e.at) return false;
      return (l.event === action && action !== e.event) ||
        [action+'_recovered', action+'_success', action+'_exhausted', action+'_aborted', action+'_unrecoverable','unplugged'].includes(l.event);
    });
    const terminal = /(?:^|_)(unrecoverable|aborted|exhausted)$/;
    const evidence = terminal.test(e.event) ? e : match?.event === 'unplugged' ? null : match;
    result.push({ night, at: e.at, type: e.event, detail: e.detail, evidence,
      outcome: !evidence ? 'unknown' : terminal.test(evidence.event) ? 'failed' : 'recovered' });
  }
  for (const e of doc.journal ?? []) {
    if (e.priority > 3) continue;
    const type = /getaddrinfo|dns|name resolution/i.test(e.message) ? 'DNS' :
      /\b408\b/.test(e.message) ? 'HTTP 408' : /timeout|timed out/i.test(e.message) ? 'Timeout' : e.unit || 'System';
    result.push({ night: nightOf(e.at), at: e.at, type, detail: e.message, outcome: 'unknown' });
  }
  return result.sort((a,b) => b.at.localeCompare(a.at));
}

const sum = (list, key) => list.length ? list.reduce((total,n) => total+n[key],0) : null;
export function analytics(doc, costs, date, period, now, rates = SNAPSHOT) {
  const charges = nights(doc), errors = issues(doc);
  const keys = new Set([...charges.map(n => n.night), ...errors.map(e => e.night),
    ...(doc.receipts ?? []).map(nightOf), ...(doc.log ?? []).map(e => nightOf(e.at))]);
  const latest = [...keys].sort().at(-1) ?? nightOf(new Date(now).toISOString());
  const anchor = validDay(date) ? date : latest;
  const range = periodOf(anchor,period);
  const inRange = d => d >= range.first && d <= range.last;
  const events = errors.filter(e => inRange(e.night));
  const groups = new Map();
  for (const e of events) {
    if (!groups.has(e.type)) groups.set(e.type, []);
    groups.get(e.type).push(e);
  }
  const rows = [...keys].filter(inRange).sort().reverse().map(night => {
    const n = calculatedSupply(charges.find(n => n.night === night), doc);
    const best = n && hindsight(n, doc);
    const benchmark = n && fixedCost(n,rates.supply);
    const usage = usageFor(n,(doc.log ?? []).filter(e=>nightOf(e.at)===night),rates.tesla);
    const override = costs[night] ?? null;
    const api = override ?? usage?.cost ?? null;
    const saved = benchmark != null ? benchmark - n.cost : null;
    return { night, n, best, api, usage, override, saved, fixed: benchmark, cost: n?.final ? n.cost : null,
      energy: n && n.sessions.every(s => s.end && !s.energyPartial) ? n.energy : null,
      optimum: best?.cost, continuous: best?.continuous?.cost, immediate: best?.immediate,
      errors: events.filter(e => e.night === night) };
  });
  const compared = key => {
    const list = rows.filter(r => r[key] != null);
    const cost = sum(list,key), actual = sum(list,'cost');
    return { count: list.length, cost, actual, gain: list.length ? cost-actual : null };
  };
  const complete = rows.filter(r => r.cost != null);
  const energyRows = rows.filter(r => r.energy != null);
  const billed = rows.filter(r => r.api != null);
  const net = rows.filter(r => r.saved != null && r.api != null);
  const estimated = billed.filter(r=>r.override == null);
  const overrides = billed.filter(r=>r.override != null);
  const usage = Object.fromEntries(['data','commands','wakes'].map(k=>[k,estimated.reduce((a,r)=>a+r.usage[k],0)]));
  return { rows, range, anchor, latest, events, period, rates, usage, estimated:estimated.length,
    overrides:overrides.length, overrideTotal:sum(overrides,'api'),
    estimatedNet:net.some(r=>r.override == null),
    groups: [...groups].sort((a,b) => b[1].length - a[1].length),
    logs: (doc.log ?? []).filter(e => inRange(nightOf(e.at))).length,
    journal: (doc.journal ?? []).filter(e => inRange(nightOf(e.at))).length,
    count: rows.filter(r => r.n).length, energy: sum(energyRows,'energy'), energyCount: energyRows.length,
    cost: sum(complete,'cost'), priced: complete.length, api: sum(billed,'api'), billed: billed.length,
    net: net.length ? sum(net,'saved')-sum(net,'api') : null, netCount: net.length,
    fixed: compared('fixed'), immediate: compared('immediate'), optimum: compared('optimum'), continuous: compared('continuous') };
}

// A departure upload can precede the last price sample. Read only public calendar
// dates from ComEd. Use UTC sample timestamps to keep repeated local hours separate.
export async function withObservedPrices(doc, costs, date, period, now, fetchPrices = fetch, rates = SNAPSHOT) {
  const original = analytics(doc,costs,date,period,now,rates);
  const gaps = original.rows.map(r => r.best).filter(b => b?.reason === 'Incomplete hourly prices');
  if (!gaps.length) return original;
  const days = gaps.flatMap(b => [b.from, b.until]).map(t =>
    new Intl.DateTimeFormat('en-CA',{timeZone:'America/Chicago'}).format(t).replaceAll('-','')).sort();
  if (!days.every(d => /^\d{8}$/.test(d)) || Math.max(...gaps.map(g=>g.until))-Math.min(...gaps.map(g=>g.from)) > 36*24*H) return original;
  const url = 'https://hourlypricing.comed.com/api?type=5minutefeed&datestart='+days[0]+'0000&dateend='+days.at(-1)+'2359';
  try {
    const response = await fetchPrices(url, { redirect:'error', signal:AbortSignal.timeout(4500) });
    if (!response.ok) return original;
    const data = await response.json();
    if (!Array.isArray(data) || data.length > 12000) return original;
    const samples = new Map();
    for (const e of data) {
      const t = Number(e?.millisUTC), c = Number(e?.price);
      if (!Number.isSafeInteger(t) || t % 300000 !== 0 || t > now ||
          !/^-?\d+(?:\.\d+)?$/.test(String(e?.price)) || !Number.isFinite(c) || c < -1000 || c > 5000) continue;
      samples.set(t, samples.has(t) && samples.get(t) !== c ? NaN : c);
    }
    const prices = {...doc.prices};
    const added = new Set();
    for (const {from,until} of gaps) {
      for (let t = Math.floor(from/H)*H; t < until && t+H <= now; t+=H) {
        const key = new Date(t).toISOString();
        if (['settled','observed'].includes(prices[key]?.s)) continue;
        const chunk = Array.from({length:12}, (_,i) => samples.get(t+i*300000));
        if (!chunk.every(Number.isFinite)) continue;
        prices[key] = { c:chunk.reduce((a,b) => a+b,0)/12, s:'observed' };
        added.add(key);
      }
    }
    if (!added.size) return original;
    return { ...analytics({...doc,prices},costs,date,period,now,rates), added:added.size };
  } catch {
    return original;
  }
}

// Fetch at most four public day tables. Prioritize recent hours without an
// official price. Larger ranges reuse the box's ComEd history and five-minute feed.
export async function pricedAnalytics(doc,costs,date,period,now,fetchImpl = fetch) {
  const base = analytics(doc,costs,date,period,now);
  if (!base.rows.length) return base;
  const wanted = new Set();
  for (const {n,best} of base.rows) {
    if (!n) continue;
    for (const t of n.hours.keys()) if (t+H<=now) wanted.add(t);
    if (best?.from && best.until && best.until-best.from<=36*H)
      for (let t=Math.floor(best.from/H)*H;t<best.until && t+H<=now;t+=H) wanted.add(t);
  }
  const settled = t=>doc.prices?.[new Date(t).toISOString()]?.s==='settled';
  const days = [...new Set([...wanted].sort((a,b)=>Number(settled(a))-Number(settled(b)) || b-a)
    .map(t=>localDay(t+H)))].slice(0,4);
  const [rates, table] = await Promise.all([publishedRates(fetchImpl,now),officialHours(days,fetchImpl,now)]);
  const prices = {...doc.prices};
  let checked=0;
  for (const t of wanted) {
    const key = new Date(t).toISOString();
    if (table[key]) {
      prices[key]=table[key];
      checked++;
    }
  }
  const result = await withObservedPrices({...doc,prices},costs,date,period,now,fetchImpl,rates);
  return {...result, checked, wanted:wanted.size};
}
