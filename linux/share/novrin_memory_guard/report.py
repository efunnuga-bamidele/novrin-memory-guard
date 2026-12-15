"""The status object and the check's step events."""

import time

from . import VERSION, env, fmt, growth, readers, settings, state, units

TILES = ["memory", "apps", "background", "swap", "safety", "history"]
HEARTBEAT_FRESH = 150  # seconds: the watchdog writes one every 60 s


def history(entries):
    """Counts over log entries (any order): warnings, pauses, slowdowns (times the level reached high)."""
    warnings = sum(1 for e in entries if e.get("kind") == "action" and e.get("action") == "notify")
    pauses = sum(1 for e in entries if e.get("kind") == "action" and e.get("action") == "pause")
    timed = sorted((state.parse_time(e.get("time")) or 0, i, e) for i, e in enumerate(entries)
                   if e.get("kind") in ("snapshot", "trigger") and e.get("level"))
    slowdowns, prev = 0, None
    for _, _, e in timed:
        if e["level"] == "high" and prev != "high":
            slowdowns += 1
        prev = e["level"]
    return {"warnings": warnings, "pauses": pauses, "slowdowns": slowdowns}


def oomd_kills():
    r = env.run([env.tool("journalctl"), "-u", "systemd-oomd", "--since", "-7d", "--no-pager", "-q", "-o", "cat"],
                timeout=20)
    if r is None or r.returncode != 0:
        return None
    if "insufficient permissions" in r.stderr.lower():
        return None
    return sum(1 for line in r.stdout.splitlines() if "Killed" in line)


def guard_running():
    return readers.is_active([env.tool("systemctl"), "--user", "is-active", env.GUARD_UNIT])


def triggers_armed(daemon, running, now):
    beat = state.parse_time(daemon.get("heartbeat"))
    return (running is not False and daemon.get("triggers") == "armed" and beat is not None
            and 0 <= now - beat <= HEARTBEAT_FRESH)


ASK = object()  # status(running=ASK): ask systemctl whether the watchdog runs


def budgeted(grps, budgets):
    """Adds each group's `budget` (bytes or None) and `over`; returns the ids over budget."""
    for g in grps:
        g["budget"] = budgets.get(g["id"])
        g["over"] = g["budget"] is not None and g["bytes"] > g["budget"]
    return [g["id"] for g in grps if g["over"]]


def brief(now=None, running=ASK):
    """What the tray polls every 30 s: no group names, no background jobs, one systemctl call. With
    budgets set, only the budgeted groups are sized (units.sizes: no podman, few .desktop lookups)."""
    now = time.time() if now is None else now
    mem = readers.memory()
    psi = readers.pressure()
    budgets = settings.load()["budgets"]
    sized = units.sizes(units.walk(), budgets) if budgets else {}
    over = [gid for gid, used in sorted(sized.items(), key=lambda s: (-s[1], s[0])) if used > budgets[gid]]
    return {"version": VERSION, "time": state.now_iso(now), "level": readers.level(mem, psi), "memory": mem,
            "pressure": psi, "overBudget": over,
            "guard": {"running": guard_running() if running is ASK else running}}


def status(now=None, running=ASK):
    now = time.time() if now is None else now
    info = readers.meminfo()
    mem = readers.memory(info)
    psi = readers.pressure()
    all_units = units.walk()
    grps = units.groups(all_units)
    prefs = settings.load()
    over = budgeted(grps, prefs["budgets"])
    running = guard_running() if running is ASK else running
    daemon = state.load_daemon()
    counts = history(state.read_log(7, now=now, limit=10 ** 9))
    growth.annotate(grps[:10], now)
    return {
        "version": VERSION,
        "time": state.now_iso(now),
        "level": readers.level(mem, psi),
        "memory": mem,
        "swap": readers.swap(info),
        "pressure": psi,
        "groups": grps[:10],
        "groupCount": len(grps),
        "background": units.background(all_units, now=now),
        "oomd": readers.oomd(),
        "guard": {"running": running, "since": daemon.get("since") if running else None,
                  "triggers": "armed" if triggers_armed(daemon, running, now) else "off"},
        "history": {"days": 7, **counts, "oomdKills": oomd_kills()},
        "settings": prefs,
        "overBudget": over,
    }


# --- check -----------------------------------------------------------------------------------------

def _tile(tile, result, sub, tone, chip):
    return {"event": "tile", "tile": tile, "result": result, "sub": sub, "tone": tone, "chip": chip}


def _memory(st):
    mem, psi = st["memory"], st["pressure"]
    steps = [("In use", f"{fmt.gb(mem['used'])} of {fmt.size(mem['total'])}"),
             ("Pressure, last 10 s", fmt.pct(psi["some"]["avg10"] if psi else None)),
             ("Pressure, last 5 min", fmt.pct(psi["some"]["avg300"] if psi else None)),
             ("Free for new apps", fmt.size(mem["available"]))]
    sub, tone, chip = {"ok": ("Pressure is low", "ok", "Healthy"),
                       "mild": ("Pressure is rising", "attention", "Tight"),
                       "high": ("Pressure is high", "attention", "Very tight")}[st["level"]]
    return steps, _tile("memory", f"{fmt.size(mem['available'])} free", sub, tone, chip)


