# `novrin-memory-guard`: command and JSON contract

The window (Plasma widget) and the watchdog share this contract. Every command prints JSON on
stdout (one object, or JSON lines for `check`) and exits 0 on success, 1 on a refused or failed
action (still printing `{"ok": false, "error": "<plain sentence>"}`), 2 on a usage error (the
error is the line `Use: novrin-memory-guard status | check [--pace MS] | close <id> | pause |
resume | log [--days N]`).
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
modules are `cli`, `report`, `units`, `readers`, `actions`, `state`, `daemon`, `env` and `fmt`.

State: `${XDG_STATE_HOME:-~/.local/state}/novrin-memory-guard/` holds
- `log.jsonl` (rotated to `log.1.jsonl` at 10 MB),
- `paused.json` (`{"units": {"<unit>": {"by": "guard"|"user", "since": "<time>"}}}`: what the guard
  or the user froze, and when),
- `daemon.json` (the watchdog's heartbeat: `pid`, `since`, `heartbeat`, `triggers`),
- `cpu.json` (CPU samples used to tell "idle" from "running"; see `status`),
- `.lock` (serialises changes to `paused.json` between the watchdog and the command).

Test seams (environment): `NOVRIN_MG_PROC` (default `/proc`), `NOVRIN_MG_SYS` (default `/sys`),
`NOVRIN_MG_CGROUP` (default `/sys/fs/cgroup/user.slice/user-$UID.slice`), `NOVRIN_MG_SYSTEMCTL`
(default `systemctl`), `NOVRIN_MG_OOMCTL` (default `oomctl`), `NOVRIN_MG_NOTIFY` (default
`notify-send`), `NOVRIN_MG_PODMAN` (default `podman`), `NOVRIN_MG_JOURNALCTL` (default
`journalctl`), `XDG_STATE_HOME`, `XDG_DATA_DIRS`/`XDG_DATA_HOME` (to find .desktop names).

## `status`

```json
{
  "version": "1.0.0",
  "time": "2026-12-14T19:20:00+00:00",
  "level": "ok",
  "memory": {"total": 16000000000, "available": 3600000000, "used": 12400000000},
  "swap": {"total": 8589934592, "used": 1288490188, "zram": {"original": 3900000000, "compressed": 1500000000}},
  "pressure": {"some": {"avg10": 4.1, "avg60": 2.0, "avg300": 0.9}, "full": {"avg10": 1.2, "avg60": 0.5, "avg300": 0.2}},
  "groups": [
    {"id": "com.google.Chrome", "name": "Google Chrome", "kind": "app", "bytes": 4100000000,
     "units": ["app-com.google.Chrome-4756.scope", "app-com.google.Chrome-58741.scope"], "closable": true}
  ],
  "groupCount": 38,
  "background": [
    {"unit": "kde-baloo.service", "name": "File indexing", "state": "running", "pausedBy": null, "pausedSince": null}
  ],
  "oomd": {"active": true, "pressureLimit": 50.0, "pressureDurationSec": 10, "swapLimit": 90.0},
  "guard": {"running": true, "since": "2026-12-14T08:00:00+00:00", "triggers": "armed"},
  "history": {"days": 7, "warnings": 1, "pauses": 2, "slowdowns": 1, "oomdKills": 0}
}
```

- `level`: `ok`, `mild` or `high` (the same rules the watchdog uses, below).
- `swap.zram`: `null` when swap is not on zram. `pressure`: `null` when `/proc/pressure/memory`
  cannot be read.
- `groups`: the user's cgroups by `memory.current`, largest first, at most 10; `groupCount` is
  how many there are in all. App scopes and services under `app.slice` are merged by app id
  (`app-<id>-<n>.scope`, `app-<id>@<x>.service`, `\x2d` unescaped, a leading `flatpak-` or
  `gnome-` dropped); `name` from the app's .desktop `Name=`, else the id. Containers
  (`libpod-<hash>.scope`) have `kind` `container` and `name` from `podman inspect`
  (`"<name> (container)"`), else `"Container <hash12>"`. Anything else is `kind` `service` and
  is named after its unit. `session.slice`, `init.scope` and the guard itself are never listed.
- `closable` is true only for launched apps: `kind` `app`, that is `app-<id>-<n>.scope` and
  `app-<id>@<x>.service` in `app.slice`. Plain services in `app.slice`, anything in a session
  scope, and containers are listed but `closable` is false. Containers hold the user's terminal
  and Claude Code sessions, so they are never closable and never pausable.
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
  systemctl could not answer. `guard.since` is when the watchdog started (`null` unless
  running). `guard.triggers` is `"armed"` only when the guard is not known to be stopped and
  `daemon.json` says `armed` with a heartbeat at most 150 s old; otherwise `"off"`.
- `history`: counted from the log over 7 days. `warnings` = warning notifications,
  `pauses` = pause actions, `slowdowns` = times the logged level went to `high` from something
  else; `oomdKills` from `journalctl -u systemd-oomd --since -7d` lines that say Killed, `null`
  when unreadable.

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
Refused (exit 1) for unknown ids ("No app with that name is running.") and for anything not
`closable` ("<name> cannot be closed from Memory Guard."), and when systemctl fails ("<name> did
not close."). Prints `{"ok": true, "closed": "Google Chrome", "freed": 4100000000}` (`freed` =
its memory before). Logged as an action: "Closed Google Chrome, freeing 3.8 GB." (the watchdog's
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
("Could not pause file indexing."; `paused` still lists what was frozen). Logged.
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

## The watchdog (`novrin-memory-guard-daemon`)

- Registers PSI triggers on `/proc/pressure/memory`: mild `some 150000 2000000`, high
  `some 500000 2000000` (unprivileged triggers need a 2 s window) and waits with `poll` (POLLPRI).
  No busy loop: the only timer is a 60 s snapshot. If the triggers cannot be registered it logs
  that, shows `triggers` as `off` and checks every minute instead.
- Level: `high` when some avg10 ≥ 25 or full avg10 ≥ 10 or available < 5% of total; `mild`
  when some avg10 ≥ 7.5 or available < 10%; else `ok`. A fired trigger counts as at least that
  level.
- mild (or high): freeze the pausable units that are running or idle, `by: "guard"`. Pausable:
  `kde-baloo.service`, `novrin-shield-scan.service`, `novrin-shield-realtime.service`, and
  nothing else. Containers (`libpod-*.scope`) are never paused; neither is anything else in
  `app.slice` or `session.slice`, or the guard itself. A unit thawed after the 30 minute cap is
  not paused again for 30 minutes (the cooldown lasts until the guard restarts).
- high: one notification at most every 10 min (`notify-send --app-name="Memory Guard"
  --icon=org.novrin.memoryguard --action=close="Close <short name>" --action=open="Open Memory
  Guard" --wait`, run without blocking the loop): title "Memory is running low", body "Biggest
  now: <top 3 with sizes>. Background work is paused." The Close button is offered for the biggest
  closable group only, and is left out when none is closable; it runs the `close` path for that
  group. Open runs `plasmawindowed org.novrin.memoryguard`.
- Thaw what the guard froze when memory has been calm for 60 s: on a snapshot, some avg10 under
  2% (or no PSI readable) and level `ok`, for a full minute (any trigger starts the wait again). Thaw anything the
  guard froze 30 min ago regardless (user pauses: 2 h), logging why. On start, thaw only what an
  earlier run of the guard left in `paused.json` (not the user's pauses) and any pausable unit
  frozen with no entry there. On SIGTERM/exit, thaw what the guard froze (the unit's
  `ExecStopPost` runs `novrin-memory-guard resume` as a backstop, and that thaws everything in `paused.json` and any frozen pausable unit with no entry).
- Never kills, never stops a unit on its own, never changes oomd settings.
- Log: a snapshot line every 60 s and on a trigger (memory, swap, pressure, top 5 groups,
  level; a trigger line only when the level changes, else at most one per level every 30 s), action lines for every freeze/thaw/notify/close. Trigger and action lines are
  flushed and fsynced. Rotation at 10 MB.
- Writes `daemon.json` (`pid`, `since`, `heartbeat`, `triggers`) on every snapshot, read by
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
