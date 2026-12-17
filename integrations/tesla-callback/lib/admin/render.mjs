// SPARC Admin pages. Server-rendered; /sparc-admin.js only adds search, filters, "x min ago" and a quiet refresh.
import { nights as nightList, totals } from './nights.mjs';
import { batteryChart, priceChart, savingsChart } from './charts.mjs';
const ZONE = 'America/Chicago';
export const ONLINE_MS = 25 * 60_000; // Remote relay check-ins are separate from departure reports.

export const esc = value => String(value ?? '').replace(/[&<>"']/g, c => ({
  '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;',
})[c]);
const clock = new Intl.DateTimeFormat('en-US', { timeZone: ZONE, hour: 'numeric', minute: '2-digit' });
const clockSec = new Intl.DateTimeFormat('en-US', { timeZone: ZONE, hour: 'numeric', minute: '2-digit', second: '2-digit' });
const dayName = new Intl.DateTimeFormat('en-US', { timeZone: ZONE, weekday: 'short', month: 'short', day: 'numeric' });
const dayKey = new Intl.DateTimeFormat('en-CA', { timeZone: ZONE, year: 'numeric', month: '2-digit', day: '2-digit' });
const when = new Intl.DateTimeFormat('en-US', { timeZone: ZONE, month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit', timeZoneName: 'short' });
const ms = at => (at ? Date.parse(at) : NaN);
const t = (at, seconds = false) => Number.isFinite(ms(at)) ? (seconds ? clockSec : clock).format(ms(at)) : '—';
const fmt = (value, digits = 1) => value == null ? '—' : new Intl.NumberFormat('en-US', { maximumFractionDigits: digits }).format(value);
const money = value => value == null ? '—' : new Intl.NumberFormat('en-US', { style: 'currency', currency: 'USD' }).format(value);

export function ago(at, now) {
  const diff = now - ms(at);
  if (!Number.isFinite(diff)) return 'never';
  if (diff < 60_000) return 'just now';
  if (diff < 3_600_000) return Math.floor(diff / 60_000) + ' min ago';
  if (diff < 86_400_000) return Math.floor(diff / 3_600_000) + ' h ago';
  return Math.floor(diff / 86_400_000) + ' d ago';
}
export const agoTag = (at, now) => `<time datetime="${esc(at)}" data-ago="${esc(at)}" title="${esc(Number.isFinite(ms(at)) ? when.format(ms(at)) : '')}">${esc(ago(at, now))}</time>`;
function duration(seconds) {
  if (seconds == null) return '—';
  const d = Math.floor(seconds / 86_400), h = Math.floor(seconds % 86_400 / 3_600), m = Math.floor(seconds % 3_600 / 60);
  return d ? `${d} d ${h} h` : h ? `${h} h ${m} min` : `${m} min`;
}

// Icons ----------------------------------------------------------------------------------------------
const P = {
  bolt: '<path d="M13 2 4.5 13.5H11L10 22l8.5-11.5H12z"/>',
  car: '<path d="M3.5 16.5v-3l2-5.2A2 2 0 0 1 7.4 7h9.2a2 2 0 0 1 1.9 1.3l2 5.2v3zM3.5 13.5h17M6 16.5V19M18 16.5V19"/><circle cx="7.5" cy="15" r=".6"/><circle cx="16.5" cy="15" r=".6"/>',
  wifi: '<path d="M2.5 9a14 14 0 0 1 19 0M5.5 12.3a9.5 9.5 0 0 1 13 0M8.6 15.5a5 5 0 0 1 6.8 0"/><circle cx="12" cy="19" r=".9"/>',
  plug: '<path d="M9 3v5M15 3v5M6.5 8h11v3a5.5 5.5 0 0 1-11 0zM12 16.5V21"/>',
  unplug: '<path d="M9 3v5M15 3v5M6.5 8h11v3a5.5 5.5 0 0 1-11 0zM12 16.5V21M3 3l18 18"/>',
  moon: '<path d="M20 14.5A8 8 0 1 1 9.5 4a6.5 6.5 0 0 0 10.5 10.5z"/>',
  box: '<rect x="3.5" y="5" width="17" height="14" rx="3"/><path d="M7.5 9.5h4M7.5 13h2"/><circle cx="16" cy="12" r="1.2"/>',
  alert: '<path d="M12 3.5 2.5 20h19zM12 10v4.5"/><circle cx="12" cy="17.2" r=".6"/>',
  check: '<path d="m5 12.5 4.5 4.5L19 7.5"/>',
  x: '<path d="M6 6l12 12M18 6 6 18"/>',
  pause: '<path d="M8.5 5.5v13M15.5 5.5v13"/>',
  sun: '<circle cx="12" cy="12" r="4"/><path d="M12 2.5v2M12 19.5v2M2.5 12h2M19.5 12h2M5.3 5.3l1.4 1.4M17.3 17.3l1.4 1.4M5.3 18.7l1.4-1.4M17.3 6.7l1.4-1.4"/>',
  clock: '<circle cx="12" cy="12" r="8.5"/><path d="M12 7.5V12l3 2"/>',
  chat: '<path d="M4 5.5h16v10H9.5L5.5 19v-3.5H4z"/>',
  gauge: '<path d="M4.5 16a8 8 0 1 1 15 0M12 16l3.5-5"/>',
  pin: '<path d="M12 21s-6.5-6-6.5-11a6.5 6.5 0 0 1 13 0c0 5-6.5 11-6.5 11z"/><circle cx="12" cy="10" r="2.2"/>',
  terminal: '<rect x="3" y="4.5" width="18" height="15" rx="2.5"/><path d="m7 9.5 3 2.5-3 2.5M12.5 15H17"/>',
  dot: '<circle cx="12" cy="12" r="3"/>',
  key: '<circle cx="8" cy="15" r="3.5"/><path d="m10.5 12.5 8-8M16 7l2.5 2.5"/>',
  more: '<circle cx="5.5" cy="12" r="1.2"/><circle cx="12" cy="12" r="1.2"/><circle cx="18.5" cy="12" r="1.2"/>',
  download: '<path d="M12 4v11M7.5 10.5 12 15l4.5-4.5M5 19.5h14"/>',
  search: '<circle cx="10.5" cy="10.5" r="6"/><path d="m15 15 5 5"/>',
  person: '<circle cx="12" cy="8" r="3.8"/><path d="M4.5 20a7.5 7.5 0 0 1 15 0"/>',
  people: '<circle cx="9" cy="8.5" r="3.3"/><path d="M2.8 19.5a6.2 6.2 0 0 1 12.4 0M15.5 5.6a3.2 3.2 0 0 1 0 6.1M17.5 14.2a6 6 0 0 1 3.7 5.3"/>',
  bell: '<path d="M6 16.5V11a6 6 0 0 1 12 0v5.5l1.5 2h-15zM10 20.5a2.2 2.2 0 0 0 4 0"/>',
  phone: '<rect x="7" y="2.5" width="10" height="19" rx="2.5"/><path d="M10.5 5.5h3"/>',
};
export const icon = (name, cls = '') => `<svg class="i ${cls}" viewBox="0 0 24 24" aria-hidden="true">${P[name] ?? P.dot}</svg>`;

// What the Pi's routine log means ----------------------------------------------------------------------
const EVENTS = {
  charge_start: ['Started charging', 'bolt', 'good'],
  charge_stop: ['Stopped charging', 'pause', 'info'],
  set_charge_limit: ['Set the charge limit', 'gauge', 'info'],
  wake: ['Woke the car', 'sun', 'info'],
  wake_up: ['Woke the car', 'sun', 'info'],
  plugged_in: ['Plugged in', 'plug', 'info'],
  unplugged: ['Unplugged', 'unplug', 'muted'],
  plug_in_time: ['Plug-in time noted', 'clock', 'info'],
  unusual_time: ['Unusual plug-in time', 'clock', 'warn'],
  asked: ['Asked the owner', 'chat', 'info'],
  answered: ['Owner answered', 'chat', 'good'],
  no_answer: ['No answer', 'chat', 'warn'],
  kept_charging: ['Kept charging', 'bolt', 'info'],
  car_limit: ['Stopped at the car’s limit', 'gauge', 'warn'],
  away: ['Away from home', 'pin', 'warn'],
};
const humanize = name => name.replace(/[_.-]+/g, ' ').replace(/^./, c => c.toUpperCase());
export function eventLook(event) {
  if (EVENTS[event]) return EVENTS[event];
  if (/_failed$|error|fail/.test(event)) return [humanize(event.replace(/_failed$/, '')) + ' failed', 'alert', 'bad'];
  return [humanize(event), 'dot', 'info'];
}
const LEVELS = ['Emerg', 'Alert', 'Crit', 'Error', 'Warn', 'Notice', 'Info', 'Debug'];
const levelTone = p => (p <= 3 ? 'bad' : p === 4 ? 'warn' : p === 7 ? 'muted' : 'info');

// Page shell ---------------------------------------------------------------------------------------------
export function page(title, body, { bodyClass = '' } = {}) {
  return `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<meta name="robots" content="noindex,nofollow"><meta name="color-scheme" content="light dark">
<title>${esc(title)}</title><link rel="stylesheet" href="/sparc-admin.css"><script src="/sparc-admin.js" defer></script></head>
<body class="${bodyClass}">${body}</body></html>`;
}
const logo = `<span class="logo">${icon('bolt')}</span>`;

export function renderLogin({ error = false, unconfigured = false } = {}) {
  return page('Sign in · SPARC Admin', `<main class="login">
  <form class="login-card" method="post" action="/sparc/admin/login">
    ${logo}
    <h1>SPARC Admin</h1>
    ${unconfigured ? '<p class="note bad">Set SPARC_ADMIN_PASSWORD in Vercel first.</p>' : ''}
    <label class="field"><span>Username</span><input name="user" autocomplete="username" autocapitalize="none" spellcheck="false" required value="sparc"></label>
    <label class="field"><span>Password</span><input name="password" type="password" autocomplete="current-password" required autofocus></label>
    ${error ? `<p class="note bad" role="alert">${icon('alert')} Wrong username or password</p>` : ''}
    <button class="btn primary wide" type="submit">Sign in</button>
  </form>
</main>`, { bodyClass: 'center' });
}

// Dashboard ----------------------------------------------------------------------------------------------
const TESLA = {
  connected: 'Connected', authorization_required: 'Sign-in needed', not_configured: 'Not set up',
  vehicle_not_selected: 'No car chosen',
};
const CAR_STATE = {
  charging: 'Charging', complete: 'Charge complete', stopped: 'Stopped', disconnected: 'Not plugged in',
  waiting: 'Waiting', paused: 'Paused', unplugged: 'Not plugged in', offline: 'Not reachable',
};

function tile(name, title, value, sub, tone = '') {
  // Words get a smaller size than numbers, so long names and times fit on one line.
  const words = /[A-Za-z]{3}/.test(value.replace(/<[^>]*>/g, '').replace(/\b[AP]M\b/g, ''));
  const long = value.replace(/<[^>]*>/g, '').length > 9;
  return `<article class="tile ${tone}"><header>${icon(name)}<span>${esc(title)}</span></header>
    <div class="value${words || long ? ' compact' : ''}">${value}</div><div class="sub">${sub}</div></article>`;
}
const mark = (ok, label) => `<span class="mark ${ok === true ? 'good' : ok === false ? 'bad' : 'muted'}">${icon(ok === true ? 'check' : ok === false ? 'x' : 'dot')}${esc(label)}</span>`;

function tiles(doc, now) {
  const s = doc.status ?? {};
  const car = s.car, tesla = s.tesla, wifi = s.wifi, plug = s.plug, plan = s.plan, box = doc.box ?? {};
  const out = [];
  if (car && car.batteryPercent != null) {
    const charging = car.state === 'charging';
    const state = (car.asleep && !charging ? 'Asleep' : CAR_STATE[car.state] ?? humanize(car.state ?? 'unknown'))
      + (charging && car.powerKW ? ' · ' + fmt(car.powerKW) + ' kW' : '')
      + (!charging && car.pluggedIn ? ' · plugged in' : '');
    const target = car.targetPercent != null ? `<i class="target" data-at="${car.targetPercent}"></i>` : '';
    out.push(tile('car', tesla?.vehicleName || (car.virtual ? 'Virtual car' : 'Car'),
      `${fmt(car.batteryPercent, 0)}<small>%</small>`,
      `<span class="meter${charging ? ' live' : ''}"><b data-w="${car.batteryPercent}"></b>${target}</span>${esc(state)}`,
      charging ? 'good' : ''));
  } else {
    out.push(tile('car', 'Car', '—', 'No reading yet', 'muted'));
  }
  if (tesla) {
    const label = TESLA[tesla.status] ?? (tesla.configured === false ? 'Not set up' : humanize(tesla.status ?? 'unknown'));
    const tone = tesla.status === 'connected' && tesla.commandsReady !== false ? 'good' : tesla.configured ? 'warn' : 'muted';
    out.push(tile('key', 'Tesla', esc(label), `<span class="marks">${mark(tesla.authorized, 'Signed in')}${mark(tesla.keyPaired, 'Key')}${mark(tesla.commandsReady, 'Commands')}</span>${tesla.error ? `<span class="err">${esc(tesla.error)}</span>` : ''}`, tone));
  }
  out.push(plan?.start && plan?.end
    ? tile('moon', 'Plan', `${esc(t(plan.start))}<small> – </small>${esc(t(plan.end))}`, esc(dayName.format(ms(plan.start))), '')
    : tile('moon', 'Plan', '—', 'No plan tonight', 'muted'));
  out.push(wifi
    ? tile('wifi', 'Wi-Fi', wifi.connected ? 'Connected' : 'Offline', 'At report time', wifi.connected ? '' : 'warn')
    : tile('wifi', 'Network', 'Ethernet', 'Wi-Fi not managed', 'muted'));
  if (plug && plug.status && plug.status !== 'not_configured') {
    const ok = plug.status === 'connected';
    out.push(tile('plug', 'Smart plug', ok ? (plug.powerW == null ? 'On' : plug.powerW >= 1000 ? fmt(plug.powerW / 1000, 2) + '<small> kW</small>' : fmt(plug.powerW, 0) + '<small> W</small>') : humanize(plug.status),
      ok ? (plug.on === false ? 'Switched off' : 'Connected') : esc(plug.error || 'Not reachable'), ok ? '' : 'warn'));
  } else {
    out.push(tile('plug', 'Smart plug', '—', 'None', 'muted'));
  }
  out.push(tile('box', 'Box', esc(duration(box.uptimeS)), [box.tempC != null ? fmt(box.tempC, 0) + ' °C' : null, box.version ? 'v ' + box.version : null].filter(Boolean).map(esc).join(' · ') || 'Up time', ''));
  return `<section class="tiles">${out.join('')}</section>`;
}

function grouped(entries, now, row) {
  const today = dayKey.format(now), yesterday = dayKey.format(now - 86_400_000);
  let last = null;
  const out = [];
  for (const e of entries) {
    const key = dayKey.format(ms(e.at));
    if (key !== last) {
      last = key;
      out.push(`<li class="day">${key === today ? 'Today' : key === yesterday ? 'Yesterday' : esc(dayName.format(ms(e.at)))}</li>`);
    }
    out.push(row(e));
  }
  return out.join('');
}

function activity(doc, now) {
  return grouped(doc.log ?? [], now, e => {
    const [title, name, tone] = eventLook(e.event);
    const search = [title, e.event, e.detail].join(' ').toLowerCase();
    return `<li class="row tone-${tone}" data-search="${esc(search)}"><time datetime="${esc(e.at)}" title="${esc(when.format(ms(e.at)))}">${esc(t(e.at))}</time>
      <span class="ic">${icon(name)}</span><div class="body"><b>${esc(title)}</b>${e.detail ? `<span>${esc(e.detail)}</span>` : ''}</div></li>`;
  });
}
function system(doc, now) {
  return grouped(doc.journal ?? [], now, e => {
    const tone = levelTone(e.priority);
    const unit = (e.unit ?? '').replace(/\.service$/, '');
    return `<li class="row mono tone-${tone}" data-search="${esc((unit + ' ' + e.message).toLowerCase())}"><time datetime="${esc(e.at)}">${esc(t(e.at, true))}</time>
      <span class="lvl">${esc(LEVELS[e.priority] ?? 'Info')}</span><div class="body"><code>${esc(e.message)}</code>${unit ? `<span class="unit">${esc(unit)}</span>` : ''}</div></li>`;
  });
}

function pendingBanner(pending, now) {
  return pending.map(p => `<section class="banner">
    <span class="ic">${icon('box')}</span>
    <div class="body"><b>New box wants to report: ${esc(p.name || 'SPARC')}</b>
      <span>${esc(p.host || 'unknown host')} · first seen ${agoTag(p.firstSeenAt, now)} · key ${esc(p.keyHash.slice(0, 8))}</span></div>
    <form method="post" action="/sparc/admin/boxes"><input type="hidden" name="key" value="${esc(p.keyHash)}">
      <button class="btn primary" name="action" value="approve">Add</button>
      <button class="btn" name="action" value="ignore">Ignore</button></form>
  </section>`).join('');
}

export function topBar(boxes, current, here = 'box') {
  const nav = boxes.length > 1 ? `<nav class="boxes">${boxes.map(b => `<a href="/sparc/admin?box=${esc(b.id)}"${here === 'box' && b.id === current?.id ? ' aria-current="page"' : ''}>${esc(b.name)}</a>`).join('')}</nav>` : '';
  return `<header class="top"><a class="brand" href="/sparc/admin">${logo}<span>SPARC <b>Admin</b></span></a>${nav}
    <a class="toplink" href="/sparc/admin/updates"${here === 'updates' ? ' aria-current="page"' : ''}>${icon('download')}<span>Software Updates</span></a>
    <a class="toplink" href="/sparc/admin/users"${here === 'users' ? ' aria-current="page"' : ''}>${icon('people')}<span>Users</span></a>
    <form method="post" action="/sparc/admin/logout"><button class="btn ghost small" type="submit">Sign out</button></form></header>`;
}

function flashNote(flash) {
  if (!flash) return '';
  if (flash.error) return `<p class="flash bad" role="alert">${icon('alert')} Couldn’t send</p>`;
  if (flash.saved) return `<p class="flash good" role="status">${icon('check')} Saved</p>`;
  return `<p class="flash good" role="status">${icon('check')} Sent${flash.pushed ? ' · pushed to ' + esc(plural(flash.pushed, 'iPhone', 'iPhones')) : ''}</p>`;
}

const carParam = doc => doc?.carId ? '&amp;car=' + encodeURIComponent(doc.carId) : '';
function carPicker(box, doc, cars) {
  return '<nav class="boxes" aria-label="Car history">' + Object.entries(cars).map(([id, row]) => {
    const label = id === 'legacy' ? 'Unassigned history' : (row.status?.tesla?.vehicleName || 'Tesla') + ' · ' + id.slice(-6);
    return '<a href="/sparc/admin?box=' + esc(box.id) + '&amp;car=' + encodeURIComponent(id) + '"' +
      ((doc.carId ?? 'legacy') === id ? ' aria-current="page"' : '') + '>' + esc(label) + '</a>';
  }).join('') + '</nav>';
}

export function renderDashboard({ boxes, pending, current, doc, cars = {}, tab, now, owners = null, push = false, flash = null }) {
  const top = topBar(boxes, current);
  const people = { owners, push };
  let main;
  if (!current) {
    main = `<section class="hero-empty">${icon('box')}<h1>No boxes yet</h1><p>A box shows up here after its first report.</p></section>`;
  } else if (!doc) {
    main = heroFor(current, null, now, people) + `<section class="card"><p class="empty">No report yet</p></section>`;
  } else {
    const logs = { activity: doc.log ?? [], system: doc.journal ?? [] };
    const problems = list => list.filter(e => (e.priority != null ? e.priority <= 4 : /fail|error|away|no_answer|unusual|car_limit/.test(e.event))).length;
    const seg = (id, label) => `<a href="/sparc/admin?box=${esc(current.id)}${carParam(doc)}&amp;tab=${id}"${tab === id ? ' aria-current="page"' : ''}>${esc(label)} <span class="count">${logs[id].length}</span>${problems(logs[id]) ? `<span class="count bad">${problems(logs[id])}</span>` : ''}</a>`;
    main = `${heroFor(current, doc, now, people)}
    <div id="live-cars" data-live>${carPicker(current, doc, cars)}</div>
    <div id="live-tiles" data-live>${tiles(doc, now)}</div>
    <div id="live-sessions" data-live>${nightsCard(doc, current.id)}</div>
    <section class="card log">
      <div class="log-head">
        <div class="seg" role="tablist">${seg('activity', 'Activity')}${seg('system', 'System log')}</div>
        <label class="search">${icon('search')}<input id="q" type="search" placeholder="Search" autocomplete="off"></label>
        <label class="chip"><input id="problems" type="checkbox"> Problems</label>
      </div>
      <ol id="log" class="timeline" data-live>${tab === 'system' ? system(doc, now) : activity(doc, now)}</ol>
      <p id="log-empty" class="empty"${logs[tab].length ? ' hidden' : ''}>${tab === 'system' ? 'No system log yet' : 'No activity yet'}</p>
    </section>`;
  }
  return page((current ? current.name + ' · ' : '') + 'SPARC Admin', `${top}<main class="dash">${flashNote(flash)}${pendingBanner(pending, now)}${main}
  <footer>Times in Chicago time · <span class="live-dot"></span> updates every minute</footer></main><div id="tip" class="tip" hidden></div>`);
}

// The newest thing worth telling the owner about: Tesla's current error, else the latest failure in the log.
function newestProblem(doc) {
  const error = doc?.status?.tesla?.error;
  if (error) return 'Tesla: ' + error;
  const e = (doc?.log ?? []).find(entry => /fail|error/.test(entry.event));
  if (!e) return '';
  const [title] = eventLook(e.event);
  return e.detail ? `${title}: ${e.detail}` : title;
}
const cut = (value, max) => Array.from(String(value ?? '')).slice(0, max).join('');

// Verified owners (the box linked to their account), then accounts whose iPhone only claims the box.
function ownerChips(owners) {
  if (!owners) return '';
  const { verified, claimed } = owners;
  if (!verified.length && !claimed.length) return `<p class="owners"><span class="owner none">${icon('person')}No account</span></p>`;
  const chip = (o, sub, cls = '') => `<a class="owner${cls}" href="/sparc/admin/users#u-${esc(o.id)}">${icon('person')}<b>${esc(o.name || 'No name')}</b><span>${esc(sub)}</span></a>`;
  return `<p class="owners">${verified.map(o => chip(o, deviceCounts(o))).join('')}${claimed.map(o => chip(o, 'Paired iPhone · not verified', ' unverified')).join('')}</p>`;
}

function heroFor(box, doc, now, { owners = null, push = false } = {}) {
  const seen = doc?.receivedAt;

  const facts = [doc?.box?.host, doc?.box?.mode && humanize(doc.box.mode)].filter(Boolean).map(esc);
  const notifyMenu = owners && (owners.verified.length || owners.claimed.length) ? `<details class="menu"><summary class="btn small">${icon('bell')} Notify owner</summary>
        <div class="menu-body wide">${composeForm({ users: owners.verified, unverified: owners.claimed, box: box.id, back: '/sparc/admin?box=' + box.id, push,
          title: 'SPARC needs a look', body: cut(newestProblem(doc), 400), level: 'warning' })}</div></details>` : '';
  return `<section class="hero" id="live-hero" data-live>
    <div><h1>${esc(box.name)}</h1>
      <p class="status ${seen ? 'good' : ''}"><span class="dot"></span>${doc?.deadline ? 'Departure ' + t(doc.deadline) : seen ? 'Report received' : 'Waiting for first report'}${seen ? ` · last report ${agoTag(seen, now)}` : ''}${facts.length ? ' · ' + facts.join(' · ') : ''}</p>
      ${ownerChips(owners)}</div>
    <div class="actions">
      ${notifyMenu}
      ${doc ? `<a class="btn small" href="/sparc/admin/box.json?box=${esc(box.id)}${carParam(doc)}" download>${icon('download')} JSON</a>` : ''}
      <details class="menu"><summary class="btn small" aria-label="More">${icon('more')}</summary>
        <div class="menu-body">
          <form method="post" action="/sparc/admin/boxes" class="rename"><input type="hidden" name="id" value="${esc(box.id)}">
            <input name="name" value="${esc(box.name)}" maxlength="60" aria-label="Box name" required>
            <button class="btn small" name="action" value="rename">Rename</button></form>
          <form method="post" action="/sparc/admin/boxes"><input type="hidden" name="id" value="${esc(box.id)}">
            <button class="btn small danger" name="action" value="remove" data-confirm="Remove ${esc(box.name)} and its logs?">Remove box</button></form>
          <p class="fine">ID ${esc(box.id)}</p>
        </div></details>
    </div></section>`;
}

// Nights ----------------------------------------------------------------------------------------------
const nightName = night => dayName.format(Date.parse(night + 'T18:00:00Z'));
const nightHref = (boxId, night, doc) => `/sparc/admin?box=${encodeURIComponent(boxId)}${doc.carId ? '&car=' + encodeURIComponent(doc.carId) : ''}&night=${night}`;
const savedText = n => n.saved === null ? '—' : (n.saved < 0 ? '−' : '') + money(Math.abs(n.saved));
const span = (a, b) => `${t(new Date(a).toISOString())} – ${t(new Date(b).toISOString())}`;
function lasted(a, b) {
  const minutes = Math.round((b - a) / 60_000);
  return minutes < 60 ? `${minutes} min` : `${Math.floor(minutes / 60)} h${minutes % 60 ? ' ' + (minutes % 60) + ' min' : ''}`;
}

function nightsCard(doc, boxId) {
  const list = nightList(doc);
  if (!list.length) return `<section class="card"><h2>${icon('moon')} Nights</h2><p class="empty">No charging yet</p></section>`;
  const recent = list.slice(0, 30);
  const sum = totals(recent);
  const head = sum.saved !== null
    ? `<div class="kpis"><div><span>Saved</span><b class="${sum.saved >= 0 ? 'pos' : 'neg'}">${esc((sum.saved < 0 ? '−' : '') + money(Math.abs(sum.saved)))}</b><small>${sum.savedNights} night${sum.savedNights === 1 ? '' : 's'}</small></div>
       <div><span>Paid</span><b>${money(sum.cost)}</b><small>supply only</small></div>
       <div><span>Charged</span><b>${sum.energy === null ? '—' : fmt(sum.energy, 0) + ' kWh'}</b><small>${sum.nights} night${sum.nights === 1 ? '' : 's'}</small></div></div>`
    : '';
  return `<section class="card nights"><h2>${icon('moon')} Nights <span class="count">${list.length}</span></h2>
    ${head}
    <div class="chart-wrap">${savingsChart(list, night => nightHref(boxId, night, doc))}</div>
    <div class="nlist"><div class="nrow head"><span>Night</span><span>Charged</span><span>Energy</span><span>Paid</span><span>Saved</span><span></span></div>
    ${recent.map(n => `<a class="nrow" href="${esc(nightHref(boxId, n.night, doc))}">
      <span class="d">${esc(nightName(n.night))}</span>
      <span>${esc(span(n.chargedFrom, n.chargedTo))}</span>
      <span>${n.energy === null ? '—' : fmt(n.energy) + ' kWh'}</span>
      <span>${money(n.cost)}${n.cost !== null && !n.final ? '<small> est.</small>' : ''}</span>
      <span class="${n.saved === null ? 'muted' : n.saved >= 0 ? 'pos' : 'neg'}">${esc(savedText(n))}${n.percent !== null ? `<small> ${Math.round(n.percent * 100)}%</small>` : ''}</span>
      <span class="chev">›</span></a>`).join('')}</div></section>`;
}

export function renderNight({ boxes, current, doc, night, now }) {
  const list = nightList(doc);
  const index = list.findIndex(n => n.night === night);
  const n = list[index];
  const back = `<a class="back" href="/sparc/admin?box=${esc(current.id)}${carParam(doc)}">‹ ${esc(current.name)}</a>`;
  if (!n) {
    return page('Night · SPARC Admin', `${topBar(boxes, current)}<main class="dash">${back}
      <section class="hero-empty">${icon('moon')}<h1>No charging that night</h1></section></main>`);
  }
  const newer = list[index - 1], older = list[index + 1];
  const stepper = `<div class="stepper">
    ${older ? `<a class="btn small" href="${esc(nightHref(current.id, older.night, doc))}">‹ ${esc(shortName(older.night))}</a>` : '<span class="btn small off">‹</span>'}
    ${newer ? `<a class="btn small" href="${esc(nightHref(current.id, newer.night, doc))}">${esc(shortName(newer.night))} ›</a>` : '<span class="btn small off">›</span>'}</div>`;
  const vehicle = n.sessions.find(s => s.vehicleName)?.vehicleName;
  const tilesHtml = [
    tile('bolt', 'Saved', n.saved === null ? '—' : esc(savedText(n)),
      n.saved === null ? (n.plugIn === null ? 'Plug-in time unknown' : 'Prices not in yet')
        : `${n.percent !== null ? Math.round(n.percent * 100) + '% less than' : 'vs'} charging at plug-in`, n.saved === null ? 'muted' : n.saved >= 0 ? 'good' : 'warn'),
    tile('gauge', 'Paid', money(n.cost), n.avgCents !== null ? `${fmt(n.avgCents)}¢/kWh average${n.final ? '' : ' · est.'}` : 'Prices not in yet', n.cost === null ? 'muted' : ''),
    tile('plug', 'Energy', n.energy === null ? '—' : `${fmt(n.energy)}<small> kWh</small>`, `${esc(lasted(n.chargedFrom, n.chargedTo))} · ${esc(span(n.chargedFrom, n.chargedTo))}`),
    tile('car', vehicle || 'Battery', `${fmt(n.battery.from, 0)}<small>%</small> → ${fmt(n.battery.to, 0)}<small>%</small>`, n.battery.target != null ? `Target ${fmt(n.battery.target, 0)}%` : '—'),
  ].join('');
  const compare = n.baseline !== null && n.cost !== null ? (() => {
    const max = Math.max(n.baseline, n.cost, 0.01);
    return `<section class="card"><h2>${icon('gauge')} Cost</h2><div class="compare">
      <div class="crow"><span>At plug-in</span><span class="cbar"><b class="idle" data-w="${Math.max(0, n.baseline / max * 100)}"></b></span><span class="cval">${money(n.baseline)}<small> ${fmt(n.baselineCents)}¢/kWh</small></span></div>
      <div class="crow"><span>SPARC</span><span class="cbar"><b data-w="${Math.max(0, n.cost / max * 100)}"></b></span><span class="cval">${money(n.cost)}<small> ${fmt(n.avgCents)}¢/kWh</small></span></div>
    </div><p class="fine">Supply cost of the same ${fmt(n.energy)} kWh, ComEd hourly prices. “At plug-in” charges it right away at ${fmt(n.kw)} kW.</p></section>`;
  })() : '';
  const events = (doc.log ?? []).filter(e => { const at = Date.parse(e.at); return at >= n.window.from && at <= n.window.to; });
  const hourRows = [];
  for (let h = n.window.from; h < n.window.to; h += 3_600_000) {
    const price = n.prices.get(h), kwh = n.hours.get(h);
    if (price === undefined && !kwh) continue;
    hourRows.push(`<tr class="${kwh > 0.05 ? 'on' : ''}"><td>${esc(t(new Date(h).toISOString()))}</td><td>${price === undefined ? '—' : fmt(price, 1) + '¢'}</td><td>${kwh ? fmt(kwh, 2) + ' kWh' : ''}</td><td>${kwh && price !== undefined ? money(kwh * price / 100) : ''}</td></tr>`);
  }
  return page(`${nightName(n.night)} · ${current.name} · SPARC Admin`, `${topBar(boxes, current)}<main class="dash">
    <div class="night-head">${back}${stepper}</div>
    <section class="hero"><div><h1>${esc(nightName(n.night))}</h1><p class="status">${esc(current.name)}${n.plugIn !== null ? ' · plugged in ' + esc(t(new Date(n.plugIn).toISOString())) : ''}${n.ready !== null ? ' · ready by ' + esc(t(new Date(n.ready).toISOString())) : ''}</p></div></section>
    <section class="tiles four">${tilesHtml}</section>
    <section class="card"><div class="chart-head"><h2>${icon('bolt')} When it charged</h2>
      <div class="legend"><span><i class="sw charged"></i>Charging</span><span><i class="sw idle"></i>Not charging</span><span><i class="sw ref"></i>Plug-in / ready by</span></div></div>
      <div class="chart-wrap">${priceChart(n)}</div><p class="fine">ComEd hourly supply price (¢/kWh), Chicago time.</p></section>
    <section class="card"><div class="chart-head"><h2>${icon('car')} Battery</h2></div><div class="chart-wrap">${batteryChart(n)}</div></section>
    ${compare}
    <section class="card"><h2>${icon('clock')} What happened</h2>${events.length ? `<ol class="timeline">${grouped(events, now, e => {
      const [title, name, tone] = eventLook(e.event);
      return `<li class="row tone-${tone}" data-search=""><time datetime="${esc(e.at)}">${esc(t(e.at))}</time><span class="ic">${icon(name)}</span><div class="body"><b>${esc(title)}</b>${e.detail ? `<span>${esc(e.detail)}</span>` : ''}</div></li>`;
    })}</ol>` : '<p class="empty">No activity logged</p>'}</section>
    ${hourRows.length ? `<details class="card table"><summary><h2>${icon('clock')} Hour by hour</h2></summary>
      <table><thead><tr><th>Hour</th><th>Price</th><th>Charged</th><th>Cost</th></tr></thead><tbody>${hourRows.join('')}</tbody></table></details>` : ''}
  </main><div id="tip" class="tip" hidden></div>`);
}
const shortName = night => new Intl.DateTimeFormat('en-US', { timeZone: ZONE, month: 'short', day: 'numeric' }).format(Date.parse(night + 'T18:00:00Z'));

// Users (SPARC accounts) ------------------------------------------------------------------------------
const plural = (n, one, many) => `${n} ${n === 1 ? one : many}`;
const lower = value => (value ? String(value).toLowerCase() : null);
// An account's boxes: linked ones are verified (the box linked itself with the owner's one-time code); ones its
// iPhones only say they're paired with are claims (self-reported by the app; see claimedOwnersOf).
const linkedIds = a => [...new Set((a.boxes ?? []).map(b => lower(b.deviceId)).filter(Boolean))];
function claimedIds(a) {
  const linked = new Set(linkedIds(a));
  return [...new Set((a.phones ?? []).flatMap(p => (p.boxDevices ?? []).map(lower)).filter(id => id && !linked.has(id)))];
}
function deviceCounts(a) {
  const claimed = claimedIds(a).length;
  return `${plural(linkedIds(a).length, 'box', 'boxes')}${claimed ? ` (+${claimed} not verified)` : ''} · ${plural((a.phones ?? []).length, 'iPhone', 'iPhones')}`;
}

// `users` are verified owners and come first (the first is the default); `unverified` are labeled as such. With no
// verified owner, nobody is chosen until the admin picks.
function composeForm({ users, unverified = [], box = null, back, title = '', body = '', level = 'info', push }) {
  const option = (u, note = '') => `<option value="${esc(u.id)}">${esc((u.name || u.email || 'No name') + note)}</option>`;
  const to = users.length === 1 && !unverified.length
    ? `<input type="hidden" name="user" value="${esc(users[0].id)}">`
    : `<label class="field"><span>To</span><select name="user" required>${users.length ? '' : '<option value="" disabled selected>Choose</option>'}${users.map(u => option(u)).join('')}${unverified.map(u => option(u, ' · not verified')).join('')}</select></label>`;
  return `<form class="compose-form" method="post" action="/sparc/admin/notify">${to}
    ${box ? `<input type="hidden" name="box" value="${esc(box)}">` : ''}<input type="hidden" name="back" value="${esc(back)}">
    <label class="field"><span>Title</span><input name="title" maxlength="80" required value="${esc(title)}"></label>
    <label class="field"><span>Message</span><textarea name="body" maxlength="400" rows="3">${esc(body)}</textarea></label>
    <div class="send-row"><fieldset class="levels" aria-label="Level">
      <label><input type="radio" name="level" value="info"${level === 'warning' ? '' : ' checked'}><span>Info</span></label>
      <label><input type="radio" name="level" value="warning"${level === 'warning' ? ' checked' : ''}><span>Warning</span></label></fieldset>
      <button class="btn primary small" type="submit">Send</button></div>
    ${push ? '' : '<p class="fine">In-app only</p>'}
  </form>`;
}

function initials(name) {
  const letters = String(name ?? '').trim().split(/\s+/).filter(Boolean).slice(0, 2).map(w => Array.from(w)[0]).join('');
  return letters ? `<span class="avatar">${esc(letters.toUpperCase())}</span>` : `<span class="avatar">${icon('person')}</span>`;
}

function deviceRows(a, known, now) {
  const linked = new Map((a.boxes ?? []).filter(b => lower(b.deviceId)).map(b => [lower(b.deviceId), b]));
  const boxName = (id, fallback) => {
    const mine = known.get(id);
    return mine ? `<a href="/sparc/admin?box=${esc(id)}">${esc(mine.name)}</a>` : esc(fallback);
  };
  const row = (name, title, sub, tail = '') => `<li>${icon(name)}<div><b>${title}</b><span>${sub}</span></div>${tail}</li>`;
  const rows = [];
  for (const [id, b] of linked) {
    const seen = b.lastSeen, online = seen && now - ms(seen) < ONLINE_MS;
    rows.push(row('box', boxName(id, b.name || 'SPARC'),
      `<i class="dot ${online ? 'good' : seen ? 'bad' : ''}"></i>Remote · ${online ? 'online' : seen ? 'seen ' + agoTag(seen, now) : 'not seen yet'}`));
  }
  for (const id of claimedIds(a)) rows.push(row('box', boxName(id, 'Box ' + id.slice(0, 8)), '<span class="unverified">Paired iPhone · not verified</span>'));
  for (const p of a.phones ?? []) {
    rows.push(row('phone', esc(p.name || 'iPhone'), `${p.appVersion ? 'v ' + esc(p.appVersion) : 'Version unknown'} · seen ${agoTag(p.lastSeen, now)}`,
      `<span class="pill${p.alerts ? ' good' : ''}">${p.alerts ? 'Alerts on' : 'Alerts off'}</span>`));
  }
  return rows.join('');
}

function accountCard(a, known, push, now) {
  const contact = [a.email ? `<a href="mailto:${esc(a.email)}">${esc(a.email)}</a>` : 'No email',
    a.phone ? `<a href="tel:${esc(String(a.phone).replace(/[^0-9+]/g, ''))}">${esc(a.phone)}</a>` : null].filter(Boolean).join(' · ');
  const devices = deviceRows(a, known, now);
  return `<article class="card account" id="u-${esc(a.id)}">
    <div class="acct">${initials(a.name)}<div class="who"><h2>${a.name ? esc(a.name) : '<span class="muted">No name</span>'}</h2><span>${contact}</span></div>
      ${a.unread ? `<span class="pill warn">${esc(a.unread)} unread</span>` : ''}</div>
    <p class="facts"><span>Joined ${agoTag(a.createdAt, now)}</span><span>${a.lastSignInAt ? 'Signed in ' + agoTag(a.lastSignInAt, now) : 'Not signed in'}</span></p>
    ${devices ? `<details class="devices"><summary>${esc(deviceCounts(a))}</summary><ul class="dlist">${devices}</ul></details>` : '<p class="facts muted">No devices</p>'}
    <details class="compose"><summary class="btn small">${icon('bell')} Send notification</summary>
      ${composeForm({ users: [a], back: '/sparc/admin/users#u-' + a.id, push })}</details>
  </article>`;
}

export function renderUsers({ boxes, accounts, accountError, configured, push, autoNotify, flash, now }) {
  let main;
  if (!configured) {
    main = `<section class="hero-empty">${icon('people')}<h1>Accounts aren’t set up</h1><p>Set SUPABASE_URL and SUPABASE_SECRET_KEY in Vercel.</p></section>`;
  } else if (!accounts) {
    const message = {
      401: 'Supabase rejected the server key. Check that the production URL and secret key belong to the same project, then redeploy.',
      403: 'Supabase denied access. Check the service role permission for admin_accounts.',
      404: 'Supabase could not find admin_accounts. Check the project URL and accounts migration.',
      timeout: 'Supabase took longer than eight seconds. Try again in a minute.',
    }[accountError] ?? 'The account service is unavailable. Try again in a minute.';
    main = `<section class="hero-empty">${icon('alert')}<h1>Couldn’t load accounts</h1><p>${esc(message)}</p></section>`;
  } else {
    const known = new Map(boxes.map(b => [b.id, b]));
    const allBoxes = new Set(accounts.flatMap(linkedIds));
    const phones = accounts.flatMap(a => a.phones ?? []);
    const alertsOn = phones.filter(p => p.alerts).length;
    main = `<section class="sum">
        <div><span>Accounts</span><b>${accounts.length}</b></div>
        <div><span>Boxes</span><b>${allBoxes.size}</b></div>
        <div><span>iPhones</span><b>${phones.length}</b>${phones.length ? `<small>${alertsOn} with alerts</small>` : ''}</div>
      </section>
      <section class="card prefs">
        <form method="post" action="/sparc/admin/settings">
          <label class="switch"><input type="checkbox" name="autoNotify" value="1"${autoNotify ? ' checked' : ''}><span>Tell owners about new errors</span></label>
          <button class="btn small" type="submit">Save</button></form>
        <span class="pill${push ? ' good' : ''}">${push ? 'Push on' : 'In-app only'}</span>
      </section>
      ${accounts.length ? `<section class="accounts">${accounts.map(a => accountCard(a, known, push, now)).join('')}</section>`
        : '<section class="card"><p class="empty">No users yet</p></section>'}`;
  }
  return page('Users · SPARC Admin', `${topBar(boxes, null, 'users')}<main class="dash">${flashNote(flash)}
    <section class="hero"><div><h1>Users</h1></div></section>${main}
    <footer>Times in Chicago time</footer></main>`);
}
