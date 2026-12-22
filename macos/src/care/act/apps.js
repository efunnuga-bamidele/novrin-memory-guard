'use strict';
// Looking for newer versions, only when the person asks. Memory Guard never downloads or installs an update:
// it says what is available, and the app, the App Store or Homebrew does the updating.
const fs = require('fs');
const path = require('path');
const { installed, defaultFolders, pool } = require('../scan/apps');

const CAP = 2 << 20, WAIT = 10000, HOPS = 5, AT_ONCE = 4;
const BREW = ['/opt/homebrew/bin/brew', '/usr/local/bin/brew'];
const TOKEN = /^[a-z0-9][a-z0-9@+._-]*(\/[a-z0-9][a-z0-9@+._-]*){0,2}$/;

// --- versions ---------------------------------------------------------------------------------------
/** "1.2.3 (456)" -> { nums: ['1','2','3'], pre: null, build: '456' }; null when it does not start with a number. */
function parts(v) {
  const m = /^v?(\d{1,40}(?:\.\d{1,40}){0,9})(.{0,60})$/i.exec(String(v == null ? '' : v).trim());
  if (!m) return null;
  const build = /\((\d{1,40})\)$/.exec(m[2]), rest = (build ? m[2].slice(0, build.index) : m[2]).trim();
  const pre = /^[-. ]?(dev|alpha|a|beta|b|pre|rc)(?![a-z])[-. ]?(\d{0,40})/i.exec(rest);
  const RANK = { dev: 0, alpha: 1, a: 1, beta: 2, b: 2, pre: 3, rc: 4 };
  return { nums: m[1].split('.'), pre: pre ? [String(RANK[pre[1].toLowerCase()]), pre[2] || '0'] : null, build: build && build[1] };
}
function number(a, b) { // digits only, of any length
  const x = a.replace(/^0+/, ''), y = b.replace(/^0+/, '');
  return x.length - y.length || (x < y ? -1 : x > y ? 1 : 0);
}
/** > 0 when a is newer than b. 0 when equal, or when either cannot be read as a version. */
function compare(a, b) {
  const x = parts(a), y = parts(b);
  if (!x || !y) return 0;
  for (let i = 0; i < Math.max(x.nums.length, y.nums.length); i++) { const d = number(x.nums[i] || '0', y.nums[i] || '0'); if (d) return Math.sign(d); }
  if (x.pre || y.pre) {
    if (!x.pre) return 1;
    if (!y.pre) return -1;
    const d = number(x.pre[0], y.pre[0]) || number(x.pre[1], y.pre[1]); if (d) return Math.sign(d);
  }
  return x.build && y.build ? Math.sign(number(x.build, y.build)) : 0;
}

// --- appcasts ---------------------------------------------------------------------------------------
const ENTITY = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'" };
const decode = (s) => s.replace(/&(#x[0-9a-f]{1,6}|#\d{1,7}|[a-z]{2,4});/gi, (all, e) => {
  if (e[0] !== '#') return ENTITY[e] || all;
  const n = /^#x/i.test(e) ? parseInt(e.slice(2), 16) : parseInt(e.slice(1), 10);
  return n > 0 && n <= 0x10ffff ? String.fromCodePoint(n) : all;
});
/** A small strict XML reader, one pass over the text. Calls open(name, attrs), text(string), close(name).
 * false when the text is not well formed or declares a document type (so no entities are ever expanded). */
function readXml(xml, { open, text, close }) {
  const stack = []; let i = 0, roots = 0;
  while (i < xml.length) {
    const lt = xml.indexOf('<', i), chars = xml.slice(i, lt < 0 ? xml.length : lt);
    if (stack.length) text(decode(chars)); else if (chars.replace(/^\uFEFF/, '').trim()) return false;
    if (lt < 0) break;
    const skip = [['<!--', '-->'], ['<![CDATA[', ']]>'], ['<?', '?>']].find(([s]) => xml.startsWith(s, lt));
    if (skip) {
      const end = xml.indexOf(skip[1], lt + skip[0].length);
      if (end < 0) return false;
      if (skip[1] === ']]>') { if (!stack.length) return false; text(xml.slice(lt + 9, end)); }
      i = end + skip[1].length; continue;
    }
    const shut = /<\/([\w:.-]+)\s*>/y; shut.lastIndex = lt;
    const c = shut.exec(xml);
    if (c) { if (stack.pop() !== c[1]) return false; close(c[1]); i = shut.lastIndex; continue; }
    const head = /<([A-Za-z_][\w:.-]*)/y; head.lastIndex = lt;
    const h = head.exec(xml);
    if (!h || (!stack.length && roots++) || stack.length > 60) return false;
    const attr = /\s+([A-Za-z_][\w:.-]*)\s*=\s*(?:"([^"<]*)"|'([^'<]*)')/y, attrs = new Map(); let at = head.lastIndex;
    for (;;) { attr.lastIndex = at; const a = attr.exec(xml); if (!a) break; attrs.set(a[1], decode(a[2] != null ? a[2] : a[3])); at = attr.lastIndex; }
    const tail = /\s*(\/?)>/y; tail.lastIndex = at;
    const t = tail.exec(xml);
    if (!t) return false;
    open(h[1], attrs); i = tail.lastIndex;
    if (t[1]) close(h[1]); else stack.push(h[1]);
  }
  return roots === 1 && !stack.length;
}

