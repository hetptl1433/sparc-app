// Software updates for SPARC boxes (see sparc-pi docs/OTA.md).
//
// SPARC Admin only stores signed releases and decides which boxes are OFFERED which release. It cannot install
// anything: the box's owner chooses on their iPhone, the box checks the signature against keys pinned on the box,
// and the box's own updater installs, checks itself and rolls back. A push only says "look".
//
// Storage (lib/admin/store.mjs), each file with one writer so a box and an admin never overwrite each other:
//   releases.json         SPARC Admin: every uploaded release (immutable), pause/withdraw flags, the audit trail
//   archive/<id>.tar.xz   SPARC Admin: the release's package, written once
//   offers/<box>.json     SPARC Admin: what this box is offered, and answers to its requests
//   box/<box>.json        the box (its update check): version, updater, job progress, results, requests, choices
import { createHash, createPublicKey, randomBytes, verify } from 'node:crypto';
import { linkedOwner, notify, updatePhone } from './accounts.mjs';
import { paths } from './store.mjs';

export const SIGNING_CONTEXT = Buffer.from('SPARC OTA manifest v1\n');
export const MAX_ARCHIVE = 3_000_000; // a Vercel function body is at most 4.5 MB, and the bundle is base64
export const MAX_BUNDLE = 4_400_000;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const RELEASE_ID = /^sparc-pi-(\d{1,4}\.\d{1,4}\.\d{1,4})-(pi5|zero2w)$/;
const VERSION = /^\d{1,4}\.\d{1,4}\.\d{1,4}$/;
const HEX64 = /^[0-9a-f]{64}$/;
const ISO = /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/;
const OFFER_ID = /^[A-Za-z0-9_-]{8,64}$/;
const FILE = /^controller\/[A-Za-z0-9_][A-Za-z0-9_./-]*\.(py|js|css|html|svg|png|json|md|txt)$/;
const KEY_ID = /^[a-z0-9][a-z0-9-]{2,39}$/;
const OUTCOMES = ['installed', 'failed', 'rolled_back', 'deferred', 'cancelled'];
const SPKI_ED25519 = Buffer.from('302a300506032b6570032100', 'hex');
export const BOARDS = { pi5: 'Raspberry Pi 5', zero2w: 'Raspberry Pi Zero 2 W' };

const iso = ms => new Date(ms).toISOString().replace(/\.\d{3}Z$/, 'Z');
const short = (value, max) => Array.from(String(value ?? '').replace(/[\u0000-\u001f\u007f]/g, ' ')).slice(0, max).join('').trim();
const versionAtLeast = (value, min) => {
  if (!VERSION.test(value ?? '') || !VERSION.test(min ?? '')) return false;
  const a = value.split('.').map(Number), b = min.split('.').map(Number);
  for (let i = 0; i < 3; i += 1) if (a[i] !== b[i]) return a[i] > b[i];
  return true;
};

export class Refused extends Error {}

/** The release keys SPARC Admin accepts uploads for: SPARC_RELEASE_KEYS, the same JSON as the boxes' pinned file. */
export function releaseKeys(env) {
  try {
    const value = JSON.parse(env.SPARC_RELEASE_KEYS ?? '');
    const keys = new Map();
    for (const entry of value?.schema === 1 && Array.isArray(value.keys) ? value.keys : []) {
      const raw = Buffer.from(String(entry?.ed25519 ?? ''), 'base64');
      if (KEY_ID.test(entry?.id ?? '') && raw.length === 32) keys.set(entry.id, raw);
    }
    return keys;
  } catch {
    return new Map();
  }
}

