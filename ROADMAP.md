# Roadmap

What we intend to work on, roughly in order. This is a direction, not a promise:
there are no dates, and priorities change when users report something that matters
more. The authoritative list of what is being worked on is the
[issue tracker](https://github.com/sngcailabs-oss/quick-dev-setup/issues); the rules
for how items get accepted are in [GOVERNANCE.md](GOVERNANCE.md).

## Now

The launch baseline: a stranger can clone, run, and trust the result.

- **v1.0.0, the first public release.** Clean clone, working entrypoint, hermetic
  tests, no personal data in the history or the code.
- **Keep it running on real machines.** Homebrew, apt and winget drift; every
  package id and check that breaks gets fixed, and the weekly CI run is what tells us.
- **Platform bug fixes from early users**, starting with the reports we can
  reproduce on macOS, Debian/Ubuntu and Windows.
- **Catalog accuracy.** Wrong package ids, tools that moved packages, tools that
  should be in the catalog and are not.
- **Documentation that answers real questions.** Troubleshooting entries for
  failures people actually hit, an FAQ, and a platform support matrix that matches
  CI.
- **Supply chain honesty.** Every vendor installer either pinned or explicitly
  documented as unpinnable, with checksums where the vendor provides them.

## Next

After the launch stabilises. These are the things users have asked for most.

- **Distribution that is not "clone the repo":** a Homebrew tap, a winget manifest,
  and checksummed release downloads. No `curl | bash` as the only path.
- **Machine-readable output:** `--json` for `--audit` and `--dry-run`, so the tool
  can be scripted and used in CI.
- **Safer rollback:** uninstall and revert automation that prints exactly what it
  will do, plus a documented manual uninstall path for each platform.
- **A real test suite:** bats for the Bash engine, Pester for PowerShell, with the
  existing selftest kept as the end-to-end check. This probably means splitting
  `lib/common.sh` into smaller units.
- **Profile schema versioning**, so an exported profile from an older version still
  imports.
- **Documentation and discoverability:** a `docs/` site, man page, shell
  completions, and a short recorded demo.

## Later

Worth doing, not yet designed.

- **Interoperability with Nix and mise:** detect and respect an existing setup
  rather than replacing it, and document the boundary.
- **WSL parity checks** beyond the manual checklist, when CI can run them honestly.
- **i18n** for the interactive screens, starting with the language the first
  volunteers can review.
- **Signed installers and notarised macOS builds**, if the project gets the
  accounts and the budget.
- **Team or plugin catalogs**, so an organisation can keep its own item list without
  forking the tool.

## Not planned

Saying no is part of a roadmap.

- Renaming the `devsetup` command, the `DEVSETUP_*` environment variables or
  `~/.local/state/devsetup`. The compatibility cost is not worth it.
- Telemetry, analytics or any phone-home behaviour. The tool runs offline by design.
- Uninstalling tools the user installed, or editing dotfiles outside the marked
  block.
- A GUI, or a hosted service.
- Supporting every Linux distribution. Debian/Ubuntu is the promise; others are
  best-effort.

## How to influence this

Open an issue with the workflow you are trying to complete, not just the tool you
want added. A roadmap item with a real use case and someone willing to test it moves
up quickly. If you want to implement something on this page, say so in an issue
first — see [CONTRIBUTING.md](CONTRIBUTING.md) for how to claim it.
