// Server-drawn SVG charts for SPARC Admin. One y-axis per chart; hover text lives in data-tip
// (sparc-admin.js shows it), and every chart has a table or list beside it with the same numbers.
const ZONE = 'America/Chicago';
const HOUR = 3_600_000;
const hourLabel = new Intl.DateTimeFormat('en-US', { timeZone: ZONE, hour: 'numeric' });
const clock = new Intl.DateTimeFormat('en-US', { timeZone: ZONE, hour: 'numeric', minute: '2-digit' });
const shortDay = new Intl.DateTimeFormat('en-US', { timeZone: ZONE, month: 'short', day: 'numeric' });
const esc = value => String(value ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]);
const r1 = v => Math.round(v * 10) / 10;
const cents = v => (Math.abs(v) < 10 ? v.toFixed(1) : Math.round(v)) + '¢';
const money = v => (v < 0 ? '−$' : '$') + Math.abs(v).toFixed(2);

function niceStep(span, count) {
  const raw = span / Math.max(1, count);
  const power = 10 ** Math.floor(Math.log10(raw));
  return [1, 2, 2.5, 5, 10].map(m => m * power).find(step => step >= raw) ?? raw;
}
// A bar with a 4px rounded data end, square at the baseline (y0). Works up or down.
function bar(x, y0, y1, w, r = 4) {
  const h = Math.abs(y1 - y0);
  if (h < 0.5) return '';
  const rr = Math.min(r, h, w / 2);
  if (y1 < y0) {
    return `M${r1(x)},${r1(y0)}V${r1(y1 + rr)}Q${r1(x)},${r1(y1)} ${r1(x + rr)},${r1(y1)}H${r1(x + w - rr)}Q${r1(x + w)},${r1(y1)} ${r1(x + w)},${r1(y1 + rr)}V${r1(y0)}Z`;
  }
  return `M${r1(x)},${r1(y0)}V${r1(y1 - rr)}Q${r1(x)},${r1(y1)} ${r1(x + rr)},${r1(y1)}H${r1(x + w - rr)}Q${r1(x + w)},${r1(y1)} ${r1(x + w)},${r1(y1 - rr)}V${r1(y0)}Z`;
}
function frame(W, H, M) {
  return { W, H, M, x0: M.l, x1: W - M.r, y0: M.t, y1: H - M.b };
}
function timeAxis(f, from, to, x) {
  const hours = (to - from) / HOUR;
  const every = hours > 26 ? 4 : hours > 14 ? 2 : 1;
  const out = [];
  for (let t = from; t <= to; t += HOUR) {
    const h = Number(new Intl.DateTimeFormat('en-US', { timeZone: ZONE, hour: 'numeric', hourCycle: 'h23' }).format(t));
    if (h % every) continue;
    out.push(`<text class="ax" x="${r1(x(t))}" y="${f.y1 + 20}" text-anchor="middle">${esc(hourLabel.format(t).replace(' ', ' '))}</text>`);
  }
  return out.join('');
}
function marker(f, x, at, label, anchor) {
  const X = r1(x(at));
  const tx = anchor === 'end' ? X - 6 : X + 6;
  return `<line class="ref" x1="${X}" x2="${X}" y1="${f.y0 - 4}" y2="${f.y1}"/>
    <text class="ref-label" x="${tx}" y="${f.y0 - 10}" text-anchor="${anchor}">${esc(label)}</text>`;
}

