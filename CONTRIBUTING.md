# Contributing

Thanks for taking the time. This project is deliberately dependency-free: two
scripts and a few test tools. You can contribute with no toolchain beyond a shell.

By taking part — issues, pull requests, discussions — you agree to the
[Code of Conduct](CODE_OF_CONDUCT.md).

- [Ways to contribute](#ways-to-contribute)
- [Community, support and direction](#community-support-and-direction)
- [Before you start](#before-you-start)
- [Running the tests](#running-the-tests)
- [How the code fits together](#how-the-code-fits-together)
- [Recipe: add a tool](#recipe-add-a-tool)
- [Recipe: add a phase](#recipe-add-a-phase)
- [House rules](#house-rules)
- [Commits and pull requests](#commits-and-pull-requests)
- [What reviewers look for](#what-reviewers-look-for)
- [Licensing of contributions](#licensing-of-contributions)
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
`setup-<timestamp>-<pid>.log` path from the failed run. That is usually enough to find it.

**Labels mean something.** Issues labelled `good first issue` are scoped to one
file or one catalog entry and have their acceptance check written into the issue —
they are the best place to start. `help wanted` marks work a maintainer has agreed
to take but has no one assigned to. Platform problems carry `platform:macos`,
`platform:linux` or `platform:windows`; pick one you can actually test on. Claim an
issue with a short comment before you start so two people don't write the same
patch, and ask in the issue before doing a large change.

---

## Community, support and direction

| Document | Answers |
|---|---|
| [SUPPORT.md](SUPPORT.md) | Where to ask for help, and what response to expect |
| [ROADMAP.md](ROADMAP.md) | What is being worked on now, next and later |
| [GOVERNANCE.md](GOVERNANCE.md) | Who decides, and how a change gets approved |
| [MAINTAINERS.md](MAINTAINERS.md) | Who maintains the project |
| [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md) | How we treat each other, and how to report a problem |

Participation is best-effort: there is no support contract and no guaranteed
response time. See [SUPPORT.md](SUPPORT.md).

---

## Before you start

```sh
git clone https://github.com/sngcailabs-oss/quick-dev-setup.git
cd quick-dev-setup
chmod +x devsetup.sh devsetup-macos.sh devsetup-linux.sh lib/*.sh tools/*.sh
```

There is no build step. Edit, run, repeat.

---

## Running the tests

Everything runs in a throwaway home directory and installs nothing.

```sh
make test                  # every gate below, then the self-test
./tools/selftest.sh        # macOS and Linux
./tools/check-parity.sh    # validates catalog.json (schema, types, check grammar)
./tools/test-catalog-schema.sh      # catalog validator fixtures
./tools/test-release-workflow.sh    # release workflow gates
python3 -B tools/audit-installers.py --check   # docs/installers.md is current
```

```powershell
.\tools\selftest.ps1       # Windows
```

And the linter:

```sh
shellcheck -S warning devsetup.sh quick-dev-setup.sh devsetup-macos.sh devsetup-linux.sh lib/*.sh tools/*.sh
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

The short version is below. The complete file map, the data flow from
`catalog.json` to an install, and the module boundaries live in
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — read that before a change that
crosses more than one file.

```
catalog.json           single source: phases, items, checks, per-OS installers
lib/common.sh          JSON reader, checks, phase engine, state
lib/platform-macos.sh  macOS installers, CLT, Rosetta, Homebrew, profile block
lib/platform-linux.sh  Linux installers, apt, snap, repositories, profile block
```

Inside `lib/common.sh`:

```
catalog        catalog.json is read once into a compact table   (load_catalog_data)
resolver       how to install it on this OS                     (resolve)
check          how to tell whether it is already there          (check_item)
installer      one function per backend                         (install_capability)
phase engine   the screen, selection and skip memory            (run_phase)
state          progress in a flat key=value file                (set_state)
```

The important rule: **the catalog is data, the installers are code.** Phases,
items, checks and per-OS packages live in `catalog.json`; only the reusable
installer handlers live in the scripts. If you find yourself adding a second
copy of an item for Windows, stop — that is the drift this design prevents.

---

## Recipe: add a tool

Say you want to add `ripgrep`-like tool `foo`. One data edit, in this order.

**1. Add the item to `catalog.json`**, in the right phase:

```json
{
  "capability": "shell.foo",
  "name": "foo",
  "size_mb": 5,
  "description": "what it does, in plain words",
  "tier": "1",
  "check": "cmd:foo",
  "install": {
    "macos": { "type": "brew", "package": "foo" },
    "linux": { "type": "apt", "package": "foo" },
    "windows": { "type": "winget", "package": "Publisher.foo" }
  }
}
```

| Field | Meaning |
|---|---|
| capability | stable key, `area.tool`, never changes |
| name | what a human sees |
| size_mb | approximate MB, used for the totals |
| description | one plain sentence, no marketing |
| tier | `req` or `1`–`4` (see below) |
| check | how to prove it is installed |
| install | one resolver object per OS (`{"type":"na"}` if unavailable) |
| install.<os>.extras | optional array of extra packages/versions |
| version | optional: `latest`, `stable`/`lts`, `pin`, `source` |
| multiple_versions | optional; `true` enables extra package/version installs |

Tiers map to presets: `req` always, `1` starter, `2` standard, `3` full, `4` ai.

Available install types: `brew`, `brew-tap`, `cask`, `apt`, `snap`,
`snap-classic`, `script`, `script-tag`, `git-clone`, `npm-g`, `uv-py`,
`fnm-node`, `ollama-model`, `chrome`, `winget`, `builtin`, `manual`, `action`.
Use `{"type":"na"}` when the tool genuinely does not exist on that platform.

For a versioned runtime, add a `version` object and let `--self-update` refresh
it:

```json
"version": {
  "default": "lts",
  "latest": "27",
  "lts": "25",
  "stable": "25",
  "pin": true,
  "source": "eclipse-temurin"
}
```

**2. Add an installer** only if the type does not exist yet. Add it to
`lib/platform-macos.sh` or `lib/platform-linux.sh` (or `devsetup.ps1` for
Windows) and wire it into `install_capability`.

**3. Prove it.**

```sh
./tools/check-parity.sh          # validates catalog.json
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

1. Add a phase object with `id`, `title`, `outcome` and `items` to
   `catalog.json`.
2. Update the `seq 1 11` / `1..11` loops in `lib/common.sh` and
   `devsetup.ps1` if the phase count changes.
3. Run `make catalog` and `make test`.

Run `./devsetup.sh --selfcheck` and `./tools/check-parity.sh` afterwards. They
validate `catalog.json`; neither one compares `devsetup.ps1` with the Bash
scripts, so check the PowerShell side by hand. The deliberate differences are
listed in [docs/PLATFORMS.md](docs/PLATFORMS.md#known-differences-between-the-bash-and-powershell-implementations);
update that table when you add or change one. If the phase needs a
platform-specific step, add a matching arm to `platform_post_install` in each
`lib/platform-*.sh` rather than editing the shared engine.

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
- Add a user-visible entry under `## [Unreleased]` at the top of `CHANGELOG.md`.
  Create that section if it is missing. Maintainers move it into a version when
  they release.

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

## Licensing of contributions

Quick Dev Setup is released under the [Apache License, Version 2.0](LICENSE).
Contributions are Apache-2.0 licensed **inbound = outbound**: by opening a pull
request you agree that

- the contribution is your own work, or you have the right to submit it, and
- it is licensed to everyone under the same Apache License, Version 2.0 terms as
  the rest of the project, including the patent grant in Section 3.

There is no separate contributor licence agreement and no copyright assignment. If
your employer owns the work you do, make sure you have permission before you
contribute.

If a contribution adapts code from another project, say so in the pull request and
include that project's licence and attribution. We cannot merge code whose licence
is incompatible with the Apache License, Version 2.0, and we will not merge copied
code without attribution.

---

## Releasing

1. Update `CHANGELOG.md`. For a post-release version, move the `## [Unreleased]`
   entries into a new dated version section. `1.0.1` is the first public release,
   and its section is already written.
2. Bump `VERSION` in `lib/common.sh` and `$Script:Version` in `devsetup.ps1`.
3. `./tools/selftest.sh && ./tools/check-parity.sh && shellcheck -S warning devsetup.sh quick-dev-setup.sh devsetup-macos.sh devsetup-linux.sh lib/*.sh tools/*.sh`
4. Tag on `main`: `git tag -s v1.0.1 -m "v1.0.1" && git push origin v1.0.1`.
   Release tags are strict SemVer `vMAJOR.MINOR.PATCH` (no pre-release or build
   suffix) and must be signed. `v1.0.1` is the first public release (`v1.0.0` is
   reserved by GitHub after a deleted draft and cannot be recreated); later
   releases follow the same pattern with their own version.
5. The release workflow (`.github/workflows/release.yml`) runs on the tag and
   refuses to publish unless every gate holds:
   - the tag exists and resolves to a commit that is an ancestor of `main`;
   - the tag name matches the strict SemVer pattern above;
   - a `ci.yml` run for exactly that commit finished successfully;
   - `git verify-tag` accepts the tag.
   It then builds `quick-dev-setup-<tag>.tar.gz` and a `.sha256` checksum with
   `git archive`, attests build provenance for the archive, and uses the
   `CHANGELOG.md` section read from the tag as the release body. Users can still
   clone or pin a tag.

### Verifying the tag signature

Sign release tags with `git tag -s`. The runner accepts either kind of signature;
set one of these repository variables, never both (choosing SSH format makes git
ignore GPG keys):

- `RELEASE_GPG_PUBLIC_KEY`: the ASCII-armored GPG public key used for signing.
- `RELEASE_ALLOWED_SIGNERS`: an `ssh-keygen -Y sign` allowed-signers line, for a
  maintainer who signs with their SSH key.

For SSH signing locally:

```sh
git config gpg.format ssh
git config user.signingkey ~/.ssh/id_ed25519.pub
git tag -s v1.0.2 -m "v1.0.2"
```

`RELEASE_ALLOWED_SIGNERS` holds lines in the allowed-signers format, one per
signing key. The principal must match the tagger email:

```
<your-github-email> ssh-ed25519 AAAA... your-key-comment
```

Both variables are public material; the private key never goes to CI.
See [git's SSH signature documentation](https://git-scm.com/docs/gitformat-signature#_ssh_signature).

### Unsigned-tag exception

Signature verification fails closed. The only bypass is the repository variable
`RELEASE_ALLOW_UNSIGNED_TAG` set to exactly `true`; the run then logs
`::warning::tag <tag> is unsigned and RELEASE_ALLOW_UNSIGNED_TAG=true`. Use it
only for a documented exception, such as the first launch before a maintainer
signing key exists, and unset it immediately afterwards. No other value enables
the bypass.

A `workflow_dispatch` run for an existing tag passes the same gates: a
nonexistent, malformed, non-ancestor or unsigned tag is rejected, and re-running
a release does not skip the checks. `tools/test-release-workflow.sh` asserts that
these gates stay in the workflow and is run with the other lint checks.
