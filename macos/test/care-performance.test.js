'use strict';
// Performance: listing background items, switching them, and the fixed upkeep tasks. launchctl, the admin
// prompt and the confirm are all stand-ins here.
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');
const vm = require('vm');
const perf = require('../src/care/scan/performance');
const act = require('../src/care/act/performance');

const user = `gui/${process.getuid()}`;
/** A home with launchd files (kept as JSON) and a launchctl that remembers. `stuck`: commands that fail. */
function rig(t, plists, { stuck = [], answer = true, password = { ok: true }, mute = false } = {}) {
  const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'mg-perf-'))), home = path.join(root, 'home');
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const dirs = { own: path.join(home, 'Library/LaunchAgents'), agents: path.join(root, 'agents'), daemons: path.join(root, 'daemons') };
  for (const d of Object.values(dirs)) fs.mkdirSync(d, { recursive: true });
  for (const [where, name, d] of plists) fs.writeFileSync(path.join(dirs[where], name), typeof d === 'string' ? d : JSON.stringify(d));
  const disabled = new Set(['com.acme.off']), loaded = new Set(['com.acme.sync', 'com.acme.daemon']), ran = [], admins = [], asked = [], opened = [];
  const run = async (cmd, args) => {
    if (cmd === '/usr/bin/plutil') return fs.readFileSync(args.at(-1), 'utf8');
    const [verb, a, b] = args;
    if (verb === 'print-disabled') return mute ? null : `\tdisabled services = {\n${[...disabled].map((l) => `\t\t"${l}" => disabled\n`).join('')}\t\t"com.acme.sync2" => enabled\n\t}\n`;
    if (verb === 'list') return `PID\tStatus\tLabel\n${[...loaded].map((l) => `-\t0\t${l}`).join('\n')}\n`;
    ran.push([cmd, ...args]);
    if (stuck.includes(verb)) return null;
    const label = String(a).split('/')[2];
    if (verb === 'disable') disabled.add(label);
    if (verb === 'enable') disabled.delete(label);
    if (verb === 'bootout') loaded.delete(label);
    if (verb === 'bootstrap') loaded.add(JSON.parse(fs.readFileSync(b, 'utf8')).Label);
    return '';
  };
  const deps = { home, run, admin: async (...a) => { admins.push(a); return password; }, confirm: async (q) => { asked.push(q); return answer; }, shell: { openExternal: async (u) => { opened.push(u); } } };
  return { home, dirs, deps, ran, admins, asked, opened, scan: () => perf.scan({ home, run, opts: {}, progress: () => {}, systemDirs: [dirs.agents, dirs.daemons] }) };
}
const agent = (Label, program, more) => ({ Label, ProgramArguments: [program || process.execPath], ...more });
const LIST = [['own', 'a.plist', agent('com.acme.sync')], ['own', 'b.plist', agent('com.acme.off', '/Applications/Not Here At All.app/Contents/MacOS/x')],
  ['own', 'c.plist', agent('com.apple.thing')], ['own', 'd.plist', agent('org.novrin.shield')], ['own', 'e.plist', 'broken'], ['own', 'n.txt', 'x'],
  ['agents', 'f.plist', agent('com.other.helper')], ['daemons', 'g.plist', agent('com.acme.daemon')]];

