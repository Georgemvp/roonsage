import { locale } from './i18n.js';

const reduced = () => matchMedia('(prefers-reduced-motion: reduce)').matches;
export const isLite = () => document.documentElement.classList.contains('lite') || reduced();

// Shared 30 fps slot for slow continuous drawings (SUB/WAVE restFrames.ts):
// keeps multiple drawings on one clock so frames between stay free.
export const REST_FPS = 30;
export const restSlot = (now) => Math.floor((now * REST_FPS) / 1000);

// Critically-damped spring (SUB/WAVE gauge-spring.ts): eases cleanly, never
// overshoots, and stops its loop once settled within `rest`.
export function springStep(s, target, dt, omega = 12, rest = 0.002) {
  const stepDt = Math.min(0.05, Math.max(0.001, dt));
  const a = omega * omega * (target - s.x) - 2 * omega * s.v;
  s.v += a * stepDt;
  s.x += s.v * stepDt;
  if (Math.abs(target - s.x) >= rest || Math.abs(s.v) >= rest * omega) return true;
  s.x = target;
  s.v = 0;
  return false;
}

// Vertically-rolling Odometer digits (SUB/WAVE OdometerNumber.tsx):
// only digits that actually change animate; unchanged chars stay untouched.
export function rollNumber(el, text) {
  if (!el) return;
  const next = String(text ?? '');
  const prev = el.dataset.odoVal ?? '';
  if (prev === next) return;
  el.dataset.odoVal = next;
  if (isLite() || !prev || next.length > 24) {
    el.textContent = next;
    return;
  }
  const frag = document.createDocumentFragment();
  const maxLen = Math.max(prev.length, next.length);
  const pPad = prev.padStart(maxLen, ' ');
  const nPad = next.padStart(maxLen, ' ');
  for (let i = 0; i < next.length; i += 1) {
    const ch = next[i];
    const changed = nPad[i + (maxLen - next.length)] !== pPad[i + (maxLen - next.length)];
    const span = document.createElement('span');
    span.className = changed && /\d/.test(ch) ? 'odo-ch odo-roll' : 'odo-ch';
    span.textContent = ch;
    frag.appendChild(span);
  }
  el.replaceChildren(frag);
}

// Directional View Transitions for tab navigation (SUB/WAVE PageTransition + page-turn.ts).
// Keeps sidebar, topbar and Roon bar still while only the active panel slides.
export function startViewTurn(fromTab, toTab, order, commit) {
  if (!fromTab || fromTab === toTab || isLite() || typeof document.startViewTransition !== 'function') {
    commit();
    return false;
  }
  const a = order.indexOf(fromTab);
  const b = order.indexOf(toTab);
  const root = document.documentElement;
  if (a >= 0 && b >= 0) root.dataset.turn = b > a ? 'next' : 'prev';
  else delete root.dataset.turn;
  try {
    const vt = document.startViewTransition(() => commit());
    vt.finished.finally(() => { delete root.dataset.turn; });
    return true;
  } catch (_) {
    delete root.dataset.turn;
    commit();
    return false;
  }
}

const counted = new WeakSet();
const drawnRings = new WeakSet();

export function animateCounters(root = document) {
  if (isLite()) return;
  root.querySelectorAll('.kpi .kpi-val[data-count]').forEach(el => {
    if (counted.has(el)) return;
    const raw = Number(el.dataset.count);
    if (!Number.isFinite(raw) || raw <= 0) return;
    counted.add(el);
    const fmt = new Intl.NumberFormat(locale(), { maximumFractionDigits: el.dataset.decimals ? Number(el.dataset.decimals) : 0 });
    const prefix = el.dataset.prefix || '';
    const suffix = el.dataset.suffix || '';
    const start = performance.now(), dur = 680;
    const step = (now) => {
      const p = Math.min(1, (now - start) / dur);
      const ease = 1 - Math.pow(1 - p, 4);
      el.textContent = p >= 1 ? `${prefix}${fmt.format(raw)}${suffix}` : `${prefix}${fmt.format(raw * ease)}${suffix}`;
      if (p < 1) requestAnimationFrame(step);
    };
    requestAnimationFrame(step);
  });
}

export function animateRings(root = document) {
  if (isLite()) return;
  root.querySelectorAll('.score-ring-arc[data-target-offset]').forEach(el => {
    if (drawnRings.has(el)) return;
    drawnRings.add(el);
    const target = Number(el.dataset.targetOffset);
    const circ = Number(el.getAttribute('stroke-dasharray'));
    if (!Number.isFinite(target) || !Number.isFinite(circ)) return;
    el.setAttribute('stroke-dashoffset', String(target));
    // Critically damped spring sweep for ring gauges; stops automatically when settled.
    const spring = { x: circ, v: 0 };
    let last = performance.now();
    const tick = (now) => {
      const dt = (now - last) / 1000;
      last = now;
      const moving = springStep(spring, target, dt, 9.5, 0.25);
      el.setAttribute('stroke-dashoffset', spring.x.toFixed(2));
      if (moving) requestAnimationFrame(tick);
    };
    requestAnimationFrame(tick);
  });
}

