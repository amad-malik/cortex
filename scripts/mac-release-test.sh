#!/bin/sh
# Mac release recipe tests. TMPDIR must be a private directory under /home, never /tmp.
set -eu
record="$(dirname "$0")/release-migration-approval.json"
if [ ! -f "$record" ] || [ -L "$record" ]; then
    echo 'mac-release-test: NOT_RUN: scripts/release-migration-approval.json absent from public source' >&2
    exit 77
fi
: "${TMPDIR:?set TMPDIR to scratch under /home}"
exec python3 -I -B "$(dirname "$0")/mac-release-fixtures/test_mac_release.py" "$@"
