"""Grouping and naming: app ids, .desktop names, containers, what is listed and what may be closed."""

import os

from fakehost import CONTAINER_HASH, MANAGER, HostCase

from novrin_memory_guard import actions, env, units


def by_id():
    return {g["id"]: g for g in units.groups(units.walk())}


class Names(HostCase):
    def test_distrobox_export_names_the_app(self):
        """F1: app-com.anthropic.Claude-*.scope takes Name= from aevora-claude-com.anthropic.Claude.desktop."""
        self.host.add_unit(f"{MANAGER}/app.slice/app-com.anthropic.Claude-6574.scope", 3.5)
        self.host.desktop("com.anthropic.Claude", "Claude", where="data", file="aevora-claude-com.anthropic.Claude")
        g = by_id()
        self.assertEqual(g["com.anthropic.Claude"]["name"], "Claude")
        self.assertTrue(g["com.anthropic.Claude"]["closable"])

    def test_exact_desktop_wins_over_export(self):
        self.host.desktop("org.kde.kate", "Exported Kate", where="data", file="box-org.kde.kate")
        self.host.desktop("org.kde.kate", "Kate")
        self.assertEqual(units.desktop_entry("org.kde.kate"), ("org.kde.kate", "Kate"))

    def test_data_dirs_include_home_every_entry_and_flatpak_exports(self):
        home = self.host.p("data")
        os.environ["XDG_DATA_DIRS"] = "/a:/b"
        self.assertEqual(env.data_dirs(), [home, "/a", "/b", os.path.join(home, "flatpak", "exports", "share"),
                                           env.FLATPAK_SYSTEM])
        os.environ["XDG_DATA_DIRS"] = f"{env.FLATPAK_SYSTEM}/:/a:{home}/flatpak/exports/share"
        self.assertEqual(env.data_dirs(), [home, f"{env.FLATPAK_SYSTEM}/", "/a", f"{home}/flatpak/exports/share"])

    def test_flatpak_export_names_the_app(self):
        self.host.add_unit(f"{MANAGER}/app.slice/app-com.google.Chrome-4756.scope", 3.0)
        self.host.desktop("com.google.Chrome", "Google Chrome", where="flatpak")
        self.assertEqual(by_id()["com.google.Chrome"]["name"], "Google Chrome")

    def test_unknown_app_keeps_its_id_and_is_named_after_its_last_part(self):
        # 1.1.1: Chromium's web-app windows (org.chromium.Chromium) have no .desktop entry.
        self.host.add_unit(f"{MANAGER}/app.slice/app-org.chromium.Chromium-115089.scope", 1.9)
        self.host.add_unit(f"{MANAGER}/app.slice/app-drivesync\\x2dagent-77.scope", 0.5)
        groups = by_id()
        self.assertEqual(groups["org.chromium.Chromium"]["name"], "Chromium")
        self.assertEqual(units.short_name(groups["org.chromium.Chromium"]), "Chromium")
        self.assertEqual(groups["drivesync-agent"]["name"], "drivesync-agent")


class Containers(HostCase):
    def test_container_named_by_podman(self):
        self.host.real_pc()
        box = by_id()[f"libpod-{CONTAINER_HASH}.scope"]
        self.assertEqual((box["name"], box["kind"], box["closable"]), ("android-build (container)", "container", False))

    def test_container_fallback_name(self):
        self.host.add_unit(f"{MANAGER}/user.slice/libpod-{CONTAINER_HASH}.scope", 1.2)
        box = by_id()[f"libpod-{CONTAINER_HASH}.scope"]
        self.assertEqual((box["name"], box["closable"]), (f"Container {CONTAINER_HASH[:12]}", False))
        self.assertEqual(actions.close(box["id"])[0], 1)
        self.assertEqual(self.host.verb_calls("stop"), [])


class Merging(HostCase):
    def test_chrome_merged_and_escapes_unescaped(self):
        self.host.real_pc()
        g = by_id()
        self.assertEqual(sorted(g["com.google.Chrome"]["units"]),
                         ["app-com.google.Chrome-4756.scope",
                          "app-com.google.Chrome@f8e26755ace84e768843532ca9a7684a.service"])
        self.assertEqual(g["com.google.Chrome"]["bytes"], int(3.0 * 1024 ** 3) + int(1.1 * 1024 ** 3))
        self.assertIn("aevora-chat", g)
        self.assertEqual(list(g), [x["id"] for x in sorted(g.values(), key=lambda x: -x["bytes"])])

    def test_hidden_units(self):
        self.host.real_pc()
        listed = {u for x in by_id().values() for u in x["units"]}
        self.assertEqual(listed & {"plasma-plasmashell.service", "init.scope", "novrin-memory-guard.service"}, set())
        self.assertIn("session-3.scope", listed)


class Closable(HostCase):
    PLAIN = ("flatpak-session-helper.service", "drivesync-agent.service", "drkonqi-coredump-launcher@1.service",
             "xdg-desktop-portal-kde.service", "dbus-:1.2-org.kde.kwalletd6@0.service")

    def test_only_launched_apps_are_closable(self):
        """F2: plain services in app.slice are listed but not closable; launched apps are."""
        self.host.real_pc()
        for name in self.PLAIN[2:]:
            self.host.add_unit(f"{MANAGER}/app.slice/{name}", 0.01)
        g = by_id()
        for name in self.PLAIN:
            self.assertIn(name, g)
            self.assertFalse(g[name]["closable"], name)
        for app in ("com.google.Chrome", "com.anthropic.Claude", "aevora-chat", "org.kde.dolphin"):
            self.assertTrue(g[app]["closable"], app)

    def test_close_refuses_session_helper(self):
        self.host.real_pc()
        code, out = actions.close("flatpak-session-helper.service")
        self.assertEqual((code, out["ok"]), (1, False))
        self.assertIn("cannot be closed", out["error"])
        self.assertEqual(self.host.verb_calls("stop"), [])
