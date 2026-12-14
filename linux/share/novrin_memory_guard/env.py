"""Where things are. Every path and tool can be replaced through the environment (test seams)."""

import os
import subprocess

GUARD_UNIT = "novrin-memory-guard.service"
FLATPAK_SYSTEM = "/var/lib/flatpak/exports/share"


def proc():
    return os.environ.get("NOVRIN_MG_PROC", "/proc")


def sysfs():
    return os.environ.get("NOVRIN_MG_SYS", "/sys")


def cgroup_root():
    return os.environ.get("NOVRIN_MG_CGROUP", f"/sys/fs/cgroup/user.slice/user-{os.getuid()}.slice")


def tool(name):
    """The command to run for a tool: systemctl, oomctl, notify-send, podman, journalctl."""
    seam = {
        "systemctl": "NOVRIN_MG_SYSTEMCTL",
        "oomctl": "NOVRIN_MG_OOMCTL",
        "notify-send": "NOVRIN_MG_NOTIFY",
        "podman": "NOVRIN_MG_PODMAN",
        "journalctl": "NOVRIN_MG_JOURNALCTL",
    }[name]
    return os.environ.get(seam, name)


def state_dir():
    base = os.environ.get("XDG_STATE_HOME") or os.path.join(os.path.expanduser("~"), ".local", "state")
    return os.path.join(base, "novrin-memory-guard")


def data_dirs():
    """$XDG_DATA_HOME, every $XDG_DATA_DIRS entry, then the Flatpak exports when those lack them."""
    home = os.environ.get("XDG_DATA_HOME") or os.path.join(os.path.expanduser("~"), ".local", "share")
    rest = os.environ.get("XDG_DATA_DIRS") or "/usr/local/share:/usr/share"
    dirs = [home] + [d for d in rest.split(":") if d]
    for d in (os.path.join(home, "flatpak", "exports", "share"), FLATPAK_SYSTEM):
        if os.path.normpath(d) not in {os.path.normpath(x) for x in dirs}:
            dirs.append(d)
    return dirs


def run(argv, timeout=10):
    """Runs a tool and returns the CompletedProcess, or None when it cannot be run at all."""
    try:
        return subprocess.run(argv, capture_output=True, text=True, timeout=timeout,
                              stdin=subprocess.DEVNULL, check=False)
    except (OSError, subprocess.SubprocessError):
        return None


def read_text(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            return f.read()
    except OSError:
        return None
