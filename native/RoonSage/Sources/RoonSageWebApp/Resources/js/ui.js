import { apiGet, apiPost } from './api.js';

export const $ = (sel, root = document) => root.querySelector(sel);
export const $$ = (sel, root = document) => [...root.querySelectorAll(sel)];

export function esc(s) {
  return String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
}

// MARK: messages

let toastTimer;

export function toast(text, { bad = false, action, onAction } = {}) {
  const el = $('#toast');
  el.className = bad ? 'toast bad' : 'toast';
  el.textContent = text;
  if (action) {
    const b = document.createElement('button');
    b.textContent = action;
    b.onclick = () => { el.hidden = true; onAction(); };
    el.append(b);
  }
  el.hidden = false;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => { el.hidden = true; }, bad || action ? 7000 : 3500);
}

export const failed = (e) => toast(e.message || String(e), { bad: true });

/// Runs `work` with the button switched off, and tells what went wrong.
export async function busy(button, work) {
  if (button?.disabled) return undefined;
  if (button) { button.disabled = true; button.classList.add('busy'); }
  try { return await work(); } catch (e) { failed(e); return undefined; } finally {
    if (button) { button.disabled = false; button.classList.remove('busy'); }
  }
}

export const loading = (text = 'Laden…') => `<p class="empty"><span class="spin"></span>${esc(text)}</p>`;
export const empty = (text) => `<p class="empty">${esc(text)}</p>`;
export const problem = (e) => `<p class="empty bad">${esc(e.message || e)}</p>`;

// MARK: sheet

export function openSheet(html) {
  const d = $('#sheet');
  d.innerHTML = `<div class="sheet-body">${html}</div>`;
  if (!d.open) d.showModal();
  d.onclick = (e) => { if (e.target === d || e.target.closest('[data-close]')) d.close(); };
  return d;
}

export const closeSheet = () => $('#sheet').close();

export function ask(question, yes, detail = '') {
  return new Promise((resolve) => {
    const d = openSheet(`<h3>${esc(question)}</h3>${detail ? `<p class="muted">${esc(detail)}</p>` : ''}
      <div class="row end"><button class="btn" data-close>Annuleren</button><button class="btn danger" data-yes>${esc(yes)}</button></div>`);
    let answer = false;
    $('[data-yes]', d).onclick = () => { answer = true; d.close(); };
    d.addEventListener('close', () => resolve(answer), { once: true });
  });
}

// MARK: words

const DAYS = ['maandag', 'dinsdag', 'woensdag', 'donderdag', 'vrijdag', 'zaterdag', 'zondag'];
export const dayNames = DAYS;

/// Dates come as ISO, as SQLite text (UTC) or as seconds.
export function toDate(v) {
  if (v == null || v === '') return null;
  if (typeof v === 'number') return new Date(v * 1000);
  let s = String(v).replace(' ', 'T').replace(/(\.\d{3})\d+/, '$1');
  if (!/(Z|[+-]\d\d:?\d\d)$/.test(s)) s += 'Z';
  const d = new Date(s);
  return Number.isNaN(d.getTime()) ? null : d;
}

export function when(v) {
  const d = toDate(v);
  if (!d) return '';
  const time = d.toLocaleTimeString('nl-NL', { hour: '2-digit', minute: '2-digit' });
  const start = (x) => new Date(x.getFullYear(), x.getMonth(), x.getDate()).getTime();
  const days = Math.round((start(d) - start(new Date())) / 86400000);
  if (days === 0) return `vandaag ${time}`;
  if (days === 1) return `morgen ${time}`;
  if (days === -1) return `gisteren ${time}`;
  if (days > 1 && days < 7) return `${d.toLocaleDateString('nl-NL', { weekday: 'long' })} ${time}`;
  const year = d.getFullYear() === new Date().getFullYear() ? {} : { year: 'numeric' };
  return d.toLocaleDateString('nl-NL', { day: 'numeric', month: 'long', ...year });
}

export function howOften(s) {
  const time = `${String(s.hour ?? 0).padStart(2, '0')}:00`;
  if (s.frequency === 'dayparts') return 'Voor elk dagdeel';
  if (s.frequency === 'weekly') return `Elke ${DAYS[s.weekday] || 'week'} om ${time}`;
  return `Elke dag om ${time}`;
}

export const num = (n) => Number(n || 0).toLocaleString('nl-NL');
export const plural = (n, one, many) => `${num(n)} ${n === 1 ? one : many}`;
export const money = (v) => (v < 0.01 ? 'minder dan 1 cent' : `$${v.toFixed(2)}`.replace('.', ','));

