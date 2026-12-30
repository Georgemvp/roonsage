import { authHeaders } from './api.js';

// One open stream that says when something in Roon changed, instead of asking every few seconds.
// Read with fetch, because an EventSource can't send the access token.

const SILENCE = 75_000;            // the server says something at least every 30 seconds
let stream = null, live = false, retry = 0, again = null, heard = 0, onNow = () => {};

export const isLive = () => live;

function close() {
  clearTimeout(again);
  stream?.abort();
  stream = null;
  live = false;
}

async function open() {
  clearTimeout(again);
  // A hidden tab holds none of the few connections a browser allows per server.
  if (stream || document.hidden) return;
  const mine = new AbortController();
  stream = mine;
  try {
    const res = await fetch('/api/events?only=now', {
      headers: authHeaders({ Accept: 'text/event-stream' }), cache: 'no-store', signal: mine.signal,
    });
    if (!res.ok || !res.body) throw new Error(String(res.status));
    const reader = res.body.getReader(), decoder = new TextDecoder();
    let buffer = '';
    live = true;
    heard = performance.now();
    for (;;) {
      const { value, done } = await reader.read();
      if (done) break;
      retry = 0;
      heard = performance.now();
      buffer += decoder.decode(value, { stream: true });
      let end;
      while ((end = buffer.indexOf('\n\n')) !== -1) {
        if (/^event: ?roon_now$/m.test(buffer.slice(0, end))) onNow();
        buffer = buffer.slice(end + 2);
      }
    }
  } catch (_) { /* tried again below; until then the page asks by itself */ }
  if (stream !== mine) return;
  stream = null;
  live = false;
  retry += 1;
  again = setTimeout(open, Math.min(60_000, 2000 * 2 ** Math.min(retry, 5)));
}

export function startLive(fn) {
  onNow = fn;
  open();
  document.addEventListener('visibilitychange', () => { if (document.hidden) close(); else { retry = 0; open(); } });
  window.addEventListener('pagehide', close);
  window.addEventListener('pageshow', (e) => { if (e.persisted) open(); });
  setInterval(() => { if (live && performance.now() - heard > SILENCE) { close(); open(); } }, 15_000);
}
