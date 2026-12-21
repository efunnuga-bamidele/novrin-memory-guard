'use strict';
// Novrin Memory Guard for Mac: the menu-bar app. Reads memory every 60 s (a snapshot in the log),
// warns, and quits an app only when the person confirms it. Never touches other users' or system processes.
const { app, Tray, BrowserWindow, Menu, Notification, ipcMain, dialog, nativeImage } = require('electron');
const { execFile } = require('child_process');
const fs = require('fs');
const os = require('os');
const path = require('path');
const core = require('./core');

const DIR = path.join(os.homedir(), 'Library', 'Application Support', 'Novrin Memory Guard');
const UID = process.getuid();
const run = (cmd, args) => new Promise((res) => execFile(cmd, args, { timeout: 10000 }, (e, out) => res(e ? null : out)));
const ids = new Map();
function bundleId(bundle) {
  if (!ids.has(bundle)) {
    let id = null;
    try { id = (fs.readFileSync(path.join(bundle, 'Contents', 'Info.plist'), 'utf8').match(/<key>CFBundleIdentifier<\/key>\s*<string>([^<]+)</) || [])[1] || null; } catch { /* binary plist */ }
    ids.set(bundle, id && core.ID_RE.test(id) ? id : null);
  }
  return ids.get(bundle);
}

let tray, win, samples = [], watch = {}, last = null;

async function status() {
  const [sys, vm, ps] = await Promise.all([
    run('/usr/sbin/sysctl', ['hw.memsize', 'vm.swapusage', 'kern.memorystatus_vm_pressure_level']),
    run('/usr/bin/vm_stat', []), run('/bin/ps', ['-axo', 'pid=,ppid=,uid=,rss=,comm='])]);
  const s = core.parseSysctl(sys);
  const mem = core.memory(s['hw.memsize'], core.parseVmStat(vm));
  const pressureLevel = core.pressureWord(s['kern.memorystatus_vm_pressure_level']);
  const grps = core.groups(core.parsePs(ps), UID, bundleId);
  const settings = core.loadSettings(DIR);
  const overBudget = core.budgeted(grps, settings.budgets);
  const now = Date.now();
  core.annotate(grps, samples, now);
  return { time: core.isoTime(now), now, level: core.level(mem, s['kern.memorystatus_vm_pressure_level']), pressureLevel,
    memory: mem, swap: core.parseSwapUsage(s['vm.swapusage']), groups: grps.slice(0, 10), all: grps,
    groupCount: grps.length, overBudget, settings, watching: true,
    history: core.history(core.readLog(DIR, 7, now, 1e9)) };
}

async function tick() {
  const st = await status();
  core.appendLog(DIR, { time: st.time, kind: 'snapshot', level: st.level, pressure: st.pressureLevel, memory: st.memory,
    swap: st.swap, groups: st.groups.slice(0, 5).map((g) => ({ id: g.id, name: g.name, bytes: g.bytes })) });
  samples = core.record(samples, st.all, st.now);
  for (const w of core.warnings(watch, { lvl: st.level, grps: st.all, samples, prefs: st.settings, now: st.now })) {
    const extra = w.group ? { group: w.group.id, bytes: w.group.bytes } : {};
    core.action(DIR, w.kind === 'low' ? 'notify' : w.kind, `Warned: ${w.title}. ${w.body}`, extra);
    const n = new Notification({ title: w.title, body: w.body });
    n.on('click', show);
    n.show();
  }
  last = st;
  tray.setImage(icon(st.level !== 'ok' || st.overBudget.length > 0));
  tray.setToolTip(`Memory Guard: ${core.size(st.memory.available)} free · pressure ${{ ok: 'low', mild: 'rising', high: 'high' }[st.level]}`);
  if (win && !win.isDestroyed()) win.webContents.send('status', view(st));
  if (process.env.NOVRIN_MG_DEBUG) process.stdout.write(`${JSON.stringify({ total: st.memory.total, available: st.memory.available, level: st.level })}\n`);
}
const view = (st) => ({ ...st, all: undefined, check: core.check(st), explain: core.explain(core.readLog(DIR, 7)) });

/** Asks the app to quit (Apple Event by bundle id, or SIGTERM for a plain process), after a confirm.
 * Re-reads the processes first so only the person's own, still-running, closable group is touched. */
async function quit(id) {
  const st = await status();
  const g = st.all.find((x) => x.id === id);
  if (!g) return { ok: false, error: 'No app with that name is running.' };
  if (g.reason === 'terminal') return { ok: false, error: `${g.name} cannot be quit from Memory Guard: quitting a terminal ends everything running in it.` };
  if (!g.closable) return { ok: false, error: `${g.name} cannot be quit from Memory Guard.` };
  const { response } = await dialog.showMessageBox(win, { type: 'question', buttons: ['Quit', 'Cancel'], defaultId: 1, cancelId: 1,
    message: `Quit ${g.name}?`, detail: `${g.name} is asked to quit, freeing ${core.freed(g.bytes)}. It may ask to save your work.` });
  if (response !== 0) return { ok: false, error: null };
  let ok;
  const bid = g.bundle && bundleId(g.bundle);
  if (bid) ok = (await run('/usr/bin/osascript', ['-e', `tell application id "${bid}" to quit`])) !== null;
  else {
    ok = true;
    for (const pid of g.pids) { try { process.kill(pid, 'SIGTERM'); } catch { ok = false; } }
  }
  if (!ok) return { ok: false, error: `${g.name} did not quit.` };
  core.action(DIR, 'close', `Quit ${g.name}, freeing ${core.freed(g.bytes)}.`, { group: g.id, freed: g.bytes });
  return { ok: true };
}

function icon(dot) {
  const img = nativeImage.createFromPath(path.join(__dirname, dot ? 'trayAttentionTemplate.png' : 'trayTemplate.png'));
  img.setTemplateImage(!dot);
  return img;
}

function show() {
  if (win && !win.isDestroyed()) { win.show(); win.focus(); return; }
  win = new BrowserWindow({ width: 1120, height: 720, title: 'Memory Guard', backgroundColor: '#0e1330',
    webPreferences: { preload: path.join(__dirname, 'preload.js') } });
  win.loadFile(path.join(__dirname, 'index.html'));
  win.webContents.on('did-finish-load', () => last && win.webContents.send('status', view(last)));
}

ipcMain.handle('quit-app', (_e, id) => quit(id));
ipcMain.handle('refresh', async () => { await tick(); return true; });
ipcMain.handle('settings', (_e, change) => {
  const s = core.loadSettings(DIR);
  if (change) Object.assign(s, change);
  if (change && 'openAtLogin' in change) app.setLoginItemSettings({ openAtLogin: !!change.openAtLogin });
  return { ...core.saveSettings(DIR, s), openAtLogin: app.getLoginItemSettings().openAtLogin };
});

app.on('window-all-closed', () => {}); // stays in the menu bar
if (!app.requestSingleInstanceLock()) app.quit();
app.on('second-instance', show);
app.whenReady().then(() => {
  if (app.dock) app.dock.hide();
  tray = new Tray(icon(false));
  tray.setContextMenu(Menu.buildFromTemplate([{ label: 'Open Memory Guard', click: show }, { type: 'separator' },
    { label: 'Quit Memory Guard', click: () => app.quit() }]));
  core.action(DIR, 'start', 'Memory Guard started.');
  tick();
  setInterval(tick, 60e3);
});
