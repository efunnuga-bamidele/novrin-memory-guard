#!/usr/bin/bash
# Check a built RPM (CI, in a Fedora container, as root): rpmlint without errors, exactly the files,
# modes and symbolic links of packaging/files-expected.txt, installs with its dependencies, the
# commands it relies on are there afterwards, the command answers with JSON, and the watchdog's
# user unit is enabled for every user by %post through the user preset.
# usage: scripts/check-rpm.sh dist/novrin-memory-guard-X.Y.Z-1.noarch.rpm
set -euo pipefail
cd "$(dirname "$0")/.."
rpm="${1:?usage: scripts/check-rpm.sh RPM}"

echo "== rpmlint (errors fail, warnings are printed)"
rpmlint "${rpm}"

echo "== files, modes and links against packaging/files-expected.txt (directories not listed)"
# rpm --dump: path size mtime digest mode owner group isconfig isdoc rdev symlink. A regular file
# is "MODE PATH"; a symbolic link is "link PATH -> TARGET", so a changed target fails too.
rpm -qp --dump "${rpm}" | while read -r path _ _ _ mode _ _ _ _ _ target; do
    case "${mode}" in
        0100*) printf '%04o %s\n' "$((8#${mode} & 8#7777))" "${path}" ;;
        0120*) printf 'link %s -> %s\n' "${path}" "${target}" ;;
    esac
done | LC_ALL=C sort -k2 > dist/files-actual.txt
if ! diff -u packaging/files-expected.txt dist/files-actual.txt; then
    echo "the RPM's files differ from packaging/files-expected.txt (diff above)" >&2
    exit 1
fi

echo "== dnf install"
dnf -y install "./${rpm}"

echo "== commands and files the package relies on"
for cmd in python3 systemctl journalctl oomctl notify-send plasmawindowed novrin-memory-guard; do
    command -v "${cmd}" >/dev/null || { echo "missing after install: ${cmd}" >&2; exit 1; }
done
[[ -x /usr/libexec/novrin-memory-guard-daemon ]] \
    || { echo "missing after install: /usr/libexec/novrin-memory-guard-daemon" >&2; exit 1; }
[[ -f /usr/lib64/qt6/qml/org/kde/plasma/plasma5support/qmldir || -f /usr/lib/qt6/qml/org/kde/plasma/plasma5support/qmldir ]] \
    || { echo "missing after install: QML module org.kde.plasma.plasma5support" >&2; exit 1; }

echo "== the installed command answers with JSON (no user session here: empty groups are fine)"
state="$(mktemp -d)"
XDG_STATE_HOME="${state}" novrin-memory-guard status | python3 -m json.tool >/dev/null \
    || { echo "novrin-memory-guard status did not print JSON" >&2; exit 1; }
XDG_STATE_HOME="${state}" novrin-memory-guard log --days 1 | python3 -m json.tool >/dev/null \
    || { echo "novrin-memory-guard log did not print JSON" >&2; exit 1; }
rm -rf "${state}"

echo "== the watchdog is enabled for every user by %post through the user preset"
state="$(systemctl --global is-enabled novrin-memory-guard.service 2>&1)" || true
[[ "${state}" == enabled ]] \
    || { echo "novrin-memory-guard.service is ${state} after dnf install, not enabled: check %post and the user preset" >&2; exit 1; }
echo "novrin-memory-guard.service: ${state}"