function checkManifest(m, now) {
  const keys = ['schema', 'releaseId', 'version', 'counter', 'board', 'channel', 'from', 'minUpdater', 'minApp',
    'capabilities', 'archive', 'files', 'publishedAt', 'expiresAt', 'notes', 'restartSeconds', 'keyId'];
  const bad = message => { throw new Refused(message); };
  if (!m || typeof m !== 'object' || Object.keys(m).sort().join() !== [...keys].sort().join() || m.schema !== 1) bad('Unknown release format.');
  const match = RELEASE_ID.exec(m.releaseId);
  if (!match || match[1] !== m.version || match[2] !== m.board) bad('The release name doesn’t match its version and board.');
  if (!Number.isInteger(m.counter) || m.counter < 1) bad('Invalid release counter.');
  if (!['stable', 'beta'].includes(m.channel)) bad('Invalid channel.');
  if (!m.from || Object.keys(m.from).sort().join() !== 'legacy,minCounter' || typeof m.from.legacy !== 'boolean'
      || !Number.isInteger(m.from.minCounter) || m.from.minCounter < 0) bad('Invalid starting versions.');
  if (!Number.isInteger(m.minUpdater) || m.minUpdater < 1 || !VERSION.test(m.minApp)) bad('Invalid requirements.');
  if (!Array.isArray(m.capabilities) || m.capabilities.length > 32) bad('Invalid capabilities.');
  if (!Array.isArray(m.notes) || m.notes.length < 1 || m.notes.length > 12
      || m.notes.some(n => typeof n !== 'string' || !n.length || n.length > 200 || /[\u0000-\u001f]/.test(n))) bad('Invalid release notes.');
  if (!Number.isInteger(m.restartSeconds) || m.restartSeconds < 5 || m.restartSeconds > 900 || !KEY_ID.test(m.keyId)) bad('Invalid release.');
  if (!ISO.test(m.publishedAt) || !ISO.test(m.expiresAt) || Date.parse(m.expiresAt) <= Date.parse(m.publishedAt)) bad('Invalid dates.');
  if (Date.parse(m.expiresAt) <= now) bad('This release has already expired.');
  const a = m.archive;
  if (!a || a.name !== `sparc-${m.board}.tar.xz` || !Number.isInteger(a.size) || a.size < 1 || a.size > MAX_ARCHIVE
      || !HEX64.test(a.sha256) || !Array.isArray(m.files) || a.files !== m.files.length || m.files.length < 1) bad('Invalid archive description.');
  const seen = new Set();
  for (const f of m.files) {
    if (!f || !FILE.test(f.path) || f.path.split('/').some(p => p === '.' || p === '..') || seen.has(f.path)
        || !Number.isInteger(f.size) || f.size < 0 || !HEX64.test(f.sha256)) bad('Invalid file list.');
    seen.add(f.path);
  }
}

/** A signed release bundle (sparc_release.py build), checked like a box checks it. Returns what to store. */
export function readBundle(raw, keys, now) {
  let bundle;
  try {
    bundle = typeof raw === 'string' ? JSON.parse(raw) : raw;
  } catch {
    throw new Refused('That isn’t a SPARC release file.');
  }
  if (!bundle || bundle.schema !== 1 || typeof bundle.manifest !== 'string' || typeof bundle.signature !== 'string'
      || typeof bundle.archive !== 'string' || Object.keys(bundle).length !== 4) throw new Refused('That isn’t a SPARC release file.');
  const text = bundle.manifest;
  let manifest;
  try {
    manifest = JSON.parse(text);
  } catch {
    throw new Refused('The release description is damaged.');
  }
  const key = keys.get(manifest?.keyId);
  if (!key) throw new Refused('This release isn’t signed with a SPARC release key. Check SPARC_RELEASE_KEYS.');
  const signature = Buffer.from(bundle.signature, 'base64');
  const publicKey = createPublicKey({ key: Buffer.concat([SPKI_ED25519, key]), format: 'der', type: 'spki' });
  if (signature.length !== 64 || !verify(null, Buffer.concat([SIGNING_CONTEXT, Buffer.from(text, 'utf8')]), publicKey, signature)) {
    throw new Refused('The signature doesn’t match. Nothing was published.');
  }
  checkManifest(manifest, now);
  const archive = Buffer.from(bundle.archive, 'base64');
  if (archive.length !== manifest.archive.size || createHash('sha256').update(archive).digest('hex') !== manifest.archive.sha256) {
    throw new Refused('The package doesn’t match its signature. Nothing was published.');
  }
  return { manifest, text, signature: bundle.signature, archive };
}

