import { send } from './api.js';
import { t } from './i18n.js';

/// Reads a stream of events until it ends. An `error` event, or an end without `complete`, is thrown.
/// `lost` on the error: the connection went away, the server may still be at work.
export async function streamSSE(path, body, handlers) {
  const res = await send(path, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Accept: 'text/event-stream' },
    body: JSON.stringify(body),
  });
  const reader = res.body.getReader();
  const decoder = new TextDecoder();
  let buffer = '';
  let complete = false;
  while (true) {
    const { value, done } = await reader.read().catch(() => { throw Object.assign(new Error(t('sse.lost')), { lost: true }); });
    if (done) break;
    buffer += decoder.decode(value, { stream: true });
    let end;
    while ((end = buffer.indexOf('\n\n')) !== -1) {
      const lines = buffer.slice(0, end).split('\n');
      buffer = buffer.slice(end + 2);
      const event = lines.find(l => l.startsWith('event:'))?.slice(6).trim() || 'message';
      const text = lines.filter(l => l.startsWith('data:')).map(l => l.slice(5).trim()).join('');
      if (!text) continue;
      const data = JSON.parse(text);
      if (event === 'error') throw new Error(data.message || t('sse.failed'));
      if (event === 'complete') complete = true;
      handlers[event]?.(data);
    }
  }
  if (!complete) throw Object.assign(new Error(t('sse.stopped')), { lost: true });
}
