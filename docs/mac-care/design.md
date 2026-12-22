# Mac care sections: design and build plan

Approved 2026-12-22. One Novrin app that covers what a paid Mac cleaner does. Mac only; Linux unchanged.

## Approach
Extend the Memory Guard Electron app (chosen) rather than a separate app or a native rewrite. Malware scanning
stays in Novrin Shield. Look and motion follow CleanMyMac 5's style (user's request) with original artwork,
wording and code: no MacPaw icon, illustration, logo or file is used. Cloud-account cleaning is out.

## Sections
smart (Smart Care), cleanup, protection, performance, apps (Applications), clutter (My Clutter),
lens (Space Lens), memory (the existing check-up), and a menu-bar monitor.

## Safety rules (tests must pin these)
1. `care/service.js` + `care/policy.js` are the only code that removes files. The window sends item ids from a
   scan, never paths.
2. Nothing is removed without a native confirm that states count, size and whether it is permanent.
3. mode `delete` (permanent) only for caches, logs, browsing data and the Trash; everything else is `trash`.
4. Just before removal each item is checked again: policy, parents contain no symlink, same device and inode,
   and for files the same size and modification time as at the scan.
5. Documents, photos, large files, duplicates, apps, cookies and history are never preselected.
6. At least one copy of every duplicate set always survives, checked at removal.
7. Never: keychains, Mail store, Messages, iCloud Drive, cloud storage folders, Photos libraries, dot-folders
   (other than the named developer caches), other users, system files.
8. A folder that cannot be read is named in `limits`; it is never reported as empty or clean.
9. Admin work (maintenance) runs only fixed command strings through the macOS password prompt.
10. Firefox `places.sqlite` holds bookmarks, so Firefox history is never offered. Saved passwords
    (`Login Data`, `logins.json`, `key4.db`) and bookmarks are never offered anywhere.

## Contracts
Scanner `src/care/scan/<section>.js` runs in a worker thread:
`module.exports = { async scan(ctx) -> { groups, limits, data? } }`
- ctx: `{ home, now, opts, progress(text, fraction|null), run(cmd,args,timeout?)->Promise<string|null>, thumb(path)->Promise<Buffer|null> }`
  (`home` is canonical; `thumb` gives 9x8 greyscale bytes)
- group: `{ id, title, note, items }`
- item: `{ path, name, bytes, detail?, mode:'trash'|'delete', selected?:bool, blocked?:string, set?:string, date?:ms, kind?:string, meta? }`
  `blocked` = shown but cannot be ticked. An item with no removal has `path:null` and `blocked:''`.
- limits: plain sentences about what could not be checked. data: section-specific JSON for the window.
Actions `src/care/act/<section>.js` runs in main: `module.exports = { async <name>(arg, deps) -> { ok, error?, message? } }`,
deps `{ home, run, admin(fixedCommand, why), confirm({message,detail,button}), item(id), shell }`.
Window section `src/ui/care/<section>.js` calls `Care.define({...})`; see `src/ui/care/shell.js`.
