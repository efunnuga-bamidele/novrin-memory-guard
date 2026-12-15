"""1.1.0 watchdog: settings honoured, growth.json and `grew`, growing-app and budget warnings,
and explanations when systemd-oomd closes an app. Nothing here ever stops or kills on its own."""

import json
import os
from unittest import mock

from fakehost import GIB, MANAGER, UID
from test_daemon import BALOO, SCAN, GuardCase, settle

from novrin_memory_guard import daemon, growth, report, settings, state

CHROME = f"{MANAGER}/app.slice/app-com.google.Chrome-4756.scope"  # plus a 1.1 GB service: 4.1 GB in all
APP = f"/user.slice/user-{UID}.slice/{MANAGER}/app.slice"


def kill_line(path, reason="memory pressure for /user.slice being 55.20% > 50.00% for > 10s with reclaim activity"):
    return f"Killed {path} due to {reason}"


class WatchCase(GuardCase):
    def prefs(self, **fields):
        settings.save({**settings.load(), **fields})

    def seed(self, rows, chrome_now=None):
        """growth.json samples: [(minutes ago, Chrome bytes in GB)], then a fresh guard that loads them."""
        state.write_json("growth.json", {"samples": [
            {"time": state.now_iso(self.clock.t - ago * 60), "groups": {"com.google.Chrome": int(gb * GIB)}}
            for ago, gb in rows]})
        if chrome_now is not None:
            self.host.add_unit(CHROME, chrome_now - 1.1)
        self.guard = daemon.Guard(clock=self.clock)

    def notes(self):
        settle()
        return [c[-2:] for c in self.host.calls("notify-send")]

    def acts(self, kind):
        return [e for e in state.read_log(10 ** 6, now=self.clock.t) if e.get("action") == kind]

    def tearDown(self):
        settle()
        self.assertEqual(self.host.verb_calls("stop"), [])  # only a clicked Close button stops anything
        self.assertEqual(self.host.verb_calls("kill"), [])
        super().tearDown()


class Settings(WatchCase):
    def test_pause_off_thaws_guard_pauses_and_stops_new_ones(self):
        self.paused(BALOO, "guard", 60)
        self.paused(SCAN, "user", 60)
        self.prefs(pauseBackground=False)
        self.host.set_pressure(9.0)
        self.guard.on_tick()
        self.assertEqual(self.host.verb_calls("thaw"), [["kde-baloo.service"]])
        self.assertIn("Resumed file indexing. Pausing background work was turned off.", self.whats())
        self.assertEqual(list(state.load_paused()), ["novrin-shield-scan.service"])  # user pause kept
        self.guard.on_trigger("high")
        self.guard.on_tick()
        self.assertEqual(self.host.verb_calls("freeze"), [])
        self.assertEqual(self.notes()[0][0], "Memory is running low")  # still warns
        self.assertNotIn("Background work is paused", self.notes()[0][1])

    def test_warn_low_off_no_low_memory_notice_still_pauses(self):
        self.prefs(warnLow=False)
        self.host.set_pressure(30.0)
        self.guard.on_trigger("high")
        self.assertEqual(self.notes(), [])
        self.assertEqual(self.host.verb_calls("freeze"), [["kde-baloo.service"]])

    def test_muted_app_not_offered_for_close(self):
        self.prefs(muted=["com.google.Chrome"])
        self.host.set_pressure(30.0)
        self.guard.on_trigger("high")
        settle()
        argv = self.host.calls("notify-send")[0]
        self.assertIn("--action=close=Close Claude", argv)
        self.assertNotIn("--action=close=Close Chrome", argv)


