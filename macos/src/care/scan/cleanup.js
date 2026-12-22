'use strict';
// Junk Cleanup: caches, logs, developer leftovers, Mail's attachment copies and the Trash. Only reads.
const fs = require('fs');
const path = require('path');
const policy = require('../policy');
const { walk, size, children } = require('../walk');

const DAY = 24 * 3600e3;
/** Folders of ~/Library/Caches that hold downloads or builds, slow to get back. Lower case. */
const DEV_CACHES = new Set(['homebrew', 'electron', 'electron-builder', 'ms-playwright', 'ms-playwright-go', 'pip', 'cocoapods', 'yarn',
  'go-build', 'puppeteer', 'cypress', 'node-gyp', 'pnpm', 'pypoetry', 'org.swift.swiftpm']);
const DEV_ROOTS = [
  { dir: 'Library/Developer/Xcode/DerivedData', what: 'The Xcode build folder', detail: 'Xcode build files', name: (n) => n.replace(/-[a-z]{28}$/, '') },
  { dir: 'Library/Developer/Xcode/iOS DeviceSupport', what: 'The Xcode device support folder', detail: 'Xcode files for a connected device', name: (n) => n },
  { dir: 'Library/Developer/CoreSimulator/Caches', what: 'The simulator cache folder', detail: 'Simulator cache', name: (n) => `Simulator ${n}` },
  { dir: '.npm/_cacache', what: 'The npm cache folder', detail: 'npm downloads', name: (n) => `npm ${n}` },
  { dir: '.gradle/caches', what: 'The Gradle cache folder', detail: 'Gradle downloads', name: (n) => `Gradle ${n}` },
];
const BROWSER_NAMES = { 'Google/Chrome': 'Google Chrome', 'BraveSoftware/Brave-Browser': 'Brave Browser', 'Arc/User Data': 'Arc' };
const PROFILE = /^(Default|Profile \d+|Guest Profile)$/;
const CACHE_NAMES = { Cache: 'web files', 'Code Cache': 'page scripts', GPUCache: 'graphics', CachedData: 'saved data',
  DawnGraphiteCache: 'graphics (Graphite)', DawnWebGPUCache: 'graphics (WebGPU)' };
/** Cache folders named after a maker whose name is not in its app's bundle id. */
const MAKERS = { bravesoftware: 'com.brave.browser' };
const CLUTTER = new Set(['.DS_Store', '.localized']);

/** What is running: { names, bundles }, names in lower case (every .app a program is inside, and the program
 * itself); null when ps did not answer. */
async function processes(ctx) {
  const text = await ctx.run('/bin/ps', ['-axo', 'comm=']);
  if (text == null) return null;
  const names = new Set(), bundles = new Set();
  for (const line of text.split('\n')) {
    const comm = line.trim(); if (!comm) continue;
    names.add(path.basename(comm).replace(/\.app$/, '').toLowerCase());
    for (const m of comm.matchAll(/\.app(?=\/|$)/g)) {
      const b = comm.slice(0, m.index + 4);
      bundles.add(b); names.add(path.basename(b, '.app').toLowerCase());
    }
  }
  return { names, bundles };
}

/** Reads folders for one scan and keeps the sentences about those it could not read. */
function reader() {
  const limits = new Set();
  /** `what` names the area; `many` picks "them" over "it". The group remembers it, so it is never called empty. */
  function failed(group, what, many, e) {
    const denied = e.code === 'EPERM' || e.code === 'EACCES';
    const text = `${what} could not be read.${denied ? ` Give Memory Guard Full Disk Access to include ${many ? 'them' : 'it'}.` : ''}`;
    limits.add(text);
    group.unread = true;
    if (!group.note.includes(text)) group.note = `${group.note} ${text}`.trim();
  }
  /** The children of `dir`, or [] when it is missing, unreadable or reached through a link (the service would refuse it). */
  function list(group, dir, what, many = false) {
    try {
      if (fs.realpathSync(dir) !== dir) { limits.add(`${what} ${many ? 'are' : 'is'} kept somewhere else through a link, so ${many ? 'they were' : 'it was'} left alone.`); group.unread = true; return []; }
    } catch (e) { if (e.code !== 'ENOENT') failed(group, what, many, e); return []; }
    return children(dir, (_p, e) => failed(group, what, many, e)).filter((c) => !CLUTTER.has(c.name));
  }
  return { limits, failed, list };
}

