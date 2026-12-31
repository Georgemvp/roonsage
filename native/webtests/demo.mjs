// Made-up library for the pictures in the README: names, texts and covers that belong to nobody.
// Built on fixtures.json, so a screen that gets a new field shows it here too.

const ALBUMS = [
  // artist, album, year, genre, songs
  ['Marlowe & the Night Shift', 'Slow Neon', 2019, 'Jazz', ['Slow Neon', 'Last Train, First Light', 'Velvet Static']],
  ['Ivy Calloway', 'Rooms Without Clocks', 2022, 'Folk', ['Paper Boats', 'Rooms Without Clocks', 'Harvest Lane']],
  ['The Copper Tide', 'Undertow', 1978, 'Rock', ['Undertow', 'Lighthouse Road', 'Salt in the Engine']],
  ['Halden Wolff', 'Nordlicht', 2016, 'Ambient', ['Nordlicht', 'Glass Fjord', 'Still Water, Moving Sky']],
  ['Sunday Parade', 'Bright Machines', 2021, 'Electronic', ['Bright Machines', 'Orange Hour', 'Tape Garden']],
  ['Odette Laurent', 'Rue des Tilleuls', 1964, 'Jazz', ['Rue des Tilleuls', 'Minuit moins cinq', 'La pluie douce']],
  ['Kestrel', 'High Country', 2014, 'Folk', ['High Country', 'Barley & Smoke', 'The Long Way Down']],
  ['Low Orbit', 'Satellites for Beginners', 2020, 'Electronic', ['Weightless', 'Apogee', 'Satellites for Beginners']],
  ['The Velvet Ushers', 'Balcony Seats', 1972, 'Soul', ['Balcony Seats', 'Hold the Door', 'Sweet Interval']],
  ['Tomas Erikson Trio', 'Three Windows', 2008, 'Jazz', ['Three Windows', 'Blue Kettle', 'Morning, Interrupted']],
  ['Juniper Falls', 'Wild Arithmetic', 2023, 'Indie', ['Wild Arithmetic', 'Seven Swans', 'Borrowed Coats']],
  ['Casa Mirador', 'Agua y Luz', 2011, 'Latin', ['Agua y Luz', 'Tarde Dorada', 'El Patio']],
  ['Static Bloom', 'Greenhouse', 2017, 'Indie', ['Greenhouse', 'Pollen Count', 'Soft Alarm']],
  ['Eleanor Voss', 'Nocturnes for a Small House', 2018, 'Classical', ['Nocturne No. 2', 'Small House, Snow', 'Lullaby in F']],
  ['The Hollow Kings', 'Iron Season', 1994, 'Rock', ['Iron Season', 'Cathedral Town', 'No Weather']],
  ['Miko Tanabe', 'Paper Moon Hotel', 1983, 'Pop', ['Paper Moon Hotel', 'City After Rain', 'Telephone Summer']],
];
const PALETTES = [['#1b1440', '#6d4bff', '#ff7ab8'], ['#0c2b2a', '#2fa58d', '#f5d58a'], ['#2a1020', '#d8513f', '#f9b45c'], ['#0b1d33', '#3d7fd9', '#bfe6ff'],
  ['#2b0f3a', '#ff5e7a', '#ffc94d'], ['#141414', '#b99a64', '#efe3c6'], ['#17261a', '#6f9e52', '#e9e0b6'], ['#0a0a24', '#26c0e8', '#8b5bff'],
  ['#33130c', '#e0662e', '#ffe0a8'], ['#101c2c', '#5f86a8', '#e7edf2'], ['#102a3a', '#ff8a5c', '#fbe3cf'], ['#3a0d1d', '#f0436b', '#ffb199'],
  ['#0f2418', '#3fcf8e', '#e3ff9c'], ['#1c1c2b', '#8d93b8', '#f3f1ff'], ['#1a0b0b', '#a32626', '#e8d3c4'], ['#0d2340', '#f05fa8', '#7fe3ff']];
