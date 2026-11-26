#!/usr/bin/env python3
"""L13 (reviewer-b K6; reviewer-a 59b0d106): derives, from the REAL hash-pinned key fixtures in real-keys/, the variants that the negatives need, into the folder given: v6-first (the two blocks in the other
order), v4-plus-v7 (the v4 block and a block whose primary key has version 7), truncated-v6 (the two-block file with the tail of the v6 block cut off at a line boundary).
Read only on real-keys; writes only the folder given."""
import base64
import hashlib
import re
import sys
from pathlib import Path

here = Path(__file__).resolve().parent / "real-keys"
pattern = re.compile(r"-----BEGIN PGP PUBLIC KEY BLOCK-----.*?-----END PGP PUBLIC KEY BLOCK-----\n?", re.S)


def decoded(block):
    lines = [line.strip() for line in block.splitlines()]
    return base64.b64decode("".join(line for line in lines if line and ":" not in line and not line.startswith(("=", "-----"))), validate=True)


def crc24(data):
    crc = 0xB704CE
    for byte in data:
        crc ^= byte << 16
        for _ in range(8):
            crc <<= 1
            if crc & 0x1000000:
                crc ^= 0x1864CFB
    return crc & 0xFFFFFF


def armor(data):
    text = base64.b64encode(data).decode("ascii")
    body = "\n".join(text[i:i + 64] for i in range(0, len(text), 64))
    return "-----BEGIN PGP PUBLIC KEY BLOCK-----\n\n" + (body + "\n" if body else "") + "=" + base64.b64encode(crc24(data).to_bytes(3, "big")).decode("ascii") + "\n-----END PGP PUBLIC KEY BLOCK-----\n"


if sys.argv[1] == "--v4-sha256":
    # an independent digest of the decoded FIRST block of a key file (the gpgv keyring the installer must hand over): the first and only block of the one-block fixture
    print(hashlib.sha256(decoded(pattern.findall(Path(sys.argv[2]).read_text(encoding="ascii"))[0])).hexdigest())
    raise SystemExit(0)
out = Path(sys.argv[1])
out.mkdir(parents=True, exist_ok=True)
two = (here / "RPM-GPG-KEY-Rocky-10.two-block").read_text(encoding="ascii")
blocks = [m.group(0) if m.group(0).endswith("\n") else m.group(0) + "\n" for m in pattern.finditer(two)]
assert len(blocks) == 2
(out / "v6-first").write_text(blocks[1] + blocks[0], encoding="ascii")
body = bytes([7, 0, 0, 0, 0, 1, 0, 1, 9])
packet = bytes([0xC6, len(body)]) + body
v7 = "-----BEGIN PGP PUBLIC KEY BLOCK-----\n\n" + base64.b64encode(packet).decode("ascii") + "\n-----END PGP PUBLIC KEY BLOCK-----\n"
(out / "v4-plus-v7").write_text(blocks[0] + v7, encoding="ascii")
lines = blocks[1].splitlines()
payload_end = max(i for i, line in enumerate(lines) if line and not line.startswith(("=", "-----")))
cut = lines[:payload_end - 3] + lines[payload_end + 1:]       # drop the last four payload lines, keep the checksum and the footer
(out / "truncated-v6").write_text(blocks[0] + "\n".join(cut) + "\n", encoding="ascii")
# the maintainer 59b0d106 (K2): the pinned v4 block FIRST, then a block that carries NO primary key: an empty armored block, and a block with only a user ID packet (tag 13)
(out / "v4-plus-empty").write_text(blocks[0] + armor(b""), encoding="ascii")
userid = b"developer-c fixture <nobody@invalid>"
(out / "v4-plus-userid").write_text(blocks[0] + armor(bytes([0xB4, len(userid)]) + userid), encoding="ascii")
