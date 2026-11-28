'use strict';
// Savings tab: this month and last month, the ten latest charges, and every charge by period.
(() => {
  const view = document.getElementById('view-savings');
  if (!view) return;

  // Hourly charging (kWh) for each night, 10 PM through 6 AM Chicago time.
  const HOURS = {"2026-10-28":[2.9,11.5,11.5,11.5,11.5,11.5,6.3,0,0],"2026-10-29":[0,8.2,11.5,11.5,11.5,11.5,11.5,1,0],"2026-10-30":[8.6,11.5,11.5,7.7,11.5,11.5,4.4,0,0],"2026-10-31":[0,0,10.5,23,11.5,6.7,11.5,3.4,0],"2026-11-01":[11.5,6.7,8.6,11.5,10.5,0,11.5,6.3,0],"2026-11-02":[9.6,11.5,11.5,11.5,11.5,11.1,0,0,0],"2026-11-03":[7.7,11.5,9.6,11.5,11.5,11.5,3.4,0,0],"2026-11-04":[0,11.5,11.5,11.5,11.5,10.5,10.1,0,0],"2026-11-05":[6.7,11.5,11.5,11.5,11.5,11.5,2.5,0,0],"2026-11-06":[0,9.2,11.5,11.5,11.5,11.5,11.5,0,0],"2026-11-07":[0,0,9.2,11.5,11.5,11.5,11.5,11.5,0],"2026-11-08":[9.2,11.5,11.5,11.5,11.5,11.5,0,0,0],"2026-11-09":[11.5,11.5,11.5,11.5,11.5,9.2,0,0,0],"2026-11-10":[7.7,1.5,11.5,11.5,11.5,11.5,10.5,1,0],"2026-11-11":[0,9.2,11.5,11.5,11.5,11.5,11.5,0,0]};
  const FIRST_HOUR = 22, SLOTS = 9, FULL_HOUR = 11.5, RECENT = 10;

  const CSS = `
#view-savings.sv-on>:not(.sv-root){display:none!important}
.sv-root{display:grid;gap:14px;padding-top:4px}
.sv-top{display:grid;gap:14px}
.sv-card{position:relative;overflow:hidden;border-radius:22px;background:linear-gradient(165deg,#161616,#070707);border:1px solid var(--line,#262626);padding:20px 22px}
.sv-month::after{content:"";position:absolute;left:-90px;top:-110px;width:300px;height:300px;border-radius:50%;background:radial-gradient(circle,rgba(82,227,155,.16),rgba(82,227,155,0) 68%);pointer-events:none}
.sv-month{display:grid;grid-template-columns:minmax(0,1fr) minmax(0,1.45fr);gap:36px;align-items:end;padding:22px 26px}
.sv-eyebrow{margin:0;font-size:12px;font-weight:650;letter-spacing:.12em;text-transform:uppercase;color:var(--muted,#a8a8a8)}
.sv-eyebrow b{color:#fff;font-weight:650}
.sv-big{display:flex;align-items:baseline;gap:10px;margin:8px 0 0}
.sv-num{font-size:96px;line-height:.92;font-weight:750;letter-spacing:-.05em;color:var(--live,#52e39b);font-variant-numeric:tabular-nums}
.sv-num small{font-size:.5em;letter-spacing:-.02em;margin-left:-.04em}
.sv-word{font-size:22px;font-weight:650;color:var(--muted,#a8a8a8)}
.sv-big.neg .sv-num{color:var(--amber,#f2b45a)}
.sv-fig{margin:12px 0 0;font-size:18px;color:var(--muted,#a8a8a8)}
.sv-fig b{color:#fff;font-weight:700;font-variant-numeric:tabular-nums}
.sv-meta{margin:6px 0 0;font-size:13px;color:var(--dim,#8a8a8a);font-variant-numeric:tabular-nums}
.sv-none{margin:14px 0 0;font-size:16px;color:var(--muted,#a8a8a8)}
.sv-mini{display:grid;gap:8px}
.sv-mini-h{display:flex;justify-content:space-between;font-size:12px;color:var(--dim,#8a8a8a)}
.sv-mini-h b{color:var(--muted,#a8a8a8);font-weight:600}
.sv-days{height:120px;display:flex;align-items:flex-end;gap:3px;border-bottom:1px solid #2e2e2e}
.sv-day{all:unset;flex:1;height:100%;display:flex;align-items:flex-end;cursor:pointer}
.sv-day i{display:block;width:100%;border-radius:3px 3px 0 0;background:var(--green,#2e8b63)}
.sv-day.best i{background:var(--live,#52e39b)}
.sv-day.empty{cursor:default}
.sv-day.empty i{height:3px;border-radius:2px;background:#222}
.sv-day:focus-visible{outline:2px solid var(--mint,#ddfbea);outline-offset:2px;border-radius:3px}
.sv-axis{display:flex;justify-content:space-between;font-size:11px;color:var(--dim,#8a8a8a)}
.sv-head{display:flex;align-items:center;justify-content:space-between;gap:12px;margin-bottom:6px}
.sv-h{margin:0;font-size:19px;font-weight:650;letter-spacing:-.02em;color:#fff}
.sv-more{all:unset;box-sizing:border-box;display:inline-flex;align-items:center;gap:6px;min-height:44px;padding:0 16px;border-radius:999px;background:#1a1a1a;border:1px solid #2c2c2c;font-size:15px;font-weight:650;color:#fff;cursor:pointer}
.sv-more svg{width:14px;height:14px;color:var(--live,#52e39b)}
.sv-more:active{background:#222}
.sv-more:focus-visible{outline:2px solid var(--mint,#ddfbea);outline-offset:2px}
.sv-cols,.sv-row{display:grid;grid-template-columns:minmax(190px,1.3fr) minmax(0,1.5fr) 84px 58px 18px;gap:18px;align-items:center}
.sv-cols{padding:6px 6px 8px;border-bottom:1px solid #222;font-size:11px;letter-spacing:.08em;text-transform:uppercase;color:var(--dim,#8a8a8a)}
.sv-cols span:nth-child(3),.sv-cols span:nth-child(4){text-align:right}
.sv-row{all:unset;box-sizing:border-box;width:100%;min-height:60px;padding:8px 6px;border-bottom:1px solid #1f1f1f;cursor:pointer;display:grid;grid-template-columns:minmax(190px,1.3fr) minmax(0,1.5fr) 84px 58px 18px;gap:18px;align-items:center}
.sv-list .sv-row:last-child{border-bottom:0}
.sv-row:active{background:#121212}
.sv-row:focus-visible{outline:2px solid var(--mint,#ddfbea);outline-offset:-2px;border-radius:12px}
.sv-date{display:grid;gap:2px;min-width:0}
.sv-date b{font-size:16px;font-weight:650;color:#fff}
.sv-date span{font-size:13px;color:var(--dim,#8a8a8a);white-space:nowrap}
.sv-amt{text-align:right;font-size:16px;font-weight:650;color:#fff;font-variant-numeric:tabular-nums}
.sv-pct{text-align:right;font-size:18px;font-weight:750;color:var(--live,#52e39b);font-variant-numeric:tabular-nums}
.sv-pct.neg{color:var(--amber,#f2b45a)}
.sv-chev{width:16px;height:16px;color:var(--dim,#8a8a8a)}
.sv-gauge{display:block;height:10px;border-radius:5px;background:#1a1a1a;overflow:hidden}
.sv-gauge i{display:block;height:100%;border-radius:5px;background:linear-gradient(90deg,var(--green,#2e8b63),var(--live,#52e39b))}
.sv-strip{display:grid;grid-template-columns:repeat(9,minmax(0,1fr));gap:3px;height:16px}
.sv-strip i{display:block;border-radius:3px;background:#1c1c1c}
.sv-empty{margin:0;padding:18px 6px;color:var(--muted,#a8a8a8);font-size:15px}
.sv-layer{position:fixed;inset:0;z-index:48;display:grid;place-items:center;padding:16px;background:rgba(0,0,0,.74);animation:sv-fade .18s ease-out both}
.sv-layer[hidden]{display:none}
.sv-sheet{width:min(960px,100%);max-height:100%;display:flex;flex-direction:column;border-radius:24px;background:linear-gradient(165deg,#181818,#090909);border:1px solid #2a2a2a;box-shadow:0 24px 60px rgba(0,0,0,.6);overflow:hidden;animation:sv-up .24s cubic-bezier(.16,1,.3,1) both}
.sv-sheet-head{display:flex;align-items:center;gap:14px;padding:18px 20px 14px;border-bottom:1px solid #222}
.sv-sheet-head>div{flex:1;min-width:0}
.sv-sheet-head h2{margin:0;font-size:22px;font-weight:700;letter-spacing:-.02em;color:#fff}
.sv-sheet-head p{margin:3px 0 0;font-size:14px;color:var(--muted,#a8a8a8)}
.sv-btn{all:unset;box-sizing:border-box;display:inline-flex;align-items:center;justify-content:center;gap:6px;min-height:44px;min-width:44px;padding:0 18px;border-radius:999px;background:#1f1f1f;border:1px solid #303030;font-size:15px;font-weight:650;color:#fff;cursor:pointer;white-space:nowrap}
.sv-btn:active{background:#2a2a2a}
.sv-btn:focus-visible{outline:2px solid var(--mint,#ddfbea);outline-offset:2px}
.sv-btn svg{width:14px;height:14px}
.sv-body{overflow-y:auto;overscroll-behavior:contain;padding:18px 20px 22px;scrollbar-width:thin;scrollbar-color:#303b34 transparent}
.sv-chips{display:flex;gap:8px;flex-wrap:wrap;padding:14px 20px 0}
.sv-chip{all:unset;box-sizing:border-box;min-height:44px;padding:0 18px;display:inline-flex;align-items:center;border-radius:999px;border:1px solid #2e2e2e;background:#121212;font-size:15px;font-weight:650;color:var(--muted,#a8a8a8);cursor:pointer}
.sv-chip[aria-pressed="true"]{background:var(--mint,#ddfbea);border-color:var(--mint,#ddfbea);color:#08140e}
.sv-chip:focus-visible{outline:2px solid var(--mint,#ddfbea);outline-offset:2px}
.sv-sum{display:flex;align-items:baseline;gap:18px;flex-wrap:wrap;padding:14px 20px 12px;border-bottom:1px solid #222}
.sv-sum .sv-num{font-size:44px}
.sv-sum p{margin:0;font-size:16px;color:var(--muted,#a8a8a8)}
.sv-sum p b{color:#fff;font-weight:700;font-variant-numeric:tabular-nums}
.sv-all .sv-body{padding-top:4px}
.sv-sheet.sv-all{height:100%}
.sv-all>.sv-body,.sv-split{flex:1;min-height:0}
.sv-split{display:grid;grid-template-columns:300px minmax(0,1fr);min-height:0;flex:1;overflow:hidden}
.sv-split .sv-body{padding-top:4px}
.sv-cal{padding:14px 18px 18px 20px;border-right:1px solid #222;overflow-y:auto}
.sv-cal-h{display:flex;align-items:center;justify-content:space-between;margin-bottom:8px}
.sv-cal-h b{font-size:16px;font-weight:650;color:#fff}
.sv-cal-nav{all:unset;box-sizing:border-box;width:44px;height:44px;display:grid;place-items:center;border-radius:12px;color:#fff;cursor:pointer}
.sv-cal-nav:active{background:#1d1d1d}
.sv-cal-nav svg{width:16px;height:16px}
.sv-cal-nav:focus-visible{outline:2px solid var(--mint,#ddfbea)}
.sv-cal-grid{display:grid;grid-template-columns:repeat(7,minmax(0,1fr));gap:2px}
.sv-cal-grid span{text-align:center;font-size:11px;color:var(--dim,#8a8a8a);padding:4px 0}
.sv-cd{all:unset;box-sizing:border-box;position:relative;height:36px;display:grid;place-items:center;border-radius:10px;font-size:14px;font-weight:600;color:#cfcfcf;cursor:pointer;font-variant-numeric:tabular-nums}
.sv-cd.has::after{content:"";position:absolute;bottom:4px;width:4px;height:4px;border-radius:50%;background:var(--live,#52e39b)}
.sv-cd.in{background:rgba(46,139,99,.28);border-radius:0;color:#fff}
.sv-cd.edge{background:var(--mint,#ddfbea);color:#08140e;border-radius:10px}
.sv-cd.edge::after{background:#08140e}
.sv-cd:focus-visible{outline:2px solid var(--mint,#ddfbea);outline-offset:-2px}
.sv-cal-hint{margin:10px 0 0;font-size:13px;line-height:1.4;color:var(--dim,#8a8a8a)}
.sv-detail{display:grid;grid-template-columns:minmax(0,1fr) minmax(0,1.15fr);gap:30px}
.sv-detail .sv-big{margin:0}
.sv-detail .sv-num{font-size:80px}
.sv-cmp{display:grid;gap:12px;margin-top:18px}
.sv-lbl{display:flex;justify-content:space-between;font-size:15px;color:var(--muted,#a8a8a8);margin-bottom:6px}
.sv-lbl b{color:#fff;font-weight:650;font-variant-numeric:tabular-nums}
.sv-track{height:12px;border-radius:6px;background:#151515;overflow:hidden}
.sv-track i{display:block;height:100%;border-radius:6px}
.sv-track .fixed{background:#5a5a5a}
.sv-track .you{background:linear-gradient(90deg,var(--green,#2e8b63),var(--live,#52e39b))}
.sv-sub{margin:0 0 10px;font-size:15px;font-weight:650;color:#fff}
.sv-detail .sv-strip{height:34px;gap:4px}
.sv-detail .sv-strip i{border-radius:6px}
.sv-ticks{display:grid;grid-template-columns:repeat(9,minmax(0,1fr));gap:4px;margin-top:6px}
.sv-ticks span{font-size:11px;color:var(--dim,#8a8a8a);white-space:nowrap}
.sv-charged{margin:12px 0 0;font-size:16px;color:var(--muted,#a8a8a8)}
.sv-charged b{color:#fff;font-weight:650}
.sv-facts{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:10px;margin-top:18px}
.sv-fact{border-radius:14px;background:#111;border:1px solid #222;padding:12px 14px}
.sv-fact span{display:block;font-size:12px;letter-spacing:.06em;text-transform:uppercase;color:var(--dim,#8a8a8a)}
.sv-fact b{display:block;margin-top:4px;font-size:19px;font-weight:700;color:#fff;font-variant-numeric:tabular-nums}
.sv-fact b small{font-size:13px;font-weight:600;color:var(--muted,#a8a8a8)}
@keyframes sv-fade{from{opacity:0}}
@keyframes sv-up{from{opacity:0;transform:translateY(14px)}}
@media (max-width:760px){.sv-top,.sv-month,.sv-detail{grid-template-columns:minmax(0,1fr)}.sv-cols,.sv-row{grid-template-columns:minmax(110px,1fr) minmax(0,1fr) 64px 48px 14px;gap:10px}}
@media (prefers-reduced-motion:reduce){.sv-layer,.sv-sheet{animation:none}}`;
  if (!document.getElementById('sv-style')) {
    const style = document.createElement('style');
    style.id = 'sv-style';
    style.textContent = CSS;
    document.head.append(style);
  }

  // This script owns the whole tab; the old parts stay in the page, just out of sight.
  view.classList.add('sv-on');
  const root = document.createElement('div');
  root.className = 'sv-root';
  view.append(root);
  const layer = document.createElement('div');
  layer.className = 'sv-layer';
  layer.hidden = true;
  document.body.append(layer);

  const known = x => typeof x === 'number' && Number.isFinite(x);
  const money = x => (x < 0 ? '-$' : '$') + Math.abs(x).toFixed(2);
  const pctText = x => Math.round(Math.abs(x)) + '<small>%</small>';
  const MONTHS = ['January','February','March','April','May','June','July','August','September','October','November','December'];
  const DAYS = ['Sunday','Monday','Tuesday','Wednesday','Thursday','Friday','Saturday'];
  const parts = d => { const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(String(d || '')); return m ? [+m[1], +m[2], +m[3]] : null; };
  const weekday = d => { const p = parts(d); return new Date(Date.UTC(p[0], p[1] - 1, p[2])).getUTCDay(); };
  const shortDate = d => { const p = parts(d); return DAYS[weekday(d)].slice(0, 3) + ', ' + MONTHS[p[1] - 1].slice(0, 3) + ' ' + p[2]; };
  const longDate = d => { const p = parts(d); return DAYS[weekday(d)] + ', ' + MONTHS[p[1] - 1] + ' ' + p[2]; };
  const hourName = h => { h = ((h % 24) + 24) % 24; return (h % 12 || 12) + (h < 12 ? ' AM' : ' PM'); };
  const slotHour = i => FIRST_HOUR + i;
  const level = k => Math.min(1, Math.max(0, k) / FULL_HOUR);
  const cell = k => level(k) < 0.04 ? '#1c1c1c' : `rgba(82,227,155,${(0.28 + 0.72 * level(k)).toFixed(2)})`;
  const strip = kwh => `<span class="sv-strip" aria-hidden="true">${kwh.map(k => `<i style="background:${cell(k)}"></i>`).join('')}</span>`;
  const chevron = '<svg class="sv-chev" viewBox="0 0 16 16" aria-hidden="true"><path d="M6 3l5 5-5 5" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg>';
  const backIcon = '<svg viewBox="0 0 16 16" aria-hidden="true"><path d="M10 3L5 8l5 5" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg>';

  function chicagoToday() {
    try { return new Intl.DateTimeFormat('en-CA', {timeZone: 'America/Chicago', year: 'numeric', month: '2-digit', day: '2-digit'}).format(new Date()); }
    catch { const d = new Date(); return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`; }
  }
  function periods() {
    const [y, m] = parts(chicagoToday());
    const pm = m === 1 ? 12 : m - 1, py = m === 1 ? y - 1 : y;
    const prefix = (yy, mm) => `${yy}-${String(mm).padStart(2, '0')}-`;
    return {
      month: {label: 'This month', name: MONTHS[m - 1], y, m, test: d => d.startsWith(prefix(y, m))},
      last: {label: 'Last month', name: MONTHS[pm - 1], y: py, m: pm, test: d => d.startsWith(prefix(py, pm))},
      year: {label: 'This year', name: String(y), test: d => d.startsWith(y + '-')},
      lastYear: {label: 'Last year', name: String(y - 1), test: d => d.startsWith((y - 1) + '-')},
      custom: {label: 'Custom', name: rangeName(), test: d => !!range.from && d >= range.from && d <= (range.to || range.from)},
    };
  }

  function chargingTimes(kwh) {
    const runs = []; let start = null;
    kwh.forEach((k, i) => {
      if (k >= 0.5 && start === null) start = i;
      if ((k < 0.5 || i === kwh.length - 1) && start !== null) { runs.push([start, k >= 0.5 ? i : i - 1]); start = null; }
    });
    return runs.map(([a, b]) => hourName(slotHour(a)) + ' – ' + hourName(slotHour(b + 1)));
  }
  // What "saved" is measured against: the same choice and math as the iPhone app's Settings → Savings comparison.
  // Chosen in Settings → Electricity on this screen; kept for as long as the screen runs.
  const PREF = 'sparc.savingsComparison.v1', CHOICES = ['fixedPlan', 'hourlyAt6PM', 'hourlyAtPlugIn'];
  const html = document.documentElement;
  function choice() {
    let c = html.dataset.savingsComparison;
    if (!CHOICES.includes(c)) { try { c = localStorage.getItem(PREF); } catch {} }
    if (!CHOICES.includes(c)) c = 'fixedPlan';
    return c === 'hourlyAt6PM' && html.dataset.savingsHas6pm !== '1' ? 'hourlyAtPlugIn' : c;
  }
  let compare = choice();
  const against = () => compare === 'fixedPlan' ? 'a fixed price' : 'hourly pricing';
  const againstShort = () => compare === 'fixedPlan' ? 'Fixed price' : compare === 'hourlyAt6PM' ? 'Hourly, from 6 PM' : 'Hourly, at plug-in';
  const base = n => compare === 'fixedPlan' ? n.baselineCostUSD : compare === 'hourlyAtPlugIn' ? n.hourlyStandardCostUSD : (n.at6PM || {}).hourlyStandardCostUSD;
  const saved = n => base(n) - n.systemCostUSD;
  const percent = n => saved(n) / base(n) * 100;
  function total(list) {
    const fixed = list.reduce((t, n) => t + base(n), 0), paid = list.reduce((t, n) => t + n.systemCostUSD, 0);
    return {count: list.length, fixed, paid, saved: fixed - paid, pct: fixed > 0 ? (fixed - paid) / fixed * 100 : 0};
  }
  const charges = c => c + (c === 1 ? ' charge' : ' charges');

  // Custom range: tap a first day, then a last day.
  const range = {from: null, to: null, view: null};
  const iso = (y, m, d) => `${y}-${String(m).padStart(2, '0')}-${String(d).padStart(2, '0')}`;
  const monthDay = d => { const p = parts(d); return MONTHS[p[1] - 1].slice(0, 3) + ' ' + p[2]; };
  function rangeName() {
    if (!range.from) return 'the days you pick';
    const to = range.to || range.from;
    return to === range.from ? monthDay(range.from) : monthDay(range.from) + ' – ' + monthDay(to);
  }
  function calendarHTML() {
    if (!range.view) { const last = nights.length ? parts(nights[nights.length - 1].date) : parts(chicagoToday()); range.view = [last[0], last[1]]; }
    const [y, m] = range.view, first = new Date(Date.UTC(y, m - 1, 1)).getUTCDay(), days = new Date(Date.UTC(y, m, 0)).getUTCDate();
    const has = new Set(nights.map(n => n.date)), to = range.to || range.from;
    let cells = ['S', 'M', 'T', 'W', 'T', 'F', 'S'].map(d => `<span aria-hidden="true">${d}</span>`).join('') + '<span></span>'.repeat(first);
    for (let d = 1; d <= days; d++) {
      const day = iso(y, m, d), edge = day === range.from || day === to, inside = range.from && day > range.from && day < to;
      cells += `<button type="button" class="sv-cd${has.has(day) ? ' has' : ''}${edge ? ' edge' : inside ? ' in' : ''}" data-day="${day}" aria-pressed="${edge || !!inside}" aria-label="${monthDay(day)}${has.has(day) ? ', charged' : ''}">${d}</button>`;
    }
    const arrow = dir => `<svg viewBox="0 0 16 16" aria-hidden="true"><path d="${dir < 0 ? 'M10 3L5 8l5 5' : 'M6 3l5 5-5 5'}" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg>`;
    return `<div class="sv-cal">
      <div class="sv-cal-h"><button type="button" class="sv-cal-nav" data-cal="-1" aria-label="Previous month">${arrow(-1)}</button><b>${MONTHS[m - 1]} ${y}</b><button type="button" class="sv-cal-nav" data-cal="1" aria-label="Next month">${arrow(1)}</button></div>
      <div class="sv-cal-grid">${cells}</div>
      <p class="sv-cal-hint">${range.from && !range.to ? 'Now tap the last day.' : 'Tap the first day, then the last day. Green dots mark nights you charged.'}</p>
    </div>`;
  }
  function pickDay(day) {
    if (!range.from || range.to) { range.from = day; range.to = null; }
    else if (day < range.from) { range.to = range.from; range.from = day; }
    else range.to = day;
  }

  let all = [], nights = [], encoded = null, retryAfter = 0, filter = 'month', renderedDay = '';

  function row(n) {
    const p = percent(n);
    return `<button type="button" class="sv-row" data-date="${n.date}">
      <span class="sv-date"><b>${shortDate(n.date)}</b><span>Paid ${money(n.systemCostUSD)} instead of ${money(base(n))}</span></span>
      <span class="sv-gauge" aria-hidden="true"><i style="width:${Math.min(100, Math.max(0, p)).toFixed(1)}%"></i></span>
      <span class="sv-amt">${money(saved(n))}</span>
      <span class="sv-pct${p < 0 ? ' neg' : ''}">${Math.round(Math.abs(p))}%</span>
      ${chevron}
    </button>`;
  }
  const columns = () => `<div class="sv-cols" aria-hidden="true"><span>Night</span><span>Saved compared with ${against()}</span><span>Saved</span><span>%</span><span></span></div>`;

  function monthChart(period, list) {
    const days = new Date(Date.UTC(period.y, period.m, 0)).getUTCDate();
    const byDay = new Map(list.map(n => [parts(n.date)[2], n]));
    const top = Math.max(...list.map(saved), 0.01);
    const best = list.reduce((b, n) => !b || saved(n) > saved(b) ? n : b, null);
    let bars = '';
    for (let d = 1; d <= days; d++) {
      const n = byDay.get(d);
      bars += n
        ? `<button type="button" class="sv-day${n === best ? ' best' : ''}" data-date="${n.date}" aria-label="${shortDate(n.date)}: ${money(saved(n))} saved"><i style="height:${Math.max(4, saved(n) / top * 100).toFixed(1)}%"></i></button>`
        : '<span class="sv-day empty" aria-hidden="true"><i></i></span>';
    }
    return `<div class="sv-mini">
      <div class="sv-mini-h"><span>Saved each night</span>${best ? `<span>Best <b>${money(saved(best))}</b> · ${shortDate(best.date).slice(5)}</span>` : ''}</div>
      <div class="sv-days">${bars}</div>
      <div class="sv-axis" aria-hidden="true"><span>${period.name.slice(0, 3)} 1</span><span>${Math.ceil(days / 2)}</span><span>${days}</span></div>
    </div>`;
  }

  function render() {
    renderedDay = chicagoToday();
    const p = periods();
    const thisMonth = nights.filter(n => p.month.test(n.date));
    const t = total(thisMonth);
    const recent = [...nights].reverse().slice(0, RECENT);
    root.innerHTML = `
      <div class="sv-top">
        <section class="sv-card sv-month" aria-label="Savings this month">
          <div>
            <p class="sv-eyebrow">This month · <b>${p.month.name}</b></p>
            ${t.count ? `
              <div class="sv-big${t.pct < 0 ? ' neg' : ''}"><span class="sv-num">${pctText(t.pct)}</span><span class="sv-word">${t.pct < 0 ? 'more' : 'saved'}</span></div>
              <p class="sv-fig"><b>${money(t.saved)}</b> saved compared with ${against()}</p>
              <p class="sv-meta">${charges(t.count)} · paid ${money(t.paid)} instead of ${money(t.fixed)}</p>`
            : '<p class="sv-none">No charges yet this month.</p>'}
          </div>
          ${t.count ? monthChart(p.month, thisMonth) : '<div></div>'}
        </section>
      </div>
      <section class="sv-card" aria-labelledby="sv-recent">
        <div class="sv-head">
          <h2 class="sv-h" id="sv-recent">Recent charges</h2>
          ${nights.length ? `<button type="button" class="sv-more" data-all>See all ${chevron}</button>` : ''}
        </div>
        ${recent.length ? columns() + `<div class="sv-list">${recent.map(row).join('')}</div>` : '<p class="sv-empty">Your charges will appear here after the first night.</p>'}
      </section>`;
  }

  // One layer for the full list and for a single charge.
  let fromList = false;
  function openList(keepFocus) {
    fromList = false;
    const p = periods(), period = p[filter], list = nights.filter(n => period.test(n.date)), t = total(list);
    layer.innerHTML = `<div class="sv-sheet sv-all" role="dialog" aria-modal="true" aria-labelledby="sv-all-title">
      <div class="sv-sheet-head"><div><h2 id="sv-all-title">All charges</h2><p>Each night compared with ${against()}</p></div><button type="button" class="sv-btn" data-close>Done</button></div>
      <div class="sv-chips">${Object.entries(p).map(([key, value]) => `<button type="button" class="sv-chip" data-filter="${key}" aria-pressed="${key === filter}">${value.label}</button>`).join('')}</div>
      <div class="sv-sum">${t.count
        ? `<span class="sv-num">${pctText(t.pct)}</span><p><b>${money(t.saved)}</b> saved · ${charges(t.count)} · ${period.name}</p>`
        : `<p>${filter === 'custom' && !range.from ? 'Pick the days to see.' : `No charges in ${period.name}.`}</p>`}</div>
      ${filter === 'custom'
        ? `<div class="sv-split">${calendarHTML()}<div class="sv-body">${t.count ? columns() + `<div class="sv-list">${[...list].reverse().map(row).join('')}</div>` : ''}</div></div>`
        : `<div class="sv-body">${t.count ? columns() + `<div class="sv-list">${[...list].reverse().map(row).join('')}</div>` : ''}</div>`}
    </div>`;
    layer.hidden = false;
    if (!keepFocus) layer.querySelector(`[data-filter="${filter}"]`).focus({preventScroll: true});
  }
  function openCharge(date, back) {
    const n = nights.find(x => x.date === date);
    if (!n) return;
    fromList = back;
    const kwh = HOURS[n.date], p = percent(n), fixed = base(n), paid = n.systemCostUSD, top = Math.max(fixed, paid);
    const energy = known(n.energyKWh) ? n.energyKWh : (kwh || []).reduce((a, b) => a + b, 0);
    const ticks = Array.from({length: SLOTS}, (_, i) => `<span>${i % 2 === 0 ? hourName(slotHour(i)) : ''}</span>`).join('');
    layer.innerHTML = `<div class="sv-sheet" role="dialog" aria-modal="true" aria-labelledby="sv-one-title">
      <div class="sv-sheet-head">
        ${back ? `<button type="button" class="sv-btn" data-back aria-label="Back to all charges">${backIcon}All</button>` : ''}
        <div><h2 id="sv-one-title">${longDate(n.date)}</h2><p>Plugged in at 10 PM · ready by 7 AM</p></div>
        <button type="button" class="sv-btn" data-close>Done</button>
      </div>
      <div class="sv-body"><div class="sv-detail">
        <div>
          <div class="sv-big${p < 0 ? ' neg' : ''}"><span class="sv-num">${pctText(p)}</span><span class="sv-word">${p < 0 ? 'more' : 'saved'}</span></div>
          <p class="sv-fig"><b>${money(Math.abs(saved(n)))}</b> ${saved(n) < 0 ? 'more than' : 'less than'} ${against()}</p>
          <div class="sv-cmp">
            <div><div class="sv-lbl"><span>${againstShort()}</span><b>${money(fixed)}</b></div><div class="sv-track"><i class="fixed" style="width:${(fixed / top * 100).toFixed(1)}%"></i></div></div>
            <div><div class="sv-lbl"><span>You paid</span><b>${money(paid)}</b></div><div class="sv-track"><i class="you" style="width:${(paid / top * 100).toFixed(1)}%"></i></div></div>
          </div>
        </div>
        <div>
          ${kwh ? `<p class="sv-sub">When it charged</p>${strip(kwh)}<div class="sv-ticks" aria-hidden="true">${ticks}</div>
          <p class="sv-charged">Charged <b>${chargingTimes(kwh).join('</b> and <b>')}</b></p>` : ''}
          <div class="sv-facts">
            <div class="sv-fact"><span>Energy added</span><b>${energy.toFixed(1)} <small>kWh</small></b></div>
            <div class="sv-fact"><span>Battery</span><b>20% → 80%</b></div>
            ${energy > 0 ? `<div class="sv-fact"><span>Your price</span><b>${(paid / energy * 100).toFixed(1)}¢ <small>per kWh</small></b></div>
            <div class="sv-fact"><span>${compare === 'fixedPlan' ? 'Fixed price' : 'Hourly price'}</span><b>${(fixed / energy * 100).toFixed(1)}¢ <small>per kWh</small></b></div>` : ''}
          </div>
        </div>
      </div></div>
    </div>`;
    layer.hidden = false;
    layer.querySelector('[data-close]').focus({preventScroll: true});
  }
  function close() { layer.hidden = true; layer.replaceChildren(); fromList = false; }

  root.addEventListener('click', event => {
    const target = event.target.closest('[data-date],[data-all]');
    if (!target) return;
    if (target.hasAttribute('data-all')) openList();
    else openCharge(target.dataset.date, false);
  });
  layer.addEventListener('click', event => {
    if (event.target === layer) return close();
    const target = event.target.closest('[data-close],[data-back],[data-filter],[data-date],[data-day],[data-cal]');
    if (!target) return;
    if (target.dataset.day) { pickDay(target.dataset.day); openList(true); layer.querySelector(`[data-day="${target.dataset.day}"]`)?.focus({preventScroll: true}); }
    else if (target.dataset.cal) {
      const [y, m] = range.view, next = m + Number(target.dataset.cal);
      range.view = next < 1 ? [y - 1, 12] : next > 12 ? [y + 1, 1] : [y, next];
      openList(true); layer.querySelector(`[data-cal="${target.dataset.cal}"]`)?.focus({preventScroll: true});
    }
    else if (target.hasAttribute('data-close')) close();
    else if (target.hasAttribute('data-back')) openList();
    else if (target.dataset.filter) {
      filter = target.dataset.filter;
      // Start Custom on the latest week you charged, ready to change.
      if (filter === 'custom' && !range.from && nights.length) { const last = nights[nights.length - 1].date, p = parts(last); range.to = last; range.from = nights[Math.max(0, nights.length - 7)].date; range.view = [p[0], p[1]]; }
      openList();
    }
    else openCharge(target.dataset.date, true);
  });
  document.addEventListener('keydown', event => {
    if (event.key === 'Escape' && !layer.hidden) { if (fromList) openList(); else close(); }
  });

  async function load() {
    retryAfter = 0;
    try {
      const response = await fetch('/api/savings?kind=simulation', {cache: 'no-store'});
      if (!response.ok) throw new Error('unavailable');
      const report = await response.json();
      const next = JSON.stringify(report.nights || []);
      if (next === encoded && renderedDay === chicagoToday()) return;
      all = (Array.isArray(report.nights) ? report.nights : [])
        .filter(n => n && n.priced !== false && parts(n.date) && known(n.systemCostUSD))
        .sort((a, b) => a.date < b.date ? -1 : 1);
      html.dataset.savingsHas6pm = all.some(n => n.at6PM && known(n.at6PM.hourlyStandardCostUSD)) ? '1' : '0';
      encoded = next;
      pick();
    } catch {
      encoded = null; retryAfter = Date.now() + 3000;
      if (!nights.length) root.innerHTML = '<section class="sv-card"><p class="sv-empty">Savings unavailable. Retrying…</p></section>';
    }
  }
  // Only nights priced for the chosen comparison count, as on the iPhone.
  function pick() {
    compare = choice();
    nights = all.filter(n => known(base(n)) && base(n) > 0);
    render();
  }
  document.addEventListener('sparc-comparison', () => { close(); pick(); });
  // Recover with the controller heartbeat, even when the browser throttles the 30-second timer.
  document.addEventListener('sparc-state', () => { if (retryAfter && Date.now() >= retryAfter && !view.hidden) load(); });
  load();
  setInterval(() => { if (!view.hidden && layer.hidden) load(); }, 30000);
})();
