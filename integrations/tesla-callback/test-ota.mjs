// SPARC Admin software updates: node --test test-ota.mjs
// Storage, Supabase and Apple push are faked; releases are signed here with throwaway keys.
import assert from 'node:assert/strict';
import { createHash, generateKeyPairSync, sign } from 'node:crypto';
import { test } from 'node:test';
import { createHandler } from './api/admin.js';
import { memoryStore, paths } from './lib/admin/store.mjs';
import { keyHash } from './lib/admin/auth.mjs';
import { SIGNING_CONTEXT, forTests } from './lib/admin/ota.mjs';

const NOW = Date.parse('2026-12-17T15:00:00Z');
const BOX = 'aee2bb93-ee06-4c3d-b634-194fecb521e4';
const BOX2 = 'b1e2bb93-ee06-4c3d-b634-194fecb521e5';
const KEY = 'k'.repeat(43);
const KEY2 = 'z'.repeat(43);
const LINK = '0d1e2f3a-4b5c-4d6e-8f70-8192a3b4c5d6';
const OWNER = '11111111-2222-4333-8444-555555555555';
const PHONE_NEW = '6c1f0a52-6a8e-4c56-9d55-6a1c1f1d0a01';
const PHONE_OLD = '7c1f0a52-6a8e-4c56-9d55-6a1c1f1d0a02';

const { publicKey, privateKey } = generateKeyPairSync('ed25519');
const RAW = publicKey.export({ format: 'der', type: 'spki' }).subarray(12);
const KEYS = JSON.stringify({ schema: 1, keys: [{ id: 'test-key', ed25519: RAW.toString('base64') }] });
const env = { SPARC_ADMIN_PASSWORD: 'test-login-only-296', SPARC_RELEASE_KEYS: KEYS,
  SUPABASE_URL: 'https://abcdefghijklmnop.supabase.co', SUPABASE_SECRET_KEY: 'sb_secret_test',
  APNS_KEY: 'x', APNS_KEY_ID: 'ABCDEFGHIJ', APNS_TEAM_ID: 'ABCDEFGHIJ' };

function bundle({ version = '1.0.0', board = 'pi5', counter = 1, archive = Buffer.from('package ' + version), key = privateKey,
  keyId = 'test-key', channel = 'stable', legacy = true, expiresAt = '2027-03-01T00:00:00Z', tamper } = {}) {
  const manifest = { schema: 1, releaseId: `sparc-pi-${version}-${board}`, version, counter, board, channel,
    from: { minCounter: 0, legacy }, minUpdater: 1, minApp: '0.3.5', capabilities: ['software-update'],
    archive: { name: `sparc-${board}.tar.xz`, size: archive.length, sha256: createHash('sha256').update(archive).digest('hex'), files: 1, unpackedSize: 9 },
    files: [{ path: 'controller/sparc_controller/service.py', size: 9, sha256: 'a'.repeat(64) }],
    publishedAt: '2026-12-16T00:00:00Z', expiresAt, notes: ['Faster Tesla checks'], restartSeconds: 60, keyId };
  const text = JSON.stringify(manifest);
  const signature = sign(null, Buffer.concat([SIGNING_CONTEXT, Buffer.from(text)]), key).toString('base64');
  const value = { schema: 1, manifest: text, signature, archive: archive.toString('base64') };
  return tamper ? tamper(value) : value;
}

function call(handler, { method = 'GET', url = '/sparc/admin', headers = {}, body } = {}) {
  return new Promise(resolve => {
    const res = {
      statusCode: 200, headers: {}, body: '',
      setHeader(k, v) { this.headers[k.toLowerCase()] = v; },
      status(code) { this.statusCode = code; return this; },
      send(v) { this.body = v; resolve(this); return this; },
      json(v) { this.body = v; resolve(this); return this; },
      end(v) { if (v !== undefined) this.body = v; resolve(this); return this; },
    };
    handler({ method, url, headers: { host: 'sparc.ipodeskai.com', ...headers }, body }, res);
  });
}