export function animatePanel(panelEl) {
  if (!panelEl || isLite()) return;
  panelEl.classList.remove('entering');
  requestAnimationFrame(() => {
    panelEl.classList.add('entering');
    setTimeout(() => panelEl.classList.remove('entering'), 600);
  });
}

// Broadcast studio clock in topbar (SUB/WAVE StationClock.tsx):
// seconds only sweep an SVG rim (pathLength=60) so text never thrashes each second;
// clicking opens a 60-lamp studio dial with date and day/night indicator.
export function initStudioClock() {
  const btn = document.getElementById('studio-clock');
  const pop = document.getElementById('clock-pop');
  if (!btn || !pop) return;

  const turn = (parts, of, r, c = 0) => {
    const a = (parts / of) * Math.PI * 2;
    return [Math.round((c + Math.sin(a) * r) * 100) / 100, Math.round((c - Math.cos(a) * r) * 100) / 100];
  };

  btn.innerHTML = `<svg viewBox="0 0 24 24" class="sc-mini" aria-hidden="true">
    <circle cx="12" cy="12" r="10.2" class="sc-rim"/>
    <circle cx="12" cy="12" r="10.2" pathLength="60" transform="rotate(-90 12 12)" class="sc-sweep"/>
    <path class="sc-hand sc-h"/><path class="sc-hand sc-m"/><circle cx="12" cy="12" r="1.3" class="sc-hub"/>
  </svg><span class="sc-time mono"></span>`;

  const sweep = btn.querySelector('.sc-sweep');
  const hHand = btn.querySelector('.sc-h');
  const mHand = btn.querySelector('.sc-m');
  const timeEl = btn.querySelector('.sc-time');
  let lastHM = '';

  let dialBuilt = false, lampEls = [], hourEls = [], skyEl = null, bigEl = null, dateEl = null;
  const renderPop = (d) => {
    if (pop.hidden) return;
    if (!dialBuilt) {
      dialBuilt = true;
      const lamps = Array.from({ length: 60 }, (_, i) => {
        const [cx, cy] = turn(i, 60, 78);
        return `<circle cx="${cx}" cy="${cy}" r="2.6" class="sc-lamp"/>`;
      }).join('');
      const hours = Array.from({ length: 12 }, (_, i) => {
        const [cx, cy] = turn(i, 12, 88);
        return `<circle cx="${cx}" cy="${cy}" r="2.4" class="sc-hlamp"/>`;
      }).join('');
      pop.innerHTML = `<div class="sc-dial">
        <svg viewBox="-94 -94 188 188" aria-hidden="true">${hours}<g>${lamps}</g></svg>
        <div class="sc-center">
          <span class="sc-sky" aria-hidden="true"></span>
          <span class="sc-big mono"></span>
          <span class="sc-date"></span>
        </div>
      </div>`;
      lampEls = [...pop.querySelectorAll('.sc-lamp')];
      hourEls = [...pop.querySelectorAll('.sc-hlamp')];
      skyEl = pop.querySelector('.sc-sky');
      bigEl = pop.querySelector('.sc-big');
      dateEl = pop.querySelector('.sc-date');
    }
    const sec = d.getSeconds(), hr = d.getHours(), day = hr >= 6 && hr < 20;
    const loc = locale();
    lampEls.forEach((el, i) => el.classList.toggle('on', i <= sec));
    hourEls.forEach((el, i) => el.classList.toggle('on', i === hr % 12));
    if (skyEl) skyEl.textContent = day ? '☀' : '☾';
    if (bigEl) {
      bigEl.textContent = d.toLocaleTimeString(loc, { hour: '2-digit', minute: '2-digit', second: '2-digit' });
      bigEl.classList.toggle('pip', d.getMinutes() === 59 && sec >= 55);
    }
    if (dateEl) dateEl.textContent = d.toLocaleDateString(loc, { weekday: 'short', day: 'numeric', month: 'short' });
  };

  const paint = () => {
    const d = new Date();
    const sec = d.getSeconds(), min = d.getMinutes(), hr = d.getHours();
    const [hx, hy] = turn((hr % 12) + min / 60, 12, 4.6, 12);
    const [mx, my] = turn(min, 60, 6.6, 12);
    sweep.setAttribute('stroke-dasharray', `${sec} 60`);
    hHand.setAttribute('d', `M12 12L${hx} ${hy}`);
    mHand.setAttribute('d', `M12 12L${mx} ${my}`);
    const hm = `${String(hr).padStart(2, '0')}:${String(min).padStart(2, '0')}`;
    if (hm !== lastHM) { lastHM = hm; rollNumber(timeEl, hm); }
    renderPop(d);
  };

  const close = () => { if (!pop.hidden) { pop.hidden = true; btn.setAttribute('aria-expanded', 'false'); } };
  btn.onclick = (e) => {
    e.stopPropagation();
    if (pop.hidden) { pop.hidden = false; btn.setAttribute('aria-expanded', 'true'); renderPop(new Date()); }
    else close();
  };
  document.addEventListener('click', (e) => { if (!pop.hidden && !pop.contains(e.target) && !btn.contains(e.target)) close(); });
  document.addEventListener('keydown', (e) => { if (e.key === 'Escape' && !pop.hidden) { close(); btn.focus(); } });

  paint();
  setInterval(() => { if (!document.hidden) paint(); }, 1000);
}

