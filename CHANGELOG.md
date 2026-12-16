# Changelog

All notable changes to this project are documented here.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and
this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- SSH-signed release tags: set `RELEASE_ALLOWED_SIGNERS` and the workflow verifies
  a `git tag -s` signature made with an SSH key, so a maintainer without a GPG
  key no longer needs the unsigned-tag exception. GPG signing through
  `RELEASE_GPG_PUBLIC_KEY` still works.
- `docs/UNINSTALL.md`, a step-by-step exit guide: what `--revert-plan` prints,
  what it cannot undo, and the manual package, profile, Git, state and data-stack
  steps for macOS, Debian/Ubuntu, WSL and Windows.
- `docs/PLATFORMS.md` now has a known-differences table for the Bash and PowerShell
  implementations: flags, package backends, GUI detection, profile, state,
  elevation, safety refusals, manual-only items and revert commands.

### Changed

- Relicensed from MIT to the Apache License, Version 2.0. Added a root `NOTICE`
  with attribution, SPDX/Apache headers to all scripts, and updated the README,
  CONTRIBUTING, AUTHORS and setup-guide license references. Versions released
  under MIT remain under MIT.

### Fixed

- `--audit` reported Google Chrome, VS Code and IntelliJ as missing on macOS even
  when they were installed, because the Bash `check_any_path()` split a check
  expression on whitespace as well as on `|`, shredding any path containing a
  space (`/Applications/Google Chrome.app`). The install step uses the same check,
  so a re-run also planned a reinstall of those apps. `check_any_cmd()` carried the
  same bug and is fixed with it; the PowerShell implementation already split
  correctly, so Windows was unaffected.

## [1.0.1] - 2026-11-29

First public release. This is the cross-platform rewrite under the Quick Dev Setup
name. The previous artefact was a set of one-shot Ubuntu scripts plus a monolithic
macOS guide; both remain in the parent repository and are untouched.

The release is `v1.0.1`, not `v1.0.0`: an earlier draft release used the `v1.0.0`
name and was deleted, and GitHub still reserves that tag name, so it cannot be
created again. Nothing was published under `v1.0.0`.

### Added

- `quick-dev-setup.sh`, the public entrypoint. It delegates to `devsetup.sh`,
  which stays as a compatibility dispatcher; the `devsetup` command and
  `DEVSETUP_*` names are unchanged.
- `-Items` parity for `devsetup.ps1`, plus a read-only `-DryRun -Export` and an
  explicit `-Phase 0` path.
- Every real run now records how it ended and the log file's name and full path
  when setup completes, the user quits, an item fails, or the run is interrupted,
  and prints both paths at the end. Log filenames include the process id so
  back-to-back runs do not share one file.
- Windows checks can now combine a PATH command and a GUI install path with
  `any:cmd:foo|app:C:\...`.
- The generated catalog now documents the real Windows check expression next to
  the bash one.
- `--pin cap=version` / `-Pin cap=version` to select a specific runtime, plus an
  interactive `Version [latest]:` prompt. Pins are saved in state and profiles.
- `lang.java` replaces `lang.java21`; Java now defaults to the latest LTS (25)
  and can be pinned to 21, 17, 27, etc.
- `catalog.json` is now the single source of truth for phases, capabilities,
  checks and per-OS installers. Both scripts read it.
- `jq` is bootstrapped at startup on macOS (Homebrew), Windows (`winget
  jqlang.jq`) and Linux/WSL (`apt` or `snap`) before the first catalog read.
  Read-only and dry-run commands fall back to `python3` rather than starting a
  system setup; `--help`, `--version` and `--reset` do not read the catalog.
- `--self-update` / `-SelfUpdate` refreshes the `latest` / `stable` / `lts`
  values in `catalog.json` from upstream release feeds.
- `--extra` / `-Extra` and an interactive prompt install additional Python,
  Node.js or Java versions alongside the default. `--audit` lists installed
  versions and `--update` shows installed vs latest/stable.
- `--add` / `-Add` searches the current OS package manager, shows matches, and
  prefills a new `catalog.json` item in Phase 11 (Custom tools). New items
  default to tier 3 and `multiple_versions: false`; use `--dry-run` to preview.
- `devsetup.sh` for macOS, Linux and WSL, and `devsetup.ps1` for Windows, sharing
  the same phase numbers, capability keys, state format and profile format.
- Eleven phases, from preflight through to a health report, grouped by what they
  let you do rather than by package manager.
- Five presets (`starter`, `standard`, `full`, `ai`, `custom`) backed by tiers on
  every item, so a first-time machine and a fully loaded one use the same UI.