class Growth(WatchCase):
    def test_grew_null_under_30_minutes(self):
        self.seed([(29, 2.0), (1, 3.0)])
        self.assertIsNone(growth.grew(self.guard.samples, "com.google.Chrome", 4 * GIB, self.clock.t))
        self.seed([(31, 2.0), (30, 2.5), (1, 3.0)])
        self.assertEqual(growth.grew(self.guard.samples, "com.google.Chrome", 4 * GIB, self.clock.t), 2 * GIB)
        self.assertIsNone(growth.grew(self.guard.samples, "org.kde.dolphin", GIB, self.clock.t))

    def test_status_grew_from_watchdog_samples(self):
        self.seed([(31, 2.0), (1, 3.0)])
        groups = {g["id"]: g for g in report.status(now=self.clock.t)["groups"]}
        self.assertEqual(groups["com.google.Chrome"]["grew"], int(4.1 * GIB) - 2 * GIB)
        self.assertIsNone(groups["com.anthropic.Claude"]["grew"])  # not in the newest sample
        stale = {g["id"]: g for g in report.status(now=self.clock.t + 600)["groups"]}
        self.assertIsNone(stale["com.google.Chrome"]["grew"])  # no watchdog sampling

    def test_samples_once_a_minute_35_minutes_kept(self):
        for _ in range(40):
            self.guard.on_tick()
            self.clock.t += 20
        data = state.read_json("growth.json", {})["samples"]
        self.assertEqual(len(data), 14)  # 40 ticks 20 s apart: one sample a minute
        for _ in range(40):
            self.guard.on_tick()
            self.clock.t += 60
        data = state.read_json("growth.json", {})["samples"]
        self.assertEqual(len(data), 36)
        self.assertIn("kde-baloo.service", data[-1]["groups"])
        self.assertEqual(data[-1]["groups"]["com.google.Chrome"], int(3.0 * GIB) + int(1.1 * GIB))

    def test_growing_warns_once_with_buttons(self):
        self.seed([(31, 2.0), (20, 2.6), (10, 3.2), (1, 3.5)], chrome_now=3.6)
        self.guard.on_tick()
        self.clock.t += 60
        self.guard.on_tick()
        settle()
        calls = self.host.calls("notify-send")
        self.assertEqual(len(calls), 1)
        self.assertEqual(calls[0][3:], [
            "--action=close=Close Chrome", "--action=mute=Don't warn about Chrome", "--action=open=Open Memory Guard",
            "--wait", "Google Chrome keeps growing",
            "Google Chrome grew 1.6 GB in 30 minutes and now uses 3.6 GB. Closing and reopening it gives the "
            "memory back."])
        [act] = self.acts("growing")
        self.assertEqual((act["group"], act["grew"]), ("com.google.Chrome", int(2.5 * GIB) + int(1.1 * GIB) - 2 * GIB))

    def test_no_growing_warning_after_a_shrink(self):
        self.seed([(31, 2.0), (20, 3.0), (10, 2.7), (1, 3.5)], chrome_now=3.6)  # 300 MB down in between
        self.guard.on_tick()
        self.assertEqual(self.notes(), [])
        self.seed([(31, 2.0), (20, 3.0), (10, 2.8), (1, 3.5)], chrome_now=3.6)  # 200 MB: still growing
        self.guard.on_tick()
        self.assertEqual(len(self.notes()), 1)

    def test_growing_thresholds(self):
        self.seed([(31, 0.4), (1, 1.9)], chrome_now=1.95)  # grew 1.55 GB but under 2 GB now
        self.guard.on_tick()
        self.seed([(31, 2.2), (1, 3.5)], chrome_now=3.6)  # 2 GB+ but grew 1.4 GB
        self.guard.on_tick()
        self.assertEqual(self.notes(), [])

    def test_growing_at_most_every_two_hours(self):
        self.seed([(31, 2.0), (1, 3.5)], chrome_now=3.6)
        samples = list(self.guard.samples)
        self.guard.on_tick()
        self.clock.t += 2 * 3600 - 60
        self.guard.samples = [(t + 2 * 3600 - 60, g) for t, g in samples]
        self.guard.on_tick()
        self.assertEqual(len(self.notes()), 1)
        self.clock.t += 60
        self.guard.samples = [(t + 2 * 3600, g) for t, g in samples]
        self.guard.on_tick()
        self.assertEqual(len(self.notes()), 2)

    def test_muted_app_not_warned_growing(self):
        self.prefs(muted=["com.google.Chrome"])
        self.seed([(31, 2.0), (1, 3.5)], chrome_now=3.6)
        self.guard.on_tick()
        self.assertEqual(self.notes(), [])

    def test_mute_button_writes_settings(self):
        self.host.write("ctl/notify.json", json.dumps({"reply": "mute"}))
        self.seed([(31, 2.0), (1, 3.5)], chrome_now=3.6)
        self.guard.on_tick()
        settle()
        self.assertEqual(settings.load()["muted"], ["com.google.Chrome"])
        self.assertIn("Muted warnings for Google Chrome from the notification.", self.whats())
        self.assertEqual(self.host.verb_calls("stop"), [])

    def test_id_settings_cannot_keep_gets_no_mute_button(self):
        wine = "wine-Programs-Foo Bar"  # a Wine shortcut: the space fails settings.ID_RE
        self.host.add_unit(f"{MANAGER}/app.slice/app-wine\\x2dPrograms\\x2dFoo\\x20Bar-77.scope", 3.6)
        state.write_json("growth.json", {"samples": [
            {"time": state.now_iso(self.clock.t - ago * 60), "groups": {wine: int(gb * GIB)}}
            for ago, gb in [(31, 2.0), (1, 3.5)]]})
        self.host.write("ctl/notify.json", json.dumps({"reply": "mute"}))
        daemon.Guard(clock=self.clock).on_tick()
        settle()
        [argv] = self.host.calls("notify-send")
        self.assertEqual(argv[-2], f"{wine} keeps growing")
        self.assertFalse([a for a in argv if a.startswith("--action=mute")])
        self.assertIn("--action=close=Close wine-Programs-Foo Bar", argv)
        self.assertEqual(settings.load()["muted"], [])
        self.assertEqual([w for w in self.whats() if w.startswith("Muted")], [])
        with self.assertRaises(ValueError):
            settings.mute(wine)
        self.assertEqual(settings.load()["muted"], [])


