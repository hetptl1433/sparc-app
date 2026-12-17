// Read the same private reports as SPARC Admin. Billing entries never modify the uploaded report.
import { createHash } from 'node:crypto';
import { sameOrigin, signedIn } from '../lib/admin/auth.mjs';
import { accountsConfigured, listAccounts } from '../lib/admin/accounts.mjs';
import { blobStore, paths } from '../lib/admin/store.mjs';
import { histories, merge } from '../lib/admin/ingest.mjs';
import { analytics, validDay, pricedAnalytics } from '../lib/admin/analytics.mjs';
import { renderAnalytics } from '../lib/admin/analytics-view.mjs';

const uuid = /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
const lower = id => String(id ?? '').toLowerCase();
async function readCost(req) {
  let body = req.body;
  if (body === undefined) {
    body = '';
    for await (const chunk of req) {
      body += chunk;
      if (body.length > 1024) return null;
    }
  }
  return typeof body === 'string' ? new URLSearchParams(body).get('usd') : body?.usd;
}

// An administrator can inspect a single upload independently of any account. Its
// opaque selector never contains the enrollment hash or grants access by itself.
async function previews(store) {
  const entries = (await store.read(paths.pending))?.pending ?? [];
  return entries.filter(p => !p.ignored && p.report?.box?.id === p.id && uuid.test(p.id)).map(p => ({
    token: createHash('sha256').update('preview/' + p.keyHash).digest('hex').slice(0,24),
    title: (p.host || p.name || 'SPARC') + ' · ' + p.id.slice(0,8), entry: p
  }));
}

export function createAnalytics({ openStore = blobStore, env = process.env, now = Date.now, fetchImpl = fetch } = {}) {
  return async function handler(req,res) {
    res.setHeader('Cache-Control','private, no-store');
    res.setHeader('Referrer-Policy','no-referrer');
    res.setHeader('X-Content-Type-Options','nosniff');
    res.setHeader('X-Robots-Tag','noindex, nofollow');
    res.setHeader('Content-Type','text/html; charset=utf-8');
    res.setHeader('Content-Security-Policy',"default-src 'none'; style-src 'self'; script-src 'self'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'");
    const redirect = url => { res.setHeader('Location',url); return res.status(303).end(); };
    if (!signedIn(req.headers.cookie,env,now())) return req.method === 'GET' ? redirect('/sparc/admin') : res.status(401).end();
    const edit = req.method === 'POST';
    if (edit && !sameOrigin(req)) return res.status(403).end();
    if (!edit && req.method !== 'GET') return res.status(405).end();
    const query = new URL(req.url, 'https://sparc.invalid').searchParams;
    const missing = () => res.status(404).send('No matching report. <a href="/sparc/admin/analytics">Choose a user</a>');
    const view = state => res.status(200).send(renderAnalytics(state));
    const period = ['week','month'].includes(query.get('period')) ? query.get('period') : 'night';
    const date = query.get('date');
    try {
      const s = await openStore();
      if (query.has('preview')) {
        if (edit || ['user','box','car'].some(k => query.has(k))) return missing();
        const upload = (await previews(s)).find(p => p.token === query.get('preview'));
        if (!upload) return missing();
        const { entry, token, title } = upload;
        const doc = merge(null,entry.report,entry.lastSeenAt);
        return view({ accounts: [], preview:token, title, doc, pending:true,
          data:await pricedAnalytics(doc,{},date,period,now(),fetchImpl) });
      }
      if (!accountsConfigured(env)) return view({ accounts: [], message: 'Connect Supabase in SPARC Admin to choose a user.' });
      const accounts = await listAccounts(env, fetchImpl);
      const user = accounts.find(a => a.id === query.get('user'));
      if (!user && (edit || query.has('user') || query.has('box') || query.has('car'))) return missing();
      if (!user) return view({ accounts, uploads:await previews(s), message: accounts.length ? 'Choose a user to see their linked boxes.' : 'No accounts yet.' });
      const boxes = (user.boxes ?? []).filter(b => uuid.test(b.deviceId) && uuid.test(b.id));
      const box = query.has('box') ? boxes.find(b => lower(b.deviceId) === query.get('box')) : boxes.length === 1 ? boxes[0] : null;
      if (!box && (edit || query.has('box') || query.has('car'))) return missing();
      if (!box) return view({ accounts, user, boxes, uploads:await previews(s), message: boxes.length ? 'Choose a box to view its reports.' : 'No verified box link for this account.' });
      const id = lower(box.deviceId);
      let entry = (await s.read(paths.boxes))?.boxes?.find(b => b.id === id);
      const pending = !entry;
      let saved;
      if (entry) saved = await s.read(paths.box(id));
      else {
        // Never enroll or combine unapproved uploads. Both hardware and remote link must match.
        const candidates = ((await s.read(paths.pending))?.pending ?? []).filter(p =>
          !p.ignored && p.id === id && p.report?.box?.id === id && lower(p.report.remoteBoxId) === lower(box.id));
        if (candidates.length === 1) {
          entry = candidates[0];
          saved = merge(null, entry.report, entry.lastSeenAt);
        }
      }
      const cars = Object.entries(histories(saved)).filter(([,d]) => d.id === id && lower(d.remoteBoxId) === lower(box.id));
      const selected = query.has('car') ? cars.find(([key]) => key === query.get('car')) : cars[0];
      if (!selected && (edit || query.has('car'))) return missing();
      const state = { accounts, user, boxes, box, cars, pending };
      if (!selected) return view({ ...state, uploads:await previews(s), message: 'No report matches this box and account link yet. Check enrollment and the next departure upload.' });
      const [car, doc] = selected;
      const scope = createHash('sha256').update(JSON.stringify([id, entry.keyHash, lower(box.id), car])).digest('hex');
      const path = 'sparc-admin/v3/api-costs/' + scope + '.json';
      const costs = (await s.read(path)) ?? {};
      if (edit) {
        const data = analytics(doc, costs, date, period, now());
        if (!validDay(date) || period !== 'night' || !data.rows.length || !query.has('car') || !query.has('box')) return missing();
        const usd = await readCost(req);
        if (typeof usd !== 'string' || (usd !== '' && !/^\d{1,5}(?:\.\d{1,6})?$/.test(usd))) return res.status(400).send('Enter a USD amount with up to six decimal places.');
        if (usd === '') delete costs[date];
        else costs[date] = Number(usd);
        await s.write(path, costs);
        return redirect('/sparc/admin/analytics?' + new URLSearchParams({user:user.id,box:id,car,date,period,saved:'1'}));
      }
      const data = await pricedAnalytics(doc,costs,date,period,now(),fetchImpl);
      return view({ ...state, car, doc, data, saved: query.has('saved') });
    } catch {
      return res.status(503).send('Analytics unavailable. Please retry or <a href="/sparc/admin/users">check account access</a>.');
    }
  };
}
export default createAnalytics();
