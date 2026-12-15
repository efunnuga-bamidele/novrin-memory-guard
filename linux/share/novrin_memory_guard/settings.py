"""The person's choices: ~/.config/novrin-memory-guard/settings.json (see docs/cli.md, `settings`).

The watchdog reads them on every snapshot (load() is cheap); the command changes them, and so does the
watchdog's "Don't warn about …" button (mute), each read-modify-write under settings.lock. A missing or
broken file, or a broken field, means the default for that field: settings never stop the guard."""

import contextlib
import fcntl
import json
import os
import re
import threading

DEFAULTS = {"pauseBackground": True, "warnLow": True, "muted": [], "budgets": {}}
ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._@+-]{0,199}$")  # an app group id, as `status` shows it
MIN_BUDGET = 256 * 2 ** 20       # 0.25 GB
MAX_BUDGET = 1024 * 2 ** 30      # 1 TB


def config_dir():
    base = os.environ.get("XDG_CONFIG_HOME") or os.path.join(os.path.expanduser("~"), ".config")
    return os.path.join(base, "novrin-memory-guard")


def path():
    return os.path.join(config_dir(), "settings.json")


def clean(data):
    """Every field checked on its own; anything wrong is replaced by its default."""
    data = data if isinstance(data, dict) else {}
    out = {}
    for key in ("pauseBackground", "warnLow"):
        out[key] = data[key] if isinstance(data.get(key), bool) else DEFAULTS[key]
    muted = data.get("muted")
    out["muted"] = sorted({m for m in muted if isinstance(m, str) and ID_RE.match(m)}) \
        if isinstance(muted, list) else []
    budgets = data.get("budgets")
    out["budgets"] = {k: v for k, v in sorted(budgets.items())
                      if isinstance(k, str) and ID_RE.match(k) and isinstance(v, int)
                      and not isinstance(v, bool) and MIN_BUDGET <= v <= MAX_BUDGET} \
        if isinstance(budgets, dict) else {}
    return out


def load():
    try:
        with open(path(), encoding="utf-8") as f:
            return clean(json.load(f))
    except (OSError, ValueError):
        return clean({})


def save(data):
    """Writes the cleaned settings atomically (temp file + rename). Raises OSError."""
    data = clean(data)
    os.makedirs(config_dir(), exist_ok=True)
    target = path()
    tmp = f"{target}.{os.getpid()}.{threading.get_ident()}.tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=1, sort_keys=True)
        f.flush()
        os.fsync(f.fileno())
    os.replace(tmp, target)
    return data


@contextlib.contextmanager
def locked():
    """Serialises read-modify-write of settings.json between the command and the watchdog
    (settings.lock next to it). Raises OSError."""
    os.makedirs(config_dir(), exist_ok=True)
    with open(os.path.join(config_dir(), "settings.lock"), "a", encoding="utf-8") as f:
        fcntl.flock(f, fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(f, fcntl.LOCK_UN)


def update(fields_of):
    """Under the lock: loads, applies `fields_of(settings)` (a dict of already valid values), saves
    and returns the new settings. Raises OSError."""
    with locked():
        data = load()
        data.update(fields_of(data))
        return save(data)


def change(**fields):
    """Applies `fields` (already valid values) under the lock; returns the new settings."""
    return update(lambda _: fields)


def mute(group_id):
    """Adds an app id to `muted` (the watchdog's "Don't warn about …" button). ValueError for an id
    that fails ID_RE: clean() would drop it, so it could never be muted."""
    if not isinstance(group_id, str) or not ID_RE.match(group_id):
        raise ValueError(f"not an app id: {group_id!r}")
    return update(lambda data: {"muted": sorted(set(data["muted"]) | {group_id})})
