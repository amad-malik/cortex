#!/usr/bin/env python3
"""Check the CI table and allow only explicitly authorised skipped gates."""
import json
import re
import sys
from pathlib import Path

D363 = "mac-rc-d363"
D363_REASON = "rc profile: not in the Mac rc (D363)"
D363_CUT = {"install-mutants", "install-prereq-mutants"}
D373_REASON = "rc: mutation coverage deferred to the final release (D373)"
D373_DEFER = {"install-mac-mutants", "install-fetch-mutants", "cortex-upgrade-mutants"}

# The normal, complete Mac RC schedule in ci.sh. Each gate must have a result.
RC_REQUIRED_PASS = set("""
    shell-syntax s5-selftest s5-deploy s5-never-scripts gate-logic
    install-test install-prereq-test shim-test witness-test gate-runner-test
    witness-mutants test-gate-test test-gate-mutants install-fetch-test
    mac-release-test release-oci-test release-ci-test release-ci-policy-test
    mac-presign-check-test mac-postsign-check-test mac-publish-core-test
    mac-release-pin-test release-w1284-mutants mac-publish-syntax mac-receipt-test
    mac-notes-url-test install-mac-release-check-mutants mac-port-scan
    mac-port-test docker-compose-test ci-mutants shell-mutants-test
    verify-units-test verify-units-mutants fmt clippy test deny-advisories
    audit audit-gate-test fitness secret-scan secret-scan-pin-test
""".split())
RC_REPORT_ONLY = {"deny-licences", "xtask-licences"}
RC_ALLOWLISTED_SKIPS = {"prerequisite-IP64", "install-mac-test", "witness-live", "roles-proof"}
RC_STATUSES = {
    **dict.fromkeys(RC_REQUIRED_PASS, ("PASS",)),
    **dict.fromkeys(RC_REPORT_ONLY, ("PASS", "REPORT")),
    **dict.fromkeys(RC_ALLOWLISTED_SKIPS | D363_CUT | D373_DEFER, ("NOT_RUN",)),
}


def check(log_path, allow_path, profile=None):
    if profile not in (None, D363):
        raise ValueError("unknown CI profile")
    allow = json.loads(Path(allow_path).read_text(encoding="utf-8"))
    if not isinstance(allow, list):
        raise ValueError("allow-list must be a list")
    permitted = {}
    for entry in allow:
        if not isinstance(entry, dict) or set(entry) != {"gate", "reason", "accepted_by", "close_release"}:
            raise ValueError("invalid allow-list entry")
        if any(not isinstance(v, str) or not v.strip() or "\n" in v for v in entry.values()):
            raise ValueError("incomplete allow-list entry")
        if entry["gate"] in permitted:
            raise ValueError("duplicate allow-list gate")
        permitted[entry["gate"]] = entry["reason"]
    lines = Path(log_path).read_text(encoding="utf-8").splitlines()
    if not lines:
        raise ValueError("empty CI log")
    final = lines[-1]
    if final == "ci: PASS":
        expected = 0
    else:
        match = re.fullmatch(r"ci: PASS-WITH-NOT-RUN \(([0-9]+) gates did not run; see NOT_RUN above\)", final)
        if not match:
            raise ValueError("CI did not finish with a passing verdict")
        expected = int(match.group(1))
        if expected == 0:
            raise ValueError("invalid CI skip count")
    seen = set()
    profile_skips = set()
    profile_deferrals = set()
    skips = 0
    for line in lines[:-1]:
        match = re.fullmatch(r"([A-Za-z0-9_-]+)\s+(PASS|FAIL|REPORT|NOT_RUN)(?=\s|$)\s*(.*)", line)
        if not match:
            raise ValueError("invalid CI table line")
        gate, status, reason = match.groups()
        if gate in seen or status == "FAIL":
            raise ValueError("duplicate or failing CI gate: " + gate)
        seen.add(gate)
        if profile == D363 and status not in RC_STATUSES.get(gate, ()):
            raise ValueError(f"unexpected Mac RC CI result: {gate} {status}")
        if status == "NOT_RUN":
            skips += 1
            if reason == D363_REASON:
                if profile != D363 or gate not in D363_CUT:
                    raise ValueError("unapproved D363 CI skip: " + gate)
                profile_skips.add(gate)
                continue
            if reason == D373_REASON:
                if profile != D363 or gate not in D373_DEFER:
                    raise ValueError("unapproved D373 CI deferral: " + gate)
                profile_deferrals.add(gate)
                continue
            if permitted.get(gate) != reason:
                raise ValueError("unapproved CI skip: " + gate)
    if not seen or skips != expected:
        raise ValueError("CI table and verdict do not agree")
    if profile == D363:
        missing = RC_STATUSES.keys() - seen
        if missing:
            raise ValueError("Mac RC CI table lacks gates: " + ", ".join(sorted(missing)))
        if profile_skips != D363_CUT or profile_deferrals != D373_DEFER:
            raise ValueError("Mac RC CI table lacks the required cut and deferral reasons")


if __name__ == "__main__":
    try:
        if len(sys.argv) == 3:
            check(sys.argv[1], sys.argv[2])
        elif len(sys.argv) == 5 and sys.argv[3] == "--profile":
            check(sys.argv[1], sys.argv[2], profile=sys.argv[4])
        else:
            raise ValueError("usage: release-ci-check.py CI_LOG ALLOW_LIST [--profile mac-rc-d363]")
    except (OSError, UnicodeError, ValueError) as exc:
        print("release CI check: " + str(exc), file=sys.stderr)
        raise SystemExit(1)
