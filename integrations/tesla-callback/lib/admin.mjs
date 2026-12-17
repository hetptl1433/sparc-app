import { ZONE, chicagoDate, parseStamp, shiftDay } from './diagnostics.mjs';

const escape = value => String(value ?? '').replace(/[&<>"']/g, c => ({
  '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;',
})[c]);
const dateFormat = new Intl.DateTimeFormat('en-US', { timeZone: ZONE, month: 'short', day: 'numeric' });
const clock = new Intl.DateTimeFormat('en-US', { timeZone: ZONE, hour: 'numeric', minute: '2-digit', timeZoneName: 'short' });
const precise = new Intl.DateTimeFormat('en-US', { timeZone: ZONE, hour: 'numeric', minute: '2-digit', second: '2-digit', timeZoneName: 'short' });
function time(at, seconds = false) {
  if (at === null || at === undefined || !Number.isFinite(typeof at === 'number' ? at : Date.parse(at))) return '—';
  const epoch = typeof at === 'number' ? at : Date.parse(at);
  return dateFormat.format(epoch) + ' · ' + (seconds ? precise : clock).format(epoch);
}
const dollars = new Intl.NumberFormat('en-US', { style: 'currency', currency: 'USD' });
const money = value => value === null ? 'Unavailable' : dollars.format(Math.abs(value) < 0.005 ? 0 : value);
const metric = (value, suffix) => value == null ? '—' : new Intl.NumberFormat('en-US', { maximumFractionDigits: 2 }).format(value) + suffix;
const label = Object.freeze({
  start_accepted: 'SPARC start accepted', stop_accepted: 'SPARC stop accepted',
  start_failed: 'Start blocked or failed', stop_not_sent_or_failed: 'Stop blocked or failed',
  wake_requested: 'Wake requested', no_answer: 'No response to SPARC’s charging prompt', away: 'Vehicle reported away',
  start_while_awake: 'Start while the car is awake', kept_charging: 'Decision to keep charging',
  unplugged: 'Unplugged', unusual_time: 'Unusual plug-in time', limit_reached: 'Charge limit reached',
  plug_in_observed: 'Plug-in noted by routine', plugged_in_estimate: 'Estimated plug-in time',
  plugged_in_observed: 'Cable detected', continued_after_recheck: 'Stop canceled after plan and wake check',
  boot: 'Pi boot recorded', unclean_restart: 'Pi reported previous unclean shutdown',
  stopped: 'Charge stopped', no_power: 'No charging power', not_observed: 'End was not observed',
  charge_start: 'Start charging', charge_stop: 'Stop charging', wake_up: 'Wake vehicle',
  set_charge_limit: 'Set charge limit', remove_charge_schedule: 'Remove charging schedule',
});
const titleFor = kind => label[kind] ?? kind;
const table = (caption, headers, rows) => `<div class="scroll"><table><caption>${escape(caption)}</caption><thead><tr>${headers.map(header => '<th scope="col">' + escape(header) + '</th>').join('')}</tr></thead><tbody>${rows.map(row => '<tr>' + row.map(cell => '<td>' + escape(cell) + '</td>').join('') + '</tr>').join('')}</tbody></table></div>`;

function costPanel(result) {
  return `<div class="stats">
    <div><span>Energy added</span><strong>${metric(result.energy, ' kWh')}</strong></div>
    <div><span>Recorded supply cost</span><strong>${money(result.actual)}</strong></div>
    <div><span>Immediate at plug-in</span><strong>${money(result.baseline)}</strong></div>
    <div><span>Savings vs. immediate</span><strong>${money(result.saved)}</strong></div>
  </div>
  <p class="muted">Costs use ComEd’s real-time hourly energy prices and Tesla’s reported energy. Delivery, taxes, and charging losses are excluded. A missing rate, unobserved charging, or unknown plug-in time can leave a result unavailable. Negative savings means the recorded charge cost more.</p>
  ${Number.isFinite(result.fixed) ? `<p>Fixed start comparison for ${time(result.fixed)} <strong>${money(result.scheduled)}</strong> · Savings ${money(result.fixedSaved)}</p>` : ''}`;
}

function renderSessions(result) {
  if (!result.sessions.length) return '<p>No SPARC-started session was recorded in this window.</p>';
  return result.sessions.map(({ session: s, cost, power }) => `<article>
      <h3>${time(s.start)} → ${s.end ? time(s.end) : 'End unconfirmed'}</h3>
      <p>${metric(s.fromBattery, '%')} → ${metric(s.toBattery, '%')} · Target ${metric(s.target, '%')} · ${metric(s.energyKWh, ' kWh')} · ${metric(power, ' kW')} observed · ${money(cost)}</p>
      <p class="muted">${escape(s.reason ? titleFor(s.reason) : 'No recorded completion reason')}${s.partial ? ' · Incomplete observation' : ''}${s.plugIn ? ' · Plug-in estimated ' + time(s.plugIn) : ''}</p>
      ${s.observations.length ? `<details><summary>Vehicle readings (${s.observations.length})</summary>
      ${table('Tesla power and battery readings', ['Chicago time', 'State', 'Battery', 'Power'],
        s.observations.map(o => [time(o.at, true), o.state, metric(o.battery, '%'), metric(o.kw, ' kW')]))}</details>` : ''}
    </article>`).join('');
}

