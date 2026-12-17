// Apple Push Notification service, token-based (a .p8 key from the Apple Developer account).
// Needs APNS_KEY (the .p8 file's text), APNS_KEY_ID and APNS_TEAM_ID in Vercel. Without them notifications
// are still saved and show inside the app; they just don't buzz the iPhone.
import { createPrivateKey, sign } from 'node:crypto';
import { connect } from 'node:http2';

const TOPIC = 'com.hetpatel.sparc';
let cached = null; // { jwt, at, keyId }

export const pushConfigured = env => !!(env.APNS_KEY && /^[A-Z0-9]{10}$/.test(env.APNS_KEY_ID ?? '') && /^[A-Z0-9]{10}$/.test(env.APNS_TEAM_ID ?? ''));

const b64url = value => Buffer.from(value).toString('base64url');

export function providerToken(env, now = Date.now()) {
  // Apple accepts a token for an hour and refuses ones refreshed more often than every 20 minutes.
  if (cached && cached.keyId === env.APNS_KEY_ID && now - cached.at < 40 * 60_000) return cached.jwt;
  const header = b64url(JSON.stringify({ alg: 'ES256', kid: env.APNS_KEY_ID }));
  const claims = b64url(JSON.stringify({ iss: env.APNS_TEAM_ID, iat: Math.floor(now / 1000) }));
  const key = createPrivateKey(env.APNS_KEY.replace(/\\n/g, '\n'));
  const signature = sign('sha256', Buffer.from(header + '.' + claims), { key, dsaEncoding: 'ieee-p1363' });
  const jwt = header + '.' + claims + '.' + b64url(signature);
  cached = { jwt, at: now, keyId: env.APNS_KEY_ID };
  return jwt;
}

/** 'sent', 'gone' (token no longer valid), 'skipped' (not set up) or 'failed'. */
export async function sendPush(env, { token, sandbox, title, body, level, expires, data }) {
  if (!pushConfigured(env) || !/^[0-9a-f]{64,200}$/.test(token ?? '')) return 'skipped';
  const payload = JSON.stringify({
    aps: { alert: { title, ...(body ? { body } : {}) }, sound: 'default', 'interruption-level': level === 'warning' ? 'time-sensitive' : 'active' },
    // What the app opens on a tap. It never acts on it: it asks the box again first.
    sparc: data ?? { kind: 'notification' },
  });
  const host = sandbox ? 'https://api.sandbox.push.apple.com' : 'https://api.push.apple.com';
  return new Promise(resolve => {
    let done = false;
    const finish = value => { if (!done) { done = true; client.close(); resolve(value); } };
    const client = connect(host);
    client.on('error', () => finish('failed'));
    client.setTimeout(8000, () => { client.destroy(); finish('failed'); });
    let request;
    try {
      request = client.request({
        ':method': 'POST', ':path': '/3/device/' + token, authorization: 'bearer ' + providerToken(env),
        ...(expires === undefined ? {} : { 'apns-expiration': String(expires) }),
        'apns-topic': TOPIC, 'apns-push-type': 'alert', 'apns-priority': '10', 'content-type': 'application/json',
      });
    } catch {
      return finish('failed');
    }
    let status = 0, reply = '';
    request.on('response', h => { status = h[':status']; });
    request.on('data', chunk => { reply += chunk; });
    request.on('end', () => {
      if (status === 200) return finish('sent');
      const reason = (() => { try { return JSON.parse(reply).reason; } catch { return ''; } })();
      finish(status === 410 || reason === 'BadDeviceToken' || reason === 'Unregistered' ? 'gone' : 'failed');
    });
    request.on('error', () => finish('failed'));
    request.end(payload);
  });
}
