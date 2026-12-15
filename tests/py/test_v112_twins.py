"""1.1.2: a hidden .desktop entry (NoDisplay=true) with one visible twin (same Name=, same program)
is the same app. Found on the real PC: Chrome's package installs google-chrome.desktop hidden beside
com.google.Chrome.desktop, and KDE starts windows under either id, so "Novrin Browser" showed twice
and had two budgets."""

from unittest import mock

from fakehost import GIB, MANAGER, HostCase
from test_cli import run

from novrin_memory_guard import daemon, report, settings, state, units

ENTRY = "[Desktop Entry]\nType=Application\nName={name}\nExec={exe} %U\n{extra}[Desktop Action new]\nName=New Window\n"


def by_id():
    return {g["id"]: g for g in units.groups(units.walk())}


class TwinsCase(HostCase):
    def setUp(self):
        super().setUp()
        self.entry("com.google.Chrome", "Novrin Browser", "/usr/bin/google-chrome-stable")
        self.entry("google-chrome", "Novrin Browser", "/usr/bin/google-chrome-stable", hidden=True)
        self.host.add_unit(f"{MANAGER}/app.slice/app-com.google.Chrome-12602.scope", 2.7)
        self.host.add_unit(f"{MANAGER}/app.slice/app-google\\x2dchrome@4862896b.service", 0.4)

    def entry(self, file, name, exe, hidden=False, where="data2", extra=""):
        flag = (hidden if isinstance(hidden, str) else "NoDisplay=true\n") if hidden else ""
        self.host.write(f"{where}/applications/{file}.desktop", ENTRY.format(name=name, exe=exe, extra=flag + extra))


class Twins(TwinsCase):
    def test_one_row_for_both_ids(self):
        groups = by_id()
        self.assertNotIn("google-chrome", groups)
        chrome = groups["com.google.Chrome"]
        self.assertEqual((chrome["name"], chrome["units"]),
                         ("Novrin Browser", ["app-com.google.Chrome-12602.scope", "app-google\\x2dchrome@4862896b.service"]))
        self.assertAlmostEqual(chrome["bytes"] / GIB, 3.1, places=3)
        self.assertEqual(units.twin_of("google-chrome"), "com.google.Chrome")

    def test_brief_counts_both_ids_against_one_budget(self):
        settings.save({"budgets": {"com.google.Chrome": 3 * GIB}})
        brief = run("status", "--brief")[1][0]["overBudget"]
        self.assertEqual(brief, ["com.google.Chrome"])
        self.assertEqual(brief, report.status()["overBudget"])

    def test_no_twin_when_the_program_differs(self):
        self.entry("google-chrome", "Novrin Browser", "/usr/bin/other", hidden=True)
        self.assertIn("google-chrome", by_id())

    def test_no_twin_when_two_visible_entries_match(self):
        self.entry("com.google.ChromeBeta", "Novrin Browser", "/usr/bin/google-chrome-stable")
        self.assertIn("google-chrome", by_id())

    def test_a_visible_copy_of_the_same_file_elsewhere_is_not_a_twin(self):
        self.entry("org.kde.dolphin", "Dolphin", "/usr/bin/dolphin", hidden=True, where="data")
        self.entry("org.kde.dolphin", "Dolphin", "/usr/bin/dolphin", where="data2")
        self.assertIsNone(units.twin_of("org.kde.dolphin"))

    def test_hidden_true_counts_as_hidden(self):
        self.entry("google-chrome", "Novrin Browser", "/usr/bin/google-chrome-stable", hidden="Hidden=true\n")
        self.assertEqual(units.twin_of("google-chrome"), "com.google.Chrome")

    def test_a_terminal_twin_stays_a_terminal(self):
        # review 1.1.2 #1: the twin's Categories= decide, not the hidden entry's
        self.entry("org.kde.konsole", "Konsole", "/usr/bin/konsole", extra="Categories=Qt;KDE;System;TerminalEmulator;\n")
        self.entry("konsole", "Konsole", "/usr/bin/konsole", hidden=True)
        self.host.add_unit(f"{MANAGER}/app.slice/app-konsole-99.scope", 0.1)
        self.host.add_unit(f"{MANAGER}/app.slice/app-org.kde.konsole-98.scope", 0.1)
        konsole = by_id()["org.kde.konsole"]
        self.assertEqual((konsole["closable"], konsole["reason"], len(konsole["units"])), (False, "terminal", 2))

    def test_twin_found_by_a_case_insensitive_match_counts_in_brief(self):
        # review 1.1.2 #2: brief resolves twins through every desktop_lookup pass, as status does
        self.host.add_unit(f"{MANAGER}/app.slice/app-Google\\x2dChrome-77.scope", 1.0)
        settings.save({"budgets": {"com.google.Chrome": int(3.5 * GIB)}})
        brief = run("status", "--brief")[1][0]["overBudget"]
        self.assertEqual(brief, ["com.google.Chrome"])
        self.assertEqual(brief, report.status()["overBudget"])

    def test_different_flatpak_apps_with_one_name_are_not_twins(self):
        # review 1.1.2 #3: the launcher is not the program
        self.entry("org.a.Notes", "Notes", "/usr/bin/flatpak run --branch=stable --command=notes org.a.Notes")
        self.entry("org.b.Notes", "Notes", "/usr/bin/flatpak run --branch=stable --command=notes org.b.Notes", hidden=True)
        self.assertIsNone(units.twin_of("org.b.Notes"))

    def test_the_same_flatpak_app_under_two_ids_is_one(self):
        self.entry("org.a.Notes", "Notes", "/usr/bin/flatpak run --branch=stable org.a.Notes")
        self.entry("notes", "Notes", "/usr/bin/flatpak run org.a.Notes", hidden=True)
        self.assertEqual(units.twin_of("notes"), "org.a.Notes")

    def test_env_words_are_skipped_and_other_launchers_never_match(self):
        self.entry("org.x.Edit", "Edit", "env GDK_BACKEND=x11 /usr/bin/edit")
        self.entry("edit", "Edit", "/usr/bin/edit", hidden=True)
        self.entry("org.y.Tool", "Tool", "/usr/bin/distrobox-enter -n box -- tool")
        self.entry("tool", "Tool", "/usr/bin/distrobox-enter -n box -- other", hidden=True)
        self.assertEqual((units.twin_of("edit"), units.twin_of("tool")), ("org.x.Edit", None))

    def test_visible_entry_is_never_moved(self):
        self.entry("google-chrome", "Novrin Browser", "/usr/bin/google-chrome-stable")  # not hidden
        self.assertIn("google-chrome", by_id())


