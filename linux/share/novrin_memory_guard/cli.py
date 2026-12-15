"""novrin-memory-guard: status, check, close, pause, resume, log. JSON on stdout (see docs/cli.md)."""

import json
import sys
import time

from . import actions, fmt, readers, report, state

USAGE = "Use: novrin-memory-guard status | check [--pace MS] | close <id> | pause | resume | log [--days N]"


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


def main(argv):
    cmd, args = (argv[0], argv[1:]) if argv else ("", [])
    try:
        if cmd in ("status", "pause", "resume") and args:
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
        elif cmd not in ("status", "pause", "resume", "close"):
            raise ValueError
    except ValueError:
        _print({"ok": False, "error": USAGE})
        return 2

    if cmd in ("status", "pause"):
        # The window polls status every 10 s, so an expired pause is thawed even with the watchdog
        # down. The guard's own cap is left to a running watchdog, which also starts its cooldown.
        # Best effort: a state directory that cannot be written must not stop status or pause.
        # wait=False: the window polls status every 10 s and must not queue behind a pause that
        # holds the lock across a slow freeze; the next poll tries again.
        try:
            actions.thaw_expired(guard=report.guard_running() is not True, wait=False)
        except BlockingIOError:
            pass
        except OSError as e:
            sys.stderr.write(f"novrin-memory-guard: could not check pause limits: {e}\n")
    if cmd == "status":
        _print(report.status())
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
        _print({"ok": True, "resumed": actions.resume(orphans=True)})
    elif cmd == "log":
        _print({"entries": state.read_log(days)})
    return 0
