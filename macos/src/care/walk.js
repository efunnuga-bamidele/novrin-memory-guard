'use strict';
// Reading folders: never follows symlinks, never leaves the starting disk, counts real disk use.
const fs = require('fs');
const path = require('path');

const used = (st) => (st.blocks || 0) * 512;
/** An iCloud or cloud-storage file whose contents are not on this Mac: opening it would download it. */
const dataless = (st) => st.isFile() && st.size > 0 && st.blocks === 0;

/** Visits everything below `root`, depth first. visit(path, lstat, dirent) may return false to skip a folder.
 * onError(path, error) is told about each folder that could not be read. */
function walk(root, visit, onError = () => {}) {
  let top;
  try { top = fs.lstatSync(root); } catch (e) { if (e.code !== 'ENOENT') onError(root, e); return; }
  if (!top.isDirectory()) return;
  const stack = [root];
  while (stack.length) {
    const dir = stack.pop();
    let list;
    try { list = fs.readdirSync(dir, { withFileTypes: true }); } catch (e) { if (e.code !== 'ENOENT') onError(dir, e); continue; }
    for (const d of list) {
      const p = path.join(dir, d.name);
      let st;
      try { st = fs.lstatSync(p); } catch (e) { if (e.code !== 'ENOENT') onError(p, e); continue; }
      if (st.dev !== top.dev) continue;
      if (visit(p, st, d) !== false && st.isDirectory()) stack.push(p);
    }
  }
}

/** Disk use of a file or folder in bytes; a hard-linked file counts once. */
function size(p, onError) {
  let st;
  try { st = fs.lstatSync(p); } catch { return 0; }
  let total = used(st);
  if (!st.isDirectory()) return total;
  const seen = new Set();
  walk(p, (_q, s) => {
    if (s.nlink > 1 && s.isFile()) { if (seen.has(s.ino)) return; seen.add(s.ino); }
    total += used(s);
  }, onError);
  return total;
}

/** The direct children of a folder as [{ path, name, stat }]; an unreadable folder is told to onError. */
function children(dir, onError = () => {}) {
  let names;
  try { names = fs.readdirSync(dir); } catch (e) { if (e.code !== 'ENOENT') onError(dir, e); return []; }
  const out = [];
  for (const name of names) {
    const p = path.join(dir, name);
    try { out.push({ path: p, name, stat: fs.lstatSync(p) }); } catch (e) { if (e.code !== 'ENOENT') onError(p, e); }
  }
  return out;
}

const KEEPSAKE = /^(Login Data|Bookmarks|logins\.json|key4\.db|places\.sqlite)$/;
/** Whether a folder of app data holds a browser's bookmarks or saved passwords somewhere inside, or cannot be fully read. */
function vault(p) {
  let found = false;
  walk(p, (_q, st, d) => { if (st.isFile() && KEEPSAKE.test(d.name)) found = true; return !found; }, () => { found = true; });
  return found;
}

module.exports = { vault, walk, size, children, used, dataless };
