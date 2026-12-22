'use strict';
// Junk Cleanup: what the scanner offers, what it ticks, and what its cards say.
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');
const vm = require('vm');
const policy = require('../src/care/policy');
const service = require('../src/care/service');
const cleanup = require('../src/care/scan/cleanup');
const R = require('../src/ui/care/rules');

const OLD = new Date(Date.now() - 3 * 24 * 3600e3);
const SUP = 'Library/Application Support';
const BOX = 'Library/Containers';
const XCODE = 'Library/Developer/Xcode';
const FULL = ['Library/Caches/com.tinyspeck.slackmacgap/a', 'Library/Caches/com.example.notes/a', 'Library/Caches/com.apple.Music/a', 'Library/Caches/Google/Chrome/a',
  'Library/Caches/CloudKit/a', 'Library/Caches/Homebrew/a', 'Library/Caches/CocoaPods/a',
  `${BOX}/com.example.notes/Data/Library/Caches/one/a`, `${BOX}/com.example.notes/Data/Library/Caches/two/a`, `${BOX}/com.example.notes/Data/Documents/private.txt`,
  `${SUP}/Google/Chrome/Default/Cache/a`, `${SUP}/Google/Chrome/Default/Code Cache/a`, `${SUP}/Google/Chrome/Profile 1/GPUCache/a`,
  `${SUP}/Google/Chrome/Default/Login Data`, `${SUP}/Google/Chrome/Default/Bookmarks`, `${SUP}/Google/Chrome/Default/History`,
  `${SUP}/Firefox/Profiles/a.default/places.sqlite`, `${SUP}/Firefox/Profiles/a.default/logins.json`, `${SUP}/Firefox/Profiles/a.default/key4.db`,
  'Library/Logs/old.log', 'Library/Logs/new.log',
  `${XCODE}/DerivedData/App-abcdefghijklmnopqrstuvwxyzab/a`, `${XCODE}/iOS DeviceSupport/17.0/a`, 'Library/Developer/CoreSimulator/Caches/dyld/a', '.npm/_cacache/content-v2/a', '.gradle/caches/8.0/a',
  `${policy.MAIL_COPIES}/1234/Invoice.pdf`, '.Trash/thrown away.txt'];

function rig(t, files = []) {
  const home = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'mg-cleanup-')));
  const locked = [];
  t.after(() => { for (const p of locked) fs.chmodSync(p, 0o700); fs.rmSync(home, { recursive: true, force: true }); });
  const put = (rel) => { const p = path.join(home, rel); fs.mkdirSync(path.dirname(p), { recursive: true }); fs.writeFileSync(p, 'x'.repeat(5000)); return p; };
  files.forEach(put);
  if (files.includes('Library/Logs/old.log')) fs.utimesSync(path.join(home, 'Library/Logs/old.log'), OLD, OLD);
  // Two installed apps, whose Info.plist `run` answers for.
  const apps = path.join(home, 'apps');
  for (const a of ['Slack.app', 'Nice Notes.app']) fs.mkdirSync(path.join(apps, a), { recursive: true });
  const ids = { 'Slack.app': 'com.tinyspeck.slackmacgap', 'Nice Notes.app': 'com.example.notes', 'Google Chrome.app': 'com.google.Chrome' };
  const scan = (ps = '') => cleanup.scan({ home, now: Date.now(), opts: {}, progress() {}, thumb: async () => null,
    run: async (cmd, args) => (cmd.endsWith('ps') ? ps : ids[path.basename(path.resolve(args.at(-1), '../..'))] || null) }, { apps: [apps] });
  const lock = (rel) => { const p = path.join(home, rel); fs.chmodSync(p, 0); locked.push(p); };
  return { home, put, scan, lock, apps };
}
const items = (res, id) => res.groups.find((g) => g.id === id).items;
const rel = (home, list) => list.map((i) => path.relative(home, i.path)).sort();
const ticked = (res, id) => items(res, id).filter((i) => i.selected);