class Budgets(WatchCase):
    def test_once_per_crossing_rearmed_under_90_percent(self):
        self.prefs(budgets={"com.google.Chrome": 4 * GIB})
        self.guard.on_tick()  # 4.1 GB: over
        self.clock.t += 60
        self.guard.on_tick()
        self.assertEqual(self.notes(), [["Google Chrome is over its budget",
                                         "Google Chrome uses 4.1 GB, over the 4.0 GB budget you set."]])
        self.host.add_unit(CHROME, 2.6)  # 3.7 GB: under the budget, not under 90%
        self.clock.t += 31 * 60
        self.guard.on_tick()
        self.host.add_unit(CHROME, 3.0)
        self.clock.t += 60
        self.guard.on_tick()
        self.assertEqual(len(self.notes()), 1)
        self.host.add_unit(CHROME, 2.4)  # 3.5 GB: re-armed
        self.clock.t += 60
        self.guard.on_tick()
        self.host.add_unit(CHROME, 3.0)
        self.clock.t += 60
        self.guard.on_tick()
        self.assertEqual(len(self.notes()), 2)
        self.assertEqual([a["bytes"] for a in self.acts("budget")], [int(3 * GIB) + int(1.1 * GIB)] * 2)

    def test_at_most_once_per_30_minutes(self):
        self.prefs(budgets={"com.google.Chrome": 4 * GIB})
        self.guard.on_tick()
        self.host.add_unit(CHROME, 2.0)
        self.clock.t += 60
        self.guard.on_tick()  # re-armed
        self.host.add_unit(CHROME, 3.0)
        self.clock.t += 60
        self.guard.on_tick()
        self.assertEqual(len(self.notes()), 1)
        self.clock.t += 28 * 60
        self.guard.on_tick()
        self.assertEqual(len(self.notes()), 2)

    def test_muted_app_no_budget_notice(self):
        self.prefs(budgets={"com.google.Chrome": 4 * GIB}, muted=["com.google.Chrome"])
        self.guard.on_tick()
        self.assertEqual(self.notes(), [])