function supabase({ appVersion = '0.3.5' } = {}) {
  const calls = [];
  const notes = new Set();
  const fetchImpl = async (url, init = {}) => {
    const path = url.replace(env.SUPABASE_URL, '');
    calls.push({ path, init });
    const reply = (status, value) => ({ ok: status < 300, status, text: async () => (value === undefined ? '' : JSON.stringify(value)) });
    if (path.startsWith('/rest/v1/boxes?select=owner_id')) return reply(200, path.includes(LINK) && path.includes(BOX) ? [{ owner_id: OWNER }] : []);
    if (path.startsWith('/rest/v1/phones?')) {
      const installation = /installation=eq\.([0-9a-f-]+)/.exec(path)?.[1];
      const version = installation === PHONE_OLD ? '0.3.4' : appVersion;
      return reply(200, [PHONE_NEW, PHONE_OLD].includes(installation)
        ? [{ id: 'p-' + installation.slice(0, 4), app_version: version, box_devices: [BOX], push_token: 'ab'.repeat(32), push_sandbox: false }] : []);
    }
    if (path === '/rest/v1/notifications' && init.method === 'POST') {
      const id = JSON.parse(init.body).id;
      if (notes.has(id)) return reply(409);
      notes.add(id);
      return reply(201);
    }
    return reply(200, []);
  };
  return { calls, fetchImpl, notes: () => calls.filter(c => c.path === '/rest/v1/notifications' && c.init.method === 'POST').map(c => JSON.parse(c.init.body)) };
}

function setup({ envOverride = env, appVersion } = {}) {
  const store = memoryStore({ [paths.boxes]: { boxes: [
    { id: BOX, name: 'Garage', keyHash: keyHash(KEY), addedAt: '2026-12-01T00:00:00Z' },
    { id: BOX2, name: 'Cabin', keyHash: keyHash(KEY2), addedAt: '2026-12-01T00:00:00Z' }] } });
  const db = supabase({ appVersion });
  const pushes = [];
  const deliver = async (_, push) => { pushes.push(push); return 'sent'; };
  const clock = { now: NOW };
  const handler = createHandler({ openStore: async () => store, env: envOverride, now: () => clock.now, pause: async () => {},
    fetchImpl: db.fetchImpl, deliver });
  return { store, handler, db, pushes, clock };
}

async function signIn(handler) {
  const res = await call(handler, { method: 'POST', url: '/sparc/admin/login', headers: { 'sec-fetch-site': 'same-origin' },
    body: { user: 'sparc', password: 'test-login-only-296' } });
  return res.headers['set-cookie'].split(';')[0];
}
const admin = (handler, cookie, url, body) => call(handler, { method: 'POST', url, body,
  headers: { cookie, 'sec-fetch-site': 'same-origin', ...(typeof body === 'string' || url.endsWith('upload') ? { 'content-type': 'application/json' } : {}) } });

function check({ id = BOX, release = null, updater = { version: 1, capabilities: ['rollback'] }, board = 'pi5', events = [],
  requests = [], decisions = [], job = null, notify = [PHONE_NEW, PHONE_OLD], remote = LINK } = {}) {
  return { schema: 1, box: { id, board, release, legacyCode: 'cb901b6', updater, remoteBoxId: remote, protocol: 1 },
    auto: { enabled: false, preferredMinutes: 1380 }, notify, job, events, requests, decisions };
}
const poll = (handler, body, key = KEY) => call(handler, { method: 'POST', url: '/sparc/admin/ota/poll',
  headers: { authorization: 'Bearer ' + key, 'content-type': 'application/json' }, body });

async function published(t, options) {
  const cookie = await signIn(t.handler);
  const res = await admin(t.handler, cookie, '/sparc/admin/updates/upload', bundle(options));
  assert.equal(res.statusCode, 200, JSON.stringify(res.body));
  return cookie;
}

