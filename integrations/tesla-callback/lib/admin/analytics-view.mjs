import { SOURCES, localDay } from './rates.mjs';

const root = '/sparc/admin/analytics';
const esc = value => String(value ?? '').replace(/[&<>"']/g, c => ({
  '&':'&amp;', '<':'&lt;', '>':'&gt;', '"':'&quot;', "'":'&#39;',
})[c]);
const money = (n, digits = 2) => n == null ? '—' : (n < 0 ? '−' : '') + '$' + Math.abs(n).toFixed(digits);
const apiMoney = n => n == null ? '—' : money(n,Math.max(2,n.toFixed(6).replace(/0+$/,'').split('.')[1]?.length || 0));
const zone = 'America/Chicago';
const time = new Intl.DateTimeFormat('en-US',{timeZone:zone,hour:'numeric',minute:'2-digit'});
const stamp = new Intl.DateTimeFormat('en-US',{timeZone:zone,month:'short',day:'numeric',hour:'numeric',minute:'2-digit',timeZoneName:'short'});
const date = day => new Date(day).toLocaleDateString('en-US',{timeZone:'UTC',month:'short',day:'numeric',year:'numeric'});
const ranges = intervals => intervals.map(([a,b]) => time.format(a) + ' – ' + (Number.isFinite(b) ? time.format(b) : 'open')).join(' · ');
const pct = fixed => fixed.cost > 0 ? (100 * fixed.gain / fixed.cost).toFixed(1) + '%' : '—';
const link = args => root + '?' + esc(new URLSearchParams(args));
const hidden = args => Object.entries(args).map(([k,v]) => `<input type="hidden" name="${k}" value="${esc(v)}">`).join('');
const label = a => a.name && a.email ? a.name + ' · ' + a.email : a.name || a.email || a.id.slice(0,8);
function chooser(title, name, values, current, prev = {}) {
  if (!values.length) return '';
  return `<form class="an-select" action="${root}" method="get">${hidden(prev)}
    <label>${title}<select required name="${name}">${current ? '' : '<option value="">Choose ' + title.toLowerCase() + '</option>'}
    ${values.map(([id,text]) => `<option value="${esc(id)}"${id === current ? ' selected' : ''}>${esc(text)}</option>`).join('')}</select></label>
    <noscript><button class="btn">Show</button></noscript></form>`;
}

function calendar(a,params) {
  const { anchor, period, range, latest } = a;
  return `<section class="an-period"><nav aria-label="Group by" class="boxes">${['night','week','month'].map(p =>
    `<a href="${link({...params,period:p,date:anchor})}"${p === period ? ' aria-current="page"' : ''}>${p[0].toUpperCase()+p.slice(1)}</a>`).join('')}</nav>
    <div class="an-pager"><a class="btn" aria-label="Previous ${period}" href="${link({...params,period,date:range.prev})}">‹</a>
    <form action="${root}" class="an-select">${hidden({...params,period})}<input type="date" aria-label="Evening date" name="date" min="2000-01-01" max="2099-12-31" value="${anchor}" required><noscript><button class="btn">Go</button></noscript></form>
    <a class="btn" aria-label="Next ${period}" href="${link({...params,period,date:range.next})}">›</a>
    <a class="btn ghost" href="${link({...params,period,date:latest})}">Latest</a></div></section>
    <div class="an-caption">${date(range.first)}${period !== 'night' ? ' – '+ date(range.last) : ''} · ${a.count} charging night${a.count === 1 ? '' : 's'} · Chicago time</div>`;
}
const outcomeCounts = events => ['recovered','failed','unknown'].map(k => events.filter(e => e.outcome === k).length);
const coverage = (count,total) => count + ' of ' + total + (total === 1 ? ' night' : ' nights');
const metric = (title,value,sub,cls='') => `<div class="an-metric ${cls}"><span>${title}</span><strong>${value}</strong><small>${sub}</small></div>`;
function metrics(a) {
  const [recovered,failed,unknown] = outcomeCounts(a.events);
  return `<section class="card an-metrics" aria-label="Summary">
    ${metric('Saved vs fixed',money(a.fixed.gain), a.fixed.count ? pct(a.fixed)+' · '+coverage(a.fixed.count,a.count) : 'No final comparison',a.fixed.gain > 0 ? 'positive':'')}
    ${metric('Supply cost',money(a.cost),a.priced ? coverage(a.priced,a.count)+' priced' : 'No final costs')}
    ${metric('Energy',a.energy == null ? '—' : a.energy.toFixed(2)+' kWh',coverage(a.energyCount,a.count))}
    ${metric('Hindsight gap',a.optimum.count ? money(-a.optimum.gain,4) : '—', 'Actual − best split')}
    ${metric('<a href="#api-cost">Tesla API'+(a.estimated?' est.':'')+'</a>',apiMoney(a.api),a.billed ? coverage(a.billed,a.rows.length) : 'No usage reported')}
    ${metric(a.estimatedNet?'Est. net vs fixed':'Net vs fixed', money(a.net,4),a.netCount ? 'After API · '+coverage(a.netCount,a.rows.length) : 'Needs matched costs')}
    ${metric('<a href="#errors">Logged errors</a>',a.logs || a.journal ? a.events.length : '—',a.logs || a.journal ? recovered+' recovered' : 'No logs received')}
    ${metric('Recovery',a.events.length ? failed+' failed' : '—',unknown+' unknown')}
  </section>`;
}

