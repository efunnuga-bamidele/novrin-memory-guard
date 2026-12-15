"""The user's cgroup tree: units, app groups, the background jobs, and freeze/thaw/stop."""

import os
import re
import time
from dataclasses import dataclass

from . import env, state

# The background jobs Memory Guard may pause: unit -> (name, phrase used inside a sentence).
PAUSABLE = {
    "kde-baloo.service": ("File indexing", "file indexing"),
    "novrin-shield-scan.service": ("Shield scan", "the Shield scan"),
    "novrin-shield-realtime.service": ("Shield download check", "the Shield download check"),
}

CONTAINER_RE = re.compile(r"^libpod-([0-9a-f]{12,})\.scope$")
APP_SCOPE_RE = re.compile(r"^app-(.+)-[^-]+\.scope$")
APP_SERVICE_RE = re.compile(r"^app-(.+?)@.*\.service$")


@dataclass
class Unit:
    name: str      # unit name as systemd knows it (escapes kept, e.g. \x2d)
    rel: str       # path below the cgroup root, e.g. user@1000.service/app.slice/x.scope
    path: str      # full cgroup directory
    bytes: int     # memory.current


def unescape(text):
    return re.sub(r"\\x([0-9a-fA-F]{2})", lambda m: chr(int(m.group(1), 16)), text)


def _read_int(path):
    try:
        with open(path, encoding="ascii") as f:
            return int(f.read().split()[0])
    except (OSError, ValueError, IndexError):
        return None


def walk():
    """Every unit cgroup (.service / .scope) under the user's slice; slices and the user manager are opened."""
    out = []

    def visit(directory, rel):
        try:
            entries = sorted(os.scandir(directory), key=lambda e: e.name)
        except OSError:
            return
        for e in entries:
            if not e.is_dir(follow_symlinks=False):
                continue
            r = f"{rel}/{e.name}" if rel else e.name
            if e.name.endswith(".slice") or (not rel and e.name.startswith("user@") and e.name.endswith(".service")):
                visit(e.path, r)
            elif e.name.endswith((".scope", ".service")):
                out.append(Unit(e.name, r, e.path, _read_int(os.path.join(e.path, "memory.current")) or 0))

    visit(env.cgroup_root(), "")
    return out


def find(units, name):
    for u in units:
        if u.name == name:
            return u
    return None


def _parents(u):
    return u.rel.split("/")[:-1]


def is_frozen(u):
    text = env.read_text(os.path.join(u.path, "cgroup.events")) if u else None
    return bool(text) and re.search(r"^frozen 1$", text, re.M) is not None


def cpu_usage(u):
    text = env.read_text(os.path.join(u.path, "cpu.stat")) or ""
    m = re.search(r"^usage_usec (\d+)$", text, re.M)
    return int(m.group(1)) if m else None


# --- names -----------------------------------------------------------------------------------------

WRAPPERS = ("flatpak", "snap", "env", "sh", "bash", "distrobox", "distrobox-enter", "toolbox", "gtk-launch",
            "kioclient", "kioclient5", "xdg-open", "gio")


def _program(exec_value):
    """What an Exec= line runs, for telling apps apart: the program's file name; after `env` and its
    VAR=value words, the program that follows; for `flatpak run`, "flatpak:<app id>". Another
    launcher that names its app somewhere else in the line (snap, distrobox, sh -c …) gives None, so
    two entries are never taken for one app only because they share a launcher."""
    words = [w.strip('"').strip("'") for w in exec_value.split()]
    if words and os.path.basename(words[0]) == "env":
        words = words[1:]
        while words and (words[0].startswith("-") or "=" in words[0]):
            words = words[1:]
    if not words:
        return None
    prog = os.path.basename(words[0])
    if prog == "flatpak" and "run" in words:
        rest = [w for w in words[words.index("run") + 1:] if not w.startswith("-") and not w.startswith("@@")]
        return f"flatpak:{rest[0]}" if rest else None
    return None if prog in WRAPPERS else (prog or None)