def _apps(st):
    grps = st["groups"]
    steps = [(g["name"], fmt.size(g["bytes"])) for g in grps[:4]]
    if not grps:
        return steps, _tile("apps", "No apps found", "Nothing to measure", "ok", "Normal")
    top = grps[0]
    large = top["bytes"] > 0.30 * (st["memory"]["total"] or 1)
    chip = "Over budget" if st.get("overBudget") else "Large" if large else "Normal"
    return steps, _tile("apps", f"{units.short_name(top)}, {fmt.size(top['bytes'])}",
                        f"Biggest of {fmt.plural(st['groupCount'], 'app', 'apps')}",
                        "ok" if chip == "Normal" else "attention", chip)


def _background(st):
    jobs = st["background"]
    if jobs is None:
        return [], _tile("background", "Could not read", "Background jobs could not be checked", "unknown",
                         "Unknown")
    steps = [(j["name"], j["state"]) for j in jobs]
    can = sum(1 for j in jobs if j["state"] in ("running", "idle"))
    steps.append(("Can pause if needed", str(can)))
    paused = sum(1 for j in jobs if j["state"] == "paused")
    if paused:
        return steps, _tile("background", f"{paused} paused", "They resume when memory clears", "attention", "Paused")
    return steps, _tile("background", "Ready to pause",
                        f"{fmt.plural(can, 'job', 'jobs')} can wait if memory gets short", "ok", "Nothing paused")


def _swap(st):
    sw, oomd = st["swap"], st["oomd"]
    z = sw["zram"]
    ratio = f"{z['original'] / z['compressed']:.1f} to 1" if z and z["compressed"] else "none"
    limit = f"{fmt.num(oomd['swapLimit'])}%" if oomd["swapLimit"] is not None else "unknown"
    steps = [("Compressed swap size", fmt.size(sw["total"])), ("In use", fmt.size(sw["used"])),
             ("Compression", ratio), ("Last-resort limit", limit)]
    if not sw["total"]:
        return steps, _tile("swap", "No swap", "Swap is turned off", "ok", "Fine")
    share = 100.0 * sw["used"] / sw["total"]
    tone, chip = ("ok", "Fine") if share < 50 else ("attention", "Filling") if share < 80 else \
        ("attention", "Nearly full")
    return steps, _tile("swap", f"{round(share)}% used", f"{fmt.gb(sw['used'])} of {fmt.size(sw['total'])}",
                        tone, chip)


def _safety(st):
    running, oomd = st["guard"]["running"], st["oomd"]
    armed = st["guard"]["triggers"] == "armed"
    word = {True: "on", False: "off", None: "unknown"}
    if oomd["pressureLimit"] is not None and oomd["pressureDurationSec"] is not None:
        at = f"{fmt.num(oomd['pressureLimit'])}% for {fmt.num(oomd['pressureDurationSec'])} s"
    else:
        at = "unknown"
    steps = [("Memory Guard watching", word[running]), ("Early-warning triggers", "armed" if armed else "off"),
             ("systemd-oomd, the last resort", word[oomd["active"]]), ("oomd steps in at", at)]
    off = []
    if running is False:
        off.append("Memory Guard is off")
    elif not armed:
        off.append("Early warnings are off")
    if oomd["active"] is False:
        off.append("systemd-oomd is off")
    if off:
        return steps, _tile("safety", fmt.join(off), "Part of the safety net is not running", "attention", "Off")
    if running is None or oomd["active"] is None or at == "unknown":
        return steps, _tile("safety", "Could not read every part", "Guard first, oomd last", "unknown", "Unknown")
    return steps, _tile("safety", "All on", "Guard first, oomd last", "ok", "On")


def _history(st):
    h = st["history"]
    kills = "unknown" if h["oomdKills"] is None else str(h["oomdKills"])
    steps = [("Slowdowns, last 7 days", str(h["slowdowns"])), ("Pauses", str(h["pauses"])),
             ("Warnings", str(h["warnings"])), ("Apps closed by oomd", kills)]
    result = "No freezes" if h["slowdowns"] == 0 else fmt.plural(h["slowdowns"], "slowdown", "slowdowns")
    w = h["warnings"]
    return steps, _tile("history", result, "in the last 7 days", "attention" if w else "ok",
                        fmt.plural(w, "warning", "warnings") if w else "Quiet")


HEADLINES = {"ok": "Memory is in good shape. Nothing needs you.",
             "mild": "Memory is tight. Closing one app would help.",
             "high": "Memory is nearly full. Close an app now."}


def check_events(st):
    """Yields ("step"|other, event) in order; the caller paces the step events."""
    yield {"event": "start", "tiles": list(TILES)}
    tones = []
    for tile, build in zip(TILES, (_memory, _apps, _background, _swap, _safety, _history)):
        steps, done = build(st)
        for label, value in steps:
            yield {"event": "step", "tile": tile, "label": label, "value": value}
        tones.append(done["tone"])
        yield done
    yield {"event": "done", "tone": "ok" if all(t == "ok" for t in tones) else "attention",
           "headline": headline(st["level"], sum(1 for t in tones if t != "ok"))}


def headline(level, looks):
    """The level's headline; when memory is fine but `looks` tiles are attention or unknown, say so."""
    if level == "ok" and looks:
        need = "One thing needs a look." if looks == 1 else f"{looks} things need a look."
        return f"Memory is in good shape. {need}"
    return HEADLINES[level]

