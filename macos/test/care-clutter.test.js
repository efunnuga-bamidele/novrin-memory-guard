'use strict';
// My Clutter: what it finds, what it never looks at, and its window page. Every home folder here is made up.
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');
const vm = require('vm');
const policy = require('../src/care/policy');
const similar = require('../src/care/clutter/similar');
const clutter = require('../src/care/scan/clutter');

const DAY = 86400e3;
function rig(t) {
  const home = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'mg-clutter-')));
  t.after(() => { for (const d of ['Documents/locked', 'Downloads/mix/locked']) { try { fs.chmodSync(path.join(home, d), 0o700); } catch { /* not in this test */ } } fs.rmSync(home, { recursive: true, force: true }); });
  const put = (rel, data = 'x', when) => {
    const p = path.join(home, rel); fs.mkdirSync(path.dirname(p), { recursive: true }); fs.writeFileSync(p, data);
    if (when) fs.utimesSync(p, new Date(when), new Date(when));
    return p;
  };
  const scan = (more = {}) => clutter.scan({ home, now: Date.now(), opts: {}, progress() {}, run: async (c) => (/defaults|xattr/.test(c) ? '' : null), thumb: async () => null, ...more });
  return { home, put, scan };
}
const block = (size, fill = 1) => Buffer.alloc(size, fill);
const of = (r, id) => r.groups.find((g) => g.id === id).items;
const names = (r, id) => of(r, id).map((i) => i.name).sort();
const sets = (r, id) => { const m = {}; for (const i of of(r, id)) (m[i.set] ||= []).push(i.name); return Object.values(m); };

/** A 9 x 8 thumbnail from 64 bits: 1 means a step down to the right. `flip` lists the bits to turn over. */
function grey(flip = []) {
  const b = Buffer.alloc(72);
  for (let y = 0; y < 8; y++) { let v = 120; b[y * 9] = v; for (let x = 0; x < 8; x++) { const n = y * 8 + x; v += ((x + y) % 2 === 1) !== flip.includes(n) ? -10 : 10; b[y * 9 + x + 1] = v; } }
  return b;
}

test('duplicates: three copies are one set with the original first; same size, head and tail alone is not a copy', async (t) => {
  const { put, scan } = rig(t);
  put('Downloads/film.mov', block(1.2e6), '2020-01-01');
  put('Documents/film copy.mov', block(1.2e6), '2021-01-01');
  put('Documents/film.mov', block(1.2e6), '2023-01-01');
  const odd = block(1.2e6); odd[600000] = 9;
  put('Documents/odd.mov', odd);
  put('Documents/small a', block(9e5)); put('Documents/small b', block(9e5));
  const r = await scan(), list = of(r, 'duplicates');
  assert.deepEqual(list.map((i) => `${i.detail}/${i.name}`), ['Documents/film.mov', 'Documents/film copy.mov', 'Downloads/film.mov']);
  assert.equal(new Set(list.map((i) => i.set)).size, 1);
  assert.match(list[0].set, /^[0-9a-f]{64}$/);
});

test('duplicates: one file under two names is not a copy', async (t) => {
  const { home, put, scan } = rig(t);
  fs.linkSync(put('Documents/a.bin', block(1.5e6)), path.join(home, 'Documents/b.bin'));
  assert.deepEqual(of(await scan(), 'duplicates'), []);
  put('Documents/c.bin', block(1.5e6));
  assert.equal(of(await scan(), 'duplicates').length, 2, 'a real copy pairs with only one of the two names');
});