const KEYS = ['4A', '8A', '9A', '5A', '10B', '7A', '8B', '3A', '4B', '2A', '11B', '9B', '6A', '5B', '1A', '12B'];
const SCENES = [['Neon after midnight', 'City lights, slow synths and nobody in a hurry.'], ['Kitchen dancing', 'Warm grooves with a bass that does the cooking.'],
  ['Sunday, no plans', 'Soft voices, open windows, second coffee.'], ['Rain on the skylight', 'Piano and strings for a grey afternoon.'],
  ['Open road', 'Guitars that get louder past the city limits.'], ['Small hours jazz', 'Brushed drums and a trumpet around the corner.'],
  ['Full power', 'Everything at eleven, from the first beat.'], ['Floating', 'Long tones that forget what time it is.']];
const MIXES = ['Late Night, Slow Neon', 'Second Coffee', 'The Long Way Home', 'Rain on the Skylight', 'Friday, Finally', 'Small Hours'];
const REASONS = ['Brushed drums and a low trumpet keep the opening close and quiet.', 'Picks up the same key, with a warmer bass underneath.', 'You played this a lot last spring, and it fits the hour.',
  'A little more pulse, so the middle of the mix can breathe.', 'New to you: the same hushed vocals as the song before.', 'Lets the energy drop again with a long, soft ending.'];
const FACTS = [['ai', 'Night owl', 'Slow Neon was the first record Marlowe & the Night Shift made after moving into an old cinema. You played it three times this month, always after ten, which is exactly where it belongs.'],
  ['library', 'Your library', 'You own 3 albums by this band. This song is your most played one, with 14 plays.'],
  ['recording', 'Recording', 'Recorded in two nights, with the whole band in one room and no overdubs.'],
  ['similar', 'If you like this', 'In your library: Tomas Erikson Trio and Odette Laurent.']];
const LYRICS = ['The last tram sings around the bend', 'and every window learns my name', 'I keep the change, I keep the time', 'I keep the lights on just the same', '',
  'Slow neon, slow neon', 'paint the river while it sleeps', 'Slow neon, slow neon', 'what the morning takes, you keep', '', 'A paper cup, a borrowed coat', 'a song that nobody requests', 'We walk the long way, one more street', 'and let the city do the rest'];

let turn = 0;
const pick = (list) => list[turn++ % list.length];
const flat = ALBUMS.flatMap((a, n) => a[4].map((title, s) => ({ n, s, title, artist: a[0], album: a[1], year: a[2], genre: a[3] })));
const song = (i) => flat[(i * 7) % flat.length];
const key = (n) => `demo::${n}`;

const track = (i, more = {}) => {
  const s = song(i), e = 0.16 + 0.66 * Math.sin((i / 24) * Math.PI) ** 1.4;
  return { rating_key: `song::${s.n}.${s.s}`, album_key: key(s.n), image_key: key(s.n), title: s.title, artist: s.artist, album: s.album, year: s.year,
    duration_ms: 190_000 + ((i * 37) % 120) * 1000, bpm: Math.round(80 + 34 * Math.sin((i / 24) * Math.PI) + ((i * 7) % 5) * 2), camelot: KEYS[s.n], energy: Number((e + ((i * 13) % 9) / 90).toFixed(2)), taste: 0.6 + ((i * 7) % 30) / 100,
    reason: REASONS[i % REASONS.length], group: ['heard', 'artist', 'heard', 'new'][i % 4], ending: ['fade', 'cold', 'fade'][i % 3], favourite: i % 9 === 1, banned: false, heard: false, skipped: false, ...more };
};
const uniqueTracks = (count) => Array.from({ length: count }, (_, i) => track(i));

