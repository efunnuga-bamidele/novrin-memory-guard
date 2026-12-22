'use strict';
// The removal rules: what may go, how, and what is checked again right before it goes.
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { EventEmitter } = require('events');
const policy = require('../src/care/policy');
const service = require('../src/care/service');
const walk = require('../src/care/walk');

const H = '/Users/x';
const ok = (p, m) => assert.equal(policy.check(p, m, H), null, `${m} ${p}`);
const no = (p, m) => assert.ok(policy.check(p, m, H), `${m} ${p} must be refused`);

test('policy: deleting for good is limited to caches, logs, browsing data and the Trash', () => {
  for (const p of ['Library/Caches/a', 'Library/Logs/a.log', '.Trash/x', 'Library/Developer/Xcode/DerivedData/App-abc', '.npm/_cacache/tmp',
    'Library/Containers/com.a/Data/Library/Caches/x', 'Library/Application Support/Google/Chrome/Default/History',
    'Library/Application Support/BraveSoftware/Brave-Browser/Profile 2/Network/Cookies', 'Library/Application Support/Slack/Cache',
    'Library/Application Support/Firefox/Profiles/ab.default/cookies.sqlite']) ok(`${H}/${p}`, 'delete');
  for (const p of ['Library/Caches', '.Trash', 'Library', '', 'Documents/a.txt', 'Library/Caches/CloudKit/x',
    'Library/Application Support/Google/Chrome/Default/Login Data', 'Library/Application Support/Google/Chrome/Default/Bookmarks',
    'Library/Application Support/Google/Chrome/Default', 'Library/Application Support/Firefox/Profiles/ab.default/places.sqlite',
    'Library/Application Support/Firefox/Profiles/ab.default/logins.json', 'Library/Containers/com.a/Data/Documents/x']) no(`${H}/${p}`.replace(/\/$/, ''), 'delete');
  no('/Applications/A.app', 'delete');
});

test('policy: the Trash never takes system folders, keychains, mail, cloud folders, photo libraries or dot-folders', () => {
  for (const p of ['Downloads/a.dmg', 'Documents/old/b.zip', 'Library/Application Support/Foo', 'Library/Preferences/com.foo.plist',
    'Library/Containers/com.foo', 'Applications/Foo.app', 'Library/Containers/com.apple.mail/Data/Library/Mail Downloads/a']) ok(`${H}/${p}`, 'trash');
  for (const p of ['Downloads', 'Documents', 'Library', 'Library/Keychains', 'Library/Keychains/login.keychain-db', 'Library/Mail/V10', 'Library/Messages/chat.db',
    'Library/Mobile Documents/a', 'Library/CloudStorage/Dropbox/a', 'Pictures/Photos Library.photoslibrary', 'Pictures/Photos Library.photoslibrary/originals/1.heic',
    '.ssh/id_ed25519', 'code/.git', 'Dropbox/a', 'OneDrive - Work/a', 'Google Drive/a', 'Library/Application Support', 'Library/Application Support/AddressBook', 'Library/Application Support/MobileSync',
    'Library/Preferences/com.apple.finder.plist', 'Library/Containers/com.apple.mail', 'Library/Application Support/Foo/deep']) no(`${H}/${p}`, 'trash');
  ok('/Applications/Foo.app', 'trash'); ok('/Applications/Utilities2/Foo.app', 'trash');
  for (const p of ['/Applications', '/System/Applications/Mail.app', '/Applications/Foo.app/Contents/Bar.app', '/Users/y/Downloads/a', '/Library/Caches/a',
    '/Applications/Novrin Memory Guard.app', `${H}/Library/Application Support/Novrin Memory Guard`]) no(p, 'trash');
  for (const p of [`${H}/Downloads/../.ssh/a`, `${H}/Downloads/a/`, 'Downloads/a', `${H}/Downloads//a`, null, 7]) no(p, 'trash');
  no(`${H}/Downloads/a`, 'other');
});

