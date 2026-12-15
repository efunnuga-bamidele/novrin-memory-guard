"""No user-visible string says virus, malware, threat(s), protected, protection, safe, secure or anonymous."""

import ast
import glob
import io
import json
import os
import re
from unittest import mock

from fakehost import REPO, HostCase
from test_daemon import settle

from novrin_memory_guard import cli, daemon

BANNED = re.compile(r"\b(virus|malware|threats?|protected|protection|safe|secure|anonymous)\b", re.I)


def sources():
    return (sorted(glob.glob(os.path.join(REPO, "linux/share/novrin_memory_guard/*.py")))
            + [os.path.join(REPO, "linux/bin/novrin-memory-guard"),
               os.path.join(REPO, "linux/libexec/novrin-memory-guard-daemon")])


class Words(HostCase):
    def test_pattern(self):
        self.assertTrue(BANNED.search("You are Protected"))
        self.assertFalse(BANNED.search("Part of the safety net is not running"))

    def test_string_constants(self):
        found = []
        for path in sources():
            with open(path, encoding="utf-8") as f:
                tree = ast.parse(f.read(), path)
            self.assertTrue(any(isinstance(n, ast.Constant) for n in ast.walk(tree)))
            for node in ast.walk(tree):
                if isinstance(node, ast.Constant) and isinstance(node.value, str) and BANNED.search(node.value):
                    found.append(f"{os.path.basename(path)}:{node.lineno}: {node.value!r}")
        self.assertEqual(found, [])

    def test_unit_description(self):
        with open(os.path.join(REPO, "linux/systemd/novrin-memory-guard.service"), encoding="utf-8") as f:
            desc = [line for line in f if line.startswith("Description=")]
        self.assertEqual(len(desc), 1)
        self.assertIsNone(BANNED.search(desc[0]))

    def test_json_output(self):
        self.host.real_pc()
        self.host.set_pressure(30.0)
        daemon.Guard().on_trigger("high")
        settle()
        out = io.StringIO()
        with mock.patch("sys.stdout", out):
            for argv in (["status"], ["check"], ["pause"], ["resume"], ["close", "kde-baloo.service"],
                         ["close", "org.kde.dolphin"], ["log"]):
                cli.main(argv)
        text = out.getvalue()
        objects = [json.loads(line) for line in text.splitlines()]
        self.assertGreater(len(objects), 30)
        self.assertIn("Warned that memory is running low", text)
        self.assertEqual(BANNED.findall(text), [])
