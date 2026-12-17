// SPARC Admin → Software Updates: releases, boxes, requests, and the confirm step before any offer.
// Nothing here installs: an offer only lets the box's owner choose on their iPhone.
import { agoTag, esc, icon, page, topBar } from './render.mjs';
import { BOARDS, ineligible } from './ota.mjs';

const OUTCOME = { installed: ['good', 'Installed'], failed: ['bad', 'Failed'], rolled_back: ['warn', 'Rolled back'],
  deferred: ['muted', 'Deferred'], cancelled: ['muted', 'Cancelled'] };
const PHASE = { downloading: 'Downloading', verifying: 'Verifying', queued: 'Queued', waiting: 'Waiting for charging to finish',
  installing: 'Installing', restarting: 'Restarting', checking: 'Checking health' };
const kb = n => (n >= 1e6 ? (n / 1e6).toFixed(1) + ' MB' : Math.max(1, Math.round(n / 1e3)) + ' KB');
const pill = (tone, text) => `<span class="pill ${tone}">${esc(text)}</span>`;
const button = (action, label, fields, tone = '') => `<form method="post" action="/sparc/admin/updates/action" class="inline">
  <input type="hidden" name="action" value="${esc(action)}">${Object.entries(fields).map(([k, v]) => `<input type="hidden" name="${esc(k)}" value="${esc(v)}">`).join('')}
  <button class="btn small ${tone}" type="submit">${esc(label)}</button></form>`;

function note(flash) {
  if (!flash) return '';
  return flash.error ? `<p class="flash bad" role="alert">${icon('alert')} ${esc(flash.error)}</p>`
    : `<p class="flash good" role="status">${icon('check')} ${esc(flash.done)}</p>`;
}

export function versionText(state) {
  const box = state?.box;
  if (!box) return 'Not checked in';
  return box.release ? 'Version ' + box.release.version : 'Legacy version ' + (box.legacyCode || '');
}

function releaseStatus(r, now) {
  if (r.status === 'withdrawn') return pill('', 'Withdrawn');
  if (Date.parse(r.expiresAt) <= now) return pill('', 'Expired');
  return r.paused ? pill('warn', 'Paused') : pill('good', r.channel === 'beta' ? 'Beta' : 'Published');
}

function jobText(state) {
  const job = state?.job;
  if (!job) return '';
  return `${esc(PHASE[job.phase] ?? job.phase)}${job.detail ? ' · ' + esc(job.detail) : ''}`;
}

function lastResult(state, now) {
  const r = (state?.results ?? []).filter(x => x.outcome !== 'deferred').at(-1);
  if (!r) return '<span class="muted">—</span>';
  const [tone, text] = OUTCOME[r.outcome] ?? ['', r.outcome];
  return `${pill(tone, text)} ${esc(r.version ?? '')} ${agoTag(r.receivedAt ?? r.at, now)}${r.reason ? `<div class="fine">${esc(r.reason)}</div>` : ''}`;
}

