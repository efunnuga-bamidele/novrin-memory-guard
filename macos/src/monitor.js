'use strict';
// The menu-bar monitor's readings: processor, disk, battery and network. Parsers are pure; read() keeps the
// last counters so rates come from the difference between two reads.
const fs = require('fs');
const os = require('os');

function cpuTimes(cpus = os.cpus()) {
  let idle = 0, total = 0;
  for (const c of cpus) { const t = c.times; idle += t.idle; total += t.user + t.nice + t.sys + t.irq + t.idle; }
  return { idle, total };
}
/** Share of processor time in use between two reads, 0-100, or null when nothing can be said. */
function cpuUse(a, b) {
  const total = a && b ? b.total - a.total : 0;
  return total > 0 ? Math.max(0, Math.min(100, Math.round(100 * (1 - (b.idle - a.idle) / total)))) : null;
}
/** `netstat -ibn` -> bytes in and out over the real network links (one <Link#> row each). VPN tunnels are left
 * out: their traffic also passes through a real link and would count twice. */
function parseNet(text) {
  let rx = 0, tx = 0, found = false;
  for (const line of String(text || '').split('\n')) {
    const f = line.trim().split(/\s+/);
    if (!/^en\d+$/.test(f[0] || '') || !/^<Link#/.test(f[2] || '')) continue;
    const n = f.slice(-7).map(Number); // Ipkts Ierrs Ibytes Opkts Oerrs Obytes Coll; the address may be missing
    if (n.some((x) => !Number.isFinite(x))) continue;
    rx += n[2]; tx += n[5]; found = true;
  }
  return found ? { rx, tx } : null;
}
/** `pmset -g batt` -> { percent, charging, onPower, left } or null on a Mac without a battery. */
function parseBattery(text) {
  const m = /InternalBattery[^\t\n]*\t?\s*(\d+)%;\s*([^;\n]+);?\s*([^\n]*)/.exec(String(text || ''));
  if (!m) return null;
  const left = /(\d+:\d\d) remaining/.exec(m[3]);
  return { percent: Number(m[1]), charging: /^(charging|finishing charge)/.test(m[2].trim()), onPower: /AC Power/.test(text), left: left && left[1] !== '0:00' ? left[1] : null };
}
function create({ run, home, now = Date.now }) {
  let last = null;
  return async function read() {
    const [net, batt] = await Promise.all([run('/usr/sbin/netstat', ['-ibn']), run('/usr/bin/pmset', ['-g', 'batt'])]);
    const cur = { t: now(), cpu: cpuTimes(), net: parseNet(net) };
    let disk = null;
    try { const s = fs.statfsSync(home); disk = { total: s.blocks * s.bsize, free: s.bavail * s.bsize }; } catch { /* unknown */ }
    const secs = last ? (cur.t - last.t) / 1000 : 0;
    const rate = (k) => (secs > 0 && last.net && cur.net && cur.net[k] >= last.net[k] ? (cur.net[k] - last.net[k]) / secs : null);
    const out = { cpu: last ? cpuUse(last.cpu, cur.cpu) : null, disk, battery: parseBattery(batt), down: rate('rx'), up: rate('tx') };
    last = cur;
    return out;
  };
}
module.exports = { create, cpuUse, parseNet, parseBattery };
