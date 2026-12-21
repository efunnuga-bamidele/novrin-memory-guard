'use strict';
// Novrin Memory Guard for Mac: reading an app's bundle id. No Electron here, so node --test can pin it.

const { execFileSync } = require('child_process');
const path = require('path');
const core = require('./core');

const plutil = (plist) => execFileSync('/usr/bin/plutil', ['-extract', 'CFBundleIdentifier', 'raw', plist],
  { encoding: 'utf8', timeout: 5000, stdio: ['ignore', 'pipe', 'ignore'] });

/** A cached bundle path -> CFBundleIdentifier lookup. plutil reads both XML and binary Info.plists;
 * a missing, unreadable or odd-looking id gives null. */
function bundleIds(read = plutil) {
  const ids = new Map();
  return (bundle) => {
    if (!ids.has(bundle)) {
      let id = null;
      try { id = String(read(path.join(bundle, 'Contents', 'Info.plist'))).trim(); } catch { /* no plist or no key */ }
      ids.set(bundle, id && core.ID_RE.test(id) ? id : null);
    }
    return ids.get(bundle);
  };
}

module.exports = { bundleIds };