const VERSION = /^[0-9A-Za-z][\w .()+,-]{0,63}$/;
const S = 'sparkle:';
const FIELDS = ['version', 'shortVersionString', 'minimumSystemVersion', 'maximumSystemVersion', 'channel'].map((n) => S + n);
/** The newest release an appcast offers this Mac: { build, short }; { none: true } when it offers nothing
 * suitable; null when the text is not a readable appcast. */
function newest(xml, macos) {
  const items = [], trail = []; let item = null, field = null;
  const good = readXml(String(xml), {
    open(name, attrs) {
      if (name === 'item' && trail.join('/') === 'rss/channel') items.push(item = {});
      else if (item && trail.length === 3) {
        if (FIELDS.includes(name)) { field = name; item[name] = ''; }
        else if (name === 'enclosure') {
          for (const k of FIELDS.slice(0, 2)) if (attrs.has(k) && !item[k]) item[k] = attrs.get(k);
          item.os = attrs.get(`${S}os`);
        }
      }
      trail.push(name);
    },
    text(s) { if (field && trail.length === 4 && item[field].length < 200) item[field] += s; },
    close(name) { trail.pop(); if (name === field) field = null; if (name === 'item' && trail.length === 2) item = null; },
  });
  if (!good || trail.length || !/<rss[\s>]/.test(xml)) return null;
  const get = (x, n) => (x[S + n] || '').trim();
  const fits = items.filter((x) => {
    const min = get(x, 'minimumSystemVersion'), max = get(x, 'maximumSystemVersion');
    if (get(x, 'channel') || (x.os && !/^(macos|osx)$/i.test(x.os))) return false;
    if ((min && (!parts(macos) || !parts(min) || compare(min, macos) > 0)) || (max && compare(macos, max) > 0)) return false;
    return VERSION.test(get(x, 'version')) && !!parts(get(x, 'version'));
  }).map((x) => ({ build: get(x, 'version'), short: VERSION.test(get(x, 'shortVersionString')) ? get(x, 'shortVersionString') : null }));
  return fits.length ? fits.reduce((a, b) => (compare(b.build, a.build) > 0 ? b : a)) : { none: true };
}

// --- the network ------------------------------------------------------------------------------------
/** The URL when it is https to a named public host; else null. Addresses written as numbers are refused. */
function safeUrl(raw, base) {
  let u;
  try { u = new URL(raw, base); } catch { return null; }
  const host = u.hostname.replace(/\.$/, '').toLowerCase();
  if (u.protocol !== 'https:' || u.username || u.password || !host.includes('.')) return null;
  if (/^[\d.]+$/.test(host) || host.startsWith('[') || /\.(localhost|local|internal|lan|home\.arpa)$/.test(host)) return null;
  return u;
}
/** The text at an https address, or null: 10 seconds and 2 MB at most, every redirect checked like the first address. */
async function fetchText(raw, fetch, wait = WAIT) {
  let u = safeUrl(raw);
  const stop = new AbortController(); let timer;
  const late = new Promise((res) => { timer = setTimeout(() => { stop.abort(); res(null); }, wait); });
  const get = async () => {
    for (let hop = 0; u && hop <= HOPS; hop++) {
      const r = await fetch(u.href, { redirect: 'manual', credentials: 'omit', signal: stop.signal, headers: { 'User-Agent': 'AppUpdateCheck/1.0' } });
      if (r.status >= 300 && r.status < 400) { const to = r.headers.get('location'); u = to ? safeUrl(to, u) : null; continue; }
      if (r.status !== 200 || !r.body || Number(r.headers.get('content-length')) > CAP) return null;
      const chunks = []; let total = 0;
      for await (const c of r.body) { total += c.length; if (total > CAP) return null; chunks.push(c); }
      return Buffer.concat(chunks).toString('utf8');
    }
    return null;
  };
  try { return await Promise.race([get().catch(() => null), late]); } finally { clearTimeout(timer); stop.abort(); }
}

