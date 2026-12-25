import { apiGet, apiPost, apiDelete, toast } from './api.js';
import { streamSSE } from './sse.js';
import { getSelectedZoneId } from './roon.js';

let lastResult = null;
let lastTracks = [];

function escapeHtml(s) {
  return String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
}

export function prefillPrompt(text) {
  const box = document.getElementById('mix-prompt');
  if (box) box.value = text;
}

function drawEnergyCurve(tracks) {
  const canvas = document.getElementById('energy-canvas');
  if (!canvas) return;
  const ctx = canvas.getContext('2d');
  const w = canvas.width;
  const h = canvas.height;
  ctx.clearRect(0, 0, w, h);
  const vals = tracks.map(t => (typeof t.energy === 'number' ? t.energy : 0.5));
  if (vals.length < 2) return;

  ctx.strokeStyle = '#2f2f3c';
  ctx.lineWidth = 1;
  for (const frac of [0.25, 0.5, 0.75]) {
    ctx.beginPath();
    ctx.moveTo(0, h * frac);
    ctx.lineTo(w, h * frac);
    ctx.stroke();
  }

  ctx.strokeStyle = '#e5a00d';
  ctx.lineWidth = 2.5;
  ctx.beginPath();
  vals.forEach((v, i) => {
    const x = (i / (vals.length - 1)) * (w - 20) + 10;
    const y = h - 10 - v * (h - 20);
    if (i === 0) ctx.moveTo(x, y);
    else ctx.lineTo(x, y);
  });
  ctx.stroke();
}

function renderTracks(tracks, reasons = {}) {
  lastTracks = tracks;
  const container = document.getElementById('res-tracks');
  if (!container) return;
  container.innerHTML = tracks.map((t, i) => {
    const r = t.reason || reasons[t.rating_key] || '';
    const pills = [
      t.bpm ? `<span class="pill">${Math.round(t.bpm)} bpm</span>` : '',
      t.camelot ? `<span class="pill gold">${escapeHtml(t.camelot)}</span>` : '',
      typeof t.energy === 'number' ? `<span class="pill">E ${Math.round(t.energy * 100)}%</span>` : '',
      t.group ? `<span class="pill ok">${escapeHtml(t.group)}</span>` : '',
      typeof t.taste === 'number' ? `<span class="pill">Smaak ${Math.round(t.taste * 100)}%</span>` : '',
    ].join('');
    return `
      <div class="track-row">
        <div class="track-main">
          <div class="track-title">${i + 1}. ${escapeHtml(t.artist)} — ${escapeHtml(t.title)}</div>
          <div class="track-sub">${escapeHtml(t.album || '')}${r ? ` · ${escapeHtml(r)}` : ''}</div>
        </div>
        <div class="track-pills">
          ${pills}
          <button class="icon-btn" data-vote="up" data-key="${escapeHtml(t.rating_key)}" title="Duim omhoog">👍</button>
          <button class="icon-btn" data-vote="down" data-key="${escapeHtml(t.rating_key)}" title="Niet meer">👎</button>
        </div>
      </div>`;
  }).join('');

  container.querySelectorAll('[data-vote]').forEach(btn => {
    btn.addEventListener('click', async () => {
      try {
        await apiPost('/api/feedback', { rating_key: btn.dataset.key, vote: btn.dataset.vote });
        toast(btn.dataset.vote === 'up' ? 'Gewaardeerd!' : 'Wordt voortaan vermeden.');
      } catch (e) { toast(e.message); }
    });
  });
  drawEnergyCurve(tracks);
}

async function runStream(path, payload) {
  const prog = document.getElementById('mix-progress');
  const fill = document.getElementById('mix-progress-fill');
  const text = document.getElementById('mix-progress-text');
  const resCard = document.getElementById('mix-result');
  prog.classList.remove('hidden');
  resCard.classList.remove('hidden');
  fill.style.width = '18%';
  text.textContent = 'Starten...';
  lastTracks = [];
  const reasons = {};

  try {
    await streamSSE(path, payload, {
      progress: (d) => {
        text.textContent = d.message || d.step;
        if (d.step === 'fetching') fill.style.width = '30%';
        if (d.step === 'curating') fill.style.width = '65%';
      },
      narrative: (d) => {
        document.getElementById('res-title').textContent = d.playlist_title || 'RoonSage Mix';
        document.getElementById('res-narrative').textContent = d.narrative || '';
        Object.assign(reasons, d.track_reasons || {});
        fill.style.width = '85%';
      },
      tracks: (d) => {
        lastTracks = lastTracks.concat(d.batch || []);
        renderTracks(lastTracks, reasons);
      },
      complete: (d) => {
        lastResult = d;
        fill.style.width = '100%';
        text.textContent = `Klaar (${d.track_count} nummers)`;
        const cost = typeof d.estimated_cost === 'number' ? ` · $${d.estimated_cost.toFixed(4)}` : '';
        document.getElementById('res-cost').textContent = `${d.token_count || 0} tokens${cost}`;
        setTimeout(() => prog.classList.add('hidden'), 1200);
        loadHistory();
      },
      error: (d) => {
        toast(`Fout: ${d.message}`);
        prog.classList.add('hidden');
      },
    });
  } catch (e) {
    toast(`Fout: ${e.message}`);
    prog.classList.add('hidden');
  }
}

