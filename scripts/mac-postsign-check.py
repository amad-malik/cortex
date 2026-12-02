#!/usr/bin/env python3
"""Re-run the Mac signed-set gate and bind its receipt to the publication inputs.

The publisher must invoke this check immediately before publishing the Mac set.
The expected receipt hash must come from the reviewed release authorization.
"""
import hashlib
import json
import os
import re
import stat
import subprocess
import sys
from pathlib import Path


def read_file(path, limit=65536):
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW)
        with os.fdopen(fd, "rb") as src:
            if not stat.S_ISREG(os.fstat(src.fileno()).st_mode):
                raise ValueError("input is not a regular file")
            data = src.read(limit + 1)
    except OSError as exc:
        raise ValueError("cannot read a required input") from exc
    if not data or len(data) > limit:
        raise ValueError("required input is empty or too large")
    return data


def d363_receipt_pattern(set_dir, version, sums, signature, key, manifest, record):
    expected = {
        "RC_PROFILE": "mac-rc-d363",
        "MUTATION_POLICY": "D373",
        "RUN_COUNT": 59,
        "CUT_COUNT": 1129,
        "DEFERRED_COUNT": 2283,
        "DEFERRED_GATES": ["cortex-upgrade-mutants", "install-fetch-mutants", "install-mac-mutants"],
        "NOTES": "Heavy mutation coverage is deferred to the final release (D373).",
    }
    if record != expected or any(type(record[name]) is not int for name in ("RUN_COUNT", "CUT_COUNT", "DEFERRED_COUNT")):
        raise ValueError("invalid Mac release-candidate record")
    archive = f"cortex-{version}-macos.tar.gz"
    image = f"cortex-server-{version}-aarch64.oci.tar"
    names = (archive, image, "install.sh", "manifest.json", "install.meta")
    lines = sums.decode("ascii").splitlines()
    if len(lines) != len(names):
        raise ValueError("D363 checksum list has the wrong number of entries")
    listed = {}
    for name, line in zip(names, lines):
        match = re.fullmatch(r"([0-9a-f]{64})  " + re.escape(name), line)
        if not match:
            raise ValueError("D363 checksum list does not bind " + name)
        listed[name] = match[1]
    digest = lambda data: hashlib.sha256(data).hexdigest()
    if listed["manifest.json"] != digest(manifest):
        raise ValueError("D363 manifest does not match its signed checksum")
    suffix = (f"every cell of install-mac-required-cells.txt ran, IT-M29 against the signed set {set_dir} "
              f"(version {version}; EXERCISED: SHA256SUMS sha256 {digest(sums)}, "
              f"SHA256SUMS.sig sha256 {digest(signature)}, install.sh sha256 {listed['install.sh']}, "
              f"public key file sha256 {digest(key)}); the other files of the set EXERCISED: "
              + ", ".join(f"{name} sha256 {listed[name]}" for name in (archive, image, "manifest.json", "install.meta"))
              + "\n")
    return r"install-mac-release-check: PASS: [1-9][0-9]* cells passed, 0 failed, 0 not run; " + re.escape(suffix)


def check(set_dir, key, version, receipt, expected_hash):
    set_dir, key, receipt = Path(set_dir), Path(key), Path(receipt)
    if not set_dir.is_absolute() or set_dir.is_symlink() or not set_dir.is_dir() or not key.is_absolute():
        raise ValueError("set and key paths must be absolute and the set must be a real directory")
    if not re.fullmatch(r"[0-9A-Za-z][0-9A-Za-z.-]{0,63}", version) or not re.fullmatch(r"[0-9a-f]{64}", expected_hash):
        raise ValueError("invalid version or receipt hash")
    digest = lambda data: hashlib.sha256(data).hexdigest()
    receipt_bytes = read_file(receipt)
    if digest(receipt_bytes) != expected_hash:
        raise ValueError("receipt hash does not match the authorized hash")
    sums = read_file(set_dir / "SHA256SUMS")
    signature = read_file(set_dir / "SHA256SUMS.sig")
    key_bytes = read_file(key)
    text = receipt_bytes.decode("utf-8")
    pattern = (r"install-mac-release-check: PASS: [1-9][0-9]* cells passed, 0 failed, 0 not run; IT-M29 ran against the signed set "
               + re.escape(str(set_dir)) + r" \(SHA256SUMS sha256 " + digest(sums)
               + r", public key file sha256 " + digest(key_bytes) + r"\), version " + re.escape(version) + r"\n")
    manifest_path = set_dir / "manifest.json"
    profile_manifest = None
    if manifest_path.exists() or manifest_path.is_symlink():
        manifest = read_file(manifest_path)
        envelope = json.loads(manifest)
        if isinstance(envelope, dict) and "release_candidate" in envelope:
            profile_manifest = manifest
            pattern = d363_receipt_pattern(set_dir, version, sums, signature, key_bytes, manifest, envelope["release_candidate"])
    if not re.fullmatch(pattern, text):
        raise ValueError("receipt does not bind this signed set, key and version")
    checker = Path(__file__).resolve().parent / "install-mac-release-check.sh"
    env = {k: v for k, v in os.environ.items() if not k.startswith(("INSTALL_MAC_", "MAC_SET_"))}
    result = subprocess.run(["sh", str(checker), str(set_dir), str(key), version], env=env,
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, timeout=1800)
    if result.returncode != 0 or result.stdout != text:
        raise ValueError("fresh signed-set check did not reproduce the receipt")
    if (read_file(set_dir / "SHA256SUMS") != sums or read_file(set_dir / "SHA256SUMS.sig") != signature
            or read_file(key) != key_bytes or read_file(receipt) != receipt_bytes
            or (profile_manifest is not None and read_file(manifest_path) != profile_manifest)):
        raise ValueError("signed-set gate input changed while checking")


if __name__ == "__main__":
    try:
        if len(sys.argv) != 6:
            raise ValueError("usage: mac-postsign-check.py SET_DIR KEYFILE VERSION RECEIPT RECEIPT_SHA256")
        check(*sys.argv[1:])
        print("mac-postsign-check: PASS: fresh signed-set check and authorized receipt match")
    except (OSError, UnicodeError, ValueError, subprocess.TimeoutExpired) as exc:
        print("mac-postsign-check: FAIL: " + str(exc), file=sys.stderr)
        raise SystemExit(1)