def _desktop_fields(path):
    """(Name=, Categories= list, hidden, program) of a .desktop file's [Desktop Entry] section:
    hidden is NoDisplay=true or Hidden=true, program the file name of Exec='s first word. Spaces
    around "=" are allowed ("Name = Foo")."""
    section, name, categories, hidden, program = None, None, [], False, None
    for line in (env.read_text(path) or "").splitlines():
        line = line.strip()
        if line.startswith("["):
            section = line
            continue
        key, eq, value = line.partition("=")
        if section != "[Desktop Entry]" or not eq:
            continue
        key, value = key.strip(), value.strip()
        if key == "Name" and name is None:
            name = value or None
        elif key == "Categories":
            categories = [c.strip() for c in value.split(";") if c.strip()]
        elif key in ("NoDisplay", "Hidden") and value.lower() == "true":
            hidden = True
        elif key == "Exec" and program is None:
            program = _program(value)
    return name, categories, hidden, program


_INDEX = {}  # {"key": the folders' (path, mtime) list, "visible": …, "hidden": …} (see _index)


def _index():
    """The application folders, read again only when a folder's mtime changes (an app installed or
    removed): "visible" {(Name=, program): {file name: path}} of the visible entries (a file name
    found in two folders counts once, from the first), and "hidden" the lower-case stems of the
    hidden ones."""
    key = []
    for d in [os.path.join(x, "applications") for x in env.data_dirs()]:
        try:
            key.append((d, os.stat(d).st_mtime_ns))
        except OSError:
            key.append((d, None))
    if _INDEX.get("key") != key:
        visible, hidden, seen = {}, set(), set()
        for d, mtime in key:
            if mtime is None:
                continue
            try:
                files = sorted(os.listdir(d))
            except OSError:
                continue
            for f in files:
                if not f.endswith(".desktop") or f in seen:
                    continue
                seen.add(f)
                n, _, hid, prog = _desktop_fields(os.path.join(d, f))
                if hid:
                    hidden.add(f[:-8].lower())
                elif n and prog:
                    visible.setdefault((n, prog), {})[f] = os.path.join(d, f)
        _INDEX.update(key=key, visible=visible, hidden=hidden)
    return _INDEX


def _visible_twin(path, name, program):
    """(id, path) of the one visible .desktop entry with the same Name= and the same program as the
    hidden entry at `path`, else None. Chrome's package installs google-chrome.desktop
    (NoDisplay=true) beside com.google.Chrome.desktop, and windows start under either id: one app,
    so one row, one budget. A copy of the same file in another folder is not a twin."""
    if not program:
        return None
    found = dict(_index()["visible"].get((name, program), {}))
    found.pop(os.path.basename(path), None)
    if len(found) != 1:
        return None
    f, p = found.popitem()
    return f[:-8], p


def _entry(gid, path):
    """(id, Name=, is a terminal, joined a twin) for a matched .desktop file, or None when it has no
    Name=. A hidden entry with one visible twin takes the twin's id, and the twin's Categories=
    decide whether it is a terminal."""
    name, categories, hidden, program = _desktop_fields(path)
    if not name:
        return None
    twin = _visible_twin(path, name, program) if hidden else None
    if twin:
        return twin[0], name, "TerminalEmulator" in _desktop_fields(twin[1])[1], True
    return gid, name, "TerminalEmulator" in categories, False


def _lookup(app_id):
    """desktop_lookup with a fourth field: True when a hidden entry gave way to its visible twin."""
    dirs = [os.path.join(d, "applications") for d in env.data_dirs()]
    for d in dirs:
        p = os.path.join(d, f"{app_id}.desktop")
        if os.path.isfile(p):
            found = _entry(app_id, p)
            if found:
                return found
    want = app_id.lower()
    for d in dirs:
        try:
            files = sorted(os.listdir(d))
        except OSError:
            continue
        for f in files:
            stem = f[:-8] if f.endswith(".desktop") else None
            if stem and (stem.lower() == want or stem.lower().endswith("." + want)):
                found = _entry(stem, os.path.join(d, f))
                if found:
                    return found
    for d in dirs:
        try:
            files = sorted(os.listdir(d))
        except OSError:
            continue
        for f in files:
            if f.lower().endswith("-" + want + ".desktop"):
                found = _entry(app_id, os.path.join(d, f))
                if found:
                    return found
    return None


def desktop_lookup(app_id):
    """(desktop id, Name=, is a terminal) for an app id: exact file first, then a case-insensitive
    '…<.id>' match, then '<anything>-<id>.desktop' (a distrobox export such as
    aevora-claude-com.anthropic.Claude). A terminal has TerminalEmulator in Categories=. A hidden
    entry with one visible twin gives the twin's id (see _visible_twin)."""
    found = _lookup(app_id)
    return found[:3] if found else None