const releasesOf = async s => (await s.read(paths.releases)) ?? { releases: [], audit: [] };
const offersOf = async (s, box) => (await s.read(paths.offers(box))) ?? { offers: [], requests: {} };
const stateOf = async (s, box) => (await s.read(paths.updateState(box))) ?? {};
const audit = (doc, at, entry) => { doc.audit = [...(doc.audit ?? []), { at, ...entry }].slice(-300); };

/** Upload: keep a signed release. Never replaces one: a fix is a new version. */
export async function publish(s, raw, env, now) {
  const { manifest, text, signature, archive } = readBundle(raw, releaseKeys(env), now);
  const doc = await releasesOf(s);
  if (doc.releases.some(r => r.releaseId === manifest.releaseId)) throw new Refused('This release is already published. Raise the version for a new one.');
  if (doc.releases.some(r => r.board === manifest.board && r.counter >= manifest.counter)) {
    throw new Refused('Its counter must be higher than every earlier release for this board.');
  }
  const existing = await s.readBytes(paths.archive(manifest.releaseId));
  if (!existing) await s.writeOnce(paths.archive(manifest.releaseId), archive);
  else if (!existing.equals(archive)) throw new Refused('A different package with this name was uploaded before.');
  const at = iso(now);
  doc.releases = [{
    releaseId: manifest.releaseId, version: manifest.version, board: manifest.board, counter: manifest.counter,
    channel: manifest.channel, size: manifest.archive.size, sha256: manifest.archive.sha256, files: manifest.files.length,
    publishedAt: manifest.publishedAt, expiresAt: manifest.expiresAt, notes: manifest.notes, keyId: manifest.keyId,
    minApp: manifest.minApp, minUpdater: manifest.minUpdater, legacy: manifest.from.legacy, minCounter: manifest.from.minCounter,
    restartSeconds: manifest.restartSeconds, manifest: text, signature, status: 'published', paused: false, uploadedAt: at,
  }, ...doc.releases];
  audit(doc, at, { action: 'publish', releaseId: manifest.releaseId });
  await s.write(paths.releases, doc);
  return doc.releases[0];
}

/** Whether a release can go to a box, from what the box last reported. null when it can; otherwise why not. */
export function ineligible(release, state, now) {
  const box = state?.box;
  if (!box) return 'This box hasn’t checked for updates yet.';
  if (release.status !== 'published' || Date.parse(release.expiresAt) <= now) return 'This release is withdrawn or expired.';
  if (box.board !== release.board) return 'Different board.';
  if (!box.updater) return 'Needs the one-time updater install.';
  if (box.updater.version < release.minUpdater) return 'Needs a newer updater.';
  const counter = box.release?.counter;
  if (counter == null) return release.legacy ? null : 'Not installable over hand-installed software.';
  if (counter >= release.counter) return 'Already has this or newer.';
  if (counter < release.minCounter) return 'Needs an earlier release first.';
  return null;
}

const offerState = (offer, release, now) => (!release || release.status === 'withdrawn' || offer.status === 'withdrawn'
  || Date.parse(release.expiresAt) <= now ? 'withdrawn' : release.paused || offer.status === 'paused' ? 'paused' : 'active');
const finished = (state, offerId) => (state.results ?? []).find(r => r.offerId === offerId && ['installed', 'failed', 'rolled_back'].includes(r.outcome));

/** What SPARC Admin's pages show for one box. */
export async function boxView(s, boxId, now) {
  const [state, offers, releases] = await Promise.all([stateOf(s, boxId), offersOf(s, boxId), releasesOf(s)]);
  const byId = new Map(releases.releases.map(r => [r.releaseId, r]));
  const list = offers.offers.map(o => ({ ...o, state: offerState(o, byId.get(o.releaseId), now), result: finished(state, o.offerId)?.outcome ?? null,
    release: byId.get(o.releaseId) ?? null }));
  const requests = Object.entries(state.requests ?? {}).map(([releaseId, r]) => ({ releaseId, at: r.at,
    status: offers.requests?.[releaseId]?.status ?? 'pending' }));
  return { state, offers: list, requests, releases: releases.releases };
}

