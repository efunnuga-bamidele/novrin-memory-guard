'use strict';
// Which of the person's own files My Clutter looks at, and reading them safely.
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const policy = require('../policy');
const walk = require('../walk');

/** Folders that macOS or an app shows as one document. What is inside them is not a personal file. */
const PACKAGE = new RegExp(`\\.(${['app', 'xcodeproj', 'xcworkspace', 'xcarchive', 'xcassets', 'playground', 'dSYM', 'bundle', 'framework', 'plugin', 'kext',
  'rtfd', 'pages', 'key', 'numbers', 'logicx', 'band', 'scptd', 'screenflow', 'lrdata', 'lrlibrary', 'utm', 'pvm', 'vmwarevm'].join('|')})$`, 'i');
/** Folders in the home folder that a cloud service keeps in step: removing a file there removes it everywhere. */
const CLOUD = /^(Dropbox|Google Drive|OneDrive|MEGA|Nextcloud|ownCloud|pCloud Drive|Creative Cloud Files|iCloud Drive)( ?[-(].*)?$|^Box( Sync)?$/i;
const EDGE = 64 * 1024;

const has = (p) => { try { fs.lstatSync(p); return true; } catch { return false; } };
const isProject = (dir) => has(path.join(dir, '.git'));
const isPackage = (name) => PACKAGE.test(name) || policy.LIBRARY_PACKAGE.test(name);
/** A folder whose contents are never looked at. */
const closed = (dir, name) => name.startsWith('.') || name === 'node_modules' || isPackage(name) || isProject(dir);

const born = (st) => (st.birthtimeMs > 0 ? st.birthtimeMs : st.mtimeMs);
const record = (p, st) => ({ path: p, name: path.basename(p), size: st.size, bytes: walk.used(st), ino: st.ino, dev: st.dev,
  mtime: st.mtimeMs, born: born(st), atime: st.atimeMs });
const same = (r, st) => st.isFile() && st.ino === r.ino && st.dev === r.dev && st.size === r.size && st.mtimeMs === r.mtime;
/** Still the file the scan saw. */
const fresh = (r) => { try { return same(r, fs.lstatSync(r.path)); } catch { return false; } };

const COPY = /( copy( \d+)?| \(\d+\))(\.[^ ]*)?$/i;
const later = (r, home) => (r.path.startsWith(`${home}/Downloads/`) ? 2 : 0) + (COPY.test(r.name) ? 1 : 0);
/** Sorts the copy most likely to be the original first: not in Downloads, not named as a copy, then the oldest. */
const originalFirst = (home) => (a, b) => later(a, home) - later(b, home) || a.mtime - b.mtime || a.born - b.born || (a.path < b.path ? -1 : 1);

/** The files below `roots` that wanted(name, size, bytes) asks for and the policy lets go to the Trash. */
function collect(roots, { home, wanted, unreadable, progress }) {
  const out = [], links = new Map(), order = originalFirst(home);
  let n = 0;
  roots.forEach((root, i) => {
    let where = path.basename(root);
    walk.walk(root, (p, st, d) => {
      if (st.isDirectory()) { if (closed(p, d.name)) return false; where = path.relative(home, p); }
      if (n++ % 200 === 0) progress(where, i / roots.length);
      if (!st.isFile() || st.size === 0 || walk.dataless(st) || !wanted(d.name, st.size, walk.used(st)) || policy.check(p, 'trash', home)) return true;
      const r = record(p, st), at = st.nlink > 1 ? links.get(st.ino) : undefined;
      if (at !== undefined) { if (order(r, out[at]) < 0) out[at] = r; return true; } // one file under two names
      if (st.nlink > 1) links.set(st.ino, out.length);
      out.push(r);
      return true;
    }, unreadable);
  });
  return out;
}

/** Hashes files without holding more than one block of them. A file that is gone, changed or no longer on this Mac
 * gives null; refused(path) is told when macOS did not allow the read. */
function reader(refused) {
  const block = Buffer.allocUnsafe(1 << 20);
  function digest(r, feed) {
    let fd;
    try {
      fd = fs.openSync(r.path, fs.constants.O_RDONLY | fs.constants.O_NOFOLLOW);
      const st = fs.fstatSync(fd);
      if (!same(r, st) || walk.dataless(st)) return null;
      const h = crypto.createHash('sha256');
      const add = (from, to) => {
        for (let at = from; at < to;) {
          const got = fs.readSync(fd, block, 0, Math.min(block.length, to - at), at);
          if (!got) return false;
          h.update(block.subarray(0, got)); at += got; feed(got);
        }
        return true;
      };
      const whole = feed.edges ? add(0, Math.min(EDGE, r.size)) && add(Math.max(0, r.size - EDGE), r.size) : add(0, r.size);
      return whole && same(r, fs.fstatSync(fd)) ? h.digest('hex') : null;
    } catch (e) {
      if (e.code === 'EACCES' || e.code === 'EPERM') refused(r.path);
      return null;
    } finally { if (fd !== undefined) fs.closeSync(fd); }
  }
  const edges = Object.assign(() => {}, { edges: true });
  return { edges: (r) => digest(r, edges), full: (r, onBytes = () => {}) => digest(r, (n) => onBytes(n)) };
}

const place = (p, home) => path.relative(home, path.dirname(p)).split('/').filter(Boolean).join(' › ') || 'Home';
const item = (r, home, more) => ({ path: r.path, name: r.name, bytes: r.bytes, detail: place(r.path, home), mode: 'trash', ...more });

module.exports = { CLOUD, closed, isProject, isPackage, collect, reader, fresh, originalFirst, place, item, born };
