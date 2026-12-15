"""The watchdog: waits on kernel memory-pressure triggers, pauses background jobs, warns, keeps a log."""

import html
import os
import select
import signal
import subprocess
import sys
import threading
import time

from . import actions, env, fmt, growth, readers, settings, state, units

TRIGGERS = {"mild": "some 150000 2000000", "high": "some 500000 2000000"}
SNAPSHOT_EVERY = 60
CALM_BELOW = 2.0
CALM_FOR = 60
GUARD_CAP = actions.GUARD_CAP
USER_CAP = actions.USER_CAP
NOTIFY_EVERY = 10 * 60
TRIGGER_LOG_EVERY = 30
LEVELS = ["ok", "mild", "high"]
GROWING_EVERY = 2 * 3600
BUDGET_EVERY = 30 * 60
BUDGET_REARM = 0.9
OOMD_SHOWN = 3
OOMD_FRESH = 2 * 60  # an oomd kill older than this is logged but not notified


class PsiTriggers:
    """Kernel PSI triggers on /proc/pressure/memory, waited on with poll(POLLPRI)."""

    def __init__(self, path=None):
        path = path or os.path.join(env.proc(), "pressure", "memory")
        self.poll = select.poll()
        self.fds = {}
        self.wake = None
        try:
            for name, spec in TRIGGERS.items():
                fd = os.open(path, os.O_RDWR | os.O_NONBLOCK | os.O_CLOEXEC)
                self.fds[fd] = name
                os.write(fd, spec.encode() + b"\0")
                self.poll.register(fd, select.POLLPRI)
        except OSError:
            self.close()
            raise

    def watch(self, fd):
        self.wake = fd
        self.poll.register(fd, select.POLLIN)

    def wait(self, timeout):
        fired = []
        for fd, ev in self.poll.poll(max(0, int(timeout * 1000))):
            if fd in self.fds:
                if ev & select.POLLERR:
                    raise OSError("the memory pressure trigger went away")
                if ev & select.POLLPRI:
                    fired.append(self.fds[fd])
            elif fd == self.wake:
                _drain(fd)
        return fired

    def close(self):
        for fd in list(self.fds):
            os.close(fd)
        self.fds.clear()


class TimerOnly:
    """Used when triggers cannot be registered: the 60 s snapshot still runs."""

    def __init__(self):
        self.poll = select.poll()
        self.wake = None

    def watch(self, fd):
        self.wake = fd
        self.poll.register(fd, select.POLLIN)

    def wait(self, timeout):
        for fd, _ in self.poll.poll(max(0, int(timeout * 1000))):
            _drain(fd)
        return []

    def close(self):
        pass


def _drain(fd):
    try:
        while os.read(fd, 512):
            pass
    except OSError:
        pass


def fold_twins():
    """Moves budgets and mutes kept under a hidden .desktop entry's id to its visible twin's (1.1.2:
    google-chrome is now com.google.Chrome). A twin's own budget wins. The moves are worked out
    under the settings lock, so only moves that happened are logged. Best effort: settings it
    cannot write stay as they are, and nothing else depends on them."""
    prefs = settings.load()
    if not any(units.twin_of(gid) for gid in {*prefs["budgets"], *prefs["muted"]}):
        return
    moved = []

    def fold(data):
        budgets, muted = dict(data["budgets"]), set(data["muted"])
        for old in sorted(set(budgets) | muted):
            new = units.twin_of(old)
            if not new or not settings.ID_RE.match(new):
                continue
            if old in budgets:
                budgets.setdefault(new, budgets.pop(old))
            if old in muted:
                muted.discard(old)
                muted.add(new)
            moved.append((old, new))
        return {"budgets": budgets, "muted": sorted(muted)}

    try:
        settings.update(fold)
    except OSError:
        return
    for old, new in moved:
        name = (units.desktop_entry(new) or (new, new))[1]
        state.action("settings", f"Joined {old} into {name}: one app, one budget.")


