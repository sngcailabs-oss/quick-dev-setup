# Quick Dev Setup

[![CI](https://github.com/sngcailabs-oss/quick-dev-setup/actions/workflows/ci.yml/badge.svg)](https://github.com/sngcailabs-oss/quick-dev-setup/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/sngcailabs-oss/quick-dev-setup?display_name=tag)](https://github.com/sngcailabs-oss/quick-dev-setup/releases)
[![License: Apache 2.0](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)
[![Platforms](https://img.shields.io/badge/platforms-macOS%20%7C%20Linux%20%7C%20WSL%20%7C%20Windows-blue)](docs/PLATFORMS.md)

**Set up a developer machine in one run — and be able to ask it what you have.**

One interactive script for macOS, Linux, WSL and Windows. Pick how much you want,
untick anything you don't, and rerun it whenever you need the rest. It never
uninstalls anything and it never edits your shell profile outside a marked block.

**Before the first real run, read [docs/CHANGES.md](docs/CHANGES.md).** It is the
single pre-run contract: every file, service, setting, privilege, download and
backup a run can touch, with what `--revert-plan` does and does not undo.

```
  Phase 2 of 11 · Git and GitHub
  Clone a repo, commit as yourself, push to GitHub with no password.

   1 [ok] Git             REQUIRED    40 MB  newer than the copy Apple ships
   2 [ok] Git identity    REQUIRED     0 MB  set your name and email once
   3 [x]  GitHub CLI                  30 MB  login, open PRs, read issues
   4 [x]  delta                        5 MB  side-by-side diffs you can read
   5 [ ]  Git LFS                      5 MB  keep big binaries out of history

  [ok] installed   [x] will install   [ ] skipped   [--] not on this OS

  Add items    type the numbers:   3   ·   3 7   ·   3,7
  Remove one   minus in front:     -3
  all = everything   ·   none = nothing   ·   enter = install the ticked ones
  skip = skip this phase   ·   ? = help   ·   q = save and quit

  Selected 2 item(s), about 35 MB
```

### See it

A 25-second terminal demo: **[docs/demo.cast](docs/demo.cast)**. It records a dry
run of `./quick-dev-setup.sh --dry-run --phase 1`, showing the phase screen and
the plan it would apply, then exits without an install prompt. Replay it with
`asciinema play docs/demo.cast`.

The [setup guide](setup-guide.md#what-a-run-looks-like) walks through a full run:
the menu, the phase screen, and the end-of-run summary.

---

## Why this exists

A fresh laptop costs a day: missing toolchains, a Python that won't compile, a Node
one major behind, commits authored as `user@MacBook.local`, an SSH key that was
generated but never added to GitHub, a `.zshrc` half-copied from a blog.

A list of `brew install` lines doesn't fix that. The failure is not knowing **what you
already have**, and not being able to install the rest later without reinstalling
everything.

So the tool is built around four questions:

| You ask | Command |
|---|---|
| "Get me working, I don't know what I need" | `./quick-dev-setup.sh` |
| "What do I have, what's missing?" | `./quick-dev-setup.sh --audit` |
| "Same setup on my next machine" | `./quick-dev-setup.sh --export` / `--import` |
| "Is this repo runnable here?" | `./quick-dev-setup.sh --project` |

A fresh clone has no installed `devsetup` binary. Run these from the repository
root; the shorter `devsetup` form applies only after you put the script on your
`PATH` yourself.

---

## Quick start

**macOS**

```sh
git clone https://github.com/sngcailabs-oss/quick-dev-setup.git
cd quick-dev-setup
./quick-dev-setup.sh   # public entrypoint, picks the macOS implementation
# or: ./devsetup-macos.sh
```

`./devsetup.sh` is kept as a compatibility dispatcher and behaves the same.

Handles Xcode Command Line Tools (including the GUI dialog), Rosetta 2 on Apple
Silicon, and Homebrew. The Homebrew installer is allowed to ask for your password
rather than being forced into non-interactive mode.

**Linux / WSL**

```sh
git clone https://github.com/sngcailabs-oss/quick-dev-setup.git
cd quick-dev-setup
./quick-dev-setup.sh   # public entrypoint, picks the Linux implementation
# or: ./devsetup-linux.sh
```

`./devsetup.sh` is kept as a compatibility dispatcher and behaves the same.

Debian and Ubuntu. Adds the GitHub CLI, Kubernetes, HashiCorp, eza and Microsoft
Azure CLI apt repositories
itself, and elevates per command with `sudo` only where a package manager needs
it — it never runs a root shell and keeps no background sudo ticket. A vendor
installer clears the cached ticket, so a later `apt` step may ask again.

**Windows**

```powershell
.\devsetup.ps1
```

Needs `winget` (App Installer, preinstalled on Windows 11 and updated Windows 10).
If scripts are blocked for the session, run
`Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass` first.

### Rehearse first

```sh
./devsetup.sh --dry-run --yes
./devsetup.sh --audit
```

```powershell
.\devsetup.ps1 -DryRun -Yes
.\devsetup.ps1 -Audit
```

On Windows, `-Items` works the same way:

```powershell
.\devsetup.ps1 -DryRun -Yes -Phase 1 -Items shell.ripgrep,shell.fd
```

`--dry-run` prints every command it would run and changes nothing: no state, no
log, no profile, no shell edit. To rehearse one group of tools:

```sh
./devsetup.sh --dry-run --yes --items shell.tree,shell.ripgrep
```

`--yes` answers devsetup's own prompts (use the preset as-is, skip the install
confirmation); it does not type a `sudo` password for you. If a package manager
asks for one, the prompt waits for you at the terminal.

---

## Presets

Nothing is installed by accident: a preset only sets the starting ticks, and you can
change every item in every phase afterwards.

| Preset | Download | For |
|---|---|---|
| `starter` | ~1.4 GB | first machine, web or backend work |
| `standard` | ~3.7 GB | day-to-day senior developer |
| `full` | ~8.2 GB | maximum toolchain, no local models |
| `ai` | ~15.7 GB | local language models |
| `custom` | — | pick everything yourself |

---

## Commands

| Task | macOS / Linux | Windows |
|---|---|---|
| Guided setup | `./quick-dev-setup.sh` | `.\devsetup.ps1` |
| Rehearse | `--dry-run` | `-DryRun` |
| Inventory | `--audit` | `-Audit` |
| Update installed tools | `--update` | `-Update` |
| Refresh catalog versions | `--self-update` | `-SelfUpdate` |
| Pin a runtime | `--pin lang.python=3.12` | `-Pin lang.python=3.12` |
| Add another runtime version | `--extra lang.python=3.12` | `-Extra lang.python=3.12` |
| Add a catalog item | `--add tree` | `-Add tree` |
| Progress | `--status` | `-Status` |
| Re-check done phases | `--verify` | `-Verify` |
| One phase | `--phase 3` | `-Phase 3` |
| Only some capabilities | `--items shell.tree,shell.ripgrep` | `-Items shell.tree,shell.ripgrep` |
| Print removal commands | `--revert-plan` | `-RevertPlan` |
| Choose a preset | `--preset standard` | `-Preset standard` |
| Project check | `--project .` | `-Project .` |
| Save / apply a profile | `--export` / `--import` | `-Export` / `-Import` |
| Validate the catalog | `--selfcheck` | — |
| Forget progress | `--reset` | `-Reset` |
| No prompts | `-y` / `--yes` | `-Yes` |

Exit codes: `0` done · `1` something failed · `3` prerequisites missing · `4` a
project's requirements are missing.

Everything else — the phases, what each one installs, the platform differences and
the troubleshooting — is in **[setup-guide.md](setup-guide.md)**. The
**[platform matrix](docs/PLATFORMS.md)** lists what is supported where, and
**[docs/FAQ.md](docs/FAQ.md)** answers the common questions.

---

## How it compares

| Project | Model | Relationship |
|---|---|---|
| [Omakub](https://omakub.org/) | Opinionated Ubuntu desktop setup from 37signals | Also automates a full developer machine, but targets Ubuntu and a curated desktop. Quick Dev Setup covers macOS, Linux, WSL and Windows and lets you pick items in every phase. |
| [thoughtbot laptop](https://github.com/thoughtbot/laptop) | macOS setup script maintained by thoughtbot | Similar one-command macOS setup. Quick Dev Setup also covers Linux, WSL and Windows, and adds `--audit`, resume, profiles and `--dry-run`. |
| [Nix](https://nixos.org/) / NixOS | Declarative package management and reproducible system configuration | Strong reproducibility, but adopting Nix is a larger change. Quick Dev Setup drives the package managers a machine already has (Homebrew, apt/snap, winget) and does not replace them. |
| [mise](https://mise.jdx.dev/) | Per-project runtime and tool version manager | Complementary: mise pins runtimes per repository, while Quick Dev Setup provisions the machine-level tools and runtimes around them. |

---

## What it guarantees

**Creates** progress, logs and your profile under `~/.local/state/devsetup`
(`%LOCALAPPDATA%\devsetup`), plus `~/developer/` and a local database compose file.

**Edits** your shell profile (usually `~/.zshrc`; `.bash_profile` or `.bashrc`
when `$SHELL` is bash) inside a `# >>> devsetup >>>` block, after a timestamped
backup. Git settings (`user.name`, `user.email`) are written directly with
`git config --global`, along with the delta pager settings (including
`merge.conflictStyle zdiff3`) when delta is selected and no pager is set, and
Git LFS filters when Git LFS is selected.
They live in your normal Git config, not in a marked block, and no backup is
taken for them.

**Never**

- deletes a file of yours
- uninstalls or downgrades anything
- replaces a symlinked dotfile — it is written *through*
- overwrites an existing SSH key
- persists anything during a dry run, including `--reset`
- sends telemetry anywhere

The per-area contract, including privileges, network access and backups, is in
**[docs/CHANGES.md](docs/CHANGES.md)**.

`--revert-plan` prints package-manager removal commands. It is guidance, not a
transactional rollback: it does not remove the shell profile block, global Git
settings, apt repositories, the SSH key, macOS `defaults` or the workspace. The full
revert notes are in
[docs/CHANGES.md](docs/CHANGES.md#reverting-is-guidance-not-a-rollback).
For the step-by-step exit path, including the per-platform package removal
commands, see **[docs/UNINSTALL.md](docs/UNINSTALL.md)**.

**Never run it with `sudo`.** It refuses. It elevates only where a package manager
requires it.

---

## Requirements

- bash 3.2 or newer (the macOS system bash), `curl`, `git`
- `jq` is installed automatically before the first catalog read when missing;
  `python3` is the fallback when that install cannot complete
- Debian/Ubuntu for Linux, Windows 10/11 with `winget` for Windows
- macOS: Xcode Command Line Tools (Phase 0 offers to install them)

A real setup installs `jq` on macOS (Homebrew), Windows (`winget`) and
Linux/WSL (`apt` or `snap`). Read-only and dry-run commands try the same
install but never start Homebrew, Xcode or apt from scratch; they use
`python3` instead, and stop with an actionable message if neither reader is
available. `--help`, `--version` and `--reset` do not touch the network.

---

## Architecture

The repository layout, the shared Bash engine, the platform layer, the state
directory and the test harnesses are described in
**[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)**. Start there when you want to
change a phase rather than just run one.

The catalog of what to install lives in **`catalog.json`** as OS-neutral
capability keys (`lang.node`), with a per-OS resolver deciding how. That is what
keeps the platforms from drifting and what makes an exported profile portable.
The platform files contain only the parts that genuinely differ; every screen,
phase and state key is shared.

A capability key does not force the same package everywhere. Each resolver picks
the tool that is best supported on its OS: current Go and AWS CLI v2 from their
official snaps on Linux and Homebrew on macOS, Ulauncher where Raycast is the
macOS launcher, DBeaver on Linux/Windows where TablePlus is the macOS database
GUI, and Rectangle/AltTab/mas/SwiftLint/xcbeautify only where they make sense.

The full matrix — every capability, its tier, and the macOS/Linux/Windows
package — is in **[docs/catalog.md](docs/catalog.md)**. It is generated from
`catalog.json`, so it cannot drift. **[docs/installers.md](docs/installers.md)**
lists every installer, its type and where it comes from, with the SECURITY.md row
that documents it; `make installers` checks it is current.

`--self-update` refreshes the `latest`/`stable`/`lts` values in `catalog.json`
from upstream release feeds, without touching installed tools.

---

## Testing

```sh
./tools/selftest.sh                 # macOS / Linux, runs in a throwaway home
./tools/check-parity.sh             # validates catalog.json
```

```powershell
.\tools\selftest.ps1                # Windows
```

The harnesses install nothing and touch no real configuration. CI runs the
self-tests on Ubuntu, macOS and Windows (PowerShell 7 and Windows PowerShell
5.1) — see the [CI workflow][ci]. Separate jobs exercise the real package-manager
paths: `apt` and Homebrew install/removal of `tree` + `ripgrep`, and a `winget`
install/uninstall of `ripgrep` + `fd`. WSL is documented as a manual checklist in
[docs/PLATFORMS.md](docs/PLATFORMS.md) and is not a CI target.

[ci]: https://github.com/sngcailabs-oss/quick-dev-setup/actions/workflows/ci.yml

---

## Verify the release

Each GitHub release is built by the [release workflow][release] from its tag. For
example, `v1.0.1` attaches:

- `quick-dev-setup-v1.0.1.tar.gz`: source archive of the tag
- `quick-dev-setup-v1.0.1.tar.gz.sha256`: SHA-256 checksum of the archive
- `quick-dev-setup-v1.0.1.intoto.jsonl`: build provenance attestation bundle

Check the checksum in the folder you downloaded to. The checksum file names the
archive without a path:

```sh
sha256sum -c quick-dev-setup-v1.0.1.tar.gz.sha256      # Linux
shasum -a 256 -c quick-dev-setup-v1.0.1.tar.gz.sha256  # macOS
```

Verify the build provenance with the [GitHub CLI](https://cli.github.com/) (`gh`),
which checks the archive against the attestation stored for this repository:

```sh
gh attestation verify quick-dev-setup-v1.0.1.tar.gz --repo sngcailabs-oss/quick-dev-setup
```

A passing check shows the archive was built by this repository's release workflow.
The release workflow does not require a GPG-signed tag, so these checks do not
prove who pushed the tag.

[release]: https://github.com/sngcailabs-oss/quick-dev-setup/actions/workflows/release.yml

---

## Maintainers and contact

Maintained by the SNGC AI Labs OSS maintainers; see [MAINTAINERS.md](MAINTAINERS.md)
and [GOVERNANCE.md](GOVERNANCE.md). Use GitHub issues for bugs and feature
requests, and [SUPPORT.md](SUPPORT.md) for where to ask. For security reports,
use GitHub's private vulnerability reporting (Security → Report a vulnerability)
as described in [SECURITY.md](SECURITY.md); there is no email address to keep
current.

## Contributing

Bug reports, platform fixes and new tools are all welcome. Read
[CONTRIBUTING.md](CONTRIBUTING.md) first — adding a tool is four small edits, and
the guide explains exactly which ones.

This project follows the [Contributor Covenant](CODE_OF_CONDUCT.md). Security
issues: see [SECURITY.md](SECURITY.md), please don't open a public issue.

The direction and the people are in [ROADMAP.md](ROADMAP.md), [AUTHORS](AUTHORS)
and [CONTRIBUTORS](CONTRIBUTORS).

---

## License

Licensed under the [Apache License, Version 2.0](LICENSE). See [NOTICE](NOTICE) for
attribution details.