function compare(a) {
  const tariffs = a.rates.supply.filter(rate => a.rows.some(r=>r.n && localDay(r.n.start)<=rate.last && localDay(r.n.end)>=rate.first));
  const row = (label,c) => `<div class="an-compare"><div><b>${label}</b><small>${coverage(c.count,a.count)}</small></div><span>${money(c.actual,4)}</span><span>${money(c.cost,4)}</span><strong>${money(c.gain,4)}</strong></div>`;
  return `<section class="card"><h2>Supply cost comparison</h2>
  <div class="an-compare an-heading"><span>Scenario</span><span>Actual</span><span>Scenario cost</span><span>Saved</span></div>
  ${row('Fixed rate',a.fixed)}${row('At plug-in',a.immediate)}${row('Best continuous',a.continuous)}${row('Best split',a.optimum)}
  <p class="an-note"><a href="${SOURCES.supply}" rel="noreferrer">ComEd fixed supply</a> · ${tariffs.map(r=>`<b>${r.cents}¢/kWh</b> (${date(r.first)} – ${date(r.last)})`).join(' · ') || 'No dated tariff for this period'} · ${a.rates.supplyOnline?'Illinois published rates':'Saved rates from Dec 16, 2026'}</p>
  <p class="an-note"><a href="${SOURCES.hourly}" rel="noreferrer">ComEd hourly prices</a> · ${a.checked ? a.checked+' hours checked against the published table. ' : ''}${a.rows.filter(r=>r.n?.calculated).length} of ${a.priced} priced nights calculated from settled hours. Other priced nights use the box’s ComEd cost. Battery energy excludes charging losses.</p>
  <p class="an-note">Each row compares the same nights and energy. A negative saving means SPARC cost more. Supply only, before delivery, taxes and API costs.</p>
  ${a.added ? `<p class="an-note">Filled ${a.added} missing hourly price${a.added === 1 ? '' : 's'} from <a href="https://hourlypricing.comed.com/hp-api/" rel="noreferrer">ComEd</a> using 12 five-minute readings per hour. These averages are estimates until settlement.</p>` : ''}
  <details class="an-detail"><summary>How we calculate savings</summary>
  <p>The fixed rate uses the electric supply component alone. Transmission and other bill adjustments are excluded from both scenarios. Savings equal the comparison cost minus final supply cost. The percentage uses total fixed cost for matched nights.</p>
  <p>Plug-in and hindsight estimates use the average speed and total charging time recorded that night. Continuous uses one block. Split uses the cheapest available hours, allowing pauses. Both use settled or fully observed hourly prices between plug-in and departure or earlier unplugging. Actual power can vary.</p>
  <p>Dates are Chicago evenings, noon to noon. Weeks start Monday. Only uploaded nights are included. A dash means the data needed for that figure is missing.</p></details></section>`;
}

function timing(r) {
  const {n,best:b} = r;
  if (!n) return '<section class="card">No charging session reported for this night.</section>';
  const track = (name, intervals, cost, color) => {
    const x = t => 1000*(t-b.from)/(b.until-b.from);
    return `<div class="an-track"><div><b>${name}</b><strong>${money(cost,4)}</strong></div>
      ${b.slots ? `<svg viewBox="0 0 1000 16" preserveAspectRatio="none" aria-hidden="true">
      ${b.slots.map(s => `<rect x="${x(s.start)}" width="${Math.max(0,x(s.end)-x(s.start)-2)}" height="16" rx="3" fill="var(--fill)"/>`).join('')}
      ${intervals.map(([a,end]) => `<rect x="${x(a)}" width="${x(end)-x(a)}" height="16" rx="5" fill="${color}"/>`).join('')}</svg>` : ''}
      <span>${ranges(intervals)}</span></div>`;
  };
  const {from,to,target} = n.battery;
  return `<section class="card"><h2>When it charged</h2>
    <div class="an-caption">${from != null && to != null ? from+'% → '+to+'% · ' : ''}${target != null ? 'Target '+target+'% · ' : ''}${n.sessions.length} session${n.sessions.length === 1 ? '' : 's'}</div>
    ${b.slots ? `<div class="an-axis"><span>Plugged in<br><b>${time.format(b.from)}</b></span><span>Available until<br><b>${time.format(b.until)}</b></span></div>` : ''}
    ${track('Actual'+(n.final ? '' : ' · provisional'),b.intervals,n.cost,'var(--accent)')}
    ${b.reason ? `<p class="an-note">Hindsight unavailable · ${b.reason}</p>` :
      track('Best continuous',b.continuous.intervals,b.continuous.cost,'var(--good)') +
      track('Best split',b.split,b.cost,'var(--good)') +
      `<details class="an-detail"><summary>Hourly supply prices</summary>${b.slots.map(s => `<div class="an-line"><span>${stamp.format(s.start)}</span><b>${s.cents.toFixed(3)}¢/kWh</b></div>`).join('')}</details>`}
  </section>`;
}

