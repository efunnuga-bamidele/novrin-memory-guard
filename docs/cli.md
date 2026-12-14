# `novrin-memory-guard`: command and JSON contract

The window (Plasma widget) and the watchdog share this contract. Every command prints JSON on
stdout (one object, or JSON lines for `check`) and exits 0 on success, 1 on a refused or failed
action (still printing `{"ok": false, "error": "<plain sentence>"}`), 2 on a usage error.
Sizes are bytes (integers); percentages are numbers 0–100; times are ISO 8601 with offset.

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
`/usr/share/novrin-memory-guard`. Python 3.12 or later, standard library only.

State: `${XDG_STATE_HOME:-~/.local/state}/novrin-memory-guard/` holds `log.jsonl` (rotated to
`log.1.jsonl` at 10 MB) and `paused.json` (what the guard or the user froze, and when).

Test seams (environment): `NOVRIN_MG_PROC` (default `/proc`), `NOVRIN_MG_CGROUP` (default
`/sys/fs/cgroup/user.slice/user-$UID.slice`), `NOVRIN_MG_SYSTEMCTL` (default `systemctl`),
`NOVRIN_MG_OOMCTL` (default `oomctl`), `NOVRIN_MG_NOTIFY` (default `notify-send`),
`NOVRIN_MG_PODMAN` (default `podman`), `XDG_STATE_HOME`, `XDG_DATA_DIRS`/`XDG_DATA_HOME`
(to find .desktop names).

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
  "guard": {"running": true, "since": "2026-12-14T08:00:00+00:00"},
  "history": {"days": 7, "warnings": 1, "pauses": 2, "slowdowns": 1, "oomdKills": 0}
}
```

- `level`: `ok`, `mild` or `high` (the same rules the watchdog uses, below).
- `groups`: the user's cgroups by `memory.current`, largest first, at most 10. App scopes and
  services under `app.slice` are merged by app id (`app-<id>-<n>.scope`, `app-<id>@<x>.service`,
  `\x2d` unescaped); `name` from the app's .desktop `Name=`, else the id. Containers
  (`libpod-<hash>.scope`) have `kind` `container` and `name` from `podman inspect`
  (`"<name> (container)"`), else `"Container <hash12>"`. `session.slice`, `init.scope` and the guard
  itself are never listed. `closable` is false for those not in `app.slice` or a container.
- `background[].state`: `running`, `idle` (unit active but under 2% CPU over the last 2 min),
  `paused` or `inactive`; units not installed are left out.
- `oomd`: parsed from `oomctl` (read-only, no root): `Swap Used Limit`, and the
  `Memory Pressure Limit` / `Duration` of the `user@$UID.service` cgroup. `null` fields when
  `oomctl` fails; `active` from `systemctl is-active systemd-oomd`.
- `guard.running`: `systemctl --user is-active novrin-memory-guard.service`.
- `history`: counted from the log over 7 days (`warnings` = high-level notifications,
  `pauses` = pause actions, `slowdowns` = times the level reached `high`); `oomdKills` from
  `journalctl -u systemd-oomd --since -7d` lines that say Killed, `null` when unreadable.

## `check [--pace MS]`

Streams JSON lines. `--pace` waits MS milliseconds between step events so the window can animate
(the window uses 350; default 0). Tiles in order: `memory`, `apps`, `background`, `swap`,
`protection`, `history`.

```
{"event": "start", "tiles": ["memory", "apps", "background", "swap", "protection", "history"]}
{"event": "step", "tile": "memory", "label": "In use", "value": "11.2 of 15.0 GB"}
...
{"event": "tile", "tile": "memory", "result": "3.4 GB free", "sub": "Pressure is low", "tone": "ok", "chip": "Healthy"}
...
{"event": "done", "tone": "ok", "headline": "Memory is in good shape. Nothing needs you."}
```

Steps per tile (labels are fixed text; values are formatted with one decimal and GB, or %):

- memory: `In use` ("11.2 of 15.0 GB"), `Pressure, last 10 s` ("4%"), `Pressure, last 5 min`,
  `Free for new apps` (available). Tile: result "3.4 GB free"; sub/tone/chip by level:
  ok → "Pressure is low", ok, "Healthy"; mild → "Pressure is rising", attention, "Tight";
  high → "Pressure is high", bad, "Very tight".
- apps: one step per group, top 4 (label = name, value = size). Tile: result "Chrome, 4.1 GB"
  (the first word of the name), sub "Biggest of N apps"; tone attention and chip "Large" when the
  top group holds over 30% of total memory, else ok and "Normal".
- background: one step per installed pausable unit (label = name, value = state word:
  "running", "idle", "idle 25 min" for containers, "paused"), then `Can pause if needed` (count).
  Tile: nothing paused → result "Ready to pause", sub "N jobs can wait if memory gets short",
  ok, "Nothing paused"; some paused → result "N paused", sub "They resume when memory clears",
  attention, "Paused".
- swap: `Compressed swap size`, `In use`, `Compression` ("3.1 to 1"), `Last-resort limit`
  (oomd swap limit, "90%"). Tile: result "16% used", sub "1.2 of 7.7 GB"; tone ok below 50%,
  attention below 80%, else bad; chip "Fine" / "Filling" / "Nearly full".
- protection: `Memory Guard watching` (on/off), `Early-warning triggers` (armed/off, from the
  daemon's state file heartbeat), `systemd-oomd, the last resort` (on/off), `oomd steps in at`
  ("50% for 10 s"). Tile: all on → "All on", "Guard first, oomd last", ok, "On"; else result
  names what is off, bad, "Off".
- history: `Slowdowns, last 7 days`, `Pauses`, `Warnings`, `Apps closed by oomd` ("unknown"
  when null). Tile: result "No freezes" when slowdowns is 0 else "N slowdowns", sub
  "in the last 7 days"; tone ok, or attention when warnings > 0; chip "Quiet" or "N warnings".
- done: tone = worst tile tone; headline: ok → "Memory is in good shape. Nothing needs you.";
  attention → "Memory is tight. Closing one app would help."; bad → "Memory is nearly full.
  Close an app now."

## `close <group-id>`

Stops every unit of that group (`systemctl --user stop`): the app is asked to quit (SIGTERM).
Refused (exit 1) for unknown ids and for anything not `closable`. Prints
`{"ok": true, "closed": "Google Chrome", "freed": 4100000000}` (`freed` = its memory before).
Logged as an action.

## `pause` / `resume`

`pause` freezes every pausable unit that is running or idle (`systemctl --user freeze`),
recording `pausedBy: "user"`. `resume` thaws everything in `paused.json` (guard's and user's).
Prints `{"ok": true, "paused": [...]}` / `{"ok": true, "resumed": [...]}`. Logged.

## `log [--days N]`

`{"entries": [ ... ]}`: the log lines of the last N days (default 7), newest first, at most 500.
Each entry: `{"time", "kind": "snapshot"|"trigger"|"action", ...}`; actions carry `"what"`, a
plain sentence ("Paused file indexing and the Shield scan. Memory pressure 12%.").

## The watchdog (`novrin-memory-guard-daemon`)

- Registers PSI triggers on `/proc/pressure/memory`: mild `some 150000 2000000`, high
  `some 500000 2000000` (unprivileged triggers need a 2 s window) and waits with `poll` (POLLPRI).
  No busy loop: the only timer is a 60 s snapshot.
- Level: `high` when some avg10 ≥ 25 or full avg10 ≥ 10 or available < 5% of total; `mild`
  when some avg10 ≥ 7.5 or available < 10%; else `ok`.
- mild (or high): freeze the pausable units that are running or idle (containers only when
  idle), `pausedBy: "guard"`. Pausable: `kde-baloo.service`, `novrin-shield-scan.service`,
  `novrin-shield-realtime.service`, and idle `libpod-*.scope` containers. Never anything in
  `app.slice` or `session.slice`, never itself.
- high: one notification at most every 10 min (`notify-send --app-name="Memory Guard"
  --icon=org.novrin.memoryguard --action=close="Close <first word>" --action=open="Open Memory
  Guard" --wait`, run without blocking the loop): title "Memory is running low", body "Biggest
  now: <top 3 with sizes>. Background work is paused." The close action runs the `close` path
  for the top group; open runs `plasmawindowed org.novrin.memoryguard`.
- Thaw what the guard froze when some avg10 stays under 2% for 60 s; thaw anything frozen for
  30 min regardless (user pauses: 2 h), logging why. On start, thaw what an earlier run left in
  `paused.json`; on SIGTERM/exit, thaw what it froze (the unit's `ExecStopPost` runs
  `novrin-memory-guard resume` as a backstop).
- Never kills, never stops a unit on its own, never changes oomd settings.
- Log: a snapshot line every 60 s and on each trigger (memory, swap, pressure, top 5 groups,
  level), action lines for every freeze/thaw/notify/close. Trigger and action lines are
  flushed and fsynced. Rotation at 10 MB.
- Writes a heartbeat (`heartbeat` time and `triggers: "armed"`) into `paused.json`'s sibling
  `daemon.json` every snapshot, read by `check`'s protection tile.
