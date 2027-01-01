// Unit tests for js/native-bridge.js without a browser: the page side of the phone shells.
// Run: node --test bridge.test.mjs
import test from 'node:test';
import assert from 'node:assert/strict';
import { pathToFileURL } from 'node:url';
import { resolve } from 'node:path';

const file = resolve(import.meta.dirname, '../RoonSage/Sources/RoonSageWebApp/Resources/js/native-bridge.js');
const calls = [];
let originalClicks = 0;

class FakeAnchor {
  constructor(href, download) { this.href = href; this.attrs = download == null ? {} : { download }; }
  hasAttribute(n) { return n in this.attrs; }
  getAttribute(n) { return this.attrs[n]; }
  click() { originalClicks += 1; }
}
globalThis.HTMLAnchorElement = FakeAnchor;
globalThis.location = { href: 'http://server.test:5767/', origin: 'http://server.test:5767' };
globalThis.document = { addEventListener() {} };
globalThis.localStorage = { getItem() { return null; }, setItem() {}, removeItem() {} };
globalThis.window = globalThis;

const bridge = await import(pathToFileURL(file).href);

function asAndroid() {
  delete window.webkit;
  calls.length = 0;
  window.RoonSageAndroid = {
    syncNowPlaying: (json) => calls.push(['sync', JSON.parse(json)]),
    clearNowPlaying: () => calls.push(['clear']),
    saveFile: (name, mime, data) => { calls.push(['save', name, mime, data]); return true; },
    getPlatformInfo: () => JSON.stringify({ platform: 'android', shell: 'RoonSageAndroid', version: '1.2.3', sdk: 35 }),
  };
}
function asIOS() {
  delete window.RoonSageAndroid;
  calls.length = 0;
  window.webkit = { messageHandlers: { roonsage: { postMessage: (m) => calls.push(['ios', m]) } } };
}
function asBrowser() { delete window.RoonSageAndroid; delete window.webkit; calls.length = 0; }

test('updateNowPlaying(null) clears the lock screen in both shells', () => {
  asAndroid();
  bridge.updateNativeNowPlaying(null);
  assert.deepEqual(calls, [['clear']]);
  asIOS();
  bridge.updateNativeNowPlaying(null);
  assert.deepEqual(calls, [['ios', { action: 'clearNowPlaying' }]]);
});

test('an empty title also means nothing plays', () => {
  asAndroid();
  bridge.updateNativeNowPlaying({ title: '', artist: 'x' });
  assert.deepEqual(calls, [['clear']]);
});

test('a song is passed on as before', () => {
  asAndroid();
  bridge.updateNativeNowPlaying({ title: 'T', artist: 'A', zoneId: 'z1', zoneName: 'Room', isPlaying: true, ratingKey: '9' });
  assert.equal(calls[0][0], 'sync');
  assert.equal(calls[0][1].zoneId, 'z1');
  assert.equal(calls[0][1].isPlaying, true);
});

test('in a browser nothing is called and nothing throws', () => {
  asBrowser();
  assert.doesNotThrow(() => { bridge.updateNativeNowPlaying(null); bridge.updateNativeNowPlaying({ title: 'T' }); });
  assert.deepEqual(calls, []);
});

test('the platform info names the shell and version', async () => {
  asAndroid();
  assert.deepEqual(await bridge.getNativeInfo(), { platform: 'android', shell: 'RoonSageAndroid', version: '1.2.3' });
  asBrowser();
  assert.deepEqual(await bridge.getNativeInfo(), { platform: 'web', shell: '', version: '' });
});

test('saveNativeFile hands base64 to the shell and says whether it took it', async () => {
  asAndroid();
  const ok = await bridge.saveNativeFile('r.md', 'text/markdown', new Blob(['hello']));
  assert.equal(ok, true);
  assert.deepEqual(calls[0], ['save', 'r.md', 'text/markdown', Buffer.from('hello').toString('base64')]);
  asBrowser();
  assert.equal(await bridge.saveNativeFile('r.md', 'text/markdown', new Blob(['hello'])), false);
});

test('a file that is too large is refused instead of reported as saved', async () => {
  asAndroid();
  const big = { size: 9 * 1024 * 1024, arrayBuffer: async () => new ArrayBuffer(0), type: '' };
  assert.equal(await bridge.saveNativeFile('big.bin', '', big), false);
  assert.deepEqual(calls, []);
});

test('a blob download click goes to the shell, a normal click stays', async () => {
  bridge.initNativeBridge();
  asAndroid();
  originalClicks = 0;
  globalThis.fetch = async () => ({ blob: async () => new Blob(['a,b']) });
  new FakeAnchor('blob:http://server.test:5767/abc', 'x.csv').click();
  await new Promise((r) => setTimeout(r, 20));
  assert.equal(originalClicks, 0);
  assert.equal(calls[0][0], 'save');
  assert.equal(calls[0][1], 'x.csv');
  new FakeAnchor('http://server.test:5767/file', 'x.csv').click();
  new FakeAnchor('blob:http://server.test:5767/abc', null).click();
  assert.equal(originalClicks, 2);
});
