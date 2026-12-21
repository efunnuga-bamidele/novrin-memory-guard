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

test('quit: SIGTERM reaches only the chosen group\'s own pid, after the confirm', async () => {
  const child = spawn(process.execPath, ['-e', 'setInterval(() => {}, 1000)'], { stdio: 'ignore' });
  const exited = new Promise((res) => child.on('exit', (code, signal) => res(signal)));
  try {
    const line = execFileSync('/bin/ps', ['-o', 'pid=,ppid=,uid=,rss=,comm=', '-p', String(child.pid)], { encoding: 'utf8' }).trim();
    const comm = line.split(/\s+/).slice(4).join(' ');
    const { deps, calls } = harness(`${line}\n${decoys(comm)}\n`);
    deps.own = child.pid;
    assert.deepEqual(await apps.quit(`process:${comm}`, deps), { ok: true });
    assert.deepEqual(calls.confirmed, [`process:${comm}`]);
    assert.deepEqual(calls.signalled, [[child.pid, 'SIGTERM']]);
    assert.deepEqual(calls.ran, []);
    assert.equal(calls.logged.length, 1);
    assert.equal(await exited, 'SIGTERM');
  } finally { if (child.exitCode == null && child.signalCode == null) child.kill('SIGKILL'); }
});

test('quit: nothing is signalled when cancelled, for terminals, system processes or a gone app', async () => {
  const ps = decoys('/opt/example/bin/tool');
  for (const [id, confirmed, error] of [
    ['process:/opt/example/bin/tool', true, 'No app with that name is running.'], // only other users' and others' children
    ['Decoy', false, null],
    ['Terminal', true, 'Terminal cannot be quit from Memory Guard: quitting a terminal ends everything running in it.'],
    ['process:/usr/libexec/decoyd', true, 'decoyd cannot be quit from Memory Guard.'],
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