function open(offers, state, now, releases) {
  const byId = new Map(releases.map(r => [r.releaseId, r]));
  return offers.offers.find(o => offerState(o, byId.get(o.releaseId), now) !== 'withdrawn' && !finished(state, o.offerId));
}

/** SPARC Admin actions. Each writes one file (releases.json or one box's offers). Returns a short message. */
export async function act(s, input, boxIds, now) {
  const at = iso(now);
  const doc = await releasesOf(s);
  const release = doc.releases.find(r => r.releaseId === input.release);
  const action = input.action;
  if (['pause', 'resume', 'withdraw-release'].includes(action)) {
    if (!release) throw new Refused('No such release.');
    if (action === 'withdraw-release') release.status = 'withdrawn';
    else release.paused = action === 'pause';
    audit(doc, at, { action, releaseId: release.releaseId });
    await s.write(paths.releases, doc);
    return action === 'pause' ? 'Rollout paused' : action === 'resume' ? 'Rollout resumed' : 'Release withdrawn';
  }
  const box = String(input.box ?? '');
  if (action === 'offer' || action === 'approve-request' || action === 'retry') {
    if (!release) throw new Refused('No such release.');
    const targets = action === 'offer' ? boxIds : [box];
    if (!targets.length || targets.some(id => !UUID.test(id))) throw new Refused('Choose the boxes first.');
    if (action === 'offer' && input.confirm !== '1') throw new Refused('Confirm the box list first.');
    const plans = [];
    for (const id of targets) {
      const [state, offers] = await Promise.all([stateOf(s, id), offersOf(s, id)]);
      const why = ineligible(release, state, now);
      if (why) throw new Refused(`${state.box?.name ?? id.slice(0, 8)}: ${why}`);
      const current = open(offers, state, now, doc.releases);
      if (current) throw new Refused(`${state.box?.name ?? id.slice(0, 8)} already has an open offer.`);
      if (action === 'retry' && !(state.results ?? []).some(r => r.releaseId === release.releaseId && ['failed', 'rolled_back'].includes(r.outcome))) {
        throw new Refused('Only a failed install can be retried.');
      }
      plans.push([id, offers, state]);
    }
    for (const [id, offers, state] of plans) {
      // An offer answers the owner's request only while that request is still unanswered.
      const requested = action !== 'retry' && !!state.requests?.[release.releaseId] && !offers.requests?.[release.releaseId];
      offers.offers = [{ offerId: randomBytes(12).toString('base64url'), releaseId: release.releaseId, status: 'active',
        createdAt: at, fromRequest: requested || action === 'approve-request', retry: action === 'retry' }, ...offers.offers].slice(0, 20);
      if (requested || action === 'approve-request') offers.requests = { ...offers.requests, [release.releaseId]: { status: 'approved', at } };
      await s.write(paths.offers(id), offers);
    }
    audit(doc, at, { action, releaseId: release.releaseId, boxes: targets });
    await s.write(paths.releases, doc);
    return action === 'retry' ? 'Offered again' : `Offered to ${targets.length} ${targets.length === 1 ? 'box' : 'boxes'}`;
  }
  if (action === 'decline-request') {
    if (!UUID.test(box) || !RELEASE_ID.test(input.release ?? '')) throw new Refused('No such request.');
    const offers = await offersOf(s, box);
    offers.requests = { ...offers.requests, [input.release]: { status: 'declined', at } };
    await s.write(paths.offers(box), offers);
    audit(doc, at, { action, releaseId: input.release, boxes: [box] });
    await s.write(paths.releases, doc);
    return 'Request declined';
  }
  if (action === 'withdraw-offer') {
    if (!UUID.test(box)) throw new Refused('No such box.');
    const [offers, state] = await Promise.all([offersOf(s, box), stateOf(s, box)]);
    const offer = offers.offers.find(o => o.offerId === input.offer);
    if (!offer) throw new Refused('No such offer.');
    if (finished(state, offer.offerId)?.outcome === 'installed') throw new Refused('Already installed. Publish a new release instead.');
    offer.status = 'withdrawn';
    offer.withdrawnAt = at;
    await s.write(paths.offers(box), offers);
    audit(doc, at, { action, releaseId: offer.releaseId, boxes: [box], offerId: offer.offerId });
    await s.write(paths.releases, doc);
    return 'Offer withdrawn';
  }
  throw new Refused('Unknown action.');
}

