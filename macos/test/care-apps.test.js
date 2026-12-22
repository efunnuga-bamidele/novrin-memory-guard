'use strict';
// Applications: which files belong to which app, what counts as a leftover, how versions compare, what the window sends.
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');
const vm = require('vm');
const policy = require('../src/care/policy');
const scanner = require('../src/care/scan/apps');
const acts = require('../src/care/act/apps');
const R = require('../src/ui/care/rules');
const { compare, newest, safeUrl, fetchText } = acts.parts;

const NOW = Date.UTC(2026, 11, 22), OLD = new Date(NOW - 90 * 864e5);

/** A made-up home. Plists hold JSON, which the stand-in plutil returns as is. */
function rig(t, { ps = '', mdfind = () => '', extra = () => undefined } = {}) {
  const home = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'mg-apps-')));
  t.after(() => fs.rmSync(home, { recursive: true, force: true }));
  const calls = [], folders = [path.join(home, 'Applications')];
  const put = (rel, text = 'x', when = OLD) => {
    const p = path.join(home, rel); fs.mkdirSync(path.dirname(p), { recursive: true }); fs.writeFileSync(p, text); fs.utimesSync(p, when, when);
    for (let d = path.dirname(p); d !== home; d = path.dirname(d)) fs.utimesSync(d, when, when);
    return p;
  };
  const app = (name, id, info = {}) => put(`Applications/${name}.app/Contents/Info.plist`, JSON.stringify({ CFBundleIdentifier: id, CFBundleName: name, CFBundleShortVersionString: '1.0', CFBundleVersion: '100', ...info }));
  const run = async (cmd, args) => {
    calls.push([cmd, ...args]);
    const x = extra(cmd, args); if (x !== undefined) return x;
    if (cmd === '/usr/bin/plutil') { if (args[0] !== '-convert') return null; try { return fs.readFileSync(args.at(-1), 'utf8'); } catch { return null; } }
    if (cmd === '/bin/ps') return typeof ps === 'function' ? ps(home) : ps;
    if (cmd === '/usr/bin/mdls') return '2026-01-02 10:00:00 +0000';
    if (cmd === '/usr/bin/sw_vers') return '15.2\n';
    if (cmd === '/usr/bin/mdfind') return /com\.apple\.finder/.test(args[0]) ? '/System/Library/CoreServices/Finder.app\n' : mdfind(args[0]);
    if (cmd === '/usr/bin/open') return '';
    if (cmd === '/usr/bin/codesign') return '<plist></plist>';
    throw new Error(`unexpected command ${cmd}`);
  };
  const scan = () => scanner.scan({ home, now: NOW, opts: {}, progress() {}, run }, { folders });
  return { home, put, app, run, calls, folders, scan };
}
const group = (r, id) => r.groups.find((g) => g.id === id).items;
const dataOf = (r, id) => group(r, 'uninstall').filter((i) => i.kind === 'App data' && i.meta.app === id).map((i) => i.path.split('/Library/')[1]).sort();
const left = (r) => group(r, 'leftovers').map((i) => i.path.split('/Library/')[1]).sort();

test('apps: an app is offered with the files that carry its id, and everything offered passes the policy', async (t) => {
  const r = rig(t);
  r.app('Foo Writer', 'com.foo.app', { CFBundleShortVersionString: '2.1' }); r.app('Suite/Inner', 'net.inner.app'); r.app('Notes2', 'com.apple.notes2'); r.app('Novrin Memory Guard', 'org.novrin.memoryguard.mac');
  const mine = ['Application Support/com.foo.app/x', 'Application Support/foo writer/x', 'Preferences/com.foo.app.plist', 'Preferences/com.foo.app.helper.plist', 'Containers/com.foo.app/x',
    'Group Containers/ABCDE12345.com.foo.app/x', 'Group Containers/group.com.foo.app/x', 'Saved Application State/com.foo.app.savedState/x', 'HTTPStorages/com.foo.app.binarycookies',
    'WebKit/com.foo.app/x', 'LaunchAgents/com.foo.app.plist', 'Application Scripts/com.foo.app/x', 'Caches/com.foo.app/x', 'Logs/Foo Writer/x', 'Cookies/com.foo.app.binarycookies'];
  for (const f of mine) r.put(`Library/${f}`);
  r.put('Library/Containers/org.gone.app/x'); r.put('Library/Preferences/com.apple.finder.plist'); r.put('Library/WebKit/Foo Writer/x');
  const out = await r.scan();
  assert.deepEqual(dataOf(out, 'com.foo.app'), mine.map((f) => f.replace(/\/x$/, '')).sort());
  assert.deepEqual(group(out, 'uninstall').filter((i) => i.kind === 'App').map((i) => i.name).sort(), ['Foo Writer', 'Inner']);
  const all = out.groups.flatMap((g) => g.items);
  assert.equal(all.filter((i) => i.blocked).length, 0); assert.ok(all.length > 15);
  for (const i of all) { assert.equal(policy.check(i.path, i.mode, r.home), null, i.path); assert.equal(i.mode, 'trash'); assert.ok(!i.selected); }
  const foo = out.data.apps.find((a) => a.id === 'com.foo.app');
  assert.equal(foo.version, '2.1'); assert.equal(foo.running, false); assert.equal(foo.lastUsed, Date.UTC(2026, 0, 2, 10)); assert.ok(foo.bytes > 0 && foo.dataBytes > 0);
  for (const area of Object.keys(scanner.AREAS)) assert.equal(policy.check(`${r.home}/Library/${area}/com.foo.app`, 'trash', r.home), null, area);
});

