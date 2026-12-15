"""A fake PC under a temp dir: /proc files, a cgroup tree, .desktop files, and stand-in tools
(systemctl, oomctl, notify-send, podman, journalctl) that log their arguments to calls.jsonl."""

import json
import os
import shutil
import sys
import tempfile
import textwrap
import unittest
from unittest import mock

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
SHARE = os.path.join(REPO, "linux", "share")
if SHARE not in sys.path:
    sys.path.insert(0, SHARE)

GIB = 1024 ** 3
UID = os.getuid()
MANAGER = f"user@{UID}.service"
CONTAINER_HASH = "e8d32ce4" + "0" * 56

OOMCTL = textwrap.dedent(f"""\
    Dry Run: no
    Swap Used Limit: 90.00%
    Default Memory Pressure Limit: 60.00%
    Default Memory Pressure Duration: 20s
    System Context:
    \tMemory: Used: 9.5G, Total: 15.3G
    \tSwap: Used: 3.5G, Total: 7.9G
    Swap Monitored CGroups:
    Memory Pressure Monitored CGroups:
    \tPath: /system.slice
    \t\tMemory Pressure Limit: 80.00%
    \t\tMemory Pressure Duration: 20s
    \t\tPressure: Avg10: 0.00, Avg60: 0.00, Avg300: 0.00, Total: 2s
    \tPath: /user.slice/user-{UID}.slice/user@{UID}.service
    \t\tMemory Pressure Limit: 80.00%
    \t\tMemory Pressure Duration: 20s
    """)

_COMMON = f"""#!{sys.executable}
import json, os, sys
CTL = os.environ["MG_FAKE_CTL"]
def cfg(name, default=None):
    try:
        with open(os.path.join(CTL, name)) as f:
            return json.load(f)
    except OSError:
        return default
with open(os.path.join(CTL, "calls.jsonl"), "a") as f:
    f.write(json.dumps([os.path.basename(sys.argv[0])] + sys.argv[1:]) + "\\n")
"""

_SYSTEMCTL = """
args = sys.argv[1:]
if args and args[0] == "--user":
    args = args[1:]
sc = cfg("systemctl.json", {})
if sc.get("down"):
    sys.stderr.write("Failed to connect to user scope bus\\n")
    sys.exit(1)
def find(unit):
    for d, subdirs, _ in os.walk(os.environ["NOVRIN_MG_CGROUP"]):
        if os.path.basename(d) == unit:
            return d
    return None
cmd = args[0]
if cmd == "is-active":
    word = sc.get("active", {}).get(args[1], "inactive")
    print(word)
    sys.exit(0 if word == "active" else 3)
if cmd == "show":
    names = [a for a in args[1:] if not a.startswith("-") and "=" not in a and "," not in a]
    names = [a for a in names if a != "Id"]
    blocks = []
    for n in names:
        u = sc.get("units", {}).get(n, {"LoadState": "not-found", "ActiveState": "inactive"})
        blocks.append(f"Id={n}\\nLoadState={u['LoadState']}\\nActiveState={u['ActiveState']}")
    print("\\n\\n".join(blocks))
    sys.exit(0)
if cmd in ("freeze", "thaw"):
    if args[1] in sc.get("fail", []):
        sys.exit(1)
    d = find(args[1])
    if d is None:
        sys.exit(1)
    with open(os.path.join(d, "cgroup.events"), "w") as f:
        f.write(f"populated 1\\nfrozen {1 if cmd == 'freeze' else 0}\\n")
    sys.exit(0)
if cmd == "stop":
    sys.exit(1 if any(a in sc.get("fail", []) for a in args[1:]) else 0)
sys.exit(1)
"""

_OOMCTL = """
o = cfg("oomctl.json", {"rc": 0, "text": ""})
sys.stdout.write(o["text"])
sys.exit(o["rc"])
"""

_NOTIFY = """
reply = cfg("notify.json", {}).get("reply", "")
if reply:
    print(reply)
"""

_PODMAN = """
names = cfg("podman.json", {})
if sys.argv[1:2] == ["inspect"] and sys.argv[-1] in names:
    print(names[sys.argv[-1]])
    sys.exit(0)
sys.stderr.write("no such container\\n")
sys.exit(125)
"""

_JOURNALCTL = """
j = cfg("journal.json", {"rc": 0, "text": ""})
sys.stdout.write(j["text"])
sys.exit(j["rc"])
"""

