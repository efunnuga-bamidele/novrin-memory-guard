"""check: every tile branch and the done headline, from a fake PC."""

import json

from fakehost import MANAGER, HostCase

from novrin_memory_guard import report, state


class TileCase(HostCase):
    def setUp(self):
        super().setUp()
        self.host.real_pc()
        self.armed()

    def armed(self):
        state.save_daemon({"pid": 1, "since": state.now_iso(), "heartbeat": state.now_iso(), "triggers": "armed"})

    def run_check(self):
        events = list(report.check_events(report.status()))
        tiles = {e["tile"]: e for e in events if e["event"] == "tile"}
        steps = {}
        for e in events:
            if e["event"] == "step":
                steps.setdefault(e["tile"], {})[e["label"]] = e["value"]
        return tiles, steps, events[-1]

    def tile(self, name):
        t = self.run_check()[0][name]
        return t["result"], t["sub"], t["tone"], t["chip"]


class Memory(TileCase):
    def test_ok(self):
        self.assertEqual(self.tile("memory"), ("6.0 GB free", "Pressure is low", "ok", "Healthy"))

    def test_mild(self):
        self.host.set_pressure(9.0)
        self.assertEqual(self.tile("memory")[1:], ("Pressure is rising", "attention", "Tight"))

    def test_high(self):
        self.host.set_memory(total=15.3, available=0.5)
        self.assertEqual(self.tile("memory"), ("0.5 GB free", "Pressure is high", "attention", "Very tight"))


class Apps(TileCase):
    def test_normal(self):
        _, steps, _ = self.run_check()
        self.assertEqual(self.tile("apps"), ("Chrome, 4.1 GB", "Biggest of 9 apps", "ok", "Normal"))
        self.assertEqual(list(steps["apps"])[:2], ["Google Chrome", "Claude"])

    def test_large(self):
        self.host.add_unit(f"{MANAGER}/app.slice/app-org.mozilla.firefox-77.scope", 6.0)
        self.assertEqual(self.tile("apps"), ("Firefox, 6.0 GB", "Biggest of 10 apps", "attention", "Large"))


class Background(TileCase):
    def test_nothing_paused(self):
        tiles, steps, _ = self.run_check()
        self.assertEqual(self.tile("background"),
                         ("Ready to pause", "1 job can wait if memory gets short", "ok", "Nothing paused"))
        self.assertEqual(steps["background"], {"File indexing": "running", "Shield scan": "inactive",
                                               "Shield download check": "inactive", "Can pause if needed": "1"})

    def test_some_paused(self):
        self.host.add_unit(f"{MANAGER}/background.slice/kde-baloo.service", 0.3, frozen=True, loaded="active")
        self.assertEqual(self.tile("background"), ("1 paused", "They resume when memory clears", "attention", "Paused"))

    def test_unknown_when_systemctl_gives_nothing(self):
        self.host.set_systemctl(down=True)
        tiles, steps, _ = self.run_check()
        self.assertEqual(tiles["background"]["tone"], "unknown")
        self.assertEqual(tiles["background"]["chip"], "Unknown")
        self.assertNotIn("background", steps)


class Swap(TileCase):
    def swap_at(self, free):
        self.host.set_memory(total=15.3, available=6.0, swap_total=8.0, swap_free=free)
        return self.tile("swap")

    def test_fine_filling_nearly_full(self):
        self.assertEqual(self.swap_at(6.0), ("25% used", "2.0 of 8.0 GB", "ok", "Fine"))
        self.assertEqual(self.swap_at(3.0)[2:], ("attention", "Filling"))
        self.assertEqual(self.swap_at(1.0)[2:], ("attention", "Nearly full"))

    def test_steps(self):
        _, steps, _ = self.run_check()
        self.assertEqual(steps["swap"]["Compression"], "2.6 to 1")
        self.assertEqual(steps["swap"]["Last-resort limit"], "90%")