class Oomd(WatchCase):
    def journal(self, *messages, rc=0, start=0, ago=None):
        """journalctl -o json lines; `ago` gives each message's age in seconds (default: all 10 s old)."""
        ago = ago or [10] * len(messages)
        text = "".join(json.dumps({"__CURSOR": f"s=1;i={start + i}", "MESSAGE": m,
                                   "__REALTIME_TIMESTAMP": str(int((self.clock.t - a) * 10 ** 6))}) + "\n"
                       for i, (m, a) in enumerate(zip(messages, ago)))
        self.host.write("ctl/journal.json", json.dumps({"rc": rc, "text": text}))

    def journal_args(self):
        return [c[1:] for c in self.host.calls("journalctl")]

    def test_kill_under_this_user_named_and_cursor_saved(self):
        self.journal("Started systemd-oomd", kill_line(f"{APP}/app-com.google.Chrome-4756.scope"))
        self.guard.on_tick()
        self.assertEqual(self.notes(), [["Memory ran out", "To keep the desktop running, the system closed Google "
                                         "Chrome. Unsaved work in it may be lost."]])
        self.assertEqual(state.load_daemon()["oomdCursor"], "s=1;i=1")
        [act] = self.acts("oomd")
        self.assertEqual(act["group"], "com.google.Chrome")
        self.journal()
        daemon.Guard(clock=self.clock).on_tick()  # a restart reads on from the saved cursor
        first, second = self.journal_args()
        self.assertEqual(first[first.index("--since") + 1], "-2min")
        self.assertEqual(second[second.index("--after-cursor") + 1], "s=1;i=1")
        self.assertEqual(state.load_daemon()["oomdCursor"], "s=1;i=1")

    def test_other_user_and_system_kills_ignored(self):
        other = UID + 1
        self.journal(kill_line(f"/user.slice/user-{other}.slice/user@{other}.service/app.slice/app-x-1.scope"),
                     kill_line("/system.slice/httpd.service"),
                     kill_line(f"/user.slice/user-{UID}.slice/session-3.scope"))
        self.guard.on_tick()
        self.assertEqual(self.notes(), [])
        self.assertEqual(self.acts("oomd"), [])
        self.assertEqual(state.load_daemon()["oomdCursor"], "s=1;i=2")

    def test_swap_wording_container_name_and_three_at_most(self):
        self.journal(kill_line(f"{APP}/app-org.kde.konsole-12.scope",
                               "memory used (14.80G) / total (15.30G) and swap used (7.30G) / total (8.00G) "
                               "being more than 90.00%"),
                     kill_line(f"/user.slice/user-{UID}.slice/{MANAGER}/user.slice/libpod-e8d32ce4{'0' * 56}.scope"),
                     kill_line(f"{APP}/app-org.kde.dolphin@f308aa.service"),
                     kill_line(f"{APP}/drivesync-agent.service"))
        self.guard.on_tick()
        bodies = sorted(n[1] for n in self.notes())  # each notification runs on its own, in any order
        self.assertEqual(bodies, sorted([
            "To keep the desktop running, the system closed org.kde.konsole because swap was nearly full. "
            "Unsaved work in it may be lost.",
            "To keep the desktop running, the system closed android-build (container). Unsaved work in it may be lost.",
            "To keep the desktop running, the system closed Dolphin. Unsaved work in it may be lost."]))
        self.assertEqual(len(self.acts("oomd")), 4)  # every kill is logged; three are shown

    def test_unreadable_journal_is_silent(self):
        self.journal(kill_line(f"{APP}/app-com.google.Chrome-4756.scope"), rc=1)
        self.guard.on_tick()
        self.assertEqual(self.notes(), [])
        self.assertIsNone(state.load_daemon()["oomdCursor"])
        os.remove(self.host.p("bin/journalctl"))
        self.guard.on_tick()
        self.assertEqual(self.notes(), [])


    def test_old_kills_logged_at_their_own_time_only_new_ones_notified(self):
        self.guard.oomd_cursor = "s=1;i=0"  # stopped for days: the first look reads every kill since then
        self.journal(kill_line(f"{APP}/app-org.kde.dolphin@f308aa.service"),
                     kill_line(f"{APP}/app-com.google.Chrome-4756.scope"),
                     kill_line(f"{APP}/drivesync-agent.service"), ago=[3 * 86400, 2 * 86400, 30])
        self.guard.on_tick()
        self.assertEqual(self.notes(), [["Memory ran out", "To keep the desktop running, the system closed "
                                         "drivesync-agent. Unsaved work in it may be lost."]])
        times = {a["group"]: a["time"] for a in self.acts("oomd")}
        self.assertEqual(times, {"org.kde.dolphin": state.now_iso(self.clock.t - 3 * 86400),
                                 "com.google.Chrome": state.now_iso(self.clock.t - 2 * 86400),
                                 "drivesync-agent.service": state.now_iso(self.clock.t - 30)})

    def test_kill_two_minutes_old_not_notified(self):
        self.journal(kill_line(f"{APP}/app-com.google.Chrome-4756.scope"), ago=[120])
        self.guard.on_tick()
        self.assertEqual(self.notes(), [])
        self.assertEqual(len(self.acts("oomd")), 1)

    def test_rejected_cursor_cleared_next_look_starts_afresh(self):
        self.guard.oomd_cursor = "s=gone;i=9"
        self.journal(rc=1)
        self.guard.on_tick()
        self.assertIsNone(state.load_daemon()["oomdCursor"])
        self.journal(kill_line(f"{APP}/app-com.google.Chrome-4756.scope"))
        self.guard.on_tick()
        first, second = self.journal_args()
        self.assertEqual(first[first.index("--after-cursor") + 1], "s=gone;i=9")
        self.assertEqual(second[second.index("--since") + 1], "-2min")
        self.assertEqual(len(self.notes()), 1)
        self.assertEqual(state.load_daemon()["oomdCursor"], "s=1;i=0")


class Cost(WatchCase):
    def test_one_journal_read_and_one_growth_write_per_tick(self):
        writes = []
        real = state.write_json

        def counting(name, data, **kw):
            writes.append(name)
            real(name, data, **kw)

        with mock.patch.object(state, "write_json", counting):
            for _ in range(3):
                self.guard.on_tick()
                self.clock.t += 60
        self.assertEqual(len(self.host.calls("journalctl")), 3)
        self.assertEqual(writes.count("growth.json"), 3)
        with open(state.path("growth.json"), encoding="utf-8") as f:
            text = f.read()
        self.assertNotIn("\n", text)  # compact: no indent
        self.assertNotIn(", ", text)
        self.assertEqual(self.host.verb_calls("freeze"), [])