test('apps: look-alike ids, longer installed ids and shared names are never claimed', async (t) => {
  const r = rig(t);
  r.app('Foo', 'com.foo.app'); r.app('Short', 'com.foo'); r.app('Longer', 'com.foo.app.pro'); r.app('Host', 'org.host.main');
  r.put('Applications/Host.app/Contents/PlugIns/P.appex/Contents/Info.plist', JSON.stringify({ CFBundleIdentifier: 'com.foo.app.shared' }));
  r.app('Same', 'a.one.x'); r.app('Suite/Same', 'b.two.x'); r.app('Google', 'com.google.search'); r.app('Browser', 'com.google.browser'); r.app('Fire', 'org.fire.x'); r.app('Fire Beta', 'org.firebeta.x'); r.app('Abc', 'q.abc.x');
  for (const n of ['com.foo.app2', 'com.foo.apple', 'com.foo.app-x', 'xcom.foo.app', 'com.foo.app.pro', 'com.foo.app.pro.helper', 'com.foo.app.shared', 'Com.Foo.App.Pro.x', 'com.foobar', 'Same', 'Google', 'Fire', 'Abc', 'Foo']) r.put(`Library/Application Support/${n}/x`);
  r.put('Library/Group Containers/ABCDE12345.org.com.foo.app/x'); r.put('Library/Preferences/com.foo.app.plist');
  const out = await r.scan(), s = (l) => l.map((n) => `Application Support/${n}`);
  assert.deepEqual(dataOf(out, 'com.foo.app'), ['Preferences/com.foo.app.plist'], 'and "Foo" is shorter than 4 letters');
  assert.deepEqual(dataOf(out, 'com.foo.app.pro'), s(['com.foo.app.pro', 'com.foo.app.pro.helper']));
  assert.deepEqual(dataOf(out, 'com.foo'), s(['com.foo.app-x', 'com.foo.app2', 'com.foo.apple']), 'com.foo owns com.foo.* that no longer id has');
  for (const id of ['a.one.x', 'b.two.x', 'com.google.search', 'org.fire.x', 'q.abc.x', 'org.host.main']) assert.deepEqual(dataOf(out, id), [], id);
});

test('apps: a running app is blocked with its data; an unknown answer blocks too; two copies share their data', async (t) => {
  const r = rig(t, { ps: (home) => `/sbin/launchd\n${home}/Applications/Foo.app/Contents/MacOS/Foo\n${home}/Applications/Barista.app/x\n` });
  r.app('Foo', 'com.foo.app'); r.app('Bar', 'com.bar.app'); r.app('Suite/Bar copy', 'com.bar.app');
  r.put('Library/Preferences/com.foo.app.plist'); r.put('Library/Preferences/com.bar.app.plist');
  const items = group(await r.scan(), 'uninstall'), by = (n) => items.filter((i) => i.name === n);
  assert.equal(by('Foo')[0].blocked, 'Quit Foo first.'); assert.equal(by('com.foo.app.plist')[0].blocked, 'Quit Foo first.');
  assert.equal(by('Bar')[0].blocked, undefined); assert.ok(by('com.bar.app.plist').every((i) => /Another copy/.test(i.blocked)));
  const q = rig(t, { ps: null }); q.app('Foo', 'com.foo.app');
  assert.ok(group(await q.scan(), 'uninstall')[0].blocked);
});