_PLASMAWINDOWED = ""


class FakeHost:
    def __init__(self):
        self.dir = tempfile.mkdtemp(prefix="mg-test-")
        self.proc = self.p("proc")
        self.sys = self.p("sys")
        self.cg = self.p("cgroup")
        self.ctl = self.p("ctl")
        self.bin = self.p("bin")
        self.state = self.p("state")
        for d in (self.proc + "/pressure", self.sys, self.cg, self.ctl, self.bin, self.state,
                  self.p("data/applications"), self.p("data2/applications"), self.p("flatpak/applications")):
            os.makedirs(d, exist_ok=True)
        for name, body in (("systemctl", _SYSTEMCTL), ("oomctl", _OOMCTL), ("notify-send", _NOTIFY),
                           ("podman", _PODMAN), ("journalctl", _JOURNALCTL),
                           ("plasmawindowed", _PLASMAWINDOWED)):
            path = os.path.join(self.bin, name)
            with open(path, "w") as f:
                f.write(_COMMON + body)
            os.chmod(path, 0o755)
        self.sc = {"units": {}, "active": {}, "fail": []}
        self.set_systemctl()
        self.set_oomctl(OOMCTL)
        self.write("ctl/journal.json", json.dumps({"rc": 0, "text": ""}))
        self.write("ctl/podman.json", json.dumps({}))
        self.set_memory(total=15.3, available=6.0, swap_total=7.9, swap_free=6.0)
        self.set_pressure(0.0)
        self.write("proc/swaps", "Filename\tType\tSize\tUsed\tPriority\n/dev/zram0  partition\t8388604\t0\t100\n")
        self.write("sys/block/zram0/mm_stat", f"{int(3.9 * GIB)} {int(1.5 * GIB)} {int(1.6 * GIB)} 0 0 0 0 0 0\n")

    # -- helpers -----------------------------------------------------------------------------------
    def p(self, rel):
        return os.path.join(self.dir, rel)

    def write(self, rel, text):
        path = self.p(rel)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as f:
            f.write(text)

    def env(self):
        return {
            "NOVRIN_MG_PROC": self.proc, "NOVRIN_MG_SYS": self.sys, "NOVRIN_MG_CGROUP": self.cg,
            "NOVRIN_MG_SYSTEMCTL": os.path.join(self.bin, "systemctl"),
            "NOVRIN_MG_OOMCTL": os.path.join(self.bin, "oomctl"),
            "NOVRIN_MG_NOTIFY": os.path.join(self.bin, "notify-send"),
            "NOVRIN_MG_PODMAN": os.path.join(self.bin, "podman"),
            "NOVRIN_MG_JOURNALCTL": os.path.join(self.bin, "journalctl"),
            "XDG_STATE_HOME": self.state, "XDG_DATA_HOME": self.p("data"), "XDG_DATA_DIRS": self.p("data2"),
            "XDG_CONFIG_HOME": self.p("config"),
            "MG_FAKE_CTL": self.ctl, "PATH": self.bin + os.pathsep + os.environ.get("PATH", ""),
        }

    def cleanup(self):
        shutil.rmtree(self.dir, ignore_errors=True)

    # -- facts -------------------------------------------------------------------------------------
    def set_memory(self, total, available, swap_total=7.9, swap_free=6.0):
        kb = lambda g: int(g * GIB / 1024)  # noqa: E731
        self.write("proc/meminfo", f"MemTotal:       {kb(total)} kB\nMemFree:          100000 kB\n"
                                   f"MemAvailable:   {kb(available)} kB\nSwapTotal:      {kb(swap_total)} kB\n"
                                   f"SwapFree:       {kb(swap_free)} kB\n")

    def set_pressure(self, some10, full10=0.0, some300=0.07):
        self.write("proc/pressure/memory",
                   f"some avg10={some10:.2f} avg60=0.00 avg300={some300:.2f} total=4194544\n"
                   f"full avg10={full10:.2f} avg60=0.00 avg300={some300:.2f} total=4172345\n")

    def set_systemctl(self, **changes):
        self.sc.update(changes)
        self.write("ctl/systemctl.json", json.dumps(self.sc))

    def set_oomctl(self, text, rc=0):
        self.write("ctl/oomctl.json", json.dumps({"rc": rc, "text": text}))

    def desktop(self, app_id, name, where="data2", file=None):
        self.write(f"{where}/applications/{file or app_id}.desktop",
                   f"[Desktop Entry]\nType=Application\nName={name}\nExec=x\n[Desktop Action new]\nName=Other\n")

    def add_unit(self, rel, gib=0.0, usage=0, frozen=False, loaded=None):
        d = os.path.join(self.cg, rel)
        os.makedirs(d, exist_ok=True)
        self.write(os.path.join("cgroup", rel, "memory.current"), f"{int(gib * GIB)}\n")
        self.write(os.path.join("cgroup", rel, "cpu.stat"), f"usage_usec {usage}\nuser_usec 0\n")
        self.write(os.path.join("cgroup", rel, "cgroup.events"), f"populated 1\nfrozen {1 if frozen else 0}\n")
        name = os.path.basename(rel)
        if loaded:
            self.sc["units"][name] = {"LoadState": "loaded", "ActiveState": loaded}
            self.set_systemctl()
        return d

    def install(self, unit, active_state="inactive"):
        self.sc["units"][unit] = {"LoadState": "loaded", "ActiveState": active_state}
        self.set_systemctl()

    def frozen(self, unit_rel):
        with open(os.path.join(self.cg, unit_rel, "cgroup.events")) as f:
            return "frozen 1" in f.read()

    def calls(self, tool=None):
        try:
            with open(os.path.join(self.ctl, "calls.jsonl")) as f:
                rows = [json.loads(line) for line in f if line.strip()]
        except OSError:
            return []
        return [r for r in rows if tool is None or r[0] == tool]

    def verb_calls(self, verb):
        """systemctl calls of one verb (freeze/thaw/stop) as unit-name lists."""
        out = []
        for r in self.calls("systemctl"):
            args = r[1:]
            if args and args[0] == "--user":
                args = args[1:]
            if args and args[0] == verb:
                out.append(args[1:])
        return out

    def real_pc(self):
        """The cgroup tree of the user's PC on 14 Dec 2026."""
        m = MANAGER
        self.add_unit(f"{m}/app.slice/app-com.anthropic.Claude-6574.scope", 3.5)
        self.add_unit(f"{m}/app.slice/app-com.google.Chrome-4756.scope", 3.0)
        self.add_unit(f"{m}/app.slice/app-com.google.Chrome@f8e26755ace84e768843532ca9a7684a.service", 1.1)
        self.add_unit(f"{m}/app.slice/app-aevora\\x2dchat@autostart.service", 0.8)
        self.add_unit(f"{m}/app.slice/app-org.kde.dolphin@f308aa.service", 0.2)
        self.add_unit(f"{m}/app.slice/flatpak-session-helper.service", 0.01)
        self.add_unit(f"{m}/app.slice/drivesync-agent.service", 0.05)
        self.add_unit(f"{m}/app.slice/{'novrin-memory-guard.service'}", 0.02)
        self.add_unit(f"{m}/session.slice/plasma-plasmashell.service", 0.6)
        self.add_unit(f"{m}/init.scope", 0.01)
        self.add_unit(f"{m}/background.slice/kde-baloo.service", 0.3, loaded="active")
        self.add_unit(f"{m}/user.slice/libpod-{CONTAINER_HASH}.scope", 1.2)
        self.add_unit("session-3.scope", 0.02)
        self.install("novrin-shield-scan.service")
        self.install("novrin-shield-realtime.service")
        self.desktop("com.google.Chrome", "Google Chrome", where="flatpak")
        self.desktop("com.anthropic.Claude", "Claude", where="data", file="aevora-claude-com.anthropic.Claude")
        self.desktop("org.kde.dolphin", "Dolphin")
        self.write("ctl/podman.json", json.dumps({CONTAINER_HASH: "android-build"}))
        self.set_systemctl(active={"novrin-memory-guard.service": "active", "systemd-oomd": "active"})


class HostCase(unittest.TestCase):
    """A test with a fresh fake host and the seams pointed at it."""

    def setUp(self):
        self.host = FakeHost()
        self.addCleanup(self.host.cleanup)
        patcher = mock.patch.dict(os.environ, self.host.env())
        patcher.start()
        self.addCleanup(patcher.stop)
        # The system Flatpak exports stand in for /var/lib/flatpak/exports/share.
        from novrin_memory_guard import env
        patcher = mock.patch.object(env, "FLATPAK_SYSTEM", self.host.p("flatpak"))
        patcher.start()
        self.addCleanup(patcher.stop)
