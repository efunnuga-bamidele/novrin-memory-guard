'use strict';
// Protection: only the policy's browsing files, never ticked, never while the browser is open.
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');
const vm = require('vm');
const policy = require('../src/care/policy');
const protection = require('../src/care/scan/protection');
const act = require('../src/care/act/protection');
const R = require('../src/ui/care/rules');

const SUP = 'Library/Application Support';
const KEEP = ['Login Data', 'Bookmarks', 'places.sqlite', 'logins.json', 'key4.db'];
const CHROME = `${SUP}/Google/Chrome`, FOX = `${SUP}/Firefox/Profiles/a1.default-release`;
const OFFERED = [...['Default', 'Profile 1'].flatMap((p) => policy.CHROMIUM_FILES.map((f) => `${CHROME}/${p}/${f}`)),
  ...policy.CHROMIUM.slice(1).map((b) => `${SUP}/${b}/Default/History`), ...policy.SAFARI_FILES, ...policy.FIREFOX_FILES.map((f) => `${FOX}/${f}`)];
const FULL = [...OFFERED, ...KEEP.flatMap((k) => [`${CHROME}/Default/${k}`, `${FOX}/${k}`]), `${CHROME}/System Profile/History`, 'Library/Safari/Bookmarks.plist'];

function rig(t, files = []) {
  const home = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'mg-protect-')));
  const locked = [];
  t.after(() => { for (const p of locked) fs.chmodSync(p, 0o700); fs.rmSync(home, { recursive: true, force: true }); });
  for (const f of files) { const p = path.join(home, f); fs.mkdirSync(path.dirname(p), { recursive: true }); fs.writeFileSync(p, 'x'.repeat(5000)); }
  const shield = path.join(home, 'Shield.app');
  const scan = (ps = '') => protection.scan({ home, now: Date.now(), opts: {}, progress() {}, run: async () => ps, thumb: async () => null }, { shield });
  return { home, scan, shield, lock: (rel) => { const p = path.join(home, rel); fs.chmodSync(p, 0); locked.push(p); } };
}
const all = (res) => res.groups.flatMap((g) => g.items);
const group = (res, id) => res.groups.find((g) => g.id === id);

test('protection: offers exactly the policy\'s files, none ticked, all removable', async (t) => {
  const r = rig(t, FULL), res = await r.scan();
  assert.deepEqual(all(res).map((i) => path.relative(r.home, i.path)).sort(), [...OFFERED].sort());
  for (const i of all(res)) { assert.equal(policy.check(i.path, i.mode, r.home), null, i.path); assert.equal(i.selected, false); assert.equal(i.blocked, undefined); assert.equal(i.mode, 'delete'); }
  assert.ok(group(res, 'cookies').items.every((i) => i.kind === 'cookies' && /cookies/i.test(path.basename(i.path))));
  assert.ok(group(res, 'history').items.every((i) => i.kind === undefined && /History/.test(path.basename(i.path))));
  const names = group(res, 'history').items.map((i) => i.name);
  for (const n of ['Google Chrome history', 'Google Chrome (Profile 1) history (unfinished changes)', 'Safari history (latest changes)', 'Safari history (helper file)']) assert.ok(names.includes(n), n);
});

test('protection: saved passwords, bookmarks and Firefox history are never offered', async (t) => {
  const r = rig(t, FULL), res = await r.scan();
  for (const k of KEEP) assert.ok(!all(res).some((i) => path.basename(i.path) === k), k);
  assert.ok(!group(res, 'history').items.some((i) => /Firefox/.test(i.path)));
});

test('protection: an open browser\'s files wait until it is quit; an unknown state blocks all', async (t) => {
  const r = rig(t, FULL);
  const res = await r.scan('/Applications/Google Chrome.app/Contents/MacOS/Google Chrome\n/Applications/Firefox.app/Contents/MacOS/firefox\n');
  for (const i of all(res)) assert.equal(i.blocked, /Google\/Chrome/.test(i.path) ? 'Quit Google Chrome first.' : /Firefox/.test(i.path) ? 'Quit Firefox first.' : undefined, i.path);
  assert.ok(all(await r.scan(null)).every((i) => /could not check/.test(i.blocked)));
});

