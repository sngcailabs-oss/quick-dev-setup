# Support

Quick Dev Setup is maintained by volunteers. There is **no service-level
agreement**: no guaranteed response time, no guaranteed fix, and no commercial
support. We do try to answer, and a good report gets a much faster answer.

## Read this first

Most problems are already documented:

1. [setup-guide.md](setup-guide.md) — what each phase does, platform differences,
   known failures and how to fix them.
2. `./devsetup.sh --audit` — what the tool thinks you have, and what is missing.
   Include this output in any report.
3. The run log, printed as `setup-<timestamp>-<pid>.log` when something fails.
4. `./devsetup.sh --dry-run --yes` — show the plan without changing anything.
5. Existing [issues](https://github.com/sngcailabs-oss/quick-dev-setup/issues) —
   search before opening a new one.

## Where to ask

| You need | Where | What to expect |
|---|---|---|
| A bug: the tool did the wrong thing | [Open a bug report](https://github.com/sngcailabs-oss/quick-dev-setup/issues/new/choose) | Triage when a maintainer is available; best effort |
| A feature or a new tool in the catalog | [Open a feature request](https://github.com/sngcailabs-oss/quick-dev-setup/issues/new/choose) | Discussed against [ROADMAP.md](ROADMAP.md); not every request is accepted |
| A question: "how do I…", "is this normal?" | GitHub Discussions — the Discussions tab of [the repository](https://github.com/sngcailabs-oss/quick-dev-setup) | Community answers; maintainers read it when they can |
| A security vulnerability | [SECURITY.md](SECURITY.md) — private report only | See the policy for timelines |
| Harassment or unacceptable behaviour | [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md) — private report only | See the policy |

Do not open a public issue for a security vulnerability or a conduct report.

## What to include in a bug report

- Your OS and version, and whether it is WSL.
- The `devsetup` version (`./devsetup.sh --version`).
- The exact command you ran and the phase number.
- `./devsetup.sh --audit` output.
- The relevant part of `setup-<timestamp>-<pid>.log`.
- Whether the same command works with `--dry-run`.

**Redact before you paste.** Remove usernames, hostnames, local paths, private
repository names, tokens and passwords from logs, screenshots and command output.
SECURITY.md's ["Secrets in logs" row](SECURITY.md#mitigations-already-in-place)
states what the log records and what it never reads.

Never paste secrets, tokens or private repository URLs into an issue.

## Supported versions and platforms

- The latest release is supported. Older tags are kept for pinning, but fixes land
  on `main` and in the next release. [SECURITY.md](SECURITY.md) says which versions
  get security fixes.
- macOS, Debian/Ubuntu Linux and Windows are the supported targets; WSL is supported
  as Linux. Other distributions may work but are not tested — see
  [ROADMAP.md](ROADMAP.md).
- The Bash scripts target bash 3.2 (the macOS system shell). The PowerShell script
  targets Windows PowerShell 5.1.

## What we cannot help with

- Your employer's machine policy, MDM profile, proxy or internal package mirror.
- Proprietary or internal tooling that is not in the catalog.
- Undoing changes the tool did not make.
- Recovering data; the tool never uninstalls or deletes user files, but it also does
  not back anything up.

For a reviewed per-platform exit path, including the packages, profile block, Git
settings and state directory a run can leave behind, see
[docs/UNINSTALL.md](docs/UNINSTALL.md).

## Contributing a fix

If you can fix it yourself, that is the fastest route: see
[CONTRIBUTING.md](CONTRIBUTING.md). Issues labelled `good first issue` are a good
starting point, and a pull request that includes the failing case as a test is the
easiest thing to merge.