function rig(t, groups, { answer = true, openApps } = {}) {
  const home = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'mg-care-')));
  t.after(() => fs.rmSync(home, { recursive: true, force: true }));
  const put = (rel, text = 'x') => { const p = path.join(home, rel); fs.mkdirSync(path.dirname(p), { recursive: true }); fs.writeFileSync(p, text); return p; };
  const trashed = [], asked = [];
  const svc = service.create({ home, openApps, trash: async (p) => { trashed.push(p); fs.rmSync(p, { recursive: true }); },
    confirm: async (q) => { asked.push(q); return typeof answer === 'function' ? answer(put, home) : answer; },
    spawn: () => { const w = new EventEmitter(); w.terminate = () => {}; w.postMessage = () => {};
      setImmediate(() => w.emit('message', { result: { groups: groups(put, home), limits: [] } })); return w; } });
  return { home, put, trashed, asked, svc };
}
const one = (items) => [{ id: 'g', title: 'G', items }];

test('service: nothing goes without the confirm, and the confirm says what is permanent', async (t) => {
  const r = rig(t, (put) => one([{ path: put('Library/Caches/a'), name: 'a', bytes: 2e6, mode: 'delete', selected: true },
    { path: put('Downloads/b'), name: 'b', bytes: 1e6, mode: 'trash' }]), { answer: false });
  const res = await r.svc.scan('cleanup');
  const ids = res.groups[0].items.map((i) => i.id);
  assert.deepEqual(await r.svc.remove(ids), { ok: false, error: null });
  assert.ok(fs.existsSync(path.join(r.home, 'Library/Caches/a')));
  assert.match(r.asked[0].detail, /deleted for good. This cannot be undone/);
  assert.match(r.asked[0].detail, /move to the Trash/);
});

test('service: removes by id only; unknown ids and paths do nothing', async (t) => {
  const r = rig(t, (put) => one([{ path: put('Library/Caches/a'), name: 'a', bytes: 5, mode: 'delete' }, { path: put('Downloads/b'), name: 'b', bytes: 7, mode: 'trash' }]));
  const res = await r.svc.scan('cleanup');
  assert.equal((await r.svc.remove([path.join(r.home, 'Downloads/b'), 'i999'])).ok, false);
  const out = await r.svc.remove(res.groups[0].items.map((i) => i.id));
  assert.equal(out.removed.length, 2); assert.equal(out.bytes, 12);
  assert.deepEqual(r.trashed, [path.join(r.home, 'Downloads/b')]);
  assert.ok(!fs.existsSync(path.join(r.home, 'Library/Caches/a')));
});

test('service: a scanner cannot offer what the policy refuses, nor preselect it', async (t) => {
  const r = rig(t, (put) => one([{ path: put('.ssh/id'), name: 'id', bytes: 1, mode: 'trash', selected: true }]));
  const it = (await r.svc.scan('cleanup')).groups[0].items[0];
  assert.ok(it.blocked); assert.equal(it.selected, false);
  assert.equal((await r.svc.remove([it.id])).ok, false);
});

test('service: a file replaced, changed or linked elsewhere while the confirm was open is kept', async (t) => {
  let home;
  const r = rig(t, (put, h) => { home = h; put('Downloads/d/c'); return one([
    { path: put('Downloads/a'), name: 'a', bytes: 1, mode: 'trash' }, { path: put('Downloads/b'), name: 'b', bytes: 1, mode: 'trash' },
    { path: path.join(h, 'Downloads/d/c'), name: 'c', bytes: 1, mode: 'trash' }]); }, { answer: () => {
    fs.renameSync(path.join(home, 'Downloads/a'), path.join(home, 'Downloads/a.old')); fs.writeFileSync(path.join(home, 'Downloads/a'), 'new');
    fs.writeFileSync(path.join(home, 'Downloads/b'), 'edited, longer');
    fs.renameSync(path.join(home, 'Downloads/d'), path.join(home, 'Downloads/real')); fs.symlinkSync(path.join(home, 'Downloads/real'), path.join(home, 'Downloads/d'));
    return true;
  } });
  const out = await r.svc.remove((await r.svc.scan('clutter')).groups[0].items.map((i) => i.id));
  assert.equal(out.removed.length, 0); assert.equal(out.failed.length, 3); assert.deepEqual(r.trashed, []);
});