test('apps: leftovers are offered only when nothing suggests the app is still here', async (t) => {
  const asked = [];
  const r = rig(t, { mdfind: (q) => { asked.push(q); return /org\.unsure/.test(q) ? null : /org\.elsewhere/.test(q) ? '/Volumes/X/E.app\n' : ''; } });
  r.app('Foo', 'com.foo.app'); r.put('Applications/Foo.app/Contents/Library/LoginItems/H.app/Contents/Info.plist', JSON.stringify({ CFBundleIdentifier: 'io.helper.agent' }));
  const clean = ['Containers/org.gone.app/x', 'Preferences/org.gone.app.plist', 'Saved Application State/org.gone.app.savedState/x', 'HTTPStorages/org.gone.app/x', 'HTTPStorages/org.gone.app.binarycookies', 'WebKit/org.gone.app/x', 'Application Scripts/org.gone.app/x'];
  for (const f of clean) r.put(`Library/${f}`);
  r.put('Library/LaunchAgents/org.gone.app.plist', JSON.stringify({ ProgramArguments: ['/Applications/Gone of mg test.app/x'] }));
  r.put('Library/LaunchAgents/org.script.mine.plist', JSON.stringify({ ProgramArguments: ['/bin/sh', '-c', 'x'] })); r.put('Library/LaunchAgents/org.odd.mine.plist', 'not a plist');
  for (const n of ['com.foo.other', 'com.foo', 'io.helper.agent', 'io.helper.other', 'org.unsure.app', 'org.elsewhere.app', 'com.apple.x.y', 'group.com.apple.notes', 'ABCDE12345.com.foo.gone',
    'is.workflow.my.app', 'org.novrin.thing.x', 'two.parts', '5F1C0E2A-1111-2222-3333-444455556666']) r.put(`Library/Containers/${n}/x`);
  r.put('Library/Containers/org.fresh.app/Data/deep/file', 'x', new Date(NOW - 5 * 864e5)); fs.utimesSync(path.join(r.home, 'Library/Containers/org.fresh.app'), OLD, OLD);
  r.put('Library/Application Support/org.gone.app/x'); r.put('Library/Preferences/org.gone.app.lockfile');
  const out = await r.scan();
  assert.deepEqual(left(out), [...clean.map((f) => f.replace(/\/x$/, '')), 'LaunchAgents/org.gone.app.plist', 'Containers/org.fresh.app'].sort());
  assert.match(group(out, 'leftovers').find((i) => i.name === 'org.fresh.app').detail, /last 30 days/); assert.ok(group(out, 'leftovers').every((i) => !i.selected));
  assert.ok(asked.some((q) => q.includes("kMDItemCFBundleIdentifier == 'org.gone.app'")));
  assert.ok(out.limits.some((l) => /Spotlight/.test(l)));
});

test('apps: no leftovers at all when Spotlight is off or an installed app could not be read; an unreadable folder is named', async (t) => {
  const off = rig(t, { extra: (cmd) => (cmd === '/usr/bin/mdfind' ? '' : undefined) }); off.put('Library/Containers/org.gone.app/x');
  let out = await off.scan(); assert.deepEqual(left(out), []); assert.match(out.limits.join(), /Spotlight/);
  const bad = rig(t); bad.put('Library/Containers/org.gone.app/x'); bad.put('Applications/Odd.app/Contents/Info.plist', 'broken');
  out = await bad.scan(); assert.deepEqual(left(out), []); assert.match(out.limits.join(), /Odd/);
  const bare = rig(t); bare.put('Library/Containers/org.gone.app/x'); bare.put('Applications/Locked.app/Contents/a');
  out = await bare.scan(); assert.deepEqual(left(out), [], 'an app without a readable Info.plist'); assert.match(out.limits.join(), /Locked/);
  const shut = rig(t); shut.put('Library/Containers/a/x'); const dir = path.join(shut.home, 'Library/Containers');
  fs.chmodSync(dir, 0); t.after(() => fs.existsSync(dir) && fs.chmodSync(dir, 0o700));
  out = await shut.scan(); fs.chmodSync(dir, 0o700);
  assert.ok(out.limits.some((l) => /Containers/.test(l) && /Full Disk Access/.test(l)));
});

