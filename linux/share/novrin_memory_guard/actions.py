"""close, pause and resume: shared by the command and the watchdog."""

import time

from . import fmt, state, units


def phrases(unit_names):
    return fmt.join([units.PAUSABLE[u][1] if u in units.PAUSABLE else u for u in unit_names])


def close(group_id, via=None):
    """(exit code, JSON object). Stops every unit of a closable group."""
    all_units = units.walk()
    group = next((g for g in units.groups(all_units) if g["id"] == group_id), None)
    if group is None:
        return 1, {"ok": False, "error": "No app with that name is running."}
    if not group["closable"]:
        return 1, {"ok": False, "error": f"{group['name']} cannot be closed from Memory Guard."}
    if not units.stop(group["units"]):
        return 1, {"ok": False, "error": f"{group['name']} did not close."}
    how = " from the notification" if via == "notification" else ""
    state.action("close", f"Closed {group['name']}{how}, freeing {fmt.size(group['bytes'])}.",
                 group=group["id"], units=group["units"], freed=group["bytes"])
    return 0, {"ok": True, "closed": group["name"], "freed": group["bytes"]}


def pause(by="user", reason="", skip=(), now=None):
    """Freezes every pausable job that is running or idle. Returns (frozen, failed) unit lists,
    or None when systemd could not be asked."""
    now = time.time() if now is None else now
    all_units = units.walk()
    jobs = units.background(all_units, now=now)
    if jobs is None:
        return None
    frozen, failed = [], []
    for job in jobs:
        if job["state"] not in ("running", "idle") or job["unit"] in skip:
            continue
        u = units.find(all_units, job["unit"])
        if u is not None and units.freeze(u):
            frozen.append(u.name)
        else:
            failed.append(job["unit"])
    if frozen:
        with state.locked():
            paused = state.load_paused()
            for name in frozen:
                paused[name] = {"by": by, "since": state.now_iso(now)}
            state.save_paused(paused)
        state.action("pause", f"Paused {phrases(frozen)}.{reason}", by=by, units=frozen)
    return frozen, failed


def resume(which=lambda unit, entry: True, why=""):
    """Thaws the paused.json entries `which` selects. Returns the thawed unit names."""
    with state.locked():
        paused = state.load_paused()
        done = [u for u, e in sorted(paused.items()) if which(u, e) and units.thaw(u)]
        for u in done:
            paused.pop(u, None)
        state.save_paused(paused)
    if done:
        state.action("resume", f"Resumed {phrases(done)}{why}.", units=done)
    return done
