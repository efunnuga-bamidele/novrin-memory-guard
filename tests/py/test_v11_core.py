"""1.1.0, the command's side: settings, budgets in status, status --brief, terminals, resume
failures, the state-folder error, and the guard cap only without the watchdog."""

import os
import threading
import time
from unittest import mock

from fakehost import CONTAINER_HASH, GIB, MANAGER, HostCase
from test_cli import BALOO, SCAN, run

from novrin_memory_guard import actions, report, settings, state, units

KONSOLE = f"{MANAGER}/app.slice/app-org.kde.konsole@3f1c.service"


def settings_log():
    return [e["what"] for e in state.read_log(1) if e.get("action") == "settings"]


class SettingsCommand(HostCase):
    def setUp(self):
        super().setUp()
        self.host.real_pc()

    def test_plain_settings_prints_defaults(self):
        self.assertEqual(run("settings"), (0, [{"ok": True, "settings": settings.DEFAULTS}]))
        self.assertEqual(settings_log(), [])

    def test_switches(self):
        code, out = run("settings", "pause", "off")
        self.assertEqual((code, out[0]["ok"], out[0]["settings"]["pauseBackground"]), (0, True, False))
        code, out = run("settings", "warn", "off")
        self.assertEqual((code, out[0]["settings"]["warnLow"]), (0, False))
        run("settings", "pause", "on")
        self.assertEqual(settings.load()["pauseBackground"], True)
        self.assertEqual(settings.load()["warnLow"], False)
        self.assertEqual(settings_log(), ["Turned on pausing background work.",
                                          "Turned off warnings when memory is nearly full.",
                                          "Turned off pausing background work."])

    def test_mute_unmute_names_a_running_app_by_its_name_else_its_id(self):
        self.assertEqual(run("settings", "mute", "com.google.Chrome")[1][0]["settings"]["muted"],
                         ["com.google.Chrome"])
        run("settings", "mute", "org.gone.App")
        self.assertEqual(settings.load()["muted"], ["com.google.Chrome", "org.gone.App"])
        code, out = run("settings", "unmute", "com.google.Chrome")
        self.assertEqual((code, out[0]["settings"]["muted"]), (0, ["org.gone.App"]))
        self.assertEqual(settings_log(), ["Unmuted warnings for Google Chrome.", "Muted warnings for org.gone.App.",
                                          "Muted warnings for Google Chrome."])

    def test_budget_set_and_off(self):
        code, out = run("settings", "budget", "com.google.Chrome", "4")
        self.assertEqual((code, out[0]["settings"]["budgets"]), (0, {"com.google.Chrome": 4 * GIB}))
        run("settings", "budget", "com.google.Chrome", "4.5")
        self.assertEqual(settings.load()["budgets"], {"com.google.Chrome": round(4.5 * GIB)})
        code, out = run("settings", "budget", "com.google.Chrome", "off")
        self.assertEqual((code, out[0]["settings"]["budgets"]), (0, {}))
        self.assertEqual(settings_log(), ["Removed the budget for Google Chrome.",
                                          "Set a 4.5 GB budget for Google Chrome.",
                                          "Set a 4.0 GB budget for Google Chrome."])

    def test_usage_errors_exit_2_and_change_nothing(self):
        for argv in (["pause"], ["pause", "yes"], ["warn", "on", "x"], ["mute"], ["mute", "../etc"],
                     ["mute", "-x"], ["unmute", "a b"], ["budget", "com.google.Chrome"],
                     ["budget", "bad/id", "4"], ["budget", "com.google.Chrome", "0.2"],
                     ["budget", "com.google.Chrome", "1025"], ["budget", "com.google.Chrome", "4.25"],
                     ["budget", "com.google.Chrome", "-4"], ["budget", "com.google.Chrome", "four"],
                     ["budget", "com.google.Chrome", "nan"], ["bogus"]):
            code, out = run("settings", *argv)
            self.assertEqual(code, 2, argv)
            self.assertTrue(out[0]["error"].startswith("Use: novrin-memory-guard status [--brief]"), argv)
        self.assertFalse(os.path.exists(settings.path()))
        self.assertEqual(settings_log(), [])
        self.assertEqual(run("settings", "budget", "x.y", "1024")[0], 0)
        self.assertEqual(run("settings", "budget", "x.y", "0.3")[0], 0)

    def test_read_modify_write_waits_for_the_settings_lock(self):
        done = threading.Event()
        with settings.locked():  # another writer (the watchdog's mute button) is mid-change
            t = threading.Thread(target=lambda: (run("settings", "budget", "com.google.Chrome", "4"), done.set()))
            t.start()
            self.assertFalse(done.wait(0.3))
            settings.save({**settings.load(), "muted": ["org.kde.dolphin"]})
        t.join(10)
        self.assertEqual(settings.load()["muted"], ["org.kde.dolphin"])  # not lost to a stale read
        self.assertEqual(settings.load()["budgets"], {"com.google.Chrome": 4 * GIB})
        settings.mute("com.google.Chrome")
        self.assertEqual(settings.load()["muted"], ["com.google.Chrome", "org.kde.dolphin"])

    def test_save_failure_exit_1(self):
        with mock.patch.object(settings, "save", side_effect=OSError(30, "Read-only file system")):
            code, out = run("settings", "warn", "off")
        self.assertEqual((code, out), (1, [{"ok": False, "error": "Could not save Memory Guard's settings."}]))
        self.assertEqual(settings_log(), [])