/** The Chromium profiles on this Mac: [{ dir, browser, label }]. */
function profiles(read, group, home) {
  const out = [];
  for (const b of policy.CHROMIUM) {
    const browser = BROWSER_NAMES[b] || b;
    for (const c of read.list(group, path.join(home, 'Library/Application Support', b), `The ${browser} folder`)) {
      if (c.stat.isDirectory() && PROFILE.test(c.name)) out.push({ dir: c.path, browser, label: c.name === 'Default' ? browser : `${browser} (${c.name})` });
    }
  }
  return out;
}

async function bundleIds(ctx, bundles) {
  const ids = new Map(), todo = [...bundles];
  await Promise.all(Array.from({ length: 8 }, async () => {
    while (todo.length) {
      const b = todo.pop();
      const id = await ctx.run('/usr/bin/plutil', ['-extract', 'CFBundleIdentifier', 'raw', path.join(b, 'Contents', 'Info.plist')]);
      if (id && /^[\w.-]+$/.test(id.trim())) ids.set(b, id.trim().toLowerCase());
    }
  }));
  return ids;
}

/** Names cache folders after their apps, and tells whether that app is open. */
async function appNames(ctx, running, folders) {
  const installed = folders.flatMap((d) => children(d)).filter((c) => /\.app$/i.test(c.name)).map((c) => c.path);
  const open = running ? [...running.bundles].filter((b) => !b.startsWith('/System/')) : [];
  const ids = await bundleIds(ctx, new Set([...installed, ...open]));
  const byId = new Map(installed.filter((b) => ids.has(b)).map((b) => [ids.get(b), path.basename(b, path.extname(b))]));
  const openIds = [...new Set(open.map((b) => ids.get(b)).filter(Boolean))];
  const key = (folder) => folder.replace(/^[A-Z0-9]{10}\./, '').toLowerCase(); // a team id in front of a bundle id
  return {
    name(folder) {
      const parts = key(folder).split('.');
      for (let n = parts.length; n > 1; n--) { const hit = byId.get(parts.slice(0, n).join('.')); if (hit) return hit; }
      return folder;
    },
    open(folder) {
      if (!running) return false;
      const k = key(folder);
      return running.names.has(k) || openIds.some((id) => id === k || k.startsWith(`${id}.`) || id.startsWith(`${k}.`) || id === MAKERS[k]
        || id.split('.').slice(1).includes(k)); // "Google" belongs to com.google.chrome
    },
  };
}