test('scan: skips dot-folders, projects, packages, cloud folders, links and files that are not on this Mac', async (t) => {
  const { home, put, scan } = rig(t);
  const data = block(1.3e6);
  put('Documents/seen.bin', data);
  for (const rel of ['.secret/a.bin', 'Documents/.hidden/a.bin', 'Documents/.a.bin', 'Documents/app/src/a.bin', 'Documents/node_modules/a.bin', 'Library/a.bin',
    'Applications/a.bin', 'Pictures/Photos Library.photoslibrary/a.bin', 'Documents/Letter.pages/a.bin', 'Downloads/X.app/a.bin', 'Code/a.bin', 'Dropbox/a.bin']) put(rel, data);
  fs.mkdirSync(path.join(home, 'Documents/app/.git')); fs.mkdirSync(path.join(home, 'Code/.git'));
  fs.symlinkSync(path.join(home, 'Documents/seen.bin'), path.join(home, 'Documents/link.bin'));
  fs.symlinkSync(path.join(home, 'Library'), path.join(home, 'Movies'));
  const away = put('Documents/away.bin', ''), away2 = put('Documents/away2.bin', '');
  for (const p of [away, away2]) { fs.truncateSync(p, 1.3e6); assert.equal(fs.lstatSync(p).blocks, 0, 'this disk must keep empty files sparse'); }
  const r = await scan();
  assert.deepEqual(of(r, 'duplicates'), []);
  for (const n of ['Code', 'Dropbox', 'Movies']) assert.ok(r.limits.some((l) => l.startsWith(`${n} `)), n);
  put('Projects/seen too.bin', data);
  assert.deepEqual(names(await scan(), 'duplicates'), ['seen too.bin', 'seen.bin'], 'other top-level folders are searched');
});

test('similar: near-identical photos taken together form a set; plain, distant or identical ones do not', async (t) => {
  const { put, scan } = rig(t);
  const shots = {}, T = Date.parse('2024-05-01T10:00:00Z');
  const shot = (name, thumb, minutes, data) => { const p = put(`Pictures/${name}`, data || Buffer.concat([block(60e3), Buffer.from(name)]), T + minutes * 60e3); shots[p] = thumb; };
  shot('one.jpg', grey(), 0); shot('two.jpg', grey([1, 9]), 5, block(90e3, 7));
  shot('same.jpg', grey(), 6, Buffer.concat([block(60e3), Buffer.from('one.jpg')]));
  shot('later.jpg', grey(), 200);
  shot('flat1.png', Buffer.alloc(72, 200), 0); shot('flat2.png', Buffer.alloc(72, 201), 1);
  shot('tiny.jpg', grey(), 2, block(4e4));
  const away = put('Pictures/away.jpg', ''); fs.truncateSync(away, 9e4);
  let now = 0, most = 0;
  const r = await scan({ thumb: async (p) => { assert.notEqual(p, away, 'opening it would download it'); most = Math.max(most, ++now); await new Promise((k) => setTimeout(k, 2)); now--; return shots[p] || null; } });
  assert.deepEqual(r.limits, []);
  const found = sets(r, 'similar');
  assert.equal(found.length, 1);
  assert.equal(found[0][0], 'two.jpg', 'the largest file comes first'); assert.equal(found[0].length, 2);
  assert.ok(most <= 8);
  assert.match(r.groups.find((g) => g.id === 'similar').note, /Photos library are not looked at/);
});

test('similar: sets do not chain, whichever photo came first', () => {
  const A = similar.hash(grey()), B = similar.hash(grey([0, 8, 16, 24, 32])), C = similar.hash(grey([0, 8, 16, 24, 32, 40, 48, 56, 2, 10]));
  for (const order of [[A, B, C], [B, A, C], [C, B, A]]) {
    const out = similar.group(order.map((hash, i) => ({ hash, time: i })));
    assert.equal(out.length, 1);
    assert.ok(!out.some((s) => s.some((p) => p.hash === A) && s.some((p) => p.hash === C)));
  }
});

test('similar: at most 8 previews at once, only the newest 4,000, and a failed preview is reported', async () => {
  let now = 0, most = 0, asked = 0;
  const list = Array.from({ length: 4005 }, (_, i) => ({ path: `/${i}`, name: `${i}.jpg`, size: 6e4, born: i, mtime: i }));
  const seen = new Set();
  const r = await similar.find(list, { known: new Map(), read: {}, fresh: () => true, progress() {},
    thumb: async (p) => { asked++; seen.add(p); most = Math.max(most, ++now); await null; now--; return null; } });
  assert.equal(most, 8); assert.equal(asked, 4000); assert.ok(!seen.has('/4') && seen.has('/5'));
  assert.deepEqual([r.skipped, r.failed], [5, 4000]);
});