class Budgets(HostCase):
    def setUp(self):
        super().setUp()
        self.host.real_pc()

    def test_status_budget_over_and_over_budget(self):
        st = report.status()
        self.assertEqual((st["settings"], st["overBudget"]), (settings.DEFAULTS, []))
        self.assertTrue(all(g["budget"] is None and g["over"] is False for g in st["groups"]))
        # Chrome holds 4.1 GB; dolphin (0.4 GB) is not in the top 10 once 8 bigger apps exist.
        for i in range(8):
            self.host.add_unit(f"{MANAGER}/app.slice/app-org.big.App{i}-1.scope", 5.0)
        settings.save({"budgets": {"com.google.Chrome": 4 * GIB, "org.kde.dolphin": settings.MIN_BUDGET,
                                   "com.anthropic.Claude": 4 * GIB}})
        self.host.add_unit(f"{MANAGER}/app.slice/app-org.kde.dolphin-9.scope", 0.2)
        st = report.status()
        self.assertEqual(st["overBudget"], ["com.google.Chrome", "org.kde.dolphin"])
        self.assertNotIn("org.kde.dolphin", [g["id"] for g in st["groups"]])
        listed = {x["id"]: x for x in st["groups"]}
        self.assertEqual((listed["com.google.Chrome"]["budget"], listed["com.google.Chrome"]["over"]),
                         (4 * GIB, True))
        self.assertEqual((listed["com.anthropic.Claude"]["budget"], listed["com.anthropic.Claude"]["over"]),
                         (4 * GIB, False))
        self.assertEqual(st["settings"]["budgets"]["com.google.Chrome"], 4 * GIB)

    def test_apps_tile_over_budget_wins_over_large(self):
        self.host.add_unit(f"{MANAGER}/app.slice/app-org.mozilla.firefox-77.scope", 6.0)
        tile = [e for e in report.check_events(report.status()) if e.get("tile") == "apps" and e["event"] == "tile"][0]
        self.assertEqual((tile["tone"], tile["chip"]), ("attention", "Large"))
        settings.save({"budgets": {"aevora-chat": settings.MIN_BUDGET}})
        tile = [e for e in report.check_events(report.status()) if e.get("tile") == "apps" and e["event"] == "tile"][0]
        self.assertEqual((tile["result"], tile["tone"], tile["chip"]), ("Firefox, 6.0 GB", "attention", "Over budget"))


