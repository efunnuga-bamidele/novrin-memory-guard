"""State files: paused.json, daemon.json, cpu.json and the log (log.jsonl, rotated to log.1.jsonl)."""

import contextlib
import datetime
import fcntl
import json
import os
import threading
import time

from . import env

LOG_LIMIT = 10 * 1024 * 1024
_log_lock = threading.Lock()


def now_iso(t=None):
    """ISO 8601 with offset, local time, whole seconds."""
    dt = datetime.datetime.fromtimestamp(t, datetime.timezone.utc) if t is not None else \
        datetime.datetime.now(datetime.timezone.utc)
    return dt.astimezone().isoformat(timespec="seconds")


def parse_time(text):
    try:
        dt = datetime.datetime.fromisoformat(text)
    except (TypeError, ValueError):
        return None
    if dt.tzinfo is None:
        dt = dt.astimezone()
    return dt.timestamp()


def path(name):
    return os.path.join(env.state_dir(), name)


def read_json(name, default):
    text = env.read_text(path(name))
    if text is None:
        return default
    try:
        data = json.loads(text)
    except ValueError:
        return default
    return data if isinstance(data, type(default)) else default


def write_json(name, data, compact=False):
    """Writes atomically (temp file + rename, fsynced); `compact` drops the indent and spaces."""
    os.makedirs(env.state_dir(), exist_ok=True)
    target = path(name)
    tmp = f"{target}.{os.getpid()}.{threading.get_ident()}.tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        if compact:
            json.dump(data, f, separators=(",", ":"), sort_keys=True)
        else:
            json.dump(data, f, indent=1, sort_keys=True)
        f.flush()
        os.fsync(f.fileno())
    os.replace(tmp, target)


@contextlib.contextmanager
def locked(wait=True):
    """Serialises read-modify-write of paused.json between the watchdog and the command. With
    wait=False it raises BlockingIOError at once when someone else holds the lock."""
    os.makedirs(env.state_dir(), exist_ok=True)
    with open(path(".lock"), "a", encoding="utf-8") as f:
        fcntl.flock(f, fcntl.LOCK_EX if wait else fcntl.LOCK_EX | fcntl.LOCK_NB)
        try:
            yield
        finally:
            fcntl.flock(f, fcntl.LOCK_UN)


def load_paused():
    """unit -> {"by": "guard"|"user", "since": iso}."""
    units = read_json("paused.json", {}).get("units", {})
    return {u: v for u, v in units.items() if isinstance(v, dict)}


def save_paused(units):
    write_json("paused.json", {"units": units})


def load_daemon():
    return read_json("daemon.json", {})


def save_daemon(data):
    write_json("daemon.json", data)


# --- CPU samples (for "idle": under 2% of one CPU over the last 2 minutes) -------------------------

IDLE_WINDOW = 120
IDLE_SHARE = 0.02
SAMPLE_KEEP = 600
SAMPLE_EVERY = 30  # cpu.json is rewritten at most this often; the 120 s window needs no finer samples


def observe_cpu(samples, unit, usage_usec, now):
    """Adds a sample; returns True (idle), False (busy) or None (not enough history yet)."""
    kept = [s for s in samples.get(unit, [])
            if isinstance(s, list) and len(s) == 2 and 0 <= now - s[0] <= SAMPLE_KEEP and s[1] <= usage_usec]
    old = [s for s in kept if now - s[0] >= IDLE_WINDOW]
    idle = None
    if old:
        t0, u0 = old[-1]
        idle = (usage_usec - u0) / ((now - t0) * 1e6) < IDLE_SHARE
    kept.append([now, usage_usec])
    samples[unit] = kept[-20:]
    return idle


def newest_sample(samples):
    """The time of the newest sample in cpu.json's data, or None."""
    times = [s[0] for kept in samples.values() if isinstance(kept, list)
             for s in kept if isinstance(s, list) and len(s) == 2 and isinstance(s[0], (int, float))]
    return max(times, default=None)


# --- log ---------------------------------------------------------------------------------------------

def log(entry, sync=False):
    """Appends one JSON line; rotates to log.1.jsonl at LOG_LIMIT; fsyncs when asked."""
    line = json.dumps(entry, sort_keys=True) + "\n"
    with _log_lock:
        os.makedirs(env.state_dir(), exist_ok=True)
        target = path("log.jsonl")
        try:
            if os.path.getsize(target) >= LOG_LIMIT:
                os.replace(target, path("log.1.jsonl"))
        except OSError:
            pass
        with open(target, "a", encoding="utf-8") as f:
            f.write(line)
            f.flush()
            if sync:
                os.fsync(f.fileno())


def action(kind, what, at=None, **extra):
    """An action line, timed now or at `at` (seconds since the epoch) when it happened earlier."""
    log({"time": now_iso(at), "kind": "action", "action": kind, "what": what, **extra}, sync=True)


def read_log(days, now=None, limit=500):
    """Entries of the last `days` days, newest first, at most `limit`."""
    cutoff = (now if now is not None else time.time()) - days * 86400
    entries = []
    for name in ("log.1.jsonl", "log.jsonl"):
        for line in (env.read_text(path(name)) or "").splitlines():
            try:
                e = json.loads(line)
            except ValueError:
                continue
            t = parse_time(e.get("time")) if isinstance(e, dict) else None
            if t is not None and t >= cutoff:
                entries.append((t, len(entries), e))
    entries.sort(key=lambda x: (x[0], x[1]), reverse=True)
    return [e for _, _, e in entries[:limit]]