/// Puts made-up names in the place of the test names, one song or album at a time.
function rename(value, name = '') {
  if (Array.isArray(value)) {
    if (['favourites', 'lately', 'missed', 'moment', 'artists', 'seeds'].includes(name)) return value.map(() => pick(ALBUMS)[0]);
    if (name === 'finds') return value.map(() => { const a = pick(ALBUMS); return `${a[0]} - ${a[4][0]}`; });
    if (name === 'genres' && typeof value[0] === 'string') return [...new Set(value.map(() => pick(ALBUMS)[3]))].slice(0, 3);
    if (name === 'art_keys') return value.map(() => key(turn++ % ALBUMS.length));
    return value.map(v => rename(v, name));
  }
  if (!value || typeof value !== 'object') return value;
  const out = Object.fromEntries(Object.entries(value).map(([k, v]) => [k, rename(v, k)]));
  if (typeof value.artist === 'string') {
    const n = turn++ % ALBUMS.length, a = ALBUMS[n];
    Object.assign(out, { artist: a[0] }, 'album' in value && { album: a[1] }, 'title' in value && { title: a[4][n % 3] }, 'album_key' in value && { album_key: key(n) },
      'art_key' in value && { art_key: key(n) }, 'image_key' in value && { image_key: key(n) }, 'imageURL' in value && { imageURL: `/api/art/${key(n)}` }, 'year' in value && { year: a[2] });
  }
  return out;
}

function galaxy() {
  let seed = 11;
  const rnd = () => { seed = (seed * 16807) % 2147483647; return seed / 2147483647; };
  const bell = () => (rnd() + rnd() + rnd() + rnd() - 2) / 2;
  const genres = ['jazz', 'folk', 'rock', 'ambient', 'electronic', 'soul', 'indie', 'latin', 'classical', 'pop'];
  const d = { ids: [], x: [], y: [], key: [], energy: [], bpm: [], year: [], plays: [], live: [], days_ago: [], genre: [], genres, trail: [], building: false };
  for (let i = 0; i < 14_000; i += 1) {
    const g = Math.floor(rnd() ** 1.25 * genres.length), part = Math.floor(rnd() * 3), arm = (g / genres.length) * Math.PI * 2 + part * 0.33, far = 650 + part * 330 + (g % 3) * 90;
    const loose = rnd() < 0.12 ? 3 : 1;
    d.ids.push(`star::${i}`);
    d.x.push(Math.round(Math.max(60, Math.min(4035, 2048 + Math.cos(arm) * far + bell() * 420 * loose))));
    d.y.push(Math.round(Math.max(60, Math.min(4035, 2048 + Math.sin(arm) * far + bell() * 420 * loose))));
    d.genre.push(g); d.key.push(Math.floor(rnd() * 24)); d.energy.push(Math.round(20 + ((g * 17) % 50) + rnd() * 30)); d.bpm.push(Math.round(70 + rnd() * 80));
    d.year.push(Math.round(1960 + rnd() * 65)); d.plays.push(rnd() < 0.3 ? Math.round(rnd() * 40) : 0); d.live.push(0); d.days_ago.push(rnd() < 0.3 ? Math.round(rnd() * 900) : -1);
  }
  return { ...d, count: d.ids.length, analysed: 24_680, total: 24_702 };
}

