'use strict';
// Charge tab: the car's light bar glows while it charges, "Ready to go" becomes Charge full / Keep charging,
// and the car SPARC is charging is named under the title (tap it to change car).
(() => {
  const app = document.getElementById('app');
  const actions = document.querySelector('#view-charge .actions');
  const main = document.getElementById('btn-main');
  if (!app || !actions || !main) return;

  const CSS = `
.app[data-state="charging"] .lb-core{opacity:1;stroke:#effff6}
.app[data-state="charging"] .lb-glow{opacity:1;stroke:#52e39b;stroke-width:46;animation:cp-breathe 1.8s ease-in-out infinite}
.lb-run{fill:none;stroke:#ffffff;stroke-width:9;stroke-linecap:round;stroke-dasharray:12 88;opacity:0;transition:opacity .6s}
.app[data-state="charging"] .lb-run{opacity:.95;animation:cp-run 2.2s linear infinite}
@keyframes cp-breathe{0%,100%{opacity:.5}50%{opacity:1}}
@keyframes cp-run{from{stroke-dashoffset:100}to{stroke-dashoffset:0}}
.cp-car{all:unset;box-sizing:border-box;display:inline-flex;align-items:center;gap:8px;min-height:40px;margin-top:2px;padding:0 12px 0 10px;border-radius:999px;background:#151515;border:1px solid #2a2a2a;font-size:14px;font-weight:650;color:#e9e9e9;cursor:pointer;max-width:100%}
.cp-car:active{background:#1d1d1d}
.cp-car:focus-visible{outline:2px solid var(--mint,#ddfbea);outline-offset:2px}
.cp-car .car{flex:none;width:20px;height:20px;color:var(--live,#52e39b)}
.cp-car .chev{flex:none;width:12px;height:12px;color:#7a7a7a}
.cp-car .txt{overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.cp-car .dim{color:var(--dim,#8a8a8a);font-weight:600}
.cp-full{display:none}
.app[data-state="complete"] #btn-main{display:none}
.app[data-state="complete"] .cp-full{display:inline-flex}
.cp-full.keep{background:rgba(242,180,90,.12);border-color:rgba(242,180,90,.45);color:#fbe3bd;box-shadow:none}
.cp-full.keep .i{color:var(--amber,#f2b45a)}
.cp-layer{position:fixed;inset:0;z-index:48;display:grid;place-items:center;padding:16px;background:rgba(0,0,0,.76);animation:cp-fade .18s ease-out both}
.cp-layer[hidden]{display:none}
.cp-dialog{width:min(480px,100%);border-radius:24px;background:linear-gradient(165deg,#1a1a1a,#0a0a0a);border:1px solid #2c2c2c;padding:26px;box-shadow:0 24px 60px rgba(0,0,0,.6)}
.cp-dialog h2{margin:0;font-size:24px;font-weight:700;color:#fff}
.cp-dialog p{margin:10px 0 0;font-size:16px;line-height:1.45;color:var(--muted,#a8a8a8)}
.cp-warn{display:flex;gap:10px;align-items:flex-start;margin-top:14px;padding:12px 14px;border-radius:14px;background:rgba(242,180,90,.08);border:1px solid rgba(242,180,90,.32);font-size:14px;line-height:1.45;color:#fbe3bd}
.cp-warn svg{flex:none;width:20px;height:20px;margin-top:1px;color:var(--amber,#f2b45a)}
.cp-err{margin:12px 0 0;font-size:14px;color:#ffb3a8}
.cp-acts{display:flex;justify-content:flex-end;gap:10px;margin-top:22px}
.cp-btn{all:unset;box-sizing:border-box;display:inline-flex;align-items:center;justify-content:center;min-height:52px;padding:0 22px;border-radius:999px;background:#1f1f1f;border:1px solid #303030;font-size:16px;font-weight:700;color:#fff;cursor:pointer;white-space:nowrap}
.cp-btn.go{background:var(--live,#52e39b);border-color:var(--live,#52e39b);color:#06140d}
.cp-btn.amber{background:var(--amber,#f2b45a);border-color:var(--amber,#f2b45a);color:#1d1203}
.cp-btn:focus-visible{outline:2px solid var(--mint,#ddfbea);outline-offset:2px}
.cp-btn[disabled]{opacity:.5;pointer-events:none}
@keyframes cp-fade{from{opacity:0}}
@media (prefers-reduced-motion:reduce){.app[data-state="charging"] .lb-glow,.app[data-state="charging"] .lb-run{animation:none}.cp-layer{animation:none}}`;
  if (!document.getElementById('cp-style')) {
    const style = document.createElement('style');
    style.id = 'cp-style';
    style.textContent = CSS;
    document.head.append(style);
  }

  // A bright point that travels along the light bar while charging.
  const core = document.querySelector('.lightbar .lb-core');
  if (core && !document.querySelector('.lightbar .lb-run')) {
    const run = document.createElementNS('http://www.w3.org/2000/svg', 'polyline');
    run.setAttribute('class', 'lb-run');
    run.setAttribute('pathLength', '100');
    run.setAttribute('points', core.getAttribute('points'));
    core.after(run);
  }

  // Which car is charging, by the name the Settings → Car page uses.
  const head = document.querySelector('#view-charge .hero-head');
  const tag = document.createElement('button');
  tag.type = 'button';
  tag.className = 'cp-car';
  tag.innerHTML = '<svg class="car" viewBox="0 0 24 24" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M5 16h14"/><path d="M3 16v-3l2.5-5h13L21 13v3"/><circle cx="7.5" cy="16.5" r="1.5"/><circle cx="16.5" cy="16.5" r="1.5"/></svg><span class="txt"><span class="dim">Car</span> <span class="name">your car</span></span><svg class="chev" viewBox="0 0 16 16" aria-hidden="true"><path d="M6 3l5 5-5 5" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg>';
  if (head) head.append(tag);
  tag.addEventListener('click', () => {
    document.dispatchEvent(new CustomEvent('sparc-settings-open', {detail: 'car'}));
    document.querySelector('[data-go="status"]')?.click();
  });
  const MODELS = {cybertruck: 'Cybertruck', model_x: 'Model X', model_3: 'Model 3'};
  function carName(s) {
    const c = (s || {}).connections || {}, t = c.tesla || {};
    if (c.activeMode === 'tesla') {
      const car = (Array.isArray(t.vehicles) ? t.vehicles : []).find(v => String(v.id) === String(t.vehicleId));
      return (car && car.displayName) || t.vehicleName || 'your Tesla';
    }
    return 'Virtual ' + (MODELS[(c.virtual || {}).model] || 'car');
  }

  const button = document.createElement('button');
  button.type = 'button';
  button.className = 'btn cta cp-full';
  button.innerHTML = '<span class="shine"></span><svg class="i"><use href="#i-bolt"/></svg><span class="txt">Charge full</span>';
  actions.insertBefore(button, main);
  const layer = document.createElement('div');
  layer.className = 'cp-layer';
  layer.hidden = true;
  document.body.append(layer);

  let state = null;
  const battery = () => {
    const s = state || {}, snap = s.snapshot || {};
    return typeof s.batteryPercent === 'number' ? s.batteryPercent : typeof snap.batteryPercent === 'number' ? snap.batteryPercent : null;
  };
  const full = () => battery() !== null && battery() >= 99.5;
  function label() {
    const keep = full();
    button.classList.toggle('keep', keep);
    button.querySelector('.txt').textContent = keep ? 'Keep charging' : 'Charge full';
  }

  async function send(path, body) {
    const response = await fetch(path, {method: 'POST', headers: {'Content-Type': 'application/json'}, body: JSON.stringify(body), cache: 'no-store'});
    let data = null;
    try { data = await response.json(); } catch {}
    if (!response.ok || !data || data.ok === false) throw new Error(data && data.error ? data.error : 'SPARC could not start charging. Try again.');
    return data;
  }
  function chicago(date) {
    const f = new Intl.DateTimeFormat('en-CA', {timeZone: 'America/Chicago', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', hourCycle: 'h23'});
    const p = Object.fromEntries(f.formatToParts(date).map(x => [x.type, x.value]));
    return {day: Date.UTC(+p.year, +p.month - 1, +p.day) / 864e5, minutes: +p.hour * 60 + +p.minute};
  }
  // Raise this charge's target to 100% with the same controls the app uses, then charge now.
  async function chargeFull() {
    const s = state || {}, today = chicago(new Date()).day;
    if (s.overnight && s.overnight.start && s.overnight.departure) {
      const o = s.overnight, start = chicago(new Date(o.start)), end = chicago(new Date(o.departure));
      await send('/api/overnight', {dayOffset: start.day - today, startMinutes: start.minutes, departureMinutes: end.minutes,
        initialBatteryPercent: Math.min(99, Math.round(o.initialBatteryPercent)), targetPercent: 100, screenSleepMinutes: o.screenSleepMinutes || 5});
    } else {
      const leave = s.trip && s.trip.departure ? new Date(s.trip.departure) : null;
      const when = leave && leave > new Date() ? chicago(leave) : null;
      const weekly = s.weekly || {};
      const minutes = when ? when.minutes : (weekly.departureMinutes ?? 420);
      const dayOffset = when ? when.day - today : (chicago(new Date()).minutes < minutes ? 0 : 1);
      await send('/api/trip', {dayOffset, departureMinutes: minutes, targetPercent: 100});
    }
    return send('/api/command', {command: 'charge_now'});
  }

  const warnIcon = '<svg viewBox="0 0 24 24" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M12 3l10 18H2z"/><path d="M12 10v5M12 18h.01"/></svg>';
  function open() {
    const keep = full();
    layer.innerHTML = `<div class="cp-dialog" role="alertdialog" aria-modal="true" aria-labelledby="cp-title">
      <h2 id="cp-title">${keep ? 'Your battery is already full' : 'Charge to 100%?'}</h2>
      <p>${keep ? 'SPARC can keep the charger on so the car tops up as the battery settles. It adds very little.' : `SPARC starts charging now and stops at 100%${battery() !== null ? `, about ${Math.round(100 - battery())}% more` : ''}. Good before a long trip.`}</p>
      <div class="cp-warn">${warnIcon}<span>${keep ? 'Holding a battery at 100% for hours can wear it faster. Unplug or stop when you leave.' : 'Charging to 100% every day can wear the battery faster. Your daily target stays the same.'}</span></div>
      <p class="cp-err" hidden></p>
      <div class="cp-acts"><button type="button" class="cp-btn" data-no>Cancel</button><button type="button" class="cp-btn ${keep ? 'amber' : 'go'}" data-yes>${keep ? 'Keep charging' : 'Charge to 100%'}</button></div>
    </div>`;
    layer.hidden = false;
    layer.querySelector('[data-no]').focus({preventScroll: true});
  }
  layer.addEventListener('click', async event => {
    if (event.target === layer || event.target.closest('[data-no]')) { layer.hidden = true; return; }
    const yes = event.target.closest('[data-yes]');
    if (!yes || yes.disabled) return;
    yes.disabled = true;
    try {
      if (state?.sleepCalendar?.enabled) throw new Error('Apple Calendar is setting the charging target. Switch Sleep calendar event to Manual in the SPARC app to charge to 100%.');
      state = full() ? await send('/api/command', {command: 'charge_now'}) : await chargeFull();
      layer.hidden = true;
      label();
    } catch (error) {
      const m = layer.querySelector('.cp-err');
      m.textContent = error.message; m.hidden = false; yes.disabled = false;
    }
  });
  button.addEventListener('click', open);
  document.addEventListener('sparc-state', event => {
    state = event.detail; label();
    // connections.js draws the car that charges (the Tesla's own model or the virtual car's).
    const name = carName(state);
    if (tag.querySelector('.name').textContent !== name) { tag.querySelector('.name').textContent = name; tag.setAttribute('aria-label', `Car: ${name}. Change car`); }
  });
})();
