'use strict';
// One scan in its own thread, so reading a large disk never freezes the window. Stopping ends the thread.
const { parentPort, workerData } = require('worker_threads');
const { execFile } = require('child_process');
const SECTIONS = ['cleanup', 'protection', 'performance', 'apps', 'clutter', 'lens'];

const waiting = new Map();
let nextId = 0, lastAt = 0;
parentPort.on('message', (m) => { const done = waiting.get(m.reply); if (done) { waiting.delete(m.reply); done(m.value); } });

const ctx = {
  home: workerData.home, now: Date.now(), opts: workerData.opts || {},
  progress(text, fraction = null) {
    const t = Date.now();
    if (t - lastAt < 60 && fraction !== 1) return;
    lastAt = t;
    parentPort.postMessage({ progress: { text: String(text), fraction } });
  },
  run: (cmd, args, timeout = 20000) => new Promise((res) => {
    execFile(cmd, args, { timeout, maxBuffer: 32 << 20 }, (e, out) => res(e ? null : out));
  }),
  thumb: (p) => new Promise((res) => { const id = ++nextId;
    const late = setTimeout(() => { waiting.delete(id); res(null); }, 10000); // a preview that never comes must not hold up the scan
    waiting.set(id, (v) => { clearTimeout(late); res(v ? Buffer.from(v) : null); }); parentPort.postMessage({ thumb: p, id }); }),
};

(async () => {
  try {
    if (!SECTIONS.includes(workerData.section)) throw new Error('unknown section');
    const result = await require(`./scan/${workerData.section}`).scan(ctx);
    parentPort.postMessage({ result });
  } catch (e) { parentPort.postMessage({ error: String((e && e.message) || e) }); }
  parentPort.close();
})();
