"""The watchdog: waits on kernel memory-pressure triggers, pauses background jobs, warns, keeps a log."""

import html
import os
import select
import signal
import subprocess
import sys
import threading
import time

from . import actions, env, fmt, readers, state, units

TRIGGERS = {"mild": "some 150000 2000000", "high": "some 500000 2000000"}
SNAPSHOT_EVERY = 60
CALM_BELOW = 2.0
CALM_FOR = 60
GUARD_CAP = actions.GUARD_CAP
USER_CAP = actions.USER_CAP
NOTIFY_EVERY = 10 * 60
TRIGGER_LOG_EVERY = 30
LEVELS = ["ok", "mild", "high"]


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

    def notify(self, grps):
        now = self.clock()
        if self.last_notify is not None and now - self.last_notify < NOTIFY_EVERY:
            return
        self.last_notify = now
        top = grps[:3]
        biggest = ", ".join(f"{g['name']} {fmt.size(g['bytes'])}" for g in top) or "nothing large"
        body = f"Biggest now: {biggest}. Background work is paused."
        closable = next((g for g in grps if g["closable"]), None)
        argv = [env.tool("notify-send"), "--app-name=Memory Guard", "--icon=org.novrin.memoryguard"]
        if closable:
            argv.append(f"--action=close=Close {units.short_name(closable)}")
        argv += ["--action=open=Open Memory Guard", "--wait", "Memory is running low", html.escape(body, quote=False)]
        state.action("notify", f"Warned that memory is running low. {body}")
        try:
            proc = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                    stderr=subprocess.DEVNULL, text=True)
        except OSError:
            return
        threading.Thread(target=self._answer, args=(proc, closable), daemon=True).start()

    def _answer(self, proc, closable):
        out, _ = proc.communicate()
        choice = (out or "").strip().splitlines()[-1:] or [""]
        if choice[0] == "close" and closable:
            actions.close(closable["id"], via="notification")
        elif choice[0] == "open":
            try:
                subprocess.Popen(["plasmawindowed", "org.novrin.memoryguard"], stdin=subprocess.DEVNULL,
                                 stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            except OSError:
                pass

    def react(self, lvl, psi, grps):
        if lvl in ("mild", "high"):
            self.pause_jobs(psi)
        if lvl == "high":
            self.notify(grps)

    def thaw_capped(self):
        now = self.clock()
        for unit in actions.thaw_expired(now)[0]:
            self.cooldown[unit] = now + GUARD_CAP

    def heartbeat(self):
        state.save_daemon({"pid": os.getpid(), "since": self.since, "heartbeat": state.now_iso(self.clock()),
                           "triggers": self.triggers})

    # -- events --------------------------------------------------------------------------------
    def on_trigger(self, name):
        lvl, psi, grps = self.snapshot("trigger", name)
        self.calm_since = None
        self.react(max(lvl, name, key=LEVELS.index), psi, grps)

    def on_tick(self):
        lvl, psi, grps = self.snapshot("snapshot")
        now = self.clock()
        if lvl == "ok" and (psi is None or psi["some"]["avg10"] < CALM_BELOW):  # no PSI: level alone
            self.calm_since = now if self.calm_since is None else self.calm_since
            if now - self.calm_since >= CALM_FOR:
                actions.resume(lambda u, e: e.get("by") == "guard", ". Memory pressure has been low for a minute")
        else:
            self.calm_since = None
        self.thaw_capped()
        self.react(lvl, psi, grps)
        self.heartbeat()

    def start(self):
        actions.resume(lambda u, e: e.get("by") == "guard", ", left paused by an earlier run", orphans=True)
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
