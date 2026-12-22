'use strict';
// Protection: browsing history and cookies in each browser profile, whether Novrin Shield is here, and the
// app permissions macOS can show. Only reads, and only ever names the files the policy lists.
const fs = require('fs');
const path = require('path');
const policy = require('../policy');
const { size } = require('../walk');
const { processes, reader, profiles } = require('./cleanup');

const SHIELD = '/Applications/Novrin Shield.app';
const PERMISSIONS = [{ id: 'camera', name: 'Camera' }, { id: 'microphone', name: 'Microphone' }, { id: 'screen', name: 'Screen recording' },
  { id: 'location', name: 'Location' }, { id: 'accessibility', name: 'Accessibility' }, { id: 'automation', name: 'Automation' }, { id: 'disk', name: 'Full Disk Access' }];
/** The small files a browser keeps beside its database. */
const SIDECARS = [[/-journal$/, ' (unfinished changes)'], [/-wal$/, ' (latest changes)'], [/-shm$/, ' (helper file)']];

async function scan(ctx, { shield = SHIELD } = {}) {
  const { home } = ctx, read = reader();
  const history = { id: 'history', title: 'Browsing history', items: [],
    note: 'The list of sites you visited. Remove all the files of one browser together. Firefox keeps its history and bookmarks in one file, so its history is not offered.' };
  const cookies = { id: 'cookies', title: 'Cookies', items: [],
    note: 'Small files that keep you signed in to websites. Removing them signs you out. Remove all the files of one browser together.' };
  ctx.progress('Checking which browsers are open', 0);
  const running = await processes(ctx);

  /** Offers those of `files` (paths below `base`) that exist. */
  function offer(base, files, browser, label) {
    const folders = new Map();
    for (const f of files) { const d = path.join(base, path.dirname(f)); if (!folders.has(d)) folders.set(d, []); folders.get(d).push(path.join(base, f)); }
    for (const [dir, wanted] of folders) {
      const isCookies = (p) => /cookies/i.test(path.basename(p));
      const about = [...new Set(wanted.map((p) => (isCookies(p) ? cookies : history)))];
      let found = [];
      for (const g of about) found = read.list(g, dir, `The ${label} data folder`);
      for (const c of found) {
        if (!wanted.includes(c.path) || !c.stat.isFile()) continue;
        const cookie = isCookies(c.path), side = SIDECARS.find(([re]) => re.test(c.name));
        const item = { path: c.path, name: `${label} ${cookie ? 'cookies' : 'history'}${side ? side[1] : ''}`, bytes: size(c.path), mode: 'delete', selected: false, quit: browser };
        if (cookie) item.kind = 'cookies';
        if (!running) item.blocked = `Memory Guard could not check whether ${browser} is open. Scan again.`;
        else if (running.names.has(browser.toLowerCase())) item.blocked = `Quit ${browser} first.`;
        (cookie ? cookies : history).items.push(item);
      }
    }
  }

  // The same folders hold history and cookies, so an unreadable one counts for both groups.
  const both = { note: '' };
  const chromium = profiles(read, both, home);
  if (both.unread) for (const g of [history, cookies]) { g.unread = true; g.note += both.note ? ` ${both.note}` : ''; }
  chromium.forEach((p, i) => {
    ctx.progress(p.label, 0.1 + (0.6 * i) / chromium.length);
    offer(p.dir, policy.CHROMIUM_FILES, p.browser, p.label);
  });
  ctx.progress('Safari', 0.75);
  offer(home, policy.SAFARI_FILES, 'Safari', 'Safari');
  ctx.progress('Firefox', 0.85);
  const fox = read.list(cookies, path.join(home, 'Library/Application Support/Firefox/Profiles'), 'The Firefox folder').filter((c) => c.stat.isDirectory());
  for (const c of fox) offer(c.path, policy.FIREFOX_FILES, 'Firefox', fox.length > 1 ? `Firefox (${c.name.replace(/^[^.]*\./, '')})` : 'Firefox');
  ctx.progress('Done', 1);
  return { groups: [history, cookies], limits: [...read.limits], data: { shield: { installed: fs.existsSync(shield), path: shield }, permissions: PERMISSIONS } };
}

module.exports = { scan };
