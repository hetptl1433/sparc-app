// SPARC Admin at /sparc/admin: a signed-in dashboard of every box's status and logs, the SPARC accounts
// (Users) and notifications to them, plus the upload endpoint boxes report to (POST /sparc/admin/report).
// Software Updates (/sparc/admin/updates) keeps signed releases and offers them to boxes; boxes check in at
// POST /sparc/admin/ota/poll and download at GET /sparc/admin/ota/download (lib/admin/ota.mjs).
// See lib/admin/*.
import { boxKey, keyHash, passwordMatches, sameOrigin, sessionCookie, signOutCookie, signedIn, configured } from '../lib/admin/auth.mjs';
import { MAX_BODY, histories, merge, readReport } from '../lib/admin/ingest.mjs';
import { blobStore, paths } from '../lib/admin/store.mjs';
import { renderDashboard, renderLogin, renderNight, renderUsers } from '../lib/admin/render.mjs';
import { accountsConfigured, claimedOwnersOf, cleanNote, listAccounts, newProblems, notify, verifiedOwnersOf } from '../lib/admin/accounts.mjs';
import { chargingAlert } from '../lib/admin/charging-alert.mjs';
import { pushConfigured } from '../lib/admin/apns.mjs';
import { MAX_BUNDLE, Refused, act, boxView, download, poll, publish, releaseKeys } from '../lib/admin/ota.mjs';
import { renderBoxUpdates, renderRelease, renderUpdates } from '../lib/admin/ota-view.mjs';

const MAX_PENDING = 20;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const AUTO_EVERY = 6 * 3_600_000; // at most one automatic alert per box in this long
const FLASH = ['sent', 'pushed', 'error', 'saved'];

function secure(res, html) {
  res.setHeader('Cache-Control', 'private, no-store');
  res.setHeader('X-Content-Type-Options', 'nosniff');
  res.setHeader('Referrer-Policy', 'no-referrer');
  res.setHeader('X-Robots-Tag', 'noindex, nofollow');
  if (html) {
    res.setHeader('Content-Type', 'text/html; charset=utf-8');
    res.setHeader('Content-Security-Policy', "default-src 'none'; style-src 'self'; script-src 'self'; connect-src 'self'; img-src 'self' data:; form-action 'self'; base-uri 'none'; frame-ancestors 'none'");
  }
}
const route = req => {
  const url = new URL(req.url, 'https://sparc.invalid');
  const fromPath = url.pathname.match(/^\/sparc\/admin\/?(.*)$/);
  return { name: (fromPath ? fromPath[1] : url.searchParams.get('route') ?? '').replace(/\/+$/, ''), query: url.searchParams };
};
async function body(req, limit = MAX_BODY) {
  if (req.body !== undefined) {
    if (Buffer.isBuffer(req.body)) return req.body.toString('utf8');
    return typeof req.body === 'string' ? req.body : req.body;
  }
  const chunks = [];
  let size = 0;
  for await (const chunk of req) {
    size += chunk.length;
    if (size > limit) throw new RangeError('too large');
    chunks.push(chunk);
  }
  return Buffer.concat(chunks).toString('utf8');
}
const form = raw => (typeof raw === 'string' ? Object.fromEntries(new URLSearchParams(raw)) : raw ?? {});
const json = raw => (typeof raw === 'string' ? JSON.parse(raw) : raw);
const redirect = (res, to, cookie) => {
  if (cookie) res.setHeader('Set-Cookie', cookie);
  res.setHeader('Location', to);
  return res.status(303).end();
};
// Where a form goes back to: a SPARC Admin page only, with the result flag swapped in.
function backTo(raw, flash) {
  const base = 'https://sparc.invalid';
  let url = null;
  try {
    if (typeof raw === 'string' && raw.startsWith('/sparc/admin')) url = new URL(raw, base);
  } catch { /* not a URL */ }
  if (!url || url.origin !== base || !/^\/sparc\/admin(?:\/|$)/.test(url.pathname)) url = new URL('/sparc/admin/users', base);
  for (const k of FLASH) url.searchParams.delete(k);
  for (const [k, v] of Object.entries(flash)) url.searchParams.set(k, String(v));
  return url.pathname + url.search + url.hash;
}
const flashOf = query => (query.get('sent') ? { sent: true, pushed: Number(query.get('pushed')) || 0 }
  : query.get('error') ? { error: true } : query.get('saved') ? { saved: true } : null);