- Numeric checklist: numbers add, `-3` removes, `all`/`none`/`skip`/`?`/`q`.
  Chosen over an arrow-key TUI so the same interaction works in zsh, bash, over
  SSH and in PowerShell, and so it can be tested by piping stdin.
- Update mode as a separate screen: lists only installed, upgradable tools,
  pre-ticks what it knows is outdated, and updates only what you select.
- `--audit` inventory, `--project` requirement check against a repo, portable
  profile `--export`/`--import`, `--selfcheck` catalog validation.
- `--dry-run` that changes nothing, including saved progress.
- `tools/selftest.sh` (macOS/Linux) and `tools/selftest.ps1` (Windows) harnesses
  that run in a throwaway home and install nothing.
- `tools/check-parity.sh` to validate `catalog.json`: schema, unique capability
  keys, tiers, install entries and version objects.
- Tag-pinned repo installers: a release tag is resolved and recorded, and update
  compares it, rather than tracking a moving branch.
- `devsetup-macos.sh` and `devsetup-linux.sh` entrypoints, with the shared engine
  in `lib/common.sh` and the OS-specific code in `lib/platform-macos.sh` and
  `lib/platform-linux.sh`. `devsetup.sh` remains as a dispatcher.
- `--items` / `--only` to install, audit or dry-run an explicit list of
  capability keys, e.g. `--items shell.tree,shell.ripgrep`.
- `--revert-plan`: a read-only list of the commands that would remove what the
  package manager says devsetup installed.
- CI includes real install and revert jobs (macOS and Linux for `tree` + `ripgrep`,
  Windows for `ripgrep` + `fd`).
- Per-OS tool choices instead of mirroring one package everywhere: current Go
  and AWS CLI v2 from the official snaps on Linux, Homebrew on macOS; Ulauncher
  on Linux and Raycast on macOS; DBeaver on Linux/Windows and TablePlus on macOS.
- macOS-specific extras at tier 3: Rectangle, AltTab, `mas`, SwiftLint and
  xcbeautify.
- `docs/catalog.md`, a generated per-OS reference matrix, plus
  `tools/gen-catalog.sh` and `make catalog` to keep it current. CI fails if the
  page is stale.
- `docs/ARCHITECTURE.md`, `docs/FAQ.md` and `docs/PLATFORMS.md`, and CI, release,
  license and platform badges in the README.
- Copy-pasteable dry-run commands for every phase in the setup guide.
- `docs/CHANGES.md`, the pre-run contract: every file, service, setting, privilege,
  download and backup a run can touch, and what `--revert-plan` does and does not
  undo. README, the setup guide, the FAQ and SUPPORT.md link to it.
- `docs/installers.md`, generated by `tools/audit-installers.py`: every installer,
  its type and the SECURITY.md row that documents where it comes from. CI fails if
  the page is stale or an installer has no documented disposition.
- `tools/test-catalog-schema.sh`: 15 fixtures for the catalog validator, including
  the inputs it must reject. The validator now enforces an installer-type
  allow-list, per-type required fields and the check expression grammar.
- `tools/test-release-workflow.sh`: asserts the release workflow gates (tag exists,
  strict SemVer, ancestor of `main`, successful CI run for the commit, signed tag).
- `make schema`, `make installers` and `make release-check`, all part of
  `make test` and CI.

### Changed

- Python and Node.js are requested by keyword instead of a hardcoded version:
  `py:latest` installs through `uv` with `--default`, and `node:lts` installs
  through `fnm`. Capability keys are now `lang.python` and `lang.node`;
  old profile keys (`lang.python312`, `lang.node22`, `lang.java21`) are
  migrated on import, keeping their old version as a pin.
- Project checks now read `.python-version`, `requires-python`, `.nvmrc` and
  `engines.node` instead of always asking for the latest runtime.
- Update detection now handles Python patch releases and Node LTS releases, and
  the Windows update screen now marks and preselects known updates.
- `--revert-plan` only lists tools recorded as installed by devsetup once install
  history exists; otherwise it warns that it cannot attribute older installs.
- `--yes` now means "use the chosen preset" instead of "install everything".
- The shell profile is edited inside `# >>> devsetup >>>` markers with a backup,
  instead of being rebuilt from scratch.
- Git identity and the SSH key moved into phase 2, so a repository can be cloned
  on day one rather than after the whole run.
- Progress, logs and profiles live under `~/.local/state/devsetup`.

### Fixed

These were found by review and by the test harnesses:

- A failed `apt-get update` is no longer silent. The run names each failing
  repository, warns that the indexes may be stale, records it in the log, and asks
  before continuing at a terminal. `--yes` keeps the old non-fatal behaviour;
  `DEVSETUP_REQUIRE_APT_FRESH=1` fails closed for unattended runs.
