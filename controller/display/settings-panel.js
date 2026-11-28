'use strict';
// Settings tab: a list like iPhone Settings. Profile, the car that charges, then Power, Connections, Electricity.
(() => {
  const view = document.getElementById('view-status');
  if (!view) return;

  // ComEd residential delivery, single-family electric, November–December 2026, cents per kWh with riders.
  const DELIVERY = {from: '2026-11-01', to: '2026-12-31', bands: [
    {key: 'overnight', name: 'Overnight', hours: '9 PM – 6 AM', cents: 1.790},
    {key: 'morning', name: 'Morning', hours: '6 AM – 1 PM', cents: 2.289},
    {key: 'peak', name: 'Afternoon peak', hours: '1 PM – 7 PM', cents: 5.999},
    {key: 'evening', name: 'Evening', hours: '7 PM – 9 PM', cents: 2.168}]};
  // The fixed-price plan Savings compares against: supply plus standard delivery, cents per kWh.
  const FIXED = {supply: 8.413, delivery: 3.084};
  const PREF = 'sparc.savingsComparison.v1', CHOICES = ['fixedPlan', 'hourlyAt6PM', 'hourlyAtPlugIn'];
  const CAR_NAMES = {cybertruck: 'Cybertruck', model_x: 'Model X', model_3: 'Model 3'};

  const CSS = `
#view-status.sp-on:not([hidden]){display:block;overflow-y:auto;overscroll-behavior:contain;padding:4px 20px 24px;scrollbar-width:thin;scrollbar-color:#303b34 transparent}
#view-status.sp-on>:not(.sp-root){display:none!important}
.sp-root{display:grid;gap:14px;padding-top:4px}
.sp-col{display:grid;gap:14px;width:100%;max-width:780px;margin:0 auto}
.sp-head{margin:2px 0 0 4px;font-size:34px;font-weight:750;letter-spacing:-.025em;color:#fff}
.sp-group{border-radius:18px;background:#141414;border:1px solid #232323;overflow:hidden}
.sp-row{all:unset;box-sizing:border-box;position:relative;display:grid;grid-template-columns:44px minmax(0,1fr) auto;align-items:center;gap:16px;width:100%;min-height:82px;padding:12px 20px;cursor:pointer}
.sp-row.nav{grid-template-columns:44px minmax(0,1fr) auto 14px}
.sp-row+.sp-row::before{content:"";position:absolute;top:0;left:80px;right:0;height:1px;background:#262626}
.sp-row:active{background:#1e1e1e}
.sp-row:focus-visible{outline:2px solid var(--mint,#ddfbea);outline-offset:-2px;border-radius:18px}
.sp-sq{width:44px;height:44px;border-radius:11px;display:grid;place-items:center;color:#fff}
.sp-sq svg{width:24px;height:24px}
.sp-sq.gray{background:#5b5b60}.sp-sq.blue{background:#0a84ff}.sp-sq.green{background:#2fbf71}.sp-sq.indigo{background:#5e5ce6}.sp-sq.red{background:#e5483b}
.sp-rt{min-width:0}
.sp-rt b{display:block;font-size:19px;font-weight:600;color:#fff}
.sp-rt span{display:block;margin-top:3px;font-size:14px;color:var(--dim,#8a8a8a);overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.sp-row.red .sp-rt b{color:#ff7a6b}
.sp-val{display:inline-flex;align-items:center;gap:8px;font-size:16px;color:var(--muted,#a8a8a8);white-space:nowrap;font-variant-numeric:tabular-nums}
.sp-val.price{font-size:18px;font-weight:700;color:var(--live,#52e39b)}
.sp-chev{width:14px;height:14px;color:#5c5c5c}
.sp-foot{margin:-4px 20px 0;font-size:14px;line-height:1.45;color:var(--dim,#8a8a8a)}
.sp-dot{width:8px;height:8px;border-radius:50%;background:#5a5a5a;flex:none}
.sp-dot.ok{background:var(--live,#52e39b)}
.sp-dot.warn{background:var(--amber,#f2b45a)}
.sp-top{display:flex;align-items:center;gap:14px}
.sp-back{all:unset;box-sizing:border-box;display:inline-flex;align-items:center;gap:6px;min-height:44px;padding:0 16px 0 12px;border-radius:999px;background:#1a1a1a;border:1px solid #2c2c2c;font-size:15px;font-weight:650;color:#fff;cursor:pointer}
.sp-back svg{width:16px;height:16px}
.sp-back:active{background:#222}
.sp-back:focus-visible{outline:2px solid var(--mint,#ddfbea);outline-offset:2px}
.sp-top h2{margin:0;font-size:24px;font-weight:700;letter-spacing:-.02em;color:#fff}
.sp-card{position:relative;overflow:hidden;border-radius:22px;background:linear-gradient(165deg,#161616,#070707);border:1px solid var(--line,#262626);padding:18px 22px}
.sp-conn{display:grid}
.sp-item{padding:16px 0;border-top:1px solid #222}
.sp-item:first-child{border-top:0;padding-top:4px}
.sp-item:last-child{padding-bottom:4px}
.sp-line{display:grid;grid-template-columns:44px minmax(0,1fr) auto;gap:14px;align-items:center}
.sp-ico{width:44px;height:44px;border-radius:13px;display:grid;place-items:center;background:#141414;border:1px solid #262626}
.sp-ico svg{width:22px;height:22px;color:#fff}
.sp-name{min-width:0}
.sp-name b{display:block;font-size:17px;font-weight:650;color:#fff}
.sp-name span{display:block;margin-top:2px;font-size:14px;color:var(--muted,#a8a8a8);overflow-wrap:anywhere}
.sp-pill{display:inline-flex;align-items:center;gap:7px;padding:6px 12px;border-radius:999px;font-size:13px;font-weight:650;white-space:nowrap;background:#151515;border:1px solid #2a2a2a;color:var(--muted,#a8a8a8)}
.sp-pill::before{content:"";width:8px;height:8px;border-radius:50%;background:#5a5a5a}
.sp-pill.ok{color:var(--mint,#ddfbea);border-color:rgba(82,227,155,.35);background:rgba(46,139,99,.16)}
.sp-pill.ok::before{background:var(--live,#52e39b)}
.sp-pill.warn{color:#fbe3bd;border-color:rgba(242,180,90,.4);background:rgba(242,180,90,.1)}
.sp-pill.warn::before{background:var(--amber,#f2b45a)}
.sp-facts{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:4px 16px;margin:12px 0 0 58px}
.sp-facts div{font-size:13px;color:var(--dim,#8a8a8a)}
.sp-facts div b{display:block;margin-top:2px;font-size:15px;font-weight:600;color:#fff;overflow-wrap:anywhere}
.sp-note{margin:10px 0 0 58px;font-size:13px;line-height:1.4;color:var(--dim,#8a8a8a)}
.sp-acts{display:flex;flex-wrap:wrap;align-items:center;gap:8px;margin:12px 0 0 58px}
.sp-acts .sp-lbl{margin:0 4px 0 12px;font-size:13px;color:var(--dim,#8a8a8a)}
.sp-btn{all:unset;box-sizing:border-box;display:inline-flex;align-items:center;justify-content:center;min-height:44px;min-width:64px;padding:0 16px;border-radius:999px;background:#1f1f1f;border:1px solid #303030;font-size:14px;font-weight:650;color:#fff;cursor:pointer;white-space:nowrap}
.sp-btn:active{background:#2a2a2a}
.sp-btn:focus-visible{outline:2px solid var(--mint,#ddfbea);outline-offset:2px}
.sp-btn.primary{background:var(--mint,#ddfbea);border-color:var(--mint,#ddfbea);color:#08140e}
.sp-btn.danger{background:#3a1512;border-color:#6b2a24;color:#ffd9d4}
.sp-btn[disabled]{opacity:.45;pointer-events:none}
.sp-form{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:10px;margin:12px 0 0 58px}
.sp-form label{display:grid;gap:5px;font-size:13px;color:var(--dim,#8a8a8a)}
.sp-form input{box-sizing:border-box;width:100%;min-height:44px;padding:0 14px;border-radius:12px;border:1px solid #333;background:#0d0d0d;color:#fff;font:inherit;font-size:16px}
.sp-form input:focus{outline:2px solid var(--mint,#ddfbea);outline-offset:1px}
.sp-msg{margin:10px 0 0 58px;font-size:13px;line-height:1.4;color:var(--mint,#ddfbea)}
.sp-msg.err{color:#ffb3a8}
.sp-now{display:grid;grid-template-columns:minmax(0,1.15fr) minmax(0,1fr);gap:18px;align-items:center}
.sp-now-h{display:flex;align-items:center;gap:12px}
.sp-eyebrow{margin:0;font-size:12px;font-weight:650;letter-spacing:.1em;text-transform:uppercase;color:var(--muted,#a8a8a8)}
.sp-price{display:flex;align-items:baseline;gap:8px;margin-top:14px}
.sp-price strong{font-size:76px;line-height:.95;font-weight:750;letter-spacing:-.045em;color:var(--live,#52e39b);font-variant-numeric:tabular-nums}
.sp-price span{font-size:18px;font-weight:600;color:var(--muted,#a8a8a8)}
.sp-src{margin:8px 0 0;font-size:14px;color:var(--dim,#8a8a8a)}
.sp-split{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:10px}
.sp-split div{border-radius:16px;background:#111;border:1px solid #222;padding:12px 14px}
.sp-split span{display:block;font-size:12px;letter-spacing:.06em;text-transform:uppercase;color:var(--dim,#8a8a8a)}
.sp-split b{display:block;margin-top:4px;font-size:26px;font-weight:700;color:#fff;font-variant-numeric:tabular-nums}
.sp-split small{display:block;margin-top:2px;font-size:13px;color:var(--dim,#8a8a8a)}
.sp-gh{margin:6px 20px -6px;font-size:12px;font-weight:650;letter-spacing:.1em;text-transform:uppercase;color:var(--dim,#8a8a8a)}
.sp-rate{position:relative;display:grid;grid-template-columns:minmax(0,1fr) auto auto;gap:16px;align-items:center;min-height:56px;padding:0 20px;font-size:16px;color:var(--muted,#a8a8a8)}
.sp-rate+.sp-rate::before,.sp-row.pick+.sp-row.pick::before{content:"";position:absolute;top:0;left:20px;right:0;height:1px;background:#262626}
.sp-rate b{color:#fff;font-weight:650}
.sp-rate .t{font-size:14px;color:var(--dim,#8a8a8a)}
.sp-rate .c{min-width:60px;text-align:right;font-weight:700;color:#fff;font-variant-numeric:tabular-nums}
.sp-rate.now{background:rgba(46,139,99,.14)}
.sp-rate.now b::after{content:"Now";margin-left:8px;padding:2px 7px;border-radius:999px;background:var(--live,#52e39b);color:#08140e;font-size:11px;font-weight:750;vertical-align:1px}
.sp-row.pick{grid-template-columns:minmax(0,1fr) 22px;min-height:68px}
.sp-row.pick.ico{grid-template-columns:44px minmax(0,1fr) 22px}
.sp-row.ico+.sp-row.ico::before{left:80px}
.sp-row.nav.sp-carrow{grid-template-columns:56px minmax(0,1fr) auto 14px;min-height:98px}
.sp-carrow .sp-sq{width:56px;height:56px;border-radius:14px}
.sp-carrow .sp-sq svg{width:30px;height:30px}
.sp-carrow .sp-rt b{font-size:22px;font-weight:700}
.sp-sq.car{background:linear-gradient(160deg,#35c97c,#1d7d4d)}
.sp-sq.avatar{border-radius:50%;background:linear-gradient(160deg,#5b5b62,#2e2e33);font-size:21px;font-weight:700;letter-spacing:.02em}
.sp-namebox{display:grid;grid-template-columns:minmax(0,1fr) auto;gap:10px;align-items:center;padding:16px 20px}
.sp-namebox input{box-sizing:border-box;width:100%;min-height:52px;padding:0 16px;border-radius:12px;border:1px solid #333;background:#0d0d0d;color:#fff;font:inherit;font-size:19px}
.sp-namebox input:focus{outline:2px solid var(--mint,#ddfbea);outline-offset:1px}
.brand .brand-name{min-width:0;max-width:24vw;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.sp-msg.flat{margin:-4px 20px 0}
.sp-toggle{display:flex;align-items:center;justify-content:space-between;gap:16px;margin:12px 0 0 58px;padding:12px 14px;border-radius:14px;background:#101010;border:1px solid #232323}
.sp-toggle b{display:block;font-size:15px;font-weight:650;color:#fff}
.sp-toggle>span>span{display:block;margin-top:2px;font-size:13px;color:var(--dim,#8a8a8a)}
.sp-switch{all:unset;box-sizing:border-box;position:relative;flex:none;width:58px;height:34px;border-radius:999px;background:#3a3a3c;cursor:pointer;transition:background .2s}
.sp-switch i{position:absolute;top:3px;left:3px;width:28px;height:28px;border-radius:50%;background:#fff;box-shadow:0 2px 6px rgba(0,0,0,.4);transition:transform .2s}
.sp-switch[aria-checked="true"]{background:var(--live,#52e39b)}
.sp-switch[aria-checked="true"] i{transform:translateX(24px)}
.sp-switch:focus-visible{outline:2px solid var(--mint,#ddfbea);outline-offset:2px}
.sp-switch[disabled]{opacity:.5;pointer-events:none}
.sp-check{width:22px;height:22px;color:var(--live,#52e39b)}
.sp-layer{position:fixed;inset:0;z-index:48;display:grid;place-items:center;padding:16px;background:rgba(0,0,0,.76);animation:sp-fade .18s ease-out both}
.sp-layer[hidden]{display:none}
.sp-dialog{width:min(460px,100%);border-radius:24px;background:linear-gradient(165deg,#1a1a1a,#0a0a0a);border:1px solid #2c2c2c;padding:24px;box-shadow:0 24px 60px rgba(0,0,0,.6)}
.sp-dialog h2{margin:0;font-size:22px;font-weight:700;color:#fff}
.sp-dialog p{margin:8px 0 0;font-size:15px;line-height:1.45;color:var(--muted,#a8a8a8)}
.sp-dialog .sp-acts{margin:20px 0 0;justify-content:flex-end}
.sp-dialog .sp-msg{margin-left:0}
.sp-sleep{position:fixed;inset:0;z-index:70;background:#000;display:grid;place-items:end center;padding-bottom:40px;cursor:none}
.sp-sleep span{font-size:14px;color:#3a3a3a;animation:sp-out 1.2s ease 2.5s forwards}
.sp-off{position:fixed;inset:0;z-index:70;background:#000;display:grid;place-items:center;text-align:center}
.sp-off h2{margin:0;font-size:28px;font-weight:700;color:#fff}
.sp-off p{margin:10px 0 0;font-size:16px;color:var(--muted,#a8a8a8)}
@keyframes sp-fade{from{opacity:0}}
@keyframes sp-out{to{opacity:0}}
@media (max-width:760px){.sp-now{grid-template-columns:minmax(0,1fr)}.sp-facts{grid-template-columns:minmax(0,1fr)}}
@media (prefers-reduced-motion:reduce){.sp-layer,.sp-sleep span{animation:none}.sp-switch,.sp-switch i{transition:none}}`;
  if (!document.getElementById('sp-style')) {
    const style = document.createElement('style');
    style.id = 'sp-style';
    style.textContent = CSS;
    document.head.append(style);
  }

  // The old tiles stay in the page for the other scripts, just out of sight.
  view.classList.add('sp-on');
  const root = document.createElement('div');
  root.className = 'sp-root';
  view.append(root);
  const layer = document.createElement('div');
  layer.className = 'sp-layer';
  layer.hidden = true;
  document.body.append(layer);

  const svg = d => `<svg viewBox="0 0 24 24" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">${d}</svg>`;
  const ICON = {
    moon: svg('<path d="M20 14.5A8 8 0 1 1 9.5 4a6.5 6.5 0 0 0 10.5 10.5z"/>'),
    restart: svg('<path d="M3 12a9 9 0 1 0 3-6.7"/><path d="M3 4v5h5"/>'),
    power: svg('<path d="M12 3v9"/><path d="M6.3 6.3a8 8 0 1 0 11.4 0"/>'),
    wifi: svg('<path d="M2 8.5a15 15 0 0 1 20 0"/><path d="M5 12a10.5 10.5 0 0 1 14 0"/><path d="M8.5 15.5a5.5 5.5 0 0 1 7 0"/><path d="M12 19h.01"/>'),
    plug: svg('<path d="M9 2v5M15 2v5"/><path d="M6 7h12v4a6 6 0 0 1-12 0z"/><path d="M12 17v5"/>'),
    car: svg('<path d="M5 16h14"/><path d="M3 16v-3l2.5-5h13L21 13v3"/><circle cx="7.5" cy="16.5" r="1.5"/><circle cx="16.5" cy="16.5" r="1.5"/>'),
    bolt: svg('<path d="M13 2L4 14h7l-1 8 9-12h-7z"/>'),
    person: svg('<circle cx="12" cy="8" r="4"/><path d="M4 21a8 8 0 0 1 16 0"/>'),
    phone: svg('<rect x="7" y="2" width="10" height="20" rx="2.5"/><path d="M11 18h2"/>'),
    erase: svg('<path d="M3 12a9 9 0 1 0 3-6.7"/><path d="M3 4v5h5"/><path d="M12 8v4l3 2"/>'),
    link: svg('<path d="M10 13a5 5 0 0 0 7.5.5l3-3a5 5 0 0 0-7-7l-1.7 1.7"/><path d="M14 11a5 5 0 0 0-7.5-.5l-3 3a5 5 0 0 0 7 7l1.7-1.7"/>'),
    go: '<svg class="sp-chev" viewBox="0 0 16 16" aria-hidden="true"><path d="M6 3l5 5-5 5" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg>',
    check: '<svg class="sp-check" viewBox="0 0 24 24" aria-hidden="true"><path d="M5 12.5l4.5 4.5L19 7.5" fill="none" stroke="currentColor" stroke-width="2.6" stroke-linecap="round" stroke-linejoin="round"/></svg>',
    back: '<svg viewBox="0 0 16 16" aria-hidden="true"><path d="M10 3L5 8l5 5" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg>',
  };
  const esc = v => String(v ?? '').replace(/[&<>"']/g, c => ({'&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'})[c]);
  const known = x => typeof x === 'number' && Number.isFinite(x);
  const cents = x => x.toFixed(1) + '¢';
  function chicago(date = new Date()) {
    try {
      const f = new Intl.DateTimeFormat('en-CA', {timeZone: 'America/Chicago', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', hourCycle: 'h23'});
      const p = Object.fromEntries(f.formatToParts(date).map(x => [x.type, x.value]));
      return {day: `${p.year}-${p.month}-${p.day}`, hour: +p.hour, minute: +p.minute};
    } catch { return {day: date.toISOString().slice(0, 10), hour: date.getHours(), minute: date.getMinutes()}; }
  }
  const timeText = iso => { const t = chicago(new Date(iso)); return `${t.hour % 12 || 12}:${String(t.minute).padStart(2, '0')} ${t.hour < 12 ? 'AM' : 'PM'}`; };
  function band(now = chicago()) {
    if (now.day < DELIVERY.from || now.day > DELIVERY.to) return null;
    const h = now.hour;
    return DELIVERY.bands[h < 6 || h >= 21 ? 0 : h < 13 ? 1 : h < 19 ? 2 : 3];
  }

  const html = document.documentElement;
  const has6pm = () => html.dataset.savingsHas6pm === '1';
  function comparison() {
    let c = html.dataset.savingsComparison;
    if (!CHOICES.includes(c)) { try { c = localStorage.getItem(PREF); } catch {} }
    if (!CHOICES.includes(c)) c = 'fixedPlan';
    return c === 'hourlyAt6PM' && !has6pm() ? 'hourlyAtPlugIn' : c;
  }
  // Savings follows this choice at once.
  function setComparison(c) {
    html.dataset.savingsComparison = c;
    try { localStorage.setItem(PREF, c); } catch {}
    document.dispatchEvent(new CustomEvent('sparc-comparison', {detail: c}));
    render();
  }

  let state = null, section = null, editing = false, busy = false, message = null, nameDraft = null;

  async function send(path, body) {
    const response = await fetch(path, {method: 'POST', headers: {'Content-Type': 'application/json'}, body: JSON.stringify(body), cache: 'no-store'});
    let data = null;
    try { data = await response.json(); } catch {}
    if (!response.ok || !data || data.ok === false) throw new Error(data && data.error ? data.error : 'SPARC could not complete that. Try again.');
    return data;
  }

  function plugView(plug) {
    const map = {connected: ['ok', 'Connected'], stale: ['ok', 'Connected'], not_configured: ['', 'Not set up'],
      unverified: ['warn', 'Not verified'], auth_required: ['warn', 'Needs password'], unsupported: ['warn', 'Not supported'],
      unavailable: ['warn', 'Not responding'], error: ['warn', 'Not responding']};
    return map[plug.status] || ['warn', 'Not responding'];
  }
  const MODELS = [['cybertruck', 'Cybertruck'], ['model_x', 'Model X'], ['model_3', 'Model 3']];
  const MODE_NAMES = {virtual: 'Virtual car', smart_plug: 'Smart plug', tesla: 'Tesla'};
  const conn = () => (state || {}).connections || {};
  // Tesla cars on the signed-in account; two with the same name are told apart by the end of the VIN, as on the iPhone.
  function teslas() {
    const t = conn().tesla || {};
    const cars = t.authorized && Array.isArray(t.vehicles) ? t.vehicles : [];
    const base = v => v.displayName || 'Tesla';
    return cars.map(v => ({id: String(v.id), name: cars.some(o => o.id !== v.id && base(o) === base(v)) ? `${base(v)} (…${String(v.vin || '').slice(-4)})` : base(v)}));
  }
  // The car SPARC is charging with right now.
  function carView(s) {
    const c = (s || {}).connections || {}, snap = (s || {}).snapshot || {}, t = c.tesla || {};
    if (c.activeMode === 'tesla') {
      const car = teslas().find(v => v.id === String(t.vehicleId)), reading = t.chargeState || {};
      return {key: 'tesla:' + t.vehicleId, name: car ? car.name : (t.vehicleName || 'Your Tesla'),
        battery: known(reading.batteryPercent) ? reading.batteryPercent : null, plugged: typeof reading.pluggedIn === 'boolean' ? reading.pluggedIn : null};
    }
    const v = c.virtual || {};
    return {key: 'virtual', name: 'Virtual ' + (CAR_NAMES[v.model] || 'car'),
      battery: known((s || {}).batteryPercent) ? s.batteryPercent : known(v.batteryPercent) ? v.batteryPercent : null,
      plugged: typeof snap.pluggedIn === 'boolean' ? snap.pluggedIn : typeof v.pluggedIn === 'boolean' ? v.pluggedIn : null};
  }
  const carStatus = car => [car.battery !== null ? Math.round(car.battery) + '%' : null,
    car.plugged === true ? 'Plugged in' : car.plugged === false ? 'Not plugged in' : null].filter(Boolean).join(' · ') || 'No reading yet';
  // This SPARC box's name: SPARC until the owner renames it. Every phone shows the same one.
  const boxName = () => (((state || {}).profile || {}).name) || 'SPARC';
  const initials = name => name.split(/\s+/).filter(Boolean).slice(0, 2).map(w => Array.from(w)[0].toUpperCase()).join('');
  const phoneCount = () => (((state || {}).clients || {}).pairedCount) || 0;
  const note = where => message && message.where === where ? `<p class="sp-msg${where === 'plug' ? '' : ' flat'}${message.error ? ' err' : ''}" role="status">${esc(message.text)}</p>` : '';
  function prices() {
    const pricing = (state || {}).pricing || {}, current = band();
    const supply = pricing.status === 'live' && known(pricing.rateCents) ? pricing.rateCents : null;
    return {pricing, current, supply, total: supply !== null && current ? supply + current.cents : null};
  }

  function homeHTML() {
    const s = state || {}, wifi = (s.controller || {}).wifi || {}, plug = (s.connections || {}).smartPlug || {}, car = carView(s), p = prices();
    const plugOk = plugView(plug)[0] === 'ok', trouble = [!wifi.connected && 'Wi-Fi', !plugOk && 'Smart plug'].filter(Boolean);
    const name = boxName(), phones = phoneCount();
    return `<div class="sp-col"><h2 class="sp-head">Settings</h2>
      <div class="sp-group">
        <button type="button" class="sp-row nav sp-carrow" data-open="profile"><span class="sp-sq avatar">${esc(initials(name))}</span>
          <span class="sp-rt"><b>${esc(name)}</b><span>Name · ${phones === 0 ? 'No phones yet' : phones === 1 ? '1 phone' : phones + ' phones'} · Reset SPARC</span></span><span></span>${ICON.go}</button>
      </div>
      <div class="sp-group">
        <button type="button" class="sp-row nav sp-carrow" data-open="car"><span class="sp-sq car">${ICON.car}</span>
          <span class="sp-rt"><b>${esc(car.name)}</b><span>Charging with this car · ${esc(carStatus(car))}</span></span><span class="sp-val">Change car</span>${ICON.go}</button>
      </div>
      <div class="sp-group">
        <button type="button" class="sp-row nav" data-open="power"><span class="sp-sq gray">${ICON.power}</span>
          <span class="sp-rt"><b>Power</b><span>Sleep screen, restart, turn off</span></span><span></span>${ICON.go}</button>
        <button type="button" class="sp-row nav" data-open="connections"><span class="sp-sq blue">${ICON.link}</span>
          <span class="sp-rt"><b>Connections</b><span>Type: ${esc(MODE_NAMES[(s.connections || {}).mode] || 'Virtual car')} · Wi-Fi, plug, Tesla</span></span>
          <span class="sp-val"><i class="sp-dot ${trouble.length ? 'warn' : 'ok'}"></i>${trouble.length ? `${trouble.join(' and ')} ${trouble.length > 1 ? 'need' : 'needs'} a look` : 'All connected'}</span>${ICON.go}</button>
        <button type="button" class="sp-row nav" data-open="electricity"><span class="sp-sq green">${ICON.bolt}</span>
          <span class="sp-rt"><b>Electricity</b><span>ComEd · Hourly Pricing</span></span>
          <span class="sp-val${p.total !== null ? ' price' : ''}">${p.total !== null ? `${cents(p.total)} per kWh` : 'Waiting for price'}</span>${ICON.go}</button>
      </div></div>`;
  }

  function top(title) {
    return `<div class="sp-top"><button type="button" class="sp-back" data-open="">${ICON.back}Settings</button><h2>${title}</h2></div>`;
  }
  function profileHTML() {
    const name = boxName(), phones = phoneCount();
    return `<div class="sp-col">${top('Profile')}
      <p class="sp-gh">Name of this SPARC</p>
      <div class="sp-group"><div class="sp-namebox">
        <input id="sp-name" maxlength="30" autocomplete="off" spellcheck="false" placeholder="SPARC" aria-label="Name of this SPARC" value="${esc(name)}">
        <button type="button" class="sp-btn primary" data-act="name-save"${busy ? ' disabled' : ''}>Save</button>
      </div></div>
      ${note('name')}
      <p class="sp-foot">Shown on this screen and on every phone. Leave it empty to go back to SPARC. You can rename it from the SPARC app too.</p>
      <p class="sp-gh">Phones</p>
      <div class="sp-group">
        <div class="sp-row" style="cursor:default"><span class="sp-sq blue">${ICON.phone}</span>
          <span class="sp-rt"><b>${phones === 0 ? 'No phones yet' : phones === 1 ? '1 phone uses SPARC' : phones + ' phones use SPARC'}</b><span>There's no sign-in. A phone pairs with SPARC's pairing code.</span></span><span></span></div>
      </div>
      <p class="sp-foot">To remove a phone, open the SPARC app on it and choose Settings, then Disconnect this iPhone.</p>
      <p class="sp-gh">Reset</p>
      <div class="sp-group">
        <button type="button" class="sp-row red" data-act="reset"${busy ? ' disabled' : ''}><span class="sp-sq red">${ICON.erase}</span>
          <span class="sp-rt"><b>Reset SPARC</b><span>Erase schedules, car sign-ins and the smart plug.</span></span><span></span></button>
      </div>
      ${note('reset')}
      <p class="sp-foot">Wi-Fi, pairing and charging history stay, so phones stay connected.</p>
    </div>`;
  }
  function powerHTML() {
    return `<div class="sp-col">${top('Power')}
      <div class="sp-group">
        <button type="button" class="sp-row" data-act="sleep"><span class="sp-sq indigo">${ICON.moon}</span>
          <span class="sp-rt"><b>Sleep screen</b><span>The screen goes dark. Tap anywhere to wake it.</span></span><span></span></button>
        <button type="button" class="sp-row" data-act="restart"><span class="sp-sq gray">${ICON.restart}</span>
          <span class="sp-rt"><b>Restart</b><span>Back in about a minute.</span></span><span></span></button>
        <button type="button" class="sp-row red" data-act="shutdown"><span class="sp-sq red">${ICON.power}</span>
          <span class="sp-rt"><b>Turn off</b><span>Shuts SPARC down safely before you unplug it.</span></span><span></span></button>
      </div>
      <p class="sp-foot">Your charging plans are kept when SPARC restarts or turns off.</p></div>`;
  }
  function carHTML() {
    const c = conn(), t = c.tesla || {}, now = carView(state), list = teslas(), v = c.virtual || {};
    const tick = on => on ? ICON.check : '<span></span>';
    const pick = (key, icon, title, sub, on) => `<button type="button" class="sp-row pick ico" data-car="${esc(key)}" aria-pressed="${on}"${busy ? ' disabled' : ''}><span class="sp-sq ${on ? 'green' : 'gray'}">${icon}</span><span class="sp-rt"><b>${esc(title)}</b><span>${esc(sub)}</span></span>${tick(on)}</button>`;
    return `<div class="sp-col">${top('Car')}
      <p class="sp-gh">Charging with</p>
      <div class="sp-group">
        ${pick('virtual', ICON.car, 'Virtual ' + (CAR_NAMES[v.model] || 'car'), now.key === 'virtual' ? carStatus(now) : 'Simulated car', now.key === 'virtual')}
        ${list.map(car => pick('tesla:' + car.id, ICON.bolt, car.name, now.key === 'tesla:' + car.id ? carStatus(now) : 'Your Tesla', now.key === 'tesla:' + car.id)).join('')}
        ${list.length ? '' : `<button type="button" class="sp-row nav ico" data-open="connections"><span class="sp-sq gray">${ICON.bolt}</span><span class="sp-rt"><b>Tesla</b><span>${t.authorized ? 'No cars on this Tesla account' : 'Not connected · set it up in Connections'}</span></span><span></span>${ICON.go}</button>`}
      </div>
      ${note('car')}
      <p class="sp-gh">Virtual car model</p>
      <div class="sp-group">${MODELS.map(([key, name]) => `<button type="button" class="sp-row pick" data-model="${key}" aria-pressed="${v.model === key}"${busy ? ' disabled' : ''}><span class="sp-rt"><b>${name}</b><span>${key === 'cybertruck' ? 'Shown with the Cybertruck picture' : 'Shown as a simple car outline'}</span></span>${tick(v.model === key)}</button>`).join('')}</div>
      ${note('model')}
      <p class="sp-foot">The Charge tab always shows the car you pick here.</p>
    </div>`;
  }
  function teslaView(t) {
    if (!t.configured) return ['', 'Not set up', 'Needs a one-time private setup on the Pi'];
    if (!t.authorized) return ['', 'Not connected', 'Sign in with Tesla to charge your car'];
    if (!t.commandsReady) return ['warn', 'Needs approval', `${t.vehicleName || 'Your Tesla'} · approve SPARC in the Tesla app`];
    return ['ok', 'Ready', t.vehicleName || 'Pick your car under Car'];
  }
  function connectionsHTML() {
    const s = state || {}, c = conn(), wifi = (s.controller || {}).wifi || {}, plug = c.smartPlug || {}, t = c.tesla || {};
    const [plugTone, plugLabel] = plugView(plug), live = plug.status === 'connected' || plug.status === 'stale';
    const [teslaTone, teslaLabel, teslaSub] = teslaView(t);
    const following = plug.verified === true && c.activeMode === 'virtual' && plug.followVirtual === true;
    const type = (mode, icon, sub) => `<button type="button" class="sp-row pick ico" data-mode="${mode}" aria-pressed="${c.mode === mode}"${busy ? ' disabled' : ''}><span class="sp-sq ${c.mode === mode ? 'blue' : 'gray'}">${icon}</span><span class="sp-rt"><b>${MODE_NAMES[mode]}</b><span>${sub}</span></span>${c.mode === mode ? ICON.check : '<span></span>'}</button>`;
    return `<div class="sp-col">${top('Connections')}
      <p class="sp-gh">Connection type</p>
      <div class="sp-group">
        ${type('virtual', ICON.car, 'No hardware. SPARC simulates the car.')}
        ${type('smart_plug', ICON.plug, 'A Shelly smart plug switches the charger on and off.')}
        ${type('tesla', ICON.bolt, 'SPARC talks to your Tesla directly.')}
      </div>
      ${note('type')}
      <p class="sp-foot">The car that charges is chosen under Car.</p>
      <p class="sp-gh">Devices</p>
      <section class="sp-card sp-group"><div class="sp-conn">
      <div class="sp-item">
        <div class="sp-line"><span class="sp-ico">${ICON.wifi}</span>
          <span class="sp-name"><b>Wi-Fi</b><span>${wifi.connected ? esc(wifi.ssid || 'Connected network') : 'No network'}</span></span>
          <span class="sp-pill ${wifi.connected ? 'ok' : 'warn'}">${wifi.connected ? 'Connected' : 'Offline'}</span></div>
        <p class="sp-note">To join a different network, restart SPARC, then choose Wi-Fi in the SPARC app within 10 minutes.</p>
      </div>
      <div class="sp-item">
        <div class="sp-line"><span class="sp-ico">${ICON.plug}</span>
          <span class="sp-name"><b>Smart plug</b><span>${esc(plug.deviceName || 'Shelly smart plug')}</span></span>
          <span class="sp-pill ${plugTone}">${plugLabel}</span></div>
        <div class="sp-facts">
          <div>Address<b>${esc(plug.address || 'Not set')}</b></div>
          <div>Model<b>${esc(plug.model || '—')}</b></div>
          <div>Power now<b>${live && known(plug.powerW) ? Math.round(plug.powerW) + ' W' : '—'}</b></div>
        </div>
        ${plug.verified === true && c.activeMode === 'virtual' && typeof plug.followVirtual === 'boolean' ? `<div class="sp-toggle"><span><b>Follow the virtual car</b><span>The plug turns on while the virtual car charges.</span></span><button type="button" class="sp-switch" role="switch" aria-checked="${plug.followVirtual}" aria-label="Follow the virtual car" data-act="plug-follow"${busy ? ' disabled' : ''}><i></i></button></div>` : ''}
        ${editing ? `<div class="sp-form">
            <label>Plug address<input id="sp-plug-address" inputmode="decimal" autocomplete="off" spellcheck="false" value="${esc(plug.address || '')}"></label>
            <label>Plug password (only if it has one)<input id="sp-plug-password" type="password" autocomplete="off"></label>
          </div>
          <div class="sp-acts"><button type="button" class="sp-btn primary" data-act="plug-save"${busy ? ' disabled' : ''}>Save and connect</button><button type="button" class="sp-btn" data-act="plug-cancel">Cancel</button></div>`
        : `<div class="sp-acts">
            <button type="button" class="sp-btn" data-act="plug-check"${busy || !plug.address ? ' disabled' : ''}>Check connection</button>
            <button type="button" class="sp-btn" data-act="plug-edit">${plug.address ? 'Change' : 'Set up'}</button>
            ${live && !following ? `<span class="sp-lbl">Outlet</span><button type="button" class="sp-btn" data-act="plug-on">On</button><button type="button" class="sp-btn" data-act="plug-off">Off</button>` : ''}
          </div>`}
        ${note('plug')}
      </div>
      <div class="sp-item">
        <div class="sp-line"><span class="sp-ico">${ICON.bolt}</span>
          <span class="sp-name"><b>Tesla</b><span>${esc(teslaSub)}</span></span>
          <span class="sp-pill ${teslaTone}">${teslaLabel}</span></div>
        <div class="sp-acts"><button type="button" class="sp-btn" data-act="tesla">${t.authorized ? 'Manage Tesla' : 'Set up Tesla'}</button></div>
      </div>
    </div></section></div>`;
  }
  function electricityHTML() {
    const p = prices(), c = comparison(), hourly = c !== 'fixedPlan';
    const check = on => on ? '<svg class="sp-check" viewBox="0 0 24 24" aria-hidden="true"><path d="M5 12.5l4.5 4.5L19 7.5" fill="none" stroke="currentColor" stroke-width="2.6" stroke-linecap="round" stroke-linejoin="round"/></svg>' : '<span></span>';
    const pick = (value, title, sub, on) => `<button type="button" class="sp-row pick" data-cmp="${value}" aria-pressed="${on}"><span class="sp-rt"><b>${title}</b><span>${sub}</span></span>${check(on)}</button>`;
    return `<div class="sp-col">${top('Electricity')}
      <section class="sp-card sp-now" aria-label="Price now">
        <div>
          <div class="sp-now-h"><p class="sp-eyebrow">Price now</p>${p.supply !== null ? `<span class="sp-pill ok">Live · ${timeText(p.pricing.observedAt)}</span>` : '<span class="sp-pill warn">Not live</span>'}</div>
          <div class="sp-price">${p.total !== null ? `<strong>${cents(p.total)}</strong><span>per kWh</span>` : '<span>Waiting for the live price…</span>'}</div>
          <p class="sp-src">ComEd · Hourly Pricing</p>
        </div>
        <div class="sp-split">
          <div><span>Supply</span><b>${p.supply !== null ? cents(p.supply) : '—'}</b><small>Live hourly price</small></div>
          <div><span>Delivery</span><b>${p.current ? cents(p.current.cents) : '—'}</b><small>${p.current ? p.current.name + ' rate' : 'Time-of-day rate'}</small></div>
        </div>
      </section>
      <p class="sp-gh">Compare savings with</p>
      <div class="sp-group">
        ${pick('fixedPlan', 'Fixed-price plan', `${cents(FIXED.supply + FIXED.delivery)} per kWh at any hour`, !hourly)}
        ${pick('hourly', 'Hourly pricing', has6pm() ? 'Without SPARC, the car charges right away' : 'Without SPARC, the car charges right away at plug-in', hourly)}
      </div>
      ${hourly && has6pm() ? `<p class="sp-gh">Charging starts</p>
      <div class="sp-group">
        ${pick('hourlyAt6PM', '6 PM', 'When you get home', c === 'hourlyAt6PM')}
        ${pick('hourlyAtPlugIn', 'At plug-in', '10 PM', c === 'hourlyAtPlugIn')}
      </div>` : ''}
      <p class="sp-foot">The Savings tab measures what you saved against this.</p>
      <p class="sp-gh">Delivery rates · time of day</p>
      <div class="sp-group">${DELIVERY.bands.map(b => `<div class="sp-rate${p.current && p.current.key === b.key ? ' now' : ''}"><b>${b.name}</b><span class="t">${b.hours}</span><span class="c">${p.current ? cents(b.cents) : '—'}</span></div>`).join('')}</div>
    </div>`;
  }

  function render() {
    const focused = document.activeElement && root.contains(document.activeElement) ? (document.activeElement.dataset.act || document.activeElement.dataset.open) : null;
    const address = document.getElementById('sp-plug-address'), password = document.getElementById('sp-plug-password');
    const draft = editing && address ? {address: address.value, password: password ? password.value : ''} : null;
    root.innerHTML = section === 'profile' ? profileHTML() : section === 'power' ? powerHTML() : section === 'car' ? carHTML() : section === 'connections' ? connectionsHTML() : section === 'electricity' ? electricityHTML() : homeHTML();
    if (draft && document.getElementById('sp-plug-address')) {
      document.getElementById('sp-plug-address').value = draft.address;
      document.getElementById('sp-plug-password').value = draft.password;
    }
    // A name being typed survives a redraw; a saved name or a reset replaces it.
    if (nameDraft !== null && document.getElementById('sp-name')) document.getElementById('sp-name').value = nameDraft;
    if (focused) root.querySelector(`[data-act="${focused}"],[data-open="${focused}"]`)?.focus({preventScroll: true});
  }
  // Keep typing undisturbed: while a field has focus, wait to redraw.
  let pending = false;
  function refresh() {
    const active = document.activeElement;
    if (active && root.contains(active) && active.tagName === 'INPUT') { pending = true; return; }
    pending = false;
    render();
  }
  root.addEventListener('focusout', () => setTimeout(() => { if (pending) refresh(); }, 0));

  function dialog(title, text, confirm, danger, run) {
    layer.innerHTML = `<div class="sp-dialog" role="alertdialog" aria-modal="true" aria-labelledby="sp-d-title">
      <h2 id="sp-d-title">${esc(title)}</h2><p>${esc(text)}</p><p class="sp-msg err" hidden></p>
      <div class="sp-acts"><button type="button" class="sp-btn" data-no>Cancel</button><button type="button" class="sp-btn ${danger ? 'danger' : 'primary'}" data-yes>${esc(confirm)}</button></div>
    </div>`;
    layer.hidden = false;
    layer.querySelector('[data-no]').focus({preventScroll: true});
    layer.onclick = async event => {
      if (event.target === layer || event.target.closest('[data-no]')) { layer.hidden = true; layer.onclick = null; return; }
      const yes = event.target.closest('[data-yes]');
      if (!yes || yes.disabled) return;
      yes.disabled = true;
      try { await run(); layer.hidden = true; layer.onclick = null; }
      catch (error) { const m = layer.querySelector('.sp-msg'); m.textContent = error.message; m.hidden = false; yes.disabled = false; }
    };
  }
  function screen(className, html) {
    const el = document.createElement('div');
    el.className = className;
    el.innerHTML = html;
    document.body.append(el);
    return el;
  }
  function sleep() {
    const el = screen('sp-sleep', '<span>Tap to wake</span>');
    el.setAttribute('role', 'button');
    el.setAttribute('aria-label', 'Wake the screen');
    el.addEventListener('click', event => { event.preventDefault(); event.stopPropagation(); el.remove(); });
  }
  function power(action) {
    const off = action === 'shutdown';
    dialog(off ? 'Turn off SPARC?' : 'Restart SPARC?',
      off ? 'Charging control stops until SPARC is plugged back in. Wait for the screen to go dark before unplugging.'
          : 'SPARC restarts and comes back to this screen in about a minute. Charging plans are kept.',
      off ? 'Turn off' : 'Restart', off, async () => {
        await send('/api/power', {action});
        screen('sp-off', off ? '<div><h2>Turning off…</h2><p>Unplug SPARC once this screen goes dark.</p></div>'
                             : '<div><h2>Restarting…</h2><p>SPARC will be back in about a minute.</p></div>');
      });
  }
  async function plugAction(path, body, done) {
    if (busy) return;
    busy = true; message = {text: 'Working…', where: 'plug'}; render();
    try { state = await send(path, body); message = {text: done, at: Date.now(), where: 'plug'}; editing = false; }
    catch (error) { message = {text: error.message, error: true, where: 'plug'}; }
    finally { busy = false; render(); }
  }
  async function savePlug() {
    const address = document.getElementById('sp-plug-address').value.trim(), password = document.getElementById('sp-plug-password').value;
    const c = (state || {}).connections || {};
    if (!address) { message = {text: 'Enter the plug address, for example 192.168.1.40.', error: true, where: 'plug'}; return render(); }
    if (busy) return;
    busy = true; message = {text: 'Connecting…', where: 'plug'}; render();
    try {
      await send('/api/connections', {mode: 'smart_plug', expectedRevision: c.revision, smartPlug: {address, vehicleSource: (c.smartPlug || {}).vehicleSource || 'virtual'}});
      state = await send('/api/connections/plug/check', password ? {password} : {});
      editing = false; message = {text: 'Smart plug connected and verified.', at: Date.now(), where: 'plug'};
    } catch (error) { message = {text: error.message, error: true, where: 'plug'}; }
    finally { busy = false; render(); }
  }

  async function task(where, run, done) {
    if (busy) return;
    busy = true; message = {text: 'Working…', where}; render();
    try { await run(); message = {text: done, at: Date.now(), where}; }
    catch (error) { message = {text: error.message, error: true, where}; }
    finally { busy = false; render(); }
  }
  // The same steps as the iPhone: the Pi only changes Tesla while the virtual car charges, and reads the car before using it.
  async function useCar(key) {
    if (key === 'virtual') { state = await send('/api/connections/activate', {mode: 'virtual'}); return; }
    const id = key.slice(6), t = conn().tesla || {};
    if (String(t.vehicleId) !== id) {
      if (conn().activeMode === 'tesla') state = await send('/api/connections/activate', {mode: 'virtual'});
      state = await send('/api/connections/tesla/select', {vehicleId: id});
    }
    state = await send('/api/connections/tesla/refresh', {});
    if (!(conn().tesla || {}).commandsReady) throw new Error('Approve SPARC in the Tesla app, then try again.');
    state = await send('/api/connections/activate', {mode: 'tesla'});
  }
  function chooseCar(key) {
    const now = carView(state);
    if (busy || key === now.key) return;
    const name = key === 'virtual' ? 'Virtual ' + (CAR_NAMES[(conn().virtual || {}).model] || 'car') : (teslas().find(v => 'tesla:' + v.id === key) || {}).name || 'your Tesla';
    dialog(`Charge with ${name}?`,
      key === 'virtual' ? 'Every screen will show the virtual car again. Nothing is sent to your Tesla.'
        : conn().activeMode === 'tesla' ? `Every screen will show ${name}. If it hasn't approved SPARC yet, the virtual car charges until you approve it in the Tesla app.`
        : "Every screen will show your Tesla, with the same schedule and routine. SPARC starts and stops it only while it's home and plugged in. The virtual car's history stays with it.",
      `Use ${name}`, false, async () => { await useCar(key); message = {text: `SPARC is charging with ${name}.`, at: Date.now(), where: 'car'}; render(); });
  }
  function chooseMode(mode) {
    const c = conn();
    if (busy || mode === c.mode) return;
    const t = c.tesla || {}, plug = c.smartPlug || {};
    const extra = mode === 'tesla' && !t.authorized ? ' Set up Tesla under Devices to finish.' : mode === 'smart_plug' && !plug.address ? ' Add the plug under Devices to finish.' : '';
    dialog(`Use ${MODE_NAMES[mode].toLowerCase()}?`, `SPARC saves this as how it connects. ${carView(state).name} stays the car that charges.${extra}`,
      `Use ${MODE_NAMES[mode].toLowerCase()}`, false, async () => {
        state = await send('/api/connections', {mode, expectedRevision: conn().revision});
        message = {text: `Connection type is now ${MODE_NAMES[mode].toLowerCase()}.`, at: Date.now(), where: 'type'}; render();
      });
  }

  function saveName() {
    const field = document.getElementById('sp-name');
    if (!field) return;
    const name = field.value.trim();
    task('name', async () => { state = await send('/api/profile', {name}); nameDraft = null; field.blur(); }, `Saved. This box is now called ${name || 'SPARC'}.`);
  }
  function resetSparc() {
    if (busy) return;
    dialog('Reset SPARC?',
      "This erases charging schedules and the routine, the virtual car's progress, the smart plug and every Tesla sign-in, and names the box SPARC again. SPARC stops controlling your car; nothing is sent to it. Wi-Fi, pairing and charging history stay, so phones stay connected.",
      'Erase and reset', true, async () => {
        state = await send('/api/reset', {confirm: 'reset'});
        nameDraft = null;
        message = {text: 'SPARC is reset. Phones stay connected.', at: Date.now(), where: 'reset'}; render();
      });
  }
  root.addEventListener('input', event => { if (event.target.id === 'sp-name') nameDraft = event.target.value; });
  root.addEventListener('keydown', event => { if (event.key === 'Enter' && event.target.id === 'sp-name') { event.preventDefault(); saveName(); } });

  root.addEventListener('click', event => {
    const open = event.target.closest('[data-open]');
    if (open) { section = open.dataset.open || null; editing = false; message = null; nameDraft = null; view.scrollTop = 0; render(); root.querySelector(section ? '.sp-back' : '.sp-row')?.focus({preventScroll: true}); return; }
    const car = event.target.closest('[data-car]')?.dataset.car;
    if (car) return chooseCar(car);
    const model = event.target.closest('[data-model]')?.dataset.model;
    if (model) {
      const c = conn();
      if (model !== (c.virtual || {}).model) task('model', async () => { state = await send('/api/connections', {mode: c.mode, expectedRevision: c.revision, virtual: {model}}); }, `The virtual car is now a ${CAR_NAMES[model]}.`);
      return;
    }
    const mode = event.target.closest('[data-mode]')?.dataset.mode;
    if (mode) return chooseMode(mode);
    const cmp = event.target.closest('[data-cmp]')?.dataset.cmp;
    if (cmp) {
      const next = cmp === 'hourly' ? (comparison() !== 'fixedPlan' ? comparison() : has6pm() ? 'hourlyAt6PM' : 'hourlyAtPlugIn') : cmp;
      setComparison(next);
      root.querySelector(`[data-cmp="${cmp}"]`)?.focus({preventScroll: true});
      return;
    }
    const act = event.target.closest('[data-act]')?.dataset.act;
    if (!act) return;
    if (act === 'name-save') saveName();
    else if (act === 'reset') resetSparc();
    else if (act === 'sleep') sleep();
    else if (act === 'restart' || act === 'shutdown') power(act);
    else if (act === 'plug-check') plugAction('/api/connections/plug/check', {}, 'Smart plug verified. The outlet was not switched.');
    else if (act === 'plug-edit') { editing = true; message = null; render(); document.getElementById('sp-plug-address')?.focus(); }
    else if (act === 'plug-cancel') { editing = false; message = null; render(); }
    else if (act === 'plug-save') savePlug();
    else if (act === 'plug-on' || act === 'plug-off') {
      const on = act === 'plug-on';
      dialog(on ? 'Turn the outlet on?' : 'Turn the outlet off?', on ? 'Power flows to whatever is plugged into the smart plug.' : 'Power to whatever is plugged into the smart plug stops.',
        on ? 'Turn on' : 'Turn off', !on, async () => { state = await send('/api/connections/plug/power', {on}); message = {text: on ? 'Outlet turned on.' : 'Outlet turned off.', at: Date.now(), where: 'plug'}; render(); });
    } else if (act === 'plug-follow') {
      const c = conn(), plug = c.smartPlug || {}, on = !plug.followVirtual;
      task('plug', async () => { state = await send('/api/connections', {mode: c.mode, expectedRevision: c.revision, smartPlug: {address: plug.address, vehicleSource: 'virtual', followVirtual: on}}); },
        on ? 'The plug now follows the virtual car.' : 'The plug no longer follows the virtual car.');
    } else if (act === 'tesla') {
      // Tesla sign-in and key pairing use the screen's existing Tesla setup.
      document.querySelector('[data-connection-mode="tesla"]')?.click();
    }
  });

  // The top bar shows this box's name in place of SPARC.
  function showBoxName() {
    const brand = document.getElementById('brand');
    if (!brand) return;
    let label = brand.querySelector('.brand-name');
    if (!label) {
      [...brand.childNodes].filter(n => n.nodeType === Node.TEXT_NODE).forEach(n => n.remove());
      label = document.createElement('span');
      label.className = 'brand-name';
      brand.append(label);
    }
    if (label.textContent !== boxName()) { label.textContent = boxName(); brand.setAttribute('aria-label', boxName()); }
  }

  let shown = '';
  document.addEventListener('sparc-state', event => {
    state = event.detail;
    showBoxName();
    if (view.hidden) return;
    if (message && message.at && Date.now() - message.at > 10000) { message = null; shown = ''; }
    // Redraw only when something on this screen changed.
    const c = state.connections || {}, t = c.tesla || {}, key = JSON.stringify([section, state.controller && state.controller.wifi, c.smartPlug, c.activeMode, c.mode, c.revision, c.virtual,
      [t.configured, t.authorized, t.commandsReady, t.vehicleId, t.vehicleName, (t.vehicles || []).length, t.chargeState && [t.chargeState.batteryPercent, t.chargeState.pluggedIn]],
      state.batteryPercent, state.snapshot && state.snapshot.pluggedIn, state.profile, state.clients && state.clients.pairedCount, state.pricing && [state.pricing.rateCents, state.pricing.status, state.pricing.observedAt], chicago().hour]);
    if (key !== shown) { shown = key; refresh(); }
  });
  // Opening the tab starts on the Settings list, unless another screen asked for a page (the Charge tab's car name opens Car).
  let next = null;
  document.addEventListener('sparc-settings-open', event => { next = event.detail; if (!view.hidden) { section = next; next = null; message = null; render(); } });
  new MutationObserver(() => { if (!view.hidden) { section = next; next = null; editing = false; message = null; shown = ''; refresh(); } })
    .observe(view, {attributes: true, attributeFilter: ['hidden']});
  render();
})();
