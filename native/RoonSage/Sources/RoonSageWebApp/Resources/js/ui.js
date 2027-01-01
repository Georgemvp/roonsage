import { apiGet, apiPost } from './api.js';
import { t, locale, lang } from './i18n.js';
import { isNativeApp, changeNativeServer } from './native-bridge.js';

export const $ = (sel, root = document) => root.querySelector(sel);
export const $$ = (sel, root = document) => [...root.querySelectorAll(sel)];

/// A phone, also when it lies on its side: the same question as the phone blocks in the stylesheets ask.
export const isPhone = () => matchMedia('(max-width: 820px), (max-height: 500px) and (hover: none)').matches;

export function esc(s) {
  return String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
}

/// Validates an external URL and permits only http: and https: schemes (returns '' otherwise).
export function safeHttpUrl(raw) {
  if (!raw) return '';
  try {
    const u = new URL(String(raw), window.location.origin);
    return (u.protocol === 'http:' || u.protocol === 'https:') ? u.href : '';
  } catch (_) {
    return '';
  }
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

export async function busy(button, work) {
  if (button?.disabled) return undefined;
  if (button) { button.disabled = true; button.classList.add('busy'); }
  try { return await work(); } catch (e) { failed(e); return undefined; } finally {
    if (button) { button.disabled = false; button.classList.remove('busy'); }
  }
}

export const loading = (text = t('common.loading')) => `<p class="empty"><span class="spin"></span>${esc(text)}</p>`;
export const skeletonCards = (n = 4) => `<div class="skel-grid" aria-hidden="true">${'<div class="skel-card"><span class="skel-art"></span><span class="skel-line med"></span><span class="skel-line short"></span></div>'.repeat(n)}</div>`;
/// The big card at the top of a screen (Taste): its height is reserved in flow.css, so the page below does not jump.
export const skeletonHero = () => '<div class="skel-hero" aria-hidden="true"><span class="skel-line short"></span><span class="skel-line tall"></span><span class="skel-line med"></span></div>';
export const skeletonKpis = (n = 4) => `<div class="skel-kpis" aria-hidden="true">${'<div class="skel-kpi"><span class="skel-line short"></span><span class="skel-line tall"></span></div>'.repeat(n)}</div>`;
export const skeletonTracks = (n = 6) => `<div class="skel-tracks" aria-hidden="true">${'<div class="skel-track"><span class="skel-thumb"></span><div style="display:grid;gap:6px"><span class="skel-line med"></span><span class="skel-line short"></span></div></div>'.repeat(n)}</div>`;
export const empty = (text) => `<p class="empty">${esc(text)}</p>`;
/// The one error state of the app: plain words, a Try again button, and (when the server is not answering)
/// the app keeps trying by itself. `e` is the error of a failed request, or a sentence.
export function problem(e) {
  const down = Boolean(e?.unreachable);
  if (down) document.dispatchEvent(new Event('roonsage:down'));
  const title = down ? t('err.downTitle') : t('err.title');
  const body = down ? t('err.downBody') : String(e?.message || e || t('err.generic'));
  return `<div class="err-state" role="alert"${down ? ' data-down' : ''}>
    <svg class="ico err-ico" viewBox="0 0 24 24" aria-hidden="true"><path d="M12 3 2.5 20h19z"/><path d="M12 10v4.5M12 17.5v.01"/></svg>
    <div class="err-text"><b>${esc(title)}</b><p>${esc(body)}</p>${down ? `<small>${esc(t('err.autoRetry'))}</small>` : ''}</div>
    <div class="err-actions"><button type="button" class="btn primary sm" data-err-retry>${esc(t('err.retry'))}</button>${down && isNativeApp() ? `<button type="button" class="btn sm" data-err-server>${esc(t('err.changeServer'))}</button>` : ''}</div>
  </div>`;
}

document.addEventListener('click', (e) => {
  if (e.target.closest?.('[data-err-retry]')) document.dispatchEvent(new Event('roonsage:retry'));
  else if (e.target.closest?.('[data-err-server]')) changeNativeServer();
});

// MARK: top-layer dialog helpers (Modern Web Guidance)

let supportsDisplayTransition;
function canTransitionDisplay() {
  if (supportsDisplayTransition !== undefined) return supportsDisplayTransition;
  if (!window.CSS?.supports?.('transition-behavior', 'allow-discrete') || !document.body) return false;
  const probe = document.createElement('div');
  probe.style.cssText = 'transition: display 1s allow-discrete !important; display: block;';
  document.body.appendChild(probe);
  getComputedStyle(probe).display;
  probe.style.display = 'none';
  supportsDisplayTransition = getComputedStyle(probe).display === 'block';
  probe.remove();
  return supportsDisplayTransition;
}

const supportsTopLayerExit = () => Boolean(window.CSS?.supports?.('overlay', 'auto')) && canTransitionDisplay();

export async function closeDialog(dialog) {
  if (!dialog?.open) return;
  if (!supportsTopLayerExit()) {
    dialog.setAttribute('data-closing', '');
    const anims = dialog.getAnimations({ subtree: true });
    if (anims.length) {
      await Promise.race([
        Promise.allSettled(anims.map(a => a.finished)),
        new Promise(r => setTimeout(r, 400)),
      ]);
    }
    if (!dialog.hasAttribute('data-closing')) return;
    dialog.removeAttribute('data-closing');
  }
  dialog.close();
}

const wiredDialogs = new WeakSet();
export function wireDialogDismiss(dialog) {
  if (!dialog || wiredDialogs.has(dialog)) return;
  wiredDialogs.add(dialog);
  dialog.setAttribute('closedby', 'any');
  dialog.addEventListener('cancel', (e) => {
    e.preventDefault();
    closeDialog(dialog);
  });
  // Safari fallback for <dialog closedby="any">
  if (!('closedBy' in HTMLDialogElement.prototype)) {
    dialog.addEventListener('click', (event) => {
      if (event.target !== dialog) return;
      const rect = dialog.getBoundingClientRect();
      const inside = rect.top <= event.clientY && event.clientY <= rect.top + rect.height
        && rect.left <= event.clientX && event.clientX <= rect.left + rect.width;
      if (!inside) closeDialog(dialog);
    });
  }
}

export function openSheet(html) {
  const d = $('#sheet');
  wireDialogDismiss(d);
  d.removeAttribute('data-closing');
  d.style.transform = '';
  d.innerHTML = `<div class="sheet-body">${html}</div>`;
  if (!d.open) d.showModal();
  d.onclick = (e) => {
    if (e.target.closest('[data-close]')) closeDialog(d);
  };
  if (!d.dataset.swipeWired) {
    d.dataset.swipeWired = '1';
    let sy = null, dy = 0;
    d.addEventListener('pointerdown', (e) => {
      if (!isPhone()) return;
      if (d.scrollTop > 0 || e.target.closest('input, select, textarea, button, .slide-track')) return;
      sy = e.clientY; dy = 0;
    });
    d.addEventListener('pointermove', (e) => {
      if (sy == null) return;
      dy = e.clientY - sy;
      if (dy > 0) d.style.transform = `translateY(${dy.toFixed(0)}px)`;
    });
    const end = () => {
      if (sy == null) return;
      sy = null;
      if (dy > 90) { d.style.transform = ''; closeDialog(d); }
      else d.style.transform = '';
      dy = 0;
    };
    d.addEventListener('pointerup', end);
    d.addEventListener('pointercancel', end);
  }
  return d;
}

export const closeSheet = () => closeDialog($('#sheet'));

export function ask(question, yes, detail = '', { slide = true } = {}) {
  return new Promise((resolve) => {
    const d = openSheet(`<h3>${esc(question)}</h3>${detail ? `<p class="muted">${esc(detail)}</p>` : ''}
      ${slide ? `<div class="slide-confirm" role="group" aria-label="${esc(t('confirm.slide'))}">
        <div class="slide-track"><span class="slide-fill"></span><span class="slide-label">${esc(yes)} →</span>
          <button type="button" class="slide-thumb" aria-label="${esc(yes)}">→</button></div></div>` : ''}
      <div class="row end"><button class="btn" data-close>${esc(t('common.cancel'))}</button><button class="btn danger" data-yes>${esc(yes)}</button></div>`);
    let answer = false;
    const accept = () => { if (answer) return; answer = true; closeDialog(d); };
    $('[data-yes]', d).onclick = accept;
    const track = $('.slide-track', d);
    const thumb = $('.slide-thumb', d);
    const fill = $('.slide-fill', d);
    if (track && thumb && fill) {
      let dragging = false, startX = 0, maxX = 0;
      const setPos = (px) => {
        const clamped = Math.max(0, Math.min(maxX, px));
        const pct = maxX > 0 ? clamped / maxX : 0;
        thumb.style.transform = `translateX(${clamped.toFixed(1)}px)`;
        fill.style.width = `${Math.max(12, pct * 100).toFixed(1)}%`;
        track.classList.toggle('ready', pct >= 0.86);
        return pct;
      };
      thumb.addEventListener('pointerdown', (e) => {
        dragging = true;
        maxX = Math.max(1, track.clientWidth - thumb.offsetWidth - 8);
        startX = e.clientX;
        thumb.setPointerCapture(e.pointerId);
        track.classList.add('dragging');
      });
      thumb.addEventListener('pointermove', (e) => {
        if (!dragging) return;
        setPos(e.clientX - startX);
      });
      const finish = (e) => {
        if (!dragging) return;
        dragging = false;
        track.classList.remove('dragging');
        const pct = setPos(e.clientX - startX);
        if (pct >= 0.86) accept();
        else { thumb.style.transform = ''; fill.style.width = ''; track.classList.remove('ready'); }
      };
      thumb.addEventListener('pointerup', finish);
      thumb.addEventListener('pointercancel', finish);
    }
    d.addEventListener('close', () => resolve(answer), { once: true });
  });
}

// MARK: words & formatters

export const dayNames = () => [0, 1, 2, 3, 4, 5, 6].map(i => t(`day.${i}`));

/// The server names a moment in Dutch ("zondagnacht").
export function momentName(now) {
  const m = /^(maan|dins|woens|donder|vrij|zater|zon)dag(ochtend|middag|avond|nacht)$/.exec(now || '');
  if (!m || lang() === 'nl') return now || '';
  const day = ['maan', 'dins', 'woens', 'donder', 'vrij', 'zater', 'zon'].indexOf(m[1]);
  const part = { ochtend: 'morning', middag: 'afternoon', avond: 'evening', nacht: 'night' }[m[2]];
  return `${dayNames()[day]} ${t(`week.${part}`).toLowerCase()}`;
}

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
/// Time that is left, in the unit that fits: an analysis can take days.
export const timeLeft = (seconds) => {
  const min = Math.max(1, Math.round(seconds / 60));
  if (min < 90) return t('time.min', { n: num(min) });
  return min < 48 * 60 ? t('time.hours', { n: num(Math.round(min / 60)) }) : t('time.days', { n: num(Math.round(min / 1440)) });
};
export const plural = (n, one, many) => `${num(n)} ${n === 1 ? one : many}`;
export const money = (v) => {
  const x = Number(v || 0);
  if (x > 0 && x < 0.01) return t('common.lessThanCent');
  const s = `$${x.toFixed(2)}`;
  return lang() === 'nl' ? s.replace('.', ',') : s;
};
export const tokens = (n) => {
  const v = Number(n || 0);
  if (v >= 1e6) return `${(v / 1e6).toLocaleString(locale(), { maximumFractionDigits: 1 })}M`;
  if (v >= 1000) return `${Math.round(v / 1000)}k`;
  return String(v);
};

export function duration(tracks) {
  const min = Math.round(tracks.reduce((s, tr) => s + (tr.duration_ms || 0), 0) / 60000);
  if (!min) return '';
  return min < 60 ? t('common.min', { m: min }) : t('common.hoursMin', { h: Math.floor(min / 60), m: min % 60 });
}

export function initials(name) {
  const parts = String(name || '').split(/\s+/).filter(w => /^[\p{L}\d]/u.test(w) && !/^(the|de|het)$/i.test(w));
  return parts.slice(0, 2).map(w => w[0]).join('').toUpperCase() || '♪';
}

/// A phone shows the first few of a long list and a button for the rest; wider screens show everything.
const unfolded = new Set();
export const foldClass = (key, total, first) => (total > first && !unfolded.has(key) ? ` folded fold-${first}` : '');
export const foldMore = (key, total, first) => (total > first && !unfolded.has(key)
  ? `<button type="button" class="btn fold-more" data-unfold="${esc(key)}">${esc(t('common.showAll', { n: num(total) }))}</button>` : '');

document.addEventListener('click', (e) => {
  const b = e.target.closest('[data-unfold]');
  if (!b) return;
  unfolded.add(b.dataset.unfold);
  const box = b.previousElementSibling;
  (box?.matches('.folded') ? box : box?.querySelector('.folded'))?.classList.remove('folded');
  b.remove();
});

// MARK: covers

export const albumKey = (tr) => tr?.album_key || String(tr?.image_key || '').split('|')[0] || '';

export function cover(key, cls = '', fallbackName = '') {
  const known = Boolean(key);
  const mono = fallbackName ? ` monogram" data-initials="${esc(initials(fallbackName))}` : '';
  return `<span class="cover ${cls}${mono}">${known ? `<img loading="lazy" alt="" src="/api/art/${encodeURIComponent(key)}">` : ''}</span>`;
}

export function mosaic(tracks, cls = '') {
  const keys = [...new Set(tracks.map(albumKey).filter(Boolean))].slice(0, 4);
  if (keys.length < 4) return cover(keys[0], cls);
  return `<span class="mosaic ${cls}">${keys.map(k => cover(k)).join('')}</span>`;
}

document.addEventListener('error', (e) => {
  if (e.target instanceof HTMLImageElement && e.target.closest('.cover')) e.target.remove();
}, true);

// MARK: mix visualizations

export function mixBalanceBar(tracks) {
  if (!tracks?.length) return '';
  const counts = { heard: 0, artist: 0, new: 0 };
  tracks.forEach(tr => { if (tr.group in counts) counts[tr.group] += 1; });
  const total = counts.heard + counts.artist + counts.new;
  if (!total) return '';
  const pct = (k) => Math.round((counts[k] / total) * 100);
  const segs = ['heard', 'artist', 'new'].filter(k => counts[k] > 0);
  return `<div class="mix-balance" role="group" aria-label="${esc(t('mix.balanceAria'))}">
    <div class="mix-balance-bar">${segs.map(k => `<i class="g-${k}" style="width:${(counts[k] / total * 100).toFixed(1)}%"></i>`).join('')}</div>
    <div class="mix-balance-legend">${segs.map(k => `<span><i class="g-${k}"></i>${esc(t(`group.${k}`))} · ${pct(k)}%</span>`).join('')}</div>
  </div>`;
}

export function energyLine(tracks) {
  const pts = (tracks || []).map((tr, i) => ({
    i,
    e: typeof tr.energy === 'number' ? Math.max(0.05, Math.min(1, tr.energy)) : null,
    bpm: typeof tr.bpm === 'number' && tr.bpm > 30 ? Math.round(tr.bpm) : null,
    title: tr.title || '',
  })).filter(p => p.e !== null);
  if (pts.length < 4) return '';
  const avg = Math.round((pts.reduce((a, b) => a + b.e, 0) / pts.length) * 100);
  const peak = Math.round(Math.max(...pts.map(p => p.e)) * 100);
  const bpms = pts.map(p => p.bpm).filter(Boolean);
  const bpmNote = bpms.length >= 3 ? ` · ${t('common.bpmRange', { min: Math.min(...bpms), max: Math.max(...bpms) })}` : '';
  const W = 420, H = 64, padX = 6, padY = 8;
  const xs = pts.map((_, idx) => padX + (idx / (pts.length - 1)) * (W - padX * 2));
  const ys = pts.map(p => H - padY - p.e * (H - padY * 2));
  let line = `M${xs[0].toFixed(1)} ${ys[0].toFixed(1)}`;
  for (let i = 1; i < xs.length; i += 1) {
    const mx = ((xs[i - 1] + xs[i]) / 2).toFixed(1);
    line += ` C${mx} ${ys[i - 1].toFixed(1)} ${mx} ${ys[i].toFixed(1)} ${xs[i].toFixed(1)} ${ys[i].toFixed(1)}`;
  }
  const area = `${line} L${xs[xs.length - 1].toFixed(1)} ${H} L${xs[0].toFixed(1)} ${H} Z`;
  let bpmPath = '';
  if (bpms.length >= 3) {
    const minB = Math.min(...bpms), maxB = Math.max(...bpms), span = Math.max(12, maxB - minB);
    const bPts = pts.map((p, idx) => p.bpm ? [xs[idx], H - padY - ((p.bpm - minB) / span) * (H - padY * 2)] : null).filter(Boolean);
    bpmPath = bPts.map(([x, y], idx) => `${idx ? 'L' : 'M'}${x.toFixed(1)} ${y.toFixed(1)}`).join(' ');
  }
  const dots = pts.map((p, idx) => `<circle cx="${xs[idx].toFixed(1)}" cy="${ys[idx].toFixed(1)}" r="2.6" class="en-dot" data-idx="${p.i}"><title>${esc(p.title)} · ${Math.round(p.e * 100)}%${p.bpm ? ` · ${p.bpm} bpm` : ''}</title></circle>`).join('');
  return `<figure class="energy energy-arc" role="img" aria-label="${esc(t('common.energyAria'))}">
    <figcaption><span>${esc(t('common.energyCaption'))} <span class="en-legend"><span><i class="l-en"></i>${esc(t('mix.legendEnergy'))}</span>${bpms.length >= 3 ? `<span><i class="l-bpm"></i>${esc(t('mix.legendBpm'))}</span>` : ''}</span></span><span class="mono">${esc(t('common.energyStats', { avg, peak }))}${esc(bpmNote)}</span></figcaption>
    <svg viewBox="0 0 ${W} ${H}" class="en-svg" preserveAspectRatio="none">
      <defs><linearGradient id="en-fill-g" x1="0" y1="0" x2="0" y2="1"><stop offset="0%" stop-color="var(--acc-licht)" stop-opacity=".42"/><stop offset="100%" stop-color="var(--acc)" stop-opacity=".02"/></linearGradient></defs>
      <path d="${area}" fill="url(#en-fill-g)"/>
      ${bpmPath ? `<path d="${bpmPath}" class="en-bpm"/>` : ''}
      <path d="${line}" class="en-curve"/>
      ${dots}
    </svg>
  </figure>`;
}

export function wireEnergyLine(container, listEl) {
  if (!container || !listEl) return;
  const svg = $('.en-svg', container);
  if (!svg) return;
  svg.addEventListener('click', (e) => {
    const dot = e.target.closest('[data-idx]');
    if (!dot) return;
    const row = $(`.track[data-i="${dot.dataset.idx}"]`, listEl);
    if (!row) return;
    row.scrollIntoView({ behavior: 'smooth', block: 'center' });
    row.classList.remove('flash');
    void row.offsetWidth;
    row.classList.add('flash');
  });
}

// MARK: tracks

const GROUP_TONES = { new: 'new', artist: 'artist', heard: 'heard' };
let trackActions = () => [];
let trackPlay = null;
export function setTrackActions(fn) { trackActions = fn; }
export function setTrackPlay(fn) { trackPlay = fn; }

export function trackList(el, tracks, { numbered = false, extra = () => [], mark = () => '', schedule = null } = {}) {
  el.innerHTML = tracks.map((tr, i) => {
    const tone = GROUP_TONES[tr.group];
    const group = tone !== undefined ? t(`group.${tr.group}`) : '';
    const sound = [tr.bpm ? `${Math.round(tr.bpm)} bpm` : '', tr.camelot || ''].filter(Boolean).join(' · ');
    const energyPct = typeof tr.energy === 'number' ? Math.max(8, Math.min(100, Math.round(tr.energy * 100))) : null;
    const word = mark(tr);
    const canPlayRow = Boolean(trackPlay && tr.rating_key);
    const mobBits = [group ? `<span class="pill ${tone}">${esc(group)}</span>` : '', sound ? `<span>${esc(sound)}</span>` : ''].filter(Boolean).join('');
    return `<li class="track" data-i="${i}">
      ${numbered ? `<span class="nr">${i + 1}</span>` : ''}${cover(albumKey(tr), canPlayRow ? 'clickable' : '', tr.artist)}
      <div class="track-main">
        <div class="track-title">${esc(tr.title)}${word ? ` <em>${esc(word)}</em>` : ''}</div>
        <div class="track-sub">${esc(tr.artist)}${tr.album ? ` · ${esc(tr.album)}` : ''}</div>
        ${mobBits ? `<div class="track-mob-meta">${mobBits}</div>` : ''}
        ${tr.reason ? `<div class="track-why">${esc(tr.reason)}</div>` : ''}
      </div>
      <div class="track-meta">
        ${group ? `<span class="pill ${tone}">${esc(group)}</span>` : ''}
        ${(sound || energyPct != null) ? `<span class="track-sound">${esc(sound)}${energyPct != null ? `<span class="energy-mini" aria-hidden="true"><i style="width:${energyPct}%"></i></span>` : ''}</span>` : ''}
      </div>
      ${canPlayRow ? `<button class="icon-btn track-play" data-act="play" aria-label="${esc(t('common.playFor', { title: tr.title }))}" title="${esc(t('common.play'))}"><svg class="ico-fill" viewBox="0 0 24 24"><path d="M8 5v14l11-7z"/></svg></button>` : ''}
      <button class="icon-btn heart ${tr.favourite ? 'on' : ''}" data-act="heart" aria-pressed="${Boolean(tr.favourite)}" aria-label="${esc(t('common.favFor', { title: tr.title }))}"><svg class="ico" viewBox="0 0 24 24"><path d="M12 20S4 15 4 9.3A4.3 4.3 0 0 1 12 7a4.3 4.3 0 0 1 8 2.3C20 15 12 20 12 20z"/></svg></button>
      <button class="icon-btn" data-act="more" aria-label="${esc(t('common.moreFor', { title: tr.title }))}"><svg class="ico-fill" viewBox="0 0 24 24"><circle cx="6" cy="12" r="1.8"/><circle cx="12" cy="12" r="1.8"/><circle cx="18" cy="12" r="1.8"/></svg></button>
    </li>`;
  }).join('');
  el.classList.add('tracks');
  el.onclick = (e) => {
    const cov = e.target.closest('.cover.clickable');
    if (cov && trackPlay) {
      const tr = tracks[Number(cov.closest('.track').dataset.i)];
      if (tr) busy(null, () => trackPlay(tr));
      return;
    }
    const button = e.target.closest('[data-act]');
    if (!button) return;
    const tr = tracks[Number(button.closest('.track').dataset.i)];
    if (button.dataset.act === 'play' && trackPlay) {
      busy(button, () => trackPlay(tr));
      return;
    }
    if (button.dataset.act === 'heart') {
      const prev = Boolean(tr.favourite);
      const on = !prev;
      tr.favourite = on;
      button.classList.toggle('on', on);
      button.setAttribute('aria-pressed', String(on));
      vote(tr, on ? 'up' : 'clear', schedule).catch((err) => {
        tr.favourite = prev;
        button.classList.toggle('on', prev);
        button.setAttribute('aria-pressed', String(prev));
        failed(err);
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
    const d = openSheet(`<div class="sheet-head">${cover(albumKey(tr), 'big', tr.artist)}<div><h3>${esc(tr.title)}</h3>
      <p class="muted">${esc(tr.artist)}<br>${esc(tr.album || '')}${tr.year ? ` (${tr.year})` : ''}</p>
      ${tr.reason ? `<p class="track-why">${esc(tr.reason)}</p>` : ''}</div></div>
      <div class="menu">${actions.map((a, i) => `<button data-n="${i}" class="${a.bad ? 'bad' : ''}">${esc(a.label)}</button>`).join('')}
      <button data-close>${esc(t('common.close'))}</button></div>`);
    $$('[data-n]', d).forEach((b) => {
      b.onclick = async () => { await closeSheet(); try { await actions[Number(b.dataset.n)].run(); } catch (err) { failed(err); } };
    });
  };
}

// Splice-tape SeamGlyph SVG (SUB/WAVE SeamGlyph.tsx): left shows outgoing ending
// (long fade vs cold drop), right shows incoming fit (blend / sweep / chop).
function seamGlyphSvg(f) {
  const cold = f.ending === 'cold';
  const exitPath = cold ? 'M0 6 H38 L46 24' : 'M0 6 H30 C44 6 48 24 62 24';
  const entryPath = f.key_relation === 'same'
    ? '<path d="M34 24 C46 24 50 6 62 6 H96"/><path d="M34 24 C42 24 45 19 48 15 C51 19 54 24 62 24 Z" fill="currentColor" fill-opacity=".35" stroke="none"/>'
    : f.key_relation === 'near'
      ? '<path d="M34 24 C46 24 50 6 62 6 H96"/><path d="M38 24 C50 24 52 2 60 2 C65 2 65 6 71 6" opacity=".8"/>'
      : '<path d="M62 6 H96"/><path d="M36 24 h4 v-6 h4 v6 h4 v-12 h4 v12 h4 v-18 h4 v18" opacity=".85"/>';
  const dash = f.fit <= 2 ? ' stroke-dasharray="2.5 2.5"' : '';
  return `<svg viewBox="-1 0 98 28" class="seam-svg" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"${dash}>
    <path d="${exitPath}" opacity=".55"/>${entryPath}</svg>`;
}

/// Shows between two songs how well the one runs into the other. Loaded afterwards: the list does not wait for it.
export async function showFits(el, tracks) {
  if (tracks.length < 2) return;
  let fits;
  try { fits = (await apiPost('/api/dj/fit', { track_keys: tracks.map(tr => tr.rating_key) })).fits; } catch (_) { return; }
  const rows = $$('.track', el);
  if (rows.length !== tracks.length) return;
  fits.forEach((f, i) => {
    if (!f?.fit) return;
    const bpm = Math.round(f.tempo_change || 0);
    const words = [t(`fit.${f.fit}`), bpm ? `${bpm > 0 ? '+' : ''}${bpm} bpm` : t('fit.sameTempo'), t(`fit.key.${f.key_relation}`), f.ending ? t(`fit.${f.ending}`) : ''].filter(Boolean).join(' · ');
    const tag = [bpm ? `${bpm > 0 ? '+' : ''}${bpm}` : '0', f.ending === 'cold' ? 'cut' : (f.ending === 'fade' ? 'fade' : '')].filter(Boolean).join(' · ');
    rows[i].insertAdjacentHTML('beforeend', `<span class="fit seam f${f.fit}" role="img" aria-label="${esc(t('fit.aria', { words }))}" title="${esc(words)}">${seamGlyphSvg(f)}<small class="mono">${esc(tag)}</small></span>`);
  });
}

async function vote(tr, value, schedule) {
  const r = await apiPost('/api/feedback', { rating_key: tr.rating_key, vote: value, ...(schedule ? { schedule_id: schedule } : {}) });
  if (r.plex_error) toast(t('track.plexVoteFailed', { error: r.plex_error }), { bad: true });
  return r;
}

// MARK: choosing tracks

export function trackPicker(el, { label, max = 1 }) {
  let chosen = [], found = [], timer, turn = 0;
  const id = `p${Math.random().toString(36).slice(2, 8)}`;
  el.className = 'picker';
  el.innerHTML = `<label for="${id}">${esc(label)}</label><div class="chosen"></div>
    <input id="${id}" type="search" autocomplete="off" placeholder="${esc(t('common.titleOrArtist'))}"><ul class="found" hidden></ul>`;
  const input = $('input', el), list = $('.found', el);
  const draw = () => {
    $('.chosen', el).innerHTML = chosen.map((tr, i) => `<span class="pick">${cover(albumKey(tr), '', tr.artist)}<span><b>${esc(tr.title)}</b><small>${esc(tr.artist)}</small></span>
      <button type="button" data-i="${i}" aria-label="${esc(t('common.removeTitle', { title: tr.title }))}">×</button></span>`).join('');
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
        list.innerHTML = found.map((tr, i) => `<li><button type="button" data-i="${i}">${cover(albumKey(tr), '', tr.artist)}<span><b>${esc(tr.title)}</b><small>${esc(tr.artist)} · ${esc(tr.album)}</small></span></button></li>`).join('')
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

export function segments(el, items, value, change) {
  el.className = 'segments';
  el.innerHTML = items.map(([v, text]) => `<button type="button" data-v="${v}" aria-pressed="${v === value}">${esc(text)}</button>`).join('');
  const choose = (v) => { $$('button', el).forEach(b => b.setAttribute('aria-pressed', String(b.dataset.v === v))); change(v); };
  el.onclick = (e) => { const b = e.target.closest('button'); if (b) choose(b.dataset.v); };
  return choose;
}

/// Only looks at the address; resolving it is done by artist.js, which is loaded when it is needed.
export const looksLikeMusicURL = (s) => /^https?:\/\/(?:[\w.-]+\.)?(spotify\.com|music\.apple\.com|tidal\.com|qobuz\.com|deezer\.com|youtube\.com|youtu\.be|music\.youtube\.com|bandcamp\.com|soundcloud\.com|musicbrainz\.org|discogs\.com|song\.link|odesli\.co|album\.link)\//i.test(String(s || '').trim());
