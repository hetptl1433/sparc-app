// Private storage for SPARC Admin in Vercel Blob. Reads are by exact name (no list calls), and an upload
// writes one file, because Blob counts each write and list as an "advanced" operation.
const ROOT = 'sparc-admin/v3/';
export const paths = {
  boxes: ROOT + 'boxes.json',
  pending: ROOT + 'pending.json',
  settings: ROOT + 'settings.json', // { autoNotify }
  box: id => ROOT + 'box/' + id + '.json',
  // Software updates (lib/admin/ota.mjs). Each file has one writer: SPARC Admin's pages write releases and offers,
  // a box's own update check writes its state, so a box and an admin never overwrite each other.
  releases: ROOT + 'ota/releases.json',
  archive: id => ROOT + 'ota/archive/' + id + '.tar.xz', // written once, never replaced
  offers: id => ROOT + 'ota/offers/' + id + '.json',
  updateState: id => ROOT + 'ota/box/' + id + '.json',
};

export async function blobStore() {
  const { get, put, del } = await import('@vercel/blob');
  return {
    async read(path) {
      const entry = await get(path, { access: 'private', useCache: false });
      return entry?.statusCode === 200 ? new Response(entry.stream).json() : null;
    },
    async write(path, value) {
      await put(path, JSON.stringify(value), {
        access: 'private', allowOverwrite: true, addRandomSuffix: false, contentType: 'application/json',
      });
    },
    async remove(path) {
      await del(path).catch(() => {});
    },
    async readBytes(path) {
      const entry = await get(path, { access: 'private', useCache: false });
      return entry?.statusCode === 200 ? Buffer.from(await new Response(entry.stream).arrayBuffer()) : null;
    },
    async writeOnce(path, bytes) {
      await put(path, bytes, {
        access: 'private', allowOverwrite: false, addRandomSuffix: false, contentType: 'application/octet-stream',
      });
    },
  };
}

// For tests and the local preview.
export function memoryStore(seed = {}) {
  const data = new Map(Object.entries(seed).map(([k, v]) => [k, JSON.stringify(v)]));
  return {
    data,
    writes: 0,
    async read(path) { return data.has(path) ? JSON.parse(data.get(path)) : null; },
    async write(path, value) { this.writes += 1; data.set(path, JSON.stringify(value)); },
    async remove(path) { data.delete(path); },
    async readBytes(path) { return data.has(path) ? Buffer.from(data.get(path), 'base64') : null; },
    async writeOnce(path, bytes) {
      if (data.has(path)) throw new Error('exists');
      this.writes += 1;
      data.set(path, Buffer.from(bytes).toString('base64'));
    },
  };
}