test('large: files of 50 MB with a kind, a folder and when macOS says they were last opened', async (t) => {
  const { put, scan } = rig(t);
  put('Movies/trip/film.mp4', block(51e6)); put('Documents/disk.dmg', block(50e6, 2)); put('Documents/less.zip', block(4.9e7, 3));
  const r = await scan({ run: async (cmd, args) => (/defaults|xattr/.test(cmd) ? '' : args.slice(3).map((p) => (p.endsWith('.mp4') ? '2022-03-04 05:06:07 +0000' : '(null)')).join('\0')) });
  assert.deepEqual(of(r, 'large').map((i) => [i.name, i.kind, i.detail]), [['film.mp4', 'Movies', 'Movies › trip'], ['disk.dmg', 'Disk images', 'Documents']]);
  assert.equal(of(r, 'large')[0].date, Date.UTC(2022, 2, 4, 5, 6, 7));
  assert.ok(Math.abs(of(r, 'large')[1].date - Date.now()) < DAY);
});

test('downloads: only what has been there untouched for 30 days, never a folder holding a project or a library', async (t) => {
  const { home, put, scan } = rig(t);
  put('Downloads/setup.dmg'); put('Downloads/pack/a/b.txt'); put('Downloads/work/repo/.git/HEAD'); put('Downloads/old/Pics.photoslibrary/x');
  put('Downloads/.hidden'); put('Downloads/empty', ''); put('Documents/other.txt');
  fs.symlinkSync('/usr', path.join(home, 'Downloads/link'));
  put('Downloads/unzipped.txt', 'x', '2015-01-01');
  assert.deepEqual(names(await scan(), 'downloads'), [], 'a new arrival with an old date is not old');
  const later = await scan({ now: Date.now() + 31 * DAY });
  assert.deepEqual(names(later, 'downloads'), ['pack', 'setup.dmg', 'unzipped.txt']);
  assert.ok(of(later, 'downloads').every((i) => i.bytes > 0 && i.date));
  const soon = Date.now() + 40 * DAY;
  fs.utimesSync(path.join(home, 'Downloads/pack/a/b.txt'), new Date(soon - DAY), new Date(soon - DAY));
  assert.ok(!names(await scan({ now: soon }), 'downloads').includes('pack'), 'a recent change deep inside keeps the folder');
});

test('smart: looks only in Downloads, for copies from 100 KB and old items', async (t) => {
  const { put, scan } = rig(t);
  for (const n of ['a', 'b']) { put(`Downloads/${n}.zip`, block(12e4)); put(`Documents/${n}.mov`, block(2e6)); }
  let thumbs = 0;
  const r = await scan({ opts: { smart: true }, thumb: async () => { thumbs++; return null; } });
  assert.deepEqual(r.groups.map((g) => g.id), ['duplicates', 'downloads']);
  assert.deepEqual(names(r, 'duplicates'), ['a.zip', 'b.zip']); assert.equal(thumbs, 0);
});

test('safety: every item of a full scan may go to the Trash and none is preselected', async (t) => {
  const { home, put, scan } = rig(t);
  const thumbs = {};
  for (const d of ['Desktop', 'Documents', 'Downloads', 'Pictures', 'Public', 'Things']) {
    put(`${d}/copy.bin`, block(1.1e6)); put(`${d}/big-${d}.iso`, block(50e6, d.length));
    thumbs[put(`${d}/pic.jpg`, Buffer.concat([block(7e4), Buffer.from(d)]))] = grey([d.length]);
  }
  const r = await scan({ now: Date.now() + 31 * DAY, thumb: async (p) => thumbs[p] });
  for (const g of r.groups) {
    assert.ok(g.items.length > 1, g.id);
    for (const i of g.items) { assert.equal(policy.check(i.path, 'trash', home), null, i.path); assert.equal(i.mode, 'trash'); assert.ok(!i.selected); }
  }
  const dup = new Set(of(r, 'duplicates').map((i) => i.set));
  assert.ok(of(r, 'similar').every((i) => !dup.has(i.set)));
});

