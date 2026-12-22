'use strict';
// My Clutter: large files, exact copies, near-identical photos and old downloads in the person's own folders.
// Everything here is theirs, so nothing is preselected and everything goes to the Trash.
const fs = require('fs');
const path = require('path');
const walk = require('../walk');
const cloud = require('../cloud');
const files = require('../clutter/files');
const duplicates = require('../clutter/duplicates');
const similar = require('../clutter/similar');
const downloads = require('../clutter/downloads');

const LARGE = 50e6, COPY = 1e6, COPY_SMART = 100e3, NAMED = 8;
const KINDS = [['Movies', /\.(mp4|m4v|mov|avi|mkv|webm|wmv|flv|mpe?g|mts|m2ts|3gp|vob)$/i],
  ['Pictures', /\.(jpe?g|png|heic|heif|tiff?|webp|gif|bmp|psd|psb|ai|svg|dng|cr2|cr3|nef|arw|raf|orf|rw2)$/i],
  ['Music', /\.(mp3|m4a|m4b|aac|wav|aiff?|flac|ogg|opus|caf|wma)$/i],
  ['Archives', /\.(zip|gz|tgz|bz2|xz|zst|7z|rar|tar|jar|xip|pkg)$/i],
  ['Disk images', /\.(dmg|iso|img|sparseimage|cdr|vmdk|vdi|qcow2)$/i],
  ['Documents', /\.(pdf|docx?|xlsx?|pptx?|pages|numbers|key|txt|rtf|csv|epub|md|odt|ods|odp|indd)$/i]];
const kindOf = (name) => (KINDS.find(([, re]) => re.test(name)) || ['Other'])[0];

const ALLOW = 'If macOS is blocking it, allow Memory Guard in Privacy & Security, under Files and Folders or Full Disk Access.';

/** The folders to look in. A folder that is left out for a reason the person may not expect is named in `limits`. */
function roots(home, smart, unreadable, limits) {
  const disk = fs.lstatSync(home).dev;
  return walk.children(home, unreadable).filter(({ path: p, name, stat }) => {
    if (name.startsWith('.') || /^(Library|Applications)$/i.test(name) || (smart && name !== 'Downloads')) return false;
    if (stat.isSymbolicLink() && /^(Desktop|Documents|Downloads|Movies|Music|Pictures|Public)$/.test(name)) {
      limits.push(`${name} is a link to another place, so it was not searched.`);
    }
    if (!stat.isDirectory() || stat.dev !== disk) return false;
    if (files.CLOUD.test(name)) { limits.push(`${name} was not searched, because removing a file there can remove it from your other devices.`); return false; }
    if (files.isProject(p)) { limits.push(`${name} was not searched, because it is a code project.`); return false; }
    return !files.closed(p, name);
  }).map((c) => c.path).sort();
}

/** path -> when each file was last opened, where Spotlight knows it. */
async function lastOpened(list, run) {
  const out = new Map();
  for (let i = 0; i < list.length; i += 200) {
    const some = list.slice(i, i + 200);
    const said = String((await run('/usr/bin/mdls', ['-raw', '-name', 'kMDItemLastUsedDate', ...some.map((r) => r.path)])) || '').split('\0');
    if (said.length !== some.length) continue; // a file left meanwhile, so the answers no longer line up
    some.forEach((r, k) => { const t = Date.parse(said[k]); if (t) out.set(r.path, t); });
  }
  return out;
}

