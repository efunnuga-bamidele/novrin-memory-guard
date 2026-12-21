'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const { execFileSync } = require('child_process');
const fs = require('fs');
const os = require('os');
const path = require('path');
const apps = require('../src/apps');

const plistApp = (dir, name, id, binary) => {
  const bundle = path.join(dir, `${name}.app`);
  fs.mkdirSync(path.join(bundle, 'Contents'), { recursive: true });
  const plist = path.join(bundle, 'Contents', 'Info.plist');
  fs.writeFileSync(plist, `<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n`
    + `<plist version="1.0"><dict><key>CFBundleName</key><string>${name}</string><key>CFBundleIdentifier</key><string>${id}</string></dict></plist>\n`);
  if (binary) execFileSync('/usr/bin/plutil', ['-convert', 'binary1', plist]);
  return bundle;
};

test('bundle ids come from XML and binary Info.plists; missing or odd ids give null', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'mg-apps-'));
  try {
    const idOf = apps.bundleIds();
    assert.equal(idOf(plistApp(dir, 'Xml', 'com.example.xml', false)), 'com.example.xml');
    const bin = plistApp(dir, 'Bin', 'com.example.binary', true);
    assert.notEqual(fs.readFileSync(path.join(bin, 'Contents', 'Info.plist')).subarray(0, 6).toString(), '<?xml ');
    assert.equal(idOf(bin), 'com.example.binary');
    assert.equal(idOf(plistApp(dir, 'Odd', 'bad id"; do shell script "x', true)), null);
    assert.equal(idOf(path.join(dir, 'Missing.app')), null);
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
});