export function duration(tracks) {
  const min = Math.round(tracks.reduce((s, t) => s + (t.duration_ms || 0), 0) / 60000);
  if (!min) return '';
  return min < 60 ? `${min} min` : `${Math.floor(min / 60)} u ${min % 60} min`;
}

// MARK: covers

export const albumKey = (t) => t?.album_key || String(t?.image_key || '').split('|')[0] || '';

export function cover(key, cls = '') {
  const known = key && String(key).startsWith('plex::');
  return `<span class="cover ${cls}">${known ? `<img loading="lazy" alt="" src="/api/art/${encodeURIComponent(key)}">` : ''}</span>`;
}

export function mosaic(tracks, cls = '') {
  const keys = [...new Set(tracks.map(albumKey).filter(k => k.startsWith('plex::')))].slice(0, 4);
  if (keys.length < 4) return cover(keys[0], cls);
  return `<span class="mosaic ${cls}">${keys.map(k => cover(k)).join('')}</span>`;
}

// A cover that isn't there leaves the drawn note.
document.addEventListener('error', (e) => {
  if (e.target instanceof HTMLImageElement && e.target.closest('.cover')) e.target.remove();
}, true);

// MARK: tracks

const GROUPS = { new: ['Nieuw voor je', 'new'], artist: ['Bekende artiest', ''], heard: ['Al eerder gehoord', ''] };
let trackActions = () => [];
export function setTrackActions(fn) { trackActions = fn; }

/// `extra(track)` adds actions of the page the list is on; `mark(track)` a word behind the title.
export function trackList(el, tracks, { numbered = false, extra = () => [], mark = () => '', schedule = null } = {}) {
  el.innerHTML = tracks.map((t, i) => {
    const [group, tone] = GROUPS[t.group] || [];
    const sound = [t.bpm ? `${Math.round(t.bpm)} bpm` : '', t.camelot || ''].filter(Boolean).join(' · ');
    const word = mark(t);
    return `<li class="track" data-i="${i}">
      ${numbered ? `<span class="nr">${i + 1}</span>` : ''}${cover(albumKey(t))}
      <div class="track-main">
        <div class="track-title">${esc(t.title)}${word ? ` <em>${esc(word)}</em>` : ''}</div>
        <div class="track-sub">${esc(t.artist)}${t.album ? ` · ${esc(t.album)}` : ''}</div>
        ${t.reason ? `<div class="track-why">${esc(t.reason)}</div>` : ''}
      </div>
      <div class="track-meta">${group ? `<span class="pill ${tone}">${group}</span>` : ''}${sound ? `<span>${esc(sound)}</span>` : ''}</div>
      <button class="icon heart ${t.favourite ? 'on' : ''}" data-act="heart" aria-pressed="${Boolean(t.favourite)}" aria-label="Favoriet: ${esc(t.title)}"><svg viewBox="0 0 24 24"><path d="M12 20S4 15 4 9.300A4.300 4.300 0 0112 7a4.300 4.300 0 018 2.300C20 15 12 20 12 20z"/></svg></button>
      <button class="icon" data-act="more" aria-label="Meer bij ${esc(t.title)}"><svg viewBox="0 0 24 24"><path d="M5 10a2 2 0 100 4 2 2 0 000-4zm7 0a2 2 0 100 4 2 2 0 000-4zm7 0a2 2 0 100 4 2 2 0 000-4z"/></svg></button>
    </li>`;
  }).join('');
  el.classList.add('tracks');
  el.onclick = (e) => {
    const button = e.target.closest('[data-act]');
    if (!button) return;
    const t = tracks[Number(button.closest('.track').dataset.i)];
    if (button.dataset.act === 'heart') {
      busy(button, async () => {
        const on = !t.favourite;
        await vote(t, on ? 'up' : 'clear', schedule);
        t.favourite = on;
        button.classList.toggle('on', on);
        button.setAttribute('aria-pressed', String(on));
      });
      return;
    }
    const actions = [...extra(t), ...trackActions(t), {
      label: 'Niet meer in mixen', bad: true,
      run: async () => {
        await vote(t, 'down', schedule);
        toast(`${t.title} komt niet meer in je mixen.`, {
          action: 'Ongedaan maken', onAction: () => vote(t, 'clear', schedule).then(() => toast('Teruggezet.'), failed),
        });
      },
    }];
    const d = openSheet(`<div class="sheet-head">${cover(albumKey(t), 'big')}<div><h3>${esc(t.title)}</h3>
      <p class="muted">${esc(t.artist)}<br>${esc(t.album || '')}${t.year ? ` (${t.year})` : ''}</p></div></div>
      <div class="menu">${actions.map((a, i) => `<button data-n="${i}" class="${a.bad ? 'bad' : ''}">${esc(a.label)}</button>`).join('')}
      <button data-close>Sluiten</button></div>`);
    $$('[data-n]', d).forEach((b) => {
      b.onclick = async () => { closeSheet(); try { await actions[Number(b.dataset.n)].run(); } catch (err) { failed(err); } };
    });
  };
}