/** `apps`: the folders that hold installed apps (tests pass their own). */
async function scan(ctx, { apps = ['/Applications', '/Applications/Utilities', '/System/Applications', path.join(ctx.home, 'Applications')] } = {}) {
  const { home } = ctx, at = (rel) => path.join(home, rel), read = reader();
  const group = (id, title, note) => ({ id, title, note, items: [] });
  const caches = group('caches', 'App caches', 'Files that apps keep to start faster. Apps make them again when they need them.');
  const browser = group('browser', 'Browser caches', 'Copies of web pages and pictures. Sites may load a little slower the first time.');
  const logs = group('logs', 'Logs', 'Notes that apps write about what they did. Logs from the last day are not ticked.');
  const dev = group('dev', 'Developer leftovers', 'Downloads and build files from developer tools. They are downloaded or built again when needed.');
  const mail = group('mail', 'Mail attachment copies', 'Copies made when you opened an attachment in Mail. The originals stay in your messages.');
  const trash = group('trash', 'Trash', 'Things you already threw away. Removing them here is permanent.');

  /** Measures a child and lists it. Returns the item, or null when there is nothing to offer. */
  function add(g, c, what, { name = c.name, mode = 'delete', keepEmpty = false, select = false, ...rest }) {
    const no = policy.check(c.path, mode, home);
    if (!keepEmpty && (no || c.stat.isSymbolicLink())) return null;
    let whole = true, topless = false;
    const bytes = size(c.path, (p, e) => { whole = false; if (p === c.path) topless = true; read.failed(g, what, true, e); });
    if (!keepEmpty && (topless || (whole && !bytes))) return null; // unreadable (said in limits), or empty
    const item = { path: c.path, name, bytes, mode, selected: select && whole && !no, ...rest };
    if (no) item.blocked = no;
    g.items.push(item);
    return item;
  }

  ctx.progress('Looking at your apps', 0);
  const running = await processes(ctx);
  if (!running) read.limits.add('Memory Guard could not see which apps are open, so no app or browser caches are ticked.');
  const app = await appNames(ctx, running, apps);
  const owned = (folder) => {
    if (/^com\.apple\./i.test(folder)) return { detail: 'macOS cache' };
    if (app.open(folder)) return { detail: 'Open now: quit it first for a full clean' };
    const name = app.name(folder);
    return { select: !!running, ...(name === folder ? {} : { quit: name }) }; // asked again when it is removed
  };

  for (const c of read.list(caches, at('Library/Caches'), 'The app caches folder')) {
    ctx.progress(c.name, 0.1);
    if (DEV_CACHES.has(c.name.toLowerCase())) add(dev, c, 'Some developer caches', { detail: 'Developer downloads' });
    else add(caches, c, 'Some app caches', { name: app.name(c.name), ...owned(c.name) });
  }
  for (const box of read.list(caches, at('Library/Containers'), 'The app containers folder')) {
    if (!box.stat.isDirectory()) continue;
    ctx.progress(box.name, 0.35);
    const inside = read.list(caches, path.join(box.path, 'Data/Library/Caches'), 'Some app caches', true);
    const name = app.name(box.name);
    for (const c of inside) add(caches, c, 'Some app caches', { name: inside.length > 1 ? `${name} (${c.name})` : name, ...owned(box.name) });
  }

  // Apps built on Chromium keep web caches beside their settings: Application Support/<App>/Cache.
  for (const box of read.list(caches, at('Library/Application Support'), 'The app data folder')) {
    if (!box.stat.isDirectory()) continue;
    for (const kind of policy.CACHE_DIRS) {
      const p = path.join(box.path, kind);
      let stat; try { stat = fs.lstatSync(p); } catch { continue; }
      if (stat.isDirectory()) add(caches, { path: p, name: kind, stat }, 'Some app caches', { name: `${app.name(box.name)}: ${CACHE_NAMES[kind] || kind}`, ...owned(box.name) });
    }
  }

  for (const p of profiles(read, browser, home)) {
    ctx.progress(p.label, 0.5);
    const open = !!running && running.names.has(p.browser.toLowerCase());
    for (const c of read.list(browser, p.dir, `The ${p.label} profile`)) {
      if (policy.CACHE_DIRS.includes(c.name)) {
        add(browser, c, 'Some browser caches', { name: `${p.label}: ${CACHE_NAMES[c.name] || c.name}`, select: !!running && !open, ...(open ? {} : { quit: p.browser }),
          ...(open ? { detail: 'Open now: quit it first for a full clean' } : {}) });
      }
    }
  }

  for (const c of read.list(logs, at('Library/Logs'), 'The logs folder')) {
    ctx.progress(c.name, 0.6);
    let newest = c.stat.mtimeMs;
    walk(c.path, (_p, st) => { newest = Math.max(newest, st.mtimeMs); });
    const old = ctx.now - newest > DAY;
    add(logs, c, 'Some logs', { name: app.name(c.name), date: newest, select: old, ...(old ? {} : { detail: 'Used in the last day' }) });
  }

  for (const root of DEV_ROOTS) {
    for (const c of read.list(dev, at(root.dir), root.what)) {
      ctx.progress(c.name, 0.7);
      add(dev, c, 'Some developer files', { name: root.name(c.name), detail: root.detail });
    }
  }

  for (const c of read.list(mail, at(policy.MAIL_COPIES), "Mail's attachment folder")) {
    ctx.progress('Mail attachment copies', 0.85);
    const files = c.stat.isDirectory() ? children(c.path).filter((f) => !CLUTTER.has(f.name)) : []; // one folder for each attachment
    const name = files.length ? files[0].name + (files.length > 1 ? ` and ${files.length - 1} more` : '') : c.name;
    add(mail, c, 'Some Mail attachment copies', { name, mode: 'trash', date: c.stat.mtimeMs });
  }

  // Everything in the Trash is listed, even what cannot be removed: it must not look empty when it is not.
  for (const c of read.list(trash, at('.Trash'), 'The Trash')) {
    ctx.progress(c.name, 0.9);
    add(trash, c, 'Some things in the Trash', { keepEmpty: true, detail: 'In the Trash' });
  }
  ctx.progress('Done', 1);
  return { groups: [caches, browser, logs, dev, mail, trash], limits: [...read.limits] };
}

module.exports = { scan, processes, reader, profiles };