// --- the three places a newer version can be found ----------------------------------------------------
/** Each returns an update, { current: true }, or null when it could not be checked. */
async function fromFeed(app, macos, fetch) {
  const xml = app.build && safeUrl(app.feed) ? await fetchText(app.feed, fetch) : null, top = xml && newest(xml, macos);
  if (!top || !parts(app.build)) return null;
  if (top.none || compare(top.build, app.build) <= 0) return { current: true };
  const to = top.short || top.build, same = to === app.version;
  return { name: app.name, id: app.id, from: same ? `${app.version} (${app.build})` : app.version, to: same ? `${to} (${top.build})` : to, how: 'app' };
}
async function fromStore(app, macos, fetch) {
  const raw = await fetchText(`https://itunes.apple.com/lookup?bundleId=${encodeURIComponent(app.id)}&entity=desktopSoftware`, fetch);
  let r = null;
  try { r = JSON.parse(raw).results.find((x) => x.bundleId === app.id && x.kind === 'mac-software'); } catch { /* not an answer */ }
  if (!r || typeof r.version !== 'string' || !VERSION.test(r.version) || !parts(r.version) || !parts(app.version)) return null;
  if (compare(r.version, app.version) <= 0 || (r.minimumOsVersion && !(parts(macos) && compare(r.minimumOsVersion, macos) <= 0))) return { current: true };
  return { name: app.name, id: app.id, from: app.version, to: r.version, how: 'store' };
}
/** Outdated Homebrew casks: [{ token, from, to }]; null when Homebrew did not answer. */
async function fromBrew(brew, run) {
  try {
    const { casks } = JSON.parse(await run(brew, ['outdated', '--cask', '--json=v2'], 60000));
    return casks.map((c) => ({ token: String(c.name), from: String([c.installed_versions].flat().pop() || '').split(',')[0], to: String(c.current_version || '').split(',')[0] }))
      .filter((c) => TOKEN.test(c.token) && VERSION.test(c.from) && VERSION.test(c.to));
  } catch { return null; }
}

/** -> { ok, updates: [{ name, id, from, to, how: 'app'|'store'|'brew', command? }], checked, unchecked }.
 * `unchecked` counts apps with no way to check and those whose check failed; neither is called up to date. */
async function checkUpdates(_arg, { home, run, fetch = globalThis.fetch, folders = defaultFolders(home), brews = BREW }) {
  const apps = (await installed(run, folders)).apps.filter((a) => !a.skip);
  const macos = String(await run('/usr/bin/sw_vers', ['-productVersion']) || '').trim();
  const isStore = (a) => fs.existsSync(path.join(a.path, 'Contents/_MASReceipt/receipt'));
  const asked = apps.map((app) => ({ app, how: isStore(app) ? fromStore : safeUrl(app.feed) ? fromFeed : null })).filter((x) => x.how);
  const answers = await pool(asked, AT_ONCE, ({ app, how }) => how(app, macos, fetch));
  const checked = new Set(asked.filter((_x, i) => answers[i]).map((x) => x.app));
  const updates = answers.filter((a) => a && a.how);

  const brew = brews.find((b) => fs.existsSync(b)), casks = brew ? await fromBrew(brew, run) : [];
  for (const c of casks || []) {
    const token = c.token.split('/').pop(), app = apps.find((a) => a.names.some((n) => n.replace(/\s+/g, '-') === token));
    // The app's own feed knows better than Homebrew's record, which stays old when an app updates itself.
    if (app && (checked.has(app) || compare(app.version, c.to) >= 0)) { checked.add(app); continue; }
    if (app) checked.add(app);
    updates.push({ name: app ? app.name : c.token, id: app ? app.id : null, from: (app && app.version) || c.from, to: c.to, how: 'brew', command: `brew upgrade --cask ${c.token}` });
  }
  if (asked.length && !answers.some(Boolean) && !(casks && casks.length)) return { ok: false, error: 'No update address could be reached. Check your connection and try again.' };
  return { ok: true, updates: updates.sort((a, b) => a.name.localeCompare(b.name)), checked: checked.size, unchecked: apps.length - checked.size };
}

/** Opens an installed app, so the person can update it from inside the app. */
async function openApp(id, { home, run, folders = defaultFolders(home) }) {
  const app = typeof id === 'string' && (await installed(run, folders)).apps.find((a) => !a.skip && a.id === id);
  if (!app) return { ok: false, error: 'That app is no longer installed.' };
  return (await run('/usr/bin/open', ['-b', app.id])) == null ? { ok: false, error: `${app.name} did not open.` } : { ok: true };
}
async function openStore(_arg, { run }) {
  return (await run('/usr/bin/open', ['macappstore://showUpdatesPage'])) == null ? { ok: false, error: 'The App Store did not open.' } : { ok: true };
}

// The window can call every function exported here by name, so what the tests need sits in a plain object.
module.exports = { checkUpdates, openApp, openStore, parts: { compare, newest, safeUrl, fetchText } };
