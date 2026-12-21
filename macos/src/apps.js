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
 * SIGTERM to the group's own pids. The processes are read again first, so only the person's own,
 * still-running, closable group is touched. Terminals and system apps are refused.
 * deps: ps() -> `ps -axo pid=,ppid=,uid=,rss=,comm=` text, uid, idOf(bundle), confirm(group) -> bool,
 * run(cmd, args) -> output or null, kill(pid, signal), log(what, group). */
async function quit(id, { ps, uid, idOf = () => null, confirm, run, kill = process.kill.bind(process), log = () => {} }) {
  const g = core.groups(core.parsePs(await ps()), uid, idOf).find((x) => x.id === id);
  if (!g) return { ok: false, error: 'No app with that name is running.' };
  if (g.reason === 'terminal') return { ok: false, error: `${g.name} cannot be quit from Memory Guard: quitting a terminal ends everything running in it.` };
  if (!g.closable) return { ok: false, error: `${g.name} cannot be quit from Memory Guard.` };
  if (!(await confirm(g))) return { ok: false, error: null };
  let ok;
  const bid = g.bundle && idOf(g.bundle);
  if (bid) ok = (await run('/usr/bin/osascript', ['-e', `tell application id "${bid}" to quit`])) !== null;
  else {
    ok = true;
    for (const pid of g.pids) { try { kill(pid, 'SIGTERM'); } catch { ok = false; } }
  }
  if (!ok) return { ok: false, error: `${g.name} did not quit.` };
  log(`Quit ${g.name}, freeing ${core.freed(g.bytes)}.`, g);
  return { ok: true };
}

module.exports = { bundleIds, quit };