def twin_of(app_id):
    """The visible twin's id when desktop_lookup resolves `app_id` through a hidden entry that has
    one, else None. Cheap when no hidden entry's stem could match the id (the usual case)."""
    want = app_id.lower()
    if not any(h == want or h.endswith("." + want) or h.endswith("-" + want) for h in _index()["hidden"]):
        return None
    found = _lookup(app_id)
    return found[0] if found and found[3] else None


def desktop_entry(app_id):
    """(desktop id, Name=) for an app id, or None (see desktop_lookup)."""
    found = desktop_lookup(app_id)
    return found[:2] if found else None


def container_name(full_hash):
    r = env.run([env.tool("podman"), "inspect", "--format", "{{.Name}}", full_hash], timeout=5)
    name = r.stdout.strip() if r and r.returncode == 0 else ""
    return f"{name} (container)" if name else f"Container {full_hash[:12]}"


# --- groups ----------------------------------------------------------------------------------------

def listed(u):
    """session.slice, init.scope and the guard itself are never shown."""
    return "session.slice" not in _parents(u) and u.name not in ("init.scope", env.GUARD_UNIT)


def launched_app(u):
    """The app id of a launched app (app-<id>-<n>.scope, app-<id>@<x>.service in app.slice) before
    any .desktop lookup, else None."""
    if "app.slice" not in _parents(u):
        return None
    am = APP_SCOPE_RE.match(u.name) or APP_SERVICE_RE.match(u.name)
    if not am:
        return None
    app_id = unescape(am.group(1))
    for prefix in ("flatpak-", "gnome-"):
        if app_id.startswith(prefix) and len(app_id) > len(prefix):
            app_id = app_id[len(prefix):]
    return app_id


def classify(u, cache):
    """(id, name, kind, closable) for one unit. `cache` keeps looked-up names between calls.
    Only launched apps (app-<id>-<n>.scope, app-<id>@<x>.service in app.slice) are closable: plain
    services there (flatpak-session-helper, portals, dbus-*) keep the session working. A terminal
    (TerminalEmulator in its .desktop Categories=) is an app but not closable: closing it ends
    everything running in it."""
    m = CONTAINER_RE.match(u.name)
    if m:
        key = ("container", m.group(1))
        if key not in cache:
            cache[key] = container_name(m.group(1))
        return u.name, cache[key], "container", False
    app_id = launched_app(u)
    if app_id is not None:
        key = ("app", app_id)
        if key not in cache:
            cache[key] = desktop_lookup(app_id) or (app_id, plain_name(app_id), False)
        gid, name, terminal = cache[key]
        return gid, name, "app", not terminal
    if u.name in PAUSABLE:
        name = PAUSABLE[u.name][0]
    else:
        name = unescape(u.name.rsplit(".", 1)[0])
    return u.name, name, "service", False


def reason(kind, closable):
    """Why a group cannot be closed: "terminal", "container" or "service"; None when it can."""
    if closable:
        return None
    return "terminal" if kind == "app" else kind


def groups(units, cache=None):
    """All listed groups, largest first."""
    cache = {} if cache is None else cache
    by_id = {}
    for u in units:
        if not listed(u):
            continue
        gid, name, kind, closable = classify(u, cache)
        g = by_id.setdefault(gid, {"id": gid, "name": name, "kind": kind, "bytes": 0, "units": [],
                                   "closable": closable, "reason": reason(kind, closable)})
        g["bytes"] += u.bytes
        g["units"].append(u.name)
    return sorted(by_id.values(), key=lambda g: (-g["bytes"], g["id"]))


def sizes(units, wanted):
    """{group id: bytes} for the listed groups whose id is in `wanted`, as groups() would id them, but
    cheaply (`status --brief`): no container names, and a .desktop lookup only for an app whose id
    could resolve to a wanted id (desktop_lookup returns the id itself, a hidden entry's visible twin
    (twin_of), or a file stem that equals it
    or ends in ".<id>", case-insensitively)."""
    wanted_lower = [w.lower() for w in wanted]
    ids = {}
    out = {}
    for u in units:
        if not listed(u):
            continue
        app_id = launched_app(u)
        if app_id is None:
            gid = u.name  # a container or a service: its id is the unit name
        elif app_id in ids:
            gid = ids[app_id]
        else:
            a = app_id.lower()
            maybe = any(w == a or w.endswith("." + a) for w in wanted_lower) or twin_of(app_id) in wanted
            gid = ids[app_id] = ((desktop_lookup(app_id) or (app_id,))[0] if maybe else app_id)
        if gid in wanted:
            out[gid] = out.get(gid, 0) + u.bytes
    return out