export function initMotion() {
  initArtFade();
  const topbar = document.getElementById('topbar');
  if (topbar) {
    let last = 0;
    const onScroll = () => {
      const y = Math.max(0, window.scrollY);
      topbar.classList.toggle('compact', y > 28);
      // `tucked` only means something on a phone: out of the way while reading on, back at the first move up.
      if (Math.abs(y - last) < 8 && y > 90) return;
      topbar.classList.toggle('tucked', y > 90 && y > last);
      last = y;
    };
    window.addEventListener('scroll', onScroll, { passive: true });
    onScroll();
  }

  initStudioClock();

  if (matchMedia('(hover: hover)').matches) {
    let activeCard = null, activeRect = null, raf = 0, lastEvent = null;
    const clearRect = () => { activeRect = null; };
    window.addEventListener('scroll', clearRect, { passive: true });
    window.addEventListener('resize', clearRect, { passive: true });
    document.addEventListener('pointermove', (e) => {
      if (isLite()) return;
      lastEvent = e;
      if (raf) return;
      raf = requestAnimationFrame(() => {
        raf = 0;
        const ev = lastEvent;
        const card = ev?.target?.closest?.('.card, .kpi, .ai-hero, .taste-hero, .discover-card, .album');
        if (activeCard && activeCard !== card) { activeCard.classList.remove('glow-aan'); activeRect = null; }
        if (!card) { activeCard = null; return; }
        if (activeCard !== card || !activeRect) activeRect = card.getBoundingClientRect();
        card.style.setProperty('--mx', `${(ev.clientX - activeRect.left).toFixed(1)}px`);
        card.style.setProperty('--my', `${(ev.clientY - activeRect.top).toFixed(1)}px`);
        card.classList.add('glow-aan');
        activeCard = card;
      });
    }, { passive: true });
    document.addEventListener('pointerleave', () => {
      if (activeCard) { activeCard.classList.remove('glow-aan'); activeCard = null; activeRect = null; }
    });
  }
}

// MARK: shared element and entrance

/// The cover moves from one place to another (player bar <-> listening room) with the View Transitions API.
/// `change` does the real work (open or close the room); it runs at once when motion is not wanted.
export function moveCover(fromSel, toSel, change) {
  const from = document.querySelector(fromSel);
  if (!from || document.hidden || isLite() || typeof document.startViewTransition !== 'function') { change(); return; }
  const clear = () => document.querySelectorAll('[data-rs-art]').forEach((el) => { el.style.viewTransitionName = ''; delete el.dataset.rsArt; });
  from.style.viewTransitionName = 'rs-art';
  from.dataset.rsArt = '1';
  try {
    const vt = document.startViewTransition(() => {
      clear();
      change();
      const to = document.querySelector(toSel);
      if (to) { to.style.viewTransitionName = 'rs-art'; to.dataset.rsArt = '1'; }
    });
    vt.finished.finally(clear);
  } catch (_) { clear(); change(); }
}

const entered = new WeakSet();
const CARDS = '.card, .kpi, .discover-card, .album, .ai-hero, .taste-hero';

/// A page's cards come in one after the other, the first time it is shown and not again. Only opacity and
/// transform move, so nothing shifts and nothing waits for it.
export function staggerIn(panel) {
  if (!panel || entered.has(panel) || isLite() || document.hidden) return;
  entered.add(panel);
  const seen = new WeakSet();
  let n = 0;
  const mark = () => {
    for (const el of panel.querySelectorAll(CARDS)) {
      if (seen.has(el) || n >= 14) continue;
      seen.add(el);
      el.style.setProperty('--i', String(n++));
      el.classList.add('rs-in');
    }
  };
  mark();
  const watch = new MutationObserver(mark);
  watch.observe(panel, { childList: true, subtree: true });
  // The page has its content within a moment; later changes are not a first paint.
  setTimeout(() => { watch.disconnect(); panel.querySelectorAll('.rs-in').forEach((el) => el.classList.remove('rs-in')); }, 1800);
}

/// Cover art fades in once it is loaded, not when the first pixels arrive.
export function initArtFade() {
  document.addEventListener('load', (e) => {
    const img = e.target;
    if (img instanceof HTMLImageElement && img.closest('.cover') && !isLite()) img.classList.add('in');
  }, true);
}
