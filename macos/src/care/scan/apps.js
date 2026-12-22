'use strict';
// Applications: what is installed, the files each app keeps in the Library, and what deleted apps left behind.
// A file is tied to an app only by an exact rule. Whatever cannot be decided is not offered.
const fs = require('fs');
const path = require('path');
const policy = require('../policy');
const { ID_RE } = require('../../core');
const { walk, size, children, used, vault } = require('../walk');
const PRIVATE = 'It can hold bookmarks or saved passwords, so it stays.';

const DAY = 864e5;
/** The Library folders policy.js lets an uninstall take from (its APP_DATA), with a plain name for each. */
const AREAS = { 'Application Support': 'Support files', Preferences: 'Settings', Containers: 'App container', 'Group Containers': 'Shared container',
  'Saved Application State': 'Saved windows', HTTPStorages: 'Web storage', WebKit: 'Web data', LaunchAgents: 'Background item',
  'Application Scripts': 'Scripts', Caches: 'Cache', Logs: 'Logs', Cookies: 'Cookies' };
const BY_NAME = ['Application Support', 'Caches', 'Logs'];
/** Where leftovers are looked for, and the ending each folder adds to the app's id. */
const LEFT = { Containers: '', Preferences: '.plist', 'Saved Application State': '.savedState', HTTPStorages: '(.binarycookies)?', WebKit: '',
  'Application Scripts': '', 'Group Containers': '', LaunchAgents: '.plist' };
/** Folders macOS makes for one app or one maker's apps, by id. */
const SANDBOX = new Set(['Containers', 'Group Containers', 'Application Scripts']);
const SHARED = new Set(['Group Containers', 'Application Scripts']);
const HELPERS = ['Contents/Library/LoginItems', 'Contents/PlugIns', 'Contents/XPCServices'];
const REVERSE_DNS = /^[A-Za-z][A-Za-z0-9-]*(\.[A-Za-z0-9_-]+){2,}$/;
/** Ids that belong to macOS (is.workflow is Shortcuts, org.cups is printing) or to Novrin. */
const SYSTEM = /^(com\.apple|is\.workflow|org\.cups)(\.|$)|novrin/i;
const OWN = /novrin.?memory.?guard|org\.novrin\.memoryguard/i;

const defaultFolders = (home) => ['/Applications', path.join(home, 'Applications')];
const vendor = (id) => id.toLowerCase().split('.').slice(0, 2).join('.');
/** A shared container's or script folder's id without its team or group prefix. */
const bare = (name) => name.replace(/^(?:[A-Z0-9]{4,}\.)?(?:(?:systemgroup|groups?|maccatalyst|iCloud)\.)?/, '');

async function pool(list, n, fn) {
  const out = []; let next = 0;
  await Promise.all(Array.from({ length: Math.min(n, list.length) }, async () => { while (next < list.length) { const i = next++; out[i] = await fn(list[i], i); } }));
  return out;
}

/** A property list as an object; null when it could not be read. */
async function readPlist(run, file, keys) {
  try { const o = JSON.parse(await run('/usr/bin/plutil', ['-convert', 'json', '-o', '-', file])); if (o && typeof o === 'object') return o; } catch { /* below */ }
  // JSON has no dates or raw data, so a plist holding either is refused as a whole: ask for the keys alone.
  const out = {};
  for (const k of keys) { const v = await run('/usr/bin/plutil', ['-extract', k, 'raw', '-o', '-', file]); if (v != null) out[k] = String(v).trim(); }
  return Object.keys(out).length ? out : null;
}
const KEYS = ['CFBundleIdentifier', 'CFBundleName', 'CFBundleShortVersionString', 'CFBundleVersion', 'SUFeedURL'];
const text = (v) => (typeof v === 'string' || typeof v === 'number' ? String(v).trim() || null : null);
/** An iPhone or iPad app on the Mac keeps its Info.plist behind WrappedBundle. */
const infoOf = (bundle) => ['Contents/Info.plist', 'WrappedBundle/Info.plist'].map((f) => path.join(bundle, f)).find((f) => fs.existsSync(f));

/** Every app bundle in the folders and one folder below them.
 * -> { apps: [{ id, name, names, version, build, feed, path, link, skip }], unread: [names], unsure }
 * `skip`: Apple's or Memory Guard's own. `unsure`: something may be installed whose id is not known. */
