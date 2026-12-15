# Novrin Memory Guard: design

Date: 14 Dec 2026. Status: approved by the user, 14 Dec 2026 (desktop). Android: skipped for 1.0.0; the Android section is the proposal for later, not built.

## Why
The PC froze four times on 13–14 Dec 2026: memory ran out (15 GB; Chrome ~4 GB, Claude ~3 GB, a distrobox Android build ~1.5 GB, ECHO ~0.8 GB, plus the Shield scan's ClamAV ~1 GB). Release 28 tunes systemd-oomd (50% for 10 s, swap kill at 90%, zstd zram); Release 29 adds MGLRU min_ttl, MemoryHigh ceilings and reserved memory. Memory Guard is the user-facing layer on top: it acts earlier and gentler than oomd, tells the user what is big, and leaves a log.

## Repo
`efunnuga-bamidele/novrin-memory-guard`, public, MIT, same layout as novrin-vpn / novrin-shield: `linux/` (bin, libexec, systemd user unit, plasmoid, desktop file, icons), `android/`, `packaging/` (spec, preset, files-expected), `scripts/` (build-rpm, check-rpm, make-android-keystore), `tests/`, `.github/workflows/` (ci, release, notify-store), VERSION 1.0.0, CHANGELOG, README, docs/design.md (this file).

## Desktop

### Watchdog: `novrin-memory-guard.service` (systemd user unit, enabled by preset)
- Python 3 stdlib only (host has 3.15), one file `/usr/libexec/novrin-memory-guard/guardd`.
- Waits on kernel PSI triggers on `/proc/pressure/memory` (file is 0666; unprivileged triggers need a 2 s window), with `select.poll` POLLPRI. No busy poll. A 60 s timer writes a snapshot.
- Two triggers:
  - mild: `some 150000 2000000` (7.5% of 2 s stalled) → pause background work.
  - rising: `some 500000 2000000` (25%) → notification, at most once per 10 min.
  Resume (thaw) when `some avg10` stays under 2% for 60 s, and always after 30 min frozen (with a log line), and on service stop (`ExecStopPost` thaws everything the guard froze; frozen list kept in a state file so a crash restart thaws too).
- Pausable background work (config list, defaults): `kde-baloo.service`, `novrin-shield-scan.service`, `novrin-shield-realtime.service` (all user units). Containers are never paused: the podman/distrobox container holds the person's terminal and every Claude Code session. They are listed by size but not closable. Pause = `systemctl --user freeze`, resume = `thaw`. Never freezes app.slice apps, session.slice (Plasma, KWin) or itself.
- App groups by memory: read `memory.current` of the user's cgroups (`app.slice/app-<id>-<n>.scope`, `app-<id>@….service`, container scopes), merged by app id (all Chrome scopes count as one "Google Chrome"); names from the .desktop file of the id, containers from `podman inspect` name.
- No MemoryHigh or MemoryMax on any unit (the guard's own included): Release 28's oomd (ManagedOOMMemoryPressure=kill, 50% for 10 s on the user manager's slices) counts the reclaim stall a ceiling causes as pressure and would kill the throttled app whole. Freezing adds no pressure.
- Never fights systemd-oomd: the guard never kills on its own. It only pauses and warns; closing an app happens only when the user presses Close. oomd stays the last resort with its Release 28 limits; the guard reads and shows them but does not change them.
- Log: `~/.local/state/novrin-memory-guard/log.jsonl`, one JSON line per snapshot (every 60 s, and on every trigger: MemAvailable, swap, PSI some/full avg10/60/300, top 5 groups) and per action. Rotated at 10 MB to `log.1.jsonl` (20 MB total). Survives a freeze up to the last snapshot (fsync on trigger lines).

### CLI: `novrin-memory-guard` (JSON)
- `status` → one JSON object: memory, swap/zram, PSI, top groups, paused units, oomd settings, guard running.
- `check` → streams JSON lines, one per step (`{"tile":"memory","step":"In use","value":"11.2 of 15.0 GB","state":"done"}`), then a summary with a status per tile. The window's Check drives this.
- `close <group>` → `systemctl --user stop` of that group's units (asks the app to quit, SIGTERM). Refuses session.slice and the guard.
- `pause` / `resume` → freeze/thaw the pausable set by hand.
- `log [--since]` → recent log entries as JSON.

### Window
A Plasma widget shown in a window (`plasmawindowed org.novrin.memoryguard`) and in the tray, like VPN and Shield. Tiles: Memory, Top apps, Background work, Swap, Safety net, History ("protection" is a banned word across the Novrin apps). Check button with a progress ring; the active tile grows, lights up with its gradient and lists its steps; the summary shows a status chip per tile, with Close an app…, Pause/Resume and View log. Tokens: mockups/design-tokens.md shared with the VPN/Shield redesign (provisional; window 1120×720, radius 14, tile radius 20, text #eef2ff / rgba(226,232,255,.76), teal #2dd4bf ok, amber #fbbf24 attention, line rgba(255,255,255,.1), Inter/system-ui). Artwork original (orb gauge, stacked cards, pause pebble, swap orb, net rings, bar pebble); none of the video's icons, palette or words.

### Packaging
noarch RPM `novrin-memory-guard`, Requires python3, systemd, plasma-workspace, /usr/bin/notify-send (or uses `gdbus` to org.freedesktop.Notifications for the Close action), podman optional. The OS pins it in apps.lock via tools/bump-app.sh (later step, the user's yes).

## Android (honest scope)
Android 7+ lets no app see other apps' memory or pause or close them. So Memory Guard for Android shows what Android shares and opens the right settings page:
- Memory: free / total and Android's low-memory flag and threshold (ActivityManager.MemoryInfo), RAM class (isLowRamDevice).
- Most used today: apps by foreground time (UsageStatsManager, needs the user's Usage Access grant, asked with an explanation); each opens its App info page (Force stop and Battery live there).
- Background: apps not battery-restricted, with a link to each app's battery page and to the system battery settings.
- Storage: free space (low storage slows phones).
- History: the app samples free memory every 15 min (WorkManager) and keeps 7 days on the phone; lowest point per day.
- No INTERNET permission, no analytics. Kotlin + Compose, minSdk 29, same toolchain, signing and CI as Shield/VPN Android. Wording test bans "boost", "clean", "speed up", "kill".

## 1.1.0 (approved by the user, 15 Dec 2026)
- Settings (gear in the window, `settings` command): pause background work on/off, low-memory warning on/off, muted apps, per-app memory budgets.
- Budgets only warn (notification with Close / Don't warn / Open). A hard cap (MemoryHigh/MemoryMax) was ruled out: oomd counts a capped app's reclaim stall as pressure and would kill it whole; Release 29 removed per-app ceilings for that reason.
- Growing-app warning (≥ 1.5 GB in 30 min, ≥ 2 GB now, no real shrink in between, once per app per 2 h).
- A plain notification when systemd-oomd closes one of the user's apps.
- Tray: amber dot and NeedsAttention while memory is tight or an app is over budget; tooltip with free memory. `status --brief` every 30 s.
- Terminals are never closable (closing one ends every Claude Code session in it).
- Contract: docs/cli.md.