test('scan: lists the person\'s and the system\'s items with their state, and nothing is removable', async (t) => {
  const { groups: [g], limits, data } = await rig(t, LIST).scan();
  const by = Object.fromEntries(g.items.map((i) => [i.meta.label, i]));
  assert.deepEqual(Object.keys(by).sort(), ['com.acme.daemon', 'com.acme.off', 'com.acme.sync', 'com.other.helper', 'org.novrin.shield']);
  for (const i of g.items) { assert.equal(i.path, null); assert.equal(i.blocked, ''); }
  assert.deepEqual(by['com.acme.sync'].meta, { label: 'com.acme.sync', disabled: false, loaded: true, program: process.execPath, missing: false, system: false });
  assert.equal(by['com.acme.off'].name, 'Not Here At All'); assert.equal(by['com.acme.off'].meta.missing, true); assert.equal(by['com.acme.off'].meta.disabled, true);
  assert.equal(by['com.other.helper'].meta.system, true); assert.equal(by['com.acme.daemon'].meta.loaded, null); assert.ok(by['org.novrin.shield'].meta.locked);
  assert.deepEqual(limits, ['1 of your background items could not be read.']);
  assert.ok(data.uptimeDays >= 0); assert.equal(data.tasks.length, 6);
  for (const x of data.tasks) assert.deepEqual(Object.keys(x), ['id', 'name', 'why', 'admin']);
});

test('scan: when launchctl does not answer, the state is unknown and cannot be switched', async (t) => {
  const { groups: [g], limits } = await rig(t, LIST, { mute: true }).scan();
  const i = g.items.find((x) => x.meta.label === 'com.acme.sync');
  assert.equal(i.meta.disabled, null); assert.ok(i.meta.locked); assert.match(limits[0], /did not say/);
});

test('setAgent: switches off and on with launchctl, keeps the file, and says what happened', async (t) => {
  const r = rig(t, LIST), file = path.join(r.dirs.own, 'a.plist');
  assert.deepEqual(await act.setAgent({ label: 'com.acme.sync', on: false }, r.deps), { ok: true, state: { disabled: true, loaded: false } });
  assert.deepEqual(await act.setAgent({ label: 'com.acme.sync', on: true }, r.deps), { ok: true, state: { disabled: false, loaded: true } });
  const L = '/bin/launchctl', id = `${user}/com.acme.sync`;
  assert.deepEqual(r.ran, [[L, 'disable', id], [L, 'bootout', id], [L, 'enable', id], [L, 'bootstrap', user, file]]);
  assert.ok(fs.existsSync(file));
  const s = rig(t, LIST, { stuck: ['disable'] }), out = await act.setAgent({ label: 'com.acme.sync', on: false }, s.deps);
  assert.equal(out.ok, false); assert.match(out.error, /did not turn it off/); assert.equal(s.ran.length, 1, 'not stopped when it could not be switched off');
  assert.match((await act.setAgent({ label: 'com.acme.sync', on: false }, rig(t, LIST, { stuck: ['bootout'] }).deps)).error, /still running/);
  assert.match((await act.setAgent({ label: 'com.acme.off', on: true }, rig(t, LIST, { stuck: ['bootstrap'] }).deps)).error, /has not started/);
  assert.equal((await act.setAgent({ label: 'com.acme.sync', on: false }, rig(t, LIST, { mute: true }).deps)).ok, false);
});

test('setAgent: refuses odd names, Apple\'s, Novrin\'s, and labels that are not in the folder now', async (t) => {
  const r = rig(t, [...LIST, ['own', 'odd.plist', agent('com.acme/x')], ['own', 'sp.plist', agent('com acme')]]);
  fs.symlinkSync(path.join(r.dirs.agents, 'f.plist'), path.join(r.dirs.own, 'link.plist'));
  for (const label of ['com acme', 'com.acme/x', 'com.acme"x', "com.acme'x", 'com.acme.sync\n', '', 'a'.repeat(201), 'com.apple.thing', 'COM.apple.thing', 'org.novrin.shield',
    'com.not.there', 'com.other.helper', 'com.acme.daemon', 'constructor', null, 7, ['com.acme.sync']]) {
    const out = await act.setAgent({ label, on: false }, r.deps); assert.equal(out.ok, false, String(label)); assert.ok(out.error);
  }
  for (const arg of [null, 'com.acme.sync', { label: 'com.acme.sync' }, { label: 'com.acme.sync', on: 'no' }]) assert.equal((await act.setAgent(arg, r.deps)).ok, false);
  fs.rmSync(path.join(r.dirs.own, 'a.plist')); assert.equal((await act.setAgent({ label: 'com.acme.sync', on: false }, r.deps)).ok, false);
  assert.deepEqual(r.ran, []);
});