def plain_name(app_id):
    """The name of an app with no .desktop entry (Chromium's web-app windows run as
    org.chromium.Chromium): the last part of a reverse-DNS id with a capital first letter
    ("Chromium", org.kde.konsole gives "Konsole"), else the id itself."""
    last = app_id.rsplit(".", 1)[-1]
    return last[:1].upper() + last[1:] if "." in app_id and last else app_id


def short_name(group):
    """The word used in "Close Chrome" and "Chrome, 4.1 GB": the first word of the name, or for an app
    the word of its name that matches the last part of its id ("Google Chrome", com.google.Chrome)."""
    name = group["name"]
    words = name.split()
    if group.get("kind") == "app":
        last = group["id"].rsplit(".", 1)[-1]
        if name == group["id"]:
            return last
        for w in words:
            if w.lower() == last.lower():
                return w
    return words[0] if words else name


# --- background jobs -------------------------------------------------------------------------------

def show(unit_names):
    """systemctl --user show for these units: name -> {LoadState, ActiveState}, or None when unreadable."""
    r = env.run([env.tool("systemctl"), "--user", "show", "-p", "Id,LoadState,ActiveState", *unit_names])
    if r is None or r.returncode != 0 or not r.stdout.strip():
        return None
    out = {}
    for block in re.split(r"\n\s*\n", r.stdout.strip()):
        props = dict(line.split("=", 1) for line in block.splitlines() if "=" in line)
        if props.get("Id"):
            out[props["Id"]] = props
    return out


def background(units, paused=None, now=None):
    """The installed pausable jobs and their state, or None when systemd could not be asked."""
    now = time.time() if now is None else now
    info = show(list(PAUSABLE))
    if info is None:
        return None
    paused = state.load_paused() if paused is None else paused
    samples = state.read_json("cpu.json", {})
    saved = state.newest_sample(samples)
    out = []
    for name, (label, _) in PAUSABLE.items():
        props = info.get(name, {})
        if props.get("LoadState") != "loaded":
            continue
        u = find(units, name)
        active = props.get("ActiveState") in ("active", "activating", "reloading")
        if u is not None and is_frozen(u):
            st = "paused"
        elif not active or u is None:
            st = "inactive"
        else:
            usage = cpu_usage(u)
            idle = state.observe_cpu(samples, name, usage, now) if usage is not None else None
            st = "idle" if idle else "running"
        p = paused.get(name) if st == "paused" else None
        out.append({"unit": name, "name": label, "state": st,
                    "pausedBy": p.get("by") if p else None, "pausedSince": p.get("since") if p else None})
    if saved is None or not 0 <= now - saved < state.SAMPLE_EVERY:  # fsynced, so not on every call
        try:
            state.write_json("cpu.json", samples)
        except OSError:
            pass
    return out


# --- freeze / thaw / stop --------------------------------------------------------------------------

def freeze_refusal(unit, rel):
    """Why a unit must never be frozen, or None. Apps in app.slice, anything in session.slice
    (Plasma, KWin), containers (they hold the user's terminals) and the guard itself."""
    parents = rel.split("/")[:-1]
    if unit == env.GUARD_UNIT:
        return "itself"
    if "session.slice" in parents:
        return "session"
    if "app.slice" in parents and unit not in PAUSABLE:
        return "app"
    if CONTAINER_RE.match(unit):
        return "container"
    return None


def freeze(u):
    if freeze_refusal(u.name, u.rel):
        return False
    r = env.run([env.tool("systemctl"), "--user", "freeze", u.name], timeout=30)
    return r is not None and r.returncode == 0


def thaw(unit_name):
    """Thaws a unit; True when it is no longer frozen (or no longer running)."""
    r = env.run([env.tool("systemctl"), "--user", "thaw", unit_name], timeout=30)
    if r is not None and r.returncode == 0:
        return True
    return not is_frozen(find(walk(), unit_name))


def stop(unit_names):
    r = env.run([env.tool("systemctl"), "--user", "stop", *unit_names], timeout=60)
    return r is not None and r.returncode == 0
