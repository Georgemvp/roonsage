// Serves the bundled web page with made-up answers, so the browser tests need no Mac, no Roon and no library.
// PROXY=http://127.0.0.1:5767 takes the answers of a running server instead (reads only); RECORD=file writes them down.
import http from 'node:http';
import { readFile, writeFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import path from 'node:path';

const here = path.dirname(fileURLToPath(import.meta.url));
const root = process.env.WEBROOT || path.join(here, '../RoonSage/Sources/RoonSageWebApp/Resources');
const port = Number(process.env.PORT || 4173), proxy = process.env.PROXY;
const TYPES = { '.html': 'text/html', '.css': 'text/css', '.js': 'text/javascript', '.svg': 'image/svg+xml', '.png': 'image/png', '.woff2': 'font/woff2', '.webmanifest': 'application/manifest+json' };
const PIXEL = '<svg xmlns="http://www.w3.org/2000/svg" width="8" height="8"><rect width="8" height="8" fill="#6a5acd"/></svg>';
const made = proxy ? {} : JSON.parse(await readFile(path.join(here, 'fixtures.json'), 'utf8'));
// DEMO=1 is the library in the README pictures.
const demo = process.env.DEMO === '1' ? await import('./demo.mjs') : null;
const fixtures = demo ? demo.demoFixtures(made) : made;
const seen = {};
let state = fresh();

function fresh() { return { streams: new Set(), posts: [], missing: [], gets: {}, down: 0, token: null, zones: structuredClone(fixtures['/api/roon/now'] || null) }; }
const json = (res, body, status = 200) => { res.writeHead(status, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' }); res.end(JSON.stringify(body)); };
const bodyOf = async (req) => { let s = ''; for await (const c of req) s += c; try { return JSON.parse(s || '{}'); } catch { return {}; } };

/// What a test asks of this server itself.
async function control(req, res, url) {
  const what = url.pathname.slice('/__test/'.length);
  if (what === 'reset') { state.streams.forEach(s => s.end()); state = fresh(); }
  else if (what === 'down') state.down = Number(url.searchParams.get('n') || 0);
  else if (what === 'token') state.token = url.searchParams.get('v') || null;
  else if (what === 'track') {
    const now = state.zones.zones[0];
    Object.assign(now, { title: url.searchParams.get('title'), rating_key: 'plex::next', position: 0 });
    state.streams.forEach(s => s.write(`event: roon_now\ndata: ${JSON.stringify(state.zones)}\n\n`));
  }
  else if (what === 'clear') {
    // Nothing plays in the zone any more.
    const now = state.zones.zones[0];
    for (const k of ['title', 'artist', 'album', 'rating_key']) delete now[k];
    state.streams.forEach(s => s.write(`event: roon_now\ndata: ${JSON.stringify(state.zones)}\n\n`));
  }
  json(res, { posts: state.posts, missing: state.missing, gets: state.gets, streams: state.streams.size });
}

http.createServer(async (req, res) => {
  const url = new URL(req.url, 'http://x'), p = url.pathname;
  try {
    if (p.startsWith('/__test/')) return await control(req, res, url);
    if (!p.startsWith('/api/')) {
      const file = path.join(root, p === '/' ? 'index.html' : path.normalize(p));
      if (!file.startsWith(path.resolve(root))) throw new Error('outside');
      const data = await readFile(file);
      res.writeHead(200, { 'Content-Type': TYPES[path.extname(file)] || 'application/octet-stream', 'Cache-Control': 'no-cache' });
      return res.end(data);
    }
    if (state.token && req.headers['x-roonsage-token'] !== state.token && !p.startsWith('/api/auth/')) { res.writeHead(401); return res.end('unauthorized'); }
    if (p === '/api/auth/verify') {
      const key = String(req.headers['x-roonsage-token'] || '');
      const ok = !state.token || key === state.token;
      // An unapproved key is answered the way the real server does: pending, with the code the owner sees.
      return ok ? json(res, { ok }) : json(res, { error: 'unauthorized; awaiting approval', pending: key.length > 0, code: key.slice(-6).toUpperCase() }, 401);
    }
    if (p === '/api/auth/session' && req.method === 'POST') {
      const ok = !state.token || req.headers['x-roonsage-token'] === state.token;
      return json(res, { ok }, ok ? 200 : 401);
    }
    if (p === '/api/auth/logout' && req.method === 'POST') {
      return json(res, { ok: true }, 200);
    }
    if (p === '/api/auth/redeem' && req.method === 'POST') {
      const b = await bodyOf(req);
      const ok = b.ticket === 'good-ticket';
      return json(res, ok ? { ok: true, token: 'minted-device-tok' } : { error: 'invalid' }, ok ? 200 : 401);
    }
    if (p === '/api/geocode' && req.method === 'GET') {
      const q = (url.searchParams.get('q') || '').trim();
      return json(res, { results: q ? [{ name: 'Amsterdam', admin1: 'North Holland', country: 'Netherlands', lat: 52.3676, lon: 4.9041 }] : [] });
    }
    if (req.method !== 'GET') {
      state.posts.push({ method: req.method, path: p, body: await bodyOf(req) });
      if (p === '/api/roon/control' && state.zones) {
        const z = state.zones.zones[0];
        z.state = z.state === 'playing' ? 'paused' : 'playing';
      }
      const answer = fixtures[`POST ${p}`];
      return proxy ? json(res, { detail: 'reads only' }, 409) : json(res, answer ?? { ok: true });
    }
    state.gets[p] = (state.gets[p] || 0) + 1;
    if (proxy) {
      if (p === '/api/events') return json(res, { detail: 'not passed on' }, 503);
      const r = await fetch(proxy + req.url), data = Buffer.from(await r.arrayBuffer()), type = r.headers.get('content-type') || '';
      if (type.includes('json')) seen[p] = JSON.parse(data);
      if (process.env.RECORD) await writeFile(process.env.RECORD, JSON.stringify(seen));
      res.writeHead(r.status, { 'Content-Type': type });
      return res.end(data);
    }
    if (p === '/api/events') {
      res.writeHead(200, { 'Content-Type': 'text/event-stream', 'Cache-Control': 'no-store' });
      res.write(`event: roon_now\ndata: ${JSON.stringify(state.zones)}\n\n`);
      state.streams.add(res);
      return req.on('close', () => state.streams.delete(res));
    }
    if (p.startsWith('/api/art/')) { res.writeHead(200, { 'Content-Type': 'image/svg+xml' }); return res.end(demo ? demo.demoCover(decodeURIComponent(p)) : PIXEL); }
    if (state.down > 0 && p.startsWith('/api/roon')) { state.down -= 1; return req.socket.destroy(); }
    if (p === '/api/roon/now') return json(res, state.zones);
    if (p === '/api/roon') {
      const all = structuredClone(fixtures[p]);
      all.zones.forEach((z, i) => { z.state = state.zones.zones[i].state; });
      return json(res, all);
    }
    if (p === '/api/config' && !proxy) {
      // The server's version is the one index.html is stamped with, as on the real server; a test that upgrades the page changes both.
      const page = await readFile(path.join(root, 'index.html'), 'utf8');
      return json(res, { ...fixtures[p], version: /\?v=(\d+\.\d+\.\d+)/.exec(page)?.[1] ?? fixtures[p]?.version });
    }
    const known = fixtures[p] ?? fixtures[Object.keys(fixtures).find(k => k.endsWith('/*') && p.startsWith(k.slice(0, -1)))];
    if (known === undefined) state.missing.push(p);
    return known === undefined ? json(res, { detail: `no fixture for ${p}` }, 404) : json(res, known);
  } catch { res.writeHead(404); res.end('not found'); }
}).listen(port, '127.0.0.1', () => console.log(`http://127.0.0.1:${port}`));