// --- The box's update check (POST /sparc/admin/ota/poll) ---------------------------------------------

function readPoll(input, boxId) {
  const bad = () => { throw new Refused('Invalid update check.'); };
  if (!input || input.schema !== 1 || !input.box || String(input.box.id ?? '').toLowerCase() !== boxId) bad();
  const b = input.box;
  const release = b.release && RELEASE_ID.test(b.release.releaseId ?? '') && Number.isInteger(b.release.counter)
    ? { releaseId: b.release.releaseId, version: short(b.release.version, 16), counter: b.release.counter } : null;
  const updater = b.updater && Number.isInteger(b.updater.version)
    ? { version: b.updater.version, capabilities: (Array.isArray(b.updater.capabilities) ? b.updater.capabilities : []).slice(0, 16).map(c => short(c, 40)) } : null;
  const clean = {
    box: { board: BOARDS[b.board] ? b.board : null, release, legacyCode: short(b.legacyCode, 16), updater,
      remoteBoxId: UUID.test(b.remoteBoxId ?? '') ? b.remoteBoxId : null, protocol: Number.isInteger(b.protocol) ? b.protocol : null },
    auto: { enabled: input.auto?.enabled === true, preferredMinutes: Number.isInteger(input.auto?.preferredMinutes) ? input.auto.preferredMinutes : null },
    notify: (Array.isArray(input.notify) ? input.notify : []).filter(i => UUID.test(i)).slice(0, 10),
    job: null, events: [], requests: [], decisions: [],
  };
  const j = input.job;
  if (j && typeof j === 'object') {
    clean.job = { id: UUID.test(j.id ?? '') ? j.id : null, offerId: OFFER_ID.test(j.offerId ?? '') ? j.offerId : null,
      releaseId: RELEASE_ID.test(j.releaseId ?? '') ? j.releaseId : null, phase: short(j.phase, 20), detail: short(j.detail, 120) || null,
      auto: j.auto === true, startedAt: ISO.test(j.startedAt ?? '') ? j.startedAt : null, nextChance: ISO.test(j.nextChance ?? '') ? j.nextChance : null };
  }
  for (const e of (Array.isArray(input.events) ? input.events : []).slice(0, 20)) {
    if (!/^[0-9a-f]{16}$/.test(e?.id ?? '') || !OUTCOMES.includes(e.outcome)) continue;
    clean.events.push({ id: e.id, outcome: e.outcome, offerId: OFFER_ID.test(e.offerId ?? '') ? e.offerId : null,
      releaseId: RELEASE_ID.test(e.releaseId ?? '') ? e.releaseId : null, version: short(e.version, 16) || null,
      reason: short(e.reason, 300) || null, at: ISO.test(e.at ?? '') ? e.at : null, auto: e.auto === true,
      previous: e.previous && typeof e.previous === 'object' ? { version: short(e.previous.version, 16) || null,
        releaseId: RELEASE_ID.test(e.previous.releaseId ?? '') ? e.previous.releaseId : null } : null });
  }
  for (const r of (Array.isArray(input.requests) ? input.requests : []).slice(0, 5)) {
    if (RELEASE_ID.test(r?.releaseId ?? '')) clean.requests.push({ releaseId: r.releaseId, at: ISO.test(r.at ?? '') ? r.at : null });
  }
  for (const d of (Array.isArray(input.decisions) ? input.decisions : []).slice(0, 10)) {
    if (OFFER_ID.test(d?.offerId ?? '') && ['install', 'tonight', 'later', 'decline'].includes(d.decision)) {
      clean.decisions.push({ offerId: d.offerId, releaseId: RELEASE_ID.test(d.releaseId ?? '') ? d.releaseId : null,
        decision: d.decision, at: ISO.test(d.at ?? '') ? d.at : null });
    }
  }
  return clean;
}