export function renderUpdates({ boxes, views, releases, now, flash = null, keysReady }) {
  const rows = releases.map(r => `<tr><td><a href="/sparc/admin/updates?release=${esc(r.releaseId)}"><b>${esc(r.version)}</b></a>
      <div class="fine">${esc(r.releaseId)}</div></td><td>${esc(BOARDS[r.board])}</td><td>${releaseStatus(r, now)}</td>
      <td>${r.counter}</td><td>${kb(r.size)}</td><td>${agoTag(r.uploadedAt, now)}</td></tr>`).join('');
  const boxRows = boxes.map(b => {
    const v = views.get(b.id);
    const s = v?.state ?? {};
    return `<tr><td><a href="/sparc/admin/updates?box=${esc(b.id)}"><b>${esc(b.name)}</b></a></td>
      <td>${esc(BOARDS[s.box?.board] ?? '—')}</td><td>${esc(versionText(s))}</td>
      <td>${s.box ? (s.box.updater ? pill('good', 'Ready') : pill('warn', 'Needs bootstrap')) : '—'}</td>
      <td>${s.auto?.enabled ? 'On' : 'Off'}</td><td>${jobText(s) || lastResult(s, now)}</td>
      <td>${s.lastPollAt ? agoTag(s.lastPollAt, now) : '—'}</td></tr>`;
  }).join('');
  const requests = boxes.flatMap(b => (views.get(b.id)?.requests ?? []).filter(r => r.status === 'pending').map(r => ({ box: b, r })));
  const requestRows = requests.map(({ box, r }) => {
    const release = releases.find(x => x.releaseId === r.releaseId);
    return `<tr><td><b>${esc(box.name)}</b></td><td>${esc(release?.version ?? r.releaseId)}</td>
      <td>${esc(versionText(views.get(box.id)?.state))}</td><td>${agoTag(r.at, now)}</td>
      <td class="actions">${button('approve-request', 'Approve', { box: box.id, release: r.releaseId }, 'primary')}
      ${button('decline-request', 'Decline', { box: box.id, release: r.releaseId })}</td></tr>`;
  }).join('');
  const upload = keysReady
    ? `<form class="ota-upload" data-upload="/sparc/admin/updates/upload"><input type="file" accept=".json,application/json" required>
        <button class="btn primary" type="submit">${icon('download')} Publish release</button><output></output></form>`
    : `<p class="muted">Set SPARC_RELEASE_KEYS to publish releases.</p>`;
  return page('Software Updates · SPARC Admin', `${topBar(boxes, null, 'updates')}<main class="dash">${note(flash)}
    ${requests.length ? `<section class="card"><h2>${icon('bell')} Requests</h2><table class="ota"><thead><tr><th>Box</th><th>Release</th><th>Now</th><th>Asked</th><th></th></tr></thead><tbody>${requestRows}</tbody></table></section>` : ''}
    <section class="card"><h2>${icon('download')} Releases</h2>${upload}
      ${releases.length ? `<table class="ota"><thead><tr><th>Version</th><th>Board</th><th>Status</th><th>Counter</th><th>Size</th><th>Uploaded</th></tr></thead><tbody>${rows}</tbody></table>` : '<p class="muted">No releases yet</p>'}</section>
    <section class="card"><h2>${icon('box')} Boxes</h2>
      ${boxes.length ? `<table class="ota"><thead><tr><th>Box</th><th>Board</th><th>Software</th><th>Updater</th><th>Auto</th><th>Update</th><th>Checked</th></tr></thead><tbody>${boxRows}</tbody></table>` : '<p class="muted">No boxes yet</p>'}</section>
  </main>`);
}