test('uploads: signed, checked and immutable', async () => {
  const t = setup();
  const cookie = await signIn(t.handler);
  const up = body => admin(t.handler, cookie, '/sparc/admin/updates/upload', body);
  const other = generateKeyPairSync('ed25519').privateKey;
  const refusals = {
    'other key': bundle({ key: other }),
    'unknown key id': bundle({ keyId: 'unknown-key' }),
    'tampered manifest': bundle({ tamper: b => ({ ...b, manifest: b.manifest.replace('"counter":1', '"counter":7') }) }),
    'tampered package': bundle({ tamper: b => ({ ...b, archive: Buffer.from('other bytes').toString('base64') }) }),
    'expired': bundle({ expiresAt: '2026-12-17T00:00:00Z' }),
    'extra field': bundle({ tamper: b => ({ ...b, url: 'https://x' }) }),
    'not a release': { hello: 1 },
  };
  for (const [name, body] of Object.entries(refusals)) {
    const res = await up(body);
    assert.equal(res.statusCode, 400, name);
    assert.ok(res.body.error, name);
  }
  assert.equal((await t.store.read(paths.releases)), null, 'nothing stored');
  const ok = await up(bundle());
  assert.equal(ok.statusCode, 200);
  assert.equal(ok.body.releaseId, 'sparc-pi-1.0.0-pi5');
  assert.deepEqual(await t.store.readBytes(paths.archive('sparc-pi-1.0.0-pi5')), Buffer.from('package 1.0.0'));
  assert.equal((await up(bundle())).statusCode, 400, 'same release twice');
  assert.match((await up(bundle({ version: '1.0.1' }))).body.error, /counter/);
  assert.equal((await up(bundle({ version: '1.0.1', counter: 2 }))).statusCode, 200);
  // Only from SPARC Admin itself, signed in, and only with release keys configured.
  assert.equal((await call(t.handler, { method: 'POST', url: '/sparc/admin/updates/upload', body: bundle({ version: '2.0.0', counter: 3 }),
    headers: { cookie, 'sec-fetch-site': 'cross-site', 'content-type': 'application/json' } })).statusCode, 403);
  assert.equal((await call(t.handler, { method: 'POST', url: '/sparc/admin/updates/upload', body: bundle({ version: '2.0.0', counter: 3 }),
    headers: { 'content-type': 'application/json' } })).statusCode, 401);
  const bare = setup({ envOverride: { ...env, SPARC_RELEASE_KEYS: '' } });
  const bareCookie = await signIn(bare.handler);
  assert.match((await admin(bare.handler, bareCookie, '/sparc/admin/updates/upload', bundle())).body.error, /SPARC_RELEASE_KEYS/);
  assert.match((await call(bare.handler, { url: '/sparc/admin/updates', headers: { cookie: bareCookie } })).body, /Set SPARC_RELEASE_KEYS/);
});

test('box checks: only added boxes, their own id, and nothing offered by default', async () => {
  const t = setup();
  await published(t);
  assert.equal((await poll(t.handler, check(), 'short')).statusCode, 401);
  assert.equal((await poll(t.handler, check(), 'q'.repeat(43))).statusCode, 403);
  assert.equal((await poll(t.handler, check({ id: BOX2 }))).statusCode, 400, 'a key speaks only for its own box');
  const first = await poll(t.handler, check());
  assert.equal(first.statusCode, 200);
  assert.deepEqual(first.body.offers, []);
  assert.equal(first.body.available[0].releaseId, 'sparc-pi-1.0.0-pi5', 'an owner may ask for it');
  assert.equal(first.body.available[0].manifest, undefined, 'a request needs approval before the box gets it');
  const noUpdater = await poll(t.handler, check({ id: BOX2, updater: null }), KEY2);
  assert.deepEqual(noUpdater.body.available, []);
  const zero = await poll(t.handler, check({ id: BOX2, board: 'zero2w' }), KEY2);
  assert.deepEqual(zero.body.available, [], 'a Pi 5 release is never offered to a Zero');
  const writes = t.store.writes;
  await poll(t.handler, check());
  assert.equal(t.store.writes, writes, 'an unchanged check writes nothing');
  assert.equal(t.pushes.length, 0);
});

