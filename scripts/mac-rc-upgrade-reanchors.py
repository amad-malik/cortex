#!/usr/bin/env python3
"""Apply the approved selectors only to a disposable archive checkout."""

import json
import re
import sys
from collections import defaultdict
from pathlib import Path


CATALOGUES = Path("crates/cortex-upgrade/mutants")
OVERLAYS = Path(__file__).with_suffix(".json")


def prepare(scratch, report):
    pinned = json.loads(OVERLAYS.read_text(encoding="utf-8"))
    by_group = defaultdict(list)
    for edit in pinned:
        by_group[edit["group"]].append(edit)
    if len(pinned) != 10 or len({(edit["group"], edit["id"]) for edit in pinned}) != 10:
        raise ValueError("expected the ten distinct D363 reanchors")

    evidence = []
    for group, changes in by_group.items():
        path = scratch / CATALOGUES / f"{group}.json"
        rows = json.loads(path.read_text(encoding="utf-8"))
        index = {row["id"]: row for row in rows}
        if len(index) != len(rows):
            raise ValueError(f"{group} has a duplicate selector")
        for edit in changes:
            ident = edit["id"]
            row = index[ident]
            target = scratch / (Path(row["file"]) if group == "release" else CATALOGUES.parent / row["file"])
            source = target.read_text(encoding="utf-8")
            if (row.get("edits") or row["old"] != edit["committed_old"]
                    or row["new"] != edit["committed_replacement"]
                    or source.count(row["old"]) == 1
                    or source.count(edit["old"]) != 1 or edit["old"] == edit["new"]):
                raise ValueError(f"D363 cannot reanchor {group}/{ident} on these bytes")
            row["old"], row["new"] = edit["old"], edit["new"]
            cells = row["fails"] if isinstance(row["fails"], list) else [row["fails"]]
            evidence.append(dict(edit, source=row["file"], named_cells=cells, verdict=None))
        path.write_text(json.dumps(rows, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    report.write_text(json.dumps(evidence, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def outcomes(report):
    evidence = json.loads(report.read_text(encoding="utf-8"))
    for row in evidence:
        log = report.parent / f"mac-rc-upgrade-{row['group']}-shard-1.log"
        if log.exists():
            text = log.read_text(encoding="utf-8", errors="replace")
            matches = re.findall(r"^" + re.escape(row["id"]) + r"\s+([^\n]+)  \[[^\n]*\]$", text, re.M)
            if len(matches) == 1:
                row["verdict"] = matches[0]
                if re.search(r"\bOK(?: \(.*\))?$", matches[0]):
                    row["killed_by"] = row["named_cells"]
    report.write_text(json.dumps(evidence, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    if len(sys.argv) == 4 and sys.argv[1] == "prepare":
        scratch = Path(sys.argv[2]).resolve()
        root = Path(__file__).resolve().parent.parent
        if scratch == root or (scratch / ".git").exists():
            raise SystemExit("D363 reanchors require a disposable archive checkout")
        prepare(scratch, Path(sys.argv[3]))
    elif len(sys.argv) == 3 and sys.argv[1] == "outcomes":
        outcomes(Path(sys.argv[2]))
    else:
        raise SystemExit("usage: mac-rc-upgrade-reanchors.py prepare SCRATCH REPORT | outcomes REPORT")