class Brief(HostCase):
    KEYS = {"version", "time", "level", "memory", "pressure", "overBudget", "guard"}

    def setUp(self):
        super().setUp()
        self.host.real_pc()

    def test_keys_and_one_systemctl_call(self):
        code, out = run("status", "--brief")
        self.assertEqual(code, 0)
        self.assertEqual(set(out[0]), self.KEYS)
        self.assertEqual((out[0]["guard"], out[0]["overBudget"]), ({"running": True}, []))
        self.assertEqual(self.host.calls(), [["systemctl", "--user", "is-active", "novrin-memory-guard.service"]])

    def test_over_budget_reads_groups_but_still_one_systemctl_call(self):
        settings.save({"budgets": {"com.google.Chrome": 4 * GIB}})
        code, out = run("status", "--brief")
        self.assertEqual((code, out[0]["overBudget"]), (0, ["com.google.Chrome"]))
        self.assertEqual(len(self.host.calls("systemctl")), 1)

    def test_budget_set_with_containers_running_makes_no_podman_call(self):
        settings.save({"budgets": {"com.google.Chrome": 4 * GIB, f"libpod-{CONTAINER_HASH}.scope": GIB}})
        looked = []
        real = units.desktop_lookup
        with mock.patch.object(units, "desktop_lookup", lambda a: looked.append(a) or real(a)):
            code, out = run("status", "--brief")
        self.assertEqual((code, out[0]["overBudget"]), (0, ["com.google.Chrome", f"libpod-{CONTAINER_HASH}.scope"]))
        self.assertEqual(self.host.calls("podman"), [])
        self.assertEqual(looked, ["com.google.Chrome"])  # only the app a budget could name

    def test_brief_over_budget_matches_status(self):
        self.host.add_unit(f"{MANAGER}/app.slice/app-chrome-91.scope", 0.5)  # resolves to com.google.Chrome
        settings.save({"budgets": {"com.google.Chrome": int(4.5 * GIB), "com.anthropic.Claude": 3 * GIB,
                                   "kde-baloo.service": settings.MIN_BUDGET, "org.kde.dolphin": GIB,
                                   f"libpod-{CONTAINER_HASH}.scope": 2 * GIB}})
        brief = run("status", "--brief")[1][0]["overBudget"]
        self.assertEqual(brief, ["com.google.Chrome", "com.anthropic.Claude", "kde-baloo.service"])
        self.assertEqual(brief, report.status()["overBudget"])

    def test_usage(self):
        self.assertEqual(run("status", "--brief", "x")[0], 2)
        self.assertEqual(run("status", "--short")[0], 2)

    def test_full_status_asks_guard_running_once(self):
        code, out = run("status")
        self.assertEqual(code, 0)
        self.assertEqual(sum(1 for c in self.host.calls("systemctl") if "is-active" in c
                             and "novrin-memory-guard.service" in c), 1)
        self.assertEqual(out[0]["guard"]["running"], True)


class Terminals(HostCase):
    def setUp(self):
        super().setUp()
        self.host.real_pc()
        self.host.add_unit(KONSOLE, 0.4)
        self.host.write("data2/applications/org.kde.konsole.desktop",
                        "[Desktop Entry]\nType=Application\nName=Konsole\nExec=konsole\n"
                        "Categories=Qt;KDE;System;TerminalEmulator;\n[Desktop Action new]\nName=New Window\n")

    def test_terminal_is_an_app_but_not_closable(self):
        g = {x["id"]: x for x in units.groups(units.walk())}
        k = g["org.kde.konsole"]
        self.assertEqual((k["name"], k["kind"], k["closable"], k["reason"]), ("Konsole", "app", False, "terminal"))
        self.assertEqual((g["com.google.Chrome"]["closable"], g["com.google.Chrome"]["reason"]), (True, None))
        self.assertEqual(g[f"libpod-{CONTAINER_HASH}.scope"]["reason"], "container")
        self.assertEqual(g["kde-baloo.service"]["reason"], "service")
        self.assertEqual(units.desktop_entry("org.kde.konsole"), ("org.kde.konsole", "Konsole"))

    def test_close_refuses_a_terminal(self):
        self.assertEqual(run("close", "org.kde.konsole"), (1, [{
            "ok": False,
            "error": "Konsole cannot be closed from Memory Guard: closing a terminal ends everything running in it."}]))
        self.assertEqual(self.host.verb_calls("stop"), [])
        self.assertEqual(actions.close("kde-baloo.service")[1]["error"], "File indexing cannot be closed from Memory Guard.")

    def test_categories_of_another_section_do_not_count(self):
        self.host.write("data2/applications/org.kde.konsole.desktop",
                        "[Desktop Entry]\nName=Konsole\nCategories=System;\n[Desktop Action x]\n"
                        "Categories=TerminalEmulator;\n")
        k = {x["id"]: x for x in units.groups(units.walk())}["org.kde.konsole"]
        self.assertEqual((k["closable"], k["reason"]), (True, None))
        self.host.write("data2/applications/org.kde.konsole.desktop",
                        "[Desktop Entry]\nName = Konsole\n[Desktop Action x]\nCategories = TerminalEmulator;\n")
        k = {x["id"]: x for x in units.groups(units.walk())}["org.kde.konsole"]
        self.assertEqual((k["name"], k["closable"]), ("Konsole", True))

    def test_spaces_around_equals(self):
        self.host.write("data2/applications/org.kde.konsole.desktop",
                        "[Desktop Entry]\nType = Application\nName = Konsole Terminal\n"
                        "Categories = Qt; KDE;System;TerminalEmulator;\n[Desktop Action new]\nName = New Window\n")
        k = {x["id"]: x for x in units.groups(units.walk())}["org.kde.konsole"]
        self.assertEqual((k["name"], k["closable"], k["reason"]), ("Konsole Terminal", False, "terminal"))


