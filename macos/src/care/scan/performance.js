'use strict';
// Performance: what starts in the background, and the upkeep tasks Memory Guard offers. The task table and the
// launchd readers are shared with act/performance.js, whose own exports are the only names the window can call.
const fs = require('fs');
const os = require('os');
const path = require('path');
const { children } = require('../walk');

const LSREGISTER = '/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister';
/** command: a fixed line run as administrator. run: [program, arguments] run as the person. */
const TASKS = Object.freeze([
  { id: 'dns', name: 'Clear the DNS cache', why: 'For when a website has moved and your Mac still looks in the old place.',
    detail: 'Your Mac forgets the website addresses it looked up and asks for them again. Nothing of yours is removed.',
    button: 'Clear the cache', command: '/usr/bin/dscacheutil -flushcache; /usr/bin/killall -HUP mDNSResponder', prompt: 'Memory Guard wants to clear the DNS cache.' },
  { id: 'memory', name: 'Clear inactive memory', why: 'Empties the file cache. macOS manages memory itself, so this is rarely needed.',
    detail: 'macOS manages memory by itself. This mostly clears files it keeps in spare memory, so apps may open a little slower until the cache fills again.',
    button: 'Clear memory', command: '/usr/sbin/purge', prompt: 'Memory Guard wants to clear inactive memory.' },
  { id: 'spotlight', name: 'Rebuild the Spotlight index', why: 'For when search misses files you know are there.',
    detail: 'Your Mac reads this disk again to build a new index. Search is incomplete until that is done, which can take hours.',
    button: 'Rebuild', command: '/usr/bin/mdutil -E /', prompt: 'Memory Guard wants to rebuild the Spotlight index.' },
  { id: 'quicklook', name: 'Refresh Quick Look previews', why: 'For when file previews look wrong or stay blank.',
    detail: 'Saved previews are cleared. Your Mac makes each one again when you next look at the file.',
    button: 'Refresh', run: ['/usr/bin/qlmanage', ['-r', 'cache']] },
  { id: 'openwith', name: 'Rebuild the Open With menu', why: 'For when the menu lists an app twice or leaves one out.',
    detail: 'Your Mac looks through its apps again and rebuilds the list of what can open each kind of file. This can take a few minutes.',
    button: 'Rebuild', run: [LSREGISTER, ['-r', '-domain', 'local', '-domain', 'system', '-domain', 'user']] },
  { id: 'snapshots', name: 'Remove old local snapshots', why: 'Time Machine keeps some on this disk. Removing older ones can free space.',
    detail: 'This removes older Time Machine snapshots kept on this disk, which are used to restore recent files. It cannot be undone. Backups on other disks are not touched.',
    button: 'Remove snapshots', command: '/usr/bin/tmutil thinlocalsnapshots / 10000000000 4', prompt: 'Memory Guard wants to remove older local snapshots.' },
]);

const LABEL = /^[A-Za-z0-9._-]{1,200}$/;
const APPLE = /^com\.apple\./i, NOVRIN = /^org\.novrin\./i;
const agentsDir = (home) => path.join(home, 'Library', 'LaunchAgents');

/** The launchd files in `dir`: [{ file, link, label, program, off }]; what cannot be read is told to onError(path). */
async function readAgents(dir, run, onError = () => {}) {
  const out = [];
  for (const { path: file, name, stat } of children(dir, onError)) {
    if (!name.endsWith('.plist') || stat.isDirectory()) continue;
    let d = null;
    try { d = JSON.parse(await run('/usr/bin/plutil', ['-convert', 'json', '-o', '-', file])); } catch { /* told below */ }
    if (!d || typeof d.Label !== 'string') { onError(file); continue; }
    const args = Array.isArray(d.ProgramArguments) ? d.ProgramArguments : [];
    out.push({ file, link: stat.isSymbolicLink(), label: d.Label, program: String(d.Program || args[0] || ''), off: d.Disabled === true });
  }
  return out;
}

/** What launchd says for this person now: { disabled: Map label -> bool, loaded: Set }; either is null if it did not answer. */
async function launchState(run) {
  const off = await run('/bin/launchctl', ['print-disabled', `gui/${process.getuid()}`]);
  const list = await run('/bin/launchctl', ['list']);
  return {
    disabled: off == null ? null : new Map([...off.matchAll(/^\s*"(.+)" => (enabled|disabled|true|false)\s*$/gm)].map((m) => [m[1], m[2] === 'disabled' || m[2] === 'true'])),
    loaded: list == null ? null : new Set(list.split('\n').slice(1).map((l) => l.split('\t')[2]).filter(Boolean)),
  };
}

/** Only a file that is certainly absent counts as gone: not one that cannot be seen, or sits on a disk that is not connected. */
function missing(program) {
  if (!path.isAbsolute(program)) return false;
  const gone = (p) => { try { fs.statSync(p); return false; } catch (e) { return e.code === 'ENOENT' || e.code === 'ENOTDIR'; } };
  const volume = /^\/Volumes\/[^/]+/.exec(program);
  return !(volume && gone(volume[0])) && gone(program);
}
const vendor = (program) => { const m = /(?:^|\/)([^/]+)\.app\//.exec(program); return m ? m[1] : null; };

async function scan(ctx) {
  const limits = [], items = [], unread = { own: 0, system: 0 };
  const state = await launchState(ctx.run);
  if (!state.disabled || !state.loaded) limits.push('macOS did not say which background items are on.');
  const add = async (dir, system, daemon) => {
    ctx.progress(dir);
    for (const a of await readAgents(dir, ctx.run, () => { unread[system ? 'system' : 'own']++; })) {
      if (APPLE.test(a.label)) continue;
      const app = vendor(a.program);
      const known = !daemon && state.disabled && state.loaded; // daemons belong to the system, which this list does not cover
      const locked = system ? null : a.link ? 'Linked from elsewhere' : NOVRIN.test(a.label) ? 'Part of Novrin' : !LABEL.test(a.label) ? 'Cannot be changed here' : !known ? 'Not known' : null;
      items.push({ path: null, name: app || a.label, bytes: 0, detail: a.label, mode: 'trash', blocked: '', kind: system ? 'System' : 'Yours',
        meta: { label: a.label, disabled: known ? (state.disabled.get(a.label) ?? a.off) : null, loaded: known ? state.loaded.has(a.label) : null,
          program: a.program, missing: missing(a.program), system, ...(locked && { locked }) } });
    }
  };
  await add(agentsDir(ctx.home), false, false);
  const [agents, daemons] = ctx.systemDirs || ['/Library/LaunchAgents', '/Library/LaunchDaemons'];
  await add(agents, true, false);
  await add(daemons, true, true);
  if (unread.own) limits.push(`${unread.own} of your background items could not be read.`);
  if (unread.system) limits.push(`${unread.system} system background items could not be read.`);
  items.sort((a, b) => a.meta.system - b.meta.system || a.name.localeCompare(b.name));
  return { groups: [{ id: 'agents', title: 'Background items', note: 'Small programs that apps start for you.', items }], limits,
    data: { tasks: TASKS.map(({ id, name, why, command }) => ({ id, name, why, admin: !!command })), uptimeDays: Math.floor(os.uptime() / 86400) } };
}

module.exports = { scan, TASKS, LABEL, APPLE, NOVRIN, agentsDir, readAgents, launchState };