class Guard:
    def __init__(self, clock=time.time, triggers="armed"):
        self.clock = clock
        self.triggers = triggers
        self.stopping = False
        self.since = state.now_iso(clock())
        self.calm_since = None
        self.last_notify = None
        self.cooldown = {}  # unit -> time before which the guard will not pause it again
        self.names = {}
        self.units = []
        self.logged_level = None  # the level of the last trigger line
        self.trigger_logged = {}  # level -> time of the last trigger line at that level
        self.samples = growth.load()  # growth.json, kept in memory between snapshots
        self.grow_warned = {}  # app id -> time of its last growing-app warning
        self.budget_warned = {}  # group id -> time of its last budget warning
        self.budget_armed = {}  # group id -> False after a warning, until it falls under 90% of its budget
        cursor = state.load_daemon().get("oomdCursor")
        self.oomd_cursor = cursor if isinstance(cursor, str) else None

    # -- facts ---------------------------------------------------------------------------------
    def snapshot(self, kind, trigger=None):
        info = readers.meminfo()
        mem = readers.memory(info)
        psi = readers.pressure()
        sw = readers.swap(info)
        self.units = units.walk()
        grps = units.groups(self.units, self.names)
        lvl = readers.level(mem, psi)
        if kind == "trigger" and not self._trigger_due(max(lvl, trigger, key=LEVELS.index)):
            return lvl, psi, grps
        entry = {"time": state.now_iso(self.clock()), "kind": kind, "level": lvl, "memory": mem,
                 "swap": sw, "pressure": psi,
                 "groups": [{"id": g["id"], "name": g["name"], "bytes": g["bytes"]} for g in grps[:5]]}
        if trigger:
            entry["trigger"] = trigger
        state.log(entry, sync=kind == "trigger")
        return lvl, psi, grps

    def _trigger_due(self, lvl):
        """Under sustained pressure triggers fire every 2 s: log one when the level changes, else at
        most one every 30 s per level, so the 10 MB log keeps its 7 days of history."""
        now = self.clock()
        last = self.trigger_logged.get(lvl)
        if lvl == self.logged_level and last is not None and 0 <= now - last < TRIGGER_LOG_EVERY:
            return False
        self.logged_level = lvl
        self.trigger_logged[lvl] = now
        return True

    # -- reactions -----------------------------------------------------------------------------
    def pause_jobs(self, psi):
        now = self.clock()
        skip = {u for u, until in self.cooldown.items() if until > now}
        if not any(u.name in units.PAUSABLE and u.name not in skip and not units.is_frozen(u)
                   for u in self.units):
            return  # every pausable job is paused, cooling down or not running: no systemctl needed
        reason = f" Memory pressure {fmt.pct(psi['some']['avg10'])}." if psi else ""
        actions.pause(by="guard", reason=reason, skip=skip, now=now)

    def notify(self, grps, prefs=None):
        prefs = settings.load() if prefs is None else prefs
        now = self.clock()
        if self.last_notify is not None and now - self.last_notify < NOTIFY_EVERY:
            return
        self.last_notify = now
        top = grps[:3]
        biggest = ", ".join(f"{g['name']} {fmt.size(g['bytes'])}" for g in top) or "nothing large"
        paused = " Background work is paused." if prefs["pauseBackground"] else ""
        body = f"Biggest now: {biggest}.{paused}"
        closable = next((g for g in grps if g["closable"] and g["id"] not in prefs["muted"]), None)
        state.action("notify", f"Warned that memory is running low. {body}")
        self._send("Memory is running low", body, closable)

    def _send(self, title, body, group=None, mute=False):
        """One notification (notify-send --wait, not blocking the loop) and one thread for its answer.
        Buttons: Close (only for a closable group), Don't warn (with `mute`, and only for an id
        settings.ID_RE accepts: any other could not be kept in settings.json), Open Memory Guard."""
        mute = bool(mute and group and settings.ID_RE.match(group["id"]))
        argv = [env.tool("notify-send"), "--app-name=Memory Guard", "--icon=org.novrin.memoryguard"]
        if group and group["closable"]:
            argv.append(f"--action=close=Close {units.short_name(group)}")
        if group and mute:
            argv.append(f"--action=mute=Don't warn about {units.short_name(group)}")
        argv += ["--action=open=Open Memory Guard", "--wait", title, html.escape(body, quote=False)]
        try:
            proc = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                    stderr=subprocess.DEVNULL, text=True)
        except OSError:
            return
        threading.Thread(target=self._answer, args=(proc, group, mute), daemon=True).start()

    def _answer(self, proc, group, mute=False):
        out, _ = proc.communicate()
        choice = (out or "").strip().splitlines()[-1:] or [""]
        if choice[0] == "close" and group and group["closable"]:
            actions.close(group["id"], via="notification")  # re-checks that the group is closable
        elif choice[0] == "mute" and group and mute:
            try:
                settings.mute(group["id"])
            except (OSError, ValueError):
                return
            state.action("settings", f"Muted warnings for {group['name']} from the notification.",
                         group=group["id"])
        elif choice[0] == "open":
            try:
                subprocess.Popen(["plasmawindowed", "org.novrin.memoryguard"], stdin=subprocess.DEVNULL,
                                 stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            except OSError:
                pass

    def react(self, lvl, psi, grps, prefs=None):
        prefs = settings.load() if prefs is None else prefs
        if lvl in ("mild", "high") and prefs["pauseBackground"]:
            self.pause_jobs(psi)
        if lvl == "high" and prefs["warnLow"]:
            self.notify(grps, prefs)

    def watch_growth(self, grps, now, prefs):
        """Records this snapshot in growth.json and warns about an app that keeps growing
        (at most once per app every 2 hours). Only warns: nothing is closed."""
        growth.record(self.samples, grps, now)
        for g in grps:
            if g["id"] in prefs["muted"]:
                continue
            last = self.grow_warned.get(g["id"])
            if last is not None and 0 <= now - last < GROWING_EVERY:
                continue
            by = growth.growing(self.samples, g, now)
            if by is None:
                continue
            self.grow_warned[g["id"]] = now
            name = g["name"]
            body = (f"{name} grew {fmt.size(by)} in 30 minutes and now uses {fmt.size(g['bytes'])}. "
                    "Closing and reopening it gives the memory back.")
            state.action("growing", f"Warned that {name} keeps growing: {fmt.size(by)} in 30 minutes, "
                                    f"{fmt.size(g['bytes'])} now.", group=g["id"], bytes=g["bytes"], grew=by)
            self._send(f"{name} keeps growing", body, g, mute=True)

    def watch_budgets(self, grps, now, prefs):
        """One warning when a group goes over its budget, re-armed when it falls under 90% of it,
        and at most once per 30 minutes per group. A budget only warns: nothing is throttled or closed."""
        by_id = {g["id"]: g for g in grps}
        for gid, budget in prefs["budgets"].items():
            g = by_id.get(gid)
            used = g["bytes"] if g else 0
            if used < BUDGET_REARM * budget:
                self.budget_armed[gid] = True
            if g is None or used <= budget or gid in prefs["muted"] or not self.budget_armed.get(gid, True):
                continue
            last = self.budget_warned.get(gid)
            if last is not None and 0 <= now - last < BUDGET_EVERY:
                continue
            self.budget_armed[gid] = False
            self.budget_warned[gid] = now
            name = g["name"]
            body = f"{name} uses {fmt.size(used)}, over the {fmt.size(budget)} budget you set."
            state.action("budget", f"Warned that {name} is over its budget: {fmt.size(used)} of "
                                   f"{fmt.size(budget)}.", group=gid, bytes=used, budget=budget)
            self._send(f"{name} is over its budget", body, g, mute=True)

    def explain_oomd(self):
        """Explains what systemd-oomd closed under this user since the last look. Every kill is logged
        at its own time; only kills under 2 minutes old are notified (after the guard was stopped,
        the first look reads every older kill since the saved cursor). A journal that cannot be read
        means nothing happens."""
        got = readers.oomd_entries(self.oomd_cursor)
        if got is None:
            return
        entries, self.oomd_cursor = got
        now = self.clock()
        shown = 0
        for msg, at in entries:
            kill = readers.parse_oomd_kill(msg, os.getuid())
            if kill is None:
                continue
            rel, swap = kill
            u = units.Unit(name=rel.rsplit("/", 1)[-1], rel=rel, path="", bytes=0)
            gid, name = units.classify(u, self.names)[:2]
            because = " because swap was nearly full" if swap else ""
            state.action("oomd", f"systemd-oomd closed {name}{because}, to keep the desktop running.",
                         at=at, group=gid)
            if at is not None and now - at < OOMD_FRESH and shown < OOMD_SHOWN:
                shown += 1
                self._send("Memory ran out", f"To keep the desktop running, the system closed {name}{because}. "
                                             "Unsaved work in it may be lost.")

    def thaw_capped(self):
        now = self.clock()
        for unit in actions.thaw_expired(now)[0]:
            self.cooldown[unit] = now + GUARD_CAP

    def heartbeat(self):
        state.save_daemon({"pid": os.getpid(), "since": self.since, "heartbeat": state.now_iso(self.clock()),
                           "triggers": self.triggers, "oomdCursor": self.oomd_cursor})

    # -- events --------------------------------------------------------------------------------
    def on_trigger(self, name):
        lvl, psi, grps = self.snapshot("trigger", name)
        self.calm_since = None
        self.react(max(lvl, name, key=LEVELS.index), psi, grps)

    def on_tick(self):
        lvl, psi, grps = self.snapshot("snapshot")
        now = self.clock()
        prefs = settings.load()
        if not prefs["pauseBackground"] and any(e.get("by") == "guard" for e in state.load_paused().values()):
            actions.resume(lambda u, e: e.get("by") == "guard", ". Pausing background work was turned off")
        if lvl == "ok" and (psi is None or psi["some"]["avg10"] < CALM_BELOW):  # no PSI: level alone
            self.calm_since = now if self.calm_since is None else self.calm_since
            if now - self.calm_since >= CALM_FOR:
                actions.resume(lambda u, e: e.get("by") == "guard", ". Memory pressure has been low for a minute")
        else:
            self.calm_since = None
        self.thaw_capped()
        self.react(lvl, psi, grps, prefs)
        self.watch_growth(grps, now, prefs)
        self.watch_budgets(grps, now, prefs)
        self.explain_oomd()
        self.heartbeat()

    def start(self):
        actions.resume(lambda u, e: e.get("by") == "guard", ", left paused by an earlier run", orphans=True)
        fold_twins()
        self.heartbeat()

    def stop(self):
        """Thaws the guard's own pauses. Never raises: it runs on the way out, often after another
        error, which must not be hidden by a second one."""
        try:
            actions.resume(lambda u, e: e.get("by") == "guard", " because Memory Guard stopped")
            self.triggers = "off"
            self.heartbeat()
        except Exception as e:
            sys.stderr.write(f"novrin-memory-guard: could not thaw the guard's pauses on stop: {e!r}\n")

    def run(self, source, mono=time.monotonic):
        self.start()
        self.on_tick()
        next_tick = mono() + SNAPSHOT_EVERY
        while not self.stopping:
            fired = source.wait(max(0.0, next_tick - mono()))
            if self.stopping:
                break
            if fired:
                self.on_trigger("high" if "high" in fired else "mild")
            if mono() >= next_tick:
                self.on_tick()
                next_tick = mono() + SNAPSHOT_EVERY


def main(source=None, clock=time.time, mono=time.monotonic):
    """Runs until SIGTERM / SIGINT. `source` (with wait(timeout) -> [trigger names]) replaces the
    kernel triggers in tests."""
    triggers = "armed"
    if source is None:
        try:
            source = PsiTriggers()
        except OSError as e:
            state.action("start", f"Early-warning triggers could not be set up ({e.strerror or e}). "
                                  "Checking every minute instead.")
            source, triggers = TimerOnly(), "off"
    guard = Guard(clock=clock, triggers=triggers)
    r, w = os.pipe2(os.O_NONBLOCK | os.O_CLOEXEC)
    if hasattr(source, "watch"):
        source.watch(r)

    def on_signal(_signo, _frame):
        guard.stopping = True

    old = {s: signal.signal(s, on_signal) for s in (signal.SIGTERM, signal.SIGINT)}
    old_wake = signal.set_wakeup_fd(w)
    try:
        try:
            guard.run(source, mono=mono)
        finally:
            guard.stop()
    finally:
        signal.set_wakeup_fd(old_wake)
        for s, h in old.items():
            signal.signal(s, h)
        if hasattr(source, "close"):
            source.close()
        os.close(r)
        os.close(w)
    return 0


if __name__ == "__main__":
    sys.exit(main())
