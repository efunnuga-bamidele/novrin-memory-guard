"""novrin-memory-guard: status, check, close, pause, resume, log, settings. JSON on stdout (see docs/cli.md)."""

import json
import re
import sys
import time

from . import actions, fmt, readers, report, settings, state, units

USAGE = ("Use: novrin-memory-guard status [--brief] | check [--pace MS] | close <id> | pause | resume | "
         "log [--days N] | settings [pause on|off | warn on|off | mute <id> | unmute <id> | budget <id> <GB>|off]")
GB_RE = re.compile(r"^\d+(\.\d)?$")  # "4" or "4.5": at most one decimal
SAVE_FAILED = "Could not save Memory Guard's settings."
STATE_FAILED = "Memory Guard could not write its state folder."


def _print(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()


def _option(args, flag):
    """[] -> None; ['--flag', 'N'] or ['--flag=N'] -> int N >= 0; anything else -> ValueError."""
    if not args:
        return None
    if len(args) == 2 and args[0] == flag:
        value = args[1]
    elif len(args) == 1 and args[0].startswith(flag + "="):
        value = args[0][len(flag) + 1:]
    else:
        raise ValueError
    if not value.isdigit():
        raise ValueError
    return int(value)


def _switch(word):
    if word not in ("on", "off"):
        raise ValueError
    return word == "on"


def _app_id(text):
    if not settings.ID_RE.match(text):
        raise ValueError
    return text


def _settings_change(args):
    """`settings` arguments -> (settings -> fields to change, log sentence, app id the sentence names as
    {app} or None). ValueError on a usage error. [] -> (None, None, None): only print the settings.
    The first item is run by settings.update under the settings lock."""
    if not args:
        return None, None, None
    verb, rest = args[0], args[1:]
    if verb in ("pause", "warn") and len(rest) == 1:
        on = _switch(rest[0])
        word = "on" if on else "off"
        if verb == "pause":
            return lambda _: {"pauseBackground": on}, f"Turned {word} pausing background work.", None
        return lambda _: {"warnLow": on}, f"Turned {word} warnings when memory is nearly full.", None
    if verb in ("mute", "unmute") and len(rest) == 1:
        gid = _app_id(rest[0])

        def muted(data):
            m = set(data["muted"])
            return {"muted": sorted(m | {gid} if verb == "mute" else m - {gid})}
        return muted, ("Muted" if verb == "mute" else "Unmuted") + " warnings for {app}.", gid
    if verb == "budget" and len(rest) == 2:
        gid = _app_id(rest[0])
        if rest[1] == "off":
            return lambda data: {"budgets": {k: v for k, v in data["budgets"].items() if k != gid}}, \
                "Removed the budget for {app}.", gid
        if not GB_RE.match(rest[1]):
            raise ValueError
        size = round(float(rest[1]) * fmt.GB)
        if not settings.MIN_BUDGET <= size <= settings.MAX_BUDGET:
            raise ValueError
        return lambda data: {"budgets": {**data["budgets"], gid: size}}, \
            f"Set a {fmt.size(size)} budget for {{app}}.", gid
    raise ValueError


def _settings(args):
    """The `settings` command: (exit code, JSON object). ValueError on a usage error."""
    fields, sentence, gid = _settings_change(args)
    if fields is None:
        return 0, {"ok": True, "settings": settings.load()}
    if gid is not None:  # name the app as status does when it is running, else by its id
        group = next((g for g in units.groups(units.walk()) if g["id"] == gid), None)
        sentence = sentence.format(app=group["name"] if group else gid)
    try:
        new = settings.update(fields)
    except OSError:
        return 1, {"ok": False, "error": SAVE_FAILED}
    try:  # the settings are saved: a log that cannot be written does not undo that
        state.action("settings", sentence)
    except OSError as e:
        sys.stderr.write(f"novrin-memory-guard: could not log the change: {e}\n")
    return 0, {"ok": True, "settings": new}


def main(argv):
    try:
        return _main(argv)
    except OSError as e:
        sys.stderr.write(f"novrin-memory-guard: {e}\n")
        _print({"ok": False, "error": STATE_FAILED})
        return 1


def _main(argv):
    cmd, args = (argv[0], argv[1:]) if argv else ("", [])
    try:
        if cmd == "status" and args not in ([], ["--brief"]):
            raise ValueError
        if cmd in ("pause", "resume") and args:
            raise ValueError
        if cmd == "check":
            pace = _option(args, "--pace") or 0
        elif cmd == "log":
            days = _option(args, "--days")
            days = 7 if days is None else days
            if days < 1:
                raise ValueError
        elif cmd == "close" and len(args) != 1:
            raise ValueError
        elif cmd == "settings":
            code, out = _settings(args)
            _print(out)
            return code
        elif cmd not in ("status", "pause", "resume", "close"):
            raise ValueError
    except ValueError:
        _print({"ok": False, "error": USAGE})
        return 2

    running = report.ASK
    if cmd in ("status", "pause"):
        running = report.guard_running()  # asked once: the cap below and status share the answer
        # The window polls status every 10 s, so an expired pause is thawed even with the watchdog
        # down. The guard's own cap is left to a running watchdog, which also starts its cooldown.
        # Best effort: a state directory that cannot be written must not stop status or pause.
        # wait=False: the window polls status every 10 s and must not queue behind a pause that
        # holds the lock across a slow freeze; the next poll tries again.
        try:
            actions.thaw_expired(guard=running is not True, wait=False)
        except BlockingIOError:
            pass
        except OSError as e:
            sys.stderr.write(f"novrin-memory-guard: could not check pause limits: {e}\n")
    if cmd == "status" and args:
        _print(report.brief(running=running))
    elif cmd == "status":
        _print(report.status(running=running))
    elif cmd == "check":
        for event in report.check_events(report.status()):
            _print(event)
            if event["event"] == "step" and pace:
                time.sleep(pace / 1000)
    elif cmd == "close":
        code, out = actions.close(args[0])
        _print(out)
        return code
    elif cmd == "pause":
        psi = readers.pressure()
        reason = f" Memory pressure {fmt.pct(psi['some']['avg10'])}." if psi else ""
        res = actions.pause(by="user", reason=reason)
        if res is None:
            _print({"ok": False, "error": "Could not ask systemd about the background jobs."})
            return 1
        frozen, failed = res
        if failed:
            _print({"ok": False, "paused": frozen, "error": f"Could not pause {actions.phrases(failed)}."})
            return 1
        _print({"ok": True, "paused": frozen})
    elif cmd == "resume":
        failed = []
        resumed = actions.resume(orphans=True, failed=failed)
        if failed:
            _print({"ok": False, "resumed": resumed, "error": f"Could not resume {actions.phrases(failed)}."})
            return 1
        _print({"ok": True, "resumed": resumed})
    elif cmd == "log":
        _print({"entries": state.read_log(days)})
    return 0