test('offers: confirm step, one open offer per box, pause, withdraw, download', async () => {
  const t = setup();
  const cookie = await published(t);
  await poll(t.handler, check());
  await poll(t.handler, check({ id: BOX2, board: 'zero2w' }), KEY2);
  const act = body => admin(t.handler, cookie, '/sparc/admin/updates/action', body);
  const unconfirmed = await act(`action=offer&release=sparc-pi-1.0.0-pi5&box=${BOX}`);
  assert.match(decodeURIComponent(unconfirmed.headers.location), /Confirm the box list/);
  const review = await call(t.handler, { url: `/sparc/admin/updates?release=sparc-pi-1.0.0-pi5&review=1&box=${BOX}`, headers: { cookie } });
  assert.match(review.body, /Offer 1\.0\.0 to 1 box\?/);
  assert.match(review.body, /Garage/);
  assert.equal((review.body.match(/name="box"/g) ?? []).length, 1, 'exactly the chosen box');
  assert.doesNotMatch(review.body, /<li><b>Cabin/);
  assert.match(review.body, /Nothing installs from here/);
  const wrongBoard = await act(`action=offer&release=sparc-pi-1.0.0-pi5&confirm=1&box=${BOX2}`);
  assert.match(decodeURIComponent(wrongBoard.headers.location), /Different board/);
  const sent = await act(`action=offer&release=sparc-pi-1.0.0-pi5&confirm=1&box=${BOX}`);
  assert.match(decodeURIComponent(sent.headers.location), /Offered to 1 box/);
  const again = await act(`action=offer&release=sparc-pi-1.0.0-pi5&confirm=1&box=${BOX}`);
  assert.match(decodeURIComponent(again.headers.location), /already has an open offer/);

  const reply = (await poll(t.handler, check())).body;
  assert.equal(reply.offers.length, 1);
  const offer = reply.offers[0];
  assert.equal(offer.status, 'active');
  assert.equal(JSON.parse(offer.manifest).releaseId, 'sparc-pi-1.0.0-pi5');
  assert.ok(offer.signature);
  assert.deepEqual(Object.keys(offer).sort(), ['manifest', 'offerId', 'releaseId', 'signature', 'status'], 'no URL or command in an offer');
  assert.equal(reply.nextPollSeconds, 300);

  const get = (id, key = KEY) => call(t.handler, { url: '/sparc/admin/ota/download?offer=' + id, headers: { authorization: 'Bearer ' + key } });
  const dl = await get(offer.offerId);
  assert.equal(dl.statusCode, 200);
  assert.deepEqual(dl.body, Buffer.from('package 1.0.0'));
  assert.equal((await get(offer.offerId, KEY2)).statusCode, 404, 'another box can’t download it');
  assert.equal((await get('nope-nope-nope')).statusCode, 404);

  await act('action=pause&release=sparc-pi-1.0.0-pi5');
  assert.equal((await poll(t.handler, check())).body.offers[0].status, 'paused');
  assert.equal((await get(offer.offerId)).statusCode, 404, 'no download while paused');
  await act('action=resume&release=sparc-pi-1.0.0-pi5');
  assert.equal((await poll(t.handler, check())).body.offers[0].status, 'active');
  await act(`action=withdraw-offer&box=${BOX}&offer=${offer.offerId}`);
  assert.equal((await poll(t.handler, check())).body.offers[0].status, 'withdrawn');
  assert.equal((await get(offer.offerId)).statusCode, 404);
  const audit = (await t.store.read(paths.releases)).audit.map(a => a.action);
  assert.deepEqual(audit, ['publish', 'offer', 'pause', 'resume', 'withdraw-offer']);
});