export function renderRelease({ boxes, views, release, now, flash = null, review = null }) {
  const r = release;
  const candidates = boxes.map(b => {
    const v = views.get(b.id);
    const why = ineligible(r, v?.state, now);
    const offer = v?.offers.find(o => o.releaseId === r.releaseId);
    return { b, v, why, offer };
  });
  if (review) {
    const chosen = candidates.filter(c => review.includes(c.b.id));
    return page(`Confirm offer · ${r.version}`, `${topBar(boxes, null, 'updates')}<main class="dash">
      <section class="card"><h2>${icon('alert')} Offer ${esc(r.version)} to ${chosen.length} ${chosen.length === 1 ? 'box' : 'boxes'}?</h2>
      <p>${esc(r.releaseId)} · SHA-256 <code>${esc(r.sha256)}</code></p>
      <ul>${chosen.map(c => `<li><b>${esc(c.b.name)}</b> · ${esc(versionText(c.v?.state))}${c.why ? ' · ' + pill('warn', c.why) : ''}</li>`).join('')}</ul>
      <p class="muted">Each owner chooses on their iPhone. Nothing installs from here.</p>
      <form method="post" action="/sparc/admin/updates/action"><input type="hidden" name="action" value="offer">
        <input type="hidden" name="release" value="${esc(r.releaseId)}"><input type="hidden" name="confirm" value="1">
        ${chosen.map(c => `<input type="hidden" name="box" value="${esc(c.b.id)}">`).join('')}
        <button class="btn primary" type="submit"${chosen.length && !chosen.some(c => c.why) ? '' : ' disabled'}>Send offer</button>
        <a class="btn" href="/sparc/admin/updates?release=${esc(r.releaseId)}">Cancel</a></form></section></main>`);
  }
  const rows = candidates.map(({ b, v, why, offer }) => {
    const result = offer ? (offer.result ? pill(OUTCOME[offer.result]?.[0] ?? '', OUTCOME[offer.result]?.[1] ?? offer.result)
      : offer.state === 'withdrawn' ? pill('', 'Withdrawn') : pill('good', 'Offered')) : '';
    return `<tr><td><label class="pick"><input type="checkbox" name="box" value="${esc(b.id)}"${why || (offer && offer.state !== 'withdrawn' && !offer.result) ? ' disabled' : ''}> <b>${esc(b.name)}</b></label></td>
      <td>${esc(versionText(v?.state))}</td><td>${result || (why ? `<span class="muted">${esc(why)}</span>` : 'Eligible')}</td>
      <td>${v?.state?.job?.releaseId === r.releaseId ? jobText(v.state) : ''}</td></tr>`;
  }).join('');
  const live = r.status === 'published' && Date.parse(r.expiresAt) > now;
  return page(`${r.version} · Software Updates`, `${topBar(boxes, null, 'updates')}<main class="dash">${note(flash)}
    <section class="card"><h2>${icon('download')} ${esc(r.version)} ${releaseStatus(r, now)}</h2>
      <dl class="ota-facts"><dt>Release</dt><dd>${esc(r.releaseId)}</dd><dt>Board</dt><dd>${esc(BOARDS[r.board])}</dd>
        <dt>Channel</dt><dd>${esc(r.channel)}</dd><dt>Counter</dt><dd>${r.counter}</dd><dt>Package</dt><dd>${kb(r.size)} · ${r.files} files</dd>
        <dt>SHA-256</dt><dd><code>${esc(r.sha256)}</code></dd><dt>Signed by</dt><dd>${esc(r.keyId)}</dd>
        <dt>Needs</dt><dd>iPhone app ${esc(r.minApp)} or later · updater ${r.minUpdater}${r.legacy ? ' · installs over legacy versions' : ''}</dd>
        <dt>Published</dt><dd>${esc(r.publishedAt)} · expires ${esc(r.expiresAt)}</dd><dt>Restart</dt><dd>about ${r.restartSeconds} s</dd></dl>
      <ul>${r.notes.map(n => `<li>${esc(n)}</li>`).join('')}</ul>
      <div class="actions">${live ? (r.paused ? button('resume', 'Resume rollout', { release: r.releaseId }) : button('pause', 'Pause rollout', { release: r.releaseId })) : ''}
        ${r.status === 'published' ? button('withdraw-release', 'Withdraw release', { release: r.releaseId }, 'danger') : ''}</div></section>
    <section class="card"><h2>${icon('box')} Offer to boxes</h2>
      <form method="get" action="/sparc/admin/updates"><input type="hidden" name="release" value="${esc(r.releaseId)}"><input type="hidden" name="review" value="1">
      <table class="ota"><thead><tr><th>Box</th><th>Now</th><th>This release</th><th>Progress</th></tr></thead><tbody>${rows}</tbody></table>
      ${live && !r.paused ? '<button class="btn primary" type="submit">Review offer</button>' : ''}</form></section></main>`);
}

