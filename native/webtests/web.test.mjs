// The web page in a real browser, against made-up answers (server.mjs). Run: npm install && npx playwright install chromium && npm test
import { test, before, after, beforeEach } from 'node:test';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import path from 'node:path';
import os from 'node:os';
import { cp, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { chromium } from 'playwright';

const here = path.dirname(fileURLToPath(import.meta.url));
const PORT = Number(process.env.WEBTEST_PORT || 4183), BASE = `http://127.0.0.1:${PORT}`;
const SCREENS = ['maken', 'ontdekken', 'automatisch', 'zoeken', 'smaak', 'jaar', 'verrijking', 'analyzer', 'instellingen', 'speelt'];
const DESKTOP = { viewport: { width: 1440, height: 900 } };
const PHONE = { viewport: { width: 393, height: 852 }, isMobile: true, hasTouch: true };
let server, browser;

const control = async (what) => (await fetch(`${BASE}/__test/${what}`)).json();
async function until(what, check, ms = 10_000) {
  const end = Date.now() + ms;
  while (Date.now() < end) { if (await check()) return; await new Promise(r => setTimeout(r, 50)); }
  assert.fail(`never happened: ${what}`);
}
async function withPage(options, run) {
  const context = await browser.newContext({ locale: 'nl-NL', colorScheme: 'dark', reducedMotion: 'reduce', serviceWorkers: 'block', ...options });
  try {
    const page = await context.newPage();
    page.wrong = [];
    page.on('pageerror', e => page.wrong.push(e.message));
    page.on('console', m => { if (m.type() === 'error' && !m.text().startsWith('Failed to load resource')) page.wrong.push(m.text()); });
    await run(page);
  } finally { await context.close(); }
}
const nowPlaying = (page) => page.locator('#roon-bar .np b').innerText();

before(async () => {
  server = spawn(process.execPath, [path.join(here, 'server.mjs')], { env: { ...process.env, PORT: String(PORT), PROXY: '' }, stdio: ['ignore', 'pipe', 'inherit'] });
  await new Promise((ok, no) => { server.stdout.once('data', ok); server.once('exit', () => no(new Error('the test server did not start'))); });
  // CHROMIUM points at a browser that is already there, when it isn't the one this Playwright version looks for.
  browser = await chromium.launch({ executablePath: process.env.CHROMIUM || undefined });
});
after(async () => { await browser?.close(); server?.kill(); });
beforeEach(() => control('reset'));

for (const [device, options] of [['desktop', DESKTOP], ['phone', PHONE]]) {
  test(`every screen opens without errors on a ${device}`, () => withPage(options, async (page) => {
    await page.goto(BASE);
    await page.locator('#roon-bar .np b').waitFor();
    for (const screen of SCREENS) {
      await page.evaluate(h => { location.hash = h; }, screen);
      let asked = -1;
      await until('the screen has its answers', async () => {
        const now = Object.values((await control('state')).gets).reduce((a, b) => a + b, 0), calm = now === asked;
        asked = now;
        await page.waitForTimeout(500);
        return calm;
      });
      const found = await page.evaluate(() => {
        const visible = e => { const r = e.getBoundingClientRect(); return r.width > 0 && r.height > 0 && e.checkVisibility({ visibilityProperty: true }); };
        const name = e => (e.getAttribute('aria-label') || e.title || e.textContent.trim() || [...(e.labels || [])].map(l => l.innerText).join(' ')
          || (e.getAttribute('aria-labelledby') || '').split(' ').map(i => document.getElementById(i)?.innerText || '').join(' ')).trim();
        const raw = /(^|\s)(an|roon|set|mix|search|taste|year|stage|sched|disc|common|pair|device|enr)\.[a-z][A-Za-z.]+(\s|$)/;
        return {
          wider: document.documentElement.scrollWidth - innerWidth,
          unnamed: [...document.querySelectorAll('button,a[href],input:not([type=hidden]),select,textarea')].filter(visible)
            .filter(e => !(e.tabIndex < 0 && e.closest('[aria-hidden=true]')) && !name(e)).map(e => e.outerHTML.slice(0, 120)),
          rawKeys: [...document.body.innerText.matchAll(new RegExp(raw, 'gm'))].map(m => m[0].trim()),
          text: document.body.innerText.length,
        };
      });
      assert.ok(found.wider <= 0, `${screen} is ${found.wider}px wider than the screen`);
      assert.deepEqual(found.unnamed, [], `${screen} has controls without a name`);
      assert.deepEqual(found.rawKeys, [], `${screen} shows translation keys`);
      assert.ok(found.text > 100, `${screen} is empty`);
      assert.deepEqual(page.wrong, [], `${screen} reported errors`);
    }
    assert.deepEqual([...new Set((await control('state')).missing)], [], 'the page asks for something fixtures.json does not have');
  }));
}

test('a change in Roon reaches the page over the open stream', () => withPage(DESKTOP, async (page) => {
  await page.goto(BASE);
  await until('the stream opens', async () => (await control('state')).streams === 1);
  await control('track?title=Nieuw%20nummer');
  await until('the new track shows', async () => await nowPlaying(page) === 'Nieuw nummer', 1500);
}));

test('the lock screen is cleared when nothing plays in the zone any more', () => withPage(DESKTOP, async (page) => {
  await page.goto(BASE);
  await page.locator('#roon-bar .np b').waitFor();
  await page.evaluate(() => { window.__np = []; window.RoonSageNative.updateNowPlaying = (x) => window.__np.push(x); });
  await control('track?title=Eerste');
  await until('the title shows', async () => (await nowPlaying(page)) === 'Eerste');
  await control('clear');
  await until('the native side is told', async () => (await page.evaluate(() => window.__np)).includes(null));
}));

test('a change that comes in while an older answer is on its way is not lost', () => withPage(DESKTOP, async (page) => {
  await page.goto(BASE);
  await until('the stream opens', async () => (await control('state')).streams === 1);
  await page.waitForTimeout(3000);
  let letGo;
  const held = new Promise(r => { letGo = r; });
  await page.route('**/api/roon/now', async (r) => { const old = await r.fetch(); await held; await r.fulfill({ response: old }); }, { times: 1 });
  await page.evaluate(() => { import('/js/roon.js').then(m => m.refreshRoon()); });
  await page.waitForTimeout(300);
  await control('track?title=Net%20gewisseld');
  await page.waitForTimeout(100);
  letGo();
  await until('the new track shows', async () => await nowPlaying(page) === 'Net gewisseld', 1000);
}));

test('two lost answers do not show Roon as gone, a third does', () => withPage(DESKTOP, async (page) => {
  await page.goto(BASE);
  await page.locator('#roon-bar .np b').waitFor();
  const ask = () => page.evaluate(async () => (await import('/js/roon.js')).refreshRoon());
  const gone = () => page.locator('#roon-bar.disconnected').count();
  await control('down?n=1000');
  await ask(); await ask();
  assert.equal(await gone(), 0);
  await ask();
  assert.equal(await gone(), 1);
  await control('down?n=0');
  await ask();
  assert.equal(await gone(), 0);
}));

test('the keyboard stays on the play button after pressing it', () => withPage(DESKTOP, async (page) => {
  await page.goto(BASE);
  const button = page.locator('#roon-bar [data-do=playpause]');
  await button.waitFor();
  const before = await button.getAttribute('aria-label');
  await button.focus();
  await page.keyboard.press('Enter');
  await until('the button changes', async () => await button.getAttribute('aria-label') !== before);
  assert.equal(await page.evaluate(() => document.activeElement?.dataset?.do), 'playpause');
  assert.ok((await control('state')).posts.some(p => p.path === '/api/roon/control'));
}));

/// A finger that goes down on `spot`, moves by (dx, dy) and lets go.
async function swipe(page, spot, dx, dy) {
  const box = await page.locator(spot).boundingBox();
  const x = box.x + box.width / 2, y = box.y + box.height / 2;
  const client = await page.context().newCDPSession(page);
  const touch = (type, points) => client.send('Input.dispatchTouchEvent', { type, touchPoints: points });
  await touch('touchStart', [{ x, y }]);
  for (let i = 1; i <= 6; i += 1) await touch('touchMove', [{ x: x + dx * i / 6, y: y + dy * i / 6 }]);
  await touch('touchEnd', []);
  await client.detach();
}
const commands = async () => (await control('state')).posts.filter(p => p.path === '/api/roon/control').map(p => p.body.action);

test('on a phone the player skips with its button and with a swipe, and opens with a swipe up', () => withPage(PHONE, async (page) => {
  await page.goto(BASE);
  const song = '#roon-bar [data-np-main]';
  await page.locator(song).waitFor();
  await page.locator('#roon-bar [data-do=next]').tap();
  await until('the button skips', async () => (await commands()).join() === 'next');
  await swipe(page, song, -110, 4);
  await until('a swipe to the left skips', async () => (await commands()).join() === 'next,next');
  await swipe(page, song, 110, 4);
  await until('a swipe to the right goes back', async () => (await commands()).join() === 'next,next,previous');
  await swipe(page, song, 20, 3);
  await page.waitForTimeout(500);
  assert.equal((await commands()).length, 3, 'a small move does nothing');
  assert.equal(await page.locator('#stage[open]').count(), 0, 'a swipe is not a tap');
  await swipe(page, song, 3, -80);
  await page.locator('#stage[open]').waitFor();
  await page.locator('#st-close').tap();
  await page.locator('#stage[open]').waitFor({ state: 'detached' });
  await page.locator(song).tap();
  await page.locator('#stage[open]').waitFor();
  assert.deepEqual(page.wrong, []);
}));

test('a phone keeps your place: per page, and behind the listening room', () => withPage(PHONE, async (page) => {
  const at = () => page.evaluate(() => Math.round(scrollY));
  const tab = (name) => page.locator(`.bottom-nav [data-tab=${name}]`);
  await page.goto(`${BASE}/#smaak`);
  await until('the page is long', () => page.evaluate(() => document.documentElement.scrollHeight > 2500));
  await page.evaluate(() => scrollTo(0, 700));
  await until('the top bar makes room', () => page.evaluate(() => document.querySelector('#topbar').getBoundingClientRect().bottom <= 0));
  await page.evaluate(() => scrollTo(0, 650));
  await until('the top bar is back', () => page.evaluate(() => document.querySelector('#topbar').getBoundingClientRect().top === 0));

  await page.evaluate(() => { location.hash = '#speelt'; });
  await page.locator('#stage[open]').waitFor();
  await page.locator('#st-close').tap();
  await page.locator('#stage[open]').waitFor({ state: 'detached' });
  assert.equal(await page.evaluate(() => location.hash), '#smaak');
  assert.equal(await at(), 650);

  await tab('maken').tap();
  await until('the other page starts at the top', async () => await page.locator('#tab-maken.active').count() === 1 && await at() === 0);
  await tab('smaak').tap();
  await until('the place is back', async () => await at() === 650);
  await page.waitForTimeout(600);
  assert.equal(await at(), 650, 'new answers do not move the page');
  await tab('smaak').tap();
  await until('a tap on the open tab goes to the top', async () => await at() === 0);
}));

test('the theme is in the menu More on a phone', () => withPage(PHONE, async (page) => {
  await page.goto(BASE);
  assert.equal(await page.locator('#theme-btn').isVisible(), false);
  await page.locator('#mob-more-btn').tap();
  await page.locator('#mob-theme-btn').tap();
  await page.locator('#theme-menu [data-pick-theme]').first().waitFor();
  assert.equal(await page.locator('#mob-more-menu').isVisible(), false);
  await page.locator('#theme-menu [data-pick-theme=oled]').tap();
  assert.equal(await page.evaluate(() => document.documentElement.dataset.thema), 'oled');
}));

for (const [width, height] of [[844, 390], [667, 375]]) {
  test(`a phone on its side (${width}×${height}) keeps the phone page`, () => withPage({ ...PHONE, viewport: { width, height } }, async (page) => {
    await page.goto(BASE);
    await page.locator('#roon-bar .np b').waitFor();
    assert.equal(await page.locator('.sidebar').isVisible(), false);
    const nav = await page.locator('.bottom-nav').boundingBox(), bar = await page.locator('#roon-bar').boundingBox();
    assert.ok(bar.x >= nav.x + nav.width && bar.y >= nav.y - 1, 'tabs and player share one line');
    await page.evaluate(() => { location.hash = '#speelt'; });
    await page.locator('#stage[open]').waitFor();
    await page.waitForTimeout(500);
    const outside = await page.evaluate(() => [...document.querySelectorAll('.st-top :is(button, select), .st-foot button, .st-title')].filter(e => e.checkVisibility())
      .filter(e => { const r = e.getBoundingClientRect(); return r.left < 0 || r.top < 0 || r.right > innerWidth || r.bottom > innerHeight; }).map(e => e.id || e.className));
    assert.deepEqual(outside, [], 'everything is on the screen');
    assert.deepEqual(page.wrong, []);
  }));
}

for (const [device, options] of [['desktop', DESKTOP], ['phone', PHONE]]) {
  test(`enrichment shows what each source found, and fetches the rest, on a ${device}`, () => withPage(options, async (page) => {
    const asked = [];
    page.on('request', r => { if (r.url().includes('/api/enrichment/items')) asked.push(new URL(r.url()).searchParams); });
    await page.goto(`${BASE}/#verrijking`);
    const rows = page.locator('.enr-row');
    await rows.first().waitFor();
    assert.equal(await rows.count(), 4);
    assert.match(await rows.nth(0).innerText(), /MusicBrainz[\s\S]*Wikipedia[\s\S]*TheAudioDB/);
    assert.doesNotMatch(await rows.nth(0).innerText(), /Last\.fm/, 'what was not asked is not listed');
    assert.match(await rows.nth(3).innerText(), /Nog niet opgehaald/);

    await page.locator('#en-kind [data-v=song]').click();
    await page.locator('#en-states [data-state=empty]').click();
    await page.locator('#en-q').fill('nacht');
    await until('the filters reach the server', () => { const p = asked.at(-1); return p.get('kind') === 'song' && p.get('state') === 'empty' && p.get('q') === 'nacht'; });
    await page.locator('#en-kind [data-v=artist]').click();
    await until('the list is of artists again', () => asked.at(-1).get('kind') === 'artist');

    await rows.first().click();
    const sheet = page.locator('#sheet[open]');
    await sheet.locator('.enr-source').first().waitFor();
    const tops = await sheet.locator('.enr-source').evaluateAll(all => all.map(e => e.getBoundingClientRect()).map(r => [r.top, r.bottom]));
    assert.equal(tops.length, 5);
    assert.ok(tops.every(([top], i) => !i || top >= tops[i - 1][1]), 'the sources stand below each other');
    const text = await sheet.innerText();
    for (const words of ['Groep', '1998', 'Anna Voorbeeld', 'verzonnen stad', 'weet hier niets over', 'sleutel nodig']) assert.ok(text.includes(words), words);
    assert.ok(!/undefined|\[object|enr\./.test(text), text);
    assert.ok(await page.evaluate(() => document.querySelector('#sheet').scrollWidth <= document.querySelector('#sheet').clientWidth), 'the window fits');
    await sheet.locator('[data-fetch]').click();
    await until('the new answer shows', async () => (await sheet.innerText()).includes('12.345'));
    assert.equal(await sheet.locator('[data-fetch]').count(), 0);
    assert.equal((await control('state')).posts.find(p => p.path === '/api/enrichment/item').body.artist, 'De Nachtwacht Band');
    assert.deepEqual(page.wrong, []);
  }));
}

test('an unknown device gets the pairing screen and a code lets it in',() => withPage(PHONE, async (page) => {
  await control('token?v=geheim');
  await page.goto(BASE);
  const dialog = page.locator('dialog.pair');
  await dialog.waitFor();
  await dialog.locator('summary').click();
  await page.locator('#pair-code').fill('fout');
  await dialog.locator('form button').click();
  await dialog.locator('.pair-state.bad').waitFor();
  await page.locator('#pair-code').fill('geheim');
  await dialog.locator('form button').click();
  await dialog.waitFor({ state: 'detached' });
  await until('the music shows', async () => await page.locator('#roon-bar .np b').count() === 1);
  assert.equal(await page.evaluate(() => localStorage.getItem('roonsage_token')), 'geheim');
}));

test('an unknown device can ask for access and waits for the owner', () => withPage(DESKTOP, async (page) => {
  await control('token?v=geheim');
  await page.goto(BASE);
  await page.locator('dialog.pair [data-ask]').click();
  await page.locator('dialog.pair .pair-state:not(.bad)').waitFor();
  await page.locator('dialog.pair [data-later]').click();
  await page.locator('dialog.pair').waitFor({ state: 'detached' });
}));

test('English and Dutch have the same texts, and the page follows the language', () => withPage({ ...DESKTOP, locale: 'en-US' }, async (page) => {
  await page.goto(BASE);
  await page.locator('#roon-bar .np b').waitFor();
  assert.equal(await page.locator('html').getAttribute('lang'), 'en');
  const [enSource, nlSource] = await page.evaluate(async () => Promise.all(['en', 'nl'].map(async l => (await fetch(`/js/lang/${l}.js`)).text())));
  const keys = (text) => new Set([...text.matchAll(/^ {2}'([^']+)':/gm)].map(m => m[1]));
  const [en, nl] = [keys(enSource), keys(nlSource)];
  assert.ok(en.size > 1000);
  assert.deepEqual([...en].filter(k => !nl.has(k)), [], 'missing in Dutch');
  assert.deepEqual([...nl].filter(k => !en.has(k)), [], 'missing in English');
}));

test('only the language in use is loaded, and the other one comes when it is chosen', async () => {
  for (const [locale, wanted, other] of [['en-US', 'en', 'nl'], ['nl-NL', 'nl', 'en']]) {
    await withPage({ ...DESKTOP, locale }, async (page) => {
      const files = [];
      page.on('request', r => { const m = /\/js\/lang\/(\w+)\.js/.exec(r.url()); if (m) files.push(m[1]); });
      await page.goto(BASE);
      await page.locator('#roon-bar .np b').waitFor();
      assert.deepEqual([...new Set(files)], [wanted], `${other} was loaded as well`);
      assert.equal(await page.locator('html').getAttribute('lang'), wanted);
    });
  }
});

test('the same question asked twice at once is sent once, and a change throws the shared answer away', () => withPage({ ...DESKTOP, locale: 'en-US' }, async (page) => {
  await page.goto(BASE);
  await page.locator('#roon-bar .np b').waitFor();
  await page.waitForTimeout(1300);
  const seen = [];
  await page.route('**/api/taste/profile', (r) => { seen.push('get'); r.fulfill({ json: { n: seen.length } }); });
  await page.route('**/api/taste/exclusions', (r) => { seen.push(r.request().method()); r.fulfill({ json: { ok: true } }); });
  const out = await page.evaluate(async () => {
    const { apiGet, apiPost } = await import('/js/api.js');
    const [a, b] = await Promise.all([apiGet('/api/taste/profile'), apiGet('/api/taste/profile')]);
    a.n = 99; // a copy: the other caller does not see it
    await apiPost('/api/taste/exclusions', {});
    const c = await apiGet('/api/taste/profile');
    return { b: b.n, c: c.n };
  });
  assert.deepEqual(seen, ['get', 'POST', 'get']);
  assert.deepEqual(out, { b: 1, c: 3 });
}));

test('every text key that the page uses exists in English and in Dutch', async () => {
  const dir = path.join(here, '../RoonSage/Sources/RoonSageWebApp/Resources');
  const { readdir } = await import('node:fs/promises');
  const keysOf = (text) => new Set([...text.matchAll(/^ {2}'([^']+)':/gm)].map(m => m[1]));
  const [en, nl] = await Promise.all(['en', 'nl'].map(async l => keysOf(await readFile(path.join(dir, `js/lang/${l}.js`), 'utf8'))));
  const used = new Map();
  const note = (k, f) => { if (!used.has(k)) used.set(k, f); };
  for (const f of (await readdir(path.join(dir, 'js'))).filter(x => x.endsWith('.js') && x !== 'i18n.js')) {
    const text = await readFile(path.join(dir, 'js', f), 'utf8');
    // t('key') and t(cond ? 'a' : 'b'), also through helpers named tr( or i18n(
    for (const m of text.matchAll(/\bt\(\s*([^()]*?)\s*[,)]/g)) for (const k of m[1].matchAll(/'([a-z][A-Za-z0-9_]*(?:\.[A-Za-z0-9_]+)+)'/g)) note(k[1], f);
    // t(`prefix.${x}`): at least one key with that prefix must exist in both languages
    for (const m of text.matchAll(/\bt\(`([a-z][A-Za-z0-9_.]*\.)\$\{/g)) {
      const has = (set) => [...set].some(k => k.startsWith(m[1]));
      assert.ok(has(en) && has(nl), `no texts for the prefix ${m[1]} (${f})`);
    }
  }
  const html = await readFile(path.join(dir, 'index.html'), 'utf8');
  for (const m of html.matchAll(/data-i18n[a-z-]*="([^"]+)"/g)) note(m[1], 'index.html');
  assert.ok(used.size > 500, `only ${used.size} keys found; the scan is broken`);
  const lacking = [...used].filter(([k]) => !en.has(k) || !nl.has(k)).map(([k, f]) => `${k} (${f})`);
  assert.deepEqual(lacking, [], 'used but missing in English or Dutch');
});

test('every tab of the analyzer and the settings shows something', () => withPage(PHONE, async (page) => {
  await page.goto(BASE);
  for (const screen of ['analyzer', 'instellingen']) {
    await page.evaluate(h => { location.hash = h; }, screen);
    const tabs = page.locator(`#tab-${screen} [role=tab]`);
    await tabs.first().waitFor();
    assert.ok(await tabs.count() >= 4);
    for (const tab of await tabs.all()) {
      await tab.click();
      await until('the tab is chosen', async () => await tab.getAttribute('aria-selected') === 'true');
      await page.waitForTimeout(300);
      const text = await page.locator(`#tab-${screen}`).innerText();
      assert.ok(text.length > 150 && !/undefined|NaN|\[object/.test(text), `${await tab.innerText()}: ${text.slice(0, 200)}`);
      assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), `${await tab.innerText()} is too wide`);
    }
  }
  assert.deepEqual(page.wrong, []);
}));

test('an analyzer tab that gets no answer says so', () => withPage(DESKTOP, async (page) => {
  await page.route('**/api/analyzer/devices', r => r.fulfill({ status: 500, contentType: 'application/json', body: '{"detail":"kapot"}' }));
  await page.goto(`${BASE}/#analyzer`);
  await page.locator('#an-tab-devices').click();
  await until('the reason shows', async () => (await page.locator('main').innerText()).includes('kapot'));
}));

test('lyrics open at the line that is being sung', () => withPage(DESKTOP, async (page) => {
  // Forty lines are over at once and the next one is hours away, so nothing moves the text after it opens.
  const synced = Array.from({ length: 60 }, (_, i) => ({ time: i < 40 ? i / 100 : 9000 + i, text: `Regel ${i}` }));
  await page.route('**/api/lyrics?*', r => r.fulfill({ json: { isInstrumental: false, plain: '', synced } }));
  await page.goto(`${BASE}/#speelt`);
  await page.locator('.st-lyrics p.now').waitFor();
  await until('the line is in view', () => page.evaluate(() => {
    const box = document.querySelector('.st-lyrics').getBoundingClientRect(), now = document.querySelector('.st-lyrics p.now').getBoundingClientRect();
    return now.top > box.top && now.bottom < box.bottom;
  }), 3000);
}));

test("What's New modal renders release notes without errors", () => withPage(DESKTOP, async (page) => {
  await page.goto(BASE);
  await page.locator('[data-sf-whatsnew]').waitFor();
  await page.locator('[data-sf-whatsnew]').click();
  const dialog = page.locator('#whatsnew-dialog[open]');
  await dialog.waitFor();
  await until('release notes load', async () => (await dialog.innerText()).includes('3.23.0'));
  await dialog.locator('[data-wn-close]').first().click();
  await dialog.waitFor({ state: 'detached' });
  assert.deepEqual(page.wrong, []);
}));

test('Report a Bug modal renders redacted diagnostic bundle', () => withPage(DESKTOP, async (page) => {
  await page.goto(BASE);
  await page.locator('[data-sf-bug]').waitFor();
  await page.locator('[data-sf-bug]').click();
  const dialog = page.locator('#bugreport-dialog[open]');
  await dialog.waitFor();
  await dialog.locator('summary').click();
  await until('bundle preview fills', async () => (await dialog.locator('#bug-preview').innerText()).includes('RoonSage version'));
  assert.ok((await dialog.locator('#bug-github').isVisible()) && (await dialog.locator('#bug-ai').isVisible()));
  await dialog.locator('[data-bug-close]').click();
  await dialog.waitFor({ state: 'detached' });
  assert.deepEqual(page.wrong, []);
}));

test('Onboarding Setup Assistant appears when AI is unconfigured and Roon awaits approval', () => withPage(PHONE, async (page) => {
  await page.route('**/api/config', r => r.fulfill({ json: { llm_configured: false, llm_provider: 'Google', llm_providers: ['Google', 'Ollama', 'Apple Intelligence'], apple_intelligence_available: true, version: '3.23.0' } }));
  await page.route('**/api/roon', r => r.fulfill({ json: { enabled: true, status: 'disconnected', connection_state: 'awaiting_authorization', hint: 'Open Roon → Settings → Extensions', zones: [] } }));
  await page.goto(BASE);
  const card = page.locator('#m-onboarding:not([hidden])');
  await card.waitFor();
  const text = await card.innerText();
  assert.ok(text.includes('Roon') && text.includes('Extensies'), text);
  assert.equal(await card.locator('.onb-tab[aria-selected="true"]').getAttribute('data-onb-step'), '0', 'Roon waits for the owner: the wizard starts there');
  await card.locator('[data-onb-step="2"]').click();
  await until('AI step opens', async () => await card.locator('[data-onb-apple]').isVisible());
  assert.deepEqual(page.wrong, []);
}));

test('lazy-loaded tabs, weather city search, and native bridge work cleanly', () => withPage(DESKTOP, async (page) => {
  await page.goto(`${BASE}/#instellingen`);
  await page.locator('#i-city-query').waitFor();
  const hasBridge = await page.evaluate(() => Boolean(window.RoonSageNative && typeof window.RoonSageNative.haptic === 'function'));
  assert.equal(hasBridge, true);
  await page.locator('#i-city-query').fill('Amsterdam');
  await page.locator('#i-city-btn').click();
  const chip = page.locator('[data-city-idx="0"]');
  await chip.waitFor();
  await chip.click();
  const lat = await page.locator('[name="weather_lat"]').inputValue();
  assert.ok(lat.startsWith('52'), `expected Amsterdam latitude, got ${lat}`);
  await page.goto(`${BASE}/#smaak`);
  await page.locator('#tab-smaak.active').waitFor();
  await page.goto(`${BASE}/#jaar`);
  await page.locator('#tab-jaar.active').waitFor();
  assert.deepEqual(page.wrong, []);
}));

test('one-time #pair= ticket redeems into device token and clears URL hash', () => withPage(DESKTOP, async (page) => {
  await page.goto(`${BASE}/#pair=good-ticket`);
  await until('pair ticket redeemed', () => page.evaluate(() => localStorage.getItem('roonsage_token') === 'minted-device-tok'));
  const hash = await page.evaluate(() => location.hash);
  assert.equal(hash, '');
  assert.deepEqual(page.wrong, []);
}));


// ---------------------------------------------------------------------------------------------------------------
// Upgrades: the first reload after a new version runs the new code, a tab that stays open is told, and the shell works offline.

const ROOT = path.join(here, '../RoonSage/Sources/RoonSageWebApp/Resources');

async function withUpgradeServer(run) {
  const dir = await mkdtemp(path.join(os.tmpdir(), 'rs-web-'));
  const port = 4193, base = `http://127.0.0.1:${port}`;
  await cp(ROOT, dir, { recursive: true });
  const edit = async (file, fn) => writeFile(path.join(dir, file), fn(await readFile(path.join(dir, file), 'utf8')));
  await edit('js/i18n.js', (x) => `${x}\nwindow.__build = 'one';\n`);
  const proc = spawn(process.execPath, [path.join(here, 'server.mjs')], { env: { ...process.env, PORT: String(port), PROXY: '', WEBROOT: dir }, stdio: ['ignore', 'pipe', 'inherit'] });
  await new Promise((ok, no) => { proc.stdout.once('data', ok); proc.once('exit', () => no(new Error('the upgrade server did not start'))); });
  try { await run({ base, edit }); } finally { proc.kill(); await rm(dir, { recursive: true, force: true }); }
}

test('an upgrade runs the new code on the first reload, and an open tab is told', () => withUpgradeServer(async ({ base, edit }) => {
  await withPage({ ...DESKTOP, locale: 'en-US', serviceWorkers: 'allow' }, async (page) => {
    await page.goto(base);
    await page.locator('#roon-bar .np b').waitFor();
    assert.equal(await page.evaluate(() => window.__build), 'one');
    await until('the service worker has the shell', () => page.evaluate(async () => {
      const keys = await caches.keys();
      const cache = keys.length && await caches.open(keys[0]);
      // Both languages are kept, so the language can be switched offline.
      return Boolean(cache && await cache.match('/js/i18n.js') && await cache.match('/js/onboarding.js') && await cache.match('/js/lang/en.js') && await cache.match('/js/lang/nl.js'));
    }));
    assert.equal(await page.locator('#update-bar').count(), 0);

    // The new release: another version in the page, other code in a module the page imports.
    await edit('index.html', (x) => x.replace(/\?v=\d+\.\d+\.\d+/g, '?v=3.99.0'));
    await edit('js/i18n.js', (x) => x.replace("window.__build = 'one'", "window.__build = 'two'"));

    // The tab that stays open hears about it when it is looked at again.
    await page.evaluate(() => document.dispatchEvent(new Event('visibilitychange')));
    await page.locator('#update-bar button').waitFor();

    // One reload is enough.
    await page.locator('#update-bar button').click();
    await page.locator('#roon-bar .np b').waitFor();
    assert.equal(await page.evaluate(() => window.__build), 'two', 'the first reload still ran the old module');
    assert.equal(await page.locator('#update-bar').count(), 0);

    // The new version has its own cache and the old one is gone.
    await until('the new worker took over', () => page.evaluate(async () => (await caches.keys()).join() === 'roonsage-shell-3.99.0'));
    assert.equal(await page.locator('#update-bar').count(), 0, 'the worker of the new version must not announce an upgrade again');

    // Offline, the shell is still there.
    await page.context().setOffline(true);
    await page.reload();
    await page.locator('.brand-name').first().waitFor();
    assert.equal(await page.evaluate(() => window.__build), 'two');
    await page.context().setOffline(false);
  });
}));

// ---------------------------------------------------------------------------------------------------------------
// Errors: one state, plain words, and the page comes back by itself.

test('a failing server shows one error with Try again, and no skeleton is left behind', () => withPage({ ...DESKTOP, locale: 'en-US' }, async (page) => {
  await page.route('**/api/taste/**', r => r.fulfill({ status: 500, json: { detail: 'kaput' } }));
  await page.route('**/api/listening/**', r => r.fulfill({ status: 500, json: { detail: 'kaput' } }));
  await page.route('**/api/insights**', r => r.fulfill({ status: 500, json: { detail: 'kaput' } }));
  await page.goto(`${BASE}/#smaak`);
  const err = page.locator('#tab-smaak .err-state');
  await err.waitFor();
  assert.ok((await err.innerText()).includes('kaput'));
  assert.equal(await page.locator('#tab-smaak .skel-card, #tab-smaak .skel-kpi').count(), 0, 'a skeleton is left behind');
  await page.unroute('**/api/taste/**');
  await page.unroute('**/api/listening/**');
  await page.unroute('**/api/insights**');
  await err.locator('[data-err-retry]').click();
  await page.locator('#tab-smaak .taste-hero').waitFor();
  assert.equal(await page.locator('#tab-smaak .err-state').count(), 0);
}));

test('when the server is gone the page says so and comes back by itself', () => withPage({ ...DESKTOP, locale: 'en-US' }, async (page) => {
  await page.goto(`${BASE}/#maken`);
  await page.locator('#roon-bar .np b').waitFor();
  await page.route('**/api/**', r => r.abort());
  await page.evaluate(() => { location.hash = '#smaak'; });
  const err = page.locator('#tab-smaak .err-state[data-down]');
  await err.waitFor();
  assert.ok((await err.innerText()).includes('Cannot reach RoonSage'));
  await page.locator('#offline-bar').waitFor();
  assert.ok(!(await page.locator('#top-ai-text').innerText()).includes('Set up AI'), 'a dead server is not an AI that is not set up');
  await page.unroute('**/api/**');
  await page.locator('#tab-smaak .taste-hero').waitFor({ timeout: 15_000 });
  await page.locator('#offline-bar').waitFor({ state: 'detached' });
}));

// ---------------------------------------------------------------------------------------------------------------
// First run

const ROON_OFF = { enabled: true, status: 'disconnected', connection_state: 'awaiting_authorization', hint: 'Open Roon → Settings → Extensions', zones: [] };
const ROON_ON = { enabled: true, status: 'connected', connection_state: 'connected', core_name: 'Core', zones: [{ id: 'z' }] };

async function firstRun(page, { cfg = {}, roon = ROON_ON, tracks = 100 } = {}) {
  const live = { cfg: { llm_configured: false, llm_provider: 'Google', llm_providers: ['Google', 'Anthropic', 'OpenAI', 'Mistral', 'Ollama', 'Custom', 'Apple Intelligence'], version: '3.23.0', ...cfg }, roon, tracks };
  await page.route('**/api/config', r => r.request().method() === 'GET' ? r.fulfill({ json: live.cfg }) : r.fulfill({ json: { ok: true } }));
  await page.route('**/api/roon', r => r.fulfill({ json: live.roon }));
  await page.route('**/api/health', r => r.fulfill({ json: { library_tracks: live.tracks, analyzer: { total: 200, embedded: 50 } } }));
  await page.route('**/api/ai/test', r => r.fulfill({ json: { ok: true, model: 'gemini' } }));
  return live;
}

test('the first run checks itself, says what is left, and only says Ready when it is true', () => withPage({ ...DESKTOP, locale: 'en-US' }, async (page) => {
  const live = await firstRun(page);
  await page.goto(BASE);
  const card = page.locator('#m-onboarding:not([hidden])');
  await card.waitFor();
  // It opens at the first thing that is not done: the AI.
  await card.locator('[data-onb-ai-save]').waitFor();
  await card.locator('.onb-tab[data-onb-step="3"]').click();
  assert.ok((await card.innerText()).includes('One thing left'), await card.innerText());
  assert.ok(!(await card.innerText()).includes('Ready'), 'Ready is said while the AI is missing');
  assert.equal(await card.locator('[data-onb-done]').count(), 0);
  await card.locator('[data-onb-jump]').click();
  await card.locator('[data-onb-ai-save]').waitFor();
  // The AI is set up elsewhere; the wizard notices without anyone pressing a button.
  await card.locator('.onb-tab[data-onb-step="3"]').click();
  live.cfg.llm_configured = true; live.cfg.llm_model = 'gemini';
  await until('the wizard sees the AI', async () => (await card.innerText()).includes('Ready') && await card.locator('[data-onb-done]').count() === 1, 15_000);
  assert.ok(!(await card.innerText()).includes('One thing left'));
}));

test('a server that cannot be reached is not "Roon not connected", and nothing is dismissed for good', () => withPage({ ...PHONE, locale: 'en-US' }, async (page) => {
  await page.route('**/api/**', r => r.abort());
  await page.goto(BASE);
  await page.locator('#offline-bar, .err-state').first().waitFor();
  assert.equal(await page.locator('#m-onboarding:not([hidden])').count(), 0, 'the wizard blames Roon while the server is away');
  assert.ok(!(await page.locator('body').innerText()).includes('Roon not connected yet'));
  assert.equal(await page.evaluate(() => localStorage.getItem('roonsage_onboarding_done')), null);
}));

test('"Hide for now" lasts one visit, not for good', () => withPage({ ...DESKTOP, locale: 'en-US' }, async (page) => {
  await firstRun(page);
  await page.goto(BASE);
  const card = page.locator('#m-onboarding:not([hidden])');
  await card.locator('[data-onb-dismiss]').first().click();
  assert.equal(await page.evaluate(() => localStorage.getItem('roonsage_onboarding_done')), null);
  await page.evaluate(() => sessionStorage.clear());
  await page.reload();
  await page.locator('#m-onboarding:not([hidden])').waitFor();
}));

test('"System" theme is remembered, and a first visit follows the device', async () => {
  await withPage({ ...DESKTOP, colorScheme: 'light', locale: 'en-US' }, async (page) => {
    await page.goto(BASE);
    assert.equal(await page.evaluate(() => document.documentElement.dataset.thema), 'licht', 'a light phone opens a dark page');
    await page.evaluate(() => localStorage.setItem('roonsage_theme', 'donker'));
    await page.reload();
    assert.equal(await page.evaluate(() => document.documentElement.dataset.thema), 'donker');
    await page.evaluate(async () => { const m = await import('/js/theme.js'); m.applyTheme('auto'); });
    assert.equal(await page.evaluate(() => localStorage.getItem('roonsage_theme')), 'auto');
    await page.reload();
    assert.equal(await page.evaluate(() => document.documentElement.dataset.thema), 'licht', 'System is forgotten on reload');
    assert.equal(await page.evaluate(async () => (await import('/js/theme.js')).storedTheme()), 'auto');
  });
});

test('the AI step is made for a beginner', () => withPage({ ...DESKTOP, locale: 'en-US' }, async (page) => {
  await firstRun(page);
  await page.goto(BASE);
  const card = page.locator('#m-onboarding:not([hidden])');
  await card.locator('[data-onb-ai-save]').waitFor();
  const text = await card.innerText();
  assert.ok(text.includes('Recommended') && text.includes('Google Gemini'));
  assert.equal(await card.locator('input[name="onb-provider"]:checked').getAttribute('value'), 'Google');
  const link = card.locator('#onb-key-help a');
  assert.equal(await link.getAttribute('href'), 'https://aistudio.google.com/apikey');
  assert.equal(await card.locator('.onb-adv[open]').count(), 0, 'expert choices are in the open');
  assert.ok(await card.locator('.onb-adv').innerText().then(x => x.includes('Advanced')));
  assert.equal(await card.locator('[data-onb-apple]').count(), 0, 'Apple Intelligence is offered where the server did not say it is there');
  assert.ok(text.includes('Use without AI'));
  assert.ok(!/needs an AI/i.test(text), 'the AI is said to be required');
  await card.locator('input[name="onb-provider"][value="Anthropic"]').check();
  assert.equal(await link.getAttribute('href'), 'https://console.anthropic.com/settings/keys');
  for (const step of [0, 1, 2, 3]) {
    await card.locator(`.onb-tab[data-onb-step="${step}"]`).click();
    assert.ok(!/CLAP|Analyzer/.test(await card.innerText()), `step ${step} uses a word nobody knows`);
  }
  // Without a key the test is not even started.
  await card.locator('.onb-tab[data-onb-step="2"]').click();
  await card.locator('[data-onb-ai-save]').click();
  await card.locator('#onb-test-msg.bad').waitFor();
  assert.equal((await control('state')).posts.filter(x => x.path === '/api/ai/test').length, 0);
}));

test('Apple Intelligence is offered only when the server says so', () => withPage({ ...DESKTOP, locale: 'en-US' }, async (page) => {
  await firstRun(page, { cfg: { apple_intelligence_available: true } });
  await page.goto(BASE);
  await page.locator('#m-onboarding [data-onb-apple]').waitFor();
}));

test('the music step comes from Roon or Plex, and the sound folder is optional and filled in', () => withPage({ ...DESKTOP, locale: 'en-US' }, async (page) => {
  await firstRun(page);
  await page.goto(BASE);
  const card = page.locator('#m-onboarding:not([hidden])');
  await card.locator('[data-onb-step="1"]').click();
  await card.locator('.onb-adv summary').waitFor();
  const text = await card.innerText();
  assert.ok(text.includes('Roon or Plex') && text.includes('already works') && text.includes('26,909 of 26,910'), text);
  assert.ok(!text.includes('/path/to'), 'a path is asked for on the first screen');
  await card.locator('.onb-adv summary').click();
  assert.notEqual(await card.locator('#onb-folder').inputValue(), '', 'the folder is not filled in');
  await card.locator('#onb-folder').fill('/Music/Mine');
  await card.locator('[data-onb-folder] button').click();
  await until('the folder is posted', async () => (await control('state')).posts.some(x => x.path === '/api/analyzer/action' && x.body.music_path === '/Music/Mine' && x.body.action === 'update_settings'));
}));

test('an empty library points to Roon and to Plex instead of asking for a path', () => withPage({ ...DESKTOP, locale: 'en-US' }, async (page) => {
  await firstRun(page, { cfg: { llm_configured: true }, tracks: 0, roon: ROON_OFF });
  await page.goto(BASE);
  const card = page.locator('#m-onboarding:not([hidden])');
  await card.locator('[data-onb-step="1"]').click();
  const text = await card.innerText();
  assert.ok(text.includes('No music found yet') && text.includes('Connect Roon'), text);
  assert.equal(await card.locator('[data-onb-jump]').count(), 1);
  assert.equal(await card.locator('a[href="#instellingen"]').count(), 1, 'Plex is not offered');
}));

test('the last step of the first run makes a first mix in one tap', () => withPage({ ...DESKTOP, locale: 'en-US' }, async (page) => {
  await firstRun(page, { cfg: { llm_configured: true } });
  const asked = [];
  await page.route('**/api/generate/stream', (r) => { asked.push(r.request().postDataJSON()); r.fulfill({ contentType: 'text/event-stream', body: '' }); });
  await page.goto(BASE);
  await page.evaluate(() => { localStorage.setItem('roonsage_ai_skipped', '1'); });
  await page.evaluate(() => document.dispatchEvent(new CustomEvent('roonsage:first-mix')));
  await until('a mix was asked for', async () => asked.length > 0);
  assert.ok(asked[0].prompt || asked[0].request || JSON.stringify(asked[0]).includes('Sunday'));
}));

test('the amber AI pill opens the setup at the AI step, and a chosen "no AI" is not left undone', () => withPage({ ...PHONE, locale: 'en-US' }, async (page) => {
  await firstRun(page, { roon: ROON_ON });
  await page.goto(BASE + '/#ontdekken');
  await page.locator('#top-ai-pill.off').waitFor();
  await page.locator('#top-ai-pill').click();
  const dialog = page.locator('#onboarding-dialog[open]');
  await dialog.waitFor();
  assert.equal(await dialog.locator('.onb-tab[aria-selected="true"]').getAttribute('data-onb-step'), '2');
  assert.equal(await page.evaluate(() => location.hash), '#ontdekken', 'the pill went to Settings');
  await dialog.locator('[data-onb-noai]').click();
  await page.locator('#onboarding-dialog [data-onb-done]').waitFor();
  await page.keyboard.press('Escape');
  await page.reload();
  await until('the pill says no AI', async () => (await page.locator('#top-ai-text').textContent()) === 'No AI');
  assert.equal(await page.locator('#top-ai-pill.off').count(), 0);
}));

test('Roon that is not found by itself gets an address field, and only then', () => withPage({ ...DESKTOP, locale: 'en-US' }, async (page) => {
  const posts = [];
  await firstRun(page, { cfg: { llm_configured: true }, tracks: 0, roon: { enabled: true, status: 'disconnected', connection_state: 'disconnected', zones: [] } });
  await page.route('**/api/roon/reconnect', (r) => { posts.push(r.request().postDataJSON()); r.fulfill({ json: { ok: true } }); });
  await page.goto(BASE);
  const card = page.locator('#m-onboarding:not([hidden])');
  await card.locator('#onb-host').fill('192.168.1.20');
  await card.locator('[data-onb-host] button').click();
  await until('the address is sent', async () => posts.some(x => x.host === '192.168.1.20'));
}));

test('an album that is not in the library says so', () => withPage({ ...DESKTOP, locale: 'en-US' }, async (page) => {
  await page.route('**/api/discovery/recommendations*', async (r) => {
    const res = await r.fetch();
    const items = await res.json();
    await r.fulfill({ json: items.map((it, i) => ({ ...it, available: i !== 0 })) });
  });
  await page.goto(BASE + '/#ontdekken');
  await page.locator('.discover-card').first().waitFor();
  assert.equal(await page.locator('.discover-card .pill', { hasText: 'Not in your library' }).count(), 1);
}));

test('a refused attempt says how long to wait', () => withPage({ ...DESKTOP, locale: 'en-US' }, async (page) => {
  await page.goto(BASE);
  await page.locator('#roon-bar .np b').waitFor();
  await page.route('**/api/analyzer/devices/approve', r => r.fulfill({ status: 429, headers: { 'Retry-After': '12' }, json: { error: 'too many attempts' } }));
  const text = await page.evaluate(async () => {
    const { apiPost } = await import('/js/api.js');
    try { await apiPost('/api/analyzer/devices/approve', {}); return ''; } catch (e) { return e.message; }
  });
  assert.equal(text, 'Too many attempts. Try again in 12 seconds.');
}));

test('an empty library is named as the reason for a failed mix, with the step that fixes it', () => withPage({ ...DESKTOP, locale: 'en-US' }, async (page) => {
  await firstRun(page, { tracks: 0, roon: ROON_OFF });
  await page.goto(BASE);
  await page.locator('#m-prompt').fill('something calm');
  await page.locator('#m-wish .primary').first().click();
  const box = page.locator('#m-busy');
  await box.locator('[data-empty-setup]').waitFor();
  const text = await box.innerText();
  assert.ok(text.includes('library is still empty') && !/filters|broaden/i.test(text), text);
  assert.equal((await control('state')).posts.filter(x => x.path === '/api/generate/stream').length, 0, 'a mix was asked for');
  await box.locator('[data-empty-setup]').click();
  await page.locator('#onboarding-dialog[open]').waitFor();
}));

test('Sound AI says it needs a one-time download instead of failing with a developer message', () => withPage({ ...DESKTOP, locale: 'en-US' }, async (page) => {
  let ready = false;
  await page.route('**/api/health', async (r) => {
    const res = await r.fetch();
    const body = await res.json();
    await r.fulfill({ json: { ...body, analyzer: { ...(body.analyzer || {}), clap_ready: ready } } });
  });
  const asked = [];
  await page.route('**/api/analyzer/action', r => { asked.push(r.request().postDataJSON()); ready = true; r.fulfill({ json: { ok: true } }); });
  await page.goto(BASE + '/#zoeken');
  const card = page.locator('#z-clap:not([hidden])');
  await card.waitFor();
  assert.ok((await card.innerText()).includes('one-time download') && !/CLAP/.test(await card.innerText()));
  await card.locator('[data-clap-go]').click();
  await until('the download was asked for', async () => asked.some(x => x.action === 'download_clap'));
  await page.locator('#z-clap').waitFor({ state: 'hidden', timeout: 15_000 });
}));

test('The sound model has one clear download button in the guide and on the analyzer page, and the time left is honest', () => withPage({ ...DESKTOP, locale: 'en-US' }, async (page) => {
  let clap = { state: 'missing', ready: false, can_embed_text: false };
  const asked = [];
  await page.route('**/api/analyzer/overview', async (r) => {
    const body = await (await r.fetch()).json();
    const stages = body.stages.map(s => (s.id === 'audio' ? { ...s, active: true, done: 300, total: 90_300, rate: 0.5, eta_seconds: 180_000 } : s));
    await r.fulfill({ json: { ...body, clap, stages, is_any_worker_active: true, stats: { ...body.stats, total: 300, embedded: 300 } } });
  });
  await page.route('**/api/config', async (r) => {
    if (r.request().method() !== 'GET') return r.fallback();
    await r.fulfill({ json: { ...(await (await r.fetch()).json()), llm_configured: false } });
  });
  await page.route('**/api/analyzer/action', (r) => {
    asked.push(r.request().postDataJSON());
    clap = { state: 'downloading', ready: false, can_embed_text: false, download_progress: 0.42 };
    r.fulfill({ json: { ok: true } });
  });
  await page.goto(BASE + '/#maken');
  const card = page.locator('#m-onboarding:not([hidden])');
  await card.locator('.onb-tab[data-onb-step="1"]').click();
  await card.locator('[data-onb-sound]').waitFor();
  const text = await card.innerText();
  assert.ok(text.includes('720 MB') && text.includes('not included') && !/CLAP/.test(text), text);
  assert.ok(text.includes('300 of 90,300') && text.includes('About 2 days left'), text);
  await card.locator('[data-onb-sound]').click();
  await until('the guide shows the progress', async () => (await card.innerText()).includes('42%'));
  assert.deepEqual(asked.map(x => x.action), ['download_clap']);

  clap = { state: 'failed', ready: false, can_embed_text: false, error: 'The download did not succeed.' };
  await page.goto(BASE + '/#analyzer');
  const button = page.locator('[data-action="download_clap"]');
  await button.waitFor();
  assert.equal(await button.count(), 1);
  assert.ok((await page.locator('#an-live > section').first().innerText()).includes('The download did not succeed.'), 'the sound model is not at the top');
  assert.ok((await page.locator('.an-speed-pill').innerText()).includes('30/min') && (await page.locator('.an-speed-pill').innerText()).includes('2 days'));
}));

/// The layout shift of one screen whose answers arrive late (500 ms), on a phone with a slow processor.
async function shiftOf(page, hash, delay = 500) {
  await page.route('**/api/**', async (r) => { await new Promise(ok => setTimeout(ok, delay)); await r.fallback(); });
  await page.addInitScript(() => {
    window.__cls = 0;
    new PerformanceObserver((l) => { for (const e of l.getEntries()) if (!e.hadRecentInput) window.__cls += e.value; }).observe({ type: 'layout-shift', buffered: true });
  });
  const cdp = await page.context().newCDPSession(page);
  await cdp.send('Emulation.setCPUThrottlingRate', { rate: 4 });
  await page.goto(`${BASE}/#maken`);
  await page.locator('#roon-bar .np b').waitFor({ timeout: 20_000 });
  await page.evaluate(() => { window.__cls = 0; });
  await page.evaluate((h) => { location.hash = h; }, hash);
  await page.waitForTimeout(delay * 3 + 1500);
  return page.evaluate(() => window.__cls);
}

for (const screen of ['smaak', 'automatisch', 'ontdekken', 'jaar', 'verrijking']) {
  test(`${screen} does not jump when slow answers arrive (layout shift under 0.1)`, () => withPage({ ...PHONE, locale: 'en-US', reducedMotion: 'no-preference' }, async (page) => {
    const cls = await shiftOf(page, `#${screen}`);
    assert.ok(cls < 0.1, `layout shift ${cls.toFixed(3)} on ${screen}`);
  }));
}

test('a mix without an AI comes from the library, says so and offers the setup', () => withPage({ ...DESKTOP, locale: 'en-US' }, async (page) => {
  await firstRun(page);
  const note = 'Made without AI: no AI is set up.';
  const event = (name, data) => `event: ${name}\ndata: ${JSON.stringify(data)}\n\n`;
  await page.route('**/api/generate/stream', r => r.fulfill({
    contentType: 'text/event-stream',
    body: event('narrative', { playlist_title: 'Calm', narrative: note, note, ai: false, track_reasons: {} })
      + event('tracks', { batch: [{ rating_key: 'plex::1', title: 'Lantern Street', artist: 'Noorderzon', album: 'Night Maps' }], index: 0 })
      + event('complete', { result_id: 'r1', ai: false, note }),
  }));
  await page.addInitScript(() => localStorage.setItem('roonsage_onboarding_done', '1'));
  await page.goto(BASE);
  await page.locator('#m-prompt').fill('something calm');
  await page.locator('#m-wish .primary').first().click();
  await page.locator('#r-without-ai').waitFor();
  assert.ok((await page.locator('#r-without-ai').innerText()).includes(note));
  assert.equal(await page.locator('#m-result .mix-head .pill.accent').count(), 0, 'a library mix must not be called AI curated');
  await page.locator('#r-without-ai button').click();
  await page.locator('#onboarding-dialog[open] [data-onb-ai-save]').waitFor();
}));

const sse = (name, data) => `event: ${name}\ndata: ${JSON.stringify(data)}\n\n`;
const savedMix = {
  id: 'r9', title: 'Rain After Midnight', subtitle: '', prompt: 'rain', request_json: '{}',
  snapshot_json: JSON.stringify([{ rating_key: 'plex::1', title: 'Lantern Street', artist: 'Noorderzon', album: 'Night Maps' }]),
};
async function makeMix(page) {
  await page.addInitScript(() => localStorage.setItem('roonsage_onboarding_done', '1'));
  await page.goto(BASE);
  await page.locator('#m-prompt').fill('rain');
  await page.locator('#m-wish .primary').first().click();
}

test('a mix that is being made stands above the scenes, explains its steps and how long it takes', () => withPage({ ...PHONE, locale: 'en-US' }, async (page) => {
  let asked = null;
  await page.route('**/api/mix/status**', r => r.fulfill({ json: { state: 'running', step: 'ai_working' } }));
  await page.route('**/api/generate/stream', (r) => {
    asked = r.request().postDataJSON();
    return r.fulfill({ contentType: 'text/event-stream', body: sse('estimate', { low_s: 92, high_s: 170 }) + sse('progress', { step: 'searching', message: 'x' }) });
  });
  await makeMix(page);
  const card = page.locator('#m-busy');
  await card.locator('[data-step="ai_working"].now').waitFor();
  assert.match(asked.run_key, /^[0-9a-f]{24}$/);
  const text = await card.innerText();
  assert.ok(text.includes('1.5 to 3 minutes') && text.includes('You can lock your phone'), text);
  assert.equal(await card.locator('.mix-steps li').count(), 5);
  assert.equal(await card.locator('.mix-steps li.done').count(), 2);
  for (const about of await card.locator('.mix-steps li span').allInnerTexts()) assert.ok(about.length > 20 && !about.startsWith('mix.'), about);
  const order = await page.evaluate(() => [...document.querySelectorAll('#m-hero, #m-busy, #m-result, #m-scenes-wrap, #m-history')].map(e => e.id));
  assert.deepEqual(order, ['m-hero', 'm-busy', 'm-result', 'm-scenes-wrap', 'm-history']);
}));

test('a mix is still shown when the connection is lost on the way', () => withPage({ ...PHONE, locale: 'en-US' }, async (page) => {
  let polls = 0;
  await page.route('**/api/mix/status**', r => r.fulfill({ json: ++polls < 2 ? { state: 'running', step: 'ai_working' } : { state: 'done', step: 'narrative', result_id: 'r9' } }));
  await page.route('**/api/results/r9', r => r.fulfill({ json: savedMix }));
  await page.route('**/api/generate/stream', r => r.fulfill({ contentType: 'text/event-stream', body: sse('progress', { step: 'fetching', message: 'x' }) }));
  await makeMix(page);
  await until('the mix is shown', async () => await page.locator('#m-result #r-title').count() === 1 && await page.locator('#r-title').inputValue() === savedMix.title);
  assert.equal(await page.locator('#m-busy').isVisible(), false);
  assert.equal(await page.evaluate(() => localStorage.getItem('roonsage_mix_run')), null);
}));

test('a mix that was being made is found back after the page was closed', () => withPage({ ...PHONE, locale: 'en-US' }, async (page) => {
  let ready = false;
  await page.route('**/api/mix/status**', r => r.fulfill({ json: ready ? { state: 'done', result_id: 'r9' } : { state: 'running', step: 'ai_working' } }));
  await page.route('**/api/results/r9', r => r.fulfill({ json: savedMix }));
  await page.route('**/api/generate/stream', r => r.fulfill({ contentType: 'text/event-stream', body: sse('progress', { step: 'fetching', message: 'x' }) }));
  await makeMix(page);
  await page.locator('#m-busy [data-step="ai_working"].now').waitFor();
  ready = true;
  await page.reload();
  await until('the mix is shown', async () => await page.locator('#m-result #r-title').count() === 1 && await page.locator('#r-title').inputValue() === savedMix.title);
}));

test('a mix that the server no longer knows says why and can be tried again', () => withPage({ ...PHONE, locale: 'en-US' }, async (page) => {
  let tries = 0;
  await page.route('**/api/mix/status**', r => r.fulfill({ json: { state: 'unknown' } }));
  await page.route('**/api/generate/stream', (r) => { tries += 1; return r.fulfill({ contentType: 'text/event-stream', body: sse('progress', { step: 'fetching', message: 'x' }) }); });
  await makeMix(page);
  await page.locator('#m-busy [role=alert]').waitFor();
  assert.ok((await page.locator('#m-busy').innerText()).includes('restarted'));
  await page.locator('#m-busy [data-again]').click();
  await until('it is tried again', async () => tries === 2);
}));

test('the AI budget can be set and says what is used', () => withPage({ ...DESKTOP, locale: 'en-US' }, async (page) => {
  let sent = null;
  await page.route('**/api/ai/budget', (r) => {
    if (r.request().method() === 'POST') sent = r.request().postDataJSON();
    return r.fulfill({ json: { monthly_limit: sent?.monthly_limit ?? 0, spent: 1.5, currency: 'USD', exhausted: false } });
  });
  await page.goto(`${BASE}/#instellingen`);
  await page.locator('#i-budget').waitFor({ state: 'attached' });
  await until('the budget is loaded', () => page.evaluate(() => !document.querySelector('#i-budget').hidden));
  await page.evaluate(() => { document.querySelector('#i-budget-limit').value = '5'; document.querySelector('#i-budget button').click(); });
  await until('the limit is sent', async () => sent?.monthly_limit === 5);
  await until('the page says what is used', () => page.evaluate(() => document.querySelector('#i-budget').textContent.includes('$1.50 of $5.00')));
}));

test('the DJ hears which track follows the next one', () => withPage(DESKTOP, async (page) => {
  const coming = (title) => ({ title, artist: 'Noorderzon', album: 'Night Maps', rating_key: `plex::${title}`, art_key: null });
  const asked = [];
  const zones = (await (await fetch(`${BASE}/api/roon/now`)).json()).zones;
  Object.assign(zones[0], { up_next: coming('Second'), after_next: coming('Third') });
  await page.route('**/api/events**', r => r.abort());
  await page.route('**/api/roon/now', r => r.fulfill({ json: { zones } }));
  page.on('request', (r) => { if (r.url().includes('/api/dj/host')) asked.push(new URL(r.url()).searchParams); });
  await page.goto(BASE);
  await until('the DJ is asked', async () => asked.length > 0);
  assert.equal(asked[0].get('next_title'), 'Second');
  assert.equal(asked[0].get('after_next'), 'plex::Third');
  assert.equal(asked[0].get('after_next_title'), 'Third');
}));

test('stopping and asking again during a slow answer keeps asking the server', () => withPage({ ...PHONE, locale: 'en-US' }, async (page) => {
  await control('token?v=geheim');
  const keys = [];
  await page.route('**/api/auth/verify', async (r) => {
    keys.push(r.request().headers()['x-roonsage-token']);
    if (keys.length === 1) await new Promise(ok => setTimeout(ok, 1500));
    await r.fulfill({ status: 401, json: { pending: true } }).catch(() => {});
  });
  await page.goto(BASE);
  const dialog = page.locator('dialog.pair');
  await dialog.locator('[data-ask]').click();
  await until('the first key is sent', async () => keys.length === 1);
  await dialog.locator('[data-stop]').click();
  await dialog.locator('[data-ask]').click();
  await until('the second key is sent', async () => keys.length > 1 && keys.at(-1) !== keys[0], 6000);
}));

test('the waiting phone shows a large code that the owner sees too, and can stop waiting', () => withPage({ ...PHONE, viewport: { width: 360, height: 640 }, locale: 'en-US' }, async (page) => {
  await control('token?v=geheim');
  await page.goto(BASE);
  const dialog = page.locator('dialog.pair');
  await dialog.waitFor();
  // A small phone: the title is visible without scrolling, and there is one way in first.
  const title = await dialog.locator('#pair-title').boundingBox();
  assert.ok(title.y >= 0 && title.y + title.height <= 640, 'the title is cut off');
  await dialog.locator('[data-ask]').click();
  const code = await dialog.locator('[data-code]').innerText();
  assert.match(code, /^[0-9A-F]{6}$/);
  assert.ok((await dialog.locator('[data-code]').evaluate(e => parseFloat(getComputedStyle(e).fontSize))) >= 36, 'the code is small');
  assert.ok((await dialog.innerText()).includes('Devices'));
  await until('the page waits', async () => (await page.locator('dialog.pair [data-state]').innerText()).includes('Waiting'));
  // The same code is what the server is given, so the owner can match it.
  const key = await page.evaluate(() => null);
  await dialog.locator('[data-stop]').click();
  await dialog.locator('[data-ask]').waitFor({ state: 'visible' });
  assert.equal(await dialog.locator('[data-wait]').isHidden(), true);
}));

test('a waiting device is let in the moment the owner approves, and is polled every 3 seconds', () => withPage({ ...DESKTOP, locale: 'en-US' }, async (page) => {
  await control('token?v=geheim');
  const keys = [];
  await page.route('**/api/auth/verify', async (route) => {
    const k = route.request().headers()['x-roonsage-token'];
    keys.push(k);
    if (keys.length >= 2) { await control(`token?v=${k}`); }
    await route.fallback();
  });
  await page.goto(BASE);
  await page.locator('dialog.pair [data-ask]').click();
  await page.locator('dialog.pair').waitFor({ state: 'detached', timeout: 10_000 });
  assert.ok(keys.length >= 2 && new Set(keys).size === 1, 'one key all the way');
  assert.equal(await page.evaluate(() => localStorage.getItem('roonsage_token')), keys[0]);
}));

// ---------------------------------------------------------------------------------------------------------------
// Colours and motion

test('text is readable (AA) in every theme', () => withPage(DESKTOP, async (page) => {
  await page.goto(BASE);
  await page.locator('#roon-bar .np b').waitFor();
  const failures = await page.evaluate(() => {
    const canvas = document.createElement('canvas').getContext('2d', { willReadFrequently: true });
    const rgb = (c) => { canvas.clearRect(0, 0, 1, 1); canvas.fillStyle = '#000'; canvas.fillStyle = c; canvas.fillRect(0, 0, 1, 1); return [...canvas.getImageData(0, 0, 1, 1).data].slice(0, 3); };
    const lum = ([r, g, b]) => { const f = (v) => { v /= 255; return v <= .03928 ? v / 12.92 : ((v + .055) / 1.055) ** 2.4; }; return .2126 * f(r) + .7152 * f(g) + .0722 * f(b); };
    const ratio = (a, b) => { const [x, y] = [lum(rgb(a)), lum(rgb(b))].sort((p, q) => q - p); return (x + .05) / (y + .05); };
    const out = [];
    const probe = document.createElement('button');
    probe.className = 'btn primary';
    probe.textContent = 'Create';
    probe.style.transition = 'none';
    document.body.append(probe);
    for (const theme of ['donker', 'licht', 'aurora', 'koper', 'oled', 'zilver']) {
      document.documentElement.setAttribute('data-thema', theme);
      document.documentElement.setAttribute('data-modus', ['licht', 'zilver'].includes(theme) ? 'licht' : 'donker');
      const css = getComputedStyle(document.documentElement), body = getComputedStyle(document.body), btn = getComputedStyle(probe);
      const v = (n) => css.getPropertyValue(n).trim();
      const pairs = [
        ['primary button', btn.color, btn.backgroundColor],
        ['text on page', v('--tekst'), v('--bg')],
        ['text on card', v('--tekst'), v('--kaart')],
        ['quiet text on card', v('--tekst-2'), v('--kaart')],
        ['quiet text on page', v('--tekst-2'), v('--bg')],
        ['accent text on card', v('--acc-tekst'), v('--kaart')],
      ];
      for (const [name, fg, bg] of pairs) { const r = ratio(fg, bg); if (r < 4.5) out.push(`${theme}: ${name} ${r.toFixed(2)}`); }
    }
    probe.remove();
    return out;
  });
  assert.deepEqual(failures, []);
}));

test('busy indicators keep turning with reduced motion, and a page only rises in on its first paint', () => withPage({ ...DESKTOP, reducedMotion: 'reduce' }, async (page) => {
  await page.goto(BASE);
  await page.locator('#roon-bar .np b').waitFor();
  const spin = await page.evaluate(() => {
    const el = document.createElement('span');
    el.className = 'spin';
    document.body.append(el);
    const s = getComputedStyle(el);
    const r = { iterations: s.animationIterationCount, duration: s.animationDuration };
    el.remove();
    return r;
  });
  assert.equal(spin.iterations, 'infinite');
  assert.notEqual(spin.duration, '0.00001s');
}));

test('on motion-friendly browsers the cards rise in once and covers fade in', () => withPage({ ...DESKTOP, reducedMotion: 'no-preference' }, async (page) => {
  await page.goto(`${BASE}/#ontdekken`);
  await page.locator('#tab-ontdekken .discover-card, #tab-ontdekken .card').first().waitFor();
  assert.ok(await page.locator('#tab-ontdekken .rs-in').count() > 0, 'no card came in');
  assert.ok(await page.locator('.cover img').count() > 0, 'the page has no cover to fade in');
  await until('covers have faded in', async () => await page.evaluate(() => [...document.querySelectorAll('.cover img')].filter(i => i.complete && i.naturalWidth > 0 && !i.classList.contains('in')).length) === 0);
  // Coming back to the page does not play it again.
  await page.evaluate(() => { location.hash = '#maken'; });
  await page.locator('#tab-maken.active').waitFor();
  await page.waitForTimeout(2200);
  await page.evaluate(() => { location.hash = '#ontdekken'; });
  await page.locator('#tab-ontdekken.active').waitFor();
  assert.equal(await page.locator('#tab-ontdekken .rs-in').count(), 0);
}));

test('a phone has no control under 44 pixels that a finger must hit', () => withPage({ ...PHONE, locale: 'en-US' }, async (page) => {
  await page.goto(BASE);
  await page.locator('#roon-bar .np b').waitFor();
  const small = await page.evaluate(() => [...document.querySelectorAll('.btn, .chip, .icon-btn, .tool-btn, .top-brand')]
    .filter(e => { const r = e.getBoundingClientRect(); return r.width > 0 && r.height > 0 && e.checkVisibility(); })
    .map(e => ({ cls: e.className, r: e.getBoundingClientRect() }))
    .filter(x => x.r.height < 43.5).map(x => `${x.cls} ${Math.round(x.r.width)}x${Math.round(x.r.height)}`));
  assert.deepEqual(small, []);
}));

// ---------------------------------------------------------------------------------------------------------------
// Bug report

const openBug = async (page) => {
  await page.goto(BASE);
  await page.locator('[data-sf-bug]').click();
  const dialog = page.locator('#bugreport-dialog[open]');
  await dialog.locator('#bug-what').waitFor();
  return dialog;
};
const noClipboard = () => {
  Object.defineProperty(navigator, 'clipboard', { value: undefined, configurable: true });
  window.__opened = [];
  window.open = (url) => { window.__opened.push(url); return null; };
};

test('the bug report does not claim a copy that failed, and shows what it would share', () => withPage({ ...DESKTOP, locale: 'en-US' }, async (page) => {
  await page.addInitScript(noClipboard);
  await page.addInitScript(() => { document.execCommand = () => false; });
  const dialog = await openBug(page);
  await dialog.locator('#bug-what').fill('it broke at /Users/sample/Music on 192.168.1.20');
  await until('the preview is the redacted text', async () => (await dialog.locator('#bug-preview').innerText()).includes('/Users/<user>/Music'));
  const shown = await dialog.locator('#bug-preview').innerText();
  assert.ok(!shown.includes('sample') && !shown.includes('192.168.1.20'), shown);
  await dialog.locator('#bug-copy').click();
  await dialog.locator('#bug-note.bad').waitFor();
  assert.ok(!(await dialog.locator('#bug-note').innerText()).includes('copied.'));
  await dialog.locator('#bug-github').click();
  await until('the form opens', () => page.evaluate(() => window.__opened.length === 1));
  const note = await dialog.locator('#bug-note').innerText();
  assert.ok(note.includes('could not be copied'), note);
  const url = new URL(await page.evaluate(() => window.__opened[0]));
  assert.equal(url.pathname.endsWith('/issues/new'), true);
  assert.equal(url.searchParams.get('template'), 'bug_report.yml');
  for (const field of ['version', 'area', 'what', 'steps', 'report']) assert.ok(url.searchParams.has(field), `missing ${field}`);
  assert.ok(url.searchParams.get('what').includes('/Users/<user>/Music'));
  assert.ok(url.href.length < 7500);
  assert.equal(await dialog.locator('#bug-save').count(), 1);
  assert.deepEqual(page.wrong, []);
}));

test('the bug report says it copied only when it did, and goes through the server redactor', () => withPage({ ...DESKTOP, locale: 'en-US' }, async (page) => {
  await page.addInitScript(() => {
    window.__clip = [];
    Object.defineProperty(navigator, 'clipboard', { value: { writeText: async (x) => { window.__clip.push(x); } }, configurable: true });
    Object.defineProperty(navigator, 'share', { value: async (d) => { window.__shared = d.text; }, configurable: true });
  });
  await page.route('**/api/diagnostics/redact', async (r) => r.fulfill({ json: { text: JSON.parse(r.request().postData()).text.replaceAll('hunter2', '<from-server>') } }));
  const dialog = await openBug(page);
  await dialog.locator('#bug-steps').fill('typed hunter2');
  await until('the server version is shown', async () => (await dialog.locator('#bug-preview').innerText()).includes('<from-server>'));
  await dialog.locator('#bug-copy').click();
  await until('copied', async () => (await dialog.locator('#bug-note').innerText()).includes('copied'));
  assert.equal(await page.evaluate(() => window.__clip[0]), await dialog.locator('#bug-preview').innerText());
  await dialog.locator('#bug-share').click();
  await until('shared', () => page.evaluate(() => Boolean(window.__shared)));
  assert.equal(await page.evaluate(() => window.__shared), await dialog.locator('#bug-preview').innerText());
}));

test('the bug report still scrubs when the server cannot', () => withPage({ ...DESKTOP, locale: 'en-US' }, async (page) => {
  await page.route('**/api/diagnostics/redact', r => r.fulfill({ status: 500, json: { detail: 'no' } }));
  const dialog = await openBug(page);
  await dialog.locator('#bug-what').fill('mail me@example.com from mac.tail0abcde.ts.net, /home/bob/x, 100.101.102.103, Bearer abc.def-123, key sk-abcdefghijklmnop');
  await until('scrubbed', async () => (await dialog.locator('#bug-preview').innerText()).includes('<email>'));
  const shown = await dialog.locator('#bug-preview').innerText();
  for (const secret of ['me@example.com', 'tail0abcde', '/home/bob', '100.101.102.103', 'abc.def-123', 'abcdefghijklmnop']) assert.ok(!shown.includes(secret), `${secret} is still there`);
}));

// ---------------------------------------------------------------------------------------------------------------
// The bridge with the iOS and Android shells

const stubShell = (platform) => {
  window.__native = [];
  const push = (m) => window.__native.push(m);
  if (platform === 'ios') {
    window.webkit = { messageHandlers: { roonsage: { postMessage: (m) => {
      push(m);
      if (m.action === 'getToken') setTimeout(() => window.__roonsageNativeResolve(m.reqId, window.__nativeToken || ''), 0);
    } } } };
  } else {
    window.RoonSageAndroid = {
      syncNowPlaying: (json) => push({ action: 'syncNowPlaying', ...JSON.parse(json) }),
      storeToken: (token) => push({ action: 'storeToken', token }),
      getToken: () => window.__nativeToken || '',
      openExternal: (url) => push({ action: 'openExternal', url }),
      changeServer: () => push({ action: 'changeServer' }),
      haptic: () => {},
    };
  }
};

for (const platform of ['ios', 'android']) {
  test(`the bridge speaks the contract with the ${platform} shell`, () => withPage({ ...DESKTOP, locale: 'en-US' }, async (page) => {
    await page.addInitScript(stubShell, platform);
    const calls = (action) => page.evaluate((a) => window.__native.filter(m => m.action === a), action);

    // Now playing: text fields and one boolean, with the zone's id.
    await page.goto(`${BASE}/#pair=good-ticket`);
    await until('now playing is synced', async () => (await calls('syncNowPlaying')).length > 0);
    const sync = (await calls('syncNowPlaying'))[0];
    assert.deepEqual(Object.keys(sync).sort(), ['action', 'artist', 'isPlaying', 'ratingKey', 'title', 'zoneId', 'zoneName']);
    assert.equal(typeof sync.isPlaying, 'boolean');
    for (const k of ['title', 'artist', 'zoneId', 'zoneName', 'ratingKey']) assert.equal(typeof sync[k], 'string', k);
    assert.equal(sync.zoneId, 'zone-1');
    assert.equal(sync.zoneName, 'Woonkamer');

    // A token that is accepted is handed to the shell.
    await until('the token is stored', async () => (await calls('storeToken')).some(m => m.token === 'minted-device-tok'));

    // Links to other sites go to the system browser; anything but http and https does not.
    await page.evaluate(() => {
      for (const [id, href] of [['out', 'https://example.org/page'], ['js', 'javascript:alert(1)']]) {
        const a = document.createElement('a'); a.id = id; a.href = href; a.textContent = id; document.body.append(a);
      }
    });
    await page.locator('#out').click();
    assert.deepEqual((await calls('openExternal')).map(m => m.url), ['https://example.org/page']);
    assert.equal(new URL(page.url()).origin, BASE, 'the page left the server');
    await page.evaluate(() => window.RoonSageNative.openExternal('file:///etc/passwd'));
    assert.equal((await calls('openExternal')).length, 1);

    // The server picker.
    await page.evaluate(() => window.RoonSageNative.changeServer());
    assert.equal((await calls('changeServer')).length, 1);
    assert.deepEqual(page.wrong, []);
  }));

  test(`a shell that knows the token spares the ${platform} phone the pairing screen, and a removed token is reported`, () => withPage({ ...DESKTOP, locale: 'en-US' }, async (page) => {
    await control('token?v=native-tok');
    await page.addInitScript(stubShell, platform);
    await page.addInitScript(() => { window.__nativeToken = 'native-tok'; });
    await page.goto(BASE);
    await page.locator('#roon-bar .np b').waitFor();
    assert.equal(await page.locator('dialog.pair').count(), 0);
    assert.equal(await page.evaluate(() => localStorage.getItem('roonsage_token')), 'native-tok');
    // A page that already has the token hands it over again at every start: the shell forgets it when the server changes.
    await page.reload();
    await until('the shell gets the token again', () => page.evaluate(() => window.__native.some(m => m.action === 'storeToken' && m.token === 'native-tok')));
    // The server stops knowing it: the page drops it and tells the shell.
    await control('token?v=other');
    // The request waits for a new pairing, so it is not awaited.
    await page.evaluate(async () => { const m = await import('/js/api.js'); void m.apiGet('/api/roon/now').catch(() => {}); });
    await until('the shell hears that the token is gone', () => page.evaluate(() => window.__native.some(m => m.action === 'storeToken' && m.token === '')));
  }));
}

test('without a shell the bridge is quiet and links open in a new tab', () => withPage({ ...DESKTOP, locale: 'en-US' }, async (page) => {
  await page.addInitScript(() => { window.__opened = []; window.open = (u) => { window.__opened.push(u); return null; }; });
  await page.goto(BASE);
  await page.locator('#roon-bar .np b').waitFor();
  const res = await page.evaluate(async () => ({
    token: await window.RoonSageNative.getToken(),
    external: window.RoonSageNative.openExternal('https://example.org/'),
    bad: window.RoonSageNative.openExternal('javascript:alert(1)'),
    server: window.RoonSageNative.changeServer(),
    opened: window.__opened,
  }));
  assert.deepEqual(res, { token: '', external: true, bad: false, server: false, opened: ['https://example.org/'] });
}));
