import { locale } from './i18n.js';

const reduced = () => matchMedia('(prefers-reduced-motion: reduce)').matches;
const counted = new WeakSet();
const drawnRings = new WeakSet();

export function animateCounters(root = document) {
  if (reduced()) return;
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
  if (reduced()) return;
  root.querySelectorAll('.score-ring-arc[data-target-offset]').forEach(el => {
    if (drawnRings.has(el)) return;
    drawnRings.add(el);
    const target = Number(el.dataset.targetOffset);
    const circ = Number(el.getAttribute('stroke-dasharray'));
    if (!Number.isFinite(target) || !Number.isFinite(circ)) return;
    // Keep the DOM attribute at the real target so interrupted/offscreen renders are never empty.
    el.setAttribute('stroke-dashoffset', String(target));
    if (typeof el.animate === 'function') {
      el.animate(
        [{ strokeDashoffset: circ }, { strokeDashoffset: target }],
        { duration: 760, easing: 'cubic-bezier(.16, 1, .3, 1)' },
      );
    }
  });
}

export function animatePanel(panelEl) {
  if (!panelEl || reduced()) return;
  panelEl.classList.remove('entering');
  void panelEl.offsetWidth;
  panelEl.classList.add('entering');
  setTimeout(() => panelEl.classList.remove('entering'), 600);
}

export function initMotion() {
  const topbar = document.getElementById('topbar');
  if (topbar) {
    const onScroll = () => topbar.classList.toggle('compact', window.scrollY > 28);
    window.addEventListener('scroll', onScroll, { passive: true });
    onScroll();
  }

  if (matchMedia('(hover: hover)').matches && !reduced()) {
    let activeCard = null, raf = 0, lastEvent = null;
    document.addEventListener('pointermove', (e) => {
      lastEvent = e;
      if (raf) return;
      raf = requestAnimationFrame(() => {
        raf = 0;
        const ev = lastEvent;
        const card = ev?.target?.closest?.('.card, .kpi, .ai-hero, .taste-hero, .discover-card, .album');
        if (activeCard && activeCard !== card) activeCard.classList.remove('glow-aan');
        if (!card) { activeCard = null; return; }
        const r = card.getBoundingClientRect();
        card.style.setProperty('--mx', `${(ev.clientX - r.left).toFixed(1)}px`);
        card.style.setProperty('--my', `${(ev.clientY - r.top).toFixed(1)}px`);
        card.classList.add('glow-aan');
        activeCard = card;
      });
    }, { passive: true });
    document.addEventListener('pointerleave', () => {
      if (activeCard) { activeCard.classList.remove('glow-aan'); activeCard = null; }
    });
  }
}
