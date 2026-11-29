# FAQ

Short answers to the questions people ask before running Quick Dev Setup. The
[README][readme] has the overview, the [setup guide][guide] has the detail,
[PLATFORMS.md][platforms] covers what runs where, and the
[change manifest][changes] lists every file, service, privilege and revert step.

## Is it safe to run on a machine I already use?

Yes, within its stated limits. It detects what is already installed and skips it,
never uninstalls or downgrades anything, and writes a timestamped backup before
editing your shell profile. Shell-profile edits happen only inside
`# >>> devsetup >>>` markers. Global Git settings (`user.name`, `user.email`) are
set directly with `git config --global`, along with the delta pager settings
(including `merge.conflictStyle zdiff3`) and Git LFS filters when those items are
selected, with no marked block and no backup.
Start with `--dry-run --yes` or `--audit` to see exactly what it would do.

## Does it need `sudo`?

Not for the run itself. It refuses to run as root and elevates per command only
where a package manager requires it: Homebrew on macOS, `apt`/`snap` on Linux
and WSL. It never opens a root shell and keeps no background sudo ticket. Vendor
installers clear the cached ticket, so a later `apt` step may ask again.
`--yes` answers the script's own prompts; it does not type a password for you.

## Can I run it more than once?

Yes. It is selective, idempotent and resumable. Progress is saved under
`~/.local/state/devsetup`, so a second run continues where the first stopped and
does not reinstall what is already there. `--verify` re-checks completed phases
and re-queues anything that no longer matches reality.

## What does it change on my machine?

It creates progress, logs and profiles under `~/.local/state/devsetup`, a
workspace under `~/developer/`, and a local database compose file when those
items are selected. It edits your shell profile in a managed block, with a
backup, and sets your global Git name and email directly with
`git config --global`, plus delta pager settings and Git LFS filters when those
items are selected. It sends no telemetry. See
[what it guarantees][guarantees].

The complete per-area contract, including privileges, network access, backups and
revert steps, is [docs/CHANGES.md][changes]. Read it before the first real run.

## Which platforms are supported?

macOS, Debian/Ubuntu Linux, WSL2 on Ubuntu, and Windows 10/11 with `winget`. The
full matrix, including what is and is not covered by CI, is in
[PLATFORMS.md][platforms].

## Does it support WSL?

Yes. Run the Linux entrypoint inside the WSL distribution. WSL is a documented
manual checklist rather than a CI target; see
[the WSL checklist][wsl].

## Do I have to install everything?

No. A preset only sets the starting ticks; you can change every item in every
phase. `starter`, `standard`, `full` and `ai` differ in download size, and
`custom` starts from nothing. `--items shell.tree,shell.ripgrep` runs an explicit
list.

## How do I remove what it installed?

There is no automatic uninstall. `--revert-plan` prints the removal commands the
package manager owns, so you can review them before running anything. Tools you
installed yourself are not attributed to Quick Dev Setup.

It is guidance, not a transactional rollback. It does not remove the shell profile
block, global Git settings, apt repositories, the SSH key, macOS `defaults` or the
workspace. Those steps, and every other revert note, are in the
[change manifest][changes]. The step-by-step exit guide is
[UNINSTALL.md][uninstall].

## How do I move the same setup to another machine?

`--export` writes a portable profile; `--import` applies it on the other machine.
Because the profile is keyed by OS-neutral capability names, a profile written on
macOS applies on Linux or Windows, and each platform resolves its own package.

## Why is the command called `devsetup`?

`devsetup` is the established command name and `DEVSETUP_*` names the state
directory and environment variables. A fresh clone has no installed binary, so
run `./quick-dev-setup.sh` from the repository root; `./devsetup.sh` remains as
a compatibility dispatcher. Renaming the command is not part of the 1.0
release.

## How do I add a tool to the catalog?

Add the item to `catalog.json` in the right phase, give it per-OS installers, run
`make catalog`, then `make test`. [ARCHITECTURE.md][adding] lists the exact
steps, and [CONTRIBUTING.md][contributing] has the review rules.

## Does it replace Homebrew, apt, winget, Nix or mise?

No. It drives the package manager the machine already has and does not replace
it. Nix and mise solve different problems: Nix is a declarative system model, and
mise pins runtimes per project. See [how it compares][compares].

## How do I report a bug or a security issue?

Use [GitHub issues](https://github.com/sngcailabs-oss/quick-dev-setup/issues) for
bugs and feature requests. For vulnerabilities, use GitHub's private
vulnerability reporting (Security → Report a vulnerability); see
[SECURITY.md][security]. Please do not open a public issue for a security
problem.

[readme]: ../README.md
[guide]: ../setup-guide.md
[platforms]: PLATFORMS.md
[guarantees]: ../README.md#what-it-guarantees
[changes]: CHANGES.md
[uninstall]: UNINSTALL.md
[wsl]: PLATFORMS.md#wsl-manual-checklist
[adding]: ARCHITECTURE.md#adding-a-capability
[contributing]: ../CONTRIBUTING.md
[compares]: ../README.md#how-it-compares
[security]: ../SECURITY.md
