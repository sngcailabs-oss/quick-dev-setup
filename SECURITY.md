# Security policy

## Supported versions

The latest tagged release receives fixes. This is a shell script, so "supported"
means: the current minor version. Older tags stay available and unchanged.

| Version | Supported |
|---|---|
| 1.0.x | yes |
| < 1.0 | no |

## Reporting a vulnerability

Please **do not open a public issue** for anything that could be exploited.

Use GitHub's private vulnerability reporting (Security → Report a vulnerability).
There is no email fallback, so the report never depends on an address that can
go stale. Include:

- what an attacker gains that they should not,
- the smallest reproduction you have,
- the affected platform and version (`devsetup.sh --version`).

You can expect an acknowledgement within a few days. This is a volunteer project;
please allow reasonable time before disclosure.

## Threat model

Read this before reporting, because the design intentionally runs code.

**In scope.** Anything that gives more privilege or more reach than a normal
install of the same tools would:

- Command injection from data the tool consumes — a profile file (`--import`), the
  state file, or a package identifier.
- Privilege escalation beyond what a package manager needs.
- Exfiltration: the script must never send machine data anywhere.
- Credential exposure: SSH keys, tokens, database passwords in logs.
- A remote installer fetched from a mutable location with no way to notice it
  changed.

**Out of scope.**

- "The script installs software." That is the product.
- Compromise of an upstream vendor's own infrastructure, beyond the mitigations
  below.
- Running the script with `--yes` on a machine you do not control.

## Mitigations already in place

| Risk | Mitigation |
|---|---|
| Running the whole thing as root | Refuses when `id -u` is 0; elevates only per-command |
| Unattended "yes" from a pipe | `confirm` fails closed when stdin is not a terminal and `--yes` was not passed |
| Mutable installer URLs | Repo-hosted installers resolve a **release tag** via the GitHub API and record it; the install fails loudly rather than falling back to a branch |
| Redirector URLs | `aka.ms` removed; Azure CLI installs through snap |
| Predictable temp files | `mktemp -d` for downloaded packages, removed on both paths |
| Broken apt state | A repository's `.list` is written only after its signing key downloads and is non-empty |
| Network-reachable databases | The local data stack binds to `127.0.0.1` |
| Dotfile damage | Managed blocks only, backup first, symlinks written through, unbalanced markers abort |
| Injection through data | Package ids are quoted everywhere and come from a static `case`; profile values are compared, never executed |
| Secrets in logs | The log records names, packages and URLs only; the private key is never read |

`--dry-run` prints every remote URL and every command it would run, so the whole
plan is reviewable before execution.

## What we will not do

- Run a background service.
- Add telemetry, analytics or update pings.
- Require an account, token or network call to audit an offline machine.