test('cleanup: finds every group, and everything it offers passes the removal policy', async (t) => {
  const r = rig(t, FULL), res = await r.scan();
  assert.deepEqual(res.groups.map((g) => g.id), ['caches', 'browser', 'logs', 'dev', 'mail', 'trash']);
  assert.deepEqual(res.limits, []);
  for (const g of res.groups) {
    assert.ok(g.items.length, g.id);
    for (const i of g.items) { assert.equal(i.blocked, undefined, i.path); assert.equal(policy.check(i.path, i.mode, r.home), null, i.path); assert.ok(i.bytes > 0, i.path); }
    assert.ok(g.items.every((i) => i.mode === (g.id === 'mail' ? 'trash' : 'delete')), g.id);
  }
  assert.deepEqual(rel(r.home, items(res, 'dev')), ['.gradle/caches/8.0', '.npm/_cacache/content-v2', 'Library/Caches/CocoaPods', 'Library/Caches/Homebrew',
    'Library/Developer/CoreSimulator/Caches/dyld', `${XCODE}/DerivedData/App-abcdefghijklmnopqrstuvwxyzab`, `${XCODE}/iOS DeviceSupport/17.0`]);
  assert.deepEqual(items(res, 'mail').map((i) => i.name), ['Invoice.pdf']);
  assert.ok(!res.groups.flatMap((g) => g.items).some((i) => /Login Data|Bookmarks|History|places\.sqlite|logins\.json|key4\.db|CloudKit|Documents/.test(i.path)));
});

test('cleanup: caches carry their app\'s name; macOS caches are named as such and not ticked', async (t) => {
  const r = rig(t, FULL), caches = items(await r.scan(), 'caches');
  const by = (end) => caches.find((i) => i.path.endsWith(end));
  assert.equal(by('com.tinyspeck.slackmacgap').name, 'Slack');
  assert.equal(by('Caches/one').name, 'Nice Notes (one)');
  assert.equal(by('Caches/Google').name, 'Google');
  assert.equal(by('com.apple.Music').detail, 'macOS cache'); assert.equal(by('com.apple.Music').selected, false);
  assert.ok(caches.filter((i) => i !== by('com.apple.Music')).every((i) => i.selected));
  // A ticked cache whose app is known names it, so the removal asks again whether it is open.
  assert.equal(by('com.tinyspeck.slackmacgap').quit, 'Slack'); assert.equal(by('Caches/one').quit, 'Nice Notes');
});

test('cleanup: nothing in dev, mail or trash is ticked, nor a fresh log', async (t) => {
  const r = rig(t, FULL), res = await r.scan();
  for (const id of ['dev', 'mail', 'trash']) assert.deepEqual(ticked(res, id), [], id);
  assert.deepEqual(rel(r.home, ticked(res, 'logs')), ['Library/Logs/old.log']);
  assert.equal(ticked(res, 'browser').length, 3);
});

test('cleanup: the caches of an open app or browser are not ticked', async (t) => {
  const r = rig(t, FULL);
  const res = await r.scan(`${r.apps}/Slack.app/Contents/MacOS/Slack\n/Applications/Google Chrome.app/Contents/MacOS/Google Chrome\n`);
  const slack = items(res, 'caches').find((i) => i.name === 'Slack');
  assert.equal(slack.selected, false); assert.equal(slack.detail, 'Open now: quit it first for a full clean');
  assert.equal(items(res, 'caches').find((i) => i.name === 'Google').selected, false);
  assert.deepEqual(ticked(res, 'browser'), []);
  assert.ok(items(res, 'caches').find((i) => i.name === 'Nice Notes').selected, 'an app that is not open stays ticked');
});

test('cleanup: when the open apps cannot be listed, no app or browser cache is ticked', async (t) => {
  const res = await rig(t, FULL).scan(null);
  assert.deepEqual([...ticked(res, 'caches'), ...ticked(res, 'browser')], []);
  assert.match(res.limits.join(), /could not see which apps are open/);
});

