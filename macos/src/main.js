'use strict';
// Novrin Memory Guard for Mac: the menu-bar app. Reads memory every 60 s (a snapshot in the log),
// warns, and quits an app only when the person confirms it. Never touches other users' or system processes.
const { app, Tray, BrowserWindow, Menu, Notification, ipcMain, dialog, nativeImage, shell, screen } = require('electron');
const { execFile } = require('child_process');
const os = require('os');
const path = require('path');
const core = require('./core');
const apps = require('./apps');
const ui = require('./ui/ui');
const care = require('./care/host');
const monitor = require('./monitor');

const DIR = path.join(os.homedir(), 'Library', 'Application Support', 'Novrin Memory Guard');
const UID = process.getuid();
const run = (cmd, args, timeout = 10000) => new Promise((res) => execFile(cmd, args, { timeout }, (e, out) => res(e ? null : out)));
const bundleId = apps.bundleIds();
const PS_ARGS = ['-axo', 'pid=,ppid=,uid=,rss=,lstart=,comm='];

let popover, popTimer, pending = null;
let tray, win, samples = [], watch = {}, last = null;

async function status() {
  const [sys, vm, ps] = await Promise.all([
    run('/usr/sbin/sysctl', ['hw.memsize', 'vm.swapusage', 'kern.memorystatus_vm_pressure_level']),
    run('/usr/bin/vm_stat', []), run('/bin/ps', PS_ARGS)]);
  const s = core.parseSysctl(sys);
  const mem = core.memory(s['hw.memsize'], core.parseVmStat(vm));
  const pressureLevel = core.pressureWord(s['kern.memorystatus_vm_pressure_level']);
  const grps = core.groups(core.parsePs(ps), UID, bundleId, process.pid);
  const settings = core.loadSettings(DIR);
  const overBudget = core.budgeted(grps, settings.budgets);
  const now = Date.now();
  core.annotate(grps, samples, now);
  const entries = core.readLog(DIR, 7, now, 1e9);
  return { time: core.isoTime(now), now, level: core.level(mem, s['kern.memorystatus_vm_pressure_level']), pressureLevel,
    memory: mem, swap: core.parseSwapUsage(s['vm.swapusage']), groups: grps.slice(0, 10), all: grps,
    groupCount: grps.length, overBudget, settings, watching: true,
    history: core.history(entries), trend: ui.trend(entries, now) };
}

async function tick() {
  const st = await status();
  core.appendLog(DIR, { time: st.time, kind: 'snapshot', level: st.level, pressure: st.pressureLevel, memory: st.memory,
    swap: st.swap, groups: st.groups.slice(0, 5).map((g) => ({ id: g.id, name: g.name, bytes: g.bytes })) });
  samples = core.record(samples, st.all, st.now);
  for (const w of core.warnings(watch, { lvl: st.level, grps: st.all, samples, prefs: st.settings, now: st.now })) {
    const extra = w.group ? { group: w.group.id, bytes: w.group.bytes } : {};
    core.action(DIR, w.kind === 'low' ? 'notify' : w.kind, `Warned: ${w.title}. ${w.body}`, extra);
    // Growing-app and budget warnings can be muted for that app from the notification.
    const mutable = w.group && w.kind !== 'low';
    const n = new Notification({ title: w.title, body: w.body, actions: mutable ? [{ type: 'button', text: `Mute ${w.group.name}` }] : [] });
    n.on('click', () => show('memory'));
    if (mutable) n.on('action', () => mute(w.group));
    n.show();
  }
  last = st;
  tray.setImage(icon(st.level !== 'ok' || st.overBudget.length > 0));
  tray.setToolTip(`Memory Guard: ${core.size(st.memory.available)} free · pressure ${{ ok: 'low', mild: 'rising', high: 'high' }[st.level]}`);
  if (win && !win.isDestroyed()) win.webContents.send('status', view(st));
  if (process.env.NOVRIN_MG_DEBUG) process.stdout.write(`${JSON.stringify({ total: st.memory.total, available: st.memory.available, level: st.level })}\n`);
}
const view = (st) => ({ ...st, all: undefined, check: core.check(st), explain: core.explain(core.readLog(DIR, 7)) });

/** Quit after a confirm; see apps.quit for what may be touched and how. */
function quit(id) {
  return apps.quit(id, { ps: () => run('/bin/ps', PS_ARGS), uid: UID, idOf: bundleId, selfPid: process.pid,
    // An app may sit on a "save changes?" sheet, and osascript waits for it: give the person a minute.
    run: (cmd, args) => run(cmd, args, 60000),
    confirm: async (g) => (await dialog.showMessageBox(win, { type: 'question', buttons: ['Quit', 'Cancel'], defaultId: 1,
      cancelId: 1, message: `Quit ${g.name}?`,
      detail: `${g.name} is asked to quit, freeing ${core.freed(g.bytes)}. It may ask to save your work.` })).response === 0,
    log: (what, g) => core.action(DIR, 'close', what, { group: g.id, freed: g.bytes }) });
}

function mute(g) {
  const s = core.loadSettings(DIR);
  core.saveSettings(DIR, { ...s, muted: [...s.muted, g.id] });
  core.action(DIR, 'mute', `Muted warnings for ${g.name}.`, { group: g.id });
}

