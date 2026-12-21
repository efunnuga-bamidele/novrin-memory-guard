'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const V = require('../src/view');
const core = require('../src/core');
const G = V.GIB, H = G / 2;

test('view: five tiles in the order the check makes them', () => {
  assert.deepEqual(V.TILES.map((t) => t.id), core.TILES);
  assert.equal(V.toneColor('attention'), '#fbbf24');
  assert.equal(V.toneColor('nonsense'), '#94a3b8');
});

test('view: app sizes, budgets and growth; why there is no Quit', () => {
  assert.equal(V.appValue({ bytes: 4.1 * G }), '4.1 GB');
  assert.equal(V.appValue({ bytes: 4.6 * G, budget: 4 * G, grew: 2.1 * G }), '4.6 of 4.0 GB budget · +2.1 GB in 30 min');
  assert.equal(V.appValue({ bytes: G, grew: 0.4 * G }), '1.0 GB');
  assert.equal(V.reasonText({ closable: true }), '');
  assert.equal(V.reasonText({ closable: false, reason: 'terminal' }), 'Terminal: quitting it ends what runs in it');
  assert.equal(V.reasonText({ closable: false, reason: 'service' }), 'System: keeps the Mac working');
});

test('view: budgets step by 0.5 GB between 0.5 and 1024 GB', () => {
  assert.equal(V.budgetStep(null, 4.1 * G, 1), 4.5 * G);  // + starts at the size rounded up
  assert.equal(V.budgetStep(null, 0, 1), H);
  assert.equal(V.budgetStep(null, 4.1 * G, -1), null);    // no − without a budget
  assert.equal(V.budgetStep(4 * G, 0, 1), 4.5 * G);
  assert.equal(V.budgetStep(4 * G, 0, -1), 3.5 * G);
  assert.equal(V.budgetStep(H, 0, -1), null);
  assert.equal(V.budgetStep(1024 * G, 0, 1), null);
  assert.deepEqual(V.stepBudgets({ a: H, b: G }, { id: 'a', budget: H, bytes: 0 }, -1), { b: G }); // − at 0.5 removes
  assert.deepEqual(V.stepBudgets({}, { id: 'c', budget: null, bytes: 3 * G }, 1), { c: 3 * G });
  // Every step is a budget the settings file keeps.
  assert.deepEqual(core.cleanSettings({ budgets: { a: V.budgetStep(null, 1, 1) } }).budgets, { a: H });
});

test('view: budget rows, lines and muted names', () => {
  const status = { groups: [{ id: 'com.a', name: 'A', kind: 'app', bytes: 2 * G }, { id: 'process:/x', name: 'x', kind: 'process', bytes: G }] };
  const settings = { budgets: { 'com.a': 3 * G, 'com.gone': 2 * G }, muted: ['com.a', 'com.gone'] };
  const rows = V.budgetRows(status, settings);
  assert.deepEqual(rows.map((r) => [r.id, r.budget]), [['com.a', 3 * G], ['com.gone', 2 * G]]);
  assert.deepEqual(rows.map(V.budgetLine), ['2.0 GB · 3.0 GB budget', 'Not running · 2.0 GB budget']);
  assert.equal(V.budgetLine({ bytes: 4.1 * G, budget: null }), '4.1 GB · No budget');
  assert.deepEqual(V.mutedRows(status, settings), [{ id: 'com.a', name: 'A' }, { id: 'com.gone', name: 'com.gone' }]);
});
