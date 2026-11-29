# Architecture

How Quick Dev Setup is put together, and where to change what. If you only want
to run it, start with the [README][readme] and the [setup guide][guide]; this
page is for people changing the code.

## Repository layout

```
quick-dev-setup/
├── quick-dev-setup.sh      public entrypoint
├── devsetup.sh             compatibility dispatcher
├── devsetup-macos.sh       macOS entrypoint
├── devsetup-linux.sh       Linux / WSL entrypoint
├── devsetup.ps1            Windows 10/11 entrypoint (PowerShell 5.1+)
├── catalog.json            single source: phases, items, checks, per-OS installers
├── lib/
│   ├── common.sh           JSON reader, phases, UI, state, presets (shared)
│   ├── platform-macos.sh   CLT, Rosetta, Homebrew, keg-only tools
│   └── platform-linux.sh   apt, snap, repositories, sudo
├── docs/
│   ├── ARCHITECTURE.md     this file
│   ├── FAQ.md              common questions
│   ├── PLATFORMS.md        support matrix and WSL checklist
│   ├── catalog.md          per-OS capability reference (generated)
│   ├── installers.md       installer inventory and security dispositions (generated)
│   ├── CHANGES.md          what a run changes on your machine
│   └── demo.cast           terminal recording used by the README
├── tools/
│   ├── selftest.sh         test harness for macOS and Linux
│   ├── selftest.ps1        test harness for Windows
│   ├── check-parity.sh     validates catalog.json
│   ├── test-catalog-schema.sh  catalog validator fixtures
│   ├── test-release-workflow.sh release workflow gates
│   ├── audit-installers.py generates and checks docs/installers.md
│   └── gen-catalog.sh      regenerates docs/catalog.md
├── setup-guide.md          the detailed guide
├── CHANGELOG.md            release notes
└── README.md               overview and quick start
```

## Entrypoints

Both Unix entrypoints are thin. `quick-dev-setup.sh` is the public name; it execs
`devsetup.sh`, which keeps working as the compatibility dispatcher. The dispatcher
picks an implementation from `uname` (or from `DEVSETUP_OS_OVERRIDE` when a test
needs to force one) and execs it with the original arguments:

```
quick-dev-setup.sh  →  devsetup.sh  →  devsetup-macos.sh
                                   ↘  devsetup-linux.sh
```

`devsetup.ps1` is a separate implementation for Windows, but it reads the same
`catalog.json` and uses the same phase numbers, capability keys, state format and
profile format. There is no fork of the item data.

## Shared engine and platform layer

The Bash side is split into three files:

- `lib/common.sh` holds the parts that must behave identically everywhere: the
  catalog reader, phase model, checklist UI, state, presets, profiles, audit,
  project checks and output helpers.
- `lib/platform-macos.sh` contains only the macOS differences: Command Line
  Tools, Rosetta 2, Homebrew, keg-only tools and macOS-specific checks.
- `lib/platform-linux.sh` contains only the Linux differences: `apt`, `snap`
  repositories, signing keys and `sudo`.

Every screen, phase and state key is shared. A capability key such as
`lang.node` names **what** is needed; each platform resolver decides **how** to
install it. That is why an exported profile is portable across macOS, Linux and
Windows. Item data is shared through `catalog.json`, but the installer code for
each platform is still kept in step by hand and reviewed as such.

## Catalog

`catalog.json` is the single source of truth for phases, items, tiers, checks,
sizes, version pins and the per-OS installers. Both the Bash and PowerShell
implementations read it.

- `tools/check-parity.sh` validates `catalog.json`: the schema, unique capability
  keys, tiers, install entries and version objects, plus an installer-type
  allow-list, per-type required fields and the check grammar. It does not compare
  the Bash and PowerShell implementations; that comparison is still a review step.
  The intentional divergences are listed in
  [PLATFORMS.md](PLATFORMS.md#known-differences-between-the-bash-and-powershell-implementations).
  `tools/test-catalog-schema.sh` exercises it with 15 fixtures, including inputs
  that must be rejected.
- `tools/gen-catalog.sh` renders `docs/catalog.md` from the catalog. The file is
  generated, never hand-edited; CI fails if it is stale.
- `tools/audit-installers.py` renders `docs/installers.md` from the catalog and
  fails if any installer lacks a SECURITY.md disposition.
- `--self-update` refreshes the `latest` / `stable` / `lts` values from upstream
  release feeds without touching installed tools. They are the fallback for
  Python and Node.js, which resolve the newest release at install time.

## State, edits and outputs

Progress, logs and exported profiles live under `~/.local/state/devsetup`
(`%LOCALAPPDATA%\devsetup` on Windows). The script creates a workspace under
`~/developer/` and a local database compose file when those items are selected.

Edits to your shell profile are always written with a timestamped backup and
only inside `# >>> devsetup >>>` markers. Your global Git identity
(`user.name`, `user.email`) is written directly with `git config --global`; so
are the delta pager settings (including `merge.conflictStyle zdiff3`) when delta
is selected and no pager is set, and the Git LFS filters when Git LFS is
selected. These have no marked block and no
backup. Nothing is uninstalled or downgraded, and a dry run persists nothing.
The [README][readme] has the full list of guarantees.

## Tests and CI

`tools/selftest.sh` (macOS/Linux) and `tools/selftest.ps1` (Windows) run in a
throwaway home and state directory, so they touch no real configuration and
install nothing. `tools/check-parity.sh` validates `catalog.json`. The docs job
checks relative links and that the generated catalog reference is current.

The CI jobs and their runners are listed in the [setup guide][guide-ci] and in
the [CI workflow][ci]. WSL is covered by a manual checklist in
[PLATFORMS.md][platforms], not by CI.

## Adding a capability

1. Add or edit the item in `catalog.json` in the right phase.
2. Add `install.macos`, `install.linux` and `install.windows`; use
   `{"type": "na"}` when the tool genuinely does not exist on a platform.
3. Run `make catalog` and then `make test`.
4. For a versioned runtime, add a `version` object with `source`, `latest`,
   `stable`/`lts` and `pin`. Python and Node.js resolve the newest release at
   install time; the catalog values are the offline fallback.

[CONTRIBUTING.md][contributing] has the review and house rules.

[readme]: ../README.md
[guide]: ../setup-guide.md
[guide-ci]: ../setup-guide.md#testing-and-ci
[ci]: ../.github/workflows/ci.yml
[platforms]: PLATFORMS.md
[contributing]: ../CONTRIBUTING.md
