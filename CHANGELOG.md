# Changelog

## 1.3.0

- Mac: Memory Guard now looks after the whole Mac, in a new window with a colour and a glass emblem for each section.
  - **Smart Care** checks everything in one go and cleans only what you tick.
  - **Junk Cleanup**: app and browser caches, logs, developer leftovers, Mail attachment copies and the Trash.
  - **Protection**: browsing history and cookies, app permissions, and a shortcut to Novrin Shield for malware scans.
  - **Performance**: background items with switches, login items and upkeep tasks.
  - **Applications**: uninstall an app with its data, find leftovers of deleted apps, check for updates.
  - **My Clutter**: duplicates, similar photos, large and old files, old downloads.
  - **Space Lens**: a map of what fills your home folder.
- Mac: a menu-bar monitor shows memory, processor, disk, battery and network.
- Nothing is removed until you confirm. Personal files and apps go to the Trash; only caches, logs, browsing data and
  the Trash itself are deleted for good. One copy of every duplicate always stays.
- The memory check-up, warnings and log are unchanged, under Memory. Linux has no changes in this version.

## 1.2.0

- Memory Guard for Mac: a menu-bar app (Electron, Apple Silicon and Intel .dmg files) that watches
  macOS's own memory pressure level plus free memory and swap. Five tiles: memory, apps, swap, safety
  and history.
- It lists the apps using the most memory, grouped by app, with Quit after you confirm. It never
  quits anything by itself, never offers terminals or system apps, and never touches other users'
  processes.
- Warnings for low memory, growing apps and per-app budgets, each with Mute. The log is kept in
  `~/Library/Application Support/Novrin Memory Guard/`.
- Unlike the Linux version, it does not pause background work (macOS has no safe equivalent for a
  normal app), says "Quit" instead of "Close", and uses the macOS pressure level instead of PSI.
- The app is signed ad hoc, so macOS asks you to open it once from Privacy & Security.
- The Mac window moves like the Linux widget: a check-up that lights each tile in turn, an animated memory gauge, moving app bars and a 7-day memory graph.

## 1.1.3

- Opening Memory Guard (the window or the panel popup) shows the dashboard straight away: a fresh
  check-up's six tiles and their actions, without the step-by-step playback. The intro page shows
  only if the check-up cannot run. The Check again button still plays the steps.
- The tiles' pictures show again: the image paths were resolved from the tile's own folder, so the
  six pictures were never found.
- The rail's shade and edge line are drawn behind the rail, not inside it (a Column cannot place an
  anchored child, and Qt warned each time the window opened).

## 1.1.2

- An app installed under two ids is one app. Chrome's package adds a hidden `google-chrome` entry
  beside `com.google.Chrome`, and windows start under either, so "Novrin Browser" showed as two rows
  with two budgets. A hidden entry with exactly one visible entry of the same name and program now
  takes that entry's id.
- When the watchdog starts, budgets and mutes kept under the hidden id move to the visible one; if
  that one already has a budget, its own budget is kept. After the upgrade this happens at the next
  login (or restart of the watchdog).
- Apps that share a launcher are never joined only because of it: for `flatpak run` the Flatpak app
  id is compared, `env VAR=…` words are skipped, and lines started by snap, distrobox, sh and similar
  launchers never match. A joined terminal stays a terminal (not offered for closing).

## 1.1.1

- An app with no menu entry is named after the last part of its id: Chromium's web-app windows
  (`org.chromium.Chromium`) show as "Chromium" instead of the raw id.
- Closing a very small app says "freeing under 0.1 GB" instead of "freeing 0.0 GB".

## 1.1.0

- Settings in the window (gear button) and the `settings` command: pause background work on or
  off, low-memory warnings on or off, muted apps, and a memory budget per app.
- Budgets warn when an app goes over the amount you set, with a Close button. Nothing is throttled
  or closed unless you click Close.
- A warning when an app keeps growing (1.5 GB or more in 30 minutes, now at least 2 GB), the usual
  sign of a leak, with Close and "Don't warn about it".
- When systemd-oomd closes an app to keep the desktop running, a notification says which and why.
- The tray icon shows an amber dot while memory is tight or an app is over budget; its tooltip
  shows free memory. Top apps show growth and budgets.
- Terminals (Konsole and others) are never offered for closing: closing one ends everything
  running in it.
- Fixes: `resume` reports a job it could not resume; errors are plain sentences, never a Python
  traceback; `status` asks systemd once.

## 1.0.0

- First release: the memory watchdog (a user service), the `novrin-memory-guard` command with JSON
  output, and the Memory Guard window.
