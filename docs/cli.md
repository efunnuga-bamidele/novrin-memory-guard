# `novrin-memory-guard`: command and JSON contract

The window (Plasma widget) and the watchdog share this contract. Every command prints JSON on
stdout (one object, or JSON lines for `check`) and exits 0 on success, 1 on a refused or failed
action (still printing `{"ok": false, "error": "<plain sentence>"}`), 2 on a usage error (the
error is the line `Use: novrin-memory-guard status [--brief] | check [--pace MS] | close <id> |
pause | resume | log [--days N] | settings [pause on|off | warn on|off | mute <id> | unmute <id> |
budget <id> <GB>|off]`). A state folder that cannot be written (an `OSError` from any command) prints
`{"ok": false, "error": "Memory Guard could not write its state folder."}` and exits 1, never a Python
traceback.
Sizes in JSON are bytes (integers); pressure values are numbers 0–100; times are ISO 8601 with
offset (local time, whole seconds).

Words people read (labels, results, headlines, log sentences) follow three rules. A GB is 2^30
bytes, shown with one decimal ("11.2 GB"). Percentages are whole numbers ("16%"), except an oomd
setting that is not whole ("37.5%"). Counts get the right plural ("1 job", "2 jobs"). User-visible
text never uses the words virus, malware, threat, threats, protected, protection, safe, secure or
anonymous.

## Files and layout

| Repo path | Installed at |
|---|---|
| `linux/bin/novrin-memory-guard` (CLI, python3) | `/usr/bin/novrin-memory-guard` |
| `linux/libexec/novrin-memory-guard-daemon` (watchdog, python3) | `/usr/libexec/novrin-memory-guard-daemon` |
| `linux/share/novrin_memory_guard/` (shared Python package) | `/usr/share/novrin-memory-guard/novrin_memory_guard/` |
| `linux/systemd/novrin-memory-guard.service` (user unit) | `/usr/lib/systemd/user/` |
| `linux/plasmoid/org.novrin.memoryguard/` | `/usr/share/plasma/plasmoids/org.novrin.memoryguard/` |
| `linux/applications/org.novrin.memoryguard.desktop` | `/usr/share/applications/` |

Both scripts find the package next to themselves first (`../share` from the repo checkout), then
`/usr/share/novrin-memory-guard`. Python 3.12 or later, standard library only. The package
modules are `cli`, `report`, `units`, `readers`, `actions`, `state`, `settings`, `growth`, `daemon`,
`env` and `fmt`.

State: `${XDG_STATE_HOME:-~/.local/state}/novrin-memory-guard/` holds
- `log.jsonl` (rotated to `log.1.jsonl` at 10 MB),
- `paused.json` (`{"units": {"<unit>": {"by": "guard"|"user", "since": "<time>"}}}`: what the guard
  or the user froze, and when),
