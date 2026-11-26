#!/bin/sh
# Run the Cortex checks from any directory.
#
#   scripts/ci.sh [--text-only] [--strict]  Print a result for every gate.
#   scripts/ci.sh --selftest-gates         Check the gate result logic.
#   scripts/ci.sh --proof-status           Inspect the latest database proof.
#
# --text-only skips compilation. --strict requires every configured gate to
# run. Exit 77 is a skip only with a final line of the form NOT_RUN: <reason>.
# The workspace suite uses a disposable, rootless Podman database.
# Licensing reports retain their exit status in the gate table and logs.
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$root"
log_dir=${CI_LOG_DIR:-"$root/target/ci"}
deploy_dir=${CI_DEPLOY_DIR:-"$root/deploy"}

mode=run text_only=0 strict=0
for a in "$@"; do
  case $a in
    --text-only) text_only=1 ;;
    --strict) strict=1 ;;
    --selftest-gates) mode=selftest ;;
    --proof-status) mode=proof-status ;;
    -h|--help) sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "ci: unknown argument $a" >&2; exit 2 ;;
  esac
done
mkdir -p "$log_dir"

results="" failed=0 notrun=0
record() { results="$results$1|$2|$3
"; }
# gate <name> <blocking|report> <command...>
gate() {
  name=$1 kind=$2; shift 2
  out="$log_dir/$name.log"
  if "$@" >"$out" 2>&1; then
    record "$name" PASS ""
  else
    rc=$?
    # Gate result: exit 77 means NOT_RUN, but ONLY with a last output line of the exact form 'NOT_RUN: <reason>'; a 77 without it, or the text with another exit
    # code, is a failure, so a stray 77 or a stray line can never turn a failure into a skip
    reason=$(tail -n 1 "$out" | sed -n 's/^NOT_RUN: \(.*[^[:space:]].*\)$/\1/p')
    if [ "$rc" -eq 77 ] && [ -n "$reason" ]; then
      skip "$name" "$reason"
    elif [ "$kind" = report ]; then
      record "$name" REPORT "command failed; kept in $out"
    else
      record "$name" FAIL "see $out"; failed=1
    fi
  fi
}
skip() { record "$1" NOT_RUN "$2"; notrun=$((notrun + 1)); }
table() {
  printf '%s' "$results" | while IFS='|' read -r n s note; do
    [ -n "$n" ] && printf '%-16s %-8s %s\n' "$n" "$s" "$note"
  done
}

# verdict <failed> <notrun> <strict>: the last line. A gate that did not run is never reported as a plain pass.
verdict() {
  if [ "$1" -ne 0 ]; then echo "ci: FAIL"; return 1; fi
  if [ "$2" -ne 0 ] && [ "$3" -eq 1 ]; then echo "ci: FAIL (--strict and a gate is NOT_RUN)"; return 1; fi
  if [ "$2" -ne 0 ]; then echo "ci: PASS-WITH-NOT-RUN ($2 gates did not run; see NOT_RUN above)"; return 0; fi
  echo "ci: PASS"
}

# pick_proof <dir>: the transcript whose status decides = the NEWEST roles-proof-run*.txt by modification time, except those
# named *-RED.txt (intentional runs against a broken script). A newer failing run therefore decides, not the older green one
# (nix N32). Prints nothing when there is none.
pick_proof() { ls -t "$1"/roles-proof-run*.txt 2>/dev/null | grep -v -- '-RED\.txt$' | head -1 || true; }

# proof_status <transcript> <db-roles.sh sha256> <roles script sha256> <initdb-args sha256>: is the last LIVE roles proof for the CURRENT bytes? (nix N27)
proof_status() {
  [ -f "$1" ] || { echo "no live result recorded"; return 0; }
  res=$(grep -E '^roles-proof: [0-9]+ passed, [0-9]+ failed' "$1" | tail -1)
  [ -n "$res" ] || { echo "the last transcript has no result line"; return 0; }
  case $res in *", 0 failed"*) ;; *) echo "last live run FAILED ($res)"; return 0 ;; esac
  exits=$(grep -ciE '^[[:space:]]*#[[:space:]]*exit[[:space:]]*:' "$1" || true)   # any spelling of an exit line (reviewer-b N-1)
  [ "$exits" -le 1 ] || { echo "last live run FAILED ($res; more than one exit line)"; return 0; }       # the real flow writes one (reviewer-b N-1, N34)
  grep -qxF '# exit: 0' "$1" || { echo "last live run FAILED ($res; exit line is not 0)"; return 0; }   # the run's own status (N32)
  passed=${res#roles-proof: }; passed=${passed%% passed*}
  [ "$passed" -gt 0 ] 2>/dev/null || { echo "last live run ran nothing ($res)"; return 0; }            # N30
  for pair in "db-roles.sh $2" "00-cortex-roles.sh $3" "initdb-args $4"; do
    grep -qxF "proof-under-test $pair" "$1" || { echo "STALE: ${pair%% *} changed since the last live run ($res)"; return 0; }
  done
  echo "last live run matches the current scripts ($res)"
}

