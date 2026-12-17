// Only public rate pages. No identifiers, billing credentials or report contents leave Admin.
export const SOURCES = {
  tesla: 'https://developer.tesla.com/en_US',
  rules: 'https://developer.tesla.com/docs/fleet-api/billing-and-limits',
  supply: 'https://plugin.illinois.gov/understanding-the-price-to-compare/price-to-compare-comed.html',
  hourly: 'https://hourlypricing.comed.com/pricing-table-today/',
  table: 'https://hourlypricing.comed.com/rrtp/ServletFeed?type=pricingtabledual&date=',
};
// Verified 2026-12-16. Fixed electricity tariffs must never be extrapolated.
export const SNAPSHOT = {
  tesla: { commands:1000, data:500, wakes:50 },
  supply: [{first:'2026-10-01',last:'2027-05-31',cents:8.413}],
};
const chicago = new Intl.DateTimeFormat('en-CA',{timeZone:'America/Chicago',year:'numeric',month:'2-digit',day:'2-digit'});
export const localDay = t => chicago.format(t);
const hour = new Intl.DateTimeFormat('en-US',{timeZone:'America/Chicago',hour:'2-digit',hourCycle:'h23'});
const H = 3600000;
const plainText = html => html.replace(/<(script|style)\b[^>]*>[\s\S]*?<\/\1>/gi,' ')
  .replace(/<[^>]*>/g,' ').replace(/&(?:nbsp|#160);/gi,' ').replace(/&(?:cent|#162);/gi,'¢')
  .replace(/&(?:ndash|mdash);/gi,'–').replace(/\s+/g,' ').trim();

export function teslaRates(html) {
  const text = plainText(html);
  const rates = {};
  for (const name of ['commands','data','wakes']) {
    const pattern = new RegExp('\\b'+name+'\\b[^$]{0,120}?\\b([0-9,]+(?:\\.[0-9]+)?)\\s+requests\\s*\\/\\s*\\$1(?![.0-9])','i');
    const amount = Number(pattern.exec(text)?.[1].replaceAll(',',''));
    if (!(amount > 0 && amount <= 1000000)) return null;
    rates[name] = amount;
  }
  return rates;
}

export function supplyRates(html) {
  // Section A only. The headline price to compare also includes transmission.
  const section = plainText(html).match(/A\.\s*Electric Supply\b(.*?)B\.\s*Transmission Services/i)?.[1];
  if (!section) return null;
  const result = [];
  const pattern = /\(([a-z]+ \d{1,2}, \d{4})\s*[-–—]\s*([a-z]+ \d{1,2}, \d{4})\)\s*(\d+(?:\.\d+)?) cents per kWh/gi;
  for (const [,a,b,c] of section.matchAll(pattern)) {
    const start = Date.parse(a+' UTC'), end = Date.parse(b+' UTC');
    if (!(start <= end && end-start < 366*24*H && +c > 0 && +c < 100)) continue;
    const first = new Date(start).toISOString().slice(0,10), last = new Date(end).toISOString().slice(0,10);
    if (result.some(r => r.first <= last && first <= r.last)) return null;
    result.push({first,last,cents:Number(c)});
  }
  return result.length ? result : null;
}

export function fixedCost(n, tariff) {
  if (!n.final || !(n.energy > 0)) return null;
  const first = localDay(n.start), last = localDay(n.end-1);
  const rate = tariff.find(r => r.first <= first && last <= r.last);
  if (rate) return n.energy * rate.cents / 100;
  // A cross-season charge needs complete hourly kWh on both sides.
  let energy = 0, cost = 0;
  for (const [t,kwh] of n.hours) {
    const day = localDay(t);
    const row = tariff.find(r => r.first <= day && day <= r.last);
    if (!row) return null;
    energy += kwh;
    cost += kwh * row.cents / 100;
  }
  return Math.abs(energy - n.energy) < 0.000001 ? cost : null;
}

// ComEd dates label hour END, including the prior day's 11 PM hour.
// Validate all labels, including the repeated hour at the fall clock change.
export function comedTable(html,day,now) {
  const text = plainText(html);
  const rows = [...text.matchAll(/(\d{1,2}):00\s*([ap])\.m\.\s*(n\/a|-?\d+(?:\.\d+)?\s*¢)\s*(n\/a|-?\d+(?:\.\d+)?\s*¢)/gi)];
  const ends = [];
  for (let t=Date.parse(day)+5*H; t<Date.parse(day)+30*H; t+=H) if (localDay(t) === day) ends.push(t);
  if (rows.length !== ends.length || !ends.length) return null;
  const result = {};
  for (const [i, [,label,half,,real]] of rows.entries()) {
    const end = ends[i], h = Number(hour.format(end));
    if (+label !== (h%12 || 12) || half.toLowerCase() !== (h<12?'a':'p')) return null;
    const c = Number(real.replace('¢',''));
    if (end<=now && Number.isFinite(c) && c >= -1000 && c <= 5000)
      result[new Date(end-H).toISOString()] = { c, s:'settled' };
  }
  return result;
}

const caches = new WeakMap();
async function lookup(fetchImpl, url, parse, now, ttl) {
  if (!caches.has(fetchImpl)) caches.set(fetchImpl,new Map());
  const cache = caches.get(fetchImpl);
  const prev = cache.get(url);
  if (prev && now < prev.until) return prev.value;
  const value = (async()=>{
    try {
      const r = await fetchImpl(url,{redirect:'error',signal:AbortSignal.timeout(3200),headers:{Accept:'text/html','User-Agent':'SPARC/1.0'}});
      if (!r.ok) return null;
      const html = await r.text();
      return html.length <= 600000 ? parse(html) : null;
    } catch { return null; }
  })();
  if (cache.size >= 96) cache.delete(cache.keys().next().value);
  cache.set(url,{value,until:now+ttl});
  if (!await value) cache.set(url,{value,until:now+60000});
  return value;
}

export async function publishedRates(fetchImpl,now) {
  const [tesla,supply] = await Promise.all([
    lookup(fetchImpl,SOURCES.tesla,teslaRates,now,6*H),
    lookup(fetchImpl,SOURCES.supply,supplyRates,now,6*H),
  ]);
  const old = SNAPSHOT.supply.filter(r => !supply?.some(s => s.first<=r.last && r.first<=s.last));
  return { tesla:tesla ?? SNAPSHOT.tesla, supply:[...old,...(supply ?? [])],
    teslaOnline:!!tesla, supplyOnline:!!supply };
}

export async function officialHours(days, fetchImpl, now) {
  const tables = await Promise.all(days.map(day =>
    lookup(fetchImpl,SOURCES.table+day.replaceAll('-',''),html=>comedTable(html,day,now),now,15*60000)));
  return Object.assign({},...tables.filter(Boolean));
}
