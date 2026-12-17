// Sign-in for SPARC Admin: one username and password from Vercel's environment, and a signed cookie.
// The cookie key comes from the password, so changing the password signs every browser out.
import { createHash, createHmac, randomBytes, timingSafeEqual } from 'node:crypto';

const COOKIE = 'sparc_admin';
const DAYS = 30;
const sha = value => createHash('sha256').update(String(value)).digest();
const same = (a, b) => timingSafeEqual(sha(a), sha(b));

export const configured = env => typeof env.SPARC_ADMIN_PASSWORD === 'string' && env.SPARC_ADMIN_PASSWORD.length > 0;
const username = env => (env.SPARC_ADMIN_USER || 'sparc').trim().toLowerCase();

export function passwordMatches(user, password, env) {
  if (!configured(env) || typeof user !== 'string' || typeof password !== 'string') return false;
  if (user.length > 64 || password.length > 256) return false;
  // Both checks always run, so a wrong username takes as long as a wrong password.
  const userOK = same(user.trim().toLowerCase(), username(env));
  const passOK = same(password, env.SPARC_ADMIN_PASSWORD);
  return userOK && passOK;
}

const key = env => sha('sparc-admin-session-v1\0' + env.SPARC_ADMIN_PASSWORD);
const sign = (payload, env) => createHmac('sha256', key(env)).update(payload).digest('base64url');

export function sessionCookie(env, now = Date.now()) {
  const payload = (now + DAYS * 86_400_000) + '.' + randomBytes(9).toString('base64url');
  return `${COOKIE}=${payload}.${sign(payload, env)}; Path=/sparc/admin; HttpOnly; Secure; SameSite=Strict; Max-Age=${DAYS * 86_400}`;
}
export const signOutCookie = `${COOKIE}=; Path=/sparc/admin; HttpOnly; Secure; SameSite=Strict; Max-Age=0`;

export function signedIn(cookieHeader, env, now = Date.now()) {
  if (!configured(env) || typeof cookieHeader !== 'string') return false;
  const raw = cookieHeader.split(';').map(part => part.trim()).find(part => part.startsWith(COOKIE + '='));
  const match = raw && /^sparc_admin=(\d{13})\.([A-Za-z0-9_-]{12})\.([A-Za-z0-9_-]{43})$/.exec(raw);
  if (!match) return false;
  const expires = Number(match[1]);
  if (!(expires > now && expires <= now + DAYS * 86_400_000 + 60_000)) return false;
  return same(match[3], sign(match[1] + '.' + match[2], env));
}

// Forms post only from this site: SameSite=Strict already drops the cookie elsewhere; this is a second lock.
export function sameOrigin(req) {
  const site = req.headers['sec-fetch-site'];
  if (site) return site === 'same-origin';
  const origin = req.headers.origin;
  if (!origin) return true;
  try {
    return new URL(origin).host === req.headers.host;
  } catch {
    return false;
  }
}

// Boxes send a random key of their own. Only its hash is kept.
export const keyHash = value => createHash('sha256').update('sparc-box-key\0' + value).digest('hex');
export function boxKey(header) {
  if (typeof header !== 'string') return null;
  const match = /^Bearer ([A-Za-z0-9_-]{32,128})$/.exec(header);
  return match ? match[1] : null;
}
