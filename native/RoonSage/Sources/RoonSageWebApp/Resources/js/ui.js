import { apiGet, apiPost } from './api.js';
import { t, locale, lang } from './i18n.js';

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

export const loading = (text = t('common.loading')) => `<p class="empty"><span class="spin"></span>${esc(text)}</p>`;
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
      <div class="row end"><button class="btn" data-close>${esc(t('common.cancel'))}</button><button class="btn danger" data-yes>${esc(yes)}</button></div>`);
    let answer = false;
    $('[data-yes]', d).onclick = () => { answer = true; d.close(); };
    d.addEventListener('close', () => resolve(answer), { once: true });
  });
}

// MARK: words

export const dayNames = () => [0, 1, 2, 3, 4, 5, 6].map(i => t(`day.${i}`));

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
  const loc = locale();
  const time = d.toLocaleTimeString(loc, { hour: '2-digit', minute: '2-digit' });
  const start = (x) => new Date(x.getFullYear(), x.getMonth(), x.getDate()).getTime();
  const days = Math.round((start(d) - start(new Date())) / 86400000);
  if (days === 0) return t('day.today', { time });
  if (days === 1) return t('day.tomorrow', { time });
  if (days === -1) return t('day.yesterday', { time });
  if (days > 1 && days < 7) return `${d.toLocaleDateString(loc, { weekday: 'long' })} ${time}`;
  const year = d.getFullYear() === new Date().getFullYear() ? {} : { year: 'numeric' };
  return d.toLocaleDateString(loc, { day: 'numeric', month: 'long', ...year });
}

export function howOften(s) {
  const time = `${String(s.hour ?? 0).padStart(2, '0')}:00`;
  if (s.frequency === 'dayparts') return t('freq.dayparts');
  if (s.frequency === 'weekly') return t('freq.weekly', { day: dayNames()[s.weekday] || '', time });
  return t('freq.daily', { time });
}

export const num = (n) => Number(n || 0).toLocaleString(locale());
export const plural = (n, one, many) => `${num(n)} ${n === 1 ? one : many}`;
export const money = (v) => {
  if (v < 0.01) return t('common.lessThanCent');
  const s = `$${v.toFixed(2)}`;
  return lang() === 'nl' ? s.replace('.', ',') : s;
};

export function duration(tracks) {
  const min = Math.round(tracks.reduce((s, t) => s + (t.duration_ms || 0), 0) / 60000);
  if (!min) return '';
  return min < 60 ? t('common.min', { m: min }) : t('common.hoursMin', { h: Math.floor(min / 60), m: min % 60 });
}

// MARK: covers

export const albumKey = (t) => t?.album_key || String(t?.image_key || '').split('|')[0] || '';

export function cover(key, cls = '') {
  const known = Boolean(key);
  return `<span class="cover ${cls}">${known ? `<img loading="lazy" alt="" src="/api/art/${encodeURIComponent(key)}">` : ''}</span>`;
}

export function mosaic(tracks, cls = '') {
  const keys = [...new Set(tracks.map(albumKey).filter(Boolean))].slice(0, 4);
  if (keys.length < 4) return cover(keys[0], cls);
  return `<span class="mosaic ${cls}">${keys.map(k => cover(k)).join('')}</span>`;
}

// A cover that isn't there leaves the drawn note.
document.addEventListener('error', (e) => {
  if (e.target instanceof HTMLImageElement && e.target.closest('.cover')) e.target.remove();
}, true);

// MARK: tracks

const GROUP_TONES = { new: 'new', artist: '', heard: '' };
let trackActions = () => [];
export function setTrackActions(fn) { trackActions = fn; }

/// `extra(track)` adds actions of the page the list is on; `mark(track)` a word behind the title.
export function trackList(el, tracks, { numbered = false, extra = () => [], mark = () => '', schedule = null } = {}) {
  el.innerHTML = tracks.map((tr, i) => {
    const tone = GROUP_TONES[tr.group];
    const group = tone !== undefined ? t(`group.${tr.group}`) : '';
    const sound = [tr.bpm ? `${Math.round(tr.bpm)} bpm` : '', tr.camelot || ''].filter(Boolean).join(' · ');
    const word = mark(tr);
    return `<li class="track" data-i="${i}">
      ${numbered ? `<span class="nr">${i + 1}</span>` : ''}${cover(albumKey(tr))}
      <div class="track-main">
        <div class="track-title">${esc(tr.title)}${word ? ` <em>${esc(word)}</em>` : ''}</div>
        <div class="track-sub">${esc(tr.artist)}${tr.album ? ` · ${esc(tr.album)}` : ''}</div>
        ${tr.reason ? `<div class="track-why">${esc(tr.reason)}</div>` : ''}
      </div>
      <div class="track-meta">${group ? `<span class="pill ${tone}">${esc(group)}</span>` : ''}${sound ? `<span>${esc(sound)}</span>` : ''}</div>
      <button class="icon heart ${tr.favourite ? 'on' : ''}" data-act="heart" aria-pressed="${Boolean(tr.favourite)}" aria-label="${esc(t('common.favFor', { title: tr.title }))}"><svg viewBox="0 0 24 24"><path d="M12 20S4 15 4 9.300A4.300 4.300 0 0112 7a4.300 4.300 0 018 2.300C20 15 12 20 12 20z"/></svg></button>
      <button class="icon" data-act="more" aria-label="${esc(t('common.moreFor', { title: tr.title }))}"><svg viewBox="0 0 24 24"><path d="M5 10a2 2 0 100 4 2 2 0 000-4zm7 0a2 2 0 100 4 2 2 0 000-4zm7 0a2 2 0 100 4 2 2 0 000-4z"/></svg></button>
    </li>`;
  }).join('');
  el.classList.add('tracks');
  el.onclick = (e) => {
    const button = e.target.closest('[data-act]');
    if (!button) return;
    const tr = tracks[Number(button.closest('.track').dataset.i)];
    if (button.dataset.act === 'heart') {
      busy(button, async () => {
        const on = !tr.favourite;
        await vote(tr, on ? 'up' : 'clear', schedule);
        tr.favourite = on;
        button.classList.toggle('on', on);
        button.setAttribute('aria-pressed', String(on));
      });
      return;
    }
    const actions = [...extra(tr), ...trackActions(tr), {
      label: t('track.ban'), bad: true,
      run: async () => {
        await vote(tr, 'down', schedule);
        toast(t('track.banned', { title: tr.title }), {
          action: t('common.undo'), onAction: () => vote(tr, 'clear', schedule).then(() => toast(t('common.restored')), failed),
        });
      },
    }];
    const d = openSheet(`<div class="sheet-head">${cover(albumKey(tr), 'big')}<div><h3>${esc(tr.title)}</h3>
      <p class="muted">${esc(tr.artist)}<br>${esc(tr.album || '')}${tr.year ? ` (${tr.year})` : ''}</p></div></div>
      <div class="menu">${actions.map((a, i) => `<button data-n="${i}" class="${a.bad ? 'bad' : ''}">${esc(a.label)}</button>`).join('')}
      <button data-close>${esc(t('common.close'))}</button></div>`);
    $$('[data-n]', d).forEach((b) => {
      b.onclick = async () => { closeSheet(); try { await actions[Number(b.dataset.n)].run(); } catch (err) { failed(err); } };
    });
  };
}

async function vote(tr, value, schedule) {
  const r = await apiPost('/api/feedback', { rating_key: tr.rating_key, vote: value, ...(schedule ? { schedule_id: schedule } : {}) });
  if (r.plex_error) toast(t('track.plexVoteFailed', { error: r.plex_error }), { bad: true });
  return r;
}

// MARK: choosing tracks

/// A search field that ends in chosen tracks. Returns { keys(), tracks(), set(tracks) }.
export function trackPicker(el, { label, max = 1 }) {
  let chosen = [], found = [], timer, turn = 0;
  const id = `p${Math.random().toString(36).slice(2, 8)}`;
  el.className = 'picker';
  el.innerHTML = `<label for="${id}">${esc(label)}</label><div class="chosen"></div>
    <input id="${id}" type="search" autocomplete="off" placeholder="${esc(t('common.titleOrArtist'))}"><ul class="found" hidden></ul>`;
  const input = $('input', el), list = $('.found', el);
  const draw = () => {
    $('.chosen', el).innerHTML = chosen.map((tr, i) => `<span class="pick">${cover(albumKey(tr))}<span><b>${esc(tr.title)}</b><small>${esc(tr.artist)}</small></span>
      <button data-i="${i}" aria-label="${esc(t('common.removeTitle', { title: tr.title }))}">×</button></span>`).join('');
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
        found = rows.filter(tr => !chosen.some(c => c.rating_key === tr.rating_key));
        list.innerHTML = found.map((tr, i) => `<li><button type="button" data-i="${i}">${cover(albumKey(tr))}<span><b>${esc(tr.title)}</b><small>${esc(tr.artist)} · ${esc(tr.album)}</small></span></button></li>`).join('')
          || `<li class="empty">${esc(t('common.nothingFound'))}</li>`;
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
  return { keys: () => chosen.map(tr => tr.rating_key), tracks: () => chosen, set: (tracks) => { chosen = [...tracks]; draw(); } };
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
  const v = tracks.map(tr => tr.energy).filter(e => typeof e === 'number');
  if (v.length < 4) return '';
  const x = (i) => (i / (v.length - 1)) * 600, y = (e) => 58 - e * 52;
  const line = v.map((e, i) => `${i ? 'L' : 'M'}${x(i).toFixed(1)} ${y(e).toFixed(1)}`).join('');
  return `<figure class="energy"><figcaption>${esc(t('common.energyCaption'))}</figcaption>
    <svg viewBox="0 0 600 60" preserveAspectRatio="none" role="img" aria-label="${esc(t('common.energyAria'))}">
    <path class="fill" d="${line}L600 60L0 60Z"/><path class="line" d="${line}" vector-effect="non-scaling-stroke"/></svg></figure>`;
}