test('protection: folders that cannot be read are named', async (t) => {
  const r = rig(t, FULL);
  r.lock('Library/Safari'); r.lock(`${CHROME}/Default`); r.lock(`${SUP}/Vivaldi`);
  const res = await r.scan();
  for (const n of ['Safari', 'Google Chrome', 'Vivaldi']) assert.ok(res.limits.some((l) => l.startsWith(`The ${n} `) && /Full Disk Access/.test(l)), n);
  const bare = rig(t, ['Library/Safari/History.db']); bare.lock('Library/Safari');
  const none = await bare.scan(), def = ui().def;
  assert.equal(none.limits.length, 1);
  assert.equal(def.tiles(none)[1].sub, 'Could not be read'); assert.equal(def.smart(none).value, 'Not fully checked');
  assert.doesNotMatch(def.summary(none).headline, /^No /);
});

test('protection: opens Shield, or its download page when it is missing', async (t) => {
  const r = rig(t), ran = [], opened = [];
  const deps = { run: async (...a) => { ran.push(a); return ''; }, shell: { openExternal: async (u) => { opened.push(u); } } };
  const missing = await act.openShield(null, deps, r.shield);
  assert.ok(missing.ok); assert.match(missing.message, /not installed/); assert.deepEqual(ran, []);
  assert.deepEqual(opened, ['https://github.com/efunnuga-bamidele/novrin-shield/releases/latest']);
  assert.equal((await r.scan()).data.shield.installed, false);
  fs.mkdirSync(r.shield);
  assert.equal((await act.openShield(null, deps, r.shield)).ok, true);
  assert.deepEqual(ran, [['/usr/bin/open', ['-a', r.shield]]]); assert.equal(opened.length, 1);
  assert.equal((await act.openShield(null, { ...deps, run: async () => null }, r.shield)).ok, false);
  assert.equal((await r.scan()).data.shield.installed, true);
});

function ui() {
  let def; const panes = [];
  const box = { window: { careRules: R, care: { openPrivacy: (id) => panes.push(id) } }, Care: { define: (d) => { def = d; } } };
  vm.runInNewContext(fs.readFileSync(path.join(__dirname, '../src/ui/care/protection.js'), 'utf8'), box);
  return { def, panes };
}

test('protection window: cards, buttons and honest words, with and without data', async (t) => {
  const full = await rig(t, FULL).scan(), empty = await rig(t).scan();
  for (const [res, shield] of [[full, false], [empty, false], [{ ...empty, data: { ...empty.data, shield: { installed: true } } }, true]]) {
    const { def, panes } = ui(), tiles = def.tiles(res);
    assert.deepEqual(Array.from(tiles, (x) => x.title), ['Malware scan', 'Browsing history', 'Cookies', 'App permissions']);
    assert.equal(tiles[0].button, shield ? 'Open Shield' : 'Get Shield'); assert.match(tiles[0].sub, /Novrin Shield/);
    assert.equal(def.smart(res, new Set()).ids.length, 0);
    const words = JSON.stringify([def.summary(res), def.smart(res, new Set()), tiles]);
    assert.doesNotMatch(words, /no (threats|malware|virus)|protected|\bclean\b|is safe/i);

    // The drawn cards: one button for each privacy pane, and the Shield and review buttons work.
    const node = (tag, cls, text) => ({ tag, cls, text, kids: [], style: { setProperty() {} }, append(...k) { this.kids.push(...k); } });
    const said = [], acted = [], reviewed = [], host = node('div');
    def.render(host, res, { el: node, emblem: () => node('div'), button: (cls, text, fn) => ({ ...node('button', cls, text), onclick: fn }),
      act: async (n) => { acted.push(n); return { ok: true, message: 'hello' }; }, toast: (m) => said.push(m), review: (g) => reviewed.push(...g) });
    const flat = (n) => [n, ...n.kids.flatMap(flat)], buttons = flat(host).filter((n) => n.tag === 'button');
    assert.equal(buttons.length, 10);
    for (const b of buttons) await b.onclick();
    assert.deepEqual(acted, ['openShield']); assert.deepEqual(said, ['hello']); assert.deepEqual(reviewed, ['history', 'cookies']);
    assert.deepEqual(panes.sort(), ['accessibility', 'automation', 'camera', 'disk', 'location', 'microphone', 'screen']);
  }
  const { def } = ui();
  assert.match(def.tiles(full)[1].sub, /^\d+ files · \d+ KB$/); assert.equal(def.tiles(empty)[1].sub, 'Nothing found');
  assert.match(def.summary(full).headline, /to review/); assert.match(def.summary(empty).headline, /^No browsing data found/);
});