- Release publishing is now gated: the workflow refuses to run unless the tag
  exists, is strict SemVer, points at a commit that is an ancestor of `main`, has
  a successful `ci.yml` run for that exact commit, and passes `git verify-tag`.
  Signature verification fails closed; `RELEASE_ALLOW_UNSIGNED_TAG=true` is the
  only documented bypass and logs a warning. Release notes are read from the
  tag's `CHANGELOG.md`.

- Unpinned `lang.python` and `lang.node` installs now resolve the newest upstream
  stable/LTS release at install time. Before this, the `catalog.json` snapshot was
  substituted before the installer ran, so a new machine could get the
  release-time version. The snapshot is now only the offline fallback, and
  `--pin` still selects an exact version.
- The Bash update screen now detects outdated npm globals with
  `npm outdated -g`, so they are marked update-available as they already were on
  Windows.
- `SECURITY.md` now lists all five apt repositories (GitHub CLI, Kubernetes,
  HashiCorp, eza and Microsoft's Azure CLI repository), including the eza key
  served from a mutable `main` branch, and states that Azure CLI no longer comes
  from snap. A self-test fails when a repository URL or fingerprint in
  `lib/platform-linux.sh` is missing from the policy.
- A `--pin` value that is not a version (for example `lang.python=not-a-version`)
  is rejected before it can reach an installer or be saved, instead of failing
  later or persisting a typo.
- Read-only and dry-run commands on a host without `jq` no longer write Python
  bytecode caches into `$HOME`; the `python3` fallback runs with `-B`.
- An invalid `--phase` reports the valid range before the missing-terminal
  message, and early usage errors are now written to the run log.
- Log paths in the docs include the process id; the guarantee sections name the
  delta pager settings and Git LFS filters that are written to the global Git
  config; `setup-guide.md` matches the catalog on cleanup tier, `pyenv-win`,
  OrbStack and the Windows app substitutions.
- Bash read-only, dry-run, `--phase`, `--verify` and `--update` modes now
  bootstrap `jq` at startup instead of requiring it beforehand. If that install
  fails, they fall back to `python3`; a host with neither reader reports an
  actionable error.
- `--status` no longer claims stale phases were queued when it is read-only;
  `--verify` remains the command that re-checks and updates progress.
- An empty Phase 11 is shown as `EMPTY` instead of `PENDING`, so a finished
  setup no longer looks incomplete.
- Quitting a dry-run now says nothing was saved instead of “Progress saved”.
- Update cancel/quit paths and add/self-update runs now record a specific
  outcome instead of falling back to a generic “complete”.
- `--phase 0` is accepted again on Linux/macOS and runs the preflight.
- `lang.jenv` no longer clones into a hard-coded author home; it uses
  `~/.jenv`.
- Linux `--status` and the final failure scan now include Phase 11 and label
  Phase 0 as “Ready to install”.
- Windows refuses setup, `-Phase` and `-Import` when stdin is redirected and
  `-Yes` was not supplied, instead of accepting EOF as the defaults.
- `-Help` documents the full phase range (0-11), and `make test`/`make lint`
  on Windows fall back to Windows PowerShell 5.1 when `pwsh` is absent.
- The Java pin self-test accepts both `openjdk@21` and `openjdk-21-jdk`.
- Windows dry runs no longer fail on prerequisites that belong to the plan
  (`mkcert`, npm, uv, manual installs).
- `-DryRun`, `-Status`, `-Audit`, `-Project` and `-Help` no longer create the
  state directory, state file or log on Windows; `-DryRun -Reset` and
  `-DryRun -Export` write nothing.
- Windows installs refresh the process PATH after `winget`, `npm`, `uv` and
  `fnm`, so a tool installed in one phase is visible to the next phase and to
  the post-install check.
- Windows package IDs corrected for `tree` (built in), `DBeaver`, `lazydocker`,
  `k9s`, `flyctl` and PostgreSQL 18; `pyenv-win` is explicitly manual because
  it has no maintained winget package.
- GUI applications and database clients are detected by their real install
  paths instead of a non-existent command on `PATH` (`IntelliJ`, `Obsidian`,
  `Postman`, `TablePlus`, `DBeaver`, `psql`, `ollama`, `Docker Desktop`).
- Windows export is scope-aware again: a `starter` profile no longer asks for
  every tier 3/4 tool.
- `-Import` with a missing file exits 1, and `-Status` no longer prints the
  phase status twice.
- Linux/WSL: `--phase` without a terminal now exits 3 instead of blocking on a
  sudo password prompt; shell-profile detection checks `.zshrc`, `.bashrc` and
  `.bash_profile`.
- `ws.dirs` is detected from the workspace root, not from a data-stack file
  that a user may not have selected.
- Re-applying the managed block duplicated it, because the marker pattern was
  end-anchored differently from the line written.
- `--phase 3 --dry-run` performed a real install: dispatch flags were handled
  before `--dry-run` was parsed. Flags are now parsed completely before anything
  runs.
- `snap --classic` was dropped, so several snaps could never install.
- A dry run persisted the preset, and `--dry-run --reset` deleted the state file.
- Installing Node did not put it on `PATH` for the rest of the run, so every npm
  item failed on a fresh machine.
- Raising the preset did not re-open completed phases.
- Profile export wrote "selected" for items outside the preset, so a `starter`
  profile asked for ~16 GB on import.
- PowerShell `-Import` recorded overrides that nothing read.
- Checks that could never pass off-macOS (`/Applications` paths, `bat` vs
  `batcat`, `fd` vs `fdfind`).
- The local database stack published ports on all interfaces with fixed
  credentials.
- `--status` wrote state; exit codes were always 0; `--project` exited 0 when
  requirements were missing.
- No guard against running the entire script as root.
- `--dry-run` now creates no state directory, log or profile, and
  `--dry-run --export` writes nothing.
- A fresh Mac dry run no longer reports five false failures. npm and mkcert
  installers check the dry-run flag before their prerequisites.
- Phase 0's dry run shows the complete plan: Xcode CLT, Rosetta, Homebrew.
- `--yes` prints a phase header for every phase, and a phase outside the preset
  says "nothing in scope" instead of "already installed".
- Homebrew is no longer forced into `NONINTERACTIVE` mode, which made it use
  `sudo -n` and fail on a password-protected account. Download failures are
  detected, and the installed prefix is verified.
- Git is only treated as available when the Command Line Tools exist; checks no
  longer invoke Apple's `/usr/bin/git` shim and open the installer dialog.
- Rosetta is detected from the receipt or `oahd`, not by running an x86_64
  binary that can trigger the install prompt.
- `--yes` accepts `DEVSETUP_GIT_NAME` and `DEVSETUP_GIT_EMAIL`; otherwise the
  identity item is reported as needing input instead of failing the phase.
- Keg-only `openjdk@21` and `libpq` are added to `PATH`, and OpenJDK is
  registered with jenv when both are installed.
- zsh plugins are sourced, git-lfs filters and delta are configured, and Ollama
  is started before models are pulled.
- The shell profile respects `$SHELL` (`.zshrc`, `.bash_profile`, `.bashrc`).
- `--phase` refuses to run without `--yes` when no terminal is attached.
- `--selfcheck` validates duplicate keys, tiers, sizes and check kinds.
- `--revert-plan` only lists packages the package manager actually owns.

### Verified

- `tools/selftest.sh` on macOS 27 arm64: 172 passed, 0 failed, 7 skipped. The
  one extra skip is the Linux-only apt end-to-end case.
- `tools/check-parity.sh`: `catalog.json` is valid, with 88 capabilities across 11
  phases, 0 warnings. It checks the catalog schema, installer types, required
  fields and check grammar. It does not compare the Bash and PowerShell
  implementations.
- CI run [46297107902](https://github.com/sngcailabs-oss/quick-dev-setup/actions/runs/46297107902)
  is green on all ten jobs for the release commit `07df9c3`, the commit tag
  `v1.0.1` points to. That includes both self-test harnesses (PowerShell 7 and
  Windows PowerShell 5.1), the `apt`, Homebrew and `winget` install/revert jobs,
  `shellcheck` and `actionlint`, PSScriptAnalyzer, and the docs link check.
- The published release assets were checked locally: the `.sha256` matches the
  archive, the archive contains `VERSION="1.0.1"`, and
  `gh attestation verify quick-dev-setup-v1.0.1.tar.gz` exits 0.
- WSL is covered by a manual checklist, not by CI.

### Security

- Refuses to run as root; elevation is per-command.
- Confirmation fails closed when stdin is not a terminal and `--yes` was absent.
- apt repositories are written only after their signing key arrives.
- Chrome is downloaded into `mktemp -d` and checked against the sha256 in Google's
  apt index. That is a corruption and mismatch check, not protection against a
  compromised `dl.google.com`.
- The local data stack binds to `127.0.0.1`.
- Managed-block edits abort on an unbalanced marker pair and write through
  symlinks instead of replacing them.

[1.0.1]: https://github.com/sngcailabs-oss/quick-dev-setup/releases/tag/v1.0.1
[Unreleased]: https://github.com/sngcailabs-oss/quick-dev-setup/compare/v1.0.1...HEAD
