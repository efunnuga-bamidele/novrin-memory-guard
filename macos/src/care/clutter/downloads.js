'use strict';
// What has been sitting in Downloads: its direct children that nothing has touched for 30 days.
const path = require('path');
const policy = require('../policy');
const walk = require('../walk');
const { isProject } = require('./files');
const OLD = 30 * 86400e3;

// The changed time moves when a file is saved, renamed or moved into the folder, even if it keeps an old modified date.
const touched = (st) => Math.max(st.mtimeMs, st.ctimeMs, st.birthtimeMs || 0);

/** The newest change inside a folder, or null when it must stay: it holds a code project or a library, or part of it is unreadable. */
function inside(dir, st, unreadable) {
  let last = touched(st), keep = isProject(dir) || path.basename(dir) === 'node_modules';
  walk.walk(dir, (p, s, d) => {
    if (keep) return false;
    if (d.name === '.git' || (s.isDirectory() && (policy.LIBRARY_PACKAGE.test(d.name) || policy.CLOUD.test(d.name)))) keep = true;
    last = Math.max(last, touched(s));
    return !keep;
  }, (p, e) => { keep = true; unreadable(p, e); });
  return keep ? null : last;
}

/** -> [{ path, name, bytes, date }], largest first */
function find(home, now, { unreadable, progress }) {
  const out = [], list = walk.children(path.join(home, 'Downloads'), unreadable);
  list.forEach((c, i) => {
    progress(c.name, i / list.length);
    const { stat: st } = c;
    if (!(st.isDirectory() || st.isFile()) || walk.dataless(st) || policy.check(c.path, 'trash', home, st.isDirectory()) || now - touched(st) < OLD) return;
    const date = st.isDirectory() ? inside(c.path, st, unreadable) : touched(st);
    if (date == null || now - date < OLD) return;
    const bytes = st.isDirectory() ? walk.size(c.path) : walk.used(st);
    if (bytes) out.push({ path: c.path, name: c.name, bytes, date });
  });
  return out.sort((a, b) => b.bytes - a.bytes);
}
module.exports = { find };
