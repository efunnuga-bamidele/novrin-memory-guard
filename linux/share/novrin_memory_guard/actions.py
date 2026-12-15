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
    if group["reason"] == "terminal":
        return 1, {"ok": False, "error": f"{group['name']} cannot be closed from Memory Guard: closing a terminal "
                                         "ends everything running in it."}
    if not group["closable"]:
        return 1, {"ok": False, "error": f"{group['name']} cannot be closed from Memory Guard."}
    if not units.stop(group["units"]):
        return 1, {"ok": False, "error": f"{group['name']} did not close."}
    how = " from the notification" if via == "notification" else ""
    state.action("close", f"Closed {group['name']}{how}, freeing {fmt.freed(group['bytes'])}.",
                 group=group["id"], units=group["units"], freed=group["bytes"])
    return 0, {"ok": True, "closed": group["name"], "freed": group["bytes"]}


def pause(by="user", reason="", skip=(), now=None):
    """Freezes every pausable job that is running or idle. Returns (frozen, failed) unit lists,
    or None when systemd could not be asked. Each unit is recorded in paused.json before it is
    frozen (and the record dropped if the freeze fails), under the lock, so a crash can never
    leave a unit frozen with no record and a concurrent resume cannot slip in between."""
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
        if u is None:
            failed.append(job["unit"])
            continue
        try:
            with state.locked():
                paused = state.load_paused()
                if u.name in paused or units.is_frozen(u):
                    continue  # paused meanwhile by the other side; keep who paused it
                paused[u.name] = {"by": by, "since": state.now_iso(now)}
                state.save_paused(paused)
                # A freeze that times out can still land: keep the record if the unit is frozen,
                # so the calm thaw and the caps still see it.
                if units.freeze(u) or units.is_frozen(units.find(units.walk(), u.name)):
                    frozen.append(u.name)
                else:
                    paused.pop(u.name, None)
                    state.save_paused(paused)
                    failed.append(u.name)
        except OSError:
            failed.append(u.name)
    if frozen:
        state.action("pause", f"Paused {phrases(frozen)}.{reason}", by=by, units=frozen)
    return frozen, failed


def resume(which=lambda unit, entry: True, why="", orphans=False, wait=True, failed=None):
    """Thaws the paused.json entries `which` selects; with `orphans`, also any pausable job that is
    frozen but has no entry at all (left by a crash). Entries for units Memory Guard does not pause
    are dropped unthawed. Returns the thawed unit names. With wait=False it raises BlockingIOError
    when the lock is held (a pause or resume is under way). Units whose thaw left them frozen are
    appended to `failed` when a list is given (their records stay in paused.json)."""
    failed = [] if failed is None else failed
    with state.locked(wait):
        paused = state.load_paused()
        before = dict(paused)
        ignored = sorted(u for u in paused if u not in units.PAUSABLE)
        for u in ignored:
            paused.pop(u)
        done, left = [], []
        for u, e in sorted(paused.items()):
            if which(u, e):
                (done if units.thaw(u) else failed).append(u)
        if orphans:
            all_units = units.walk()
            for name in sorted(units.PAUSABLE):
                if name not in paused and units.is_frozen(units.find(all_units, name)):
                    (left if units.thaw(name) else failed).append(name)
        for u in done:
            paused.pop(u, None)
        if paused != before:
            state.save_paused(paused)
    if ignored:
        state.action("resume", f"Ignored {fmt.join(ignored)} in the paused list: Memory Guard only "
                               "pauses its own background jobs.", units=[], ignored=ignored)
    if done:
        state.action("resume", f"Resumed {phrases(done)}{why}.", units=done)
    if left:
        state.action("resume", f"Resumed {phrases(left)}, left paused with no record.", units=left)
    return done + left


GUARD_CAP = 30 * 60
USER_CAP = 2 * 3600


def thaw_expired(now=None, guard=True, wait=True):
    """Thaws pauses past their cap: the guard's after 30 minutes (when `guard`), the user's after
    2 hours. Returns (guard units, user units) thawed. Run by the watchdog and by `status`/`pause`,
    so an expired pause is thawed even when the watchdog is not running."""
    now = time.time() if now is None else now

    def over(cap, by):
        def pick(unit, entry):
            since = state.parse_time(entry.get("since"))
            return entry.get("by") == by and since is not None and now - since >= cap
        return pick

    by_guard = resume(over(GUARD_CAP, "guard"), " after 30 minutes paused", wait=wait) if guard else []
    by_user = resume(over(USER_CAP, "user"), " after 2 hours paused", wait=wait)
    return by_guard, by_user