// Hourly price bars across the night; the hours the car charged are green.
export function priceChart(n) {
  const f = frame(1000, 270, { l: 46, r: 14, t: 34, b: 30 });
  const { from, to } = n.window;
  const hours = [];
  for (let t = from; t < to; t += HOUR) hours.push(t);
  const values = hours.map(t => n.prices.get(t)).filter(v => v !== undefined);
  if (!values.length) return '<p class="empty">No prices for this night yet</p>';
  const lo = Math.min(0, ...values), hi = Math.max(1, ...values);
  const step = niceStep(hi - lo, 4);
  const top = Math.ceil(hi / step) * step, bottom = Math.floor(lo / step) * step;
  const x = t => f.x0 + (t - from) / (to - from) * (f.x1 - f.x0);
  const y = v => f.y1 - (v - bottom) / (top - bottom) * (f.y1 - f.y0);
  const band = (f.x1 - f.x0) / hours.length;
  const w = Math.min(24, band * 0.72);
  const grid = [];
  for (let v = bottom; v <= top + 1e-9; v += step) {
    grid.push(`<line class="grid${Math.abs(v) < 1e-9 ? ' zero' : ''}" x1="${f.x0}" x2="${f.x1}" y1="${r1(y(v))}" y2="${r1(y(v))}"/><text class="ax" x="${f.x0 - 8}" y="${r1(y(v)) + 4}" text-anchor="end">${esc(cents(v))}</text>`);
  }
  const bars = hours.map(t => {
    const price = n.prices.get(t);
    const kwh = n.hours.get(t) ?? 0;
    const charged = kwh > 0.05;
    const bx = x(t) + (band - w) / 2;
    const tip = `${clock.format(t)} · ${price === undefined ? 'no price' : cents(price) + '/kWh'}${charged ? ` · charged ${kwh.toFixed(1)} kWh${price !== undefined ? ' · ' + money(kwh * price / 100) : ''}` : ''}`;
    const path = price === undefined ? '' : `<path class="${charged ? 'b-charged' : 'b-idle'}" d="${bar(bx, y(0), y(price), w)}"/>`;
    return `${path}<rect class="hit" x="${r1(x(t))}" y="${f.y0}" width="${r1(band)}" height="${f.y1 - f.y0}" data-tip="${esc(tip)}"/>`;
  }).join('');
  const marks = [];
  if (n.plugIn !== null && n.plugIn >= from && n.plugIn <= to) marks.push(marker(f, x, n.plugIn, 'Plugged in ' + clock.format(n.plugIn), 'start'));
  if (n.ready !== null && n.ready >= from && n.ready <= to) marks.push(marker(f, x, n.ready, 'Ready by ' + clock.format(n.ready), 'end'));
  return `<svg class="chart" viewBox="0 0 ${f.W} ${f.H}" role="img" aria-label="Hourly ComEd price, charging hours highlighted">
    ${grid.join('')}${bars}${marks.join('')}${timeAxis(f, from, to, x)}</svg>`;
}

// Battery level through the night, with the target as a reference line.
export function batteryChart(n) {
  const points = n.readings.filter(r => r.battery != null).map(r => ({ t: Date.parse(r.at), v: r.battery, kw: r.kw, state: r.state }));
  if (points.length < 2) return '<p class="empty">Not enough battery readings</p>';
  const f = frame(1000, 190, { l: 46, r: 14, t: 18, b: 30 });
  const { from, to } = n.window;
  const lowest = Math.min(...points.map(p => p.v), n.battery.target ?? 100);
  const bottom = Math.max(0, Math.floor((lowest - 10) / 10) * 10), top = 100;
  const x = t => f.x0 + (Math.min(Math.max(t, from), to) - from) / (to - from) * (f.x1 - f.x0);
  const y = v => f.y1 - (v - bottom) / (top - bottom) * (f.y1 - f.y0);
  const grid = [];
  const step = niceStep(top - bottom, 4);
  for (let v = bottom; v <= top; v += step) grid.push(`<line class="grid" x1="${f.x0}" x2="${f.x1}" y1="${r1(y(v))}" y2="${r1(y(v))}"/><text class="ax" x="${f.x0 - 8}" y="${r1(y(v)) + 4}" text-anchor="end">${v}%</text>`);
  const line = points.map((p, i) => `${i ? 'L' : 'M'}${r1(x(p.t))},${r1(y(p.v))}`).join('');
  const area = `${line}L${r1(x(points.at(-1).t))},${f.y1}L${r1(x(points[0].t))},${f.y1}Z`;
  const target = n.battery.target != null
    ? `<line class="ref" x1="${f.x0}" x2="${f.x1}" y1="${r1(y(n.battery.target))}" y2="${r1(y(n.battery.target))}"/><text class="ref-label" x="${f.x1}" y="${r1(y(n.battery.target)) - 6}" text-anchor="end">Target ${n.battery.target}%</text>`
    : '';
  const first = points[0], last = points.at(-1);
  const labels = `<text class="val" x="${r1(x(first.t)) - 6}" y="${r1(y(first.v)) + 4}" text-anchor="end">${first.v}%</text>
    <circle class="dot" cx="${r1(x(last.t))}" cy="${r1(y(last.v))}" r="4.5"/><text class="val" x="${r1(x(last.t)) + 8}" y="${r1(y(last.v)) + 16}">${last.v}%</text>`;
  const hits = points.map((p, i) => {
    const left = i ? (x(points[i - 1].t) + x(p.t)) / 2 : x(p.t) - 6;
    const right = i < points.length - 1 ? (x(p.t) + x(points[i + 1].t)) / 2 : x(p.t) + 6;
    const tip = `${clock.format(p.t)} · ${p.v}%${p.kw ? ' · ' + p.kw + ' kW' : ''}${p.state && p.state !== 'charging' ? ' · ' + p.state : ''}`;
    return `<rect class="hit" x="${r1(left)}" y="${f.y0}" width="${r1(Math.max(2, right - left))}" height="${f.y1 - f.y0}" data-tip="${esc(tip)}"/>`;
  }).join('');
  return `<svg class="chart" viewBox="0 0 ${f.W} ${f.H}" role="img" aria-label="Battery level through the night">
    ${grid.join('')}<path class="area" d="${area}"/><path class="line" d="${line}"/>${target}${labels}${hits}${timeAxis(f, from, to, x)}</svg>`;
}

