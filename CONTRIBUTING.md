# Contributing

Thanks for taking the time. This project is deliberately dependency-free: two
scripts and a few test tools. You can contribute with no toolchain beyond a shell.

- [Ways to contribute](#ways-to-contribute)
- [Before you start](#before-you-start)
- [Running the tests](#running-the-tests)
- [How the code fits together](#how-the-code-fits-together)
- [Recipe: add a tool](#recipe-add-a-tool)
- [Recipe: add a phase](#recipe-add-a-phase)
- [House rules](#house-rules)
- [Commits and pull requests](#commits-and-pull-requests)
- [What reviewers look for](#what-reviewers-look-for)
- [Releasing](#releasing)

---

## Ways to contribute

Good first issues, roughly in order of effort:

| Contribution | Where |
|---|---|
| A wrong package id or check expression for your platform | the catalog |
| A tool that should exist but is missing | catalog + resolver |
| A platform gap (a tool marked unavailable that actually exists) | resolver |
| Troubleshooting entry for a failure you hit | `setup-guide.md` |
| A test for a behaviour that is currently only assumed | `tools/` |

If you are reporting a bug, please include the output of `--audit` and the
`setup-<timestamp>.log` path from the failed run. That is usually enough to find it.

---

## Before you start

```sh
git clone https://github.com/OWNER/devsetup.git
cd devsetup
chmod +x devsetup.sh devsetup-macos.sh devsetup-linux.sh lib/*.sh tools/*.sh
```

There is no build step. Edit, run, repeat.

---

## Running the tests

Everything runs in a throwaway home directory and installs nothing.

```sh
./tools/selftest.sh        # macOS and Linux
./tools/check-parity.sh    # catalog keys must match across all three platforms
```

```powershell
.\tools\selftest.ps1       # Windows
```

And the linter:

```sh
shellcheck -S warning devsetup.sh devsetup-macos.sh devsetup-linux.sh lib/*.sh tools/*.sh
```

Optionally, exercise the other platform's resolver from your machine:

```sh
DEVSETUP_OS_OVERRIDE=macos ./devsetup.sh --dry-run --yes --phase 5
```

That prints the Homebrew plan on a Linux box. It only works with `--dry-run`, on
purpose.

**A pull request that changes behaviour without a test is likely to be asked for
one.** The harnesses exist precisely because the interesting failures here are
invisible: a check expression that can never pass, a flag that silently installs
during a dry run, a dotfile block that duplicates itself.

---

## How the code fits together

```
lib/common.sh          catalog, resolver tables, checks, phase engine, state
lib/platform-macos.sh  macOS installers, CLT, Rosetta, Homebrew, profile block
lib/platform-linux.sh  Linux installers, apt, snap, repositories, profile block
```

Inside `lib/common.sh`:

```
catalog        what to install, as OS-neutral capability keys   (load_catalog)
resolver       how to install it on this OS                     (resolve)
check          how to tell whether it is already there          (check_item)
installer      one function per backend                         (install_capability)
phase engine   the screen, selection and skip memory            (run_phase)
state          progress in a flat key=value file                (set_state)
```

The important rule: **the catalog is shared, the resolver is per-OS.** The
capability keys and both resolver tables live in `lib/common.sh` so they cannot
drift; only the installers and platform behaviour live in `lib/platform-*.sh`.
If you find yourself adding a second copy of an item for another platform, stop
— that is the drift this design exists to prevent.

---

## Recipe: add a tool

Say you want to add `ripgrep`-like tool `foo`. Four edits, in this order.

**1. The catalog** (`lib/common.sh`, `load_catalog`). One line, in the right phase:

```bash
add_item "shell.foo" "foo" 5 "what it does, in plain words" 1 "cmd:foo"
```

| Field | Meaning |
|---|---|
| capability | stable key, `area.tool`, never changes |
| name | what a human sees |
| size | approximate MB, used for the totals |
| description | one plain sentence, no marketing |
| tier | `req` or `1`–`4` (see below) |
| check | how to prove it is installed |

Tiers map to presets: `req` always, `1` starter, `2` standard, `3` full, `4` ai.

**2. The resolver** for macOS and for Linux. Both tables are in `lib/common.sh`,
so the keys stay side by side:

```bash
# resolve_macos
shell.foo) printf 'brew|foo|' ;;

# resolve_linux
shell.foo) printf 'apt|foo|' ;;
```

If the package needs an installer that does not exist yet, add `install_foo` to
`lib/platform-macos.sh` or `lib/platform-linux.sh` and wire it into
`install_capability` in `lib/common.sh`.

Format is `type|package|extra`. Available types: `brew`, `brew-tap`, `cask`,
`apt`, `snap`, `snap-classic`, `script`, `script-tag`, `git-clone`, `npm-g`,
`uv-py`, `fnm-node`, `ollama-model`, `chrome`, `manual`, `action`. Use `na|` when
the tool genuinely does not exist on that platform.

**3. The Windows catalog and map** (`devsetup.ps1`). Same capability key, same
tier, Windows package id:

```powershell
Add-Item 'shell.foo' 'foo' 5 'what it does, in plain words' 1 'cmd:foo'
# and in $Script:WinMap
'shell.foo' = @('winget','Publisher.foo')
```

**4. Prove it.**

```sh
./tools/check-parity.sh          # keys must match on both sides
./tools/selftest.sh
./tools/gen-catalog.sh > docs/catalog.md   # or: make catalog
DEVSETUP_OS_OVERRIDE=macos ./devsetup.sh --dry-run --yes --phase <N>
./devsetup.sh --audit | grep foo
```

`docs/catalog.md` is the human-readable matrix of every capability and the
package each OS uses. It is generated, so update it with `make catalog` rather
than editing it, and commit the result with the catalog change. CI fails if the
page is stale.

### Choosing a check

The check is the source of truth. If it cannot pass, the item will be offered
forever and `--audit` will lie. Common forms:

| Check | Use when |
|---|---|
| `cmd:foo` | the binary is on `PATH` under that name |
| `cmd:foo|bar` | the binary is named differently per platform (`bat`/`batcat`) |
| `any:cmd:foo\|app:C:\...` | Windows: accept either the command or a GUI install path |
| `pkg:` | the package manager should report it |
| `file:/path` or `app:/Applications/X.app` | it installs no binary on `PATH` |
| `marker:~/.zshrc` | the item is "this block is present" |
| `node:lts`, `py:latest`, `java:lts`, `model:qwen2.5-coder` | managed runtimes |
| `never` | actions that cannot be probed (cleanup) |

If the tool needs a check that does not exist, add a branch to `check_item`
*before* adding the tool, so the failure is loud rather than silent.

---

## Recipe: add a phase

A phase is a numbered screen. The number is stored in the state file, so phases
are append-only: adding phase 11 is fine, renumbering existing ones is not.

1. `load_catalog` in `lib/common.sh` — a new `case` arm with the items.
2. `phase_title` and `phase_outcome` — the heading and the one-line promise.
3. `run_phase` dispatch — `for p in $(seq 1 10)` becomes `seq 1 11`.
4. `show_status`, `cmd_audit`, `cmd_health`, `verify_state_integrity`,
   `cmd_export`, `build_update_list` — each has a `seq 1 10` that must match.
5. `devsetup.ps1` — `Get-PhaseTitle`, `Get-PhaseOutcome`, `Get-Catalog`, and the
   same `1..10` loops.

Run `./devsetup.sh --selfcheck` and `./tools/check-parity.sh` afterwards; they
catch most of the missed spots. If the phase needs a platform-specific step,
add a matching arm to `platform_post_install` in each `lib/platform-*.sh`
rather than editing the shared engine.

---

## House rules

**Bash**

- Target bash 3.2. No `mapfile`, no `declare -A`, no `${var,,}`, no `${var^^}`,
  no fractional `read -t`, no `readlink -f`. macOS ships 3.2 and always will.
- Never write a bare `cond && action`. `[[ ]]` returns 1 when false, and the
  script runs under `set -e`, so an unguarded failure kills the run. Write
  `if cond; then action; fi`.
- Quote everything that came from outside: package names, state values, paths.
  Word splitting is the only real injection surface in this codebase.
- Never call `sed -i`. Use the `set_state` helper or `awk`, because BSD sed
  needs `-i ''` and GNU sed rejects it.
- `--dry-run` must not write anything, including state. Guard new writes with
  the `DRY_RUN` check that `phase_set` uses.

**PowerShell**

- Target 5.1: no ternary, no `??`, no `Join-Path` with three arguments.
- Keep `devsetup.ps1` pure ASCII. Windows PowerShell 5.1 reads BOM-less files as
  ANSI, and a stray em dash becomes mojibake.
- Every `Set-*`/`Remove-*` must respect `$Script:DryRun`.

**Both**

- Idempotency is not optional: if the check passes, the install path must never run.
- A new action must return failure when it did not do the thing. "It printed OK"
  is not success; `check_item` decides.
- Descriptions are read by beginners. "ghost text from your history", not
  "history-based completion provider".

---

## Commits and pull requests

- One logical change per commit. `Add shell.yq to phase 1` beats
  `updates`.
- Imperative mood in the subject, under ~72 characters.
- Say **why** in the body when the change is not obvious. `Fixes #12` is enough
  for a bug.
- Keep the diff focused. Unrelated reformatting makes a small fix unreviewable.
- If you change behaviour, update `setup-guide.md` in the same PR. Docs drifting
  from code is the most common review comment here.

---

## What reviewers look for

1. Does the check actually prove the thing is installed on *this* platform?
2. Is it idempotent — will a second run do nothing?
3. Does the dry run stay inert?
4. Are both implementations updated, with the same capability key and tier?
5. Does it still work on bash 3.2 (macOS) and PowerShell 5.1 (Windows)?
6. Is the description something a beginner understands?
7. Would a failure be visible, or would it silently half-configure a machine?

---

## Releasing

1. Update `CHANGELOG.md` (move `Unreleased` into a version).
2. Bump `VERSION` in `lib/common.sh` and `$Script:Version` in `devsetup.ps1`.
3. `./tools/selftest.sh && ./tools/check-parity.sh && shellcheck -S warning devsetup.sh devsetup-macos.sh devsetup-linux.sh lib/*.sh tools/*.sh`
4. Tag: `git tag -a v1.1.0 -m "v1.1.0" && git push --tags`.
5. Attach nothing: the scripts are the release. Users clone or pin a tag.