async function vote(t, value, schedule) {
  const r = await apiPost('/api/feedback', { rating_key: t.rating_key, vote: value, ...(schedule ? { schedule_id: schedule } : {}) });
  if (r.plex_error) toast(`Onthouden, maar Plex deed niet mee: ${r.plex_error}`, { bad: true });
  return r;
}

// MARK: choosing tracks

/// A search field that ends in chosen tracks. Returns { keys(), tracks(), set(tracks) }.
export function trackPicker(el, { label, max = 1 }) {
  let chosen = [], found = [], timer, turn = 0;
  const id = `p${Math.random().toString(36).slice(2, 8)}`;
  el.className = 'picker';
  el.innerHTML = `<label for="${id}">${esc(label)}</label><div class="chosen"></div>
    <input id="${id}" type="search" autocomplete="off" placeholder="Titel of artiest"><ul class="found" hidden></ul>`;
  const input = $('input', el), list = $('.found', el);
  const draw = () => {
    $('.chosen', el).innerHTML = chosen.map((t, i) => `<span class="pick">${cover(albumKey(t))}<span><b>${esc(t.title)}</b><small>${esc(t.artist)}</small></span>
      <button data-i="${i}" aria-label="${esc(t.title)} weghalen">×</button></span>`).join('');
    input.hidden = chosen.length >= max;
  };
  $('.chosen', el).onclick = (e) => {
    const b = e.target.closest('button');
    if (b) { chosen.splice(Number(b.dataset.i), 1); draw(); input.focus(); }
  };
  input.oninput = () => {
    clearTimeout(timer);
    const q = input.value.trim(), mine = ++turn;
    if (q.length < 2) { list.hidden = true; return; }
    timer = setTimeout(async () => {
      try {
        const rows = await apiGet(`/api/library/search?q=${encodeURIComponent(q)}&limit=8`);
        if (mine !== turn) return;
        found = rows.filter(t => !chosen.some(c => c.rating_key === t.rating_key));
        list.innerHTML = found.map((t, i) => `<li><button type="button" data-i="${i}">${cover(albumKey(t))}<span><b>${esc(t.title)}</b><small>${esc(t.artist)} · ${esc(t.album)}</small></span></button></li>`).join('')
          || '<li class="empty">Niets gevonden.</li>';
        list.hidden = false;
      } catch (e) { failed(e); }
    }, 220);
  };
  list.onclick = (e) => {
    const b = e.target.closest('button');
    if (!b) return;
    chosen.push(found[Number(b.dataset.i)]);
    input.value = ''; list.hidden = true; turn += 1;
    draw();
  };
  return { keys: () => chosen.map(t => t.rating_key), tracks: () => chosen, set: (tracks) => { chosen = [...tracks]; draw(); } };
}

/// Buttons of which one is on. Calls `change(value)`.
export function segments(el, items, value, change) {
  el.className = 'segments';
  el.innerHTML = items.map(([v, text]) => `<button type="button" data-v="${v}" aria-pressed="${v === value}">${esc(text)}</button>`).join('');
  const choose = (v) => { $$('button', el).forEach(b => b.setAttribute('aria-pressed', String(b.dataset.v === v))); change(v); };
  el.onclick = (e) => { const b = e.target.closest('button'); if (b) choose(b.dataset.v); };
  return choose;
}

/// The course of the energy through a mix, as a small filled line.
export function energyLine(tracks) {
  const v = tracks.map(t => t.energy).filter(e => typeof e === 'number');
  if (v.length < 4) return '';
  const x = (i) => (i / (v.length - 1)) * 600, y = (e) => 58 - e * 52;
  const line = v.map((e, i) => `${i ? 'L' : 'M'}${x(i).toFixed(1)} ${y(e).toFixed(1)}`).join('');
  return `<figure class="energy"><figcaption>Energie, van het eerste tot het laatste nummer</figcaption>
    <svg viewBox="0 0 600 60" preserveAspectRatio="none" role="img" aria-label="Verloop van de energie">
    <path class="fill" d="${line}L600 60L0 60Z"/><path class="line" d="${line}" vector-effect="non-scaling-stroke"/></svg></figure>`;
}
