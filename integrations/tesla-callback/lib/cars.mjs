import { matchesSecret } from './diagnostics.mjs';

const IOAN = { id: 'ioan', name: 'Ioan’s Tesla', uploadKeyEnv: 'SPARC_UPLOAD_KEY' };
const ID = /^[a-z0-9][a-z0-9-]{0,47}$/;
const NAME = /^[^\u0000-\u001f\u007f]{1,80}$/u;
const KEY_ENV = /^SPARC_UPLOAD_KEY(?:_[A-Z][A-Z0-9_]{0,39})?$/;
const UPLOAD_KEY = /^[A-Za-z0-9_-]{43,128}$/;

export function configuredCars(env) {
  const configs = env.SPARC_DIAGNOSTICS_CARS === undefined ? [IOAN] : JSON.parse(env.SPARC_DIAGNOSTICS_CARS);
  if (!Array.isArray(configs) || configs.length === 0) throw new Error('Configure at least one SPARC car.');
  const ids = new Set();
  const keyEnvs = new Set();
  const keys = new Set();
  return configs.map(config => {
    const { id, name, uploadKeyEnv } = config ?? {};
    const usable = typeof id === 'string' && ID.test(id) && typeof name === 'string' && NAME.test(name)
      && name === name.trim() && typeof uploadKeyEnv === 'string' && KEY_ENV.test(uploadKeyEnv);
    if (!usable || ids.has(id) || keyEnvs.has(uploadKeyEnv)) throw new Error('Invalid SPARC car configuration.');
    const key = env[uploadKeyEnv];
    if (key !== undefined && (!UPLOAD_KEY.test(key) || keys.has(key) || matchesSecret(key, env.SPARC_ADMIN_PASSWORD))) {
      throw new Error('Each SPARC car needs a distinct upload key.');
    }
    ids.add(id);
    keyEnvs.add(uploadKeyEnv);
    if (key !== undefined) keys.add(key);
    return { id, name, key };
  });
}

export function carForUpload(header, cars) {
  if (typeof header !== 'string' || !header.startsWith('Bearer ')) return undefined;
  const key = header.slice(7);
  return cars.find(car => matchesSecret(key, car.key));
}
