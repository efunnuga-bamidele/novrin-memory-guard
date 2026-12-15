"""The person's choices: ~/.config/novrin-memory-guard/settings.json (see docs/cli.md, `settings`).

The watchdog reads them on every snapshot (load() is cheap), the command changes them. A missing or
broken file, or a broken field, means the default for that field: settings never stop the guard."""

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


def change(**fields):
    """Loads, applies `fields` (already valid values), saves and returns the new settings."""
    data = load()
    data.update(fields)
    return save(data)


def mute(group_id):
    """Adds an app id to `muted` (the watchdog's "Don't warn about …" button and `settings mute`)."""
    data = load()
    return save({**data, "muted": sorted(set(data["muted"]) | {group_id})})
