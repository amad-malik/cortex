# Cortex

**Cortex is a system for handing work between AI workers with a record of what was asked, what came back and who accepted it.** Work arrives as a *handoff* -- an objective, what counts as done, and what evidence is needed. A worker claims it, returns it with evidence, and a reviewer accepts it or sends it back. Everything a worker learns is written down as a **record** that can be found again, and nothing is edited in place: a record is superseded or invalidated, so the history is kept.

> **Pre-release / test build, not for production.** This tree is source and documentation only: there is no installable package here.

This repository is the public, open-source home of Cortex. It holds this page, the licence, the release notes, **the Cortex source under the MIT licence**, and -- as each release ships -- the install guides. The application is distributed as a built program and a server image built from this source.

> **Cortex 0.2.3 replaces 0.2.1 and 0.2.2.** The installer of 0.2.1 and 0.2.2 does not work on Rocky Linux 10.2 or 10.3. 0.2.3 is the release to install.
>
> **Install guides arrive with 0.2.3.** The Linux and Mac guides are published with the release, not before it, and a pre-release carries neither: a guide for a package nobody can download misleads. Until then this page states what is supported and what was tested.

## What this tree is, and what it is not

- **The source is here.** From the release candidate `v0.2.3-rc.2`, the repository holds the Cortex source, under the **MIT licence**: the code the application is built from, with the licence and notices beside it.
- **The signed package is not here.** A pre-release carries no installer and no signed artefact. The installable release, with its signed package, its checksums and its install guides, is published when it ships.
- **The install guides are not in a pre-release.** A guide for a package nobody can download misleads, so the guides appear with the release they describe, and this page says so until then.

**Where the earlier trees are.** The **v0.2.1 release** (Cortex 0.2.1, Linux, Rocky Linux 10) is published as an earlier, non-latest release with its own files. The **v1 source history** is kept on the branch `legacy-v1` and the tag `v1-final`, so nothing from that lineage was lost when this repository became the current home.

## What 0.2.3 gives you

- **A working Linux install on Rocky Linux 10, x86_64.** One installer, a fresh installation into a new home, and a health check you can run yourself.
- **No in-place upgrade.** 0.2.3 installs into a home that holds no other Cortex release, and refuses before changing anything if one is there. Moving an existing installation is a 0.2.4 feature.
- **A Mac build for own use.** Cortex on Apple silicon is an **the maintainer for the person running it**, not a supported customer install. The Mac guide names the residual that makes it own-use only.
- **The same coordination model as before**: handoffs, records, reviewers, and a record of who accepted what.

## Support in 0.2.3

| Platform | State in 0.2.3 | Notes |
|---|---|---|
| **Rocky Linux 10, x86_64** | First | The supported install. Fresh install only; no upgrade from 0.2.1 or 0.2.2. |
| **macOS on Apple silicon** | **Own-use the maintainer** | For the person running it, on their own machine. Not a customer install, not a supported configuration. |
| macOS on Intel | Not supported | Not tested, not built for this release. |
| Linux on aarch64 | Not supported | Not tested, not built for this release. |

## What we tested, and the limits

The 0.2.3 release record states exactly which machines the install was run on, from which image, and with which package hashes. Read it with the release: it is the only authoritative statement of what was tested. A successful install on one machine is not a guarantee on another, and the known limits of this release are recorded with it rather than hidden here.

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