export function renderAdmin({ car, cars, report, result, rates, night, nights, timer, timerError, receivedAt, departures }) {
  const urlFor = (d, departure) => {
    const query = new URLSearchParams({ car: car.id, night: d });
    if (departure) query.set('departure', departure);
    if (timer) query.set('timer', timer);
    return '/sparc/admin?' + escape(query.toString());
  };
  const menu = nights.length ? `<nav aria-label="Recent reports">${nights.slice(0, 8).map(d => (
    `<a href="${urlFor(d)}"${d === night ? ' aria-current="page"' : ''}>${escape(d)}</a>`
  )).join('')}</nav>` : '';
  const delivery = report && receivedAt ? parseStamp(receivedAt) - parseStamp(report.to) : null;
  const delay = delivery !== null && delivery >= 120000 ? ' · Delivered ' + Math.floor(delivery / 60000) + ' min after scheduled unplug' : '';
  const versions = departures.length > 1 ? `<nav aria-label="Scheduled unplug times">${departures.map(at => (
    `<a href="${urlFor(night, at)}"${at === report?.to ? ' aria-current="page"' : ''}>${time(at)}</a>`
  )).join('')}</nav>` : '';
  const latestPlan = report?.plans.at(-1);
  const kwhByHour = new Map();
  for (const row of result?.sessions ?? []) for (const [hour, kwh] of row.buckets) {
    kwhByHour.set(hour, (kwhByHour.get(hour) ?? 0) + kwh);
  }
  const hours = [];
  if (report) for (let t = Math.floor(Date.parse(report.from) / 3_600_000) * 3_600_000; t < Date.parse(report.to); t += 3_600_000) hours.push(t);
  return `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>SPARC Charging Admin</title><link rel="stylesheet" href="/sparc-admin.css"></head>
<body><main>
  <header><span class="brand">SPARC</span><h1>Charging Admin</h1><p class="muted">${escape(car.name)} · Chicago time</p></header>
  <form action="/sparc/admin" method="get" aria-label="Choose a car">
    <label>Car<select name="car">${cars.map(option =>
      `<option value="${escape(option.id)}"${option.id === car.id ? ' selected' : ''}>${escape(option.name)}</option>`
    ).join('')}</select></label>
    <button type="submit">View car</button>
  </form>
  <form action="/sparc/admin" method="get" aria-label="Filter reports for ${escape(car.name)}">
    <input type="hidden" name="car" value="${escape(car.id)}">
    <label>Departure date<input name="night" type="date" value="${escape(night)}" required></label>
    <label>Compare with a fixed start <small>Optional</small><input name="timer" type="time" value="${escape(timer)}"></label>
    ${report && departures.length > 1 ? `<input type="hidden" name="departure" value="${escape(report.to)}">` : ''}
    <button type="submit">View report</button>
  </form>${menu}${versions}
  ${timerError ? '<p role="status">Choose a fixed start that occurred once during the scheduled charging window.</p>' : ''}
  ${report ? `
    <section><h2>Overnight summary</h2><p class="muted">Window opened ${time(report.from)} · Scheduled unplug ${time(report.to)}</p><p class="muted">Received ${time(receivedAt)}${escape(delay)}</p>${costPanel(result)}</section>
    <section><h2>Charging sessions</h2>${renderSessions(result)}</section>
    <section><h2>Commands and controller events</h2>
      ${report.events.length ? table('Recorded Tesla requests and SPARC decisions', ['Chicago time', 'Event', 'Result'],
        report.events.map(e => [time(e.at, true), e.command ? titleFor(e.command) : titleFor(e.kind), e.status ? 'HTTP ' + e.status : '—']))
        : '<p>No command or controller events were recorded for this window.</p>'}
    </section>
    <section><h2>Hourly prices and energy</h2>
      ${table('ComEd real-time prices for hours beginning at the displayed times', ['Chicago hour', 'ComEd supply', 'Latest archived forecast', 'Energy recorded'],
        hours.map(hour => [time(hour), metric(rates.get(hour), '¢/kWh'),
          metric(latestPlan?.forecastCents[new Date(hour).toISOString()], '¢/kWh'), metric(kwhByHour.get(hour), ' kWh')]))}
    </section>
    <section><h2>SPARC decisions</h2>
      ${report.plans.length ? `<details><summary>${report.plans.length} archived plans</summary>
        ${table('Planner decisions at time of calculation', ['Chicago time', 'Decision', 'Planned windows'],
          report.plans.map(p => [time(p.at, true), p.charging ? 'Charge' : 'Wait',
            p.intervals.map(i => time(i.start) + ' → ' + time(i.end)).join(' / ') || '—']))}</details>`
        : '<p>No saved plan snapshots were available on the stick for this night.</p>'}
    </section>` : `<section><h2>Awaiting a report</h2><p>SPARC has no departure report for ${escape(car.name)} on ${escape(night)}.</p></section>`}
  <footer>Market rates from <a rel="noreferrer" href="https://hourlypricing.comed.com/pricing-table/">ComEd Hourly Pricing</a>.</footer>
</main></body></html>`;
}

export function timerForNight(report, timer, localTime) {
  if (!/^\d\d:\d\d$/.test(timer)) return null;
  const from = parseStamp(report.from), to = parseStamp(report.to);
  const choices = [];
  for (let day = chicagoDate(from); day <= report.night; day = shiftDay(day, 1)) {
    const at = localTime(day, timer);
    if (Number.isFinite(at) && from <= at && at < to) choices.push(at);
  }
  return choices.length === 1 ? choices[0] : null;
}