function breakdown(a,params) {
  return `<section class="card"><h2>Night by night</h2>${a.rows.map(r =>
    `<a class="an-night" href="${link({...params,date:r.night,period:'night'})}">
    <div><b>${date(r.night)} ›</b><span>${r.energy == null ? '—' : r.energy.toFixed(2)+' kWh'} · ${r.errors.length} logged errors</span></div>
    <div><small>Actual · ${money(r.cost,4)}</small>${r.n ? ranges(r.best.intervals) : 'No charge reported'}</div>
    <div><small>Best split · ${money(r.optimum,4)}</small>${r.best?.split ? ranges(r.best.split) : r.best?.reason || '—'}</div>
    <div><small>Saved vs fixed · API${r.usage && r.override==null?' est.':''}</small>${money(r.saved)} · ${apiMoney(r.api)}</div></a>`).join('')}</section>`;
}

function errorList(a) {
  const status = {recovered:'Recovered',failed:'Not recovered',unknown:'Unknown'};
  return `<section id="errors" class="card"><h2>Top errors <span class="pill">${a.events.length} logged</span></h2>
  <p class="an-note">${a.logs} vehicle events · ${a.journal ? a.journal+' journal entries' : 'No system journal uploaded'}. Each failed attempt counts separately. Recovery requires a matching success later that night. An explicit terminal failure counts as not recovered.</p>
  ${a.groups.map(([type,items]) => {
    const [ok,bad,unknown] = outcomeCounts(items);
    return `<details class="an-detail"><summary><b>${esc(type.replaceAll('_',' '))}</b> · ${items.length}
    <small>${ok} recovered · ${bad} not recovered · ${unknown} unknown</small></summary>
    ${items.map(e => `<article class="an-event"><div class="an-line"><b>${stamp.format(Date.parse(e.at))}</b>
    <span class="pill ${e.outcome === 'recovered' ? 'good' : e.outcome === 'failed' ? 'warn' : ''}">${status[e.outcome]}</span></div>
    <div>${esc(e.detail || e.type)}</div>
    <small>${e.evidence ? esc(e.evidence.event.replaceAll('_',' '))+' · '+stamp.format(Date.parse(e.evidence.at)) : 'No matching outcome in this report'}</small></article>`).join('')}</details>`;
  }).join('') || '<p>No errors found in the uploaded events for this period.</p>'}</section>`;
}

function billing(a, params, saved) {
  const {tesla:rates,teslaOnline} = a.rates;
  const lines = [['data','Data reads'],['commands','Commands'],['wakes','Wake requests']];
  const nightly = a.period === 'night';
  const row = a.rows[0];
  const counts = nightly && row.usage ? row.usage : a.usage;
  const shown = nightly ? !!row.usage : !!a.estimated;
  return `<section id="api-cost" class="card"><h2>Tesla API cost <span class="pill">${a.estimated?'Estimated':a.overrides?'Entered':'No activity data'}</span></h2>
    <div class="an-line"><b>${nightly ? 'This night' : 'Period total'}</b><strong>${apiMoney(a.api)}</strong></div>
    ${nightly && row.cost!=null && row.api!=null ? `<div class="an-line"><span>Supply + API${a.estimated?' estimate':''}</span><strong>${money(row.cost+row.api,4)}</strong></div>` : ''}
    <p class="an-note"><a href="${SOURCES.tesla}" rel="noreferrer">Tesla US Fleet API</a> · ${teslaOnline?'Published prices':'Saved prices from Dec 16, 2026'} · Before the shared monthly credit and invoice rounding.</p>
    ${shown ? `<div class="an-usage">
      ${lines.map(([key,name])=>`<div class="an-line"><div><b>${esc(name)}</b><small>${counts[key]} × ${apiMoney(1/rates[key])}</small></div><b>${apiMoney(counts[key]/rates[key])}</b></div>`).join('')}
      ${a.overrides && !nightly ? `<div class="an-line"><span>Entered costs · ${coverage(a.overrides,a.rows.length)}</span><b>${apiMoney(a.overrideTotal)}</b></div>` : ''}
    </div>` : ''}
    <p class="an-note">${nightly && row.override!=null?'Your entered cost replaces the automatic estimate. ':''}Each distinct session reading stands in for one data request. We count logged commands and wake requests, using session starts to fill gaps. Reports may omit polls, errors and retries. A logged wake may not reach Tesla. <a href="${SOURCES.rules}" rel="noreferrer">Billing rules</a></p>
    ${nightly && !params.preview ? `<details class="an-detail"><summary>Override with an invoice amount</summary>
    <p class="an-note">Enter this car’s share for the night. Clear and save to return to automatic pricing.</p>
    <form method="post" class="an-bill" action="${link({...params,period:'night',date:a.anchor})}">
      <label>USD · ${date(a.anchor)}<input name="usd" inputmode="decimal" type="number" min="0" step="0.000001" max="99999.999999" placeholder="Automatic" value="${row.override ?? ''}"></label>
      <button class="btn primary">Save cost</button></form></details>${saved ? '<p role="status">API cost updated.</p>' : ''}` : ''}
  </section>`;
}