export function renderBoxUpdates({ boxes, current, view, owners, now, flash = null }) {
  const s = view.state ?? {};
  const box = s.box;
  const offers = view.offers.map(o => {
    const outcome = o.result ? pill(OUTCOME[o.result]?.[0] ?? '', OUTCOME[o.result]?.[1] ?? o.result)
      : o.state === 'withdrawn' ? pill('', 'Withdrawn') : o.state === 'paused' ? pill('warn', 'Paused') : pill('good', 'Offered');
    const actions = [
      !o.result && o.state !== 'withdrawn' ? button('withdraw-offer', 'Withdraw', { box: current.id, offer: o.offerId }, 'danger') : '',
      ['failed', 'rolled_back'].includes(o.result) ? button('retry', 'Offer again', { box: current.id, release: o.releaseId }) : '',
    ].join('');
    return `<tr><td><b>${esc(o.release?.version ?? o.releaseId)}</b>${o.fromRequest ? ' <span class="fine">requested</span>' : ''}</td>
      <td>${outcome}</td><td>${agoTag(o.createdAt, now)}</td><td class="actions">${actions}</td></tr>`;
  }).join('');
  const history = (s.results ?? []).slice().reverse().map(r => {
    const [tone, text] = OUTCOME[r.outcome] ?? ['', r.outcome];
    return `<tr><td>${pill(tone, text)}</td><td>${esc(r.version ?? '')}${r.previous?.version ? ` <span class="fine">from ${esc(r.previous.version)}</span>` : ''}</td>
      <td>${esc(r.reason ?? '')}</td><td>${agoTag(r.receivedAt ?? r.at, now)}</td></tr>`;
  }).join('');
  const requests = view.requests.map(r => `<li>${esc(r.releaseId)} · ${esc(r.status)} · ${agoTag(r.at, now)}
    ${r.status === 'pending' ? button('approve-request', 'Approve', { box: current.id, release: r.releaseId }, 'primary') + button('decline-request', 'Decline', { box: current.id, release: r.releaseId }) : ''}</li>`).join('');
  const owner = owners?.verified?.length ? owners.verified.map(o => esc(o.name || o.email || 'Account')).join(', ')
    : owners ? '<span class="muted">Not linked</span>' : '<span class="muted">—</span>';
  const minApp = view.offers.find(o => o.state === 'active' && !o.result)?.release?.minApp;
  return page(`${current.name} · Software Updates`, `${topBar(boxes, current, 'updates')}<main class="dash">${note(flash)}
    <section class="card"><h2>${icon('box')} ${esc(current.name)}</h2>
      <dl class="ota-facts"><dt>Board</dt><dd>${esc(BOARDS[box?.board] ?? 'Unknown')}</dd><dt>Software</dt><dd>${esc(versionText(s))}</dd>
        <dt>Updater</dt><dd>${box?.updater ? 'Version ' + box.updater.version : 'Needs the one-time bootstrap'}</dd>
        <dt>Account</dt><dd>${owner}</dd><dt>Automatic updates</dt><dd>${s.auto?.enabled ? 'On' : 'Off'}</dd>
        <dt>App needed</dt><dd>${minApp ? esc(minApp) + ' or later' : 'SPARC 0.3.5 or later to choose updates'}</dd>
        <dt>Update alerts</dt><dd>${s.notify ? s.notify + (s.notify === 1 ? ' iPhone' : ' iPhones') : 'None'}</dd>
        <dt>Last check</dt><dd>${s.lastPollAt ? agoTag(s.lastPollAt, now) : 'Never'}</dd>
        <dt>Progress</dt><dd>${jobText(s) || '—'}</dd></dl></section>
    ${requests ? `<section class="card"><h2>${icon('bell')} Requests</h2><ul>${requests}</ul></section>` : ''}
    <section class="card"><h2>${icon('download')} Offers</h2>${offers ? `<table class="ota"><thead><tr><th>Release</th><th>Status</th><th>Offered</th><th></th></tr></thead><tbody>${offers}</tbody></table>` : '<p class="muted">None</p>'}</section>
    <section class="card"><h2>${icon('clock')} History</h2>${history ? `<table class="ota"><thead><tr><th>Result</th><th>Version</th><th>Reason</th><th>When</th></tr></thead><tbody>${history}</tbody></table>` : '<p class="muted">No installs yet</p>'}</section>
  </main>`);
}
