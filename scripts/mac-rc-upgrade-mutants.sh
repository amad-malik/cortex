#!/bin/sh
# upgrade mutation gate. Use one private source copy because run.py edits
# its input tree in place. ci-fanout checks all IDs, result lines and statuses.
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$root"
if [ -z "${TMPDIR:-}" ]; then
    mkdir -p "$root/target"
    TMPDIR=$root/target
fi
export TMPDIR
if [ "${1:-}" = --release-shard ]; then
    shift
    [ "$#" -ge 2 ] || exit 2
    source_tree=$1
    shift
    ids=$(IFS=,; printf '%s' "$*")
    out=$(mktemp "$TMPDIR/mac-release-shard.XXXXXXXX")
    trap 'rm -f -- "$out"' EXIT
    rc=0
    python3 -I -B "$source_tree/scripts/release-fixtures/run_mutants.py" --ids "$ids" >"$out" 2>&1 || rc=$?
    # The release driver's verdict has one space before the description.
    sed -E '/^RM-[0-9]+ /s/ \[/  [/' "$out"
    exit "$rc"
fi
[ "$#" -eq 1 ] || { echo 'mac-rc-upgrade-mutants: expected a fan-out log directory' >&2; exit 2; }
mkdir -p "$1"
log_dir=$(mktemp -d "$1/mac-rc-upgrade.XXXXXXXX")
echo "mac-rc-upgrade-mutants: receipts at $log_dir"
work=$(mktemp -d "$TMPDIR/mac-rc-mutants.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
trap 'exit 143' HUP INT TERM
mkdir "$work/tree"
git archive --format=tar --output="$work/source.tar" HEAD
tar -xf "$work/source.tar" -C "$work/tree"
rm -f -- "$work/source.tar"
report="$log_dir/reanchors.json"
python3 -I -B scripts/mac-rc-upgrade-reanchors.py prepare "$work/tree" "$report"

spec_dir=crates/cortex-upgrade/mutants
failed=0
for group in client compose engine group_a layout members ports real release transport verify; do
    spec="$spec_dir/$group.json"
    if [ "$group" = release ]; then
        set -- "$root/scripts/cv2-admit-shim" sh "$0" --release-shard "$work/tree"
    else
        set -- env CARGO_TARGET_DIR="$work/target" python3 -I -B "$work/tree/$spec_dir/run.py" "$work/tree/$spec"
    fi
    # Each whole Rust group runs in one shard. The Rust driver admits its own
    # test commands. Keep them serial to avoid editing shared source in parallel.
    CI_FANOUT_SHARDS=1 sh scripts/ci-fanout.sh --rust-ids --shards 1 --spec "$spec" \
        --log-dir "$log_dir" --name "mac-rc-upgrade-$group" -- "$@" || failed=1
done
python3 -I -B scripts/mac-rc-upgrade-reanchors.py outcomes "$report" || failed=1
exit "$failed"
