#!/bin/bash
# Devkit/loom-check.sh <folder> [--trust untrusted|user|app] [--profile <dir>] [--library <manifest.json>] [--json]
# Checks every .loom document in <folder> (compile, lint, mock scenarios) and runs its .test.loom fixtures with this
# checkout's loomc, at the trust a host gives plugins and widgets (user unless --trust says otherwise).
# LOOMC=<path> uses a prebuilt loomc instead of building one.
set -euo pipefail
unset CDPATH
ENGINE="$(cd "$(dirname "$0")/.." && pwd)"
[ $# -ge 1 ] || { sed -n '2,5p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
FOLDER="$1"; shift
[ -d "$FOLDER" ] || { echo "loom-check: $FOLDER is not a folder" >&2; exit 2; }
ARGS=()
TRUST=user
while [ $# -gt 0 ]; do
    case "$1" in
        --trust) TRUST="${2:?--trust takes untrusted, user or app}"; shift 2 ;;
        --profile|--library) ARGS+=("$1" "$(cd "$(dirname "${2:?$1 takes a path}")" && pwd)/$(basename "$2")"); shift 2 ;;
        --json) ARGS+=("--json"); shift ;;
        *) echo "loom-check: unknown option $1" >&2; exit 2 ;;
    esac
done
ARGS+=("--trust" "$TRUST")
if [ -z "${LOOMC:-}" ]; then
    swift build -c release --product loomc --package-path "$ENGINE" -q >&2
    LOOMC="$(swift build -c release --package-path "$ENGINE" --show-bin-path)/loomc"
fi
FOLDER="$(cd "$FOLDER" && pwd)"
status=0
"$LOOMC" check "$FOLDER" "${ARGS[@]}" || status=1
if [ -n "$(find "$FOLDER" -name '*.test.loom' -print -quit)" ]; then
    "$LOOMC" test "$FOLDER" "${ARGS[@]}" || status=1
fi
exit $status
