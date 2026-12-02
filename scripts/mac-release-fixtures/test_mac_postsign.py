#!/usr/bin/env python3
"""A Mac publication requires the current signed-set check and its receipt."""
import hashlib
import importlib.util
import json
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("postsign", Path(__file__).resolve().parents[1] / "mac-postsign-check.py")
postsign = importlib.util.module_from_spec(spec)
spec.loader.exec_module(postsign)


class Postsign(unittest.TestCase):
    def test_d363_receipt_binds_the_profile_manifest(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            release = root / "set"
            release.mkdir()
            meta = {"RC_PROFILE": "mac-rc-d363", "MUTATION_POLICY": "D373", "RUN_COUNT": 59, "CUT_COUNT": 1129,
                    "DEFERRED_COUNT": 2283, "DEFERRED_GATES": ["cortex-upgrade-mutants", "install-fetch-mutants", "install-mac-mutants"],
                    "NOTES": "Heavy mutation coverage is deferred to the final release (D373)."}
            archive = "cortex-0.2.2-macos.tar.gz"
            image = "cortex-server-0.2.2-aarch64.oci.tar"
            names = (archive, image, "install.sh", "manifest.json", "install.meta")
            for name in names + ("SHA256SUMS.sig",):
                (release / name).write_text(name + "\n")
            key = root / "key"
            key.write_text("public key\n")
            receipt = root / "receipt"
            h = lambda p: hashlib.sha256(p.read_bytes()).hexdigest()
            digest = lambda name: h(release / name)

            def prepare(record):
                (release / "manifest.json").write_text(json.dumps({"schema": 1, "releases": [], "release_candidate": record}))
                (release / "SHA256SUMS").write_text("".join(f"{digest(name)}  {name}\n" for name in names))
                text = (f"install-mac-release-check: PASS: 37 cells passed, 0 failed, 0 not run; "
                        f"every cell of install-mac-required-cells.txt ran, IT-M29 against the signed set {release} "
                        f"(version 0.2.2; EXERCISED: SHA256SUMS sha256 {digest('SHA256SUMS')}, "
                        f"SHA256SUMS.sig sha256 {digest('SHA256SUMS.sig')}, install.sh sha256 {digest('install.sh')}, "
                        f"public key file sha256 {h(key)}); the other files of the set EXERCISED: "
                        f"{archive} sha256 {digest(archive)}, {image} sha256 {digest(image)}, "
                        f"manifest.json sha256 {digest('manifest.json')}, install.meta sha256 {digest('install.meta')}\n")
                receipt.write_text(text)
                return text

            def run(text):
                with patch.object(postsign.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, text, "")):
                    postsign.check(release, key, "0.2.2", receipt, h(receipt))

            text = prepare(meta)
            run(text)
            (release / "manifest.json").write_text(json.dumps({"release_candidate": meta}))
            with self.assertRaises(ValueError):
                run(text)
            with self.assertRaises(ValueError):
                run(prepare(dict(meta, RUN_COUNT=58)))

    def test_receipt_and_set_are_bound(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            release = root / "set"
            release.mkdir()
            (release / "SHA256SUMS").write_text("signed sums\n")
            (release / "SHA256SUMS.sig").write_text("signature\n")
            key = root / "key"
            key.write_text("public key\n")
            h = lambda p: hashlib.sha256(p.read_bytes()).hexdigest()
            receipt = root / "receipt"
            text = (f"install-mac-release-check: PASS: 37 cells passed, 0 failed, 0 not run; IT-M29 ran against the signed set {release} "
                    f"(SHA256SUMS sha256 {h(release / 'SHA256SUMS')}, public key file sha256 {h(key)}), version 0.2.2\n")
            receipt.write_text(text)
            receipt_hash = h(receipt)
            def run():
                return postsign.check(release, key, "0.2.2", receipt, receipt_hash)
            with patch.object(postsign.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, text, "")):
                run()
                with self.assertRaises(ValueError):
                    postsign.check(release, key, "0.2.2", receipt, "0" * 64)
                receipt.unlink()
                with self.assertRaises(ValueError):
                    run()
                receipt.write_text(text)
                (release / "SHA256SUMS").write_text("other set\n")
                with self.assertRaises(ValueError):
                    run()
                (release / "SHA256SUMS").write_text("signed sums\n")
                key.write_text("other public key\n")
                with self.assertRaises(ValueError):
                    run()
                key.write_text("public key\n")
                (release / "SHA256SUMS.sig").unlink()
                with self.assertRaises(ValueError):
                    run()
                (release / "SHA256SUMS.sig").write_text("signature\n")
            for result in (subprocess.CompletedProcess([], 1, text, "failed"),
                           subprocess.CompletedProcess([], 0, "stale receipt\n", "")):
                with patch.object(postsign.subprocess, "run", return_value=result):
                    with self.assertRaises(ValueError):
                        run()
            def change_signature(*args, **kwargs):
                (release / "SHA256SUMS.sig").write_text("changed signature\n")
                return subprocess.CompletedProcess([], 0, text, "")
            with patch.object(postsign.subprocess, "run", side_effect=change_signature):
                with self.assertRaises(ValueError):
                    run()


if __name__ == "__main__":
    unittest.main()
