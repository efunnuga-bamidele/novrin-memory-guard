'use strict';
// Photos that look nearly the same and were taken close together, by a 64-bit difference hash of a 9 x 8 grey thumbnail.
const IMAGE = /\.(jpe?g|png|heic|heif|tiff?|webp)$/i;
const MIN = 50e3, MAX = 80e6, CAP = 4000, AT_ONCE = 8, APART = 6, HOUR = 3600e3;
// A thumbnail needs this many sideways steps of this size; with fewer, its hash is only noise.
const STEP = 3, STEPS = 16;

const wanted = (name, size) => size >= MIN && size <= MAX && IMAGE.test(name);
/** The closest thing to when a photo was taken without opening it: editing a file moves only its modified time. */
const taken = (r) => Math.min(r.born, r.mtime);

/** [high, low] 32-bit halves, or null for a thumbnail too plain to compare. */
function hash(grey) {
  const h = [0, 0];
  let steps = 0;
  for (let y = 0; y < 8; y++) for (let x = 0; x < 8; x++) {
    const d = grey[y * 9 + x] - grey[y * 9 + x + 1];
    if (Math.abs(d) >= STEP) steps++;
    if (d > 0) h[y >> 2] |= 1 << ((y & 3) * 8 + x);
  }
  return steps >= STEPS ? h : null;
}
function ones(n) { let c = 0; for (; n; n &= n - 1) c++; return c; }
const distance = (a, b) => ones(a[0] ^ b[0]) + ones(a[1] ^ b[1]);

/** photos: [{ hash, time }]. Every photo in a set is alike and close in time to every other, so sets cannot chain. */
function group(photos) {
  const sets = [];
  let open = 0;
  for (const p of [...photos].sort((a, b) => a.time - b.time)) {
    while (open < sets.length && p.time - sets[open][0].time > HOUR) open++;
    let set = null;
    for (let i = open; i < sets.length && !set; i++) if (sets[i].every((q) => distance(p.hash, q.hash) <= APART)) set = sets[i];
    if (set) set.push(p); else sets.push([p]);
  }
  return sets.filter((s) => s.length > 1);
}

/** One of each group of byte-identical files; those belong to the duplicates. */
function distinct(list, known, read) {
  const seen = new Set();
  return list.filter((r) => {
    if (!list.some((o) => o !== r && o.size === r.size)) return true;
    const h = known.get(r.path) || read.full(r);
    if (!h || seen.has(h)) return false;
    seen.add(h); return true;
  });
}

/** -> { sets: [[file]], failed: how many pictures gave no thumbnail, skipped: how many were over the cap } */
async function find(files, { thumb, known, read, fresh, progress }) {
  const newest = [...files].sort((a, b) => taken(b) - taken(a)), list = newest.slice(0, CAP), photos = [];
  let next = 0, failed = 0;
  async function lane() {
    while (next < list.length) {
      const r = list[next++];
      progress(r.name, next / list.length);
      const grey = fresh(r) ? await thumb(r.path).catch(() => null) : null;
      if (!grey || grey.length !== 72) { if (fresh(r)) failed++; continue; }
      const h = hash(grey);
      if (h) photos.push({ hash: h, time: taken(r), file: r });
    }
  }
  await Promise.all(Array.from({ length: AT_ONCE }, lane));
  const sets = group(photos).map((s) => distinct(s.map((p) => p.file).sort((a, b) => b.size - a.size || taken(a) - taken(b)), known, read));
  return { sets: sets.filter((s) => s.length > 1), failed, skipped: newest.length - list.length };
}
module.exports = { find, group, hash, wanted, taken, CAP };
