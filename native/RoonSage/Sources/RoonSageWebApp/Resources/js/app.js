import { $, $$, setTrackActions } from './ui.js';
import { initRoon, play, canPlay, zoneName } from './roon.js';
import { initMixes, startFrom } from './mixes.js';
import { initSchedules, loadSchedules } from './schedules.js';
import { initSearch, loadSearch, withTrack, albumOf } from './search.js';
import { initTaste, loadTaste } from './taste.js';
import { initSettings, loadSettings } from './settings.js';

const pages = { maken: null, automatisch: loadSchedules, zoeken: loadSearch, smaak: loadTaste, instellingen: loadSettings };

function goTo() {
  const name = location.hash.slice(1) in pages ? location.hash.slice(1) : 'maken';
  $$('.tab').forEach((a) => { if (a.dataset.tab === name) a.setAttribute('aria-current', 'page'); else a.removeAttribute('aria-current'); });
  $$('.panel').forEach(p => p.classList.toggle('active', p.id === `tab-${name}`));
  if ($('#sheet').open) $('#sheet').close();
  window.scrollTo(0, 0);
  pages[name]?.();
}

const mixLike = (t) => { location.hash = '#maken'; startFrom(t); };

setTrackActions(t => [
  ...(canPlay() ? [
    { label: `Speel in ${zoneName()}`, run: () => play({ title: t.title, track_keys: [t.rating_key] }) },
    ...(t.album ? [{ label: 'Speel het hele album', run: () => albumOf(t) }] : []),
  ] : []),
  { label: 'Maak een mix zoals dit', run: () => mixLike(t) },
  { label: 'Zoek wat zo klinkt', run: () => withTrack('mix', t) },
  { label: 'Wat past hierna?', run: () => withTrack('dj', t) },
]);

initMixes();
initSchedules();
initSearch();
initTaste();
initSettings();
initRoon(mixLike);
window.addEventListener('hashchange', goTo);
goTo();
