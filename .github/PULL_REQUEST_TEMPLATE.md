## What this changes

<!-- One or two sentences. Link the issue if there is one. -->

## Why

<!-- The workflow this fixes, not the implementation. -->

## Platform coverage

- [ ] macOS
- [ ] Linux / WSL
- [ ] Windows
- [ ] Catalog only (no platform-specific code)

## Checks

- [ ] `./tools/selftest.sh` passes (macOS/Linux) or `.\tools\selftest.ps1` (Windows)
- [ ] `./tools/check-parity.sh` passes
- [ ] `shellcheck -S warning devsetup.sh devsetup-macos.sh devsetup-linux.sh lib/*.sh tools/*.sh` is clean
- [ ] New or changed behaviour has a test, or I explained why it cannot have one
- [ ] `setup-guide.md` updated if behaviour, a phase or a platform difference changed
- [ ] `CHANGELOG.md` updated under `Unreleased`

## If this adds or changes a tool

- [ ] `lib/common.sh` catalog line (capability, name, size, description, tier, check)
- [ ] `lib/common.sh` resolver for macOS **and** Linux (or `na|` with a reason)
- [ ] Installer added to `lib/platform-macos.sh` / `lib/platform-linux.sh` if the type is new
- [ ] `devsetup.ps1` catalog line and `$Script:WinMap` entry
- [ ] The check actually passes once the tool is installed, and fails before
- [ ] `DEVSETUP_OS_OVERRIDE=macos ./devsetup.sh --dry-run --yes --phase <N>` shows the right plan

## Notes for the reviewer

<!-- Anything surprising, deliberately left out, or worth checking twice. -->
