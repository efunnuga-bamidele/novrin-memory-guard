#!/usr/bin/env bash
# Novrin Memory Guard: the command, the watchdog and the shared package, tested against a fake PC
# (fake /proc, cgroup tree and stand-in tools under a temp dir). Ends with "N passed, M failed".
# Usage: bash tests/test-memory-guard.sh
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
export PYTHONDONTWRITEBYTECODE=1
python3 "${HERE}/py/run_tests.py" 2>&1
