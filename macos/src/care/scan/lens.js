'use strict';
// Space Lens: how much of the disk each folder in the home folder uses, as a tree small enough to draw.
const fs = require('fs');
const path = require('path');
const cloud = require('../cloud');
const policy = require('../policy');
const { used, children } = require('../walk');

/** Per folder the `wide` largest entries of at least `min` bytes are kept, `deep` levels down, `nodes` in all. */
const LIMITS = { wide: 40, deep: 5, min: 1e6, nodes: 6000 };
const UNREAD = 'Memory Guard could not look inside, so it stays where it is.';
const HOLDS_LIBRARY = 'There is a photo or media library, or a cloud folder, inside.';
const IN_LIBRARY = 'Apps keep their data here. Use Junk Cleanup or Applications for this folder.';
const AN_APP = 'Use Applications to uninstall this.';

/** The tree under `home`: { path, name, bytes, dir, children, rest, restCount }. `rest` is what a folder holds
 * besides its listed children. `unread`: the folder could not be opened. `partial`: something below it could not.
 * `libraries` holds the nodes with a photo or media library, or a cloud folder, somewhere inside. */
function grow(home, { progress = () => {}, unreadable = () => {}, limits = LIMITS } = {}) {
  const top = fs.lstatSync(home), seen = new Set(), libraries = new Set();
  function folder(at, name, st, depth) {
    progress(at);
    const node = { path: at, name, bytes: used(st), dir: true, children: [], rest: 0, restCount: 0 };
    const list = children(at, (p) => { if (p === at) node.unread = true; else node.partial = true; unreadable(p); });
    const kept = [];
    for (const c of list) {
      if (c.stat.dev !== top.dev) continue;
      let n;
      if (c.stat.isDirectory()) {
        n = folder(c.path, c.name, c.stat, depth + 1);
        if (n.unread || n.partial) node.partial = true;
        if (libraries.has(n) || policy.LIBRARY_PACKAGE.test(c.name) || policy.CLOUD.test(c.name)) libraries.add(node);
      } else {
        const linked = c.stat.isFile() && c.stat.nlink > 1;
        n = { path: c.path, name: c.name, bytes: linked && seen.has(c.stat.ino) ? 0 : used(c.stat), dir: false, children: [], rest: 0, restCount: 0 };
        if (linked) seen.add(c.stat.ino);
      }
      node.bytes += n.bytes;
      if (depth < limits.deep && (n.bytes >= limits.min || n.unread)) kept.push(n); else node.restCount++;
    }
    kept.sort((a, b) => b.bytes - a.bytes || (a.name < b.name ? -1 : 1));
    node.children = kept.slice(0, limits.wide);
    node.restCount += kept.length - node.children.length;
    node.rest = node.bytes - node.children.reduce((sum, n) => sum + n.bytes, 0);
    return node;
  }
  return { tree: cap(folder(home, 'Home', top, 0), limits.nodes), libraries };
}

/** Every node below `tree`, parents before their children. */
function below(tree) {
  const out = [], queue = [[tree, 0]];
  for (let i = 0; i < queue.length; i++) {
    const [n, depth] = queue[i];
    if (depth) out.push({ node: n, depth });
    for (const c of n.children) queue.push([c, depth + 1]);
  }
  return out;
}

/** Keeps the `max` largest nodes; the others join their folder's remainder. A folder is never smaller than
 * what is in it, so with the higher one first on a tie no kept node loses its folder. */
function cap(tree, max) {
  const all = below(tree);
  if (all.length + 1 <= max) return tree;
  const keep = new Set(all.sort((a, b) => b.node.bytes - a.node.bytes || a.depth - b.depth).slice(0, max - 1).map((x) => x.node));
  for (const n of [tree, ...keep]) {
    const gone = n.children.filter((c) => !keep.has(c));
    if (!gone.length) continue;
    n.children = n.children.filter((c) => keep.has(c));
    n.rest += gone.reduce((sum, c) => sum + c.bytes, 0);
    n.restCount += gone.length;
  }
  return tree;
}

async function scan(ctx) {
  const { home } = ctx, areas = new Map(); // top-level name -> true when all of it is unreadable
  const unreadable = (p) => {
    const rel = p === home ? '' : p.slice(home.length + 1), area = rel.split('/')[0];
    areas.set(area, areas.get(area) || rel === area);
  };
  const { tree, libraries } = grow(home, { progress: (p) => ctx.progress(p), unreadable });
  const items = below(tree).map(({ node }) => ({
    path: node.path, name: node.name, bytes: node.bytes, mode: 'trash', selected: false,
    blocked: (/^Library\//i.test(node.path.slice(home.length + 1)) && IN_LIBRARY) || (/^Applications\//i.test(node.path.slice(home.length + 1)) && AN_APP) || policy.check(node.path, 'trash', home, node.dir) || (node.unread && UNREAD) || (libraries.has(node) && HOLDS_LIBRARY) || undefined,
  }));
  const limits = [...areas].map(([area, whole]) => `${!area ? 'Your home folder could not be read' : whole ? `${area} could not be read` : `Some of ${area} could not be read`}, so its size is not fully counted. Full Disk Access may let Memory Guard read it.`);
  for (const d of await cloud.synced(ctx.run, home)) limits.push(`${path.basename(d)} is only shown, because iCloud keeps it in step with your other devices.`);
  const disk = fs.statfsSync(home);
  return { groups: [{ id: 'tree', title: 'Files and folders', items }], limits,
    data: { tree, disk: { total: disk.blocks * disk.bsize, free: disk.bavail * disk.bsize } } };
}

module.exports = { scan, grow, cap, below, LIMITS };
