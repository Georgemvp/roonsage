import { initRoonBar } from './roon.js';
import { initMixesTab, prefillPrompt } from './mixes.js';
import { initSchedulesTab, loadSchedules } from './schedules.js';
import { initLibraryTab } from './library.js';
import { initSonicTab } from './sonic.js';
import { initDJTab } from './dj.js';
import { initInsightsTab, loadInsights } from './insights.js';
import { initAnalyzerTab, loadAnalyzer } from './analyzer.js';

function switchTab(name) {
  document.querySelectorAll('.tab').forEach(b => b.classList.toggle('active', b.dataset.tab === name));
  document.querySelectorAll('.panel').forEach(p => p.classList.toggle('active', p.id === `tab-${name}`));
  if (name === 'schedules') loadSchedules();
  if (name === 'insights') loadInsights();
  if (name === 'analyzer') loadAnalyzer();
}

document.querySelectorAll('.tab').forEach(btn => {
  btn.addEventListener('click', () => switchTab(btn.dataset.tab));
});

initRoonBar((np) => {
  switchTab('mixes');
  prefillPrompt(`Muziek in de sfeer van ${np.artist || ''} - ${np.title || ''}`);
});
initMixesTab();
initSchedulesTab();
initLibraryTab();
initSonicTab();
initDJTab();
initInsightsTab();
initAnalyzerTab();