function icon(dot) {
  const img = nativeImage.createFromPath(path.join(__dirname, dot ? 'trayAttentionTemplate.png' : 'trayTemplate.png'));
  img.setTemplateImage(!dot);
  return img;
}

/** Opens the window, at a section when one is given. */
function show(section) {
  const go = typeof section === 'string' ? section : null;
  if (win && !win.isDestroyed()) { win.show(); win.focus(); if (go) win.webContents.send('care:open', go); return; }
  pending = go;
  if (app.dock) app.dock.show(); // while the window is open it can be found in the Dock and with Command-Tab
  win = new BrowserWindow({ width: 1200, height: 740, minWidth: 940, minHeight: 620, title: 'Memory Guard', backgroundColor: '#10063a',
    titleBarStyle: 'hiddenInset', trafficLightPosition: { x: 18, y: 16 },
    webPreferences: { preload: path.join(__dirname, 'preload.js'), contextIsolation: true, nodeIntegration: false, sandbox: true } });
  win.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
  win.webContents.on('will-navigate', (e) => e.preventDefault());
  win.on('closed', () => { win = null; if (app.dock) app.dock.hide(); });
  win.loadFile(path.join(__dirname, 'index.html'));
  win.webContents.on('did-finish-load', () => {
    if (last) win.webContents.send('status', view(last));
    if (pending) { win.webContents.send('care:open', pending); pending = null; }
  });
}

// --- the menu-bar monitor: read every 2 s, only while it is open ----------------------------------------
const reading = monitor.create({ run, home: os.homedir() });
async function sendReading() {
  const r = await reading();
  if (popover && !popover.isDestroyed()) {
    popover.webContents.send('monitor', { ...r, memory: last && last.memory, level: last && last.level,
      groups: last && last.groups.slice(0, 3).map((g) => ({ name: g.name, bytes: g.bytes })) });
  }
}
function hidePopover() { clearInterval(popTimer); popTimer = null; if (popover && !popover.isDestroyed()) popover.hide(); }
function togglePopover() {
  if (popTimer) { hidePopover(); return; }
  if (!popover || popover.isDestroyed()) {
    popover = new BrowserWindow({ width: 320, height: 520, show: false, frame: false, resizable: false, movable: false, minimizable: false,
      maximizable: false, fullscreenable: false, alwaysOnTop: true, skipTaskbar: true, backgroundColor: '#10063a',
      webPreferences: { preload: path.join(__dirname, 'popover-preload.js'), contextIsolation: true, nodeIntegration: false, sandbox: true } });
    popover.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
    popover.webContents.on('will-navigate', (e) => e.preventDefault());
    popover.webContents.on('did-finish-load', sendReading);
    popover.on('blur', hidePopover);
    popover.loadFile(path.join(__dirname, 'popover.html'));
  }
  const b = tray.getBounds(), area = screen.getDisplayNearestPoint({ x: b.x, y: b.y }).workArea;
  popover.setPosition(Math.min(Math.max(Math.round(b.x + b.width / 2 - 160), area.x + 8), area.x + area.width - 328), Math.round(b.y + b.height + 4));
  popover.show(); popover.focus();
  tick(); sendReading(); setTimeout(sendReading, 700); // the second read gives the first rates
  popTimer = setInterval(sendReading, 2000);
}
ipcMain.on('monitor:open', (_e, id) => { hidePopover(); show(id); });
ipcMain.on('monitor:close', hidePopover);

ipcMain.handle('quit-app', (_e, id) => quit(id));
ipcMain.handle('refresh', async () => { await tick(); return true; });
ipcMain.handle('settings', (_e, change) => {
  const s = core.applyChange(core.loadSettings(DIR), change);
  if (change && 'openAtLogin' in change) app.setLoginItemSettings({ openAtLogin: !!change.openAtLogin });
  return { ...core.saveSettings(DIR, s), openAtLogin: app.getLoginItemSettings().openAtLogin };
});

care.register({ ipcMain, shell, dialog, nativeImage, app, window: () => (win && !win.isDestroyed() ? win : null),
  log: (what, bytes) => core.action(DIR, 'care', what, { freed: bytes }) });

app.on('window-all-closed', () => {}); // stays in the menu bar
if (!app.requestSingleInstanceLock()) app.quit();
app.on('second-instance', () => show());
app.on('activate', () => { if (app.isReady()) show(); }); // opened again from Applications, or its Dock icon clicked
app.whenReady().then(() => {
  if (app.dock) app.dock.hide();
  tray = new Tray(icon(false));
  tray.on('click', togglePopover);
  tray.on('right-click', () => tray.popUpContextMenu(Menu.buildFromTemplate([{ label: 'Open Memory Guard', click: () => show() },
    { type: 'separator' }, { label: 'Quit Memory Guard', click: () => app.quit() }])));
  // The window needs an Edit menu for copy and paste to work in its search field.
  Menu.setApplicationMenu(Menu.buildFromTemplate([{ role: 'appMenu' }, { role: 'editMenu' }, { role: 'windowMenu' }]));
  core.action(DIR, 'start', 'Memory Guard started.');
  if (!app.getLoginItemSettings().wasOpenedAtLogin) show(); // someone opened it; at login it only watches
  tick();
  setInterval(tick, 60e3);
});