async function installed(run, folders) {
  const found = []; let unsure = false;
  const fail = () => { unsure = true; };
  const isApp = (c) => /\.app$/i.test(c.name) && (c.stat.isDirectory() || c.stat.isSymbolicLink());
  for (const dir of folders) {
    for (const c of children(dir, fail)) {
      if (isApp(c)) found.push(c);
      else if (c.stat.isDirectory() && !c.name.startsWith('.')) found.push(...children(c.path, fail).filter(isApp));
    }
  }
  const unread = [];
  const apps = await pool(found, 8, async (c) => {
    const name = c.name.replace(/\.app$/i, ''), file = infoOf(c.path);
    if (!file) { unread.push(name); unsure = true; return null; }
    const info = await readPlist(run, file, KEYS), id = info && text(info.CFBundleIdentifier);
    if (!id || !ID_RE.test(id)) { unread.push(name); unsure = true; return null; }
    return { id, name, names: [...new Set([name, text(info.CFBundleName)].filter(Boolean).map((n) => n.toLowerCase()))],
      version: text(info.CFBundleShortVersionString) || text(info.CFBundleVersion), build: text(info.CFBundleVersion), feed: text(info.SUFeedURL),
      path: c.path, link: c.stat.isSymbolicLink(), skip: /^com\.apple\./i.test(id) || OWN.test(id) || OWN.test(c.path) };
  });
  return { apps: apps.filter(Boolean), unread, unsure };
}

/** Ids of the helpers inside the apps: [{ id, app }]; and whether any could not be read. */
async function helpers(run, apps) {
  let unsure = false;
  const files = apps.flatMap((app) => HELPERS.flatMap((d) => children(path.join(app.path, d), () => { unsure = true; })
    .filter((c) => c.stat.isDirectory()).map((c) => ({ app, file: path.join(c.path, 'Contents/Info.plist') })))).filter((x) => fs.existsSync(x.file));
  const list = await pool(files, 8, async ({ app, file }) => {
    const info = await readPlist(run, file, KEYS.slice(0, 1));
    if (!info) unsure = true;
    return { app, id: info && text(info.CFBundleIdentifier) };
  });
  return { list: list.filter((x) => x.id), unsure };
}

/** Whether a Library entry carries this id: `<id>`, `<id>.…`, or with the maker's team id in front:
 * a shared container `<team>.<id>` / `group.<id>`, or a helper's own container `<team>.<id>.…`. */
function carries(name, id, area, fold = (x) => x) {
  const n = fold(name), i = fold(id);
  const own = area === 'Containers' || area === 'Application Scripts' ? fold(name.replace(/^[A-Z0-9]{10}\./, '')) : n;
  return n === i || n.startsWith(`${i}.`) || own === i || own.startsWith(`${i}.`) || (area === 'Group Containers' && fold(bare(name)) === i);
}
const lower = (x) => x.toLowerCase();

/** entry name -> the installed app it belongs to, or null. `known`: [{ id, app }] with every app's own id and
 * its helpers' ids. The longest id wins, so com.foo never gets the files of com.foo.bar. */
function owners(apps, known) {
  const count = new Map();
  for (const a of apps) for (const n of a.names) count.set(n, (count.get(n) || 0) + 1);
  const byName = new Map();
  for (const a of apps) {
    for (const n of a.names) {
      // A folder named after a maker (Google) or a family (Foo, next to Foo Beta) may hold another app's files.
      const shared = apps.some((o) => o !== a && (o.id.toLowerCase().split('.')[1] === n || o.names.some((m) => m.startsWith(`${n} `))));
      if (n.length >= 4 && n !== 'electron' && count.get(n) === 1 && !shared) byName.set(n, a);
    }
  }
  const ids = known.filter((k) => k.id.includes('.'));
  return (name, area) => {
    const hits = ids.filter((k) => carries(name, k.id, area, lower));
    if (hits.length) {
      const longest = Math.max(...hits.map((k) => k.id.length)), best = hits.filter((k) => k.id.length === longest);
      const { app } = best[0];
      return best.every((k) => k.app.id === app.id) && app.id.includes('.') && carries(name, app.id, area) ? app : null;
    }
    return (BY_NAME.includes(area) && byName.get(lower(name))) || null;
  };
}

