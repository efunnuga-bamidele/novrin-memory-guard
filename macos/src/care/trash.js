'use strict';
// Moving things to the Trash. An app that belongs to the system (every App Store app does), or an app's protected
// data folder, can be refused to Memory Guard; Finder may move it, after asking for an administrator's password in its own window.
const fs = require('fs');

const ASK_FINDER = ['on run argv', 'with timeout of 600 seconds', 'tell application "Finder" to delete (POSIX file (item 1 of argv) as alias)', 'end timeout', 'end run'];
const APP = /^\/Applications\/(?:[^/]+\/)?[^/]+\.app$/i;
const DATA = /^\/Library\/(Containers|Group Containers|Application Scripts)\/[^/]+$/;
const gone = (p) => { try { fs.lstatSync(p); return false; } catch (e) { return e.code === 'ENOENT'; } };
const because = (why) => Object.assign(new Error(why), { why });

/** move(path): the system call. script(args) -> Promise<{ error }>: runs osascript. The path goes in as an argument,
 * never as part of the script. */
function create({ home, move, script, isGone = gone }) {
  const may = (p) => APP.test(p) || (p.startsWith(`${home}/`) && DATA.test(p.slice(home.length)));
  return async function trash(p) {
    try { await move(p); return; } catch (e) { if (!may(p)) throw e; }
    if (isGone(p)) return;
    const { error } = await script([...ASK_FINDER.flatMap((l) => ['-e', l]), p]);
    if (isGone(p)) return;
    if (/-128\b/.test(error || '')) throw because('You cancelled it, so it was kept.');
    if (/-1743\b/.test(error || '')) throw because('Allow Memory Guard to control Finder in Privacy & Security, under Automation, then try again.');
    throw because('macOS did not allow it. You can drag it to the Trash in Finder.');
  };
}
module.exports = { create };
