"""The command: usage errors, check pacing, close, pause/resume, log, and the background states."""

import io
import json
import os
import subprocess
import sys
import threading
import time
from unittest import mock

from fakehost import MANAGER, REPO, HostCase

from novrin_memory_guard import cli, state, units

BALOO = f"{MANAGER}/background.slice/kde-baloo.service"
SCAN = f"{MANAGER}/background.slice/novrin-shield-scan.service"


def run(*argv):
    """(exit code, [JSON objects printed])."""
    out = io.StringIO()
    with mock.patch("sys.stdout", out):
        code = cli.main(list(argv))
    return code, [json.loads(line) for line in out.getvalue().splitlines()]


class Usage(HostCase):
    def test_usage_errors_exit_2(self):
        for argv in ([], ["bogus"], ["status", "x"], ["pause", "now"], ["close"], ["close", "a", "b"],
                     ["check", "--pace"], ["check", "--pace", "fast"], ["check", "--pace=-1"],
                     ["log", "--days", "0"], ["log", "--weeks", "1"]):
            code, out = run(*argv)
            self.assertEqual(code, 2, argv)
            self.assertEqual(out[0]["ok"], False)
            self.assertTrue(out[0]["error"].startswith("Use: novrin-memory-guard"))

    def test_refused_close_exit_1_through_launcher(self):
        self.host.real_pc()
        p = subprocess.run([sys.executable, os.path.join(REPO, "linux/bin/novrin-memory-guard"), "close",
                            "kde-baloo.service"], capture_output=True, text=True, env=dict(os.environ), check=False)
        self.assertEqual(p.returncode, 1)
        self.assertEqual(json.loads(p.stdout), {"ok": False, "error": "File indexing cannot be closed from Memory Guard."})
        self.assertEqual(run("close", "org.nothing"), (1, [{"ok": False, "error": "No app with that name is running."}]))


class Pace(HostCase):
    def test_pace_sleeps_between_steps(self):
        self.host.real_pc()
        with mock.patch.object(cli, "time") as clock:  # cli's own time module only, not subprocess's
            code, events = run("check", "--pace", "350")
        steps = sum(1 for e in events if e["event"] == "step")
        self.assertEqual(code, 0)
        self.assertGreater(steps, 10)
        self.assertEqual(clock.sleep.call_args_list, [mock.call(0.35)] * steps)
        with mock.patch.object(cli, "time") as clock:
            run("check")
        clock.sleep.assert_not_called()


class Log(HostCase):
    def test_days_newest_first_filtered(self):
        now = time.time()
        for days in (1.5, 0, 3, 0.5, 2.5, 1):
            state.log({"time": state.now_iso(now - days * 86400), "kind": "snapshot", "n": days})
        code, out = run("log", "--days", "2")
        self.assertEqual(code, 0)
        self.assertEqual([e["n"] for e in out[0]["entries"]], [0, 0.5, 1, 1.5])
        self.assertEqual(len(run("log")[1][0]["entries"]), 6)

    def test_at_most_500(self):
        now = time.time()
        os.makedirs(os.path.dirname(state.path("log.jsonl")), exist_ok=True)
        with open(state.path("log.jsonl"), "w", encoding="utf-8") as f:
            for i in range(600):
                f.write(json.dumps({"time": state.now_iso(now - i), "kind": "snapshot", "n": i}) + "\n")
        entries = run("log")[1][0]["entries"]
        self.assertEqual((len(entries), entries[0]["n"], entries[-1]["n"]), (500, 0, 499))

    def test_rotation_at_limit(self):
        with mock.patch.object(state, "LOG_LIMIT", 300):
            for i in range(8):
                state.log({"time": state.now_iso(), "kind": "snapshot", "n": i, "pad": "x" * 40})
        with open(state.path("log.1.jsonl"), encoding="utf-8") as f:
            rotated = [json.loads(line)["n"] for line in f]
        with open(state.path("log.jsonl"), encoding="utf-8") as f:
            current = [json.loads(line)["n"] for line in f]
        self.assertTrue(rotated and current)
        self.assertEqual(rotated + current, list(range(rotated[0], 8)))
        self.assertLess(os.path.getsize(state.path("log.jsonl")), 300 + 100)
        self.assertEqual(sorted(e["n"] for e in state.read_log(7)), rotated + current)