export async function loadHistory() {
  const el = document.getElementById('results-history');
  if (!el) return;
  try {
    const data = await apiGet('/api/results?limit=15');
    const rows = data.results || [];
    el.innerHTML = rows.map(r => `
      <div class="list-item">
        <div>
          <strong>${escapeHtml(r.title)}</strong>
          <div class="muted">${escapeHtml(r.subtitle || '')}</div>
        </div>
        <div class="row gap">
          <button class="btn" data-open-result="${escapeHtml(r.id)}">Open</button>
          <button class="icon-btn" data-del-result="${escapeHtml(r.id)}">🗑</button>
        </div>
      </div>`).join('') || '<div class="muted">Nog geen opgeslagen mixen.</div>';

    el.querySelectorAll('[data-open-result]').forEach(btn => {
      btn.addEventListener('click', async () => {
        const detail = await apiGet(`/api/results/${encodeURIComponent(btn.dataset.openResult)}`);
        const tracks = JSON.parse(detail.snapshotJSON || detail.snapshot_json || '[]');
        document.getElementById('mix-result').classList.remove('hidden');
        document.getElementById('res-title').textContent = detail.title;
        document.getElementById('res-narrative').textContent = detail.prompt || '';
        renderTracks(tracks);
        lastResult = { playlist_title: detail.title, narrative: detail.prompt || '' };
      });
    });
    el.querySelectorAll('[data-del-result]').forEach(btn => {
      btn.addEventListener('click', async () => {
        await apiDelete(`/api/results/${encodeURIComponent(btn.dataset.delResult)}`);
        loadHistory();
      });
    });
  } catch (_) {}
}

export function initMixesTab() {
  document.querySelectorAll('.mode-pill').forEach(btn => {
    btn.addEventListener('click', () => {
      document.querySelectorAll('.mode-pill').forEach(b => b.classList.toggle('active', b === btn));
      const m = btn.dataset.mode;
      document.getElementById('mix-prompt-card').classList.toggle('hidden', m !== 'prompt');
      document.getElementById('mix-journey-card').classList.toggle('hidden', m !== 'journey');
      document.getElementById('mix-albums-card').classList.toggle('hidden', m !== 'albums');
    });
  });

  document.getElementById('btn-generate')?.addEventListener('click', () => {
    const prompt = document.getElementById('mix-prompt').value.trim();
    runStream('/api/generate/stream', {
      prompt: prompt || 'Verrassende mix passend bij het moment',
      track_count: Number(document.getElementById('mix-count').value) || 25,
      seasonal: document.getElementById('mix-seasonal').value,
      energy_arc: document.getElementById('mix-arc').value,
    });
  });

  document.getElementById('btn-journey')?.addEventListener('click', () => {
    runStream('/api/journey/stream', {
      start_key: document.getElementById('journey-start').value.trim(),
      end_key: document.getElementById('journey-end').value.trim(),
      track_count: Number(document.getElementById('journey-count').value) || 20,
    });
  });

  document.getElementById('btn-album-rec')?.addEventListener('click', async () => {
    const prompt = document.getElementById('album-prompt').value.trim();
    const out = document.getElementById('album-rec-results');
    out.innerHTML = '<div class="muted">Bezig...</div>';
    try {
      const data = await apiPost('/api/recommend/generate', { prompt, count: 6 });
      out.innerHTML = (data.albums || []).map(a => `
        <div class="album-card">
          <strong>${escapeHtml(a.album)}</strong>
          <div class="muted">${escapeHtml(a.artist)}${a.year ? ` (${a.year})` : ''}</div>
          ${a.reason ? `<div class="mt-sm muted">${escapeHtml(a.reason)}</div>` : ''}
        </div>`).join('') || '<div class="muted">Geen albums gevonden.</div>';
    } catch (e) { toast(e.message); }
  });

  document.getElementById('btn-save-playlist')?.addEventListener('click', async () => {
    if (!lastTracks.length) return;
    try {
      const title = document.getElementById('res-title').textContent || 'RoonSage Mix';
      const narrative = document.getElementById('res-narrative').textContent || '';
      const res = await apiPost('/api/playlist', {
        title, narrative, track_keys: lastTracks.map(t => t.rating_key),
      });
      toast(res.roon?.written ? 'Opgeslagen in Plex + Roon M3U8!' : 'Playlist opgeslagen!');
    } catch (e) { toast(e.message); }
  });

  document.getElementById('btn-play-result')?.addEventListener('click', async () => {
    const zoneId = getSelectedZoneId();
    const title = lastResult?.playlist_title || document.getElementById('res-title').textContent;
    if (!zoneId || !title) return toast('Kies eerst een Roon zone.');
    try {
      await apiPost('/api/roon/play', { zone_id: zoneId, title });
      toast(`Start "${title}" op Roon`);
    } catch (e) { toast(e.message); }
  });

  apiGet('/api/listening/ideas').then(d => {
    const chips = document.getElementById('mix-ideas');
    const items = [...(d.lately || []).slice(0, 4), ...(d.genres || []).slice(0, 3)];
    if (chips && items.length) {
      chips.innerHTML = items.map(x => `<button class="chip-btn" type="button">${escapeHtml(x)}</button>`).join('');
      chips.querySelectorAll('button').forEach(b => {
        b.addEventListener('click', () => prefillPrompt(`Muziek rondom ${b.textContent}`));
      });
    }
  }).catch(() => {});

  loadHistory();
}