class FoldSettings(TwinsCase):
    def test_twin_budget_wins_hidden_budget_and_mute_move(self):
        settings.save({"budgets": {"com.google.Chrome": 5 * GIB, "google-chrome": GIB, "org.kde.dolphin": 2 * GIB},
                       "muted": ["google-chrome"]})
        daemon.fold_twins()
        prefs = settings.load()
        self.assertEqual(prefs["budgets"], {"com.google.Chrome": 5 * GIB, "org.kde.dolphin": 2 * GIB})
        self.assertEqual(prefs["muted"], ["com.google.Chrome"])
        whats = [e["what"] for e in state.read_log(1) if e.get("action") == "settings"]
        self.assertEqual(whats, ["Joined google-chrome into Novrin Browser: one app, one budget."])

    def test_hidden_budget_moves_when_the_twin_has_none(self):
        settings.save({"budgets": {"google-chrome": GIB}})
        daemon.fold_twins()
        self.assertEqual(settings.load()["budgets"], {"com.google.Chrome": GIB})

    def test_a_budget_under_a_case_insensitive_twin_id_moves(self):
        settings.save({"budgets": {"Google-Chrome": GIB}})
        daemon.fold_twins()
        self.assertEqual(settings.load()["budgets"], {"com.google.Chrome": GIB})

    def test_watchdog_start_folds(self):
        settings.save({"budgets": {"google-chrome": GIB}})
        daemon.Guard().start()
        self.assertEqual(settings.load()["budgets"], {"com.google.Chrome": GIB})

    def test_unwritable_settings_are_left_alone(self):
        settings.save({"budgets": {"google-chrome": GIB}})
        with mock.patch.object(settings, "update", side_effect=OSError("read-only")):
            daemon.fold_twins()
        self.assertEqual(settings.load()["budgets"], {"google-chrome": GIB})
        self.assertEqual([e for e in state.read_log(1) if e.get("action") == "settings"], [])

    def test_nothing_to_move_writes_nothing(self):
        settings.save({"budgets": {"com.google.Chrome": GIB}})
        before = open(settings.path()).read()
        daemon.fold_twins()
        self.assertEqual(open(settings.path()).read(), before)
        self.assertEqual([e for e in state.read_log(1) if e.get("action") == "settings"], [])