class PauseResume(HostCase):
    def test_pause_records_user_and_spares_apps_and_containers(self):
        self.host.real_pc()
        code, out = run("pause")
        self.assertEqual((code, out), (0, [{"ok": True, "paused": ["kde-baloo.service"]}]))
        self.assertEqual(self.host.verb_calls("freeze"), [["kde-baloo.service"]])
        self.assertEqual(state.load_paused()["kde-baloo.service"]["by"], "user")
        for rel in (f"{MANAGER}/app.slice/app-com.google.Chrome-4756.scope",
                    f"{MANAGER}/user.slice/libpod-" + "e8d32ce4" + "0" * 56 + ".scope"):
            self.assertFalse(self.host.frozen(rel))
        job = [j for j in run("status")[1][0]["background"] if j["unit"] == "kde-baloo.service"][0]
        self.assertEqual((job["state"], job["pausedBy"]), ("paused", "user"))
        self.assertEqual(state.read_log(1)[0]["action"], "pause")

    def test_resume_thaws_guard_and_user_pauses(self):
        self.host.real_pc()
        self.host.add_unit(BALOO, 0.3, frozen=True, loaded="active")
        self.host.add_unit(SCAN, 0.3, frozen=True, loaded="active")
        state.save_paused({"kde-baloo.service": {"by": "guard", "since": state.now_iso()},
                           "novrin-shield-scan.service": {"by": "user", "since": state.now_iso()}})
        code, out = run("resume")
        self.assertEqual((code, out), (0, [{"ok": True, "resumed": ["kde-baloo.service",
                                                                    "novrin-shield-scan.service"]}]))
        self.assertFalse(self.host.frozen(BALOO) or self.host.frozen(SCAN))
        self.assertEqual(state.load_paused(), {})

    def test_status_thaws_expired_user_pause_without_the_watchdog(self):
        self.host.real_pc()
        self.host.set_systemctl(active={})  # the watchdog is not running
        self.host.add_unit(BALOO, 0.3, frozen=True, loaded="active")
        self.host.add_unit(SCAN, 0.3, frozen=True, loaded="active")
        state.save_paused({"kde-baloo.service": {"by": "user", "since": state.now_iso(time.time() - 2 * 3600 - 5)},
                           "novrin-shield-scan.service": {"by": "user", "since": state.now_iso(time.time() - 60)}})
        code, out = run("status")
        self.assertEqual(code, 0)
        self.assertEqual(self.host.verb_calls("thaw"), [["kde-baloo.service"]])
        self.assertFalse(self.host.frozen(BALOO))
        self.assertEqual(list(state.load_paused()), ["novrin-shield-scan.service"])
        jobs = {j["unit"]: j["state"] for j in out[0]["background"]}
        self.assertEqual(jobs["kde-baloo.service"], "running")
        self.assertIn("Resumed file indexing after 2 hours paused.",
                      [e.get("what") for e in state.read_log(1)])


class Crash(Exception):
    """Stands in for the process dying (SIGKILL) at that point."""