test('apps: a plist that JSON cannot hold is still read, key by key', async (t) => {
  const r = rig(t, { extra: (cmd, a) => (cmd !== '/usr/bin/plutil' ? undefined : a[0] === '-convert' ? null : { CFBundleIdentifier: 'com.dated.app\n', CFBundleShortVersionString: '3.2\n' }[a[1]] || null) });
  r.app('Dated', 'x'); const [a] = (await r.scan()).data.apps;
  assert.equal(a.id, 'com.dated.app'); assert.equal(a.version, '3.2');
});

test('updates: versions compare number by number', () => {
  for (const [a, b, want] of [['1.10', '1.9', 1], ['2.0', '2.0.0', 0], ['1.2.3 (456)', '1.2.3', 0], ['1.2.3 (457)', '1.2.3 (456)', 1], ['1.2.4', '1.2.3 (456)', 1], ['2.0b1', '2.0', -1], ['2.0-beta.10', '2.0-beta.9', 1],
    ['2.0-rc.1', '2.0-beta.9', 1], ['v1.3', '1.2', 1], ['99999999999999999999', '99999999999999999998', 1], ['latest', '1.0', 0], ['', '1', 0], [null, undefined, 0], ['01.2', '1.2', 0]]) {
    assert.equal(compare(a, b), want, `${a} vs ${b}`); assert.equal(compare(b, a), -want + 0, `${b} vs ${a}`);
  }
});

const cast = (...items) => `<?xml version="1.0"?><rss xmlns:sparkle="s"><channel><title>T &amp; U</title>${items.map((i) => `<item>${i}</item>`).join('')}</channel></rss>`;
const v = (build, short, more = '') => `<sparkle:version>${build}</sparkle:version><sparkle:shortVersionString>${short}</sparkle:shortVersionString>${more}<enclosure url="https://x.example/a.zip"/>`;

test('updates: the newest suitable release is picked, and a broken appcast gives nothing', () => {
  const xml = cast(v(101, '1.1'), v(110, '1.10', '<description><![CDATA[<item><sparkle:version>999</sparkle:version>]]></description><!-- <x> -->'), '<title>old style</title><enclosure url="u" sparkle:version="105" sparkle:shortVersionString="1.5"/>',
    v(200, '2.0', '<sparkle:minimumSystemVersion>16.0</sparkle:minimumSystemVersion>'), v(300, '3.0', '<sparkle:channel>beta</sparkle:channel>'), '<enclosure sparkle:version="400" sparkle:os="windows"/>', v('<b>500</b>', 'x'));
  assert.deepEqual(newest(xml, '15.2'), { build: '110', short: '1.10' });
  assert.equal(newest(xml, '16.0').build, '200');
  assert.deepEqual(newest(cast(), '15.2'), { none: true });
  for (const bad of ['', 'hello', '<html><body></html>', xml.slice(0, -20), xml.replace('</item>', ''), `<!DOCTYPE rss [<!ENTITY a "9">]>${cast(v('&a;', '9'))}`, '<!--'.repeat(5e5), '<a '.repeat(5e5), '<'.repeat(2e6), `<rss>${' '.repeat(2e6)}`]) assert.equal(newest(bad, '15.2'), null);
});