const within = (promise, ms) => new Promise((resolve, reject) => {
  const timer = setTimeout(() => reject(new Error('timed out')), ms);
  promise.then(v => { clearTimeout(timer); resolve(v); }, e => { clearTimeout(timer); reject(e); });
});

export function createHandler({ openStore = blobStore, now = Date.now, env = process.env, pause = ms => new Promise(r => setTimeout(r, ms)), fetchImpl = fetch, deliver } = {}) {
  let storePromise;
  const store = () => (storePromise ??= openStore());

  async function boxes(s) {
    return (await s.read(paths.boxes))?.boxes ?? [];
  }
  const settings = async s => ({ autoNotify: false, ...((await s.read(paths.settings)) ?? {}) });

  // The box page's owners, verified (the box linked to them) and claimed (only an iPhone says so). null (not set
  // up, or Supabase didn't answer) shows nothing; it never breaks the page.
  async function ownersFor(boxId, link) {
    if (!accountsConfigured(env)) return null;
    try {
      const accounts = await within(listAccounts(env, fetchImpl), 4000);
      return { verified: verifiedOwnersOf(accounts, boxId, link ?? null), claimed: claimedOwnersOf(accounts, boxId) };
    } catch {
      return null;
    }
  }

  // A report brought new problems: tell the box's verified owners once, at most every 6 hours, when that's turned
  // on. Never an account that only claims the box through its iPhone. Never throws, never writes: it only marks
  // `doc` (saved with the report's one write).
  async function autoAlert(s, boxId, saved, parsed, doc, at) {
    try {
      if (!saved || !accountsConfigured(env)) return;
      const problems = newProblems(saved, parsed);
      if (!problems.length) return;
      const last = Date.parse(saved.autoNotifiedAt ?? '');
      if (Number.isFinite(last) && now() - last < AUTO_EVERY) return;
      if (!(await settings(s)).autoNotify) return;
      const owners = verifiedOwnersOf(await within(listAccounts(env, fetchImpl), 5000), boxId, parsed.remoteBoxId ?? null);
      const [first] = problems;
      const note = cleanNote({ title: first.title, body: (first.body ?? '') + (problems.length > 1 ? ` (+${problems.length - 1} more)` : ''), level: first.level });
      if (!owners.length || !note) return;
      const sent = await within(Promise.allSettled(owners.map(o => notify(env, { userId: o.id, boxDevice: boxId, ...note, source: 'auto' }, fetchImpl))), 8000);
      if (sent.some(r => r.status === 'fulfilled')) doc.autoNotifiedAt = at;
    } catch { /* the report still saves */ }
  }

  async function report(req, res, isAlert = false) {
    const key = boxKey(req.headers.authorization);
    if (!key) return res.status(401).json({ error: 'Box key required.' });
    if (!/^application\/json(?:\s*;|$)/i.test(req.headers['content-type'] ?? '')) return res.status(415).json({ error: 'JSON required.' });
    let parsed;
    try {
      const raw = await body(req);
      if ((typeof raw === 'string' ? raw.length : JSON.stringify(raw ?? null).length) > MAX_BODY) return res.status(413).json({ error: 'Too large.' });
      parsed = isAlert ? json(raw) : readReport(json(raw), now());
    } catch {
      return res.status(400).json({ error: 'Invalid report.' });
    }
    const hash = keyHash(key);
    const at = new Date(now()).toISOString();
    try {
      const s = await store();
      const known = (await boxes(s)).find(b => b.keyHash === hash);
      if (isAlert) {
        if (!known) return res.status(403).json({ accepted: false });
        const status = await chargingAlert(env, parsed, known.id, now(), fetchImpl, deliver);
        return res.status(status).json({ accepted: status === 200 });
      }
      if (known && known.id === parsed.box.id) {
        const saved = await s.read(paths.box(known.id));
        const doc = merge(saved, parsed, at);
        if (doc !== saved) {
          const previous = histories(saved)[parsed.carId];
          if (doc.carId === parsed.carId && doc.deadline === (parsed.deadline ?? undefined)) {
            await autoAlert(s, known.id, previous, parsed, doc, at);
          }
          await s.write(paths.box(known.id), doc);
        }
        return res.status(200).json(parsed.deadline
          ? { saved: true, savedDeadline: parsed.deadline, carId: parsed.carId } : { saved: true });
      }
      if (known) return res.status(403).json({ error: 'This key belongs to another box.' });
      // A new box waits until it is added in SPARC Admin. Write only when something worth showing changed.
      const pending = (await s.read(paths.pending))?.pending ?? [];
      const entry = pending.find(p => p.keyHash === hash);
      const fresh = { keyHash: hash, id: parsed.box.id, name: parsed.box.name, host: parsed.box.host,
        firstSeenAt: entry?.firstSeenAt ?? at, lastSeenAt: at, ignored: entry?.ignored ?? false, report: parsed };
      const stale = !entry || entry.name !== fresh.name || now() - Date.parse(entry.lastSeenAt) > 6 * 3_600_000;
      if (stale && (entry || pending.length < MAX_PENDING)) {
        await s.write(paths.pending, { pending: [fresh, ...pending.filter(p => p.keyHash !== hash)] });
      }
      return res.status(202).json({ saved: false, waiting: 'Add this box in SPARC Admin.' });
    } catch {
      return res.status(503).json({ error: 'Storage unavailable.' });
    }
  }

  async function boxAction(req, res) {
    const input = form(await body(req));
    const s = await store();
    const list = await boxes(s);
    const pending = (await s.read(paths.pending))?.pending ?? [];
    const at = new Date(now()).toISOString();
    if (input.action === 'approve' || input.action === 'ignore') {
      const entry = pending.find(p => p.keyHash === input.key);
      if (!entry) return redirect(res, '/sparc/admin');
      if (input.action === 'ignore') {
        await s.write(paths.pending, { pending: pending.map(p => (p === entry ? { ...p, ignored: true } : p)) });
        return redirect(res, '/sparc/admin');
      }
      const name = entry.name && entry.name !== 'SPARC' ? entry.name : entry.host || 'SPARC';
      const kept = list.filter(b => b.id !== entry.id);
      await s.write(paths.boxes, { boxes: [...kept, { id: entry.id, name, keyHash: entry.keyHash, addedAt: at }] });
      // The report that asked to join becomes the box's first page.
      if (entry.report) await s.write(paths.box(entry.id), merge(null, entry.report, entry.lastSeenAt));
      await s.write(paths.pending, { pending: pending.filter(p => p.keyHash !== entry.keyHash && p.id !== entry.id) });
      return redirect(res, '/sparc/admin?box=' + entry.id);
    }
    const target = list.find(b => b.id === input.id);
    if (!target) return redirect(res, '/sparc/admin');
    if (input.action === 'rename') {
      const name = String(input.name ?? '').replace(/[\u0000-\u001f\u007f]/g, '').trim().slice(0, 60);
      if (name) await s.write(paths.boxes, { boxes: list.map(b => (b.id === target.id ? { ...b, name } : b)) });
      return redirect(res, '/sparc/admin?box=' + target.id);
    }
    if (input.action === 'remove') {
      await s.write(paths.boxes, { boxes: list.filter(b => b.id !== target.id) });
      await s.remove(paths.box(target.id));
      return redirect(res, '/sparc/admin');
    }
    return redirect(res, '/sparc/admin');
  }

  async function notifyAction(req, res) {
    const input = form(await body(req));
    const user = String(input.user ?? '').toLowerCase();
    const box = String(input.box ?? '').toLowerCase();
    const note = cleanNote(input);
    if (!note || !UUID.test(user) || !accountsConfigured(env)) return redirect(res, backTo(input.back, { error: 1 }));
    try {
      const result = await notify(env, { userId: user, boxDevice: UUID.test(box) ? box : null, ...note, source: 'admin' }, fetchImpl);
      return redirect(res, backTo(input.back, { sent: 1, pushed: result.pushed }));
    } catch {
      return redirect(res, backTo(input.back, { error: 1 }));
    }
  }

  // A box's update check and download, with its own key. Only boxes added in SPARC Admin get an answer.
  async function knownBox(req, res) {
    const key = boxKey(req.headers.authorization);
    if (!key) { res.status(401).json({ error: 'Box key required.' }); return null; }
    const hash = keyHash(key);
    const known = (await boxes(await store())).find(b => b.keyHash === hash);
    if (!known) { res.status(403).json({ error: 'Add this box in SPARC Admin first.' }); return null; }
    return known;
  }

  async function otaPoll(req, res) {
    if (!/^application\/json(?:\s*;|$)/i.test(req.headers['content-type'] ?? '')) return res.status(415).json({ error: 'JSON required.' });
    let input;
    try {
      input = json(await body(req));
    } catch {
      return res.status(400).json({ error: 'Invalid update check.' });
    }
    try {
      const known = await knownBox(req, res);
      if (!known) return undefined;
      const reply = await poll(await store(), input, known, { env, now: now(), fetchImpl, deliver, within,
        pushReady: accountsConfigured(env) && pushConfigured(env) });
      return res.status(200).json(reply);
    } catch (error) {
      if (error instanceof Refused) return res.status(400).json({ error: error.message });
      return res.status(503).json({ error: 'Storage unavailable.' });
    }
  }

  async function otaDownload(req, res, query) {
    try {
      const known = await knownBox(req, res);
      if (!known) return undefined;
      const bytes = await download(await store(), query.get('offer'), known, now());
      if (!bytes) return res.status(404).json({ error: 'No such offer.' });
      res.setHeader('Content-Type', 'application/octet-stream');
      res.setHeader('Content-Length', String(bytes.length));
      return res.status(200).send(bytes);
    } catch {
      return res.status(503).json({ error: 'Storage unavailable.' });
    }
  }

  async function updatesPage(s, list, query) {
    const t = now();
    const views = new Map(await Promise.all(list.map(async b => [b.id, await boxView(s, b.id, t)])));
    const releases = (await s.read(paths.releases))?.releases ?? [];
    const flash = query.get('done') ? { done: query.get('done').slice(0, 80) } : query.get('error') ? { error: query.get('error').slice(0, 200) } : null;
    const releaseId = query.get('release');
    if (releaseId) {
      const release = releases.find(r => r.releaseId === releaseId);
      if (!release) return null;
      const review = query.get('review') === '1' ? query.getAll('box') : null;
      return renderRelease({ boxes: list, views, release, now: t, flash, review });
    }
    const boxId = query.get('box');
    if (boxId) {
      const current = list.find(b => b.id === boxId);
      if (!current) return null;
      const owners = await ownersFor(current.id, views.get(current.id)?.state?.box?.remoteBoxId);
      return renderBoxUpdates({ boxes: list, current, view: views.get(current.id), owners, now: t, flash });
    }
    return renderUpdates({ boxes: list, views, releases, now: t, flash, keysReady: releaseKeys(env).size > 0 });
  }

  async function updatesAction(req, res) {
    const raw = await body(req);
    const params = typeof raw === 'string' ? new URLSearchParams(raw) : new URLSearchParams(Object.entries(raw ?? {}).flatMap(
      ([k, v]) => (Array.isArray(v) ? v.map(x => [k, x]) : [[k, v]])));
    const input = Object.fromEntries(params);
    const back = input.release && ['pause', 'resume', 'withdraw-release', 'offer'].includes(input.action)
      ? '/sparc/admin/updates?release=' + encodeURIComponent(input.release)
      : input.box ? '/sparc/admin/updates?box=' + encodeURIComponent(input.box) : '/sparc/admin/updates';
    const sep = back.includes('?') ? '&' : '?';
    try {
      const done = await act(await store(), input, params.getAll('box'), now());
      return redirect(res, back + sep + 'done=' + encodeURIComponent(done));
    } catch (error) {
      const message = error instanceof Refused ? error.message : 'Couldn’t save. Try again.';
      return redirect(res, back + sep + 'error=' + encodeURIComponent(message));
    }
  }

  async function updatesUpload(req, res) {
    try {
      const release = await publish(await store(), await body(req, MAX_BUNDLE), env, now());
      return res.status(200).json({ ok: true, releaseId: release.releaseId, url: '/sparc/admin/updates?release=' + encodeURIComponent(release.releaseId) });
    } catch (error) {
      if (error instanceof RangeError) return res.status(413).json({ error: 'That file is too large.' });
      return res.status(error instanceof Refused ? 400 : 503).json({ error: error instanceof Refused ? error.message : 'Couldn’t save. Try again.' });
    }
  }

  async function usersPage(s, list, query) {
    const ready = accountsConfigured(env);
    let accountError;
    const [prefs, accounts] = await Promise.all([
      settings(s),
      ready ? listAccounts(env, fetchImpl).catch(error => {
        // Never expose server responses, request headers or account data in logs or HTML.
        accountError = [401, 403, 404].includes(error?.status) ? error.status
          : error?.name === 'TimeoutError' ? 'timeout' : 'unavailable';
        console.warn('SPARC account lookup failed', accountError);
        return null;
      }) : Promise.resolve(null),
    ]);
    return renderUsers({ boxes: list, accounts, accountError, configured: ready, push: pushConfigured(env), autoNotify: prefs.autoNotify === true, flash: flashOf(query), now: now() });
  }

  return async function handler(req, res) {
    const { name, query } = route(req);
    const method = req.method;
    secure(res, !['report', 'charging-alert', 'box.json', 'ota/poll', 'ota/download', 'updates/upload'].includes(name));
    if (name === 'ota/poll') {
      if (method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).end(); }
      return otaPoll(req, res);
    }
    if (name === 'ota/download') {
      if (method !== 'GET') { res.setHeader('Allow', 'GET'); return res.status(405).end(); }
      return otaDownload(req, res, query);
    }

    if (name === 'report' || name === 'charging-alert') {
      if (method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).end(); }
      return report(req, res, name === 'charging-alert');
    }
    if (name === 'login') {
      if (method !== 'POST') return redirect(res, '/sparc/admin');
      if (!sameOrigin(req)) return res.status(403).send('Sign in from SPARC Admin.');
      const input = form(await body(req).catch(() => ''));
      if (passwordMatches(input.user, input.password, env)) return redirect(res, '/sparc/admin', sessionCookie(env, now()));
      await pause(900); // slows guessing
      return res.status(401).send(renderLogin({ error: true, unconfigured: !configured(env) }));
    }
    if (name === 'logout') return redirect(res, '/sparc/admin', signOutCookie);

    if (!signedIn(req.headers.cookie, env, now())) {
      if (name === 'box.json' || method !== 'GET') return res.status(401).send('Sign in first.');
      return res.status(200).send(renderLogin({ unconfigured: !configured(env) }));
    }
    try {
      if (name === 'updates/action' || name === 'updates/upload') {
        if (method !== 'POST' || !sameOrigin(req)) return res.status(403).send('Use SPARC Admin.');
        return name === 'updates/upload' ? await updatesUpload(req, res) : await updatesAction(req, res);
      }
      if (name === 'boxes' || name === 'notify' || name === 'settings') {
        if (method !== 'POST' || !sameOrigin(req)) return res.status(403).send('Use SPARC Admin.');
        if (name === 'notify') return await notifyAction(req, res);
        if (name === 'settings') {
          const input = form(await body(req));
          await (await store()).write(paths.settings, { autoNotify: input.autoNotify === '1' || input.autoNotify === 'on' });
          return redirect(res, '/sparc/admin/users?saved=1');
        }
        return await boxAction(req, res);
      }
      if (method !== 'GET') { res.setHeader('Allow', 'GET'); return res.status(405).end(); }
      const s = await store();
      const list = await boxes(s);
      if (name === 'users') return res.status(200).send(await usersPage(s, list, query));
      if (name === 'updates') {
        const html = await updatesPage(s, list, query);
        return html ? res.status(200).send(html) : res.status(404).send('Not found.');
      }
      const requested = query.get('box');
      const current = list.find(b => b.id === requested) ?? list[0] ?? null;
      if (requested && current?.id !== requested) return res.status(404).send('No such box.');
      const saved = current ? await s.read(paths.box(current.id)) : null;
      const cars = histories(saved);
      const car = query.get('car') ?? saved?.carId ?? 'legacy';
      const doc = Object.hasOwn(cars, car) ? cars[car] : null;
      if (query.has('car') && !doc) return res.status(404).send('No such car.');
      if (name === 'box.json') {
        if (!current || !UUID.test(current.id)) return res.status(404).send('No such box.');
        res.setHeader('Content-Type', 'application/json; charset=utf-8');
        res.setHeader('Content-Disposition', `attachment; filename="sparc-${current.id.slice(0, 8)}.json"`);
        return res.status(200).send(JSON.stringify(doc, null, 2));
      }
      if (name !== '') return redirect(res, '/sparc/admin');
      const night = query.get('night');
      // Asked of Supabase while Blob reads, so it adds no wait of its own.
      const owners = current && !night ? ownersFor(current.id, saved?.remoteBoxId) : Promise.resolve(null);
      const pending = ((await s.read(paths.pending))?.pending ?? []).filter(p => !p.ignored);

      if (current && doc && night && /^\d{4}-\d\d-\d\d$/.test(night)) {
        return res.status(200).send(renderNight({ boxes: list, current, doc, night, now: now() }));
      }
      const tab = query.get('tab') === 'system' ? 'system' : 'activity';
      return res.status(200).send(renderDashboard({ boxes: list, pending, current, doc, cars, tab, now: now(),
        owners: await owners, push: pushConfigured(env), flash: flashOf(query) }));
    } catch {
      return res.status(503).send('SPARC Admin could not load its data. Try again in a minute.');
    }
  };
}

export default createHandler();
