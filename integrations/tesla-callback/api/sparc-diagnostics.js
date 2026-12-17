import { adminAuthorized, comedPrices, compare, chicagoDate, localTime, parseStamp, readReport,
  shiftDay, validDay } from '../lib/diagnostics.mjs';
import { renderAdmin, timerForNight } from '../lib/admin.mjs';
import { carForUpload, configuredCars } from '../lib/cars.mjs';

const ROOT = 'sparc-diagnostics/v2/cars/';
const LEGACY_ROOT = 'sparc-diagnostics/v1/';
const MAX_BODY = 900_000;
const key = (prefix, night, cutoff) => prefix + night + '/' + parseStamp(cutoff) + '.json';
const headers = res => {
  res.setHeader('Cache-Control', 'private, no-store');
  res.setHeader('Content-Security-Policy', "default-src 'none'; style-src 'self'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'");
  res.setHeader('X-Content-Type-Options', 'nosniff');
  res.setHeader('Referrer-Policy', 'no-referrer');
  res.setHeader('X-Robots-Tag', 'noindex, nofollow');
};

async function storage(carID) {
  const { list, get, put } = await import('@vercel/blob');
  const root = ROOT + carID + '/';
  // The original console served Ioan's single stick. Existing reports keep their original dates.
  const roots = carID === 'ioan' ? [root, LEGACY_ROOT] : [root];

  async function paths(prefix) {
    const names = [];
    let cursor;
    do {
      const page = await list({ prefix, cursor, limit: 250 });
      names.push(...page.blobs.map(blob => blob.pathname.slice(prefix.length)));
      cursor = page.hasMore ? page.cursor : undefined;
    } while (cursor);
    return names;
  }

  return {
    put: (night, cutoff, saved) => put(key(root, night, cutoff), JSON.stringify(saved), {
      access: 'private', allowOverwrite: true, addRandomSuffix: false, contentType: 'application/json',
    }),
    get: async (night, cutoff) => {
      for (const prefix of roots) {
        const entry = await get(key(prefix, night, cutoff), { access: 'private', useCache: false });
        if (entry?.statusCode === 200) return new Response(entry.stream).json();
      }
      return null;
    },
    departures: async night => {
      const files = (await Promise.all(roots.map(prefix => paths(prefix + night + '/')))).flat();
      return [...new Set(files.filter(file => /^\d{13}\.json$/.test(file)))]
        .map(file => new Date(Number(file.slice(0, -5))).toISOString()).sort().reverse();
    },
    nights: async latest => {
      const current = latest.slice(0, 7);
      const previous = shiftDay(current + '-01', -1).slice(0, 7);
      const months = await Promise.all(roots.flatMap(prefix => [current, previous]
        .map(month => paths(prefix + month).then(files => files.map(file => month + file)))));
      return [...new Set(months.flat().map(file => file.split('/')[0]).filter(validDay))].sort().reverse();
    },
  };
}

export function createHandler({ openStore = storage, fetchPrice = fetch, now = Date.now, env = process.env } = {}) {
  return async function handler(req, res) {
    headers(res);
    const method = req.method;
    if (method === 'POST') {
      let car;
      try {
        car = carForUpload(req.headers.authorization, configuredCars(env));
      } catch {
        return res.status(503).json({ error: 'Car enrollment is unavailable.' });
      }
      if (!car) return res.status(401).json({ error: 'Upload authorization required.' });
      if (!/^application\/json(?:\s*;|$)/i.test(req.headers['content-type'] ?? ''))
        return res.status(415).json({ error: 'JSON is required.' });
      let report;
      try {
        const bytes = Buffer.isBuffer(req.body) ? req.body : Buffer.from(typeof req.body === 'string' ? req.body : JSON.stringify(req.body ?? null));
        if (bytes.length > MAX_BODY) return res.status(413).json({ error: 'Report too large.' });
        report = readReport(JSON.parse(bytes), now());
      } catch {
        return res.status(400).json({ error: 'Invalid report.' });
      }
      try {
        const store = await openStore(car.id);
        // The same persisted departure can be acknowledged again after a dropped response.
        const existing = await store.get(report.night, report.to);
        if (!existing) await store.put(report.night, report.to, { report, receivedAt: new Date(now()).toISOString() });
        return res.status(200).json({ savedNight: report.night, savedDeadline: report.to });
      } catch {
        return res.status(503).json({ error: 'Private report storage unavailable.' });
      }
    }
    if (method !== 'GET') {
      res.setHeader('Allow', 'GET, POST');
      return res.status(405).end();
    }
    if (!env.SPARC_ADMIN_PASSWORD) return res.status(503).send('The admin console needs configuration.');
    if (!adminAuthorized(req.headers.authorization, env.SPARC_ADMIN_PASSWORD)) {
      res.setHeader('WWW-Authenticate', 'Basic realm="SPARC Charging Admin", charset="UTF-8"');
      return res.status(401).send('SPARC admin sign-in required.');
    }
    const query = new URL(req.url, 'https://sparc.ipodeskai.com').searchParams;
    const requested = query.get('night'), timer = query.get('timer') ?? '', departure = query.get('departure');
    if (requested !== null && !validDay(requested)) return res.status(400).send('Choose a valid report date.');
    if (timer && !/^\d\d:\d\d$/.test(timer)) return res.status(400).send('Choose a valid time.');
    try {
      const cars = configuredCars(env).map(({ id, name }) => ({ id, name }));
      const carID = query.get('car');
      const car = carID === null ? cars[0] : cars.find(candidate => candidate.id === carID);
      if (!car) return res.status(404).send('This car is unavailable in SPARC Admin.');
      const store = await openStore(car.id);
      const today = chicagoDate(now());
      const nights = await store.nights(today);
      const night = requested ?? nights[0] ?? today;
      const departures = await store.departures(night);
      const cutoff = departures.includes(departure) ? departure : departures[0];
      const saved = cutoff ? await store.get(night, cutoff) : null;
      const report = saved?.report;
      const rates = report ? await comedPrices(report, fetchPrice) : new Map();
      const fixed = timer && report ? timerForNight(report, timer, localTime) : null;
      const result = report ? compare(report, rates, fixed) : null;
      res.setHeader('Content-Type', 'text/html; charset=utf-8');
      return res.status(200).send(renderAdmin({ car, cars, report, result, rates, night, nights, timer, departures,
        timerError: Boolean(report && timer && fixed === null), receivedAt: saved?.receivedAt }));
    } catch {
      return res.status(503).send('The SPARC report could not be loaded. Try again later.');
    }
  };
}

export default createHandler();
