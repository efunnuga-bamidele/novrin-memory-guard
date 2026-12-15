"""Readers for the kernel's memory facts and for systemd-oomd's settings."""

import json
import os
import re

from . import env


def meminfo():
    """/proc/meminfo as a dict of name -> bytes (kB lines only)."""
    out = {}
    text = env.read_text(os.path.join(env.proc(), "meminfo")) or ""
    for line in text.splitlines():
        m = re.match(r"^(\w+(?:\(\w+\))?):\s+(\d+)\s+kB$", line.strip())
        if m:
            out[m.group(1)] = int(m.group(2)) * 1024
    return out


def memory(info=None):
    info = meminfo() if info is None else info
    total = info.get("MemTotal", 0)
    available = info.get("MemAvailable", 0)
    return {"total": total, "available": available, "used": max(0, total - available)}


def parse_pressure(text):
    """'some avg10=… avg60=… avg300=… total=…' lines -> {"some": {...}, "full": {...}}, or None."""
    out = {}
    for line in (text or "").splitlines():
        parts = line.split()
        if not parts or parts[0] not in ("some", "full"):
            continue
        vals = {}
        for p in parts[1:]:
            k, _, v = p.partition("=")
            if k in ("avg10", "avg60", "avg300"):
                try:
                    vals[k] = float(v)
                except ValueError:
                    pass
        if len(vals) == 3:
            out[parts[0]] = vals
    if "some" not in out:
        return None
    out.setdefault("full", {"avg10": 0.0, "avg60": 0.0, "avg300": 0.0})
    return out


def pressure():
    return parse_pressure(env.read_text(os.path.join(env.proc(), "pressure", "memory")))


def swap(info=None):
    """Swap totals, plus zram's original and compressed sizes when swap is on zram."""
    info = meminfo() if info is None else info
    total = info.get("SwapTotal", 0)
    used = max(0, total - info.get("SwapFree", 0))
    zram = None
    swaps = env.read_text(os.path.join(env.proc(), "swaps")) or ""
    for line in swaps.splitlines()[1:]:
        dev = line.split()[0] if line.split() else ""
        if not dev.startswith("/dev/zram"):
            continue
        fields = (env.read_text(os.path.join(env.sysfs(), "block", os.path.basename(dev), "mm_stat")) or "").split()
        if len(fields) >= 2 and fields[0].isdigit() and fields[1].isdigit():
            zram = zram or {"original": 0, "compressed": 0}
            zram["original"] += int(fields[0])
            zram["compressed"] += int(fields[1])
    return {"total": total, "used": used, "zram": zram}


def parse_timespan(text):
    """systemd time spans such as '20s', '1min 30s', '500ms' -> seconds (int when whole)."""
    scale = {"us": 1e-6, "ms": 1e-3, "s": 1, "sec": 1, "min": 60, "h": 3600, "d": 86400}
    total = 0.0
    found = False
    for num, unit in re.findall(r"(\d+(?:\.\d+)?)\s*(us|ms|sec|min|s|h|d)\b", text or ""):
        total += float(num) * scale[unit]
        found = True
    if not found:
        return None
    return int(total) if total == int(total) else total


def _percent(text):
    m = re.search(r"(\d+(?:\.\d+)?)%", text)
    return float(m.group(1)) if m else None