class Safety(TileCase):
    def test_all_on(self):
        _, steps, _ = self.run_check()
        self.assertEqual(self.tile("safety"), ("All on", "Guard first, oomd last", "ok", "On"))
        self.assertEqual(steps["safety"], {"Memory Guard watching": "on", "Early-warning triggers": "armed",
                                           "systemd-oomd, the last resort": "on", "oomd steps in at": "80% for 20 s"})

    def test_something_off(self):
        self.host.set_systemctl(active={"novrin-memory-guard.service": "active"})
        self.assertEqual(self.tile("safety"),
                         ("systemd-oomd is off", "Part of the safety net is not running", "attention", "Off"))
        state.save_daemon({"heartbeat": "2020-01-01T00:00:00+00:00", "triggers": "armed"})
        self.assertEqual(self.tile("safety")[0], "Early warnings are off and systemd-oomd is off")

    def test_unknown(self):
        self.host.set_oomctl("", rc=1)
        self.assertEqual(self.tile("safety")[2:], ("unknown", "Unknown"))


class History(TileCase):
    def test_quiet(self):
        self.assertEqual(self.tile("history"), ("No freezes", "in the last 7 days", "ok", "Quiet"))

    def test_warnings_and_slowdowns(self):
        for level, minute in (("high", 1), ("high", 2), ("ok", 3), ("high", 4)):
            state.log({"time": f"{state.now_iso()[:14]}0{minute}:00{state.now_iso()[19:]}",
                       "kind": "snapshot", "level": level})
        state.action("notify", "Warned that memory is running low.")
        state.action("notify", "Warned that memory is running low.")
        state.action("pause", "Paused file indexing.")
        _, steps, _ = self.run_check()
        self.assertEqual(self.tile("history"), ("2 slowdowns", "in the last 7 days", "attention", "2 warnings"))
        self.assertEqual((steps["history"]["Pauses"], steps["history"]["Warnings"]), ("1", "2"))

    def test_oomd_kills_unknown_and_counted(self):
        self.host.write("ctl/journal.json", json.dumps({"rc": 1, "text": ""}))
        self.assertEqual(self.run_check()[1]["history"]["Apps closed by oomd"], "unknown")
        self.host.write("ctl/journal.json", json.dumps({"rc": 0, "text": "Killed /a\nStarted\nKilled /b\n"}))
        self.assertEqual(self.run_check()[1]["history"]["Apps closed by oomd"], "2")


class Done(TileCase):
    def test_all_ok(self):
        done = self.run_check()[2]
        self.assertEqual(done, {"event": "done", "tone": "ok",
                                "headline": "Memory is in good shape. Nothing needs you."})

    def test_one_thing_needs_a_look(self):
        """F3: memory fine, one tile unknown."""
        self.host.set_oomctl("", rc=1)
        done = self.run_check()[2]
        self.assertEqual((done["tone"], done["headline"]),
                         ("attention", "Memory is in good shape. One thing needs a look."))

    def test_n_things_need_a_look(self):
        """F3: memory fine, safety off and swap filling."""
        self.host.set_systemctl(active={"novrin-memory-guard.service": "active"})
        self.host.set_memory(total=15.3, available=6.0, swap_total=8.0, swap_free=3.0)
        self.assertEqual(self.run_check()[2]["headline"], "Memory is in good shape. 2 things need a look.")

    def test_mild_and_high_headlines(self):
        self.host.set_pressure(9.0)
        self.assertEqual(self.run_check()[2]["headline"], "Memory is tight. Closing one app would help.")
        self.host.set_pressure(30.0)
        done = self.run_check()[2]
        self.assertEqual((done["tone"], done["headline"]), ("attention", "Memory is nearly full. Close an app now."))

    def test_tones_are_only_ok_attention_unknown(self):
        self.host.set_systemctl(down=True)
        self.host.set_pressure(30.0)
        self.host.set_memory(total=15.3, available=0.5, swap_total=8.0, swap_free=0.5)
        tiles, _, done = self.run_check()
        self.assertLessEqual({t["tone"] for t in tiles.values()} | {done["tone"]}, {"ok", "attention", "unknown"})