export function renderAnalytics({accounts,user,boxes=[],box,cars=[],car,doc,pending,data:a,message,saved,uploads=[],preview,title}) {
  const userParams = {user:user?.id}, boxParams = {...userParams,box:box?.deviceId.toLowerCase()}, params = preview ? {preview} : {...boxParams,car};
  const paired = (user?.phones ?? []).filter(p => (p.boxDevices ?? []).some(id => String(id).toLowerCase() === boxParams.box));
  return `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
    <meta name="color-scheme" content="light dark"><title>Charging analytics · SPARC Admin</title>
    <link rel="stylesheet" href="/sparc-admin.css"><script src="/sparc-admin.js" defer></script></head>
    <body><header class="top"><a class="brand" href="/sparc/admin"><span class="logo">ϟ</span><span>SPARC <b>Admin</b></span></a>
    <a class="toplink" href="${root}" aria-current="page">Analytics</a><a class="toplink" href="/sparc/admin/users">Users</a>
    <form method="post" action="/sparc/admin/logout"><button class="btn ghost small">Sign out</button></form></header>
    <main class="dash an"><div class="hero"><h1>Charging analytics</h1>${doc ? '<small>Report received '+stamp.format(Date.parse(doc.receivedAt))+'</small>' : ''}</div>
    ${accounts.length ? `<section class="card an-pickers">${chooser('User','user',accounts.map(u => [u.id,label(u)]),user?.id)}
    ${chooser('Box','box',boxes.map(b => [b.deviceId.toLowerCase(),(b.name || 'SPARC')+' · '+b.deviceId.slice(0,8)]),boxParams.box,userParams)}
    ${chooser('Vehicle','car',cars.map(([id,d]) => [id,(d.status?.tesla?.vehicleName || d.sessions?.[0]?.vehicleName || 'Vehicle')+' · '+(id === 'legacy' ? 'Unassigned' : id.slice(-6))]),car,boxParams)}</section>` : ''}
    ${box ? `<div class="an-caption"><b>Remote linked</b>${box.lastSeen ? ' · Last seen '+stamp.format(Date.parse(box.lastSeen)) : ''} · ${paired.length ? paired.map(p => 'iOS '+esc(p.appVersion)+' reported paired').join(' · ') : 'No iOS pairing reported'}</div>` : ''}
    ${message ? `<section class="card">${esc(message)}</section>` : ''}
    ${uploads.length ? `<section class="card"><h2>Pending uploads</h2>
      <p class="an-note">These are unverified box reports, separate from the user selection. Previewing a report leaves enrollment unchanged.</p>
      ${uploads.map(u => `<a class="btn analytics-link" href="${link({preview:u.token})}">Preview ${esc(u.title)}</a>`).join('')}</section>` : ''}
    ${preview ? `<div class="an-caption"><a href="${root}">‹ All users</a> · ${esc(title)} · ${esc(doc.status?.tesla?.vehicleName || doc.sessions?.[0]?.vehicleName || 'Vehicle')} · Read-only</div>` : ''}
    ${!a ? '' : (pending ? '<div class="an-pending"><b>Pending approval</b> · One unverified Admin upload. This is separate from iPhone pairing. History may be incomplete. <a href="/sparc/admin">Review box</a></div>' : '') +
      calendar(a,params) + (a.rows.length ? metrics(a) + (a.period === 'night' ? timing(a.rows[0]) : breakdown(a,params)) +
        compare(a) + errorList(a) + billing(a,params,saved) : '<section class="card">No records in this period. Select Latest to return to the most recent night.</section>')}
    </main></body></html>`;
}
