"""The watchdog's rules: leftovers on start, caps, calm thaw, notifications and their replies."""

import json
import os
import threading
import time

from fakehost import MANAGER, HostCase

from novrin_memory_guard import daemon, state, units

BALOO = f"{MANAGER}/background.slice/kde-baloo.service"
SCAN = f"{MANAGER}/background.slice/novrin-shield-scan.service"


class Clock:
    def __init__(self):
        self.t = 1_800_000_000.0

    def __call__(self):
        return self.t


def settle():
    """Waits for the notification threads (and what they start) to finish."""
    for t in threading.enumerate():
        if t is not threading.current_thread():
            t.join(10)


class GuardCase(HostCase):
    def setUp(self):
        super().setUp()
        self.host.real_pc()
        self.clock = Clock()
        self.guard = daemon.Guard(clock=self.clock)

    def paused(self, rel, by, ago):
        name = rel.rsplit("/", 1)[1]
        self.host.add_unit(rel, 0.3, frozen=True, loaded="active")
        with state.locked():
            p = state.load_paused()
            p[name] = {"by": by, "since": state.now_iso(self.clock.t - ago)}
            state.save_paused(p)

    def whats(self):
        return [e["what"] for e in state.read_log(10 ** 6, now=self.clock.t) if e.get("kind") == "action"]


class Leftovers(GuardCase):
    def test_start_thaws_guard_leftovers_keeps_user_pauses(self):
        self.paused(BALOO, "guard", 60)
        self.paused(SCAN, "user", 60)
        self.guard.start()
        self.assertEqual(self.host.verb_calls("thaw"), [["kde-baloo.service"]])
        self.assertEqual(list(state.load_paused()), ["novrin-shield-scan.service"])
        self.assertTrue(self.host.frozen(SCAN))
        self.assertIn("Resumed file indexing, left paused by an earlier run.", self.whats())


    def test_start_thaws_orphan_frozen_job_keeps_recorded_user_pause(self):
        self.host.add_unit(BALOO, 0.3, frozen=True, loaded="active")  # frozen, no paused.json entry
        self.paused(SCAN, "user", 60)
        self.guard.start()
        self.assertEqual(self.host.verb_calls("thaw"), [["kde-baloo.service"]])
        self.assertFalse(self.host.frozen(BALOO))
        self.assertTrue(self.host.frozen(SCAN))
        self.assertEqual(list(state.load_paused()), ["novrin-shield-scan.service"])
        self.assertIn("Resumed file indexing, left paused with no record.", self.whats())


class Caps(GuardCase):
    def test_guard_cap_thaws_and_starts_cooldown(self):
        self.host.set_pressure(9.0)
        self.paused(BALOO, "guard", 31 * 60)
        self.guard.on_tick()
        self.assertEqual(self.host.verb_calls("thaw"), [["kde-baloo.service"]])
        self.assertEqual(self.host.verb_calls("freeze"), [])  # still mild, but cooling down
        self.assertEqual(self.guard.cooldown["kde-baloo.service"], self.clock.t + 30 * 60)
        self.assertIn("Resumed file indexing after 30 minutes paused.", self.whats())
        self.clock.t += 30 * 60 + 1
        self.guard.on_tick()
        self.assertEqual(self.host.verb_calls("freeze"), [["kde-baloo.service"]])

    def test_user_cap_two_hours(self):
        self.paused(SCAN, "user", 2 * 3600 - 60)
        self.guard.on_tick()
        self.guard.on_tick()
        self.assertEqual(self.host.verb_calls("thaw"), [])
        self.clock.t += 61
        self.guard.on_tick()
        self.assertEqual(self.host.verb_calls("thaw"), [["novrin-shield-scan.service"]])
        self.assertIn("Resumed the Shield scan after 2 hours paused.", self.whats())


class Calm(GuardCase):
    def test_thaw_after_60_s_calm(self):
        self.host.set_pressure(1.0)
        self.paused(BALOO, "guard", 0)
        self.paused(SCAN, "user", 0)
        self.guard.on_tick()
        self.clock.t += 59
        self.guard.on_tick()
        self.assertEqual(self.host.verb_calls("thaw"), [])
        self.clock.t += 1
        self.guard.on_tick()
        self.assertEqual(self.host.verb_calls("thaw"), [["kde-baloo.service"]])
        self.assertEqual(list(state.load_paused()), ["novrin-shield-scan.service"])

    def test_no_calm_thaw_unless_level_ok(self):
        self.host.set_pressure(1.0)
        self.host.set_memory(total=15.3, available=1.2)  # under 10% free: mild
        self.paused(BALOO, "guard", 0)
        for _ in range(4):
            self.guard.on_tick()
            self.clock.t += 60
        self.assertEqual(self.host.verb_calls("thaw"), [])
        self.assertTrue(self.host.frozen(BALOO))

    def test_calm_thaw_without_pressure_file(self):
        os.remove(self.host.p("proc/pressure/memory"))
        self.paused(BALOO, "guard", 0)
        self.guard.on_tick()
        self.clock.t += 60
        self.guard.on_tick()
        self.assertEqual(self.host.verb_calls("thaw"), [["kde-baloo.service"]])
        self.assertEqual(state.load_paused(), {})


