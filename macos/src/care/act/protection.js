'use strict';
// Protection's one action: the malware scan belongs to Novrin Shield, so open it, or the page to get it from.
const fs = require('fs');
const SHIELD = '/Applications/Novrin Shield.app';
const DOWNLOAD = 'https://github.com/efunnuga-bamidele/novrin-shield/releases/latest';

/** `shield` is only passed by tests; the service passes two arguments. */
async function openShield(_arg, deps, shield = SHIELD) {
  if (!fs.existsSync(shield)) {
    await deps.shell.openExternal(DOWNLOAD);
    return { ok: true, message: 'Novrin Shield is not installed. Its download page is open in your browser.' };
  }
  if ((await deps.run('/usr/bin/open', ['-a', shield])) == null) return { ok: false, error: 'Novrin Shield did not open.' };
  return { ok: true, message: 'Novrin Shield is open. Start the malware scan there.' };
}

module.exports = { openShield };