const PUSH = {
  available: (release, box) => ({ title: 'SPARC update available', body: `Version ${release.version} for ${box}. Open SPARC to review.` }),
  approved: (release, box) => ({ title: 'Your SPARC update is ready', body: `Version ${release.version} for ${box}. Open SPARC to review.` }),
  installed: (release, box) => ({ title: 'SPARC updated', body: `${box} now runs version ${release.version}.` }),
  failed: (release, box, e) => ({ title: 'SPARC update didn’t install', body: `${box} kept its current version.${e?.reason ? ' ' + short(e.reason, 160) : ''}` }),
  rolled_back: (release, box, e) => ({ title: 'SPARC update was undone', body: `Version ${release.version} didn’t pass its checks, so ${box} went back${e?.previous?.version ? ' to ' + e.previous.version : ''}.` }),
};

function uuidFrom(text) {
  const d = createHash('sha256').update(text).digest('hex');
  return [d.slice(0, 8), d.slice(8, 12), '5' + d.slice(13, 16), 'a' + d.slice(17, 20), d.slice(20, 32)].join('-');
}

/** One push per (offer, installation, event): the inbox row's id makes a retry or a second poll a no-op. */
async function pushUpdate(env, { device, link, installations, offerId, event, release, boxName, detail }, fetchImpl, deliver) {
  const owner = await linkedOwner(env, device, link, fetchImpl);
  if (!owner) return 0;
  const text = PUSH[event](release, boxName || 'Your SPARC box', detail);
  let pushed = 0;
  for (const installation of installations) {
    const phone = await updatePhone(env, owner, device, installation, fetchImpl);
    if (!phone) continue;
    const result = await notify(env, { id: uuidFrom([offerId, installation, event].join('|')), recipient: phone, userId: owner,
      boxDevice: device, title: text.title, body: text.body, level: event === 'failed' || event === 'rolled_back' ? 'warning' : 'info',
      source: 'auto', data: { kind: 'software-update', box: device, offer: offerId, event } }, fetchImpl, deliver);
    pushed += result.pushed ?? 0;
  }
  return pushed;
}

