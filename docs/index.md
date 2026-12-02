# Cortex documentation

Start with the page that matches what you are doing.

| If you want to | Read |
|---|---|
| **Install Cortex 0.2.3 on Linux** | `install-linux-0.2.3.md` -- published with the 0.2.3 release |
| **Run Cortex on a Mac (own-use the maintainer)** | The Mac guide arrives with the Mac release, not with this one |
| **Know what this release supports** | The support table and the tested-limits section in the repository README |
| **Know what changed** | `../CHANGELOG.md` |
| **See the licence and third-party credits** | `../LICENSE` and the credits section of the README |

## What is here, and what is not

These pages describe **using** Cortex: installing it, checking that it works, and what to do when an
install stops. They are written for the person at the keyboard.

They are not an architecture or API document. The API is documented by the product itself once it is
running; the release record with each release states what was tested on which machine, with which
package hashes.

## Conventions in these pages

- **Commands are given as complete lines to copy.** Where a value depends on your machine, the page
 says which value and where it comes from rather than showing a placeholder you must guess.
- **A command that has not been verified against the release package is not printed in a guide.**
 If a step needs a value the release does not yet supply, the guide does not invent one.
- **Stop means stop.** If a step's output does not match what the page says to expect, keep the
 machine as it is and send the whole output, not a summary of it.
