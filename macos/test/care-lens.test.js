'use strict';
// Space Lens: the measured tree, the bubble layout and the ticking rules.
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');
const vm = require('vm');
const lens = require('../src/care/scan/lens');
const policy = require('../src/care/policy');
const walk = require('../src/care/walk');
const ui = require('../src/ui/care/lens');

const MB = 1024 * 1024;
function temp(t) {
  const home = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'mg-lens-')));
  t.after(() => { for (const d of ['locked', 'Documents/shut']) try { fs.chmodSync(path.join(home, d), 0o700); } catch { /* not made */ } fs.rmSync(home, { recursive: true, force: true }); });
  const put = (rel, n = 10) => { const p = path.join(home, rel); fs.mkdirSync(path.dirname(p), { recursive: true }); fs.writeFileSync(p, Buffer.alloc(n, 1)); return p; };
  return { home, put };
}
const scan = (home) => lens.scan({ home, progress: () => {}, run: async () => null });
const sums = (n) => { if (!n.dir) return; assert.equal(n.bytes, n.rest + n.children.reduce((s, c) => s + c.bytes, 0), n.path); n.children.forEach(sums); };
const find = (n, name) => n.name === name ? n : n.children.map((c) => find(c, name)).find(Boolean);

test('scan: the tree adds up to the disk use of the folder, hard links once, links not followed', async (t) => {
  const { home, put } = temp(t);
  const big = put('Movies/a.mov', 3 * MB); fs.linkSync(big, path.join(home, 'Movies/again.mov'));
  put('.hidden/x', 2 * MB); put('Documents/one/two/three/four/five/six/deep', 2 * MB); put('Documents/small', 9000);
  fs.symlinkSync('/usr', path.join(home, 'link'));
  const { data, groups } = await scan(home);
  assert.equal(data.tree.bytes, walk.size(home)); sums(data.tree);
  assert.ok(find(data.tree, '.hidden')); assert.ok(find(data.tree, 'four')); assert.equal(find(data.tree, 'five'), undefined, 'five levels at most');
  assert.equal(find(data.tree, 'small'), undefined); assert.ok(data.disk.total >= data.disk.free && data.disk.free > 0);
  assert.deepEqual(new Set(groups[0].items.map((i) => i.path)), new Set(lens.below(data.tree).map((x) => x.node.path)));
});

test('scan: only what the policy allows can be ticked, and nothing is preselected', async (t) => {
  const { home, put } = temp(t);
  for (const p of ['Downloads/a.dmg', 'Library/Keychains/k', '.ssh/id', 'Pictures/Old/My.photoslibrary/originals/1', 'Pictures/Trip/1.jpg']) put(p, 2 * MB);
  const items = (await scan(home)).groups[0].items, at = (rel) => items.find((i) => i.path === path.join(home, rel));
  for (const i of items) { assert.equal(i.selected, false); assert.equal(i.mode, 'trash'); if (i.blocked == null) assert.equal(policy.check(i.path, 'trash', home), null, i.path); else assert.ok(i.blocked); }
  for (const p of ['Downloads/a.dmg', 'Pictures/Trip', 'Pictures/Trip/1.jpg']) assert.equal(at(p).blocked, undefined, p);
  for (const p of ['Downloads', 'Library', 'Library/Keychains', '.ssh', 'Pictures/Old', 'Pictures/Old/My.photoslibrary']) assert.ok(at(p).blocked, p);
});

test('scan: app data, browser profiles, installed apps and folders holding a cloud folder cannot be ticked', async (t) => {
  const { home, put } = temp(t);
  for (const p of ['Library/Application Support/Google/Chrome/Default/Login Data', 'Library/Application Support/Foo/a', 'Applications/Foo.app/Contents/a', 'Work/Dropbox/a', 'Work2/a']) put(p, 2 * MB);
  const items = (await scan(home)).groups[0].items, at = (rel) => items.find((i) => i.path === path.join(home, rel));
  for (const i of items) if (i.path.includes('/Library/')) assert.ok(i.blocked, i.path);
  for (const p of ['Applications/Foo.app', 'Work', 'Work/Dropbox']) assert.ok(at(p).blocked, p);
  assert.equal(at('Work2').blocked, undefined);
});