export function demoFixtures(fixtures) {
  const text = JSON.stringify(fixtures).replaceAll('"version":"example"', '"version":"clap-laion-v3"').replaceAll('example-model', 'mistral-small-latest').replaceAll('plex_roon', 'roon').replaceAll('Woonkamer', 'Living Room').replaceAll('Keuken', 'Kitchen')
    .replaceAll('Ochtendmix', 'Morning Mix').replaceAll('Avondmix', 'Evening Mix').replaceAll('Weekendmix', 'Weekend Mix').replaceAll('woensdagmiddag', 'Wednesday evening').replaceAll('donderdagmiddag', 'Thursday evening').replaceAll('Voorbeeldbron', 'Apple Intelligence');
  const f = rename(JSON.parse(text));
  const at = (day, hour) => `2026-12-${day}T${hour}:00Z`;

  f['/api/sonic/scenes'].scenes.forEach((s, i) => Object.assign(s, { id: `scene-${i}`, title: SCENES[i][0], tagline: SCENES[i][1], track_count: 400 + i * 173, art_keys: [0, 1, 2, 3].map(k => key(((i * 4 + k * (i < 4 ? 1 : 5)) * 5) % ALBUMS.length)) }));
  f['/api/results'].results.forEach((r, i) => Object.assign(r, { id: `mix-${i}`, title: MIXES[i], subtitle: '25 tracks', prompt: 'slow neon, brushed drums, nothing loud', art_key: key((i * 3) % ALBUMS.length), art_rating_key: null }));
  f['/api/results/*'] = { ...f['/api/results'].results[0], title: MIXES[0], prompt: 'Late evening, slow neon, brushed drums and a few songs I forgot I had', request_json: '{}', track_count: 25,
    subtitle: 'Starts close and quiet, finds a pulse around the tenth song, and leaves you with a piano in an empty room.', snapshot_json: JSON.stringify(uniqueTracks(25)) };
  const plans = [['Daypart Mix · Wednesday evening', 'dayparts', 6, 0], ['Discovery Mix', 'weekly', 8, 1], ['Morning Coffee', 'daily', 7, 0], ['Friday, Finally', 'weekly', 17, 4], ['Sunday, No Plans', 'weekly', 9, 6]];
  f['/api/schedules'].schedules.forEach((s, i) => Object.assign(s, { id: `plan-${i}`, playlist_title: plans[i][0], frequency: plans[i][1], hour: plans[i][2], weekday: plans[i][3], is_running: false,
    prompt: 'Music that fits the moment: the day, the hour and the weather outside.', last_run_at: at(30, '17:02'), next_run_at: at(31, `0${6 + i}:00`) }));
  Object.assign(f['/api/dayparts'], { now: 'Wednesday evening', coming: 'Wednesday evening', schedule_ids: ['plan-0'], schedules: [f['/api/schedules'].schedules[0]], coming_moment: { weekday: 2, daypart: 'avond', label: 'Wednesday evening' }, weather: { nl: 'sneeuw', en: 'light snow', rain_mm: 0.4, temp: 1 } });
  Object.assign(f['/api/schedules/*'], { narrative: 'An easy pulse carries you from the last mail to the first glass of wine.', tracks: uniqueTracks(12), moment_label: 'Wednesday evening' });
  Object.assign(f['/api/dj/host'], { text: FACTS[0][2], transition: null, cards: FACTS.map(([kind, tag, words], i) => ({ kind, tag, text: words, full_text: words, ai: i === 0, source: i === 0 ? 'AI DJ' : 'Your library', url: null, artists: [] })) });
  f['/api/lyrics'] = { isInstrumental: false, plain: LYRICS.join('\n'), synced: LYRICS.map((words, i) => ({ time: 44 + i * 5.2, text: words })) };
  f['/api/roon/now'].zones.forEach((z, i) => { const t = track(i * 3); Object.assign(z, { title: i ? t.title : 'Slow Neon', artist: i ? t.artist : ALBUMS[0][0], album: i ? t.album : 'Slow Neon', rating_key: `song::${i}`, album_key: key(i ? 3 : 0), art_key: key(i ? 3 : 0), image_key: null, position: 82, length: 254, state: i ? 'paused' : 'playing' }); });
  f['/api/roon'].zones.forEach((z, i) => { z.now_playing = f['/api/roon/now'].zones[i].title; });
  Object.assign(f['/api/track/nerds'], { title: 'Slow Neon', artist: ALBUMS[0][0], album: 'Slow Neon', year: 2019, genres: ['Jazz'], bpm: 84, camelot: '4A' });
  const sections = ['Their brushed drums sit close to Tomas Erikson Trio, which you played 61 times.', 'Same dusky synths as Low Orbit, with a human voice on top.', 'Three of your favourite folk records share a producer with this one.', 'You own everything around it, except this album.', 'Close in sound to what you play on Sunday mornings.', 'Loved by listeners of Kestrel, and new to your library.'];
  f['/api/discovery/recommendations'].forEach((r, i) => { r.explanation = sections[i % sections.length]; r.genres = r.genres.slice(0, 2); });
  f['/api/discover/news'].items = [];
  Object.assign(f['/api/library/stats/cached'], { total_tracks: 24_680 });
  f['/api/library/stats/cached'].decades?.forEach((d, i) => { d.name = `${1970 + i * 10}s`; });
  f['/api/library/stats/cached'].genres?.forEach((g, i) => { g.name = g.genre = ALBUMS[i][3]; });
  Object.assign(f['/api/taste/story'], { headline: 'Late jazz, early folk', summary: 'You keep the quiet records for after dark and let guitars in at the weekend. Six in ten songs are old friends; the rest you find on Wednesday evenings.' });
  const p = f['/api/taste/profile'];
  p.albums = Object.fromEntries(ALBUMS.map((a, n) => [a[0], key(n)]));
  Object.assign(p.profile, { favourites: ALBUMS.slice(0, 8).map(a => a[0]), lately: ALBUMS.slice(4, 12).map(a => a[0]), genres: ['Jazz', 'Folk', 'Electronic'] });
  const y = f['/api/year-in-review'];
  y.top_artists.forEach((a, i) => Object.assign(a, { artist: ALBUMS[i][0], album_key: key(i), plays: 214 - i * 27 }));
  y.top_tracks.forEach((s, i) => Object.assign(s, { title: ALBUMS[i][4][0], artist: ALBUMS[i][0], album: ALBUMS[i][1], album_key: key(i), plays: 41 - i * 4 }));
  y.top_genres = ['Jazz', 'Folk', 'Electronic', 'Rock', 'Soul', 'Classical'].map((genre, i) => ({ genre, plays: 1480 - i * 210 }));
  Object.assign(y, { total_plays: 6240, distinct_artists: 612, distinct_tracks: 2480, estimated_minutes: 23_400, longest_streak: 34, peak_hour: 22, biggest_day: { date: '2026-06-12', count: 96 } });
  y.daily.forEach((d, i) => { const wave = Math.sin(i / 23) + Math.sin(i / 7) * 0.6; d.count = Math.max(0, Math.round(16 + wave * 13 + ((i * 29) % 17))); });
  Object.assign(f['/api/year-in-review/story'], { headline: 'A year that got quieter, and better', persona: 'The after-hours listener', highlight: 'On 12 June you played 96 songs in one day.', paragraphs: ['Marlowe & the Night Shift led the year with 214 plays, most of them after ten in the evening.', 'Folk took over in spring, and by autumn every Sunday started with Ivy Calloway.'] });
  f['/api/lyric-themes/top'].themes = ['longing', 'freedom', 'night', 'homesick', 'love', 'farewell'].map((theme, i) => ({ theme, count: 152 - i * 19 }));
  f['/api/listening/week'].playlists.forEach((l, i) => { l.name = plans[i % plans.length][0]; });
  f['/api/sonic/galaxy'] = galaxy();
  f['/api/sonic/search'] = null;
  f['POST /api/sonic/search'] = { tracks: uniqueTracks(12) };
  f['POST /api/dj/fit'] = { fits: Array.from({ length: 24 }, (_, i) => ({ fit: [5, 4, 4, 5, 3][i % 5], tempo_change: ((i * 7) % 9) - 3, key_relation: ['same', 'near', 'near'][i % 3], ending: 'fade' })) };
  f['POST /api/sonic/tracks'] = { tracks: [track(0)] };
  Object.assign(f['/api/analyzer/overview'], { music_path: '/Volumes/Music', status: 'Ready' });
  f['/api/artist/story'] = { available: false };
  const facts = f['/api/enrichment/items'];
  facts.items = ALBUMS.slice(0, 10).map((a, n) => ({ ...facts.items[n % 2], title: a[0], artist: a[0], art_key: key(n), wiki_key: null, fetched_at: at(30, `${20 - n}:15`) }));
  Object.assign(facts, { total: 612, counts: { all: 612, found: 548, empty: 41, missing: 23 }, sources: facts.sources.map((x, i) => ({ ...x, found: [520, 401, 498, 377, 0][i] })) });
  Object.assign(f['/api/enrichment/item'], { artist: ALBUMS[0][0], title: ALBUMS[0][0] });
  return f;
}

