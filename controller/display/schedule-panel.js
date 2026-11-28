'use strict';
// Schedule tab: the weekly routine, and Apple Calendar for bedtime and wake time.
(() => {
  const view = document.getElementById('view-schedule');
  if (!view) return;

  const CSS = `
#view-schedule.sc-on:not([hidden]){display:block;overflow-y:auto;overscroll-behavior:contain;padding:4px 20px 24px;scrollbar-width:thin;scrollbar-color:#303b34 transparent}
#view-schedule.sc-on>:not(.sc-root){display:none!important}
.sc-root{display:grid;grid-template-columns:minmax(0,1.3fr) minmax(0,1fr);gap:14px;align-items:stretch;padding-top:4px}
.sc-card{position:relative;overflow:hidden;display:flex;flex-direction:column;border-radius:24px;background:linear-gradient(165deg,#161616,#070707);border:1px solid var(--line,#262626);padding:22px 24px}
.sc-head{display:flex;align-items:flex-start;justify-content:space-between;gap:14px}
.sc-head h2{margin:0;font-size:24px;font-weight:700;letter-spacing:-.02em;color:#fff}
.sc-head p{margin:4px 0 0;font-size:14px;line-height:1.4;color:var(--muted,#a8a8a8)}
.sc-pill{display:inline-flex;align-items:center;gap:7px;padding:6px 12px;border-radius:999px;font-size:13px;font-weight:650;white-space:nowrap;background:#151515;border:1px solid #2a2a2a;color:var(--muted,#a8a8a8)}
.sc-pill::before{content:"";width:8px;height:8px;border-radius:50%;background:#5a5a5a}
.sc-pill.ok{color:var(--mint,#ddfbea);border-color:rgba(82,227,155,.35);background:rgba(46,139,99,.16)}
.sc-pill.ok::before{background:var(--live,#52e39b)}
.sc-lbl{margin:20px 0 10px;font-size:12px;font-weight:650;letter-spacing:.1em;text-transform:uppercase;color:var(--muted,#a8a8a8)}
.sc-days{display:grid;grid-template-columns:repeat(7,minmax(0,1fr));gap:8px}
.sc-chip{all:unset;box-sizing:border-box;min-height:52px;display:grid;place-items:center;border-radius:16px;border:1px solid #2e2e2e;background:#121212;font-size:16px;font-weight:700;color:var(--muted,#a8a8a8);cursor:pointer}
.sc-chip[aria-pressed="true"]{background:var(--mint,#ddfbea);border-color:var(--mint,#ddfbea);color:#08140e}
.sc-chip:focus-visible{outline:2px solid var(--mint,#ddfbea);outline-offset:2px}
.sc-two{display:grid;grid-template-columns:minmax(0,1fr) minmax(0,1fr);gap:20px}
.sc-time{display:grid;grid-template-columns:52px minmax(0,1fr) 52px;align-items:center;gap:8px;border-radius:18px;background:#101010;border:1px solid #262626;padding:6px}
.sc-time b{text-align:center;font-size:28px;font-weight:750;letter-spacing:-.02em;color:#fff;font-variant-numeric:tabular-nums;white-space:nowrap}
.sc-time b small{margin-left:4px;font-size:15px;font-weight:650;letter-spacing:0;color:var(--muted,#a8a8a8)}
.sc-step{all:unset;box-sizing:border-box;width:52px;height:52px;display:grid;place-items:center;border-radius:14px;background:#1c1c1c;font-size:24px;font-weight:600;color:#fff;cursor:pointer}
.sc-step:active{background:#262626}
.sc-step:focus-visible{outline:2px solid var(--mint,#ddfbea)}
.sc-sub{margin:8px 0 0;font-size:13px;color:var(--dim,#8a8a8a)}
.sc-targets{display:grid;grid-template-columns:repeat(4,minmax(0,1fr));gap:8px}
.sc-targets .sc-chip{min-height:64px;font-size:18px}
.sc-save{display:flex;align-items:center;gap:14px;margin-top:auto;padding-top:22px}
.sc-btn{all:unset;box-sizing:border-box;display:inline-flex;align-items:center;justify-content:center;gap:8px;min-height:52px;padding:0 24px;border-radius:999px;background:#1f1f1f;border:1px solid #303030;font-size:16px;font-weight:700;color:#fff;cursor:pointer;white-space:nowrap}
.sc-btn.primary{background:var(--live,#52e39b);border-color:var(--live,#52e39b);color:#06140d}
.sc-btn:active{filter:brightness(.92)}
.sc-btn:focus-visible{outline:2px solid var(--mint,#ddfbea);outline-offset:2px}
.sc-btn[disabled]{opacity:.4;pointer-events:none}
.sc-msg{margin:0;font-size:14px;line-height:1.4;color:var(--mint,#ddfbea)}
.sc-msg.err{color:#ffb3a8}
.sc-notice{margin:16px 0 0;padding:12px 14px;border-radius:14px;background:rgba(242,180,90,.08);border:1px solid rgba(242,180,90,.3);font-size:14px;line-height:1.45;color:#fbe3bd}
.sc-off{opacity:.45;pointer-events:none}
.sc-night{margin-top:18px;border-radius:18px;background:#0f0f0f;border:1px solid #232323;padding:16px}
.sc-night-h{display:flex;justify-content:space-between;align-items:baseline}
.sc-night-h b{font-size:15px;font-weight:650;color:#fff}
.sc-night-h span{font-size:13px;color:var(--dim,#8a8a8a)}
.sc-ends{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:10px;margin-top:12px}
.sc-ends div span{display:block;font-size:12px;letter-spacing:.06em;text-transform:uppercase;color:var(--dim,#8a8a8a)}
.sc-ends div b{display:block;margin-top:3px;font-size:28px;font-weight:750;letter-spacing:-.02em;color:#fff;font-variant-numeric:tabular-nums}
.sc-ends div:last-child{text-align:right}
.sc-line{position:relative;height:12px;margin-top:14px;border-radius:6px;background:#1b1b1b;overflow:hidden}
.sc-line i{position:absolute;top:0;bottom:0;left:0;border-radius:6px;background:linear-gradient(90deg,var(--green,#2e8b63),var(--live,#52e39b))}
.sc-ready{margin:10px 0 0;font-size:14px;color:var(--muted,#a8a8a8)}
.sc-ready b{color:#fff;font-weight:650}
.sc-note{margin:14px 0 0;font-size:13px;line-height:1.45;color:var(--dim,#8a8a8a)}
.sc-cal-acts{margin-top:auto;padding-top:18px}
.sc-layer{position:fixed;inset:0;z-index:48;display:grid;place-items:center;padding:16px;background:rgba(0,0,0,.76);animation:sc-fade .18s ease-out both}
.sc-layer[hidden]{display:none}
.sc-dialog{width:min(520px,100%);border-radius:24px;background:linear-gradient(165deg,#1a1a1a,#0a0a0a);border:1px solid #2c2c2c;padding:26px;box-shadow:0 24px 60px rgba(0,0,0,.6)}
.sc-dialog h2{margin:0;font-size:22px;font-weight:700;color:#fff}
.sc-steps{margin:16px 0 0;padding:0;list-style:none;display:grid;gap:12px;counter-reset:step}
.sc-steps li{display:grid;grid-template-columns:30px minmax(0,1fr);gap:12px;align-items:start;font-size:16px;line-height:1.4;color:#e6e6e6;counter-increment:step}
.sc-steps li::before{content:counter(step);width:30px;height:30px;border-radius:50%;display:grid;place-items:center;background:rgba(46,139,99,.25);color:var(--mint,#ddfbea);font-size:14px;font-weight:700}
.sc-steps b{color:#fff}
.sc-dialog .sc-note{margin-top:16px}
.sc-dialog .sc-btn{margin-top:20px;width:100%}
@keyframes sc-fade{from{opacity:0}}
@media (max-width:760px){.sc-root,.sc-two{grid-template-columns:minmax(0,1fr)}}
@media (prefers-reduced-motion:reduce){.sc-layer{animation:none}}`;
  if (!document.getElementById('sc-style')) {
    const style = document.createElement('style');
    style.id = 'sc-style';
    style.textContent = CSS;
    document.head.append(style);
  }

  // The old schedule cards stay in the page for the other scripts, just out of sight.
  view.classList.add('sc-on');
  const root = document.createElement('div');
  root.className = 'sc-root';
  view.append(root);
  const layer = document.createElement('div');
  layer.className = 'sc-layer';
  layer.hidden = true;
  document.body.append(layer);

  const DAYS = [[1, 'M', 'Monday'], [2, 'T', 'Tuesday'], [3, 'W', 'Wednesday'], [4, 'T', 'Thursday'], [5, 'F', 'Friday'], [6, 'S', 'Saturday'], [7, 'S', 'Sunday']];
  const TARGETS = [70, 80, 90, 100];
  const WEEKDAYS = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];
  const esc = v => String(v ?? '').replace(/[&<>"']/g, c => ({'&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'})[c]);
  const minutesText = m => { const h = Math.floor(m / 60), mm = m % 60; return `${h % 12 || 12}:${String(mm).padStart(2, '0')} ${h < 12 ? 'AM' : 'PM'}`; };
  function chicago(date) {
    try {
      const f = new Intl.DateTimeFormat('en-CA', {timeZone: 'America/Chicago', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', weekday: 'short', hourCycle: 'h23'});
      const p = Object.fromEntries(f.formatToParts(date).map(x => [x.type, x.value]));
      return {day: `${p.year}-${p.month}-${p.day}`, minutes: +p.hour * 60 + +p.minute};
    } catch { return {day: date.toISOString().slice(0, 10), minutes: date.getHours() * 60 + date.getMinutes()}; }
  }
  const timeOf = iso => minutesText(chicago(new Date(iso)).minutes);
  function nightName(iso) {
    const start = chicago(new Date(iso)).day, today = chicago(new Date()).day;
    if (start === today) return 'Tonight';
    const [y, m, d] = start.split('-').map(Number);
    return WEEKDAYS[new Date(Date.UTC(y, m - 1, d)).getUTCDay()] + ' night';
  }

  let state = null, draft = null, dirty = false, busy = false, message = null;

  async function send(path, body) {
    const response = await fetch(path, {method: 'POST', headers: {'Content-Type': 'application/json'}, body: JSON.stringify(body), cache: 'no-store'});
    let data = null;
    try { data = await response.json(); } catch {}
    if (!response.ok || !data || data.ok === false) throw new Error(data && data.error ? data.error : 'SPARC could not save that. Try again.');
    return data;
  }

  // The night the weekly routine planned: "Sunday night · ready by 6:30 AM".
  function nextNight() {
    const night = state && state.overnight;
    if (!night || !night.weeklyOwned || dirty) return '';
    const ready = new Date(Date.parse(night.departure) - 30 * 60 * 1000);
    return `${nightName(night.start)} · cheapest hours · ready by ${minutesText(chicago(ready).minutes)}`;
  }

  function weekHTML(calendarOn) {
    const w = draft;
    if (!w) return '<section class="sc-card"><div class="sc-head"><div><h2>Weekly routine</h2><p>Loading your routine…</p></div></div></section>';
    const campaignOn = !calendarOn && !!(state && state.campaign && state.campaign.enabled);
    const on = !calendarOn && !campaignOn && w.enabled;
    const next = on ? nextNight() : '';
    return `<section class="sc-card" aria-labelledby="sc-week-h">
      <div class="sc-head"><div><h2 id="sc-week-h">Weekly routine</h2><p>SPARC charges in the cheapest hours and has your car ready on time.</p></div>
        <span class="sc-pill${on ? ' ok' : ''}">${calendarOn || campaignOn ? 'Paused' : w.enabled ? 'On' : 'Off'}</span></div>
      ${calendarOn ? '<p class="sc-notice">Apple Calendar is setting your charging times right now. This routine is used when Calendar is turned off in the SPARC app.</p>' : ''}
      ${campaignOn ? '<p class="sc-notice">A nightly campaign is setting your charging times right now. Saving this routine replaces it.</p>' : ''}
      ${next ? `<p class="sc-sub">Next charge · ${esc(next)}</p>` : ''}
      <div${calendarOn ? ' class="sc-off" aria-disabled="true"' : ''}>
        <p class="sc-lbl">Days</p>
        <div class="sc-days">${DAYS.map(([n, s, name]) => `<button type="button" class="sc-chip" data-day="${n}" aria-pressed="${w.days.includes(n)}" aria-label="${name}">${s}</button>`).join('')}</div>
        <div class="sc-two">
          <div><p class="sc-lbl">Leave at</p>
            <div class="sc-time"><button type="button" class="sc-step" data-step="-15" aria-label="15 minutes earlier">−</button><b>${minutesText(w.departureMinutes).replace(/ (AM|PM)$/, '<small>$1</small>')}</b><button type="button" class="sc-step" data-step="15" aria-label="15 minutes later">+</button></div>
            <p class="sc-sub">Charged by ${minutesText((w.departureMinutes + 1410) % 1440)}</p></div>
          <div><p class="sc-lbl">Charge to</p>
            <div class="sc-targets">${TARGETS.map(t => `<button type="button" class="sc-chip" data-target="${t}" aria-pressed="${w.targetPercent === t}">${t}%</button>`).join('')}</div></div>
        </div>
      </div>
      <div class="sc-save">
        <button type="button" class="sc-btn primary" data-save${calendarOn || busy || !w.days.length ? ' disabled' : ''}>${busy ? 'Saving…' : 'Save routine'}</button>
        ${message ? `<p class="sc-msg${message.error ? ' err' : ''}" role="status">${esc(message.text)}</p>` : !w.days.length ? '<p class="sc-msg err">Pick at least one day.</p>' : ''}
      </div>
    </section>`;
  }

  function calendarHTML(cal) {
    const on = !!cal.enabled, next = on && cal.nextStart && cal.nextWake;
    let night = '';
    if (next) {
      const start = new Date(cal.nextStart), wake = new Date(cal.nextWake), ready = new Date(wake.getTime() - 30 * 60 * 1000);
      const share = Math.max(0, Math.min(1, (ready - start) / (wake - start)));
      night = `<div class="sc-night">
        <div class="sc-night-h"><b>${nightName(cal.nextStart)}</b><span>From your sleep event</span></div>
        <div class="sc-ends"><div><span>Bedtime</span><b>${timeOf(cal.nextStart)}</b></div><div><span>Wake up</span><b>${timeOf(cal.nextWake)}</b></div></div>
        <div class="sc-line" aria-hidden="true"><i style="width:${(share * 100).toFixed(1)}%"></i></div>
        <p class="sc-ready">Charges while you sleep · ready by <b>${minutesText(chicago(ready).minutes)}</b></p>
      </div>`;
    }
    return `<section class="sc-card" aria-labelledby="sc-cal-h">
      <div class="sc-head"><div><h2 id="sc-cal-h">Apple Calendar</h2><p>Let your bedtime and wake-up time set charging.</p></div>
        <span class="sc-pill${on ? ' ok' : ''}">${on ? 'Connected' : 'Not connected'}</span></div>
      ${night}
      ${on ? `<p class="sc-note">${cal.windowCount ? `${cal.windowCount} nights synced${cal.updatedAt ? ' · updated ' + timeOf(cal.updatedAt) : ''}. ` : ''}Move your sleep event in Calendar and SPARC follows it.</p>`
           : '<p class="sc-note">Pick the Calendar event that marks your sleep. When it moves, your charging moves with it.</p>'}
      <div class="sc-cal-acts"><button type="button" class="sc-btn${on ? '' : ' primary'}" data-howto>${on ? 'Manage on iPhone' : 'Connect Apple Calendar'}</button></div>
    </section>`;
  }

  function render() {
    const s = state || {}, cal = s.sleepCalendar || {};
    root.innerHTML = weekHTML(!!cal.enabled) + calendarHTML(cal);
  }
  function howTo() {
    const on = !!((state || {}).sleepCalendar || {}).enabled;
    layer.innerHTML = `<div class="sc-dialog" role="dialog" aria-modal="true" aria-labelledby="sc-how-h">
      <h2 id="sc-how-h">${on ? 'Change it on your iPhone' : 'Connect from your iPhone'}</h2>
      <ol class="sc-steps">
        <li><span>Open the <b>SPARC</b> app on your iPhone.</span></li>
        <li><span>Go to <b>Settings</b>, then <b>Sleep calendar event</b>.</span></li>
        <li><span>${on ? 'Choose a different event, or switch back to <b>Manual</b> to use the weekly routine.' : 'Choose the Calendar event that marks your sleep.'}</span></li>
      </ol>
      <p class="sc-note">SPARC starts at bedtime and finishes 30 minutes before you wake. Only the times reach SPARC; event names stay on your phone.</p>
      <button type="button" class="sc-btn" data-done>Done</button>
    </div>`;
    layer.hidden = false;
    layer.querySelector('[data-done]').focus({preventScroll: true});
  }
  layer.addEventListener('click', event => { if (event.target === layer || event.target.closest('[data-done]')) { layer.hidden = true; layer.replaceChildren(); } });

  async function save() {
    if (busy || !draft || !draft.days.length) return;
    busy = true; message = null; render();
    try {
      // Always the cheapest hours, the same routine the iPhone saves.
      state = await send('/api/weekly', {...draft, enabled: true, mode: 'smart'});
      draft = {...state.weekly}; dirty = false;
      message = {text: `Saved · ${draft.days.length === 7 ? 'every day' : draft.days.length + (draft.days.length === 1 ? ' day' : ' days')} · leave ${minutesText(draft.departureMinutes)} · ${draft.targetPercent}%`, at: Date.now()};
    } catch (error) { message = {text: error.message, error: true}; }
    finally { busy = false; render(); root.querySelector('[data-save]')?.focus({preventScroll: true}); }
  }
  function edit(change, focus) {
    if (!draft) return;
    change(); dirty = true; message = null; render();
    root.querySelector(focus)?.focus({preventScroll: true});
  }
  root.addEventListener('click', event => {
    const t = event.target.closest('[data-day],[data-step],[data-target],[data-save],[data-howto]');
    if (!t) return;
    if (t.dataset.day) { const n = +t.dataset.day; edit(() => { draft.days = draft.days.includes(n) ? draft.days.filter(x => x !== n) : [...draft.days, n].sort(); }, `[data-day="${n}"]`); }
    else if (t.dataset.step) edit(() => { draft.departureMinutes = (draft.departureMinutes + Number(t.dataset.step) + 1440) % 1440; }, `[data-step="${t.dataset.step}"]`);
    else if (t.dataset.target) edit(() => { draft.targetPercent = +t.dataset.target; }, `[data-target="${t.dataset.target}"]`);
    else if (t.hasAttribute('data-save')) save();
    else howTo();
  });

  let shown = '';
  document.addEventListener('sparc-state', event => {
    state = event.detail;
    if (state.weekly && (!dirty || !draft)) draft = {...state.weekly, days: [...(state.weekly.days || [])]};
    if (view.hidden) return;
    if (message && message.at && Date.now() - message.at > 10000) message = null;
    const key = JSON.stringify([draft, state.sleepCalendar, state.overnight, state.campaign && state.campaign.enabled, message, busy, new Date().getMinutes()]);
    if (key !== shown) { shown = key; render(); }
  });
  new MutationObserver(() => { if (!view.hidden) { shown = ''; render(); } }).observe(view, {attributes: true, attributeFilter: ['hidden']});
  render();
})();