test('scan: a folder that cannot be read is flagged and named, never shown as empty', async (t) => {
  const { home, put } = temp(t);
  put('Documents/a', 2 * MB);
  for (const d of ['locked', 'Documents/shut']) { fs.mkdirSync(path.join(home, d)); fs.chmodSync(path.join(home, d), 0); }
  const { data, groups, limits } = await scan(home);
  assert.equal(find(data.tree, 'locked').unread, true); assert.equal(find(data.tree, 'shut').unread, true);
  assert.equal(find(data.tree, 'Documents').partial, true); assert.equal(data.tree.partial, true);
  assert.ok(groups[0].items.find((i) => i.name === 'shut').blocked);
  assert.equal(limits.length, 2);
  assert.ok(limits.some((l) => /^locked could not be read/.test(l)) && limits.some((l) => /^Some of Documents/.test(l)));
  for (const l of limits) assert.match(l, /Full Disk Access/);
});

test('scan: a wide home stays bounded and still adds up', (t) => {
  const { home, put } = temp(t);
  for (let i = 0; i < 12; i++) for (let j = 0; j < 12; j++) put(`d${i}/f${j}`, 5000 * (1 + ((i + j) % 4)));
  const { tree } = lens.grow(home, { limits: { wide: 8, deep: 5, min: 1, nodes: 50 } });
  assert.equal(lens.below(tree).length + 1, 50); assert.equal(tree.children.length, 8); assert.equal(tree.bytes, walk.size(home)); sums(tree);
  assert.deepEqual(lens.LIMITS, { wide: 40, deep: 5, min: 1e6, nodes: 6000 });
});

test('layout: no two circles touch, all are inside, and the same sizes give the same picture', () => {
  for (const [w, h] of [[640, 470], [430, 330], [300, 600]]) for (const n of [1, 2, 12, 40, 41]) for (const even of [true, false]) {
    const sizes = Array.from({ length: n }, (_, i) => (even ? 5e9 : 4e11 / (i + 1) ** 2.4)); if (n > 2 && !even) sizes[2] = 0;
    const c = ui.layout(sizes, w, h);
    assert.deepEqual(ui.layout(sizes, w, h), c);
    c.forEach((a, i) => {
      assert.ok(a.r > 0 && a.x - a.r >= -0.5 && a.x + a.r <= w + 0.5 && a.y - a.r >= -0.5 && a.y + a.r <= h + 0.5, `${w}x${h} n${n} #${i}`);
      for (const b of c.slice(i + 1)) assert.ok(Math.hypot(a.x - b.x, a.y - b.y) >= a.r + b.r - 0.5, `${w}x${h} n${n} overlap`);
    });
  }
  const [a, b] = ui.layout([400, 100], 600, 400); assert.ok(Math.abs(a.r / b.r - 2) < 1e-9, 'area follows size');
});

test('ticking: a folder covers its contents, so only the folder is sent', () => {
  const byId = new Map([['f', '/h/a'], ['c', '/h/a/b'], ['g', '/h/a/b/c'], ['n', '/h/ab']].map(([id, p]) => [id, { id, path: p }]));
  assert.deepEqual(ui.topmost(new Set(['c', 'f', 'g', 'n', 'gone']), byId), ['f', 'n']);
  assert.deepEqual([...ui.tick(new Set(['g', 'n']), 'f', true, byId)], ['n', 'f']);
  assert.deepEqual([...ui.tick(new Set(['f', 'n']), 'f', false, byId)], ['n']);
});

test('window: loads without a page, and its summary holds for empty and full results', () => {
  const defs = [], window = { Care: { define: (d) => defs.push(d) }, careRules: require('../src/ui/care/rules') };
  vm.runInNewContext(fs.readFileSync(path.join(__dirname, '../src/ui/care/lens.js'), 'utf8'), { window });
  const [d] = defs; assert.equal(d.id, 'lens'); assert.equal(d.noRun, true); assert.equal(typeof d.render, 'function');
  assert.ok(d.summary({ groups: [], limits: [], data: null }).headline);
  const full = (extra) => d.summary({ groups: [], data: { tree: { bytes: 3.1e9, ...extra }, disk: { total: 5e11, free: 2e11 } } });
  assert.equal(full({}).headline, 'Your home folder uses 3.1 GB'); assert.match(full({}).sub, /200\.0 GB free of 500\.0 GB/);
  assert.match(full({ partial: true }).headline, /at least/); assert.match(full({ unread: true }).headline, /could not be read/);
});