class Triggers(GuardCase):
    def test_same_level_triggers_log_once_per_30_s(self):
        self.host.set_pressure(9.0)

        def trigger_lines():
            return [e for e in state.read_log(10 ** 6, now=self.clock.t) if e.get("kind") == "trigger"]

        for _ in range(10):
            self.guard.on_trigger("mild")
            self.clock.t += 2
        self.assertEqual(len(trigger_lines()), 1)
        self.assertEqual(self.host.verb_calls("freeze"), [["kde-baloo.service"]])
        self.assertEqual(len(self.host.verb_calls("show")), 1)  # baloo already paused: systemd not asked again
        self.host.set_pressure(30.0)
        self.guard.on_trigger("high")
        self.assertEqual(len(trigger_lines()), 2)  # the level changed
        self.clock.t += 30
        self.host.set_pressure(9.0)
        self.guard.on_trigger("mild")
        self.assertEqual([e["level"] for e in trigger_lines()], ["mild", "high", "mild"])
        settle()

    def test_cpu_samples_saved_at_most_every_30_s(self):
        cpu = os.path.join(self.host.state, "novrin-memory-guard", "cpu.json")
        units.background(units.walk(), now=self.clock.t)
        first = os.stat(cpu).st_mtime_ns
        os.utime(cpu, ns=(first - 10 ** 9, first - 10 ** 9))
        units.background(units.walk(), now=self.clock.t + 29)
        self.assertEqual(os.stat(cpu).st_mtime_ns, first - 10 ** 9)
        units.background(units.walk(), now=self.clock.t + 30)
        self.assertNotEqual(os.stat(cpu).st_mtime_ns, first - 10 ** 9)


class Notify(GuardCase):
    BODY = ("Biggest now: Google Chrome 4.1 GB, Claude 3.5 GB, android-build (container) 1.2 GB. "
            "Background work is paused.")

    def test_body_escapes_markup(self):
        self.host.desktop("com.google.Chrome", "<b>Chrome</b> & Co", where="flatpak")
        self.host.set_pressure(30.0)
        self.guard.on_trigger("high")
        settle()
        body = self.host.calls("notify-send")[0][-1]
        self.assertIn("&lt;b&gt;Chrome&lt;/b&gt; &amp; Co", body)
        self.assertNotIn("<b>", body)

    def test_one_per_ten_minutes_exact_arguments(self):
        self.host.set_pressure(30.0)
        self.guard.on_trigger("high")
        self.clock.t += 599
        self.guard.on_trigger("high")
        settle()
        calls = self.host.calls("notify-send")
        self.assertEqual(calls, [["notify-send", "--app-name=Memory Guard", "--icon=org.novrin.memoryguard",
                                  "--action=close=Close Chrome", "--action=open=Open Memory Guard", "--wait",
                                  "Memory is running low", self.BODY]])
        self.clock.t += 1
        self.guard.on_trigger("high")
        settle()
        self.assertEqual(len(self.host.calls("notify-send")), 2)
        self.assertEqual(self.host.verb_calls("stop"), [])

    def test_close_reply_closes_biggest_closable(self):
        self.host.write("ctl/notify.json", json.dumps({"reply": "close"}))
        self.guard.notify(self.guard.snapshot("trigger", "high")[2])
        settle()
        self.assertEqual([sorted(c) for c in self.host.verb_calls("stop")],
                         [["app-com.google.Chrome-4756.scope",
                           "app-com.google.Chrome@f8e26755ace84e768843532ca9a7684a.service"]])
        self.assertTrue(any(w.startswith("Closed Google Chrome from the notification") for w in self.whats()))

    def test_open_reply_opens_the_window(self):
        self.host.write("ctl/notify.json", json.dumps({"reply": "open"}))
        self.guard.notify(self.guard.snapshot("trigger", "high")[2])
        settle()
        for _ in range(100):
            if self.host.calls("plasmawindowed"):
                break
            time.sleep(0.05)
        self.assertEqual(self.host.calls("plasmawindowed"), [["plasmawindowed", "org.novrin.memoryguard"]])
        self.assertEqual(self.host.verb_calls("stop"), [])
