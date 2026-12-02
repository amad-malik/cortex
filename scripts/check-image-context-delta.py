#!/usr/bin/env python3
"""Derive the build-context delta with an independent dockerignore matcher."""
import argparse
from fnmatch import fnmatchcase
import hashlib
import json
import os
from pathlib import Path

EXCLUDED = "crates/cortex-upgrade/mutants/release.json"
BASE_RULES = (
    ".git", ".cargo", "target", "**/target", "deploy",
    "!deploy/server-features", "scripts", "*.token", "*.env", ".env*",
)


def rule_matches(path: str, pattern: str) -> bool:
    """Match the reviewed dockerignore subset without using the proof's expected delta."""
    parts = path.split("/")
    if "/" not in pattern:
        return any(fnmatchcase(part, pattern) for part in parts)
    if pattern.startswith("**/"):
        suffix = pattern[3:]
        return any(fnmatchcase(part, suffix) for part in parts)
    return fnmatchcase(path, pattern) or path.startswith(pattern.rstrip("/") + "/")


def is_ignored(path: str, rules) -> bool:
    ignored = False
    for rule in rules:
        negate = rule.startswith("!")
        pattern = rule[1:] if negate else rule
        if rule_matches(path, pattern):
            ignored = not negate
    return ignored


def context_members(files, rules):
    return sorted(path for path in files if not is_ignored(path, rules))


def inventory(root: Path, rules):
    files = []
    for base, dirs, names in os.walk(root, followlinks=False):
        relative = Path(base).relative_to(root)
        kept_dirs = []
        for name in dirs:
            path = (relative / name).as_posix()
            if (Path(base) / name).is_symlink():
                files.append(path)
            elif not is_ignored(path, rules) or path == "deploy":
                kept_dirs.append(name)
        dirs[:] = kept_dirs
        files.extend((relative / name).as_posix() for name in names)
    return sorted(set(files))


def check(root: Path, out: Path):
    out.mkdir(parents=True, exist_ok=True)
    results = {}
    inventories = []
    for name in ("Containerfile", "Containerfile.arm64"):
        path = root / "deploy" / (name + ".dockerignore")
        raw_rules = path.read_bytes()
        rules = tuple(line for line in raw_rules.decode("utf-8").splitlines()
                      if line and not line.startswith("#"))
        expected = BASE_RULES[:7] + (EXCLUDED,) + BASE_RULES[7:]
        if rules != expected:
            raise ValueError(name + " ignore rules differ from the reviewed one-line delta")
        before_rules = tuple(rule for rule in rules if rule != EXCLUDED)
        files = inventory(root, before_rules)
        inventories.append(len(files))
        if EXCLUDED not in files:
            raise ValueError("release mutant is missing from source inventory")
        before = context_members(files, before_rules)
        after = context_members(files, rules)
        if sorted(set(before) - set(after)) != [EXCLUDED] or set(after) - set(before):
            raise ValueError(name + " build context delta is not exactly the release mutant")
        for label, members in (("before", before), ("after", after)):
            data = "".join(member + "\n" for member in members).encode()
            (out / (name + "." + label + ".txt")).write_bytes(data)
            results[name + "." + label] = {
                "files": len(members), "sha256": hashlib.sha256(data).hexdigest()
            }
        results[name + ".rules"] = {"sha256": hashlib.sha256(raw_rules).hexdigest()}
    result = {"schema": "cortex.l9.image-context-delta.v2", "proof": "independent_matcher",
              "excluded_only": EXCLUDED, "examined_entries": inventories,
              "context_lists": results}
    (out / "context-delta.json").write_text(json.dumps(result, indent=2, sort_keys=True) + "\n")
    return result


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    try:
        result = check(args.root.resolve(), args.output.resolve())
    except (OSError, UnicodeError, ValueError) as error:
        parser.exit(1, "image context: REFUSED " + str(error) + "\n")
    print("image context: PASS independent matcher; both recipes remove only " + result["excluded_only"])


if __name__ == "__main__":
    main()