test('updates: only https to named public hosts, with limits on redirects, size and time', async () => {
  for (const u of ['http://a.example/f', 'https://localhost/f', 'https://x.localhost/f', 'https://127.0.0.1/', 'https://2130706433/', 'https://0x7f.1/', 'https://10.0.0.8/', 'https://192.168.1.1/', 'https://[::1]/', 'https://nas.local/', 'https://router/', 'https://u:p@a.example/', 'file:///etc/passwd', '', null]) assert.equal(safeUrl(u), null, String(u));
  assert.ok(safeUrl('https://a.example/f'));
  const seen = [];
  const hop = (map) => async (url, opts) => { seen.push([url, opts]); const x = map[url]; return typeof x === 'string' && /^\w+:/.test(x) ? new Response(null, { status: 302, headers: { location: x } }) : new Response(x); };
  assert.equal(await fetchText('https://a.example/1', hop({ 'https://a.example/1': 'https://b.example/2', 'https://b.example/2': 'done' })), 'done');
  assert.deepEqual(Object.keys(seen[0][1].headers), ['User-Agent']); assert.equal(seen[0][1].redirect, 'manual');
  seen.length = 0;
  assert.equal(await fetchText('http://a.example/1', hop({})), null); assert.equal(seen.length, 0);
  for (const to of ['http://b.example/2', 'https://127.0.0.1/2']) { seen.length = 0; assert.equal(await fetchText('https://a.example/1', hop({ 'https://a.example/1': to, [to]: 'leak' })), null); assert.equal(seen.length, 1); }
  seen.length = 0; assert.equal(await fetchText('https://a.example/1', hop({ 'https://a.example/1': 'https://a.example/1' })), null); assert.equal(seen.length, 6);
  const sized = (n) => async () => new Response(new ReadableStream({ start(c) { c.enqueue(new Uint8Array(n).fill(65)); c.close(); } }));
  assert.equal((await fetchText('https://a.example/1', sized(2 << 20))).length, 2 << 20);
  assert.equal(await fetchText('https://a.example/1', sized((2 << 20) + 1)), null, 'over the cap, with no content-length');
  assert.equal(await fetchText('https://a.example/1', () => new Promise(() => {}), 20), null);
  assert.equal(await fetchText('https://a.example/1', async () => { throw new Error('down'); }), null);
});

test('updates: feeds, the App Store and Homebrew each report, and what could not be checked is counted', async (t) => {
  const r = rig(t, { extra: (cmd) => (/brew$/.test(cmd) ? JSON.stringify({ casks: [{ name: 'cask-app', installed_versions: '1.0', current_version: '1.4,77' }, { name: 'feed', installed_versions: '0.1', current_version: '9' }, { name: 'x; rm', installed_versions: '1', current_version: '2' }] }) : undefined) });
  r.app('Feed', 'com.feed.app', { SUFeedURL: 'https://feed.example/a.xml' }); r.app('Plain', 'com.plain.app', { SUFeedURL: 'http://plain.example/a.xml' }); r.app('Bad', 'com.bad.app', { SUFeedURL: 'https://bad.example/a.xml' });
  r.app('Shop', 'com.shop.app'); r.put('Applications/Shop.app/Contents/_MASReceipt/receipt'); r.app('Cask App', 'com.cask.app'); r.app('None', 'com.none.app'); const brew = r.put('bin/brew');
  const asked = [], deps = { home: r.home, run: r.run, folders: r.folders, brews: [brew], fetch: async (url) => { asked.push(url);
    return new Response(/feed\.ex/.test(url) ? cast(v(120, '1.2')) : /itunes/.test(url) ? JSON.stringify({ results: [{ bundleId: 'com.shop.app', kind: 'mac-software', version: '1.0.1', minimumOsVersion: '12.0' }] }) : '<rss>'); } };
  const out = await acts.checkUpdates(null, deps);
  assert.equal(out.ok, true);
  assert.deepEqual(out.updates.map((u) => [u.name, u.from, u.to, u.how]), [['Cask App', '1.0', '1.4', 'brew'], ['Feed', '1.0', '1.2', 'app'], ['Shop', '1.0', '1.0.1', 'store']]);
  assert.equal(out.updates[0].command, 'brew upgrade --cask cask-app'); assert.equal(out.unchecked, 3);
  assert.ok(asked.every((u) => u.startsWith('https://') && !u.includes('plain')));
  assert.equal((await acts.checkUpdates(null, { ...deps, brews: [], fetch: async () => { throw new Error('offline'); } })).ok, false);
});

test('updates: only an installed app is opened, by its id', async (t) => {
  const r = rig(t); r.app('Foo', 'com.foo.app'); r.app('Own', 'org.novrin.memoryguard.mac'); const deps = { home: r.home, run: r.run, folders: r.folders };
  for (const id of ['com.other.app', '-a', 'org.novrin.memoryguard.mac', null, { id: 'com.foo.app' }]) assert.equal((await acts.openApp(id, deps)).ok, false);
  assert.equal(r.calls.filter((c) => c[0] === '/usr/bin/open').length, 0);
  assert.equal((await acts.openApp('com.foo.app', deps)).ok, true); assert.equal((await acts.openStore(null, deps)).ok, true);
  assert.deepEqual(r.calls.filter((c) => c[0] === '/usr/bin/open'), [['/usr/bin/open', '-b', 'com.foo.app'], ['/usr/bin/open', 'macappstore://showUpdatesPage']]);
  assert.deepEqual(Object.keys(acts).filter((k) => typeof acts[k] === 'function'), ['checkUpdates', 'openApp', 'openStore']);
});

