// Makes the README pictures of the web page: npm run screenshots
import { spawn } from 'node:child_process';
import { mkdir } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import path from 'node:path';
import { chromium } from 'playwright';

const here = path.dirname(fileURLToPath(import.meta.url)), out = process.env.OUT || path.join(here, '../../docs/images/webapp'), PORT = 4185, BASE = `http://127.0.0.1:${PORT}`;
await mkdir(out, { recursive: true });
const server = spawn(process.execPath, [path.join(here, 'server.mjs')], { env: { ...process.env, PORT: String(PORT), PROXY: '', DEMO: '1' }, stdio: ['ignore', 'pipe', 'inherit'] });
await new Promise(ok => server.stdout.once('data', ok));
const browser = await chromium.launch({ executablePath: process.env.CHROMIUM || undefined });
const wait = (page, ms = 1800) => page.waitForTimeout(ms);
// Without movement the lyrics stand at the right line at once.
const still = { reducedMotion: 'reduce' };
const look = (v) => ({ roonsage_stage_look: v });

const SHOTS = [
  ['studio', '#maken'], ['mix', '?demo-mix=1#maken', async (p) => { await p.locator('.mix-stage').first().evaluate(e => { window.scrollTo(0, e.getBoundingClientRect().top + scrollY - 84); }); }],
  ['listening-room', '#speelt', null, {}, still], ['listening-room-vinyl', '#speelt', null, look('vinyl'), still],
  ['galaxy', '#zoeken', async (p) => { await p.locator('.z-mode button, [data-mode], .segments button').filter({ hasText: /^Map$/ }).first().click(); await wait(p, 2500); await p.evaluate(() => window.scrollTo(0, 250)); }],
  ['sonic-ai', '#zoeken'], ['discover', '#ontdekken'], ['schedules', '#automatisch'], ['taste', '#smaak'], ['year', '#jaar'], ['analyzer', '#analyzer'],
  ['themes-light', '#zoeken', null, { roonsage_theme: 'licht' }],
];
const PHONE = [['phone-studio', '#maken'], ['phone-listening-room', '#speelt'], ['phone-year', '#jaar']];
const only = process.argv.slice(2);

async function shoot(list, options) {
  for (const [name, where, then, stored, more] of list) {
    if (only.length && !only.includes(name)) continue;
    const context = await browser.newContext({ locale: 'en-US', timezoneId: 'Europe/Amsterdam', colorScheme: 'dark', serviceWorkers: 'block', deviceScaleFactor: 2, ...options, ...more });
    await context.addInitScript((s) => { for (const [k, v] of Object.entries(s)) localStorage.setItem(k, v); }, stored || {});
    const page = await context.newPage();
    page.on('pageerror', e => console.error(name, e.message));
    await page.clock.install({ time: new Date('2026-12-30T21:18:00+01:00') });
    await page.goto(`${BASE}/${where}`);
    await wait(page, 2500);
    if (then) { await then(page); await wait(page, 900); }
    await page.mouse.move(5, 700);
    await wait(page, 300);
    await page.screenshot({ path: path.join(out, `${name}.jpg`), type: 'jpeg', quality: 86 });
    console.log(name);
    await context.close();
  }
}
await shoot(SHOTS, { viewport: { width: 1440, height: 900 } });
await shoot(PHONE, { viewport: { width: 393, height: 852 }, isMobile: true, hasTouch: true });
await browser.close();
server.kill();
