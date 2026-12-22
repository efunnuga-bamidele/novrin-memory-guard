'use strict';
// Files with exactly the same contents: same size, then same first and last 64 KB, then the same SHA-256 of all of it.
const { originalFirst } = require('./files');

function groupBy(list, key) {
  const m = new Map();
  for (const r of list) { const k = key(r); if (k == null) continue; if (m.has(k)) m.get(k).push(r); else m.set(k, [r]); }
  return [...m].filter(([, l]) => l.length > 1);
}

/** -> [{ hash, files }], the likely original first in each, the most space first overall. */
function find(files, { home, read, progress }) {
  const sizes = groupBy(files, (r) => r.size);
  const total = sizes.reduce((n, [size, l]) => n + size * l.length, 0);
  const sets = [], order = originalFirst(home);
  let done = 0;
  for (const [size, list] of sizes) {
    const start = done;
    const alike = groupBy(list, (r) => { progress(r.name, done / total); return read.edges(r); });
    for (const [, l] of alike) {
      for (const [hash, same] of groupBy(l, (r) => read.full(r, (n) => { done += n; progress(r.name, done / total); }))) sets.push({ hash, files: same.sort(order) });
    }
    done = start + size * list.length;
  }
  return sets.sort((a, b) => (b.files.length - 1) * b.files[0].bytes - (a.files.length - 1) * a.files[0].bytes);
}
module.exports = { find };