test('service: one copy of a duplicate set always survives, even if the unticked copy vanished', async (t) => {
  let home;
  const mk = (put, h) => { home = h; return one(['1', '2', '3'].map((n) => ({ path: put(`Downloads/${n}`, 'same'), name: n, bytes: 4, mode: 'trash', set: 's' }))); };
  const all = rig(t, mk);
  let ids = (await all.svc.scan('clutter')).groups[0].items.map((i) => i.id);
  let out = await all.svc.remove(ids);
  assert.equal(all.trashed.length, 0); assert.equal(out.failed.length, 3);
  const two = rig(t, mk);
  ids = (await two.svc.scan('clutter')).groups[0].items.map((i) => i.id);
  fs.rmSync(path.join(home, 'Downloads/3'));
  out = await two.svc.remove(ids.slice(0, 2));
  assert.equal(two.trashed.length, 0, 'the kept copy is gone, so neither other copy may go');
});

test('service: the last copy survives when copies are ticked in different groups or inside a ticked folder', async (t) => {
  const mk = (put, h) => { const a = put('Downloads/a', 'same'), b = put('Downloads/old/b', 'same');
    const row = (p, o) => ({ path: p, name: path.basename(p), bytes: 4, mode: 'trash', ...o });
    return [{ id: 'duplicates', title: 'D', items: [row(a, { set: 's' }), row(b, { set: 's' })] },
      { id: 'large', title: 'L', items: [row(a), row(b)] }, { id: 'downloads', title: 'O', items: [row(path.join(h, 'Downloads/old'))] }]; };
  for (const pick of [[[0, 0], [1, 1]], [[1, 0], [1, 1]], [[0, 0], [2, 0]], [[1, 0], [2, 0]]]) {
    const r = rig(t, mk); const g = (await r.svc.scan('clutter')).groups;
    const out = await r.svc.remove(pick.map(([x, y]) => g[x].items[y].id));
    assert.deepEqual(r.trashed, [], JSON.stringify(pick)); assert.equal(out.failed.length, 2);
  }
  const r = rig(t, mk); const g = (await r.svc.scan('clutter')).groups;
  const out = await r.svc.remove([g[0].items[0].id, g[1].items[0].id]);
  assert.equal(r.trashed.length, 1); assert.equal(out.bytes, 4); assert.equal(out.removed.length, 2);
  assert.match(r.asked[0].message, /1 item /);
});

test('service: files of an app that was opened after the scan are kept, also when nobody can tell', async (t) => {
  for (const [openApps, gone] of [[async () => new Set(['safari']), 0], [async () => null, 0], [async () => new Set(), 1]]) {
    const r = rig(t, (put) => one([{ path: put('Library/Caches/h'), name: 'h', bytes: 1, mode: 'delete', quit: 'Safari' }]), { openApps });
    const out = await r.svc.remove((await r.svc.scan('protection')).groups[0].items.map((i) => i.id));
    assert.equal(out.removed.length, gone);
  }
});

test('service: unknown sections and inherited names are not actions', async (t) => {
  const r = rig(t, () => []);
  for (const [s, n] of [['nope', 'x'], ['constructor', 'call'], ['cleanup', 'toString']]) assert.equal((await r.svc.act(s, n)).ok, false);
});

test('walk: does not follow links and reports what it cannot read', (t) => {
  const home = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'mg-walk-')));
  t.after(() => { fs.chmodSync(path.join(home, 'locked'), 0o700); fs.rmSync(home, { recursive: true, force: true }); });
  fs.mkdirSync(path.join(home, 'a')); fs.writeFileSync(path.join(home, 'a/f'), 'x'); fs.symlinkSync('/usr', path.join(home, 'link'));
  fs.mkdirSync(path.join(home, 'locked'), { mode: 0 });
  const seen = [], bad = [];
  walk.walk(home, (p) => { seen.push(path.relative(home, p)); }, (p) => bad.push(path.relative(home, p)));
  assert.deepEqual(seen.sort(), ['a', 'a/f', 'link', 'locked']); assert.deepEqual(bad, ['locked']);
});
