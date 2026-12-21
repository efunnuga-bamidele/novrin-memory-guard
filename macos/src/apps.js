'use strict';
// Novrin Memory Guard for Mac: reading an app's bundle id and quitting an app the person picked.
// No Electron here, and every outside effect (ps, osascript, signals, the confirm) is passed in,
// so node --test can pin what reaches which process.

const { execFileSync } = require('child_process');
const path = require('path');
const core = require('./core');

const plutil = (plist) => execFileSync('/usr/bin/plutil', ['-extract', 'CFBundleIdentifier', 'raw', plist],
  { encoding: 'utf8', timeout: 5000, stdio: ['ignore', 'pipe', 'ignore'] });

/** A cached bundle path -> CFBundleIdentifier lookup. plutil reads both XML and binary Info.plists;
 * a missing, unreadable or odd-looking id gives null. */
function bundleIds(read = plutil) {
  const ids = new Map();
  return (bundle) => {
    if (!ids.has(bundle)) {
      let id = null;
      try { id = String(read(path.join(bundle, 'Contents', 'Info.plist'))).trim(); } catch { /* no plist or no key */ }
      ids.set(bundle, id && core.ID_RE.test(id) ? id : null);
    }
    return ids.get(bundle);
  };
}

/** Asks the app with group id `id` to quit, after the person confirms: an Apple Event by bundle id, else
 * SIGTERM to the group's own pids. The confirm can wait a long time, so the processes are read again
 * after it, and only pids still running with the same parent, program and start time as the person
 * saw are signalled (a pid may have been reused). Terminals, system processes and anything not run from
 * an app are refused.
 * deps: ps() -> `ps -axo pid=,ppid=,uid=,rss=,lstart=,comm=` text, uid, idOf(bundle), confirm(group) -> bool,
 * run(cmd, args) -> output or null, kill(pid, signal), log(what, group), selfPid. */
async function quit(id, { ps, uid, idOf = () => null, confirm, run, kill = process.kill.bind(process), log = () => {}, selfPid = process.pid }) {
  const before = core.parsePs(await ps());
  const g = core.groups(before, uid, idOf, selfPid).find((x) => x.id === id);
  if (!g) return { ok: false, error: 'No app with that name is running.' };
  if (g.reason === 'terminal') return { ok: false, error: `${g.name} cannot be quit from Memory Guard: quitting a terminal ends everything running in it.` };
  if (!g.closable) return { ok: false, error: `${g.name} cannot be quit from Memory Guard.` };
  if (!(await confirm(g))) return { ok: false, error: null };
  const bid = g.bundle && idOf(g.bundle);
  if (bid) {
    if ((await run('/usr/bin/osascript', ['-e', `tell application id "${bid}" to quit`])) === null) return { ok: false, error: `${g.name} did not quit.` };
  } else {
    const was = new Map(before.filter((p) => g.pids.includes(p.pid)).map((p) => [p.pid, p]));
    const now = new Map(core.parsePs(await ps()).map((p) => [p.pid, p]));
    const same = [...was.values()].filter((p) => {
      const q = now.get(p.pid);
      return q && q.ppid === p.ppid && q.comm === p.comm && q.start === p.start;
    });
    if (!same.length) return { ok: false, error: `${g.name} is no longer running.` };
    let failed = 0;
    for (const p of same) {
      try { kill(p.pid, 'SIGTERM'); } catch (e) { if (!e || e.code !== 'ESRCH') failed++; } // ESRCH: it just exited
    }
    if (failed) return { ok: false, error: `${g.name} did not quit.` };
  }
  log(`Asked ${g.name} to quit.`, g);
  return { ok: true };
}

module.exports = { bundleIds, quit };