/** A box asks what it is offered. Records what it reports, answers with signed offers, pushes what's new. */
export async function poll(s, raw, known, { env, now, fetchImpl, deliver, within, pushReady }) {
  const input = readPoll(raw, known.id);
  const at = iso(now);
  const [saved, offers, releasesDoc] = await Promise.all([stateOf(s, known.id), offersOf(s, known.id), releasesOf(s)]);
  const releases = releasesDoc.releases;
  const byId = new Map(releases.map(r => [r.releaseId, r]));
  const state = structuredClone(saved);
  state.box = { ...input.box, name: known.name };
  state.auto = input.auto;
  state.notify = input.notify.length;
  state.job = input.job;
  if (input.job) state.jobAt = at;
  const seen = new Set((state.results ?? []).map(r => r.id));
  const fresh = input.events.filter(e => !seen.has(e.id));
  state.results = [...(state.results ?? []), ...fresh.map(e => ({ ...e, receivedAt: at }))].slice(-30);
  state.requests = { ...(state.requests ?? {}) };
  for (const r of input.requests) state.requests[r.releaseId] ??= { at: r.at ?? at };
  state.decisions = [...(state.decisions ?? []), ...input.decisions.map(d => ({ ...d, receivedAt: at }))].slice(-30);
  // Pushes: what's new since the box last looked, once there's a linked owner's phone to tell. Marked first, so a
  // slow push never repeats; an offer made before then is announced when the first such phone appears.
  const pushes = [];
  const pushable = !!(pushReady && input.box.remoteBoxId && input.notify.length);
  state.announced = { ...(state.announced ?? {}) };
  for (const offer of pushable ? offers.offers : []) {
    const release = byId.get(offer.releaseId);
    if (offerState(offer, release, now) !== 'active' || state.announced[offer.offerId] || finished(state, offer.offerId)) continue;
    state.announced[offer.offerId] = at;
    pushes.push({ offerId: offer.offerId, event: offer.fromRequest ? 'approved' : 'available', release });
  }
  for (const e of pushable ? fresh : []) {
    const release = byId.get(e.releaseId);
    if (release && e.offerId && ['installed', 'failed', 'rolled_back'].includes(e.outcome)) pushes.push({ offerId: e.offerId, event: e.outcome, release, detail: e });
  }
  const changed = JSON.stringify({ ...state, lastPollAt: null }) !== JSON.stringify({ ...saved, lastPollAt: null });
  const stale = !(Date.parse(saved.lastPollAt ?? '') > now - 6 * 3_600_000);
  state.lastPollAt = changed || stale ? at : saved.lastPollAt;
  if (changed || stale) await s.write(paths.updateState(known.id), state);
  if (pushes.length) {
    try {
      await within(Promise.allSettled(pushes.map(p => pushUpdate(env, { device: known.id, link: input.box.remoteBoxId,
        installations: input.notify, boxName: known.name, ...p }, fetchImpl, deliver))), 8000);
    } catch { /* the app shows the offer anyway; a push is only a nudge */ }
  }
  // A finished offer (installed, failed, rolled back) is closed; Offer again makes a new one.
  const visible = offers.offers.filter(o => !finished(state, o.offerId) && (offerState(o, byId.get(o.releaseId), now) !== 'withdrawn'
    || now - Date.parse(o.withdrawnAt ?? o.createdAt) < 30 * 86_400_000)).slice(0, 5);
  const offered = new Set(offers.offers.map(o => o.releaseId));
  const available = releases.filter(r => r.channel === 'stable' && !offered.has(r.releaseId) && !ineligible(r, state, now))
    .sort((a, b) => b.counter - a.counter).slice(0, 1);
  const requests = Object.fromEntries(Object.keys(state.requests).map(id => [id, offers.requests?.[id]?.status ?? 'pending']));
  const busy = visible.some(o => offerState(o, byId.get(o.releaseId), now) === 'active' && !finished(state, o.offerId));
  return {
    ok: true,
    offers: visible.map(o => {
      const r = byId.get(o.releaseId);
      return { offerId: o.offerId, releaseId: o.releaseId, status: offerState(o, r, now), manifest: r?.manifest ?? null, signature: r?.signature ?? null };
    }),
    available: available.map(r => ({ releaseId: r.releaseId, version: r.version, board: r.board, notes: r.notes, size: r.size,
      publishedAt: r.publishedAt, channel: r.channel })),
    requests, acks: input.events.map(e => e.id), nextPollSeconds: busy || input.job ? 300 : 1800,
  };
}

/** The package for an active offer to this box. */
export async function download(s, offerId, known, now) {
  if (!OFFER_ID.test(offerId ?? '')) return null;
  const [offers, releasesDoc, state] = await Promise.all([offersOf(s, known.id), releasesOf(s), s.read(paths.updateState(known.id))]);
  const offer = offers.offers.find(o => o.offerId === offerId);
  const release = offer && releasesDoc.releases.find(r => r.releaseId === offer.releaseId);
  if (!offer || offerState(offer, release, now) !== 'active' || finished(state ?? {}, offerId)) return null;
  return s.readBytes(paths.archive(release.releaseId));
}

export const forTests = { readPoll, checkManifest, uuidFrom, versionAtLeast };
