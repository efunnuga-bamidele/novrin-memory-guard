'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const { execFileSync } = require('child_process');
const fs = require('fs');
const os = require('os');
const path = require('path');
const apps = require('../src/apps');

const plistApp = (dir, name, id, binary) => {
  const bundle = path.join(dir, `${name}.app`);
  fs.mkdirSync(path.join(bundle, 'Contents'), { recursive: true });
  const plist = path.join(bundle, 'Contents', 'Info.plist');
  fs.writeFileSync(plist, `<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n`
    + `<plist version="1.0"><dict><key>CFBundleName</key><string>${name}</string><key>CFBundleIdentifier</key><string>${id}</string></dict></plist>\n`);
  if (binary) execFileSync('/usr/bin/plutil', ['-convert', 'binary1', plist]);
  return bundle;
};

test('bundle ids come from XML and binary Info.plists; missing or odd ids give null', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'mg-apps-'));
  try {
    const idOf = apps.bundleIds();
    assert.equal(idOf(plistApp(dir, 'Xml', 'com.example.xml', false)), 'com.example.xml');
    const bin = plistApp(dir, 'Bin', 'com.example.binary', true);
    assert.notEqual(fs.readFileSync(path.join(bin, 'Contents', 'Info.plist')).subarray(0, 6).toString(), '<?xml ');
    assert.equal(idOf(bin), 'com.example.binary');
    assert.equal(idOf(plistApp(dir, 'Odd', 'bad id"; do shell script "x', true)), null);
    assert.equal(idOf(path.join(dir, 'Missing.app')), null);
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
});

const { spawn } = require('child_process');
const UID = process.getuid();
// Made-up pids for decoys: the test's kill() records them but never signals anything but its own child.
const decoys = (comm) => [
  `999991 1 ${UID + 1} 4096 ${comm}`, // same program, another user
  `999992 1 ${UID} 8192 /Applications/Decoy.app/Contents/MacOS/Decoy`,
  `999993 999992 ${UID} 4096 ${comm}`, // same program, started by an app: counts with that app
  `999994 1 ${UID} 8192 /Applications/Utilities/Terminal.app/Contents/MacOS/Terminal`,
  `999995 999994 ${UID} 4096 ${comm}`, // same program, started in a terminal
  `999996 1 ${UID} 4096 /usr/libexec/decoyd`,
].join('\n');

function harness(psText, { confirmed = true, ids = {} } = {}) {
  const calls = { signalled: [], confirmed: [], ran: [], logged: [] };
  const deps = {
    ps: async () => psText, uid: UID, idOf: (b) => ids[b] || null,
    confirm: async (g) => { calls.confirmed.push(g.id); return confirmed; },
    run: async (cmd, args) => { calls.ran.push([cmd, ...args]); return ''; },
    kill: (pid, sig) => { calls.signalled.push([pid, sig]); if (pid === deps.own) process.kill(pid, sig); },
    log: (what) => calls.logged.push(what),
  };
  return { deps, calls };
}

const T0 = 'Mon Dec 21 10:00:00 2026';
const FAKE = '/Applications/Fake.app/Contents/MacOS/Fake'; // an app with no bundle id: the SIGTERM path

test('quit: SIGTERM reaches only the chosen app\'s own pid, after the confirm', async () => {
  const child = spawn(process.execPath, ['-e', 'setInterval(() => {}, 1000)'], { stdio: 'ignore' });
  const exited = new Promise((res) => child.on('exit', (code, signal) => res(signal)));
  try {
    const line = `${child.pid} 1 ${UID} 4096 ${T0} ${FAKE}`;
    const other = [`999991 1 ${UID + 1} 4096 ${T0} ${FAKE}`, // same program, another user
      `999992 1 ${UID} 8192 ${T0} /Applications/Decoy.app/Contents/MacOS/Decoy`,
      `999993 999992 ${UID} 4096 ${T0} /opt/example/bin/tool`].join('\n'); // a plain program started by another app: counts with that app
    const { deps, calls } = harness(`${line}\n${other}\n`);
    deps.own = child.pid;
    assert.deepEqual(await apps.quit('Fake', deps), { ok: true });
    assert.deepEqual(calls.confirmed, ['Fake']);
    assert.deepEqual(calls.signalled, [[child.pid, 'SIGTERM']]);
    assert.deepEqual(calls.ran, []);
    assert.deepEqual(calls.logged, ['Asked Fake to quit.']);
    assert.equal(await exited, 'SIGTERM');
  } finally { if (child.exitCode == null && child.signalCode == null) child.kill('SIGKILL'); }
});