/** The window file with a stub Care and just enough of a DOM. */
function windowRig(result, answers = {}) {
  let def; const removed = [], toasts = []; let ticked = new Set();
  const el = (tag, cls = '', text = '') => ({ tag, cls: cls || '', text: text == null ? '' : text, children: [], style: { setProperty() {} }, attrs: {}, value: '',
    append(...x) { this.children.push(...x); }, replaceChildren(...x) { this.children = x; }, setAttribute(k, x) { this.attrs[k] = x; }, focus() {} });
  vm.runInNewContext(fs.readFileSync(path.join(__dirname, '../src/ui/care/apps.js'), 'utf8'), { Care: { define: (d) => { def = d; } }, navigator: {}, console });
  const w = { def, removed, toasts, host: null };
  const api = { el, R, emblem: () => el('div'), button: (cls, text, fn) => Object.assign(el('button', cls, text), { onclick: fn }), result: () => result, ticked: () => ticked, setTicked: (s) => { ticked = s; },
    remove: async (ids) => { removed.push([...ids]); return { ok: true }; }, act: async (n) => answers[n], review: (g) => { w.reviewed = g; }, rescan() {}, toast: (x) => toasts.push(x), refresh: () => w.draw() };
  w.draw = () => { w.host = el('div'); def.render(w.host, result, api); };
  const flat = (n) => [n, ...n.children.flatMap(flat)];
  w.all = () => flat(w.host); w.press = (text) => w.all().find((n) => n.tag === 'button' && n.text === text).onclick(); w.text = () => w.all().map((n) => n.text).join('\n');
  w.tick = (name, on = true) => { const row = w.all().find((n) => /^file/.test(n.cls) && flat(n).some((x) => x.tag === 'b' && x.text === name)); const c = row.children[0]; c.checked = on; c.onchange(); };
  w.api = api; w.draw(); return w;
}
const item = (id, name, kind, app, more = {}) => ({ id, name, kind, path: `/Applications/${name}`, bytes: 1e6, mode: 'trash', blocked: null, meta: { app }, ...more });

test('window: works on empty results, and never offers ids to Smart Care', () => {
  for (const r of [{ time: 1, groups: [], limits: [], data: null }, { time: 1, groups: [{ id: 'uninstall', items: [] }, { id: 'leftovers', items: [] }], limits: ['x'], data: { apps: [] } }]) {
    const w = windowRig(r); assert.match(w.text(), /No apps to list/); assert.ok(w.def.summary(r).headline); assert.deepEqual([...w.def.smart(r).ids], []);
  }
});

test('window: uninstalling an app sends that app and its data, nothing else', async () => {
  const result = { time: 5, limits: [], data: { apps: [{ id: 'com.a.x', path: '/Applications/Alpha', version: '1.2', lastUsed: null }] }, groups: [
    { id: 'uninstall', items: [item('i1', 'Alpha', 'App', 'com.a.x'), item('i2', 'a.plist', 'App data', 'com.a.x'), item('i3', 'a.cache', 'App data', 'com.a.x'), item('i4', 'Beta', 'App', 'com.b.x'), item('i5', 'b.plist', 'App data', 'com.b.x'),
      item('i6', 'Busy', 'App', 'com.c.x', { blocked: 'Quit Busy first.' }), item('i7', 'c.plist', 'App data', 'com.c.x', { blocked: 'Quit Busy first.' })] },
    { id: 'leftovers', items: [item('i8', 'org.gone.app', 'Settings', undefined, { meta: undefined })] }] };
  const w = windowRig(result); assert.equal(w.def.smart(result).value, '3 apps'); assert.equal(w.def.smart(result).sub, '1 leftover to review');
  w.press('Review'); assert.deepEqual([...w.reviewed], ['leftovers']);
  w.api.setTicked(new Set(['i8'])); w.press('Choose apps'); assert.match(w.text(), /Quit Busy first/);
  w.tick('Alpha'); await w.press('Uninstall'); assert.deepEqual(w.removed.pop().sort(), ['i1', 'i2', 'i3'], 'a tick in another list stays out');
  w.tick('a.cache', false); await w.press('Uninstall'); assert.deepEqual(w.removed.pop().sort(), ['i1', 'i2']);
  w.tick('Busy'); w.tick('Alpha', false); assert.deepEqual([...w.api.ticked()], ['i8']);
});

