'use strict';
// The window's markup, stylesheet and renderer agree: what the renderer looks up is there, and the
// page loads only its own files.
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const read = (f) => fs.readFileSync(path.join(__dirname, '../src', f), 'utf8');
const html = read('index.html'), js = read('renderer.js'), css = read('style.css');

test('window: loads style.css and the scripts in order, under a strict CSP', () => {
  const csp = /Content-Security-Policy" content="([^"]+)"/.exec(html)[1];
  assert.match(csp, /script-src 'self'(;|$)/);
  assert.match(csp, /style-src 'self'/);
  assert.match(csp, /img-src 'self'/);
  assert.ok(html.includes('<link rel="stylesheet" href="style.css">'));
  const scripts = [...html.matchAll(/<script src="([^"]+)"><\/script>/g)].map((m) => m[1]);
  assert.deepEqual(scripts, ['view.js', 'ui/ui.js', 'renderer.js',
    ...['emblems', 'rules', 'shell', 'cleanup', 'protection', 'performance', 'apps', 'clutter', 'lens', 'begin'].map((n) => `ui/care/${n}.js`)]);
  for (const f of [...scripts, 'style.css']) assert.ok(fs.existsSync(path.join(__dirname, '../src', f)), f);
});

test('window: every id the renderer looks up is in the markup, and every tile has its artwork', () => {
  const ids = new Set([...html.matchAll(/ id="([^"]+)"/g)].map((m) => m[1]));
  const used = [...js.matchAll(/\$\('([^']+)'\)/g)].map((m) => m[1]);
  assert.ok(used.length > 10);
  for (const id of used) assert.ok(ids.has(id), id);
  for (const id of Object.values(/const RAIL = (\{[^}]+\})/.exec(js)[1].match(/'[^']+'/g))) assert.ok(ids.has(id.slice(1, -1)), id);
  for (const t of require('../src/view').TILES) assert.ok(fs.existsSync(path.join(__dirname, `../src/assets/${t.id}.svg`)), t.id);
});

test('window: the sheet Done button style does not reach the round button or halo when done', () => {
  // .round.done and .halo.done mark the finished check-up; an unscoped .done rule sized them as a 92x40 button.
  assert.ok(!/(^|\})\s*\.done[{:]/m.test(css));
  assert.ok(css.includes('.sheet .done{'));
  assert.ok(css.includes('.round.done .face-btn{'));
});

test('window: it can be found again: a Dock icon while it is open, and opening the app shows it', () => {
  const main = read('main.js');
  assert.match(main, /app\.dock\.show\(\)[^\n]*\n\s*win = new BrowserWindow/);
  assert.match(main, /win\.on\('closed', \(\) => \{ win = null; if \(app\.dock\) app\.dock\.hide\(\)/);
  assert.match(main, /app\.on\('activate', \(\) => \{ if \(app\.isReady\(\)\) show\(\); \}\)/);
  assert.match(main, /if \(!app\.getLoginItemSettings\(\)\.wasOpenedAtLogin\) show\(\)/);
});