/** Disk use and the newest change inside; `whole` is false when part of it could not be read. */
function measure(entry) {
  let newest = entry.stat.mtimeMs, whole = true, bytes = used(entry.stat);
  if (entry.stat.isDirectory()) walk(entry.path, (_p, st) => { newest = Math.max(newest, st.mtimeMs); bytes += used(st); }, () => { whole = false; });
  return { newest, whole, bytes };
}

async function lastUsed(run, p) {
  const t = Date.parse(String(await run('/usr/bin/mdls', ['-raw', '-name', 'kMDItemLastUsedDate', p])).trim().replace(/^(\S+) (\S+) ([+-]\d{4})$/, '$1T$2$3'));
  return Number.isFinite(t) ? t : null;
}

async function scan(ctx, { folders = defaultFolders(ctx.home) } = {}) {
  const { home, now, run } = ctx, limits = new Set();
  const noAccess = (what) => limits.add(`${what} could not be read. Allow Full Disk Access for Memory Guard to include it.`);

  ctx.progress('Installed apps', 0);
  const found = await installed(run, folders);
  if (found.unread.length) limits.add(`Left out because their information could not be read: ${found.unread.sort().join(', ')}.`);
  const inside = await helpers(run, found.apps);
  const known = [...found.apps.map((app) => ({ id: app.id, app })), ...inside.list];
  const apps = found.apps.filter((a) => !a.skip && !a.link);

  const entries = [];
  for (const area of Object.keys(AREAS)) {
    for (const c of children(path.join(home, 'Library', area), () => noAccess(`Library › ${area}`))) if (!c.stat.isSymbolicLink() && !c.name.startsWith('.')) entries.push({ ...c, area });
  }

  // --- installed apps and their data -----------------------------------------------------------------
  const ps = await run('/bin/ps', ['-axo', 'comm=']);
  const programs = String(ps || '').split('\n');
  const ownerOf = owners(found.apps, known), data = new Map();
  for (const e of entries) { const app = ownerOf(e.name, e.area); if (app) { if (!data.has(app.id)) data.set(app.id, []); data.get(app.id).push(e); } }
  const uninstall = [], list = [];
  const opened = await pool(apps, 6, (a) => lastUsed(run, a.path));
  apps.forEach((app, i) => {
    ctx.progress(app.name, 0.1 + 0.6 * (i / apps.length));
    const running = ps == null ? null : programs.some((c) => c.startsWith(`${app.path}/`));
    const busy = running ? `Quit ${app.name} first.` : running == null ? 'Memory Guard could not tell whether it is running. Scan again.' : null;
    const twin = found.apps.some((o) => o !== app && o.id === app.id) ? `Another copy of ${app.name} uses this too.` : null;
    const add = (item, blocked) => { uninstall.push({ mode: 'trash', ...item, ...(blocked ? { blocked } : {}), meta: { app: app.id }, quit: path.basename(app.path).replace(/\.app$/i, '') }); return item.bytes; };
    const bytes = add({ path: app.path, name: app.name, bytes: size(app.path, () => limits.add('Parts of some apps could not be read, so they may be larger than shown.')),
      kind: 'App', detail: app.version ? `Version ${app.version}` : undefined }, busy || policy.check(app.path, 'trash', home));
    let dataBytes = 0;
    for (const e of data.get(app.id) || []) {
      if (policy.check(e.path, 'trash', home)) {
        // Shown but kept, so that nobody thinks the uninstall took it.
        if (policy.VAULT.test(bare(e.name))) dataBytes += add({ path: e.path, name: e.name, bytes: size(e.path), kind: 'App data', detail: `${app.name}: ${AREAS[e.area].toLowerCase()}` }, PRIVATE);
        continue;
      }
      dataBytes += add({ path: e.path, name: e.name, bytes: size(e.path, () => noAccess(`Part of Library › ${e.area}`)), kind: 'App data', detail: `${app.name}: ${AREAS[e.area].toLowerCase()}` }, busy || twin || (vault(e.path) ? PRIVATE : null));
    }
    list.push({ id: app.id, name: app.name, version: app.version, path: app.path, bytes, dataBytes, running: !!running, lastUsed: opened[i] });
  });

  // --- what deleted apps left -------------------------------------------------------------------------
  const leftovers = [];
  const ids = known.map((k) => k.id.toLowerCase()), vendors = new Set(ids.map(vendor));
  const candidates = [];
  for (const e of entries) {
    if (!Object.hasOwn(LEFT, e.area)) continue;
    const m = new RegExp(`^(.+?)${LEFT[e.area].replace(/\./g, '\\.')}$`).exec(e.name), id = m && bare(m[1]);
    if (!id || !REVERSE_DNS.test(id) || SYSTEM.test(id) || policy.check(e.path, 'trash', home)) continue;
    const low = id.toLowerCase();
    if (vendors.has(vendor(id)) || ids.some((k) => low.startsWith(k) || k.startsWith(low))) continue;
    candidates.push({ ...e, id });
  }
  const unknown = 'Leftovers were not looked for, because ';
  if (found.unsure || inside.unsure) limits.add(`${unknown}Memory Guard could not read every installed app.`);
  // Spotlight answers "nothing found" when it is switched off, so it must first find something that is always there.
  else if (candidates.length && !String(await run('/usr/bin/mdfind', ["kMDItemCFBundleIdentifier == 'com.apple.finder'"]) || '').trim()) limits.add(`${unknown}Spotlight search is not answering.`);
  else {
    const asked = [...new Set(candidates.map((c) => c.id))], gone = new Set();
    await pool(asked, 6, async (id, i) => {
      ctx.progress(id, 0.7 + 0.2 * (i / asked.length));
      const out = await run('/usr/bin/mdfind', [`kMDItemCFBundleIdentifier == '${id}' || kMDItemCFBundleIdentifier == '${vendor(id)}.*'c`]);
      if (out == null) limits.add('Some possible leftovers were left out, because Spotlight search did not answer.');
      else if (!out.trim()) gone.add(id);
    });
    // A shared folder can carry a name unlike its app's, so every installed app is asked which ones it uses.
    const shared = candidates.some((c) => SHARED.has(c.area) && gone.has(c.id))
      ? await pool(found.apps, 6, (a) => run('/usr/bin/codesign', ['-d', '--entitlements', '-', '--xml', a.path])) : [];
    if (shared.includes(null)) limits.add('Shared folders of deleted apps were left out, because Memory Guard could not see which ones your apps use.');
    for (const c of candidates.filter((x) => gone.has(x.id))) {
      if (SHARED.has(c.area) && shared.some((s) => s == null || s.includes(`>${c.name}<`))) continue;
      if (c.area === 'LaunchAgents' && !(await orphanAgent(run, c.path))) continue;
      const m = measure(c);
      const box = SANDBOX.has(c.area), recent = now - m.newest < 30 * DAY;
      if (!m.whole) { noAccess(`Part of Library › ${c.area}`); continue; }
      if (recent && !box) continue; // a settings file can belong to a tool that is no app; a sandbox folder cannot
      if (vault(c.path)) continue;
      const note = recent ? ' · used in the last 30 days, so check that the app is gone' : '';
      leftovers.push({ path: c.path, name: c.id, bytes: m.bytes, mode: 'trash', kind: AREAS[c.area], detail: `${AREAS[c.area]} · ${c.name}${note}`, date: m.newest });
    }
  }
  ctx.progress('Applications', 1);
  return { groups: [
    { id: 'uninstall', title: 'Uninstall apps', note: 'Apps and the files they keep in your Library. They go to the Trash.', items: uninstall },
    { id: 'leftovers', title: 'Leftovers', note: 'Settings and data of apps that are no longer installed. They go to the Trash, so you can put them back.', items: leftovers },
  ], limits: [...limits], data: { apps: list } };
}

/** A background item may be a person's own script or a command-line service: only one whose program is gone is left over. */
async function orphanAgent(run, file) {
  const o = await readPlist(run, file, []);
  const program = o && (text(o.Program) || (Array.isArray(o.ProgramArguments) && text(o.ProgramArguments[0])));
  if (!program || !path.isAbsolute(program)) return false;
  try { fs.lstatSync(program); return false; } catch (e) { return e.code === 'ENOENT'; }
}

module.exports = { scan, installed, defaultFolders, pool, AREAS };