class ResumeFailure(HostCase):
    def test_unit_left_frozen_gives_exit_1_and_the_rest_thaw(self):
        self.host.real_pc()
        self.host.add_unit(BALOO, 0.3, frozen=True, loaded="active")
        self.host.add_unit(SCAN, 0.3, frozen=True, loaded="active")
        state.save_paused({"kde-baloo.service": {"by": "user", "since": state.now_iso()},
                           "novrin-shield-scan.service": {"by": "guard", "since": state.now_iso()}})
        self.host.set_systemctl(fail=["kde-baloo.service"])
        code, out = run("resume")
        self.assertEqual((code, out), (1, [{"ok": False, "resumed": ["novrin-shield-scan.service"],
                                            "error": "Could not resume file indexing."}]))
        self.assertTrue(self.host.frozen(BALOO))
        self.assertFalse(self.host.frozen(SCAN))
        self.assertEqual(list(state.load_paused()), ["kde-baloo.service"])

    def test_orphan_left_frozen_gives_exit_1(self):
        self.host.add_unit(BALOO, 0.3, frozen=True, loaded="active")
        self.host.set_systemctl(fail=["kde-baloo.service"])
        self.assertEqual(run("resume"), (1, [{"ok": False, "resumed": [], "error": "Could not resume file indexing."}]))


class StateFolder(HostCase):
    def test_unwritable_state_folder_is_a_plain_json_error(self):
        blocker = self.host.p("not-a-dir")
        self.host.write("not-a-dir", "x")
        os.environ["XDG_STATE_HOME"] = blocker
        code, out = run("resume")
        self.assertEqual((code, out), (1, [{"ok": False, "error": "Memory Guard could not write its state folder."}]))


class GuardCap(HostCase):
    """`status` thaws the guard's 30-minute pauses only when the watchdog is not running."""

    def setUp(self):
        super().setUp()
        self.host.real_pc()
        self.host.add_unit(BALOO, 0.3, frozen=True, loaded="active")
        state.save_paused({"kde-baloo.service": {"by": "guard", "since": state.now_iso(time.time() - 31 * 60)}})

    def test_watchdog_running_keeps_the_guard_pause(self):
        self.assertEqual(run("status")[0], 0)
        self.assertEqual(self.host.verb_calls("thaw"), [])
        self.assertTrue(self.host.frozen(BALOO))
        self.assertIn("kde-baloo.service", state.load_paused())

    def test_watchdog_down_thaws_the_guard_pause(self):
        self.host.set_systemctl(active={"systemd-oomd": "active"})
        self.assertEqual(run("status")[0], 0)
        self.assertEqual(self.host.verb_calls("thaw"), [["kde-baloo.service"]])
        self.assertFalse(self.host.frozen(BALOO))
        self.assertEqual(state.load_paused(), {})
        self.assertIn("Resumed file indexing after 30 minutes paused.", [e.get("what") for e in state.read_log(1)])

