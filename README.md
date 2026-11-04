# devsetup

**Set up a developer machine in one run — and be able to ask it what you have.**

One interactive script for macOS, Linux, WSL and Windows. Pick how much you want,
untick anything you don't, and rerun it whenever you need the rest. It never
uninstalls anything and it never edits your dotfiles outside a marked block.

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
| "Get me working, I don't know what I need" | `devsetup` |
| "What do I have, what's missing?" | `devsetup --audit` |
| "Same setup on my next machine" | `devsetup --export` / `--import` |
| "Is this repo runnable here?" | `devsetup --project` |

---

## Quick start

**macOS**

```sh
git clone https://github.com/OWNER/devsetup.git
cd devsetup
./devsetup.sh          # dispatcher, picks the macOS implementation
# or: ./devsetup-macos.sh
```

Handles Xcode Command Line Tools (including the GUI dialog), Rosetta 2 on Apple
Silicon, and Homebrew. The Homebrew installer is allowed to ask for your password
rather than being forced into non-interactive mode.

**Linux / WSL**

```sh
./devsetup.sh          # dispatcher, picks the Linux implementation
# or: ./devsetup-linux.sh
```

Debian and Ubuntu. Adds the GitHub CLI, Kubernetes and HashiCorp apt repositories
itself, and asks for your sudo password once.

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

---

## Presets

Nothing is installed by accident: a preset only sets the starting ticks, and you can
change every item in every phase afterwards.

| Preset | Download | For |
|---|---|---|
| `starter` | ~3.5 GB | first machine, web or backend work |
| `standard` | ~7 GB | day-to-day senior developer |
| `full` | ~9 GB | maximum toolchain, no local models |
| `ai` | ~16 GB | local language models |
| `custom` | — | pick everything yourself |

---

## Commands

| Task | macOS / Linux | Windows |
|---|---|---|
| Guided setup | `./devsetup.sh` | `.\devsetup.ps1` |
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
| Print removal commands | `--revert-plan` | — |
| Choose a preset | `--preset standard` | `-Preset standard` |
| Project check | `--project .` | `-Project .` |
| Save / apply a profile | `--export` / `--import` | `-Export` / `-Import` |
| Validate the catalog | `--selfcheck` | — |
| Forget progress | `--reset` | `-Reset` |
| No prompts | `-y` / `--yes` | `-Yes` |

Exit codes: `0` done · `1` something failed · `3` prerequisites missing · `4` a
project's requirements are missing.

Everything else — the phases, what each one installs, the platform differences and
the troubleshooting — is in **[setup-guide.md](setup-guide.md)**.

---

## What it guarantees

**Creates** progress, logs and your profile under `~/.local/state/devsetup`
(`%LOCALAPPDATA%\devsetup`), plus `~/developer/` and a local database compose file.

**Edits**, always with a timestamped backup, always inside `# >>> devsetup >>>`
markers: your shell profile (usually `~/.zshrc`; `.bash_profile` or `.bashrc`
when `$SHELL` is bash) and `git config --global`.

**Never**

- deletes a file of yours
- uninstalls or downgrades anything
- replaces a symlinked dotfile — it is written *through*
- overwrites an existing SSH key
- persists anything during a dry run, including `--reset`
- sends telemetry anywhere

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

## Layout

```
devsetup.sh             compatibility dispatcher
devsetup-macos.sh       macOS entrypoint
devsetup-linux.sh       Linux / WSL entrypoint
catalog.json            single source: phases, items, checks, per-OS installers
lib/common.sh           JSON reader, phases, UI, state, presets (shared)
lib/platform-macos.sh   CLT, Rosetta, Homebrew, keg-only tools
lib/platform-linux.sh   apt, snap, repositories, sudo
devsetup.ps1            Windows
docs/catalog.md         per-OS capability reference (generated)
setup-guide.md          the detailed guide
tools/selftest.sh       test harness for macOS and Linux
tools/selftest.ps1      test harness for Windows
tools/check-parity.sh   validates catalog.json
tools/gen-catalog.sh    regenerates docs/catalog.md
```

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
`catalog.json`, so it cannot drift.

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

The harnesses install nothing, touch no real configuration, and run in CI on
Ubuntu, macOS and Windows. CI also performs one real Homebrew install and removal
(`tree` + `ripgrep`) on macOS, so the package-manager path is exercised end to end.
The same path has been exercised on Windows with `winget` (`ripgrep` + `fd`,
then removed) and on WSL/Ubuntu with `apt` (`tree` + `ripgrep`, then removed).

---

## Maintainers and contact

Maintained by the devsetup contributors. Use GitHub issues for bugs and feature
requests. For security reports, use GitHub's private vulnerability reporting
(Security → Report a vulnerability); there is no email address to keep current.

## Contributing

Bug reports, platform fixes and new tools are all welcome. Read
[CONTRIBUTING.md](CONTRIBUTING.md) first — adding a tool is four small edits, and
the guide explains exactly which ones.

This project follows the [Contributor Covenant](CODE_OF_CONDUCT.md). Security
issues: see [SECURITY.md](SECURITY.md), please don't open a public issue.

---

## License

[MIT](LICENSE).
