// A made-up RoonSage server for photographing and trying the iPhone app: no real library, no AI, nothing is changed.
// Use: node app-demo.mjs   (http://127.0.0.1:4175; the app takes it with the launch argument -library_import_url)
import http from 'node:http';
import { deflateSync, crc32 } from 'node:zlib';
import { readFile } from 'node:fs/promises';
import * as demo from './demo.mjs';

const port = Number(process.env.PORT || 4175);
const fixtures = demo.demoFixtures(JSON.parse(await readFile(new URL('./fixtures.json', import.meta.url), 'utf8')));
const tracks = fixtures['POST /api/sonic/search'].tracks;
const wait = (ms) => new Promise((ok) => setTimeout(ok, ms));
const runs = new Map();

/// iOS cannot draw the SVG covers of the web page, so this makes a PNG: two colours out of the name, and a circle.
function cover(name, size = 240) {
  let h = 7;
  for (const c of name) h = (h * 31 + c.charCodeAt(0)) >>> 0;
  const a = [h & 255, (h >> 8) & 255, (h >> 16) & 255], b = [(h >> 5) & 255, (h >> 13) & 255, (h >> 3) & 255];
  const raw = Buffer.alloc(size * (size * 3 + 1));
  for (let y = 0, i = 0; y < size; y++) {
    raw[i++] = 0;
    for (let x = 0; x < size; x++) {
      const inside = (x - size * 0.6) ** 2 + (y - size * 0.45) ** 2 < (size * (0.2 + (h % 20) / 100)) ** 2;
      const t = (x + y) / (2 * size);
      for (let k = 0; k < 3; k++) raw[i++] = inside ? 255 - a[k] : a[k] * (1 - t) + b[k] * t;
    }
  }
  const chunk = (type, data) => {
    const body = Buffer.concat([Buffer.from(type), data]), out = Buffer.alloc(body.length + 8);
    out.writeUInt32BE(data.length, 0); body.copy(out, 4); out.writeUInt32BE(crc32(body), body.length + 4);
    return out;
  };
  const head = Buffer.alloc(13);
  head.writeUInt32BE(size, 0); head.writeUInt32BE(size, 4); head.set([8, 2, 0, 0, 0], 8);
  return Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), chunk('IHDR', head), chunk('IDAT', deflateSync(raw)), chunk('IEND', Buffer.alloc(0))]);
}

async function makeMix(res, key) {
  const run = { state: 'running', step: 'fetching', result_id: null, message: null };
  if (key) runs.set(key, run);
  res.writeHead(200, { 'Content-Type': 'text/event-stream' });
  const say = (event, data) => res.write(`event: ${event}\ndata: ${JSON.stringify(data)}\n\n`);
  say('estimate', { low_s: 60, high_s: 120 });
  for (const step of ['fetching', 'searching', 'ai_working', 'matching', 'narrative']) {
    run.step = step;
    say('progress', { step });
    await wait(step === 'ai_working' ? 5000 : 1200);
  }
  say('narrative', { playlist_title: 'Slow Sunday Light', narrative: 'Brushed drums and open windows, then a little more sun with every song.', ai: true, note: null, track_reasons: {} });
  for (let i = 0; i < tracks.length; i += 5) say('tracks', { batch: tracks.slice(i, i + 5), index: i });
  Object.assign(run, { state: 'done', result_id: 'mix-0' });
  say('complete', { result_id: 'mix-0', track_count: tracks.length });
  res.end();
}

http.createServer(async (req, res) => {
  const url = new URL(req.url, 'http://x'), p = url.pathname;
  const json = (body, status = 200) => { res.writeHead(status, { 'Content-Type': 'application/json' }); res.end(JSON.stringify(body)); };
  let text = '';
  for await (const part of req) text += part;
  let body = {};
  try { body = JSON.parse(text || '{}'); } catch { /* not JSON: nothing to read */ }
  if (p.startsWith('/api/art/')) { res.writeHead(200, { 'Content-Type': 'image/png' }); return res.end(cover(decodeURIComponent(p))); }
  if (p === '/api/auth/verify') return json({ ok: true });
  if (p === '/api/generate/stream') return makeMix(res, body.run_key);
  if (p === '/api/mix/status') return json(runs.get(url.searchParams.get('run')) ?? { state: 'unknown' });
  if (p === '/api/sonic/scenes/mix') return json({ tracks });
  if (p === '/api/playlist') return json({ success: true, playlist_id: '1', error: null, plex: { saved: true }, roon: { written: true } });
  if (req.method !== 'GET') return json({ ok: true, accepted: true });
  const known = fixtures[p] ?? fixtures[Object.keys(fixtures).find(k => k.endsWith('/*') && p.startsWith(k.slice(0, -1)))];
  return known === undefined ? json({ error: `not in the demo: ${p}` }, 404) : json(known);
}).listen(port, '127.0.0.1', () => console.log(`http://127.0.0.1:${port}`));
