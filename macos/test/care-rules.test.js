'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const R = require('../src/ui/care/rules');
const it = (id, o = {}) => ({ id, name: id, bytes: 1, path: `/Users/x/Downloads/${id}`, blocked: null, ...o });

test('rules: select all leaves one copy of each duplicate set, or none ticked past a blocked copy', () => {
  const l = [it('a', { set: 's' }), it('b', { set: 's' }), it('c'), it('d', { blocked: 'no' })];
  assert.deepEqual([...R.tickAll(l, new Set(['a']), true)].sort(), ['b', 'c']);
  assert.deepEqual([...R.tickAll([it('x', { set: 't', blocked: 'no' }), it('y', { set: 't' })], new Set(), true)], ['y']);
  assert.deepEqual([...R.tickAll(l, new Set(['b', 'z']), false)], ['z']);
});
test('rules: duplicate sets stay together in every order', () => {
  const l = [it('a', { set: 's', bytes: 5 }), it('m', { bytes: 9 }), it('b', { set: 's', bytes: 5 })];
  assert.deepEqual(R.list(l, { sort: 'size' }).map((i) => i.id), ['m', 'a', 'b']);
  assert.deepEqual(R.list(l, { query: 'DOWNLOADS/M' }).map((i) => i.id), ['m']);
});
test('rules: after a removal a lone survivor is no longer a duplicate', () => {
  const r = R.without({ groups: [{ id: 'g', items: [it('a', { set: 's' }), it('b', { set: 's' }), it('c')] }] }, ['b']);
  assert.deepEqual(r.groups[0].items.map((i) => i.id), ['c']);
});
test('rules: only allowed, preselected items start ticked', () => {
  assert.deepEqual([...R.defaults({ groups: [{ id: 'g', items: [it('a', { selected: true }), it('b', { selected: true, blocked: 'x' }), it('c')] }] })], ['a']);
});

test('rules: a check is whole only when every part answered and left nothing out', () => {
  const { whole } = require('../src/ui/care/rules'), good = { groups: [{ items: [] }], limits: [] };
  assert.equal(whole([good, good]), true);
  for (const bad of [{ error: 'x' }, { stopped: true }, { ...good, limits: ['x'] }, { groups: [{ items: [], unread: true }] }, undefined]) assert.equal(whole([good, bad]), false);
});

test('rules: Smart Care says tidy only when all of it was checked and nothing was found, ticked or not', () => {
  const { verdict, once } = require('../src/ui/care/rules'), good = { groups: [], limits: [] };
  assert.match(verdict([good], 0, 0).headline, /tidy$/);
  for (const [r, n, f] of [[[good], 0, 3], [[good, null], 0, 0], [[{ ...good, limits: ['x'] }], 0, 0], [[good], 2, 2]]) assert.doesNotMatch(verdict(r, n, f).headline, /looks tidy/);
  assert.match(verdict([good, null], 2, 2).sub, /could not be fully checked/);
  assert.equal(once([{ id: 1, path: '/a' }, { id: 2, path: '/a' }, { id: 3, path: '/b' }]).length, 2);
});
