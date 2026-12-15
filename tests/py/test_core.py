"""Core cases: readers, grouping, freeze rule, close, and the watchdog start/stop."""

import json
import os
import signal
import subprocess
import sys

from fakehost import MANAGER, REPO, UID, HostCase

from novrin_memory_guard import actions, daemon, readers, report, state, units


class Readers(HostCase):
    def test_pressure_parse(self):
        p = readers.parse_pressure("some avg10=0.00 avg60=0.00 avg300=0.07 total=4194544\n"
                                   "full avg10=1.50 avg60=0.00 avg300=0.07 total=4172345")
        self.assertEqual(p["some"]["avg300"], 0.07)
        self.assertEqual(p["full"]["avg10"], 1.5)

    def test_oomctl_parse(self):
        from fakehost import OOMCTL
        self.assertEqual(readers.parse_oomctl(OOMCTL, UID),
                         {"pressureLimit": 80.0, "pressureDurationSec": 20, "swapLimit": 90.0})

    def test_levels(self):
        mem = {"total": 100, "available": 50}
        psi = lambda s, f=0.0: {"some": {"avg10": s}, "full": {"avg10": f}}  # noqa: E731
        self.assertEqual(readers.level(mem, psi(0)), "ok")
        self.assertEqual(readers.level(mem, psi(7.5)), "mild")
        self.assertEqual(readers.level(mem, psi(25)), "high")
        self.assertEqual(readers.level(mem, psi(0, 10)), "high")
        self.assertEqual(readers.level({"total": 100, "available": 9}, psi(0)), "mild")
        self.assertEqual(readers.level({"total": 100, "available": 4}, psi(0)), "high")


class Groups(HostCase):
    def test_real_pc_groups(self):
        self.host.real_pc()
        g = {x["id"]: x for x in units.groups(units.walk())}
        chrome = g["com.google.Chrome"]
        self.assertEqual((chrome["name"], len(chrome["units"]), chrome["closable"]), ("Google Chrome", 2, True))
        self.assertEqual(g["aevora-chat"]["name"], "aevora-chat")
        self.assertEqual(g["com.anthropic.Claude"]["name"], "Claude")
        box = [x for x in g.values() if x["kind"] == "container"][0]
        self.assertEqual((box["name"], box["closable"]), ("android-build (container)", False))
        self.assertFalse(g["kde-baloo.service"]["closable"])
        names = {u for x in g.values() for u in x["units"]}
        for hidden in ("plasma-plasmashell.service", "init.scope", "novrin-memory-guard.service"):
            self.assertNotIn(hidden, names)
        self.assertEqual(units.short_name(chrome), "Chrome")


class NeverFreeze(HostCase):
    def test_freeze_refuses_apps_and_session(self):
        for rel in (f"{MANAGER}/app.slice/app-com.google.Chrome-4756.scope",
                    f"{MANAGER}/session.slice/plasma-plasmashell.service",
                    f"{MANAGER}/session.slice/kde-baloo.service"):
            self.host.add_unit(rel, 1.0)
        for u in units.walk():
            self.assertFalse(units.freeze(u), u.rel)
        self.assertEqual(self.host.verb_calls("freeze"), [])


class Close(HostCase):
    def test_close_refuses_unknown_and_not_closable(self):
        self.host.real_pc()
        self.assertEqual(actions.close("org.nothing")[0], 1)
        self.assertEqual(actions.close("kde-baloo.service")[0], 1)
        self.assertEqual(self.host.verb_calls("stop"), [])

    def test_close_chrome(self):
        self.host.real_pc()
        code, out = actions.close("com.google.Chrome")
        self.assertEqual((code, out["closed"]), (0, "Google Chrome"))
        self.assertEqual(len(self.host.verb_calls("stop")[0]), 2)


    def test_close_of_a_tiny_app_says_under_a_tenth_of_a_gb(self):
        self.host.add_unit(f"{MANAGER}/app.slice/app-org.kde.kdeconnect.daemon-9.scope", 0.004)
        self.assertEqual(actions.close("org.kde.kdeconnect.daemon")[0], 0)
        whats = [e["what"] for e in state.read_log(1) if e.get("action") == "close"]
        self.assertEqual(whats, ["Closed Daemon, freeing under 0.1 GB."])


class Check(HostCase):
    def test_check_runs(self):
        self.host.real_pc()
        state.save_daemon({"heartbeat": state.now_iso(), "triggers": "armed"})
        events = list(report.check_events(report.status()))
        self.assertEqual(events[0]["tiles"][4], "safety")
        self.assertEqual(events[-1]["headline"], "Memory is in good shape. Nothing needs you.")


class FakeSource:
    def __init__(self, clock, script):
        self.clock, self.script = clock, list(script)

    def wait(self, timeout):
        while self.script:
            item = self.script.pop(0)
            if callable(item):
                item()
                continue
            if item == "tick":
                self.clock.t += timeout
                return []
            return [item]
        os.kill(os.getpid(), signal.SIGTERM)
        return []


class Clock:
    def __init__(self):
        self.t = 1_800_000_000.0

    def __call__(self):
        return self.t


class Daemon(HostCase):
    def test_mild_freezes_then_sigterm_thaws(self):
        self.host.real_pc()
        baloo = f"{MANAGER}/background.slice/kde-baloo.service"
        clock = Clock()
        seen = []
        src = FakeSource(clock, [lambda: self.host.set_pressure(9.0), "mild",
                                 lambda: seen.append(self.host.frozen(baloo))])
        self.assertEqual(daemon.main(source=src, clock=clock, mono=clock), 0)
        self.assertEqual(seen, [True])
        self.assertFalse(self.host.frozen(baloo))
        frozen = [c[0] for c in self.host.verb_calls("freeze")]
        self.assertEqual(frozen, ["kde-baloo.service"])

    def test_error_in_run_still_thaws_guard_pauses(self):
        self.host.real_pc()
        baloo = f"{MANAGER}/background.slice/kde-baloo.service"
        clock = Clock()

        def boom():
            raise RuntimeError("boom")

        src = FakeSource(clock, [lambda: self.host.set_pressure(9.0), "mild", boom])
        with self.assertRaisesRegex(RuntimeError, "boom"):
            daemon.main(source=src, clock=clock, mono=clock)
        self.assertEqual([c[0] for c in self.host.verb_calls("freeze")], ["kde-baloo.service"])
        self.assertFalse(self.host.frozen(baloo))
        self.assertEqual(state.load_paused(), {})

    def test_script_starts_and_stops(self):
        self.host.real_pc()
        self.host.set_memory(total=15.3, available=1.2)
        env = dict(os.environ)
        p = subprocess.Popen([sys.executable, os.path.join(REPO, "linux/libexec/novrin-memory-guard-daemon")],
                             env=env)
        beat = os.path.join(self.host.state, "novrin-memory-guard", "daemon.json")
        for _ in range(100):
            if self.host.verb_calls("freeze") and os.path.exists(beat):
                break
            subprocess.run(["sleep", "0.1"], check=False)
        p.send_signal(signal.SIGTERM)
        self.assertEqual(p.wait(timeout=20), 0)
        self.assertFalse(self.host.frozen(f"{MANAGER}/background.slice/kde-baloo.service"))
        with open(beat) as f:
            self.assertEqual(json.load(f)["triggers"], "off")