test('window: updates say what was found, what was not checked, and that nothing is installed', async () => {
  const result = { time: 9, groups: [], limits: [], data: null };
  const w = windowRig(result, { checkUpdates: { ok: true, checked: 2, unchecked: 4, updates: [{ name: 'Foo', id: 'com.foo', from: '1.0', to: '1.2', how: 'app' }, { name: 'Shop', id: 's', from: '1', to: '2', how: 'store' }, { name: 'c', id: null, from: '1', to: '2', how: 'brew', command: 'brew upgrade --cask c' }] }, openApp: { ok: true } });
  await w.press('Check for updates');
  for (const want of [/1\.0 → 1\.2/, /Open app/, /App Store/, /Copy command/, /4 apps could not be checked/, /never downloads or installs/]) assert.match(w.text(), want);
  await w.press('Open app'); assert.match(w.toasts.pop(), /inside Foo/);
  const bad = windowRig(result, { checkUpdates: { ok: false, error: 'Offline.' } });
  await bad.press('Check for updates'); assert.deepEqual(bad.toasts, ['Offline.']); assert.match(bad.text(), /Check for updates/);
});

test('apps: the bundle and its data carry the name the removal checks for once more', () => {
  const src = require('fs').readFileSync(require.resolve('../src/care/scan/apps'), 'utf8');
  assert.match(src, /meta: \{ app: app\.id \}, quit: path\.basename\(app\.path\)/);
});

test('apps: a browser\'s profile is shown as staying, and its other data can still go', async (t) => {
  const r = rig(t); r.app('Foo Web', 'com.foo.web');
  r.put('Library/Application Support/Foo Web/Default/Bookmarks'); r.put('Library/Preferences/com.foo.web.plist');
  const items = group(await r.scan(), 'uninstall').filter((i) => i.kind === 'App data');
  assert.match(items.find((i) => i.path.includes('Application Support')).blocked, /passwords/);
  assert.equal(items.find((i) => i.path.includes('Preferences')).blocked, undefined);
});

test('apps: a helper\'s container with the team id in front belongs to its app; a stranger\'s does not', async (t) => {
  const r = rig(t); r.app('Foo', 'com.foo.app');
  for (const p of ['Containers/ABCDE12345.com.foo.app.Helper', 'Application Scripts/ABCDE12345.com.foo.app', 'Containers/ABCDE12345.com.foo.apple', 'Containers/ABCDE12345.org.com.foo.app']) r.put(`Library/${p}/x`);
  assert.deepEqual(dataOf(await r.scan(), 'com.foo.app'), ['Application Scripts/ABCDE12345.com.foo.app', 'Containers/ABCDE12345.com.foo.app.Helper']);
});

test('apps: a shared folder is a leftover only when no installed app says it uses it', async (t) => {
  const make = (answer) => { const r = rig(t, { extra: (cmd) => (cmd === '/usr/bin/codesign' ? answer : undefined) }); r.app('Foo', 'com.foo.app');
    r.put('Library/Application Scripts/group.org.family.shared/x'); r.put('Library/Preferences/org.recent.tool.plist', 'x', new Date(NOW - 5 * 864e5));
    for (const n of ['ABCDE12345.org.gone.app', 'group.org.family.shared', 'ABCDE12345.com.foo.x', '243LU875E5.groups.com.apple.podcasts']) r.put(`Library/Group Containers/${n}/x`); return r; };
  assert.deepEqual(left(await make('<array><string>group.org.family.shared</string></array>').scan()), ['Group Containers/ABCDE12345.org.gone.app']);
  const out = await make(null).scan(); assert.deepEqual(left(out), []); assert.match(out.limits.join(), /Shared folders/);
});

test('apps: a deleted app\'s folder that cannot be looked into is named, never offered', async (t) => {
  const r = rig(t); r.app('Foo', 'com.foo.app'); r.put('Library/Containers/org.gone.app/Data/x');
  const shut = path.join(r.home, 'Library/Containers/org.gone.app/Data'); fs.chmodSync(shut, 0);
  const out = await r.scan().finally(() => fs.chmodSync(shut, 0o700)); assert.deepEqual(left(out), []); assert.match(out.limits.join(), /Containers could not be read. Allow Full Disk Access/);
});
