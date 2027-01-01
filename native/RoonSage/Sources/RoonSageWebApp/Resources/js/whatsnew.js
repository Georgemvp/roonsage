import { apiGet } from './api.js';
import { t } from './i18n.js';
import { $, esc, safeHttpUrl, toast, wireDialogDismiss, closeDialog } from './ui.js';

const SEEN_KEY = 'roonsage_seen_version';

export async function maybeShowUpgradeToast(currentVersion) {
  if (!currentVersion) return;
  try {
    const prev = localStorage.getItem(SEEN_KEY);
    // Brand-new visitor: remember this version silently so they aren't greeted by an "upgraded" toast.
    if (!prev) { localStorage.setItem(SEEN_KEY, currentVersion); return; }
    if (prev !== currentVersion) {
      localStorage.setItem(SEEN_KEY, currentVersion);
      toast(t('wn.upgraded', { v: currentVersion }), {
        action: t('wn.openBtn'),
        onAction: () => { void openWhatsNew(); },
      });
    }
  } catch (_) { /* ignore */ }
}

export async function openWhatsNew() {
  let dialog = $('#whatsnew-dialog');
  if (!dialog) {
    dialog = document.createElement('dialog');
    dialog.id = 'whatsnew-dialog';
    dialog.className = 'sheet wn-dialog';
    dialog.setAttribute('closedby', 'any');
    document.body.appendChild(dialog);
  }
  wireDialogDismiss(dialog);
  dialog.removeAttribute('data-closing');
  dialog.innerHTML = `<div class="sheet-body"><p class="empty">${esc(t('common.loading'))}</p></div>`;
  if (!dialog.open) dialog.showModal();

  let data = { version: '', releases_url: 'https://github.com/Georgemvp/roonsage/releases', entries: [] };
  try {
    const res = await apiGet('/api/release-notes');
    if (res) data = res;
  } catch (_) {
    try {
      const r = await fetch('/release-notes.json');
      if (r.ok) data = await r.json();
    } catch (_) { /* leave empty */ }
  }
  const entries = data.entries || [];
  const relUrl = safeHttpUrl(data.releases_url) || 'https://github.com/Georgemvp/roonsage/releases';
  if (data.version) {
    try { localStorage.setItem(SEEN_KEY, data.version); } catch (_) { /* ignore */ }
  }

  // A note is one short sentence; a long one shows its first sentence and keeps the rest behind "More".
  const line = (h) => {
    const text = String(h);
    if (text.length <= 170) return `<li>${esc(text)}</li>`;
    const cut = text.search(/[.!?](\s|$)/);
    const head = cut > 20 && cut < 200 ? text.slice(0, cut + 1) : `${text.slice(0, 150).trimEnd()}…`;
    const rest = text.slice(head.endsWith('…') ? 150 : cut + 1).trim();
    return `<li>${esc(head)}${rest ? ` <details class="wn-more"><summary>${esc(t('wn.more'))}</summary><p>${esc(rest)}</p></details>` : ''}</li>`;
  };
  const renderEntry = (entry, open) => `<details class="wn-entry"${open ? ' open' : ''}>
    <summary>
      <b>${esc(entry.version)}</b>
      ${entry.title ? `<span class="wn-title">${esc(entry.title)}</span>` : ''}
      ${entry.date ? `<small class="mono muted">${esc(entry.date)}</small>` : ''}
    </summary>
    <ul class="lines wn-list">${(entry.highlights || []).map(line).join('')}</ul>
  </details>`;

  dialog.innerHTML = `<div class="sheet-body">
    <div class="row between">
      <div><h2>${esc(t('wn.heading'))}</h2><small class="muted mono">${esc(data.version ? `v${data.version}` : 'RoonSage')}</small></div>
      <button type="button" class="icon-btn" data-wn-close aria-label="${esc(t('common.close'))}">×</button>
    </div>
    ${entries.length ? entries.map((e, i) => renderEntry(e, i === 0)).join('') : `<p class="empty">${esc(t('wn.empty'))}</p>`}
    <div class="row between" style="flex-wrap:wrap;gap:8px;margin-top:6px">
      <a class="btn sm" href="${esc(relUrl)}" target="_blank" rel="noopener noreferrer">${esc(t('wn.allReleases'))} ↗</a>
      <button type="button" class="btn sm primary" data-wn-close>${esc(t('common.close'))}</button>
    </div>
  </div>`;
  dialog.querySelectorAll('[data-wn-close]').forEach(b => { b.onclick = () => closeDialog(dialog); });
}
