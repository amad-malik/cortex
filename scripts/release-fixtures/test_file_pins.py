#!/usr/bin/env python3
"""Check release fixture and publisher pins against the files they name."""

import ast
import hashlib
import json
import re
import sys
from pathlib import Path


def matches(text, pattern, count=1):
    found = re.findall(pattern, text, re.M)
    if len(found) != count:
        raise ValueError(f"expected {count} pin(s), found {len(found)} for {pattern}")
    return found[0] if count == 1 else found


def file_pins(root):
    publisher = (root / "scripts/mac-publish-core.sh").read_text(encoding="utf-8")
    helper = matches(publisher, r'^helper="\$here/([^"/]+)"$')
    yield "publisher checker", f"scripts/{helper}", matches(publisher, r'^\[ "\$\{actual%% \*\}" = ([0-9a-f]{64}) \] .*receipt checker hash differs')

    fixtures = root / "scripts/release-fixtures"
    source = (fixtures / "test_release.py").read_text(encoding="utf-8")
    names = {"PLATFORM_PATH", "PD_CONFIG_SHA256", "REAL_MIGRATIONS", "REAL_REPORT_SHA256", "PE_AUDIT", "PE_RECORDS"}
    assignments = {target.id: ast.literal_eval(node.value)
                   for node in ast.walk(ast.parse(source)) if isinstance(node, ast.Assign)
                   for target in node.targets if isinstance(target, ast.Name) and target.id in names}
    if assignments.keys() != names:
        raise ValueError("release fixture pin declarations changed")

    config = "scripts/release-squawk.toml"
    yield "test_release.PD_CONFIG_SHA256", config, assignments["PD_CONFIG_SHA256"]
    reports = "scripts/release-fixtures/squawk-real-reports"
    for name, pin in assignments["REAL_REPORT_SHA256"].items():
        yield f"test_release.REAL_REPORT_SHA256[{name}]", f"{reports}/{name}.json", pin
    platform = assignments["PLATFORM_PATH"]
    yield "test_release baseline check", platform, matches(source, r'assertEqual\(helper\.BASELINE_SHA256, "([0-9a-f]{64})"\)')
    yield "test_release unapproved platform fixture", platform, matches(
        source, re.escape(f'"path": "{platform}",') + r'\s+"sha256": "([0-9a-f]{64})"')

    verdicts = json.loads((fixtures / "vera-gate4-verdicts.json").read_text(encoding="utf-8"))
    yield "vera-gate4 config", config, verdicts["config_sha256"]
    for index, row in enumerate(verdicts["verdicts"], 1):
        # The audit rows in this document pin the historical migration.
        if row["migration"] != "0001_audit":
            yield f"vera-gate4 verdict {index}", assignments["REAL_MIGRATIONS"][row["migration"]], row["sha256"]

    consolidated = json.loads((fixtures / "vera-consolidated-rulings.json").read_text(encoding="utf-8"))
    for name in ("audit", "records"):
        path = assignments["REAL_MIGRATIONS"][f"0001_{name}"]
        yield f"vera-consolidated {name}", path, consolidated[name]["migration_sha256"]
        yield f"test_release.PE_{name.upper()}", path, assignments[f"PE_{name.upper()}"]["migration"]
    readme = (root / reports / "README.txt").read_text(encoding="utf-8")
    yield "Squawk reports README current audit", assignments["REAL_MIGRATIONS"]["0001_audit"], matches(
        readme, r'NEW audit migration .*?sha256 ([0-9a-f]{64})')


def check(root):
    failed = False
    for name, file, expected in file_pins(root):
        actual = hashlib.sha256((root / file).read_bytes()).hexdigest()
        if actual != expected:
            failed = True
            print(f"FAIL {name} {file}: pinned {expected}, actual {actual}", file=sys.stderr)
    if not failed:
        print("ok release file pins match the tree")
    return int(failed)


if __name__ == "__main__":
    if len(sys.argv) > 2:
        raise SystemExit("usage: test_file_pins.py [tree]")
    raise SystemExit(check(Path(sys.argv[1]).resolve() if len(sys.argv) == 2 else Path(__file__).resolve().parents[2]))