test('cleanup: a folder that cannot be read is named, never called empty', async (t) => {
  const r = rig(t, FULL);
  for (const p of ['.Trash', 'Library/Caches/com.example.notes', policy.MAIL_COPIES]) r.lock(p);
  const res = await r.scan();
  assert.ok(res.limits.includes('The Trash could not be read. Give Memory Guard Full Disk Access to include it.'));
  assert.ok(res.limits.some((l) => /^Some app caches .*Full Disk Access/.test(l)));
  assert.ok(res.limits.some((l) => /^Mail's attachment folder .*Full Disk Access/.test(l)));
  assert.ok(!items(res, 'caches').some((i) => i.path.endsWith('Caches/com.example.notes')), 'an unreadable cache is not offered as 0 KB');
  const tile = ui().tiles(res).find((x) => x.groups[0] === 'trash');
  assert.equal(tile.sub, 'Could not be read');
});

test('cleanup: a cache that could only be partly read is not ticked', async (t) => {
  const r = rig(t, ['Library/Caches/com.half/a', 'Library/Caches/com.half/shut/b']);
  r.lock('Library/Caches/com.half/shut');
  const res = await r.scan();
  assert.equal(items(res, 'caches').length, 1); assert.deepEqual(ticked(res, 'caches'), []); assert.equal(res.limits.length, 1);
});

test('cleanup: links are not followed; a Trash item that may not go is still shown', async (t) => {
  const r = rig(t, ['elsewhere/a', '.Trash/novrin-memory-guard.dmg']);
  fs.mkdirSync(path.join(r.home, 'Library'));
  fs.symlinkSync(path.join(r.home, 'elsewhere'), path.join(r.home, 'Library/Caches'));
  const res = await r.scan();
  assert.deepEqual(items(res, 'caches'), []); assert.match(res.limits.join(), /app caches folder is kept somewhere else/);
  assert.equal(items(res, 'trash').length, 1); assert.ok(items(res, 'trash')[0].blocked);
  assert.equal(ui().tiles(res).at(-1).sub, 'Nothing here that can be removed');
});

function ui() {
  let def;
  const box = { window: { careRules: R }, Care: { define: (d) => { def = d; } } };
  vm.runInNewContext(fs.readFileSync(path.join(__dirname, '../src/ui/care/cleanup.js'), 'utf8'), box);
  return def;
}
const plain = (x) => JSON.parse(JSON.stringify(x));
/** The result as the window gets it: through the service, with ids. */
async function served(r, res) {
  const { EventEmitter } = require('events');
  const svc = service.create({ home: r.home, trash: async () => {}, confirm: async () => false,
    spawn: () => { const w = new EventEmitter(); w.terminate = () => {}; setImmediate(() => w.emit('message', { result: res })); return w; } });
  return svc.scan('cleanup');
}

test('cleanup window: an empty Mac', async (t) => {
  const r = rig(t), res = await served(r, await r.scan()), def = ui();
  assert.equal(def.summary(res).headline, 'No junk found');
  assert.equal(def.tiles(res).length, 6); assert.ok(def.tiles(res).every((x) => x.sub === 'Nothing here'));
  assert.deepEqual(plain(def.smart(res, new Set())), { value: 'No junk found', sub: 'in caches and logs', ids: [] });
});

test('cleanup window: Smart Care takes only ticked caches, browser files and logs', async (t) => {
  const r = rig(t, FULL), res = await served(r, await r.scan()), def = ui();
  const on = R.defaults(res), s = def.smart(res, on);
  assert.match(s.value, /^\d+ KB of junk$/); assert.equal(s.sub, 'safe to clean');
  assert.deepEqual(new Set(s.ids), on);
  const all = new Set(R.itemsOf(res).map((i) => i.id));
  assert.deepEqual(new Set(def.smart(res, all).ids), on, 'items the person ticked in other areas are not swept up');
  assert.equal(def.smart(res, new Set()).ids.length, 0); assert.match(def.smart(res, new Set()).value, /to review$/);
  assert.match(def.summary(res).headline, /could be cleared$/);
  for (const x of def.tiles(res)) assert.match(x.sub, /^\d+ KB · \d+ items?$/);
});