class NoFrozenWithoutRecord(HostCase):
    CHROME = "app-com.google.Chrome-4756.scope"

    def setUp(self):
        super().setUp()
        self.host.real_pc()

    def actions(self):
        return [e for e in state.read_log(1) if e.get("kind") == "action"]

    def test_crash_right_after_freeze_is_recorded_and_resume_thaws_it(self):
        real = units.freeze

        def freeze_then_die(u):
            real(u)
            raise Crash

        with mock.patch.object(units, "freeze", freeze_then_die), self.assertRaises(Crash):
            run("pause")
        self.assertTrue(self.host.frozen(BALOO))
        self.assertEqual(state.load_paused()["kde-baloo.service"]["by"], "user")
        self.assertEqual(run("resume"), (0, [{"ok": True, "resumed": ["kde-baloo.service"]}]))
        self.assertFalse(self.host.frozen(BALOO))
        self.assertEqual(state.load_paused(), {})

    def test_unwritable_record_means_no_freeze(self):
        with mock.patch.object(state, "save_paused", side_effect=OSError(30, "Read-only file system")):
            code, out = run("pause")
        self.assertEqual((code, out[0]["ok"], out[0]["paused"]), (1, False, []))
        self.assertEqual(self.host.verb_calls("freeze"), [])
        self.assertFalse(self.host.frozen(BALOO))

    def test_freeze_that_times_out_but_lands_keeps_its_record(self):
        real = units.freeze

        def slow(u):
            real(u)
            return False  # systemctl timed out, the freeze still landed
        with mock.patch.object(units, "freeze", side_effect=slow):
            run("pause")
        self.assertTrue(self.host.frozen(BALOO))
        self.assertIn("kde-baloo.service", state.load_paused())

    def test_pause_keeps_who_paused_first(self):
        # The job list was read just before the user's pause landed: it still says "running".
        state.save_paused({"kde-baloo.service": {"by": "user", "since": state.now_iso()}})
        self.host.add_unit(BALOO, 0.3, frozen=True, loaded="active")
        stale = [{"unit": "kde-baloo.service", "state": "running"}]
        with mock.patch.object(units, "background", return_value=stale):
            run("pause")
        self.assertEqual(state.load_paused()["kde-baloo.service"]["by"], "user")
        self.assertEqual(self.host.verb_calls("freeze"), [])

    def test_status_does_not_wait_for_the_lock(self):
        state.save_paused({"kde-baloo.service": {"by": "user", "since": "2000-01-01T00:00:00Z"}})
        result = []
        with state.locked():
            t = threading.Thread(target=lambda: result.append(run("status")), daemon=True)
            t.start()
            t.join(20)
        self.assertFalse(t.is_alive(), "status waited for the lock")
        code, out = result[0]
        self.assertEqual(code, 0)
        self.assertEqual(self.host.verb_calls("thaw"), [])
        self.assertIn("kde-baloo.service", state.load_paused())

    def test_unwritable_state_still_gives_status(self):
        state.save_paused({"kde-baloo.service": {"by": "user", "since": "2000-01-01T00:00:00Z"}})
        with mock.patch.object(state, "save_paused", side_effect=OSError(30, "Read-only file system")):
            code, out = run("status")
        self.assertEqual(code, 0)
        self.assertIn("memory", out[0])

    def test_failed_freeze_drops_its_record(self):
        self.host.set_systemctl(fail=["kde-baloo.service"])
        self.assertEqual(run("pause")[0], 1)
        self.assertEqual(state.load_paused(), {})

    def test_resume_thaws_orphan_frozen_pausable_job(self):
        self.host.add_unit(BALOO, 0.3, frozen=True, loaded="active")
        self.assertEqual(run("resume"), (0, [{"ok": True, "resumed": ["kde-baloo.service"]}]))
        self.assertEqual(self.host.verb_calls("thaw"), [["kde-baloo.service"]])
        self.assertFalse(self.host.frozen(BALOO))
        self.assertEqual([(e["action"], e["what"]) for e in self.actions()],
                         [("resume", "Resumed file indexing, left paused with no record.")])

    def test_resume_ignores_units_memory_guard_does_not_pause(self):
        chrome = f"{MANAGER}/app.slice/{self.CHROME}"
        self.host.add_unit(chrome, 3.0, frozen=True)
        state.save_paused({self.CHROME: {"by": "user", "since": state.now_iso()}})
        self.assertEqual(run("resume"), (0, [{"ok": True, "resumed": []}]))
        self.assertEqual(self.host.verb_calls("thaw"), [])
        self.assertTrue(self.host.frozen(chrome))
        self.assertEqual(state.load_paused(), {})
        self.assertEqual([e.get("ignored") for e in self.actions()], [[self.CHROME]])


class BackgroundStates(HostCase):
    def test_running_idle_paused_inactive(self):
        self.host.add_unit(BALOO, 0.3, usage=1_000_000, loaded="active")
        self.host.add_unit(SCAN, 0.3, frozen=True, loaded="active")
        self.host.install("novrin-shield-realtime.service")
        t = 1_800_000_000.0

        def states(now):
            return {j["unit"]: j["state"] for j in units.background(units.walk(), now=now)}

        self.assertEqual(states(t), {"kde-baloo.service": "running", "novrin-shield-scan.service": "paused",
                                     "novrin-shield-realtime.service": "inactive"})
        self.assertEqual(states(t + 130)["kde-baloo.service"], "idle")
        self.host.write(f"cgroup/{BALOO}/cpu.stat", "usage_usec 100000000\n")
        self.assertEqual(states(t + 260)["kde-baloo.service"], "running")

    def test_not_installed_left_out(self):
        self.host.add_unit(BALOO, 0.3, loaded="active")
        self.assertEqual([j["unit"] for j in units.background(units.walk())], ["kde-baloo.service"])