- `daemon.json` (the watchdog's heartbeat: `pid`, `since`, `heartbeat`, `triggers`),
- `cpu.json` (CPU samples used to tell "idle" from "running"; see `status`),
- `growth.json` (each group's size once a minute for 35 minutes; see the watchdog),
- `.lock` (serialises changes to `paused.json` between the watchdog and the command).

Settings: `${XDG_CONFIG_HOME:-~/.config}/novrin-memory-guard/settings.json` (see `settings`).

Test seams (environment): `NOVRIN_MG_PROC` (default `/proc`), `NOVRIN_MG_SYS` (default `/sys`),
`NOVRIN_MG_CGROUP` (default `/sys/fs/cgroup/user.slice/user-$UID.slice`), `NOVRIN_MG_SYSTEMCTL`
(default `systemctl`), `NOVRIN_MG_OOMCTL` (default `oomctl`), `NOVRIN_MG_NOTIFY` (default
`notify-send`), `NOVRIN_MG_PODMAN` (default `podman`), `NOVRIN_MG_JOURNALCTL` (default
`journalctl`), `XDG_STATE_HOME`, `XDG_DATA_DIRS`/`XDG_DATA_HOME` (to find .desktop names).

## `status`

```json
{
  "version": "1.1.3",
  "time": "2026-12-14T19:20:00+00:00",
  "level": "ok",
  "memory": {"total": 16000000000, "available": 3600000000, "used": 12400000000},
  "swap": {"total": 8589934592, "used": 1288490188, "zram": {"original": 3900000000, "compressed": 1500000000}},
  "pressure": {"some": {"avg10": 4.1, "avg60": 2.0, "avg300": 0.9}, "full": {"avg10": 1.2, "avg60": 0.5, "avg300": 0.2}},
  "groups": [
    {"id": "com.google.Chrome", "name": "Google Chrome", "kind": "app", "bytes": 4100000000,
     "units": ["app-com.google.Chrome-4756.scope", "app-com.google.Chrome-58741.scope"], "closable": true,
     "reason": null, "budget": 4294967296, "over": false}
  ],
  "groupCount": 38,
  "background": [
    {"unit": "kde-baloo.service", "name": "File indexing", "state": "running", "pausedBy": null, "pausedSince": null}
  ],
  "oomd": {"active": true, "pressureLimit": 50.0, "pressureDurationSec": 10, "swapLimit": 90.0},
  "guard": {"running": true, "since": "2026-12-14T08:00:00+00:00", "triggers": "armed"},
  "history": {"days": 7, "warnings": 1, "pauses": 2, "slowdowns": 1, "oomdKills": 0},
  "settings": {"pauseBackground": true, "warnLow": true, "muted": [], "budgets": {"com.google.Chrome": 4294967296}},
  "overBudget": []
}
```

- `level`: `ok`, `mild` or `high` (the same rules the watchdog uses, below).
- `swap.zram`: `null` when swap is not on zram. `pressure`: `null` when `/proc/pressure/memory`
  cannot be read.
- `groups`: the user's cgroups by `memory.current`, largest first, at most 10; `groupCount` is
  how many there are in all. App scopes and services under `app.slice` are merged by app id
  (`app-<id>-<n>.scope`, `app-<id>@<x>.service`, `\x2d` unescaped, a leading `flatpak-` or
  `gnome-` dropped); `name` from the app's .desktop `Name=`; with no .desktop entry, the last part of a dotted id with a
  capital first letter (`org.chromium.Chromium` gives "Chromium", `org.kde.konsole` "Konsole"), else the id. A hidden .desktop entry
  (`NoDisplay=true` or `Hidden=true`) with exactly one visible entry of the same `Name=` and the same
  program in `Exec=` (after `env` and its `VAR=value` words; for `flatpak run`, the Flatpak app id; a
  line that starts with another launcher, such as snap, distrobox or sh, never matches) takes that
  entry's id, and the visible entry's `Categories=` decide whether it is a terminal (1.1.2: Chrome's `google-chrome` joins `com.google.Chrome`, one row and one
  budget); when the watchdog starts it moves budgets and mutes kept under the hidden id to the visible
  one, keeping the visible one's own budget if it has one (a budget set under the hidden id later is
  moved at the next start). Containers
  (`libpod-<hash>.scope`) have `kind` `container` and `name` from `podman inspect`
  (`"<name> (container)"`), else `"Container <hash12>"`. Anything else is `kind` `service` and
  is named after its unit. `session.slice`, `init.scope` and the guard itself are never listed.
- `closable` is true only for launched apps: `kind` `app`, that is `app-<id>-<n>.scope` and
  `app-<id>@<x>.service` in `app.slice`. Plain services in `app.slice`, anything in a session
  scope, and containers are listed but `closable` is false. Containers hold the user's terminal
  and Claude Code sessions, so they are never closable and never pausable. Terminals are not
  closable either: an app whose .desktop entry (the one that gave its name) has `TerminalEmulator`
  in `Categories` of its `[Desktop Entry]` section (Konsole, kitty, Ptyxis, foot, Alacritty,
  WezTerm, GNOME Terminal) keeps `kind` `app` with `closable` false.
- `reason`: why a group is not closable: `terminal`, `container` or `service` (any other group that
  is not a launched app); `null` when `closable` is true.
- `budget`: the group's budget from settings (bytes) or `null`; `over`: true when `budget` is set
  and `bytes` > `budget`. `overBudget`: the ids of all groups over budget (not only the 10 listed),
  largest first. `settings`: the cleaned settings (see `settings`).
- The short app name (used in "Close Chrome" and "Chrome, 4.1 GB"): for an app, the word of its
  name that matches the last part of its id ("Google Chrome" for `com.google.Chrome` gives
  "Chrome"; a name that is just the id gives the last part of the id); otherwise the first word
  of the name.
- `background`: the pausable units that are installed, in this order: `kde-baloo.service`
  ("File indexing"), `novrin-shield-scan.service` ("Shield scan"),
  `novrin-shield-realtime.service` ("Shield download check"). Nothing else is ever pausable.
  `null` when `systemctl` cannot answer. `state` is `running`, `idle`, `paused` or `inactive`.
  `idle` means the unit is active and used under 2% of one CPU over at least 2 minutes of
  samples. Samples go in `cpu.json` (up to 10 minutes kept); with too few samples the unit shows
  `running`. `pausedBy` (`"guard"` or `"user"`) and `pausedSince` are set only while `paused`.
- `oomd`: parsed from `oomctl` (read-only, no root): `swapLimit` is `Swap Used Limit`;
  `pressureLimit` and `pressureDurationSec` are the `Memory Pressure Limit` / `Duration` of the
  `user@$UID.service` cgroup. Those three are `null` when `oomctl` fails. `active` is from
  `systemctl is-active systemd-oomd`, `null` when systemctl could not answer.
- `guard.running`: `systemctl --user is-active novrin-memory-guard.service`, `null` when
  systemctl could not answer. It is asked once per `status`: the pause cap check below and the
  object share the answer. `guard.since` is when the watchdog started (`null` unless
  running). `guard.triggers` is `"armed"` only when the guard is not known to be stopped and
  `daemon.json` says `armed` with a heartbeat at most 150 s old; otherwise `"off"`.
- `history`: counted from the log over 7 days. `warnings` = warning notifications,
  `pauses` = pause actions, `slowdowns` = times the logged level went to `high` from something
  else; `oomdKills` from `journalctl -u systemd-oomd --since -7d` lines that say Killed, `null`
  when unreadable.

### `status --brief`

The tray polls it every 30 s: `{"version", "time", "level", "memory", "pressure", "overBudget",
"guard": {"running"}}` only, as above. It reads the groups only when a budget is set, and then only
sizes the budgeted ids for `overBudget` (same ids and order as `status`): no `podman` call for
container names, and a .desktop lookup only for an app whose id could resolve to a budgeted id. It
reads no background jobs, oomd or history, and makes one `systemctl` call (the
`is-active` for `guard.running`). Like `status` it first thaws expired pauses; that adds a `thaw`
call only when a pause has expired.

## `check [--pace MS]`

Streams JSON lines. `--pace` waits MS milliseconds after each step event so a terminal can show
the steps one by one (default 0). The window does not use it: Plasma's executable data engine
returns a command's output only when the command exits, so the window runs plain `check` and
replays the events itself at its own pace. Tiles in order: `memory`, `apps`, `background`,
`swap`, `safety`, `history`.

```
{"event": "start", "tiles": ["memory", "apps", "background", "swap", "safety", "history"]}
{"event": "step", "tile": "memory", "label": "In use", "value": "11.2 of 15.0 GB"}
...
{"event": "tile", "tile": "memory", "result": "3.4 GB free", "sub": "Pressure is low", "tone": "ok", "chip": "Healthy"}
...
{"event": "done", "tone": "ok", "headline": "Memory is in good shape. Nothing needs you."}
```

The tile ids are fixed; the `safety` tile is named "Safety net" in the window.

Tones are `ok`, `attention` and `unknown`. `unknown` means a fact could not be read; there is no
"bad" tone. Steps per tile (labels are fixed text; sizes are one decimal and GB, percentages
whole numbers; a value that could not be read is "unknown"):

- memory: `In use` ("11.2 of 15.0 GB"), `Pressure, last 10 s` ("4%"), `Pressure, last 5 min`,
  `Free for new apps` (available). Tile: result "3.4 GB free"; sub/tone/chip by level:
  ok → "Pressure is low", ok, "Healthy"; mild → "Pressure is rising", attention, "Tight";
  high → "Pressure is high", attention, "Very tight".
- apps: one step per group, top 4 (label = name, value = size). Tile: result "Chrome, 4.1 GB"
  (the short app name), sub "Biggest of 38 apps" ("Biggest of 1 app"); tone attention and chip
  "Over budget" when any group is over its budget (`overBudget` not empty), else attention and
  "Large" when the top group holds over 30% of total memory, else ok and "Normal". With no
  groups: "No apps found", "Nothing to measure", ok, "Normal".
- background: one step per installed pausable unit (label = name, value = state word: "running",
  "idle", "paused" or "inactive"), then `Can pause if needed` (how many are running or idle).
  Tile: nothing paused → result "Ready to pause", sub "N jobs can wait if memory gets short"
  ("1 job can wait ..."), ok, "Nothing paused"; some paused → result "N paused", sub "They
  resume when memory clears", attention, "Paused". When `background` is `null`: no steps,
  result "Could not read", sub "Background jobs could not be checked", unknown, "Unknown".
- swap: `Compressed swap size`, `In use`, `Compression` ("3.1 to 1", "none" without zram),
  `Last-resort limit` (oomd swap limit, "90%", "unknown"). Tile: result "16% used", sub
  "1.2 of 8.0 GB"; tone ok below 50%, else attention; chip "Fine" below 50%, "Filling" below
  80%, "Nearly full" from 80% (both attention). With no swap: "No swap", "Swap is turned off",
  ok, "Fine".
- safety: `Memory Guard watching` ("on", "off" or "unknown"), `Early-warning triggers`
  ("armed" or "off", from `guard.triggers`), `systemd-oomd, the last resort` ("on", "off" or
  "unknown"), `oomd steps in at` ("50% for 10 s", "unknown"). Tile: anything off → result names
  what is off ("Memory Guard is off" or "Early warnings are off", and "systemd-oomd is off",
  joined with "and"), sub "Part of the safety net is not running", attention, "Off"; otherwise
  if anything could not be read → "Could not read every part", "Guard first, oomd last",
  unknown, "Unknown"; otherwise all on → "All on", "Guard first, oomd last", ok, "On".
- history: `Slowdowns, last 7 days`, `Pauses`, `Warnings`, `Apps closed by oomd` ("unknown"
  when null). Tile: result "No freezes" when slowdowns is 0 else "1 slowdown" / "N slowdowns",
  sub "in the last 7 days"; tone ok and chip "Quiet", or when warnings > 0 attention and chip
  "1 warning" / "N warnings".
- done: `tone` is `ok` when every tile is ok, else `attention`. Headline, by memory level:
  - level ok, every tile ok: "Memory is in good shape. Nothing needs you."
  - level ok, some tiles are attention or unknown: "Memory is in good shape. One thing needs a look." for
    one tile, "N things need a look." for N tiles ("Memory is in good shape. 3 things need a
    look."). Tiles with tone attention or unknown both count.
  - mild: "Memory is tight. Closing one app would help."
  - high: "Memory is nearly full. Close an app now."

## `close <group-id>`

Stops every unit of that group (`systemctl --user stop`): the app is asked to quit (SIGTERM).
Refused (exit 1) for unknown ids ("No app with that name is running."), for terminals ("Konsole
cannot be closed from Memory Guard: closing a terminal ends everything running in it."), for anything
else not `closable` ("<name> cannot be closed from Memory Guard."), and when systemctl fails ("<name>
did not close."). Prints `{"ok": true, "closed": "Google Chrome", "freed": 4100000000}` (`freed` =
its memory before). Logged as an action: "Closed Google Chrome, freeing 3.8 GB." (a group under 0.05 GB: "freeing under
0.1 GB") (the watchdog's
notification button adds "from the notification").

## `pause` / `resume`

`pause` freezes every pausable unit that is running or idle (`systemctl --user freeze`),
recording `by: "user"` in `paused.json` before each freeze (the record is dropped if the freeze
fails). It refuses to freeze anything else: the guard itself, anything in `session.slice`,
containers, and any app in `app.slice`. `resume` thaws everything in `paused.json` (guard's and
user's), and any pausable unit that is frozen with no entry there (left by a crash); entries
naming any other unit are dropped without a thaw and logged as ignored. Prints
`{"ok": true, "paused": [...]}` / `{"ok": true, "resumed": [...]}` (unit names). `pause` exits 1
with `ok: false` when systemd could not be asked ("Could not ask systemd about the background jobs.") or a freeze failed
("Could not pause file indexing."; `paused` still lists what was frozen). `resume` exits 1 with
`{"ok": false, "resumed": [...], "error": "Could not resume file indexing."}` when a unit it tried to
thaw is still frozen (the others are still thawed, and its record stays in `paused.json`). Logged.
`status` and `pause` first thaw any user pause older than 2 hours (and, when the watchdog is not
running, any guard pause older than 30 minutes), so an expired pause ends even with the watchdog down. This is best effort: while a pause or resume
is under way it is skipped (the next `status` tries again), and a state directory that cannot be
written does not stop the command. A freeze that times out but still lands keeps its record.

## `log [--days N]`

`{"entries": [ ... ]}`: the log lines of the last N days (default 7, N at least 1), newest first,
at most 500. Each entry has `time` and `kind`: `snapshot` or `trigger` (memory, swap, pressure,
top 5 groups as id, name and bytes, level; triggers also say which: `trigger` is `mild` or
`high`) or `action`. Actions carry `action` (`pause`, `resume`, `close`, `notify` or `start`),
`what` (a plain sentence: "Paused file indexing and the Shield scan. Memory pressure 12%."),
and by kind of action: `units` and `by` (pause: `by` is `guard` or `user`), `units` (resume; an
empty `units` and `ignored` when `paused.json` named a unit Memory Guard does not pause), `group`,
`units` and `freed` (close).

## `settings`

Changes the settings file (see "Settings" under 1.1.0 below).

- `settings` prints `{"ok": true, "settings": {…}}` (the cleaned settings).
- `settings pause on|off` (`pauseBackground`), `settings warn on|off` (`warnLow`), `settings mute
  <id>`, `settings unmute <id>`, `settings budget <id> <GB>` (a number with at most one decimal,
  0.25–1024, e.g. `4` or `4.5`; stored as round(GB × 2^30) bytes), `settings budget <id> off`:
  change one field, save, print the same object.
- Logged as an action `settings` with a plain sentence: "Turned on pausing background work." /
  "Turned off …", "Turned on warnings when memory is nearly full." / "Turned off …", "Muted
  warnings for Google Chrome.", "Unmuted warnings for Google Chrome.", "Set a 4.0 GB budget for
  Google Chrome.", "Removed the budget for Google Chrome.", naming the app by its current group name
  when it is running, else by its id. A log that cannot be written does not undo a saved change.
- An id that fails `settings.ID_RE`, a GB value that is malformed or out of range, or any other
  argument is a usage error (exit 2, nothing changes). A save that fails prints `{"ok": false,
  "error": "Could not save Memory Guard's settings."}`, exit 1.

## The watchdog (`novrin-memory-guard-daemon`)

- Registers PSI triggers on `/proc/pressure/memory`: mild `some 150000 2000000`, high
  `some 500000 2000000` (unprivileged triggers need a 2 s window) and waits with `poll` (POLLPRI).
  No busy loop: the only timer is a 60 s snapshot. If the triggers cannot be registered it logs
  that, shows `triggers` as `off` and checks every minute instead.
- Level: `high` when some avg10 ≥ 25 or full avg10 ≥ 10 or available < 5% of total; `mild`
  when some avg10 ≥ 7.5 or available < 10%; else `ok`. A fired trigger counts as at least that
  level.
- Settings (`settings.json`, read on every snapshot and trigger): with `pauseBackground` off the
  watchdog pauses nothing (it still warns) and on its next snapshot thaws what it had paused
  ("Resumed file indexing. Pausing background work was turned off."); user pauses still work. With
  `warnLow` off there is no "Memory is running low" notification. Muted app ids get no growing-app or
  budget notification and are not offered as the low-memory Close.
- mild (or high): freeze the pausable units that are running or idle, `by: "guard"`. Pausable:
  `kde-baloo.service`, `novrin-shield-scan.service`, `novrin-shield-realtime.service`, and
  nothing else. Containers (`libpod-*.scope`) are never paused; neither is anything else in
  `app.slice` or `session.slice`, or the guard itself. A unit thawed after the 30 minute cap is
  not paused again for 30 minutes (the cooldown lasts until the guard restarts).
- high: one notification at most every 10 min (`notify-send --app-name="Memory Guard"
  --icon=org.novrin.memoryguard --action=close="Close <short name>" --action=open="Open Memory
  Guard" --wait`, run without blocking the loop): title "Memory is running low", body "Biggest
  now: <top 3 with sizes>. Background work is paused." (the last sentence is left out when
  `pauseBackground` is off). The Close button is offered for the biggest closable group that is not
  muted only, and is left out when there is none; it runs the `close` path for that group (which
  checks again that it is closable). Open runs `plasmawindowed org.novrin.memoryguard`. Every
  notification below goes the same way: `notify-send --wait` run without blocking the loop, the
  body HTML-escaped, one thread waiting for the answer.
- Growth: on each 60 s snapshot the watchdog records every listed group's bytes in `growth.json`
  (state folder): `{"samples": [{"time": "<iso>", "groups": {"<id>": <bytes>, …}}, …]}`, keeping 35
  minutes, written with `write_json` (compact: no indent or spaces) at most once a minute. `grew` for a group = bytes now − bytes in
  the oldest sample that is at least 30 minutes old and contains the group; `null` if there is none,
  when the group is missing from the newest sample, or when the newest sample is over 150 s old (no
  watchdog). Samples survive a restart.
- Growing-app warning (each 60 s snapshot): an app (`kind` `app`) whose `grew` ≥ 1.5 GB, whose bytes
  now ≥ 2 GB, that did not shrink by more than 256 MB between any two samples in the window (from
  the sample `grew` is measured from to now), and is not muted. At most one per app per 2 hours
  (kept in memory). Title "<Name> keeps growing", body "<Name> grew <x.x> GB in 30 minutes and now
  uses <y.y> GB. Closing and reopening it gives the memory back." Buttons: `close` "Close <short>"
  (only when closable), `mute` "Don't warn about <short>" (runs `settings.mute`, which like
  `settings mute` changes the file under `settings.lock`; offered only for an id `settings.ID_RE` accepts, logged as action `settings`: "Muted warnings for <Name> from the notification."),
  `open` "Open Memory Guard". Logged as action `growing` with `group`, `bytes`, `grew`.
- Budgets (each 60 s snapshot): a group over its budget that is not muted gets one notification,
  then none until it falls under 90% of its budget (re-armed; a group that is not running counts as
  0 bytes) and not more than once per 30 minutes per group. Title "<Name> is over its budget", body
  "<Name> uses <x.x> GB, over the <y.y> GB budget you set." Buttons close (when closable), mute,
  open, as above. Logged as action `budget` with `group`, `bytes`, `budget`. Nothing is throttled
  or closed: a budget only warns.
- When systemd-oomd closes an app (each 60 s snapshot): the watchdog reads new systemd-oomd lines
  (`journalctl -u systemd-oomd -o json --no-pager -q --after-cursor <cursor>`; with no cursor yet,
  `--since -2min`; the cursor of the last entry read is kept in `daemon.json` as `oomdCursor`, so a
  restart reads on from there; if `journalctl` fails while reading on from a cursor, which it does for
  a cursor it rejects, the cursor is cleared and the next snapshot starts again with `--since -2min`). For each `Killed <cgroup path> due to …` line whose path is below
  this user's `/user.slice/user-<uid>.slice/user@<uid>.service/`: it names the group as `status`
  would from the unit at the end of the path (an app scope or service gives the app's name, a
  container its container name, else the unit name) and logs action `oomd` with `group` and `what`
  ("systemd-oomd closed Google Chrome, to keep the desktop running."), timed at the entry's own
  `__REALTIME_TIMESTAMP` (old kills too, such as those read after the guard was stopped for days).
  The first 3 such lines of a snapshot that are under 2 minutes old are also notified: title "Memory ran out", body "To keep the desktop running, the system
  closed <Name>. Unsaved work in it may be lost." (when the reason mentions swap: "… closed <Name>
  because swap was nearly full. …"), button `open` only. Kills under other users or outside the
  user manager are ignored. If the journal cannot be read, nothing happens (no error).
  `history.oomdKills` is unchanged. Each snapshot runs `journalctl` once at most.
- Thaw what the guard froze when memory has been calm for 60 s: on a snapshot, some avg10 under
  2% (or no PSI readable) and level `ok`, for a full minute (any trigger starts the wait again). Thaw anything the
  guard froze 30 min ago regardless (user pauses: 2 h), logging why. On start, thaw only what an
  earlier run of the guard left in `paused.json` (not the user's pauses) and any pausable unit
  frozen with no entry there. On SIGTERM/exit, thaw what the guard froze (the unit's
  `ExecStopPost` runs `novrin-memory-guard resume` as a backstop, and that thaws everything in `paused.json` and any frozen pausable unit with no entry).
- Never kills, never stops a unit on its own, never changes oomd settings. Growth and budgets only
  warn; an app is closed only from a notification's Close button the user clicks.
- Log: a snapshot line every 60 s and on a trigger (memory, swap, pressure, top 5 groups,
  level; a trigger line only when the level changes, else at most one per level every 30 s), action lines for every freeze/thaw/notify/close and for
  `growing`, `budget`, `oomd` and a mute from a notification (`settings`). Trigger and action lines are
  flushed and fsynced. Rotation at 10 MB.
- Writes `daemon.json` (`pid`, `since`, `heartbeat`, `triggers`, `oomdCursor`) on every snapshot, read by
  `status` and so by `check`'s safety tile. On a clean stop it writes `triggers: "off"`.

### The user unit (`novrin-memory-guard.service`)

- `WantedBy=plasma-workspace.target`, `PartOf=graphical-session.target`, `After=plasma-plasmashell.service`,
  `ConditionUser=!plasma-setup` (not in the first-run setup session).
- `ExecStart=/usr/libexec/novrin-memory-guard-daemon`, `ExecStopPost=/usr/bin/novrin-memory-guard resume`,
  `Restart=on-failure`, `RestartSec=10`.
- `CPUQuota=25%` and `TasksMax=32` keep the guard small.
- There is deliberately no `MemoryHigh` or `MemoryMax` on any unit: systemd-oomd would count the
  reclaim stall the ceiling causes as memory pressure and could kill the throttled cgroup.
- `ManagedOOMPreference=avoid` asks systemd-oomd to pass over the guard when it picks a cgroup.
  It is a request: oomd may ignore it for cgroups the user owns, so the guard does not rely on it.

## Settings, growth and the window (1.1.0)

### Settings file (`linux/share/novrin_memory_guard/settings.py`)

`${XDG_CONFIG_HOME:-~/.config}/novrin-memory-guard/settings.json`:
`{"pauseBackground": true, "warnLow": true, "muted": ["<group id>"], "budgets": {"<group id>": <bytes>}}`.
Defaults: both switches on, nothing muted, no budgets. `settings.load()` never fails: a missing or
broken file or field means that field's default. Budgets are 0.25 GB to 1 TB; ids match
`settings.ID_RE`. The command and the watchdog's "Don't warn about …" button (`settings.mute`) write
the file: each read-modify-write holds `settings.lock` (flock, next to `settings.json`), and the write
itself is atomic (`settings.save`). The mute button is offered only for an id `settings.ID_RE`
accepts; `settings.mute` raises `ValueError` for any other.

- `pauseBackground` off: the watchdog pauses nothing (it still warns), and on its next snapshot it
  thaws what it had paused ("Resumed … Pausing background work was turned off."). User pauses
  (`pause`) still work.
- `warnLow` off: no "Memory is running low" notification. Growing-app, budget and oomd notices are
  not affected (they have their own mute).
- `muted`: no growing-app or budget notification for those app ids, and the low-memory notification
  does not offer to close them. They still appear everywhere in the window.

### `status` changes

- Each group gains `"grew"` (bytes, can be negative: its growth over the last 30 minutes, from the
  watchdog's samples; `null` with under 30 minutes of samples or no watchdog), `"budget"` (bytes or
  `null`) and `"over"` (true when `budget` is set and `bytes` > `budget`). Budgets come from
  settings; growth from `growth.json` (see the watchdog).

### Window and tray

- Tray (compact representation): `status --brief` every 30 s while the widget exists (including
  when the window is closed; nothing else polls while closed). The tray icon gets an amber dot
  (`Tokens` amber) when `level` is `mild` or `high` or `overBudget` is not empty;
  `Plasmoid.status` becomes NeedsAttentionStatus then (so the tray shows it even when hidden),
  ActiveStatus otherwise. Tooltip: main "Memory Guard", sub "<x.x> GB free · pressure <low|rising|
  high>" plus "· <Name> over budget" (first one) when any.
- Settings sheet: a fifth rail button (gear, after the log) opens a Sheet: two switches ("Pause
  background work when memory gets short", "Warn me when memory is nearly full"), a "Budgets" list
  (each of the current top apps of kind app, with its size, its budget or "No budget", and −/+
  buttons in 0.5 GB steps from 0.5 GB, plus "Remove"; existing budgets for apps not running are
  listed too), and a "Muted" list (each muted id/name with "Unmute"). Each change runs the
  `settings` command and shows its error the way the Background tile does.
- Top apps: the apps tile steps show "4.1 GB · +2.1 GB in 30 min" when `grew` ≥ 0.5 GB, and
  "4.6 of 4.0 GB budget" when a budget is set; the Close sheet shows the same; terminals and
  containers show their reason ("Terminal: closing it ends what runs in it") with no Close button.
  The apps tile is attention with chip "Over budget" when any group is over budget (this wins over
  "Large").