async function scan(ctx) {
  const { home } = ctx, smart = !!(ctx.opts && ctx.opts.smart), limits = [], blocked = new Set(), refused = new Set();
  const unreadable = (p) => blocked.add(p);
  const read = files.reader((p) => refused.add(p));
  const part = (from, to, say) => (text, f) => ctx.progress(say + text, from + (to - from) * Math.min(1, f));
  const min = smart ? COPY_SMART : COPY;

  const icloud = await cloud.synced(ctx.run, home);
  const where = roots(home, smart, unreadable, limits).filter((p) => {
    if (!icloud.includes(p)) return true;
    limits.push(`${path.basename(p)} was not searched, because iCloud keeps it in step: removing a file there removes it from your other devices.`);
    return false;
  });
  const found = files.collect(where, { home, unreadable, progress: part(0, 0.3, 'Searching '),
    wanted: (name, size, bytes) => size >= min || (!smart && (bytes >= LARGE || similar.wanted(name, size))) });
  let sets = duplicates.find(found.filter((r) => r.size >= min), { home, read, progress: part(0.3, smart ? 0.9 : 0.6, 'Comparing ') });

  let photos = [], large = [], opened = new Map();
  if (!smart) {
    const known = new Map(sets.flatMap((s) => s.files.map((r) => [r.path, s.hash])));
    const looked = await similar.find(found.filter((r) => similar.wanted(r.name, r.size)),
      { thumb: ctx.thumb, known, read, fresh: files.fresh, progress: part(0.6, 0.9, 'Looking at ') });
    photos = looked.sets;
    if (looked.skipped) limits.push(`Only the newest ${similar.CAP.toLocaleString('en-US')} pictures were compared for similar photos. ${looked.skipped.toLocaleString('en-US')} older ones were not.`);
    if (looked.failed) limits.push(`${looked.failed.toLocaleString('en-US')} ${looked.failed === 1 ? 'picture' : 'pictures'} could not be previewed, so similar photos may be missing.`);
    large = found.filter((r) => r.bytes >= LARGE).sort((a, b) => b.bytes - a.bytes);
    opened = await lastOpened(large, ctx.run);
  }
  const old = where.includes(path.join(home, 'Downloads')) ? downloads.find(home, ctx.now, { unreadable, progress: part(0.9, 1, 'Checking ') }) : [];

  // The service records each file as it is after this returns, so one that changed since it was compared must not be offered.
  const still = (list) => list.filter(files.fresh);
  sets = sets.map((s) => ({ ...s, files: still(s.files) })).filter((s) => s.files.length > 1);
  photos = photos.map(still).filter((s) => s.length > 1);

  const named = [...blocked].sort();
  for (const p of named.slice(0, NAMED)) limits.push(`“${path.relative(home, p) || 'Your home folder'}” could not be read. ${ALLOW}`);
  if (named.length > NAMED) limits.push(`${named.length - NAMED} more places could not be read. ${ALLOW}`);
  if (refused.size) limits.push(`${refused.size.toLocaleString('en-US')} ${refused.size === 1 ? 'file' : 'files'} could not be opened to look for copies. ${ALLOW}`);

  const groups = [{ id: 'duplicates', title: 'Duplicates',
    note: 'Files with exactly the same contents, with the likely original first. Copies made by macOS can share space, so removing one may free less than its size.',
    items: sets.flatMap((s) => s.files.map((r) => files.item(r, home, { set: s.hash, date: r.mtime }))) }];
  if (!smart) {
    groups.push({ id: 'similar', title: 'Similar photos',
      note: 'Pictures that look alike and were made within an hour of each other, with the largest file first. Photos inside the Photos library are not looked at.',
      items: photos.flatMap((s, i) => s.map((r) => files.item(r, home, { set: `p${i + 1}`, date: similar.taken(r) }))) });
    groups.push({ id: 'large', title: 'Large and old files',
      note: 'Files of 50 MB or more. The date is when macOS last recorded the file being opened, read or changed, and it can be out of date.',
      items: still(large).map((r) => files.item(r, home, { kind: kindOf(r.name), date: opened.get(r.path) || Math.max(r.atime, r.mtime) })) });
  }
  groups.push({ id: 'downloads', title: 'Old downloads',
    note: 'Items that arrived in Downloads, and last changed, 30 days ago or more. Folders that hold a code project or a photo library are left out.',
    items: old.map((r) => ({ path: r.path, name: r.name, bytes: r.bytes, detail: 'Downloads', mode: 'trash', date: r.date })) });
  ctx.progress('Finishing', 1);
  return { groups, limits, data: { smart } };
}
module.exports = { scan };