/// A drawn sleeve: twelve kinds of pictures in sixteen colours.
export function demoCover(name) {
  const n = Number((name.match(/demo::(\d+)/) || [])[1] ?? [...name].reduce((s, c) => s + c.charCodeAt(0), 0) % ALBUMS.length) % ALBUMS.length;
  const [artist, album] = ALBUMS[n], [dark, mid, light] = PALETTES[n], id = `c${n}`;
  const many = (count, draw) => Array.from({ length: count }, (_, i) => draw(i)).join('');
  const art = [
    () => `<circle cx="300" cy="250" r="150" fill="url(#${id}b)"/>${many(7, i => `<rect x="0" y="${290 + i * 26}" width="600" height="${4 + i * 2.4}" fill="${dark}"/>`)}<rect y="400" width="600" height="200" fill="${mid}" opacity=".18"/>`,
    () => many(6, i => `<path d="M0 ${330 + i * 40}C150 ${230 + i * 46} 320 ${420 + i * 22} 600 ${280 + i * 46}V600H0Z" fill="${i % 2 ? mid : light}" opacity="${0.16 + i * 0.09}"/>`) + `<circle cx="430" cy="150" r="54" fill="${light}"/>`,
    () => many(9, i => `<path d="M-40 ${200 + i * 44}q80 -60 160 0t160 0 160 0 160 0" fill="none" stroke="${i % 3 ? mid : light}" stroke-width="${16 - i}"/>`),
    () => `<path d="M0 430L150 220 250 350 380 160 600 420V600H0Z" fill="${mid}" opacity=".6"/><path d="M0 500L120 380 260 470 430 320 600 480V600H0Z" fill="${dark}"/>${many(5, i => `<path d="M0 ${90 + i * 22}Q300 ${10 + i * 40} 600 ${110 + i * 18}" stroke="${light}" stroke-width="${10 - i}" opacity="${0.5 - i * 0.07}" fill="none"/>`)}`,
    () => many(25, i => `<circle cx="${100 + (i % 5) * 100}" cy="${90 + Math.floor(i / 5) * 90}" r="${14 + ((i * 7) % 5) * 7}" fill="${[mid, light, mid][i % 3]}" opacity="${0.55 + (i % 4) * 0.14}"/>`),
    () => `<rect x="120" y="70" width="360" height="390" fill="${light}"/><rect x="150" y="100" width="140" height="330" fill="${dark}"/><rect x="310" y="100" width="140" height="330" fill="${mid}"/><circle cx="380" cy="190" r="40" fill="${light}"/>`,
    () => many(11, i => `<path d="M${40 + i * 52} 600V${430 - ((i * 53) % 190)}" stroke="${i % 2 ? mid : light}" stroke-width="7"/><ellipse cx="${40 + i * 52}" cy="${400 - ((i * 53) % 190)}" rx="24" ry="56" fill="${i % 2 ? mid : light}" opacity=".85"/>`),
    () => many(8, i => `<ellipse cx="300" cy="260" rx="${40 + i * 32}" ry="${16 + i * 15}" fill="none" stroke="${i % 2 ? mid : light}" stroke-width="4" transform="rotate(${i * 11 - 30} 300 260)"/>`) + `<circle cx="300" cy="260" r="34" fill="${light}"/>`,
  ][n % 8]();
  return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 600 600" width="600" height="600"><defs><linearGradient id="${id}a" x1="0" y1="0" x2=".6" y2="1"><stop offset="0" stop-color="${n >= 8 ? mid : dark}"/><stop offset="1" stop-color="${dark}"/></linearGradient><linearGradient id="${id}b" x1="0" y1="0" x2="0" y2="1"><stop stop-color="${light}"/><stop offset="1" stop-color="${mid}"/></linearGradient></defs>
<rect width="600" height="600" fill="url(#${id}a)"/><g${n >= 8 ? ' transform="rotate(180 300 270)"' : ''}>${art}</g><rect y="488" width="600" height="112" fill="${dark}" opacity=".78"/>
<g font-family="Helvetica Neue,Arial,sans-serif" fill="${light}"><text x="36" y="538" font-size="${Math.min(36, 900 / album.length)}" font-weight="700">${album.replace('&', '&amp;')}</text><text x="36" y="572" font-size="21" opacity=".85">${artist.replace('&', '&amp;')}</text></g></svg>`;
}
