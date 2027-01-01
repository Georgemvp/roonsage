// The web page in a real browser, against made-up answers (server.mjs). Run: npm install && npx playwright install chromium && npm test
import { test, before, after, beforeEach } from 'node:test';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import path from 'node:path';
import { chromium } from 'playwright';

const here = path.dirname(fileURLToPath(import.meta.url));
const PORT = 4183, BASE = `http://127.0.0.1:${PORT}`;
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
  const { source } = await page.evaluate(async () => ({ source: await (await fetch('/js/i18n.js')).text() }));
  const [en, nl] = source.split(/^const NL = \{$/m).map(part => new Set([...part.matchAll(/^ {2}'([^']+)':/gm)].map(m => m[1])));
  assert.ok(en.size > 1000);
  assert.deepEqual([...en].filter(k => !nl.has(k)), [], 'missing in Dutch');
  assert.deepEqual([...nl].filter(k => !en.has(k)), [], 'missing in English');
}));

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
  await until('release notes load', async () => (await dialog.innerText()).includes('3.22.1'));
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
  await page.route('**/api/config', r => r.fulfill({ json: { llm_configured: false, llm_provider: 'Google', llm_providers: ['Google', 'Ollama', 'Apple Intelligence'], apple_intelligence_available: true, version: '3.22.1' } }));
  await page.route('**/api/roon', r => r.fulfill({ json: { enabled: true, status: 'disconnected', connection_state: 'awaiting_authorization', hint: 'Open Roon → Settings → Extensions', zones: [] } }));
  await page.goto(BASE);
  const card = page.locator('#m-onboarding:not([hidden])');
  await card.waitFor();
  const text = await card.innerText();
  assert.ok(text.includes('Roon') && text.includes('Extensions'), text);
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
