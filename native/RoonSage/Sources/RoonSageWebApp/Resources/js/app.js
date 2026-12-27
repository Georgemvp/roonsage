import { t, applyStatic } from './i18n.js';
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

setTrackActions(tr => [
  ...(canPlay() ? [
    { label: t('track.playIn', { zone: zoneName() }), run: () => play({ title: tr.title, track_keys: [tr.rating_key] }) },
    ...(tr.album ? [{ label: t('track.playAlbum'), run: () => albumOf(tr) }] : []),
  ] : []),
  { label: t('track.mixLike'), run: () => mixLike(tr) },
  { label: t('track.soundLike'), run: () => withTrack('mix', tr) },
  { label: t('track.whatNext'), run: () => withTrack('dj', tr) },
]);

applyStatic();
initMixes();
initSchedules();
initSearch();
initTaste();
initSettings();
initRoon(mixLike);
window.addEventListener('hashchange', goTo);
goTo();