const ADMIN = { dns: '/usr/bin/dscacheutil -flushcache; /usr/bin/killall -HUP mDNSResponder', memory: '/usr/sbin/purge',
  spotlight: '/usr/bin/mdutil -E /', snapshots: '/usr/bin/tmutil thinlocalsnapshots / 10000000000 4' };

test('runTask: only the fixed commands run, each after its own confirm', async (t) => {
  const r = rig(t, []);
  for (const { id, command } of perf.TASKS) {
    const [a, n, q] = [r.admins.length, r.ran.length, r.asked.length];
    assert.deepEqual(await act.runTask(id, r.deps), { ok: true });
    assert.equal(r.asked.length, q + 1); assert.ok(r.asked.at(-1).detail && r.asked.at(-1).button);
    assert.equal(!!command, id in ADMIN); assert.equal(r.admins.length - a, command ? 1 : 0); assert.equal(r.ran.length - n, command ? 0 : 1);
    if (command) assert.equal(r.admins.at(-1)[0], ADMIN[id]);
  }
  assert.deepEqual(r.ran.map((x) => x[0]), ['/usr/bin/qlmanage', '/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister']);
  const snap = r.asked.at(-1); assert.equal(snap.button, 'Remove snapshots'); assert.match(snap.detail, /cannot be undone/);
  assert.match(r.asked[2].detail, /Search is incomplete/); assert.match(r.asked[1].detail, /macOS manages memory by itself/);
  for (const x of perf.TASKS) assert.ok(!/\brm\b/.test(`${x.command} ${x.run}`));
});

test('runTask: unknown ids, a declined confirm and a cancelled password run nothing and claim nothing', async (t) => {
  const r = rig(t, []);
  for (const id of ['constructor', 'toString', '__proto__', '0', 'nope', undefined, null, { id: 'dns' }]) assert.equal((await act.runTask(id, r.deps)).ok, false);
  assert.equal(r.asked.length, 0);
  const no = rig(t, [], { answer: false });
  for (const { id } of perf.TASKS) assert.deepEqual(await act.runTask(id, no.deps), { ok: false, error: null });
  assert.deepEqual([no.admins, no.ran], [[], []]);
  assert.deepEqual(await act.runTask('memory', rig(t, [], { password: { ok: false, cancelled: true } }).deps), { ok: false, error: null });
  assert.ok((await act.runTask('memory', rig(t, [], { password: { ok: false, error: 'x' } }).deps)).error);
});

test('openLoginItems opens that pane of System Settings', async (t) => {
  const r = rig(t, []); assert.equal((await act.openLoginItems(null, r.deps)).ok, true);
  assert.deepEqual(r.opened, ['x-apple.systempreferences:com.apple.LoginItems-Settings.extension']);
});

test('window: loads without a page; summary and smart hold for empty and full results', async (t) => {
  const defs = [], window = { Care: { define: (d) => defs.push(d) }, careRules: require('../src/ui/care/rules') };
  vm.runInNewContext(fs.readFileSync(path.join(__dirname, '../src/ui/care/performance.js'), 'utf8'), { window });
  const [d] = defs, plain = (o) => JSON.parse(JSON.stringify(o)); assert.equal(d.id, 'performance'); assert.equal(d.noRun, true);
  const empty = { groups: [], limits: [], data: null };
  assert.match(d.summary(empty).headline, /^No background items/); assert.deepEqual(plain(d.smart(empty)), { value: 'No background items', sub: 'start with your Mac', ids: [] });
  const full = await rig(t, LIST).scan();
  assert.deepEqual(plain(d.smart(full)), { value: '4 background items', sub: 'start with your Mac', ids: [] });
  assert.match(d.summary(full).headline, /^4 background items start/);
});
