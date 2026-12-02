#!/usr/bin/env python3
"""Run the Mac shell compatibility gate with the approved x86_64 Linux Bash."""

import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


BASH_SHA256 = "82e9cdf9d4b99adcd0375d025deb50bc337d0d80dd88f751cec88b4161e572fb"
ROOT = Path(__file__).resolve().parent.parent
MAC_SHELL_INPUTS = (
    "deploy/db-roles.sh",
    "scripts/docker-compose-render",
    "scripts/launchd-backup",
    "scripts/launchd-run",
    "scripts/install-mac-test.sh",
    "scripts/install-mac-release-check.sh",
)


def bash32(binary, env, *args):
    if hashlib.sha256(binary.read_bytes()).hexdigest() != BASH_SHA256:
        raise ValueError("Bash 3.2.57 hash mismatch, refusing execution")
    return subprocess.run(
        [str(binary), "--posix", *map(str, args)], env=env, stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=30,
    )


def write_tool(path, body):
    path.write_text("#!/bin/sh\n" + body)
    path.chmod(0o700)


def check_installer(binary, work, env):
    mac = work / "mac"
    shutil.copytree(ROOT / "mac", mac)
    installer = mac / "install-mac.sh"
    # Only redirect fixed host paths to fixtures. The prerequisite logic and
    # both sourced includes run unchanged.
    text = installer.read_text()
    for old, new in (
        ("MAC_GNU_DIRS='/opt/homebrew/bin /usr/local/bin'", f"MAC_GNU_DIRS='{work}/gnu'"),
        ("MAC_STAT='/usr/bin/stat'", f"MAC_STAT='{work}/bsd-stat'"),
        ("MAC_DOCKER_APP='/Applications/Docker.app'", f"MAC_DOCKER_APP='{work}/Docker.app'"),
    ):
        if text.count(old) != 1:
            raise ValueError(f"missing or repeated fixture seam {old}")
        text = text.replace(old, new)
    installer.write_text(text)

    # An allowlisted PATH makes the missing-Docker control independent of
    # the gate host's Docker binary or context.
    tools = work / "tools"
    tools.mkdir()
    for name in ("awk", "cat", "id", "rm", "sed", "sleep", "tr"):
        (tools / name).symlink_to("/usr/bin/" + name)
    gnu = work / "gnu"
    gnu.mkdir()
    for name in ("gsha256sum", "gfind", "gstat", "gtar", "gmv", "gln"):
        write_tool(gnu / name, '[ "$1" = --version ] || exit 99\nprintf "GNU fixture\\n"\n')
    write_tool(work / "bsd-stat", 'exec /usr/bin/stat -c "%u %a" -- "$4"\n')

    env = {**env, "PATH": str(tools), "DOCKER_LOG": str(work / "docker.log")}
    missing = bash32(binary, env, installer, "--check")
    if (missing.returncode != 3
            or "install: --check changes nothing" not in missing.stdout
            or "install Docker Desktop" not in missing.stdout
            or (work / "docker.log").exists()):
        raise ValueError(f"missing Docker: expected exit 3 and the plan, got {missing.returncode}\n{missing.stdout}")
    print("Bash 3.2.57 --check without Docker: exit 3 and install plan")

    (work / "Docker.app").mkdir()
    write_tool(tools / "docker", """printf '%s\n' "$*" >> "$DOCKER_LOG"
case "$*" in
  info) printf 'Operating System: Docker Desktop\nTotal Memory: 8GiB\n' ;;
  'compose version') printf 'Docker Compose version v2.29.1\n' ;;
  *) exit 99 ;;
esac
""")
    ready = bash32(binary, env, installer, "--check")
    calls = (work / "docker.log").read_text().splitlines()
    if ready.returncode != 0 or calls != ["info", "info", "compose version"]:
        raise ValueError(f"fake Docker Desktop: exit {ready.returncode}, calls {calls}\n{ready.stdout}")
    print("Bash 3.2.57 --check with fake Docker Desktop: exit 0, info, info, compose version")


def main():
    source = Path(os.environ.get("CORTEX_MAC_BASH32_BIN", ""))
    if not source.is_absolute() or not source.is_file():
        raise ValueError("set CORTEX_MAC_BASH32_BIN to the absolute path of the approved Bash 3.2.57")
    with tempfile.TemporaryDirectory(prefix="cortex-mac-bash32.", dir="/tmp") as folder:
        work = Path(folder)
        binary = work / "bash-3.2.57"
        shutil.copyfile(source, binary)
        binary.chmod(0o500)
        home = work / "home"
        home.mkdir()
        env = {"HOME": str(home), "TMPDIR": folder, "PATH": "/usr/bin:/bin", "LC_ALL": "C"}
        for path in [*sorted((ROOT / "mac").glob("*.sh")), *(ROOT / name for name in MAC_SHELL_INPUTS)]:
            result = bash32(binary, env, "-n", path)
            if result.returncode:
                raise ValueError(f"{path.relative_to(ROOT)} failed Bash 3.2.57 parsing\n{result.stdout}")
            print(f"Bash 3.2.57 parsed {path.relative_to(ROOT)}")
        check_installer(binary, work, env)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.TimeoutExpired) as error:
        sys.exit(f"install-mac-bash32-check: {error}")
