"""growth.json: every listed group's bytes, sampled by the watchdog once a minute and kept 35 minutes.
From it come each group's `grew` (in `status`) and the watchdog's growing-app rule (docs/cli.md)."""

from . import state

GB = 1024 ** 3
KEEP = 35 * 60
WINDOW = 30 * 60
EVERY = 50          # the snapshot runs every 60 s; a little slack so a sample is never skipped
FRESH = 150         # a newest sample older than this means no watchdog: `grew` is null
GROW_BY = int(1.5 * GB)
MIN_SIZE = 2 * GB
SHRINK = 256 * 2 ** 20


def load():
    """[(time, {id: bytes})], oldest first; anything malformed is skipped."""
    out = []
    for s in state.read_json("growth.json", {}).get("samples", []):
        t = state.parse_time(s.get("time")) if isinstance(s, dict) else None
        grps = s.get("groups") if t is not None else None
        if isinstance(grps, dict):
            out.append((t, {k: v for k, v in grps.items() if isinstance(v, int) and not isinstance(v, bool)}))
    return sorted(out, key=lambda s: s[0])


def record(samples, grps, now):
    """Adds this snapshot to `samples` (in place), drops samples over 35 minutes old and writes
    growth.json. Does nothing when the newest sample is under a minute old. True when written."""
    if samples and 0 <= now - samples[-1][0] < EVERY:
        return False
    samples.append((now, {g["id"]: g["bytes"] for g in grps}))
    samples[:] = [s for s in samples if 0 <= now - s[0] <= KEEP]
    state.write_json("growth.json", {"samples": [{"time": state.now_iso(t), "groups": g} for t, g in samples]},
                     compact=True)
    return True


def _base(samples, gid, now):
    """Index of the oldest sample at least 30 minutes old that has the group, or None."""
    for i, (t, g) in enumerate(samples):
        if now - t >= WINDOW and gid in g:
            return i
    return None


def grew(samples, gid, now_bytes, now):
    """Bytes now minus bytes in the oldest sample at least 30 minutes old; None without one, or when
    the group is missing from the newest sample."""
    if not samples or gid not in samples[-1][1]:
        return None
    i = _base(samples, gid, now)
    return None if i is None else now_bytes - samples[i][1][gid]


def annotate(grps, now):
    """Sets each group's `grew` from growth.json (all None when the watchdog is not sampling)."""
    samples = load()
    fresh = bool(samples) and 0 <= now - samples[-1][0] <= FRESH
    for g in grps:
        g["grew"] = grew(samples, g["id"], g["bytes"], now) if fresh else None


def growing(samples, group, now):
    """The growing-app rule: an app that grew at least 1.5 GB, now uses at least 2 GB, and did not
    shrink by more than 256 MB between any two samples in the window. Returns `grew` or None."""
    if group.get("kind") != "app" or group["bytes"] < MIN_SIZE:
        return None
    gid = group["id"]
    by = grew(samples, gid, group["bytes"], now)
    if by is None or by < GROW_BY:
        return None
    peak = None
    for _, g in samples[_base(samples, gid, now):]:
        if gid not in g:
            continue
        if peak is not None and peak - g[gid] > SHRINK:
            return None
        peak = g[gid] if peak is None else max(peak, g[gid])
    if peak is not None and peak - group["bytes"] > SHRINK:
        return None
    return by
