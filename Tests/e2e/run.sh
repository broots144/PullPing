#!/bin/sh
# Builds the app's binary and runs the live scenarios against it and the plugin in this checkout (see pp_e2e.py).
# usage: Tests/e2e/run.sh [scenario|all] [pp_e2e.py options]; each scenario's output also goes to stdout.
cd "$(dirname "$0")/../.." || exit 1
swift build >/dev/null || exit 1
PULLPING_BIN="$(swift build --show-bin-path)/PullPing"
export PULLPING_BIN
scenario="${1:-all}"
[ $# -gt 0 ] && shift
exec /usr/bin/python3 Tests/e2e/pp_e2e.py --scenario "$scenario" "$@"