test('quit: after the confirm, a pid that now has another program or start time is not signalled', async () => {
  const row = (pid, ppid, start, comm) => `${pid} ${ppid} ${UID} 4096 ${start} ${comm}`;
  const first = [row(999981, 1, T0, FAKE), row(999982, 999981, T0, `${FAKE} Helper`), row(999983, 999981, T0, `${FAKE} Gpu`)].join('\n');
  for (const [name, second] of [
    ['other program', [row(999981, 1, T0, FAKE), row(999982, 999981, T0, '/usr/bin/other'), row(999983, 999981, T0, `${FAKE} Gpu`)]],
    ['other start time', [row(999981, 1, T0, FAKE), row(999982, 999981, 'Mon Dec 21 11:30:00 2026', `${FAKE} Helper`), row(999983, 999981, T0, `${FAKE} Gpu`)]],
    ['other parent', [row(999981, 1, T0, FAKE), row(999982, 1, T0, `${FAKE} Helper`), row(999983, 999981, T0, `${FAKE} Gpu`)]],
    ['gone', [row(999981, 1, T0, FAKE), row(999983, 999981, T0, `${FAKE} Gpu`)]],
  ]) {
    const reads = [first, second.join('\n')];
    const { deps, calls } = harness(first);
    deps.ps = async () => reads.shift() ?? second.join('\n');
    assert.deepEqual(await apps.quit('Fake', deps), { ok: true }, name);
    assert.deepEqual(calls.signalled, [[999981, 'SIGTERM'], [999983, 'SIGTERM']], name);
  }
  const { deps, calls } = harness(first);
  const reads = [first, ''];
  deps.ps = async () => reads.shift();
  assert.deepEqual(await apps.quit('Fake', deps), { ok: false, error: 'Fake is no longer running.' });
  assert.deepEqual(calls.signalled, []);
});

test('quit: a pid that exited meanwhile (ESRCH) is skipped; any other signal error is a failure', async () => {
  const text = `999981 1 ${UID} 4096 ${T0} ${FAKE}\n999982 999981 ${UID} 4096 ${T0} ${FAKE} Helper\n`;
  const fails = (code) => (pid) => { if (pid === 999981) { const e = new Error(code); e.code = code; throw e; } };
  let { deps, calls } = harness(text);
  const sent = [];
  deps.kill = (pid, sig) => { sent.push(pid); fails('ESRCH')(pid); };
  assert.deepEqual(await apps.quit('Fake', deps), { ok: true });
  assert.deepEqual(sent, [999981, 999982]);
  assert.deepEqual(calls.logged, ['Asked Fake to quit.']);
  ({ deps, calls } = harness(text));
  deps.kill = (pid) => fails('EPERM')(pid);
  assert.deepEqual(await apps.quit('Fake', deps), { ok: false, error: 'Fake did not quit.' });
  assert.deepEqual(calls.logged, []);
});

test('quit: nothing is signalled when cancelled, for terminals, system processes or a gone app', async () => {
  const ps = `${decoys('/opt/example/bin/tool')}\n999997 1 ${UID} 4096 /opt/example/bin/mine`;
  for (const [id, confirmed, error] of [
    ['process:/opt/example/bin/tool', true, 'No app with that name is running.'], // only other users' and others' children
    ['Decoy', false, null],
    ['Terminal', true, 'Terminal cannot be quit from Memory Guard: quitting a terminal ends everything running in it.'],
    ['process:/usr/libexec/decoyd', true, 'decoyd cannot be quit from Memory Guard.'],
    ['process:/opt/example/bin/mine', true, 'mine cannot be quit from Memory Guard.'], // not run from an app: listed, not closable
  ]) {
    const { deps, calls } = harness(ps, { confirmed });
    assert.deepEqual(await apps.quit(id, deps), { ok: false, error }, id);
    assert.deepEqual(calls.signalled, [], id);
    assert.deepEqual(calls.ran, [], id);
    assert.deepEqual(calls.logged, [], id);
  }
});

test('quit: an app with a bundle id is asked by Apple Event, not signalled', async () => {
  const { deps, calls } = harness(decoys('/opt/example/bin/tool'), { ids: { '/Applications/Decoy.app': 'com.example.decoy' } });
  assert.deepEqual(await apps.quit('com.example.decoy', deps), { ok: true });
  assert.deepEqual(calls.ran, [['/usr/bin/osascript', '-e', 'tell application id "com.example.decoy" to quit']]);
  assert.deepEqual(calls.signalled, []);
});
