import { apiGet } from './api.js';

function escapeHtml(s) {
  return String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
}

export async function loadInsights() {
  try {
    const [prof, ins] = await Promise.all([
      apiGet('/api/taste/profile'),
      apiGet('/api/insights?days=30'),
    ]);
    const p = prof.profile || {};
    document.getElementById('taste-profile-box').innerHTML = [
      ['Vaak gedraaid', (p.lately || []).join(', ')],
      ['Favorieten', (p.favourites || []).join(', ')],
      ['Ontdekkingen', (p.finds || []).join(', ')],
      ['Genres', (p.genres || []).join(', ')],
      ['Decennia', (p.years || []).join(', ')],
    ].filter(([, v]) => v).map(([k, v]) => `<div><strong>${k}:</strong> ${escapeHtml(v)}</div>`).join('')
      || 'Nog te weinig luisterhistorie opgebouwd.';

    const target = prof.target || {};
    const labels = { heard: 'Al gehoord', artist: 'Bekende artiest', new: 'Nieuwe artiest' };
    document.getElementById('balance-bars').innerHTML = Object.keys(labels).map(k => {
      const pct = Math.round((target[k] || 0) * 100);
      return `<div class="bar-row">
        <div class="bar-label"><span>${labels[k]}</span><span>${pct}%</span></div>
        <div class="bar-track"><div class="bar-fill" style="width:${pct}%"></div></div>
      </div>`;
    }).join('');

    const findings = ins.findings || [];
    document.getElementById('insights-findings').innerHTML = findings.map(f =>
      `<div class="list-item"><span>${escapeHtml(f.text)}</span><span class="badge">z=${f.z}</span></div>`
    ).join('') || '<div class="muted">Nog geen significante verschillen (|z| ≥ 2) in de laatste 30 dagen.</div>';

    const weights = prof.model?.weights || {};
    document.getElementById('affinity-weights').innerHTML = Object.entries(weights).map(([k, v]) =>
      `<div class="weight-tile"><span>${escapeHtml(k)}</span><strong>${v}</strong></div>`
    ).join('') || '<div class="muted">Wordt gevuld zodra er voldoende luisterweken zijn.</div>';
  } catch (_) {}
}

export function initInsightsTab() {
  // Loaded on tab activation
}