current_proof_status() {
  proof_dir=${CI_PROOF_DIR:-}
  proof_file=""
  if [ -n "$proof_dir" ]; then
    case $proof_dir in /*) proof_file=$(pick_proof "$proof_dir") ;; *) echo 'ci: CI_PROOF_DIR must be absolute' >&2; return 2 ;; esac
  fi
  proof_status "$proof_file" "$(sha256sum deploy/db-roles.sh | cut -d' ' -f1)" "$(sha256sum deploy/initdb/00-cortex-roles.sh | cut -d' ' -f1)" \
    "$(python3 -I -B -c "import sys, yaml; print(yaml.safe_load(open(sys.argv[1]))['services']['db']['environment']['POSTGRES_INITDB_ARGS'], end='')" deploy/compose.yml | sha256sum | cut -d' ' -f1)"
}

if [ "$mode" = proof-status ]; then
  pstat=$(current_proof_status) || exit $?
  case $pstat in
    'last live run matches the current scripts ('*')') echo "$pstat"; exit 0 ;;
    *) echo "$pstat"; echo "NOT_RUN: $pstat"; exit 77 ;;
  esac
fi

if [ "$mode" = selftest ]; then
  # The gate logic must: pass a passing command, fail a failing blocking one, and only REPORT a failing report-only one.
  gate st-pass blocking true
  gate st-block blocking false
  gate st-report report false
  # the maintainer W1-106 (A2): exit 77 is NOT_RUN only with a last line 'NOT_RUN: <reason>'; no line, a line that is not last, an empty reason, or the line with another exit code is a FAILURE
  gate st-notrun blocking sh -c 'echo working; echo "NOT_RUN: no podman here"; exit 77'
  gate st-77none blocking sh -c 'exit 77'
  gate st-77notlast blocking sh -c 'echo "NOT_RUN: a reason"; echo "and then something else"; exit 77'
  gate st-77empty blocking sh -c 'echo "NOT_RUN:    "; exit 77'
  gate st-1text blocking sh -c 'echo "NOT_RUN: pretending"; exit 1'
  gate st-77tab blocking sh -c 'printf "NOT_RUN: \t\n"; exit 77'
  gate st-77mixed blocking sh -c 'printf "NOT_RUN:  \t \t\n"; exit 77'
  want="st-pass|PASS|
st-block|FAIL|see $log_dir/st-block.log
st-report|REPORT|command failed; kept in $log_dir/st-report.log
st-notrun|NOT_RUN|no podman here
st-77none|FAIL|see $log_dir/st-77none.log
st-77notlast|FAIL|see $log_dir/st-77notlast.log
st-77empty|FAIL|see $log_dir/st-77empty.log
st-1text|FAIL|see $log_dir/st-1text.log
st-77tab|FAIL|see $log_dir/st-77tab.log
st-77mixed|FAIL|see $log_dir/st-77mixed.log
"
  # The verdict line must never read as a plain pass when a gate did not run (nix N2).
  v1=$(verdict 0 0 0) || true; v2=$(verdict 0 3 0) || true; v3=$(verdict 1 0 0) || true; v4=$(verdict 0 3 1) || true
  want_v="ci: PASS|ci: PASS-WITH-NOT-RUN (3 gates did not run; see NOT_RUN above)|ci: FAIL|ci: FAIL (--strict and a gate is NOT_RUN)"
  # The proof status must say whether the last live result is for the CURRENT scripts (nix N27).
  pt=$(mktemp -d)
  printf 'proof-under-test db-roles.sh AAA\nproof-under-test 00-cortex-roles.sh BBB\nproof-under-test initdb-args CCC\nroles-proof: 90 passed, 0 failed\n# exit: 0\n' > "$pt/ok.txt"
  printf 'proof-under-test db-roles.sh AAA\nproof-under-test 00-cortex-roles.sh BBB\nproof-under-test initdb-args CCC\nroles-proof: 88 passed, 2 failed\n# exit: 1\n' > "$pt/bad.txt"
  s1=$(proof_status "$pt/ok.txt" AAA BBB CCC) || true
  s2=$(proof_status "$pt/ok.txt" XXX BBB CCC) || true
  s3=$(proof_status "$pt/ok.txt" AAA BBB ZZZ) || true
  s4=$(proof_status "$pt/bad.txt" AAA BBB CCC) || true
  s5=$(proof_status "$pt/none.txt" AAA BBB CCC) || true
  # nix N30: a run that ran nothing; N31: the hash lines only inside comment lines; N32: a run whose own exit line is not 0
  hashes='proof-under-test db-roles.sh AAA\nproof-under-test 00-cortex-roles.sh BBB\nproof-under-test initdb-args CCC\n'
  printf "${hashes}roles-proof: 0 passed, 0 failed\n# exit: 0\n" > "$pt/zero.txt"
  printf '# note: proof-under-test db-roles.sh AAA\n# note: proof-under-test 00-cortex-roles.sh BBB\n  proof-under-test initdb-args CCC\nroles-proof: 90 passed, 0 failed\n# exit: 0\n' > "$pt/commented.txt"
  printf "${hashes}roles-proof: 90 passed, 0 failed\n# exit: 1\n" > "$pt/exit1.txt"
  printf "${hashes}roles-proof: 90 passed, 0 failed\n" > "$pt/noexit.txt"
  s6=$(proof_status "$pt/zero.txt" AAA BBB CCC) || true
  s7=$(proof_status "$pt/commented.txt" AAA BBB CCC) || true
  s8=$(proof_status "$pt/exit1.txt" AAA BBB CCC) || true
  s9=$(proof_status "$pt/noexit.txt" AAA BBB CCC) || true
  # the maintainer N-1 (N34): the real flow writes ONE exit line; two of them, in any order, are not a transcript to trust
  printf "${hashes}roles-proof: 90 passed, 0 failed\n# exit: 0\n# exit: 1\n" > "$pt/exit01.txt"
  printf "${hashes}roles-proof: 90 passed, 0 failed\n# exit: 1\n# exit: 0\n" > "$pt/exit10.txt"
  printf "${hashes}roles-proof: 90 passed, 0 failed\n# exit: 0\n# exit: 0\n" > "$pt/exit00.txt"
  printf "${hashes}roles-proof: 90 passed, 0 failed\n# exit: 0\n# exit:1\n" > "$pt/exit0b.txt"
  printf "${hashes}roles-proof: 90 passed, 0 failed\n# exit: 0\n# EXIT: 1\n" > "$pt/exit0c.txt"
  printf "${hashes}roles-proof: 90 passed, 0 failed\n# exit: 0\n#exit : 1\n" > "$pt/exit0d.txt"
  s14=$(proof_status "$pt/exit0b.txt" AAA BBB CCC) || true
  s15=$(proof_status "$pt/exit0c.txt" AAA BBB CCC) || true
  s16=$(proof_status "$pt/exit0d.txt" AAA BBB CCC) || true
  s11=$(proof_status "$pt/exit01.txt" AAA BBB CCC) || true
  s12=$(proof_status "$pt/exit10.txt" AAA BBB CCC) || true
  s13=$(proof_status "$pt/exit00.txt" AAA BBB CCC) || true
  # nix N32: the LAST run decides, a deliberate RED run is skipped, and nothing is nothing
  mkdir "$pt/runs" "$pt/empty"
  cp "$pt/ok.txt" "$pt/runs/roles-proof-run9.txt"; cp "$pt/bad.txt" "$pt/runs/roles-proof-run10.txt"; cp "$pt/bad.txt" "$pt/runs/roles-proof-run11-RED.txt"
  touch -d '2026-11-01 10:00:00' "$pt/runs/roles-proof-run9.txt"; touch -d '2026-11-01 11:00:00' "$pt/runs/roles-proof-run10.txt"; touch -d '2026-11-01 12:00:00' "$pt/runs/roles-proof-run11-RED.txt"
  p1=$(pick_proof "$pt/runs" | sed "s|$pt/||")
  s10=$(proof_status "$pt/$p1" AAA BBB CCC) || true
  touch -d '2026-11-01 13:00:00' "$pt/runs/roles-proof-run9.txt"
  p2=$(pick_proof "$pt/runs" | sed "s|$pt/||")
  p3=$(pick_proof "$pt/empty")
  rm -rf "$pt"
  want_s="last live run matches the current scripts (roles-proof: 90 passed, 0 failed)|STALE: db-roles.sh changed since the last live run (roles-proof: 90 passed, 0 failed)|STALE: initdb-args changed since the last live run (roles-proof: 90 passed, 0 failed)|last live run FAILED (roles-proof: 88 passed, 2 failed)|no live result recorded"
  want_s2="last live run ran nothing (roles-proof: 0 passed, 0 failed)|STALE: db-roles.sh changed since the last live run (roles-proof: 90 passed, 0 failed)|last live run FAILED (roles-proof: 90 passed, 0 failed; exit line is not 0)|last live run FAILED (roles-proof: 90 passed, 0 failed; exit line is not 0)|last live run FAILED (roles-proof: 88 passed, 2 failed)"
  want_p="runs/roles-proof-run10.txt|runs/roles-proof-run9.txt|"
  one="last live run FAILED (roles-proof: 90 passed, 0 failed; more than one exit line)"
  want_s3="$one|$one|$one|$one|$one|$one"
  if [ "$results" = "$want" ] && [ "$failed" -eq 1 ] && [ "$notrun" -eq 1 ] && [ "$v1|$v2|$v3|$v4" = "$want_v" ] && [ "$s1|$s2|$s3|$s4|$s5" = "$want_s" ] \
     && [ "$s6|$s7|$s8|$s9|$s10" = "$want_s2" ] && [ "$p1|$p2|$p3" = "$want_p" ] && [ "$s11|$s12|$s13|$s14|$s15|$s16" = "$want_s3" ]; then echo "ci: gate logic ok (10 gate cases, 4 verdict cases, 16 proof-status cases, 3 selection cases)"; exit 0; fi
  echo "ci: GATE LOGIC WRONG" >&2; table >&2; echo "verdicts: $v1|$v2|$v3|$v4" >&2; echo "proof status: $s1|$s2|$s3|$s4|$s5" >&2; echo "more: $s6|$s7|$s8|$s9|$s10" >&2; echo "picked: $p1|$p2|$p3" >&2; echo "exit lines: $s11|$s12|$s13|$s14|$s15|$s16" >&2; exit 1
fi

# ---- always: nothing heavy ---------------------------------------------------------------------------------------
gate shell-syntax blocking sh -c 'for f in scripts/ci.sh scripts/audit-gate.sh scripts/audit-gate-test.sh scripts/s5-check.sh scripts/install-test.sh scripts/install-fetch-test.sh deploy/install-fetch.sh scripts/roles-proof.sh scripts/install-witness.sh scripts/witness-test.sh scripts/shell-mutants-test.sh scripts/verify-units.sh scripts/verify-units-test.sh deploy/install.sh deploy/initdb/*.sh mac/install-mac.sh mac/install-prereq.sh mac/install-fetch.sh scripts/install-mac-test.sh; do sh -n "$f" || exit 1; done'
gate s5-selftest blocking sh scripts/s5-check.sh --self-test
gate s5-deploy blocking sh scripts/s5-check.sh "$deploy_dir"
gate s5-never-scripts blocking sh scripts/s5-check.sh --never-list scripts
gate gate-logic blocking sh scripts/ci.sh --selftest-gates
gate install-test blocking sh scripts/install-test.sh
gate install-prereq-test blocking sh scripts/install-prereq-test.sh
skip prerequisite-IP64 "joined prerequisite suite is not implemented (IP-64)"
gate install-prereq-mutants blocking env PREREQ_MUTANT_FAST=1 python3 -I -B scripts/install_prereq_mutants.py
gate witness-test blocking sh scripts/witness-test.sh
gate witness-mutants blocking python3 -I -B scripts/witness_mutants.py
gate install-mutants blocking sh scripts/ci-fanout.sh --shards 10 --spec scripts/install-mutants.json -- python3 -I -B scripts/install_mutants.py
gate install-fetch-test blocking sh scripts/install-fetch-test.sh
# The Mac installer fixtures simulate Mac tools on Linux. A separate run on macOS validates the native path.
gate install-mac-test blocking python3 -I -B scripts/mac-presign-check.py
gate mac-release-test blocking env TMPDIR="$(CDPATH= cd -- "$log_dir" && pwd)" sh scripts/mac-release-test.sh
gate release-oci-test blocking python3 -I -B scripts/release-fixtures/test_oci_descriptor.py
gate release-ci-test blocking python3 -I -B scripts/release-fixtures/test_ci_allowlist.py
gate release-ci-policy-test blocking python3 -I -B scripts/release-fixtures/test_ci_policy_023.py
gate mac-presign-check-test blocking python3 -I -B scripts/mac-release-fixtures/test_mac_presign.py
gate mac-postsign-check-test blocking python3 -I -B scripts/mac-release-fixtures/test_mac_postsign.py
gate mac-receipt-test blocking python3 -I -B scripts/mac-release-fixtures/test_build_receipt.py
gate mac-notes-url-test blocking env TMPDIR="$(CDPATH= cd -- "$log_dir" && pwd)" python3 -I -B scripts/mac-release-fixtures/test_mac_notes_url.py
gate install-mac-mutants blocking sh scripts/ci-fanout.sh --shards 6 --spec scripts/install-mac-mutants.json -- python3 -I -B scripts/install_mac_mutants.py
gate mac-port-scan blocking python3 -I scripts/mac-port-scan --strict mac/install-mac.sh mac/install-prereq.sh mac/install-fetch.sh scripts/install-mac-test.sh
if [ -f scripts/mac-port-test.sh ]; then gate mac-port-test blocking sh scripts/mac-port-test.sh; else skip mac-port-test "the mac-port lane (scripts/mac-port-test.sh) is not merged into this tree"; fi
if [ -f scripts/docker-compose-test.sh ]; then gate docker-compose-test blocking sh scripts/docker-compose-test.sh; else skip docker-compose-test "the mac-docker lane (scripts/docker-compose-test.sh) is not merged into this tree"; fi
gate install-fetch-mutants blocking env INSTALL_FETCH_NAMED=1 INSTALL_FETCH_TIMEOUT=2400 sh scripts/ci-fanout.sh --shards 6 --spec scripts/install-fetch-mutants.json -- python3 -I -B scripts/install_fetch_mutants.py
gate ci-mutants blocking python3 -I -B scripts/shell_mutants.py scripts/ci-mutants.json
gate shell-mutants-test blocking sh scripts/shell-mutants-test.sh
gate verify-units-test blocking sh scripts/verify-units-test.sh
gate verify-units-mutants blocking python3 -I -B scripts/shell_mutants.py scripts/verify-units-mutants.json

# ---- builds: skipped in text-only mode ---------------------------------------------------------------------------
if [ "$text_only" -eq 1 ]; then
  for g in fmt clippy test deny-advisories deny-licences audit audit-gate-test fitness xtask-licences; do skip "$g" "text-only: this gate starts a build"; done
else
  gate fmt blocking cargo fmt --all -- --check
  gate clippy blocking cargo clippy --workspace --all-targets -- -D warnings
  # Compile before starting the bounded database supervisor.
  gate test blocking sh -c 'cargo test --locked --workspace --no-run && exec bash crates/cortex-testkit/supervise.sh cargo test --locked --workspace --no-fail-fast'
  gate deny-advisories blocking cargo deny check advisories bans sources
  gate deny-licences report cargo deny check licenses
  # the decision (A), 10 Nov 2026:.cargo/audit.toml ignores ONE advisory only while its crate is in no build. The audit gate is the PROOF of that, then cargo audit (scripts/audit-gate.sh); the cell
  # that makes the proof fail on a planted case, and checks the file and this wiring, is its own gate: a test no gate runs protects nothing.
  gate audit blocking sh scripts/audit-gate.sh
  gate audit-gate-test blocking sh scripts/audit-gate-test.sh
  gate fitness blocking cargo run -p xtask -- fitness
  gate xtask-licences report cargo run -p xtask -- licences
fi

# ---- secret scan: never green by omission (the design section 6) -----------------------------------------------------
# the roles proof needs a real database: it is run by hand and named here so the table never looks complete without it (nix N22)
pstat=$(current_proof_status) || exit $?
skip witness-live "needs a running disposable stack: install.sh on a throwaway stack, then witness_container on the server and the database. No live result recorded."
skip roles-proof "needs a database: run by hand, CV2_DB=1 sh scripts/roles-proof.sh. $pstat"

gate secret-scan blocking sh scripts/ci-secret-scan.sh
gate secret-scan-pin-test blocking python3 -I -B scripts/release-fixtures/test_gitleaks_pin.py

table
verdict "$failed" "$notrun" "$strict"
