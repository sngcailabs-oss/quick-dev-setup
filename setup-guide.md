# Quick Dev Setup — setup guide

> The detailed reference for [Quick Dev Setup](README.md). New here? Read the
> [README](README.md) first, then use this page for phases, platform
> differences and troubleshooting.
>
> **Target:** a developer laptop, from factory-fresh to "I can clone the repo and run it"
> **Runs on:** macOS · Linux (Debian/Ubuntu) · WSL · Windows 10/11
> **Time:** 15–40 minutes, mostly download time. You can stop and resume at any point.

---

## Contents

1. [What this solves](#what-this-solves)
2. [The files](#the-files)
3. [Quick start](#quick-start)
4. [What a run looks like](#what-a-run-looks-like)
5. [What it touches, and what it never touches](#what-it-touches-and-what-it-never-touches)
6. [Re-running: the rules](#re-running-the-rules)
7. [Phases in detail](#phases-in-detail)
8. [Presets](#presets)
9. [Command reference](#command-reference)
10. [Removing what devsetup installed](#removing-what-devsetup-installed)
11. [Moving a setup to another machine](#moving-a-setup-to-another-machine)
12. [Checking a project](#checking-a-project)
13. [After the script: manual steps](#after-the-script-manual-steps)
14. [Troubleshooting](#troubleshooting)
15. [Verification checklist](#verification-checklist)
16. [Testing and CI](#testing-and-ci)
17. [Moving over from the old Ubuntu scripts](#moving-over-from-the-old-ubuntu-scripts)

---

## What this solves

Setting up a developer machine from scratch usually means two days of:

- "command not found" for tools you forgot you installed three laptops ago
- a Python that won't compile because a build library is missing
- a Node version that is one major behind what the repo expects
- git commits authored as `user@MacBook.local` because nobody set an identity
- an SSH key that exists but was never added to GitHub
- a `.zshrc` that someone half-copied from a blog and no longer understands

A list of `brew install` lines does not fix that. The failure is **not knowing what you have**, and not being able to install the rest later without reinstalling everything.

This setup is built around four verbs:

| Verb | Command | Answers |
|---|---|---|
| **setup** | `./quick-dev-setup.sh` | "get me working, I don't know what I need" |
| **doctor** | `./quick-dev-setup.sh --audit` | "what's installed, what's missing" |
| **profile** | `./quick-dev-setup.sh --export` | "same setup on my next machine" |
| **project** | `./quick-dev-setup.sh --project` | "is this repo runnable here" |

A fresh clone has no installed `devsetup` binary; run the commands from the
repository root. The shorter `devsetup` form applies only after you put the
script on your `PATH` yourself.

Everything is selective, idempotent, and resumable.

---

## The files

The repository layout — the entrypoints, `lib/`, the catalog and the test
harnesses — is described in **[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)**.

`./quick-dev-setup.sh` is the public entrypoint. `devsetup.sh` still works and
dispatches to the right entrypoint. Both Bash
scripts share the same phase numbers, capability keys, state format and profile
file, so a profile written on a Mac can be applied on Linux or Windows.

The platform layer is split because the shells, package managers and profile
files genuinely differ. The catalog and UI are **not** forked: `catalog.json`
is the only copy of the item data, and both scripts read it. Bash prefers
`jq` and tries to install it at startup when missing (Homebrew on macOS,
`apt`/`snap` on Linux); the PowerShell script does the same with `winget` on
Windows. Read-only and dry-run commands try that same install, but never start
Homebrew, Xcode or `apt` from scratch; if the install cannot complete they fall
back to `python3`, and stop with an actionable message if neither reader is
available. `--help`, `--version` and `--reset` never install anything.

---

## Quick start

### macOS

```sh
chmod +x quick-dev-setup.sh devsetup.sh devsetup-macos.sh devsetup-linux.sh
./quick-dev-setup.sh     # public entrypoint
# or: ./devsetup.sh      # compatibility dispatcher
# or: ./devsetup-macos.sh
```

The script handles Xcode Command Line Tools (including the GUI dialog), Rosetta 2 on Apple Silicon, and Homebrew. The Homebrew installer is run interactively when sudo needs a password, instead of being forced into `NONINTERACTIVE` mode.

### Linux / WSL

```sh
chmod +x quick-dev-setup.sh devsetup.sh devsetup-macos.sh devsetup-linux.sh
./quick-dev-setup.sh     # public entrypoint
# or: ./devsetup.sh      # compatibility dispatcher
# or: ./devsetup-linux.sh
```

Supports Debian and Ubuntu. Adds the GitHub CLI, Kubernetes, HashiCorp, eza and
Microsoft Azure CLI apt repositories itself. It elevates per command with `sudo`
only where a package manager needs it: no root shell, no background sudo
keep-alive. A vendor installer clears the cached ticket, so a later `apt` step
may ask again.

### Windows

```powershell
# If scripts are blocked for the session:
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass

.\devsetup.ps1
```

Needs `winget` (App Installer, preinstalled on Windows 11 and updated Windows 10).

### Before you trust it on a real machine

Read **[docs/CHANGES.md](docs/CHANGES.md)** first: it is the complete pre-run
contract for every file, service, setting, privilege, download and backup.

Every script supports a full rehearsal:

```sh
./devsetup.sh --dry-run --yes      # prints every command it would run
./devsetup.sh --audit              # read-only inventory of this machine
./devsetup.sh --dry-run --yes --items shell.tree,shell.ripgrep
./devsetup.sh --revert-plan        # commands that would remove what you have
```

```powershell
.\devsetup.ps1 -DryRun -Yes
.\devsetup.ps1 -Audit
```

---

## What a run looks like

### 1. The menu

```
  Developer machine setup   v1.0.1
  macOS · arm64 · Homebrew checked during setup

  What do you want to do?

   1  Set up this machine            guided, safe, recommended
   2  Check what is installed        read-only, changes nothing
   3  Update installed tools         pick which ones, no removals
   4  Finish or repair               retry what failed or was skipped
   5  Check project needs            run inside a repo
   6  Save my setup                  one file, for your next machine
   7  Apply a saved setup            from a profile file
   8  Advanced                       one phase, dry-run, reset
```

Beginners press Enter. Everyone else has a verb.

### 2. How much do you want

```
   1  Starter     ~1.4 GB   essentials only, best for a first machine
   2  Standard    ~3.7 GB   adds Java, databases, an IDE   (recommended)
   3  Full        ~8.2 GB   everything except local AI models
   4  AI          ~15.7 GB  Standard plus local language models
   5  Custom      pick every item yourself
```

This only sets the starting selection. You can still change any item afterwards.

### 3. The phase screen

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

Keys:

| Input | Effect |
|---|---|
| `enter` | install what is ticked |
| `3` | add item 3 |
| `3 7` or `3,7` | add several |
| `-3` | remove item 3 |
| `all` | select everything not yet installed |
| `none` | clear the selection |
| `skip` | skip this entire phase, remembered for future runs |
| `?` | help |
| `q` | save and quit; run again to continue |

Numbers **add**. They never toggle: typing the number of something already ticked leaves it ticked, so "pick these three" behaves the way you expect. To drop one, prefix it with `-`.

There is no way to untick an installed item — it shows `[ok]`, is refused if you type its number, and is never removed. Use **update** for those.

Why numbers rather than arrow keys: the same interaction works in zsh, bash, over SSH, and in PowerShell, and it can be tested by piping stdin. An arrow-key TUI would need three separate implementations that quietly drift apart.

### 4. Confirmation, progress, summary

```
  Install 2 item(s), about 35 MB? [Y/n]

  (1/2) GitHub CLI
OK  GitHub CLI installed
  (2/2) delta
OK  delta installed
```

The run ends with a progress table, a health summary, any failures with retry instructions, and copy-paste next steps.

---

## What it touches, and what it never touches

The complete per-area contract, with privileges, network access, backups and revert
steps, is **[docs/CHANGES.md](docs/CHANGES.md)**. The summary below is the short
version.

**Creates**

| Path | Purpose |
|---|---|
| `~/.local/state/devsetup/` (`%LOCALAPPDATA%\devsetup` on Windows) | Progress, logs, your profile |
| `~/developer/` (`~/dev` on Windows) | Workspace folders |
| `~/developer/data-stack/docker-compose.yml` | Local database stack |
| `~/developer/Brewfile` (`winget-apps.json`) | Reproducible snapshot |

**Edits, with a timestamped backup for the shell profile**

| Path | Change |
|---|---|
| `~/.zshrc` (or `.bash_profile`/`.bashrc` when `$SHELL` is bash) / PowerShell profile | One block between `# >>> devsetup >>>` markers, after a timestamped backup |
| `git config --global` | `user.name` and `user.email`; delta pager settings (including `merge.conflictStyle zdiff3`) when delta is selected and no pager is set; Git LFS filters when Git LFS is selected — all written directly with no marked block and no backup |
| macOS `defaults` | Only the items you tick in Phase 10 |

**Never**

- deletes a file of yours
- uninstalls or downgrades anything (cleanup clears *caches* only, never `autoremove`)
- edits your shell profile outside the marked block (the other direct edits are global Git settings, and macOS `defaults` only if you tick Phase 10)
- replaces a symlinked dotfile (`~/.zshrc -> ~/dotfiles/zshrc` is written *through*, not over)
- overwrites an existing SSH key
- persists anything during `--dry-run`, including `--reset`
- sends your data anywhere

**Never run it with `sudo`.** It refuses: run as your normal user and let it ask for
elevation where a package manager needs it. Running the whole script as root would
put your dotfiles, SSH key and npm globals under `/root` instead of your account.

---

## Re-running: the rules

The state file is the whole trick. Every behaviour below follows from it.

| Situation | Behaviour |
|---|---|
| Item already installed | `[ok]`, cannot be toggled, never reinstalled |
| Everything in a phase already installed | says so and marks the phase done, no skip prompt |
| You unticked it last run | stays unticked, no nagging |
| You raised the preset later | phases re-open for the items that are now in scope |
| You pressed `skip` on a phase | phase is hidden from future runs until `--reset` |
| An install failed | phase marked `FAILED`, item stays selected, next run retries it |
| You pressed `q` mid-run | everything before that point is saved |
| You deleted a tool after installing | `--verify` notices and re-queues the phase |
| You ran `--dry-run` | no state, log, profile or shell edit is written |
| You asked for `--revert-plan` | commands are printed; nothing is removed |

```sh
./devsetup.sh --status     # what is done
./devsetup.sh --verify     # re-check done phases against reality
./devsetup.sh --audit      # every item: installed / missing / skipped
./devsetup.sh --reset      # forget progress, keep the tools
```

### When a phase fails part-way

Installs are additive and re-runnable, so the fix is normally to run the same command
again. The failed item stays selected, installed items are skipped, and nothing is
installed twice.

- `--status` shows the phase as `FAILED`; the next run retries only its missing items.
- Re-run the same command, or `./devsetup.sh --phase N --yes` for that phase alone.
- `--verify` re-queues a phase if a tool was removed after it was marked done.
- `--dry-run` prints the plan again without writing state.
- `--reset` forgets progress; it never uninstalls a tool.

On Debian/Ubuntu and WSL, if Phase 0 prints `apt indexes may be stale`, `apt-get
update` failed and the run continued on the old lists. Fix the network or the mirror
and rerun. Set `DEVSETUP_REQUIRE_APT_FRESH=1` to turn that warning into a failure
(exit 1) for unattended runs:

```sh
DEVSETUP_REQUIRE_APT_FRESH=1 ./devsetup.sh --phase 0 --yes
```

---

## Updating what you already have

Install mode only ever adds. Updating is a separate screen, because "update" is a different question: everything is already installed, and you usually want three of forty.

```sh
./devsetup.sh --update
```

```
  Update installed tools
  Only tools already on this machine are listed. Nothing is ever removed.

   1 [ ]  fzf                          up to date
   2 [ ]  eza                          up to date
   9 [x]  tmux                         update available
  15 [x]  Git                          update available

  [x] will update   [ ] left alone

  Add items    type the numbers:   3   ·   3 7   ·   3,7
  Remove one   minus in front:     -3
  all = everything   ·   none = nothing   ·   enter = update the ticked ones
  ? = help   ·   q = quit without changing anything

  2 with updates known, 2 selected
```

What it does:

- Lists **only installed** tools that this script knows how to upgrade.
- **Pre-ticks** the ones with a known newer version (`brew outdated`, `apt list --upgradable`, `snap refresh --list`, `npm outdated -g`). Everything else is left alone until you ask for it.
- Asking for a specific few is the normal case: `none`, then the numbers you want.
- Never removes, never downgrades.

| Backend | Update command |
|---|---|
| Shell-script installer | re-runs the same installer (that is how it updates) |
| Tag-pinned installer | resolves the newest release tag, then re-runs |
| Homebrew formula | `brew upgrade <pkg>` |
| Homebrew cask | `brew upgrade --cask <pkg>` |
| apt | `apt-get install --only-upgrade <pkg>` |
| snap | `snap refresh <pkg>` |
| npm global | `npm install -g <pkg>@latest` |
| uv Python | `uv python install --default <latest>` |
| fnm Node | `fnm install --lts && fnm default lts-latest` |
| Ollama model | `ollama pull <model>` |
| winget | `winget upgrade --id <id>` |

Tools installed from a repo installer are pinned to a **release tag**, not a branch.
The tag is recorded in the state file, so `--update` can compare it with the newest
release and move you forward deliberately. If the tag cannot be resolved, the install
fails loudly rather than silently falling back to `master`.

Git clones and the manual path (jcode on Linux) are not listed, because there is no
trustworthy version to compare.

`--update --yes` updates only the ones it already knows are outdated, and nothing else.

---

## Phases in detail

Sizes are approximate download sizes. `req` means always included.

Each phase includes a copy-pasteable rehearsal command for macOS/Linux.
Remove `--dry-run --yes` to run that phase interactively. On Windows use
`.\devsetup.ps1 -DryRun -Yes -Phase N` (replace `N` with the phase number;
use `-Preset ai` or `-Preset full` where shown). Phase 0 runs first if it
has not already completed. The selected preset still controls which tools
are included; see [Presets](#presets).

### Phase 0 — Ready to install

```sh
./devsetup.sh --dry-run --yes --phase 0
```

macOS: Xcode Command Line Tools (~1.5 GB), Rosetta 2 on Apple Silicon (~500 MB), Homebrew.
Linux: apt, sudo check, third-party repositories (GitHub CLI, Kubernetes, HashiCorp, eza, Azure CLI).
Windows: winget check, Git.

There is no selection here. Without this, nothing else can install.

> The macOS Command Line Tools installer is a GUI dialog. The script launches it, polls until it completes, and only then continues — no "please re-run the script" dance.

### Phase 1 — Comfortable terminal (~60 MB)

```sh
./devsetup.sh --dry-run --yes --phase 1
```

| Tool | Size | Tier | What it gives you |
|---|---|---|---|
| Starship | 10 MB | 1 | prompt with git status and language versions |
| fzf | 3 MB | 1 | `Ctrl-R` fuzzy history, fuzzy file picking |
| eza | 3 MB | 1 | `ls` with icons and colours |
| bat | 5 MB | 1 | `cat` with syntax highlighting |
| ripgrep | 3 MB | 1 | `rg`, fast text search |
| fd | 2 MB | 1 | fast, friendly `find` |
| tree | 1 MB | 1 | directory trees |
| jq | 2 MB | 1 | JSON |
| htop | 1 MB | 1 | process viewer |
| tldr | 5 MB | 1 | example-first man pages |
| tmux | 1 MB | 1 | sessions that survive a disconnect |
| zoxide | 1 MB | 1 | `z` jumps to frequent folders |
| wget | 5 MB | 1 | downloads |
| yq | 12 MB | 2 | YAML |
| direnv | 3 MB | 2 | per-folder env files |
| zsh-autosuggestions | 1 MB | 1 | history ghost text |
| zsh-syntax-highlighting | 1 MB | 1 | colours as you type |
| zsh-completions | 2 MB | 2 | more tab completions |

Not on Windows: `htop`, `tmux`, `wget` (use `curl.exe`), and the three zsh plugins — PowerShell predicts and completes on its own. `tree` is already built in (`tree.com`).

### Phase 2 — Git and GitHub (~100 MB)

```sh
./devsetup.sh --dry-run --yes --phase 2
```

| Tool | Size | Tier | Note |
|---|---|---|---|
| Git | 40 MB | req | newer than the copy Apple ships |
| Git identity | — | req | prompts for name and email |
| SSH key | — | req | Ed25519, printed for you to paste into GitHub |
| GitHub CLI | 30 MB | 1 | `gh auth login` |
| delta | 5 MB | 1 | readable diffs |
| Git LFS | 5 MB | 2 | large binaries |
| pre-commit | 10 MB | 2 | linters before commit |
| GnuPG | 10 MB | 3 | commit signing |

Identity and the SSH key live here, not at the end, so you can clone on day one.

### Phase 3 — Languages (~2 GB)

```sh
./devsetup.sh --dry-run --yes --phase 3
```

| Tool | Size | Tier | Note |
|---|---|---|---|
| uv | 15 MB | req | Python versions and venvs, no compiling |
| Python (latest) | 60 MB | req | latest stable, installed by uv with `--default` |
| fnm | 5 MB | req | Node version manager |
| Node.js (latest LTS) | 70 MB | req | latest LTS, installed by fnm |
| OpenJDK (latest LTS) | 300 MB | 2 | Java 25 by default; pin 21/17/etc if needed |
| jenv | 1 MB | 2 | switch Java per project (macOS/Linux) |
| Go | 200 MB | 2 | official snap on Linux, Homebrew on macOS (distro apt Go is often a major behind) |
| Bun | 40 MB | 2 | JS runtime and package manager |
| pyenv | 600 MB | 3 | only if a repo needs an older Python |
| Rust | 700 MB | 3 | rustup |

Python and Node.js install the newest stable/LTS at run time; the versions in
`catalog.json` are the offline fallback. Pass `--pin` for an exact major.

On Windows, `pyenv-win` is a manual install because it has no maintained winget
package.

`uv` replaces `pyenv` for the normal case because it downloads a prebuilt Python in seconds. `pyenv` stays available for repositories pinned to something old.

#### Pinning a version

Python, Node and Java default to the latest stable/latest LTS. Pin one when a
project needs a specific release:

```sh
./quick-dev-setup.sh --pin lang.python=3.12
./quick-dev-setup.sh --pin lang.node=22
./quick-dev-setup.sh --pin lang.java=21
./quick-dev-setup.sh --pin lang.python=3.12,lang.node=22
```

Pins are saved in the state file and written to exported profiles. A normal
interactive run also asks `Version [latest]:` for each selected runtime, so you
can choose without remembering the flag. `--yes` uses the saved pin or the
default. Pinning Java accepts a major (`21`, `25`, `27`) or `lts`.

To keep more than one version of a runtime, answer yes to
`Add another <name> version?` or pass:

```sh
./quick-dev-setup.sh --extra lang.python=3.12 --extra lang.node=22
```

The main version stays the default; extra versions are installed alongside it.
`--audit` lists installed versions, and `--update` shows installed versions
next to the catalog's latest/stable values so you can add or refresh them.

### Adding a tool to the catalog

```sh
./quick-dev-setup.sh --add tree
```

This searches the current OS package manager, shows matches, and prefills the
item. Accept the defaults or edit any field. New items land in **Phase 11 —
Custom tools**, default to tier `3` (full preset) and
`multiple_versions: false`. Use `--dry-run` to print the JSON without writing.
Other OS entries default to `na`; a single host cannot search every package
manager.

### Phase 4 — Node.js and AI agents (~175 MB)

```sh
./devsetup.sh --dry-run --yes --phase 4
```

| Tool | Size | Tier | Install path |
|---|---|---|---|
| pnpm | 10 MB | 1 | package manager |
| TypeScript | 10 MB | 1 | `tsc` |
| ts-node | 5 MB | 2 | run TS directly |
| Claude Code | 30 MB | 2 | npm `@anthropic-ai/claude-code` |
| Codex CLI | 30 MB | 2 | npm `@openai/codex` |
| OpenCode | 40 MB | 2 | npm `opencode-ai` (binary `opencode`) |
| jcode | 30 MB | 2 | macOS: `brew tap 1jehuang/jcode`; Linux/Windows: manual |
| Copilot CLI | 20 MB | 3 | npm `@github/copilot` |

`jcode` is the one tool with no package entry on Linux or Windows, so the script prints the install instruction and asks you to confirm rather than guessing a download URL. `--verify` re-checks it on the next run.

### Phase 5 — Containers, Kubernetes and cloud (~2.7 GB)

```sh
./devsetup.sh --dry-run --yes --phase 5
```

| Tool | Size | Tier | Note |
|---|---|---|---|
| OrbStack | 250 MB | req | macOS; Docker + Linux VMs, much lighter than Docker Desktop |
| Docker Desktop | 1.2 GB | 3 | alternative, needs a paid licence at larger companies |
| kubectl | 60 MB | 2 | |
| Helm | 20 MB | 2 | |
| lazydocker | 15 MB | 2 | terminal UI for containers |
| AWS CLI | 60 MB | 2 | official v2 snap on Linux, Homebrew on macOS (distro apt ships v1) |
| k9s | 40 MB | 3 | terminal UI for Kubernetes |
| Terraform | 90 MB | 3 | |
| flyctl | 40 MB | 3 | |
| Google Cloud SDK | 500 MB | 3 | |
| Azure CLI | 400 MB | 3 | |

On Windows, OrbStack is not available; Docker Desktop (tier 3) is the only
container option in the catalog. On Linux, `docker.io` from apt is used instead
of either.

### Phase 6 — Databases and local HTTPS (~180 MB)

```sh
./devsetup.sh --dry-run --yes --phase 6
```

| Tool | Size | Tier | Note |
|---|---|---|---|
| PostgreSQL client | 5 MB | 2 | `psql` |
| redis-cli | 10 MB | 2 | |
| pgcli | 15 MB | 2 | `psql` with autocomplete |
| mkcert | 5 MB | 2 | trusted `https://localhost` |
| NSS tools | 3 MB | 2 | lets Chrome trust mkcert |
| TablePlus | 150 MB | 2 | database GUI (macOS/Windows) |

### Phase 7 — Editors and apps (~3 GB)

```sh
./devsetup.sh --dry-run --yes --phase 7
```

| App | Size | Tier | Note |
|---|---|---|---|
| Google Chrome | 250 MB | 1 | |
| VS Code | 350 MB | 1 | |
| Warp | 150 MB | 1 | macOS terminal |
| Raycast | 100 MB | 1 | launcher, clipboard history (macOS) |
| IntelliJ IDEA CE | 1200 MB | 2 | Java and Kotlin |
| iTerm2 | 50 MB | 2 | macOS |
| Obsidian | 200 MB | 3 | architecture notes |
| Postman | 250 MB | 3 | API testing |
| Stats | 15 MB | 3 | menu bar system monitor (macOS) |
| Rectangle | 15 MB | 3 | window snapping (macOS; no catalog equivalent on Windows) |
| AltTab | 10 MB | 3 | window switcher (macOS; built into Windows) |
| DBeaver CE | 400 MB | 3 | universal database GUI (Linux/Windows; TablePlus covers macOS) |
| Ulauncher | 20 MB | 3 | keyboard launcher (Linux; Raycast covers macOS) |
| mas | 5 MB | 3 | Mac App Store CLI (macOS) |
| SwiftLint | 20 MB | 3 | Swift linting (macOS) |
| xcbeautify | 5 MB | 3 | readable `xcodebuild` output (macOS) |

The catalog does not force one tool per task across operating systems. Where the
best choice differs, one capability key resolves to the native pick: Homebrew's
current Go and AWS CLI v2 on macOS, the official Go and AWS CLI snaps on Linux,
DBeaver on Linux/Windows, TablePlus on macOS, Ulauncher on Linux and Raycast on
macOS. Windows skips Warp, Raycast and iTerm2; the catalog does not install
PowerToys or Windows Terminal in their place.

### Phase 8 — Local AI models (~7.5 GB, preset `ai` only)

```sh
./devsetup.sh --dry-run --yes --phase 8 --preset ai
```

| Item | Size |
|---|---|
| Ollama | 500 MB |
| Qwen2.5 Coder 7B | 4.7 GB |
| Llama 3.2 3B | 2 GB |
| nomic-embed-text | 274 MB |

### Phase 9 — Workspace and shell profile

```sh
./devsetup.sh --dry-run --yes --phase 9
```

| Item | Tier | What it does |
|---|---|---|
| Workspace folders | req | `~/developer/{personal,work,open-source,data-stack,ai-experiments,automation,playground}` |
| Local data stack | 2 | Postgres 16, MySQL 8, MariaDB 11, Redis 7, Chroma |
| Shell profile | req | PATH, prompt, aliases, `c`, `datastack` |
| Snapshot | 3 | Brewfile / winget JSON for rebuilding elsewhere |

The data stack uses ports 5432, 3306, 3307, 6379 and 8000, all bound to **127.0.0.1**
so they are not reachable from the network, all with health checks and named volumes.

### Phase 10 — Finishing touches

```sh
./devsetup.sh --dry-run --yes --phase 10
```

| Item | Tier | What it does |
|---|---|---|
| Trust the local CA | 2 | `mkcert -install` |
| macOS tweaks | 3 | see the revert table below |
| Cleanup | 3 | clears package caches and old temp files |

### Phase 11 — Custom tools

```sh
./devsetup.sh --dry-run --yes --phase 11 --preset full
```

Empty until you add something with `--add`/`-Add`. New items land here by
default, with tier `3` and `multiple_versions: false`.

---

## Presets

| Preset | Phases included | Download | Who it is for |
|---|---|---|---|
| `starter` | everything tagged tier 1 + required | ~1.4 GB | first machine, web or backend work |
| `standard` | + tier 2 | ~3.7 GB | day-to-day senior developer |
| `full` | + tier 3 | ~8.2 GB | maximum toolchain, no local models |
| `ai` | + tier 4 | ~15.7 GB | local language models |
| `custom` | required items only | — | you want to pick everything |

---

## Command reference

| Task | macOS / Linux | Windows |
|---|---|---|
| Guided setup | `./quick-dev-setup.sh` | `.\devsetup.ps1` |
| Compatibility entrypoint | `./devsetup.sh` | — |
| Rehearse | `--dry-run` | `-DryRun` |
| Inventory | `--audit` | `-Audit` |
| Update installed tools | `--update` | `-Update` |
| Refresh catalog versions | `--self-update` | `-SelfUpdate` |
| Pin a runtime | `--pin lang.python=3.12` | `-Pin lang.python=3.12` (comma-separate several) |
| Add another runtime version | `--extra lang.python=3.12` | `-Extra lang.python=3.12` |
| Add a catalog item | `--add tree` | `-Add tree` |
| Progress | `--status` | `-Status` |
| Re-check done phases | `--verify` | `-Verify` |
| One phase | `--phase 3` | `-Phase 3` |
| Only some capabilities | `--items shell.tree,shell.ripgrep` | `-Items shell.tree,shell.ripgrep` |
| Print removal commands | `--revert-plan` | `-RevertPlan` |
| Choose a preset | `--preset standard` | `-Preset standard` |
| Project check | `--project .` | `-Project .` |
| Save profile | `--export <file>` | `-Export <file>` |
| Apply profile | `--import <file>` | `-Import <file>` |
| Validate the catalog | `--selfcheck` | — |
| Version | `--version` | — |
| Forget progress | `--reset` | `-Reset` |
| No prompts | `-y` / `--yes` | `-Yes` |
| Help | `--help` | `-Help` |

Exit codes: `0` done · `1` something failed to install · `3` prerequisites missing ·
`4` a project's requirements are missing (from `--project`). The exit code is real:
a run with failures exits non-zero, so `./quick-dev-setup.sh --project && make dev` behaves.

Useful combinations:

```sh
./devsetup.sh --dry-run --preset ai        # see the AI plan, install nothing
./devsetup.sh --phase 3                    # just JavaScript tooling today
./devsetup.sh --import team-profile.tsv    # match the rest of the team
./devsetup.sh --yes --preset standard      # unattended, in a bootstrap script
./devsetup.sh --dry-run --yes --items shell.tree,shell.ripgrep
./devsetup.sh --phase 1 --yes --items shell.tree,shell.ripgrep
```

`--yes` answers devsetup's own prompts: it uses the preset as-is and skips the
install confirmation. It does **not** type a `sudo` password. An elevation
prompt still waits for you at the terminal, and an unattended run fails rather
than guessing.

On Windows the equivalent rehearsal and install are:

```powershell
.\devsetup.ps1 -DryRun -Yes -Phase 1 -Items shell.ripgrep,shell.fd
.\devsetup.ps1 -Phase 1 -Yes -Items shell.ripgrep,shell.fd
```

`--phase` runs Phase 0 first (CLT, Rosetta, Homebrew). Use `--phase 0` to run
only the preflight and status. On a machine with no terminal attached it
refuses unless `--yes` is also given, so a pipeline cannot silently skip the
confirmation.

---

## Removing what devsetup installed

`devsetup` never uninstalls anything. If you need to undo a test run, ask it for
the exact commands:

```sh
./devsetup.sh --revert-plan
```

The plan is read-only. It asks the package manager (`brew list`, `apt`, `snap`,
`npm ls -g`) whether a package is really installed, so a tool that merely exists
on the machine — Apple's `/usr/bin/jq`, for example — is not listed. Script
installers and GUI apps are left for you to remove deliberately.

It is guidance, not a transactional rollback. It does not remove the shell profile
block, global Git settings, apt repositories, the SSH key, macOS `defaults` or the
workspace. Those manual steps, and the full revert notes, are in
[docs/CHANGES.md](docs/CHANGES.md#reverting-is-guidance-not-a-rollback). The
step-by-step guide, including per-platform package removal commands, is
[docs/UNINSTALL.md](docs/UNINSTALL.md).

On Windows the same plan is printed, with `winget uninstall` commands:

```powershell
.\devsetup.ps1 -RevertPlan
```

It reads the install history devsetup recorded in
`$env:LOCALAPPDATA\devsetup\state`; with no history it warns, then lists
packages that `winget list` reports as installed. Nothing is uninstalled.

State and logs can be cleared independently:

```sh
rm -rf ~/.local/state/devsetup     # progress, logs and the saved profile
```

```powershell
Remove-Item -Recurse -Force "$env:LOCALAPPDATA\devsetup"
```

That does not remove a single package.

---

## Moving a setup to another machine

`--export` writes a profile listing every capability and whether you took it:

```
# devsetup profile v1
# os	macOS
# preset	standard
# created	2026-11-03 17:04:11
# ver	1.0.1
capability	selected
shell.starship	1
lang.node	1
app.warp	0
```

The keys are capability names, not package names, so a Mac profile applies to Windows and Linux directly. `app.warp` simply shows as unavailable there.

```sh
./devsetup.sh --export ~/dotfiles/devsetup.tsv
./devsetup.sh --import ~/dotfiles/devsetup.tsv
```

Half the value is the team case: commit the profile next to the repo, and onboarding is one command.

---

## Checking a project

```sh
cd ~/work/some-repo
./devsetup.sh --project
```

```
  What this project needs   .
  Node project detected (package.json)
  Docker Compose file found
  Git repository

  ok lang.node
  ok ops.orbstack
  .. lang.python  missing
```

Read-only. It recognises `package.json`, `pyproject.toml`, `.nvmrc`, `.python-version`, `Dockerfile`, compose files and `.git`.

---

## After the script: manual steps

### All platforms

```sh
gh auth login                                  # HTTPS, browser
cat ~/.ssh/id_ed25519.pub                      # paste into GitHub → Settings → SSH keys
cd ~/developer/data-stack && docker compose up -d
```

Test the setup:

```sh
git clone git@github.com:<you>/<something>.git
node -v      # latest LTS, installed by fnm
python3 -V   # latest stable, installed by uv
```

### macOS

1. Open **OrbStack** once so it starts its daemon.
2. If Phase 10 ran `mkcert -install`, approve the certificate in Keychain when prompted.
3. First launch of anything downloaded by `brew` may show a Gatekeeper prompt — allow it.
4. VS Code extensions:

```sh
code --install-extension ms-python.python
code --install-extension dbaeumer.vscode-eslint
code --install-extension esbenp.prettier-vscode
code --install-extension bradlc.vscode-tailwindcss
code --install-extension eamodio.gitlens
```

### Windows

1. Start **Docker Desktop** once and accept the WSL2 backend prompt.
2. Allow the `mkcert` certificate when Windows asks.
3. Some `winget` packages raise a UAC prompt; that is normal.
4. `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` if scripts stay blocked after the first run.

### Linux

1. Log out and back in if Docker was installed (group membership).
2. `sudo systemctl enable --now docker`.

### Database connection details

| Engine | Host | Port | User | Password | Database |
|---|---|---|---|---|---|
| PostgreSQL | localhost | 5432 | `dev_user` | `dev_password` | `dev_database` |
| MySQL | localhost | 3306 | `root` | `root_password` | `dev_db` |
| MariaDB | localhost | 3307 | `root` | `root_password` | `maria_db` |
| Redis | localhost | 6379 | — | — | — |
| Chroma | localhost | 8000 | — | — | — |

### macOS tweaks in Phase 10, and how to undo them

| Setting | Value | Revert |
|---|---|---|
| Key repeat | fast (`KeyRepeat 2`, `InitialKeyRepeat 15`) | `defaults delete NSGlobalDomain KeyRepeat; defaults delete NSGlobalDomain InitialKeyRepeat` |
| Finder shows hidden files | on | `defaults write com.apple.finder AppleShowAllFiles -bool false; killall Finder` |
| Screenshots to `~/Desktop` | explicit | `defaults delete com.apple.screencapture location` |
| Dock autohides | on | `defaults write com.apple.dock autohide -bool false; killall Dock` |

Nothing here changes unless you tick it.

---

## Troubleshooting

### "Xcode Command Line Tools dialog keeps appearing" (macOS)

The script waits for the dialog and continues on its own. If you closed it, run `xcode-select --install` manually and start the script again.

### "brew: command not found" right after install (macOS)

Apple Silicon uses `/opt/homebrew`, Intel uses `/usr/local`. The script resolves the prefix itself; your open terminal does not. Open a new terminal, or `eval "$(/opt/homebrew/bin/brew shellenv)"`.

### "fnm: command not found"

A new terminal is needed, or `source ~/.zshrc`. The script also has to run `fnm env` for the *current* shell, which it does before Phase 4.

### `pyenv install` fails

Only relevant if you selected it. Install the build libraries: `brew install openssl readline sqlite3 xz zlib tcl-tk` (macOS) or `sudo apt install build-essential libssl-dev zlib1g-dev libreadline-dev zlib1g-dev libsqlite3-dev`. In practice, prefer `uv python install` — it downloads a prebuilt interpreter and skips compiling entirely.

### "Docker daemon not running"

macOS: open OrbStack or Docker Desktop once. Linux: `sudo systemctl start docker`. Windows: start Docker Desktop and wait for the whale icon to stop animating.

### Port 5432 already in use

A local Postgres is running (`brew services list` / `sudo systemctl status postgresql`). Either stop it or change the port mapping in `~/developer/data-stack/docker-compose.yml`.

### "cannot be opened because the developer cannot be verified" (macOS)

`xattr -dr com.apple.quarantine /Applications/<App>.app`, or allow it in System Settings → Privacy & Security.

### winget exits with `-1978335189`

That is "already installed". The script treats it as success.

### A phase is marked DONE but a tool is missing

`./devsetup.sh --verify` re-checks every done phase and re-queues the ones that no longer match reality.

### Everything is broken, start over

`./devsetup.sh --reset` clears progress only. It never uninstalls anything.

### Where are the logs

`~/.local/state/devsetup/setup-<timestamp>-<pid>.log` — `%LOCALAPPDATA%\devsetup` on Windows.

---

## Verification checklist

After the run:

- [ ] `./quick-dev-setup.sh --audit` shows nothing missing that you wanted
- [ ] `source ~/.zshrc` works with no errors
- [ ] `node -v` → latest LTS (installed by fnm)
- [ ] `python3 -V` → latest stable (installed by uv with `--default`)
- [ ] `java -version` → latest LTS (or your pinned major)
- [ ] `git config --global user.email` returns your address
- [ ] `gh auth status` shows you logged in
- [ ] SSH key added to GitHub, `ssh -T git@github.com` greets you
- [ ] `docker ps` works
- [ ] `cd ~/developer/data-stack && docker compose up -d` starts five containers
- [ ] `claude --version`, `codex --version`, `opencode --version` (if selected)
- [ ] `ollama list` shows your models (preset `ai` only)

---

## Testing and CI

Test coverage is tracked in CI rather than copied into this page, so the
documentation cannot drift from the jobs that actually run. Open the
[CI workflow](https://github.com/sngcailabs-oss/quick-dev-setup/actions/workflows/ci.yml)
for the current result of every job.

| Job | Runner | What it covers |
|---|---|---|
| `lint` | Ubuntu | `bash -n`, shellcheck and actionlint |
| `test-linux` | Ubuntu | `tools/selftest.sh` and `tools/check-parity.sh` (catalog.json check) |
| `test-macos` | macOS | `tools/selftest.sh` and `tools/check-parity.sh` (catalog.json check) |
| `test-windows` (`pwsh`, `powershell`) | Windows | `tools/selftest.ps1` under PowerShell 7 and Windows PowerShell 5.1 |
| `analyze-windows` | Windows | PSScriptAnalyzer on `devsetup.ps1` and `tools/selftest.ps1` |
| `install-linux` | Ubuntu | real `apt` install and revert of `tree` + `ripgrep` through devsetup |
| `install-macos` | macOS | real Homebrew install and revert of `tree` + `ripgrep` |
| `install-windows` | Windows | real `winget` install and uninstall of `ripgrep` + `fd` |
| `docs` | Ubuntu | relative markdown links and a current generated catalog |

The 1.0.1 release records its macOS self-test result in [CHANGELOG.md](CHANGELOG.md). WSL is a manual checklist, not a CI target: see
[docs/PLATFORMS.md](docs/PLATFORMS.md). The Xcode GUI dialog, the Rosetta install
and a passworded `sudo` prompt still need a human at the keyboard.

Before relying on it on a real machine:

```sh
./devsetup.sh --dry-run --yes && ./devsetup.sh --audit
```

```powershell
.\devsetup.ps1 -DryRun -Yes; .\devsetup.ps1 -Audit
```

If a package ID or a check expression is wrong, the symptom is a clean, named failure in the summary — not a half-installed machine.

---

## Verify on your own machine

Both harnesses run in a throwaway home and state directory. They do not touch
your dotfiles, your saved progress, or your installed packages, and they install
nothing.

**macOS and Linux**

```sh
./tools/selftest.sh
```

On a Mac this also checks the Homebrew resolver (a cask and a formula appear in
the dry run, and `apt`/`snap` never do), whether the Xcode Command Line Tools are
present, and whether Rosetta is installed on Apple Silicon.

**Windows**

```powershell
.\tools\selftest.ps1
```

Checks the script parses, that every preset dry-runs without writing state, that
the profile block is idempotent, that `-Import` actually changes selections, that
the catalog is complete, and that `-Project` returns the right exit code.

To exercise the Windows harness without a Windows machine, `pwsh` runs on Linux:

```sh
curl -fsSL -o pwsh.tar.gz https://github.com/PowerShell/PowerShell/releases/download/v7.4.6/powershell-7.4.6-linux-x64.tar.gz
mkdir -p pwsh && tar -xzf pwsh.tar.gz -C pwsh && chmod +x pwsh/pwsh
./pwsh/pwsh -NoProfile -File tools/selftest.ps1
```

That only smoke-tests the harness on a non-Windows host. It does not validate
Windows behaviour: winget package IDs, profile paths and Windows-only probes need a
run on Windows itself, under PowerShell 5.1 and 7.

---

## Moving over from the old Ubuntu scripts

`ubuntu-setup-interactive-k3.sh` and its `-fixed` variant still work. They are left untouched.

What changed in moving to `devsetup.sh`:

| Old | New | Why |
|---|---|---|
| Raw-mode arrow-key TUI | Numeric checklist | Identical on macOS, Linux, SSH and PowerShell; testable by piping stdin |
| Per-OS item arrays | `catalog.json` + resolvers | Behaviour cannot drift between platforms |
| `sed -i` on the state file | grep + rewrite | BSD `sed` needs `-i ''`; GNU rejects it |
| `~/developer/...` per script | Capability keys | A profile written on one OS applies on the others |
| `-y` = install everything | `-y` = use the chosen preset | Safer default for a first run |
| No dry run | `--dry-run` | Rehearse before touching the machine |
| `zshrc` overwritten | Managed block | Your existing config survives |
| Phase 10 config | Phases 2 and 9 | Identity and SSH exist before you need to clone |

Everything from the old script that was worth keeping — the data stack, delta as the pager, the `c` navigation helper, the presets by tier — is still here.

---

## Project files

| File | What it is |
|---|---|
| [README.md](README.md) | what the project is, quick start, commands |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | repository layout and how the pieces fit together |
| [docs/FAQ.md](docs/FAQ.md) | common questions and short answers |
| [docs/PLATFORMS.md](docs/PLATFORMS.md) | platform support matrix and the WSL manual checklist |
| [CONTRIBUTING.md](CONTRIBUTING.md) | how to add a tool or a phase, house rules |
| [CHANGELOG.md](CHANGELOG.md) | what changed in each release |
| [SECURITY.md](SECURITY.md) | threat model and how to report an issue |
| [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md) | community expectations |
| [GOVERNANCE.md](GOVERNANCE.md) | who decides what, and how |
| [MAINTAINERS.md](MAINTAINERS.md) | who maintains the project |
| [SUPPORT.md](SUPPORT.md) | where to ask for help and what to expect |
| [ROADMAP.md](ROADMAP.md) | what is being worked on now, next and later |
| [AUTHORS](AUTHORS), [CONTRIBUTORS](CONTRIBUTORS) | who wrote and maintains it |
| `tools/selftest.sh`, `tools/selftest.ps1` | the test harnesses |
| `tools/check-parity.sh` | catalog.json schema check |
| [docs/catalog.md](docs/catalog.md) | every capability and the package each OS uses |
| [docs/installers.md](docs/installers.md) | every installer, its type and its SECURITY.md disposition |
| `tools/gen-catalog.sh` | regenerates the catalog reference |
| `tools/audit-installers.py` | regenerates the installer inventory and checks it is current |
| `tools/test-release-workflow.sh`, `tools/test-catalog-schema.sh` | release-gate and catalog-fixture checks |

Released under the [Apache License, Version 2.0](LICENSE). See [NOTICE](NOTICE)
for attribution details.