test('limits: a folder that cannot be read is named, with where to allow it', { skip: process.getuid() === 0 }, async (t) => {
  const { home, put, scan } = rig(t);
  put('Documents/locked/a.bin', block(1.1e6)); put('Downloads/mix/locked/b'); put('Downloads/mix/open'); put('Downloads/c');
  for (const d of ['Documents/locked', 'Downloads/mix/locked']) fs.chmodSync(path.join(home, d), 0);
  const r = await scan({ now: Date.now() + 31 * DAY });
  for (const d of ['Documents/locked', 'Downloads/mix/locked']) assert.equal(r.limits.filter((l) => l.includes(`“${d}”`)).length, 1, d);
  assert.match(r.limits[0], /Files and Folders.*Full Disk Access/);
  assert.deepEqual(names(r, 'downloads'), ['c'], 'a folder that cannot be looked through is not offered');
});

test('scan: a file deleted or changed on the way is left out, not fatal', async (t) => {
  for (const stage of ['Comparing', 'Looking at', 'Checking']) {
    const { home, put, scan } = rig(t);
    const thumbs = {};
    for (const n of ['a', 'b', 'c', 'd']) put(`Documents/${n}.bin`, block(1.1e6));
    for (const n of ['e', 'f', 'g']) thumbs[put(`Pictures/${n}.jpg`, Buffer.concat([block(7e4), Buffer.from(n)]))] = grey();
    put('Downloads/z');
    let hit = false;
    const r = await scan({ thumb: async (p) => (fs.existsSync(p) ? thumbs[p] : null), progress: (text) => {
      if (hit || !text.startsWith(stage)) return;
      hit = true; fs.rmSync(path.join(home, 'Documents/a.bin')); fs.appendFileSync(path.join(home, 'Documents/b.bin'), 'more'); fs.rmSync(path.join(home, 'Pictures/e.jpg'));
    } });
    assert.ok(hit, stage);
    assert.deepEqual(names(r, 'duplicates'), ['c.bin', 'd.bin'], stage);
    assert.deepEqual(names(r, 'similar'), ['f.jpg', 'g.jpg'], stage);
  }
});

function page() {
  let def;
  const box = { Care: { define: (d) => { def = d; } }, careRules: require('../src/ui/care/rules') };
  vm.runInNewContext(fs.readFileSync(path.join(__dirname, '../src/ui/care/clutter.js'), 'utf8'), box);
  return def;
}
const plain = (x) => JSON.parse(JSON.stringify(x));

test('window: the page shows full, empty, partial and Smart Care results without overclaiming', () => {
  const def = page(), it = (set, bytes) => ({ id: `${set}${bytes}`, bytes, set, blocked: null });
  const full = { limits: [], data: { smart: false }, groups: [{ id: 'duplicates', items: [it('a', 5e6), it('a', 5e6), it('a', 5e6), it('b', 2e6), it('b', 2e6)] },
    { id: 'similar', items: [it('p1', 3e6), it('p1', 2e6)] }, { id: 'large', items: [it('', 2e9)] }, { id: 'downloads', items: [] }] };
  const [dup, sim, large, old] = def.tiles(full);
  assert.equal(dup.sub, '3 extra copies. Keeping one of each could free up to 12 MB.'); assert.equal(dup.wide, true);
  assert.equal(sim.sub, '2 photos in 1 set, 5 MB'); assert.equal(large.sub, '1 file, 2.0 GB');
  assert.deepEqual([old.sub, old.groups], ['None found', null]);
  assert.deepEqual(plain(def.smart(full)), { value: '3 duplicate files', sub: 'to review', ids: [] });

  const empty = { groups: full.groups.map((g) => ({ ...g, items: [] })), limits: [], data: { smart: false } };
  assert.equal(def.summary(empty).headline, 'Nothing to sort out'); assert.equal(def.tiles(empty).length, 4);
  const partial = { ...empty, limits: ['x'] };
  assert.notEqual(def.summary(partial).headline, 'Nothing to sort out'); assert.equal(def.smart(partial).value, 'Not fully checked');
  assert.match(def.tiles(partial)[0].sub, /could be checked/);

  const quick = { limits: [], data: { smart: true }, groups: [full.groups[0], full.groups[3]] };
  assert.equal(def.smart(quick).value, '3 duplicate downloads');
  let again = 0;
  def.tiles(quick)[1].onClick({ rescan: () => { again++; } });
  assert.equal(again, 1, 'an area Smart Care did not check offers a scan, not "None found"');
  assert.deepEqual(plain(def.smart({ groups: [], limits: [] }).ids), []);
});
