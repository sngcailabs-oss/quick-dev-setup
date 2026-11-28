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
- [ ] `shellcheck -S warning devsetup.sh quick-dev-setup.sh devsetup-macos.sh devsetup-linux.sh lib/*.sh tools/*.sh` is clean
- [ ] New or changed behaviour has a test, or I explained why it cannot have one
- [ ] `setup-guide.md` updated if behaviour, a phase or a platform difference changed
- [ ] `CHANGELOG.md` has an entry under `## [Unreleased]` (create the section at the top if it is missing)

## If this adds or changes a tool

- [ ] `catalog.json` item (capability, name, size, description, tier, check)
- [ ] `catalog.json` `install` objects for macOS, Linux **and** Windows (or `na`)
- [ ] Installer added to the platform file or `devsetup.ps1` if the type is new
- [ ] The check actually passes once the tool is installed, and fails before
- [ ] `DEVSETUP_OS_OVERRIDE=macos ./devsetup.sh --dry-run --yes --phase <N>` shows the right plan

## Notes for the reviewer

<!-- Anything surprising, deliberately left out, or worth checking twice. -->
