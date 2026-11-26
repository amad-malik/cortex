#!/bin/sh
# Release builder tests. TMPDIR must be a private directory under /home, never /tmp.
set -eu
tests=$(dirname "$0")/release-fixtures/test_release.py
if [ ! -f "$tests" ]; then
    echo 'release-test: PUBLIC_RECORD_EXCLUDED: private release verification fixture is unavailable' >&2
    exit 77
fi
: "${TMPDIR:?set TMPDIR to scratch under /home}"
exec python3 -I -B "$tests" "$@"