// Saved per night (newest on the right). Each bar opens its night.
export function savingsChart(list, hrefFor) {
  const nights = list.slice(0, 14).reverse();
  if (!nights.some(n => n.saved !== null)) return '';
  const f = frame(1000, 180, { l: 54, r: 14, t: 16, b: 30 });
  const values = nights.map(n => n.saved ?? 0);
  const lo = Math.min(0, ...values), hi = Math.max(0.01, ...values);
  const step = niceStep(hi - lo, 3);
  const top = Math.ceil(hi / step) * step, bottom = Math.floor(lo / step) * step;
  const y = v => f.y1 - (v - bottom) / (top - bottom) * (f.y1 - f.y0);
  const band = (f.x1 - f.x0) / nights.length;
  const w = Math.min(24, band * 0.6);
  const grid = [];
  for (let v = bottom; v <= top + 1e-9; v += step) grid.push(`<line class="grid${Math.abs(v) < 1e-9 ? ' zero' : ''}" x1="${f.x0}" x2="${f.x1}" y1="${r1(y(v))}" y2="${r1(y(v))}"/><text class="ax" x="${f.x0 - 8}" y="${r1(y(v)) + 4}" text-anchor="end">${esc(money(v))}</text>`);
  const bars = nights.map((n, i) => {
    const bx = f.x0 + i * band + (band - w) / 2;
    const label = shortDay.format(Date.parse(n.night + 'T18:00:00Z'));
    const tip = `${label} · ${n.saved === null ? 'savings unknown' : 'saved ' + money(n.saved)}${n.cost !== null ? ' · paid ' + money(n.cost) : ''}`;
    const path = n.saved === null ? `<circle class="dot-muted" cx="${r1(bx + w / 2)}" cy="${r1(y(0)) - 3}" r="2.5"/>` : `<path class="${n.saved >= 0 ? 'b-charged' : 'b-neg'}" d="${bar(bx, y(0), y(n.saved), w)}"/>`;
    const show = nights.length <= 8 || i % 2 === (nights.length - 1) % 2;
    return `<a href="${esc(hrefFor(n.night))}">${path}<rect class="hit" x="${r1(f.x0 + i * band)}" y="${f.y0}" width="${r1(band)}" height="${f.y1 - f.y0}" data-tip="${esc(tip)}"/>
      ${show ? `<text class="ax" x="${r1(bx + w / 2)}" y="${f.y1 + 20}" text-anchor="middle">${esc(label)}</text>` : ''}</a>`;
  }).join('');
  return `<svg class="chart" viewBox="0 0 ${f.W} ${f.H}" role="img" aria-label="Money saved each night">${grid.join('')}${bars}</svg>`;
}