test('requests and pushes: verified owner, new apps only, once per event', async () => {
  const t = setup();
  const cookie = await published(t);
  await poll(t.handler, check({ requests: [{ releaseId: 'sparc-pi-1.0.0-pi5', at: '2026-12-17T14:59:00Z' }] }));
  const page = await call(t.handler, { url: '/sparc/admin/updates', headers: { cookie } });
  assert.match(page.body, /Requests/);
  assert.match(page.body, /Legacy version cb901b6/);
  await admin(t.handler, cookie, '/sparc/admin/updates/action', `action=approve-request&box=${BOX}&release=sparc-pi-1.0.0-pi5`);
  const reply = (await poll(t.handler, check())).body;
  assert.equal(reply.requests['sparc-pi-1.0.0-pi5'], 'approved');
  assert.equal(t.pushes.length, 1, 'only the 0.3.5 phone');
  const note = t.db.notes()[0];
  assert.equal(note.title, 'Your SPARC update is ready');
  assert.equal(t.pushes[0].data.kind, 'software-update');
  assert.equal(t.pushes[0].data.box, BOX);
  assert.equal(t.pushes[0].data.offer, reply.offers[0].offerId);
  assert.equal(Object.keys(t.pushes[0].data).sort().join(), 'box,event,kind,offer', 'a push carries no install instruction');
  await poll(t.handler, check());
  assert.equal(t.pushes.length, 1, 'announced once');
  // Results from the box.
  const offerId = reply.offers[0].offerId;
  const event = (id, outcome, extra = {}) => ({ id, outcome, kind: outcome, offerId, releaseId: 'sparc-pi-1.0.0-pi5', version: '1.0.0',
    at: '2026-12-17T15:00:00Z', reason: null, ...extra });
  const result = await poll(t.handler, check({ events: [event('a'.repeat(16), 'rolled_back', { reason: 'SPARC’s self-check failed', previous: { version: 'legacy' } })] }));
  assert.deepEqual(result.body.acks, ['a'.repeat(16)]);
  assert.equal(t.pushes.length, 2);
  assert.equal(t.db.notes()[1].title, 'SPARC update was undone');
  assert.equal(t.db.notes()[1].level, 'warning');
  await poll(t.handler, check({ events: [event('a'.repeat(16), 'rolled_back')] }));
  assert.equal(t.pushes.length, 2, 'the same result twice pushes once');
  // A rolled-back offer is closed: not listed, not downloadable. Only Offer again brings it back.
  assert.equal(result.body.offers.some(o => o.offerId === offerId), false, 'closed offer not listed');
  const closed = await call(t.handler, { url: '/sparc/admin/ota/download?offer=' + offerId, headers: { authorization: 'Bearer ' + KEY } });
  assert.equal(closed.statusCode, 404);
  // A box no account has linked, or an old app, gets nothing.
  await poll(t.handler, check({ remote: null, events: [event('b'.repeat(16), 'failed')] }));
  assert.equal(t.pushes.length, 2);
  await poll(t.handler, check({ notify: [] }));
  assert.equal(t.pushes.length, 2);
  // Retry after the failure, then success.
  const box = await call(t.handler, { url: `/sparc/admin/updates?box=${BOX}`, headers: { cookie } });
  assert.match(box.body, /Rolled back/);
  assert.match(box.body, /Offer again/);
  const retried = await admin(t.handler, cookie, '/sparc/admin/updates/action', `action=retry&box=${BOX}&release=sparc-pi-1.0.0-pi5`);
  assert.match(decodeURIComponent(retried.headers.location), /Offered again/);
  const fresh = (await poll(t.handler, check())).body.offers.find(o => o.status === 'active');
  assert.notEqual(fresh.offerId, offerId);
  assert.equal(t.db.notes().at(-1).title, 'SPARC update available');
  await poll(t.handler, check({ events: [{ ...event('c'.repeat(16), 'installed'), offerId: fresh.offerId }],
    release: { releaseId: 'sparc-pi-1.0.0-pi5', version: '1.0.0', counter: 1 } }));
  assert.equal(t.db.notes().at(-1).title, 'SPARC updated');
  const withdraw = await admin(t.handler, cookie, '/sparc/admin/updates/action', `action=withdraw-offer&box=${BOX}&offer=${fresh.offerId}`);
  assert.match(decodeURIComponent(withdraw.headers.location), /Already installed/);
  const ids = new Set(t.db.notes().map(n => n.id));
  assert.equal(ids.size, t.db.notes().length, 'every push has its own inbox id');
});

