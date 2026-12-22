'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const m = require('../src/monitor');

test('monitor: processor use comes from the difference between two reads', () => {
  assert.equal(m.cpuUse({ idle: 100, total: 200 }, { idle: 175, total: 300 }), 25);
  assert.equal(m.cpuUse(null, { idle: 1, total: 2 }), null);
  assert.equal(m.cpuUse({ idle: 1, total: 2 }, { idle: 1, total: 2 }), null);
});
test('monitor: network counts each real link once, with or without an address, and not VPN tunnels', () => {
  const t = `Name       Mtu   Network       Address            Ipkts Ierrs     Ibytes    Opkts Oerrs     Obytes  Coll
lo0        16384 <Link#1>                          500     0       9999      500     0       9999     0
en0        1500  <Link#6>    aa:bb:cc:dd:ee:ff      10     0       1000       20     0       3000     0
en0        1500  192.168.1     192.168.1.5          10     -       1000       20     -       3000     -
en5        1500  <Link#9>                            1     0         50        1     0         70     0
utun4      1420  <Link#20>                           1     0        777        1     0        777     0`;
  assert.deepEqual(m.parseNet(t), { rx: 1050, tx: 3070 });
  assert.equal(m.parseNet(null), null);
});
test('monitor: battery states, and a Mac without one', () => {
  const b = (s, p = 'Battery Power') => m.parseBattery(`Now drawing from '${p}'\n -InternalBattery-0 (id=1)\t${s} present: true\n`);
  assert.deepEqual(b('81%; discharging; 4:52 remaining'), { percent: 81, charging: false, onPower: false, left: '4:52' });
  assert.deepEqual(b('60%; charging; (no estimate)', 'AC Power'), { percent: 60, charging: true, onPower: true, left: null });
  assert.equal(b('100%; charged; 0:00 remaining', 'AC Power').left, null);
  assert.equal(m.parseBattery("Now drawing from 'AC Power'\n"), null);
});
test('monitor: rates need two reads and a counter that did not reset', async () => {
  const row = (a, b) => `en0 1500 <Link#6> aa:bb 1 0 ${a} 1 0 ${b} 0`;
  const nets = [row(1000, 1000), row(3000, 1500), row(10, 10)]; let t = 0;
  const read = m.create({ home: '/', now: () => (t += 2000), run: async (c) => (/netstat/.test(c) ? nets.shift() : '') });
  assert.equal((await read()).down, null);
  const two = await read(); assert.equal(two.down, 1000); assert.equal(two.up, 250); assert.ok(two.disk.total > 0);
  assert.equal((await read()).down, null);
});
