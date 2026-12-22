'use strict';
// Whether iCloud keeps this Mac's Desktop and Documents in step with other devices.
const fs = require('fs');
const path = require('path');

const NAMES = { Desktop: 'FXICloudDriveDesktop', Documents: 'FXICloudDriveDocuments' };
const WHY = 'iCloud keeps this folder in step, so removing it here removes it from your other devices.';

/** -> the synced ones of [~/Desktop, ~/Documents]. Finder's setting and the mark macOS puts on the folder are both asked. */
async function synced(run, home) {
  const out = [];
  await Promise.all(Object.entries(NAMES).map(async ([name, key]) => {
    const dir = path.join(home, name);
    const [set, marks] = await Promise.all([run('/usr/bin/defaults', ['read', 'com.apple.finder', key]), run('/usr/bin/xattr', [dir])]);
    // When neither could be asked, the folder is treated as synced: leaving it alone is the safe mistake.
    if ((set == null && marks == null && fs.existsSync(dir)) || String(set || '').trim() === '1' || /com\.apple\.icloud\.desktop/i.test(String(marks || ''))) out.push(dir);
  }));
  return out.sort();
}
const inside = (p, dirs) => dirs.some((d) => p === d || p.startsWith(`${d}/`));
module.exports = { synced, inside, WHY };
