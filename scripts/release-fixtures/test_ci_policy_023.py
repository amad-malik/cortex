#!/usr/bin/env python3
"""Exact 0.2.3 CI skip policy, including the deferred IT-M29 cell."""
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
ALLOW = ROOT / "scripts/release-ci-allowlist.json"
CHECK = ROOT / "scripts/release-ci-check.py"
REASONS = {
    "prerequisite-IP64": "joined prerequisite suite is not implemented (IP-64)",
    "witness-live": "needs a running stack (Wave 2, G-S5-2): install.sh on a throwaway stack, then witness_container on the server and the database. No live result recorded.",
    "roles-proof": "needs a database: run by hand, CV2_DB=1 sh scripts/roles-proof.sh. last live run matches the current scripts (roles-proof: 98 passed, 0 failed)",
    "install-mac-test": "1 mandatory cell(s) not run (IT-M29): the suite proved less than all of it; the release run must run them (IT-M29 with INSTALL_MAC_REQUIRE_SET=1 and the signed set)",
}
APPROVALS = {
    "prerequisite-IP64": ("reviewer-e 0c5a1537: 0.2.3 CI-only; joined installer must pass S-4 on both Rocky minors", "0.2.3 pre-sign S-4 on both Rocky minors; retire exception when joined IP-64 passes in CI"),
    "witness-live": ("reviewer-e 0c5a1537: 0.2.3 CI-only; independent live stack witness required", "0.2.3 before signing: same-candidate throwaway install and server/database witness"),
    "roles-proof": ("reviewer-e 0c5a1537: 0.2.3 current-byte live roles proof required", "0.2.3 release Gate 3: positive current-byte live transcript via CI_PROOF_DIR"),
    "install-mac-test": ("reviewer-e 0c5a1537: 0.2.3 macOS pre-sign IT-M29 only", "0.2.3 macOS post-sign: IT-M29 must pass on exact signed set, key and version before publication"),
}


class Policy023(unittest.TestCase):
    def test_exact_policy_and_refusals(self):
        entries = json.loads(ALLOW.read_text())
        self.assertEqual({e["gate"]: e["reason"] for e in entries}, REASONS)
        self.assertEqual({e["gate"]: (e["accepted_by"], e["close_release"]) for e in entries}, APPROVALS)
        with tempfile.TemporaryDirectory() as td:
            log = Path(td) / "ci.log"
            def check(rows):
                log.write_text("".join(f"{gate} NOT_RUN {reason}\n" for gate, reason in rows) + f"ci: PASS-WITH-NOT-RUN ({len(rows)} gates did not run; see NOT_RUN above)\n")
                return subprocess.run([sys.executable, "-I", str(CHECK), str(log), str(ALLOW)], capture_output=True).returncode
            self.assertEqual(check(list(REASONS.items())), 0)
            for rows in ([ ("unknown", "reason") ],
                         [("roles-proof", "needs a database: run by hand, CV2_DB=1 sh scripts/roles-proof.sh. no live result recorded")],
                         [("roles-proof", "needs a database: run by hand, CV2_DB=1 sh scripts/roles-proof.sh. STALE: db-roles.sh changed since the last live run (roles-proof: 98 passed, 0 failed)")],
                         [("roles-proof", "needs a database: run by hand, CV2_DB=1 sh scripts/roles-proof.sh. last live run ran nothing (roles-proof: 0 passed, 0 failed)")],
                         [("roles-proof", "needs a database: run by hand, CV2_DB=1 sh scripts/roles-proof.sh. last live run FAILED (roles-proof: 98 passed, 1 failed)")],
                         [("roles-proof", REASONS["roles-proof"].replace("98 passed", "97 passed"))],
                         [("witness-live", REASONS["witness-live"] + " changed")],
                         [("install-mac-test", REASONS["install-mac-test"].replace("(IT-M29)", "(IT-M29 IT-M28)", 1))],
                         [("secret-scan", "no approved scanner installed")]):
                with self.subTest(rows=rows):
                    self.assertNotEqual(check(rows), 0)


if __name__ == "__main__":
    unittest.main()
