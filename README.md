# Cortex

![Cortex](assets/cortex-banner.png)

**Cortex is a system for handing work between AI workers with a record of what was asked, what came back and who accepted it.** Work arrives as a *handoff* -- an objective, what counts as done, and what evidence is needed. A worker claims it, returns it with evidence, and a reviewer accepts it or sends it back. Everything a worker learns is written down as a **record** that can be found again, and nothing is edited in place: a record is superseded or invalidated, so the history is kept.

**Cortex 0.2.3 is released** for Rocky Linux 10 on x86_64: [release page, signed downloads and full guide](https://github.com/amad-malik/cortex/releases/tag/v0.2.3).

This repository is the open-source home of Cortex: this page, the licence, the release notes and **the Cortex source under the MIT licence**. The application is distributed as a built program and a server image built from this source.

> **Cortex 0.2.3 replaces 0.2.1 and 0.2.2.** The installer of 0.2.1 and 0.2.2 does not work on Rocky Linux 10.2 or 10.3. 0.2.3 is the release to install.

## Install Cortex 0.2.3 (Linux)

Use a fresh x86_64 Rocky Linux 10 machine. Upgrade, rollback and uninstall are not available for 0.2.3. The installer displays this warning on Rocky Linux 10.3:

> install: warning: Rocky Linux 10.3 is UNPROVEN; the real-image check covered Rocky Linux 10.2

### Before you start

- Sign in as a regular user with sudo access and a systemd user session.
  Run the installer as that user so the containers run rootless.
- You need cgroup v2, rootless Podman 5 or newer, and podman-compose 1.5.0
  or newer. On stock Rocky Linux the installer can propose prerequisite
  changes. Review its plan before consenting.
- You need `curl`, `ssh-keygen` and `sha256sum` for the download and
  verification below. The host needs network access to the release, the
  prerequisite repositories it uses, and the database image registry.
- The service uses loopback port 8601. The commands below assume that port
  is free. The first-use example uses Python 3.

### Download, verify and install

The commands use the `v0.2.3` release assets and install into
`~/cortex`. Choose a project name and a lead name before running them.
Names begin with a lowercase letter and can contain up to 32 lowercase
letters, digits or hyphens in total. If you change `lead1`, also change
the lead token path in the first-use example.

The verification step checks the detached release signature with the
Cortex release signing key, then checks all five files in the signed
checksum list, including `install.sh`. The installer verifies the
same set again before applying prerequisite changes or unpacking it.

```sh
(
  set -eu
  umask 077
  release_dir=$(mktemp -d /tmp/cortex-0.2.3.XXXXXX)
  cd "$release_dir"
  release_url=https://github.com/amad-malik/cortex/releases/download/v0.2.3

  for asset in install.sh cortex-0.2.3-x86_64-linux.tar.gz \
    cortex-server-0.2.3-x86_64.oci.tar manifest.json install.meta \
    SHA256SUMS SHA256SUMS.sig
  do
    curl -q --fail --silent --show-error --location \
      --proto '=https' --proto-redir '=https' \
      --output "$asset" "$release_url/$asset"
  done

  release_key='ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGHDbPrq9Pw+df0Woq8ht58wahVShXTDEVGvlZ73mXac'
  expected_fingerprint='SHA256:UnaLcju40X2U+8X8q0uljSwy/x6xnp083e2Ke9UlCxo'
  printf '%s\n' "$release_key" > cortex-release.pub
  actual_fingerprint=$(ssh-keygen -lf cortex-release.pub | awk '{print $2}')
  if [ "$actual_fingerprint" != "$expected_fingerprint" ]; then
    printf '%s\n' 'Cortex release key fingerprint mismatch.' >&2
    exit 1
  fi
  printf 'cortex %s\n' "$release_key" > allowed-signers
  ssh-keygen -Y verify -f allowed-signers -I cortex -n cortex-release \
    -s SHA256SUMS.sig < SHA256SUMS
  sha256sum --check --strict SHA256SUMS

  sh ./install.sh --release 0.2.3 --from "$release_dir" \
    --project cortex-1 --lead lead1 --home "$HOME/cortex" \
    --no-show-credentials
)
```

A successful install reports service health and first sign-in in its
summary. The example stores the lead credential in `~/cortex/lead1.token`
with mode `0600`. The command suppresses displaying its contents.

### Check readiness

```sh
curl -q --noproxy '*' -fsS -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8601/v2/health/ready
```

Expect HTTP `200`. After a reboot, give the services time to start and
check readiness again before using the API.

The [release page](https://github.com/amad-malik/cortex/releases/tag/v0.2.3) continues with the first call: a record and a handoff over the local HTTP API.

## What this tree is, and what it is not

- **The source of the 0.2.3 release is at the tag `v0.2.3`.** This branch still holds the earlier `v0.2.3-rc.2` source with this page.
- **The signed package is on the release page**, not in the tree: installer, program, server image, checksums and signature.

**Where the earlier trees are.** The **v0.2.1 release** (Cortex 0.2.1, Linux, Rocky Linux 10) is published as an earlier, non-latest release with its own files. The **v1 source history** is kept on the branch `legacy-v1` and the tag `v1-final`.

## What 0.2.3 gives you

- **A working Linux install on Rocky Linux 10, x86_64.** One installer, a fresh installation into a new home, and a health check you can run yourself.
- **No in-place upgrade.** 0.2.3 installs into a home that holds no other Cortex release, and refuses before changing anything if one is there. Moving an existing installation is a 0.2.4 feature.
- **No Mac download in this release.** Cortex on the Mac is planned for a later release.
- **The same coordination model as before**: handoffs, records, reviewers, and a record of who accepted what.

## Support in 0.2.3

| Platform | State in 0.2.3 | Notes |
|---|---|---|
| **Rocky Linux 10, x86_64** | First | The supported install. Fresh install only; no upgrade from 0.2.1 or 0.2.2. |
| macOS on Apple silicon | Not in this release | No Mac download. |
| macOS on Intel | Not supported | Not tested, not built for this release. |
| Linux on aarch64 | Not supported | Not tested, not built for this release. |

## What we tested, and the limits

On 2 December 2026 the signed 0.2.3 files were installed on one fresh Rocky Linux 10.3 x86_64 virtual machine: install, readiness, a record, a handoff through to acceptance, refusal of the wrong identity, and a restart with the data kept. A successful install on one machine is not a guarantee on another.

If an install stops, the installer prints a summary with a `problem:` line and a `fix:` line. Read the whole summary before changing anything on the machine, and keep the machine as it is if you are sending it to the Cortex team.

## Roadmap in brief

- **0.2.4**: moving an existing installation instead of installing fresh, and **Cortex on the Mac as a supported platform**, planned to run on **pgrust** -- the PostgreSQL-compatible database written in Rust -- with **Kiri** alongside it. The database is subject to a gate on how well it isolates one installation's data from another; **if that gate is not met, the Mac ships on PostgreSQL first** and pgrust follows.
- **After that**: **Qdrant** as the vector store, so memory search does not have to share the database that holds the record.

Dates are not promises. The release notes say what shipped; this section says what is being built.

## Licence and third-party credits

Cortex is distributed under the **MIT licence** -- see `LICENSE`.

Cortex uses third-party software, and every component is credited in `NOTICE` in the release package with its own licence. Two credits matter to a reader of this page:

- **pgrust** (`malisper/pgrust`) is distributed under the **AGPL-3.0**. When the Mac build uses pgrust -- planned from **0.2.4**, subject to the database gate above -- it runs it **unmodified, as a separate process**, fetched from the upstream project at a pinned tag and checksum. Cortex does not modify it, does not link it, and does not fork it: changes go upstream. The upstream repository and its licence are credited in the release notices, and the corresponding source for each pinned release is kept with that release.
- **PostgreSQL** is used as the data store on Linux, under the PostgreSQL licence.

0.2.3 does not include pgrust. The credit is stated here because a later Mac release is planned to use it.

## Get involved

Read the release notes for the current release, install on a machine you can rebuild, and report what you see. The system's whole point is that work leaves a record -- bug reports with the exact command, the exact output and the package hashes are worth more than a description of the symptom.
