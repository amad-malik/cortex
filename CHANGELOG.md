# Changelog

Short entries, newest first. What shipped, what changed for the person installing it, and what is
known to be imperfect in that release. Full release records and package hashes are published with
each release.

## v0.2.3-rc.2 -- 2026-11-26 (pre-release, test build, not for production)

**A pre-release: source and documentation only. Not for production, and not installable from here.**

- **The Cortex source is published from this pre-release**, under the MIT licence, with the licence and
 notices beside it. The signed application package is not part of a pre-release.
- **No install guides in this tree.** They are published with the release they describe; a guide for a
 package nobody can download misleads.
- The **v0.2.1 release** stays available as an earlier, non-latest release, and the **v1 source history**
 is kept on the branch `legacy-v1` and the tag `v1-final`.

## v0.2.3 -- 2026-11-26 (planned)

**The release to install.** It replaces v0.2.1 and v0.2.2, whose installer does not work on
Rocky Linux 10.2 or 10.3.

### Added
- **A Linux install that works on Rocky Linux 10, x86_64**, from a single installer, into a fresh
 home, with a health check the operator can run.
- **A Mac build for own use** on Apple silicon -- an the maintainer for the person running it, not a
 supported customer install. The Mac guide is published with the Mac release, not with this one.

### Changed
- **Fresh installs only.** The installer refuses, before changing anything, when the target home
 already holds a different Cortex release. Moving an existing installation is planned for 0.2.4.
- **A stop is a stop.** When an install stops, the summary carries a `problem:` line and a `fix:`
 line; the guide tells you to read the whole summary and keep the machine as it is.

### Known limits in 0.2.3
There is **no uninstall or removal command**. Other known limitations of this release, and what to do
if an install stops, are in the Linux install guide.

### Not in this release
- Upgrading an existing installation (0.2.4).
- A supported Mac platform (0.2.4, planned on pgrust with Kiri, subject to the database gate).
- Qdrant as the vector store (planned after 0.2.4).

## v0.2.1 - published 2026-11-14

The first public Linux release: Cortex 0.2.1 for Rocky Linux 10, x86_64, distributed as a signed
package with its install text. It is kept as an earlier, non-latest release. Its installer does not work
on Rocky Linux 10.2 or 10.3, which is why 0.2.3 replaces it; the release text of 0.2.1 remains as it was
published.

## Before v0.2.3: v0.2.1 and v0.2.2

Both are superseded. Their installer does not work on Rocky Linux 10.2 or 10.3. The release text of
those versions is kept in their own release pages and is not an install instruction for this
release.