test('an offer is announced once the first updated phone appears', async () => {
  const t = setup();
  const cookie = await published(t);
  await poll(t.handler, check({ notify: [] }));
  await admin(t.handler, cookie, '/sparc/admin/updates/action', `action=offer&release=sparc-pi-1.0.0-pi5&confirm=1&box=${BOX}`);
  await poll(t.handler, check({ notify: [] }));
  assert.equal(t.pushes.length, 0);
  await poll(t.handler, check({ notify: [PHONE_NEW] }));
  assert.equal(t.pushes.length, 1);
  assert.equal(t.db.notes()[0].title, 'SPARC update available');
  await poll(t.handler, check({ notify: [PHONE_NEW] }));
  assert.equal(t.pushes.length, 1);
});

test('pages escape names and show box details', async () => {
  const t = setup();
  const cookie = await published(t);
  const boxes = await t.store.read(paths.boxes);
  boxes.boxes[0].name = 'Garage <script>';
  await t.store.write(paths.boxes, boxes);
  await poll(t.handler, check({ job: { id: '3c1f0a52-6a8e-4c56-9d55-6a1c1f1d0a09', offerId: 'offer-0001', releaseId: 'sparc-pi-1.0.0-pi5',
    phase: 'waiting', detail: 'Waiting for charging to finish' } }));
  const list = await call(t.handler, { url: '/sparc/admin/updates', headers: { cookie } });
  assert.doesNotMatch(list.body, /<script>/);
  assert.match(list.body, /Waiting for charging to finish/);
  assert.match(list.body, /Software Updates/);
  const detail = await call(t.handler, { url: `/sparc/admin/updates?box=${BOX}`, headers: { cookie } });
  assert.match(detail.body, /Raspberry Pi 5/);
  assert.match(detail.body, /SPARC 0\.3\.5 or later/);
  const release = await call(t.handler, { url: '/sparc/admin/updates?release=sparc-pi-1.0.0-pi5', headers: { cookie } });
  assert.match(release.body, /Faster Tesla checks/);
  assert.match(release.body, /Pause rollout/);
  assert.equal((await call(t.handler, { url: '/sparc/admin/updates?release=nope', headers: { cookie } })).statusCode, 404);
  assert.equal((await call(t.handler, { url: '/sparc/admin/updates' })).body.includes('login-card'), true);
});

test('update check input is cleaned', () => {
  const { readPoll } = forTests;
  assert.throws(() => readPoll({ schema: 1, box: { id: BOX2 } }, BOX));
  const clean = readPoll({ schema: 1, box: { id: BOX, board: 'pi4', release: { releaseId: 'x', counter: 1 }, legacyCode: 'x'.repeat(99) },
    notify: ['not-a-uuid', PHONE_NEW], events: [{ id: 'z', outcome: 'installed' }, { id: 'a'.repeat(16), outcome: 'rm -rf' }],
    decisions: [{ offerId: 'offer-0001', decision: 'force' }] }, BOX);
  assert.equal(clean.box.board, null);
  assert.equal(clean.box.release, null);
  assert.equal(clean.box.legacyCode.length, 16);
  assert.deepEqual(clean.notify, [PHONE_NEW]);
  assert.deepEqual(clean.events, []);
  assert.deepEqual(clean.decisions, []);
});
