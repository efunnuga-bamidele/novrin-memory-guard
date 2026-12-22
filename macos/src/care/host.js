'use strict';
// The care sections' Electron side: IPC, the Trash, native confirms, thumbnails, admin prompts.
const fs = require('fs');
const os = require('os');
const path = require('path');
const { execFile } = require('child_process');
const service = require('./service');
const { processes } = require('./scan/cleanup');
const cloud = require('./cloud');
const trash = require('./trash');

const PRIVACY = { disk: 'Privacy_AllFiles', camera: 'Privacy_Camera', microphone: 'Privacy_Microphone', screen: 'Privacy_ScreenCapture',
  accessibility: 'Privacy_Accessibility', location: 'Privacy_LocationServices', automation: 'Privacy_Automation' };
const run = (cmd, args, timeout = 20000) => new Promise((res) => {
  execFile(cmd, args, { timeout, maxBuffer: 32 << 20 }, (e, out) => res(e ? null : out));
});

/** Runs one fixed command as administrator through macOS's own password prompt.
 * -> { ok } | { ok:false, cancelled } | { ok:false, error }. Never pass text that came from a scan or the window. */
function admin(command, why) {
  const q = (s) => `"${s.replace(/[\\"]/g, '\\$&')}"`;
  return new Promise((res) => {
    execFile('/usr/bin/osascript', ['-e', `do shell script ${q(command)} with prompt ${q(why)} with administrator privileges`],
      { timeout: 10 * 60e3 }, (e, _out, err) => res(!e ? { ok: true } : /-128/.test(String(err)) ? { ok: false, cancelled: true } : { ok: false, error: String(err || e.message).trim() }));
  });
}
const acts = {};
for (const f of fs.readdirSync(path.join(__dirname, 'act'))) if (f.endsWith('.js')) acts[f.slice(0, -3)] = require(`./act/${f}`);

function register({ ipcMain, shell, dialog, nativeImage, app, window, log }) {
  // A development copy can be pointed at a made-up home folder; the installed app cannot.
  const home = fs.realpathSync((!app.isPackaged && process.env.NOVRIN_MG_HOME) || os.homedir());
  const send = (channel, data) => { const w = window(); if (w) w.webContents.send(channel, data); };
  const confirm = async ({ message, detail = '', button = 'Continue' }) => {
    const opts = { type: 'warning', buttons: [button, 'Cancel'], defaultId: 1, cancelId: 1, message, detail };
    const w = window();
    return (await (w ? dialog.showMessageBox(w, opts) : dialog.showMessageBox(opts))).response === 0;
  };
  async function thumb(p) {
    const img = await nativeImage.createThumbnailFromPath(p, { width: 128, height: 128 });
    const small = img.resize({ width: 9, height: 8, quality: 'good' });
    const { width, height } = small.getSize(), b = small.toBitmap({ scaleFactor: 1 });
    if (width !== 9 || height !== 8 || b.length < 288) return null;
    const out = new Uint8Array(72);
    for (let i = 0; i < 72; i++) out[i] = Math.round(0.114 * b[i * 4] + 0.587 * b[i * 4 + 1] + 0.299 * b[i * 4 + 2]);
    return out;
  }
  const svc = service.create({ home, trash: trash.create({ home, move: (p) => shell.trashItem(p), script: (args) => new Promise((res) => {
    execFile('/usr/bin/osascript', args, { timeout: 11 * 60e3 }, (e, _out, err) => res({ error: e ? String(err || e.message) : null })); }) }), confirm, send, log, thumb, acts,
    openApps: async () => { const p = await processes({ run }); return p && p.names; }, synced: () => cloud.synced(run, home), actDeps: { run, admin, shell, dialog, window, log } });
  const plain = (o) => (o && typeof o === 'object' && !Array.isArray(o) ? o : {});
  ipcMain.handle('care:scan', (_e, section, opts) => svc.scan(String(section), plain(opts)));
  ipcMain.handle('care:cancel', (_e, section) => svc.cancel(String(section)));
  ipcMain.handle('care:remove', (_e, ids) => svc.remove(ids));
  ipcMain.handle('care:act', (_e, section, name, arg) => svc.act(String(section), String(name), arg));
  ipcMain.handle('care:reveal', (_e, id) => { const it = svc.item(id); if (it && it.path) shell.showItemInFolder(it.path); });
  ipcMain.handle('care:privacy', (_e, pane) => {
    if (Object.hasOwn(PRIVACY, pane)) return shell.openExternal(`x-apple.systempreferences:com.apple.preference.security?${PRIVACY[pane]}`);
    return null;
  });
  return svc;
}
module.exports = { register, admin };