def parse_oomctl(text, uid):
    """Swap Used Limit, and the pressure limit and duration oomd uses for the user's manager
    (oomd's Default Memory Pressure Limit / Duration when that cgroup is not listed)."""
    target = f"/user.slice/user-{uid}.slice/user@{uid}.service"
    out = {"pressureLimit": None, "pressureDurationSec": None, "swapLimit": None}
    default = {"pressureLimit": None, "pressureDurationSec": None}
    path, seen = None, False
    for line in (text or "").splitlines():
        s = line.strip()
        if s.startswith("Path:"):
            path = s.split(":", 1)[1].strip()
            seen = seen or path == target
        elif path is None and s.startswith("Swap Used Limit:"):
            out["swapLimit"] = _percent(s)
        elif path is None and s.startswith("Default Memory Pressure Limit:"):
            default["pressureLimit"] = _percent(s)
        elif path is None and s.startswith("Default Memory Pressure Duration:"):
            default["pressureDurationSec"] = parse_timespan(s.split(":", 1)[1])
        elif path == target and s.startswith("Memory Pressure Limit:"):
            out["pressureLimit"] = _percent(s)
        elif path == target and s.startswith("Memory Pressure Duration:"):
            out["pressureDurationSec"] = parse_timespan(s.split(":", 1)[1])
    if not seen:
        out.update(default)
    return out


def is_active(argv):
    """True / False from 'systemctl is-active', None when systemctl could not answer."""
    r = env.run(argv)
    word = (r.stdout.strip().splitlines() or [""])[0] if r else ""
    if not word:
        return None
    return word == "active"


def oomd():
    r = env.run([env.tool("oomctl")])
    if r is None or r.returncode != 0:
        out = {"pressureLimit": None, "pressureDurationSec": None, "swapLimit": None}
    else:
        out = parse_oomctl(r.stdout, os.getuid())
    return {"active": is_active([env.tool("systemctl"), "is-active", "systemd-oomd"]), **out}


def oomd_entries(cursor):
    """New systemd-oomd journal entries after `cursor` (the last 2 minutes without one):
    ([(message, time in seconds or None)], cursor of the last entry read), or None when the journal
    cannot be read. A failure while reading on from a cursor gives ([], None): the cursor may be one
    journalctl rejects (a rotated or vacuumed journal), so the next look starts afresh."""
    argv = [env.tool("journalctl"), "-u", "systemd-oomd", "-o", "json", "--no-pager", "-q"]
    argv += ["--after-cursor", cursor] if cursor else ["--since", "-2min"]
    r = env.run(argv, timeout=10)
    if r is None:
        return None
    if r.returncode != 0:
        return ([], None) if cursor else None
    msgs = []
    for line in r.stdout.splitlines():
        try:
            e = json.loads(line)
        except ValueError:
            continue
        if not isinstance(e, dict):
            continue
        if isinstance(e.get("__CURSOR"), str):
            cursor = e["__CURSOR"]
        msg = e.get("MESSAGE")
        if isinstance(msg, list):  # journald sends non-UTF-8 messages as a byte array
            try:
                msg = bytes(msg).decode("utf-8", "replace")
            except (TypeError, ValueError):
                msg = None
        if isinstance(msg, str):
            at = e.get("__REALTIME_TIMESTAMP")  # microseconds since the epoch, as a string
            at = int(at) / 1e6 if isinstance(at, str) and at.isdigit() else None
            msgs.append((msg, at))
    return msgs, cursor


def parse_oomd_kill(message, uid):
    """'Killed <cgroup> due to <reason>' for a cgroup under this user's user@<uid>.service:
    (path below the user's slice, e.g. user@1000.service/app.slice/x.scope, True when the reason
    names swap), else None."""
    m = re.match(r"^Killed (\S+) due to (.*)$", (message or "").strip())
    if not m:
        return None
    top = f"/user.slice/user-{uid}.slice/"
    path = m.group(1).rstrip("/")
    if not path.startswith(top + f"user@{uid}.service/"):
        return None
    return path[len(top):], "swap" in m.group(2).lower()


def level(mem, psi):
    """ok, mild or high: the rules the watchdog and the window share."""
    total = mem.get("total") or 0
    avail = mem.get("available") or 0
    some = psi["some"]["avg10"] if psi else 0.0
    full = psi["full"]["avg10"] if psi else 0.0
    if some >= 25 or full >= 10 or (total and avail < 0.05 * total):
        return "high"
    if some >= 7.5 or (total and avail < 0.10 * total):
        return "mild"
    return "ok"
