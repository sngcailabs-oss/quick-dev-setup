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
| Mutable installer URLs | Vendor installers come from release tags or commit SHAs, not branches; the three that cannot be pinned are listed below with a pinned artifact instead |
| Repo-hosted installers | Resolve a **release tag** via the GitHub API and record it; the install fails loudly rather than falling back to a branch |
| A vendor script changing under a pin | A tag or commit is immutable: changed script content means a changed URL, which a release has to make deliberately |
| Unverified direct download | The Chrome `.deb` is checked against the sha256 in Google's apt `Packages` index; an unreadable index or a mismatch fails closed |
| Redirector URLs | `aka.ms` removed; Azure CLI installs through snap |
| Predictable temp files | `mktemp -d` for downloaded packages, removed on both paths |
| Broken apt state | A repository's `.list` is written only after its signing key downloads and is non-empty |
| Network-reachable databases | The local data stack binds to `127.0.0.1` |
| Dotfile damage | Managed blocks only, backup first, symlinks written through, unbalanced markers abort |
| Injection through data | Package ids are quoted everywhere and come from a static `case`; profile values are compared, never executed |
| Secrets in logs | The log records names, packages and URLs only; the private key is never read |

`--dry-run` prints every remote URL and every command it would run, so the whole
plan is reviewable before execution.

## Vendor installers and downloaded artifacts

Pins travel with the release: `--update` reinstalls the pinned version until a
new devsetup release moves the pin. Every remote URL devsetup fetches is listed
here with its disposition.

| URL or source | Used by | Disposition |
|---|---|---|
| `https://raw.githubusercontent.com/starship/starship/v1.27.0/install/install.sh` | Starship (Linux) | Pinned to tag `v1.27.0`; the installer is also passed `--version v1.27.0` |
| `https://github.com/astral-sh/uv/releases/download/0.13.10/uv-installer.sh` | uv (Linux) | Pinned release asset (tag `0.13.10`) |
| `https://raw.githubusercontent.com/Schniz/fnm/v1.39.0/.ci/install.sh` | fnm (Linux) | Pinned to tag `v1.39.0`; also passed `--release v1.39.0` |
| `https://raw.githubusercontent.com/rust-lang/rustup/1.29.3/rustup-init.sh` | Rust (macOS, Linux) | Pinned to tag `1.29.3`; toolchains still come from rustup's signed release channel |
| `https://raw.githubusercontent.com/ollama/ollama/v0.40.19/scripts/install.sh` | Ollama (Linux) | Pinned to tag `v0.40.19`; also passed `OLLAMA_VERSION=0.40.19` |
| `https://github.com/jenv/jenv.git` | jenv (Linux) | Cloned with `--branch 0.6.0` from the catalog's `#0.6.0` fragment |
| `https://raw.githubusercontent.com/Homebrew/install/e09ddecb4d4f4a3e776c00c62e010276133d1eed/install.sh` | Homebrew bootstrap (macOS) | Pinned by commit; refreshed with each release |
| `jesseduffield/lazydocker` (`script-tag`) | lazydocker (Linux) | Release tag resolved from the GitHub API and recorded in state; no branch fallback |
| `https://bun.sh/install` | Bun (Linux) | **Exception** — pinned artifact instead; see below |
| `https://fly.io/install.sh` | flyctl (Linux) | **Exception** — pinned artifact instead; see below |
| `https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb` | Chrome (Linux) | **Exception** — checksum verification instead; see below |

Manual entries (`https://github.com/1jehuang/jcode`,
`https://github.com/pyenv-win/pyenv-win`) are printed as instructions and never
fetched or executed.

### Exceptions: vendor installers that cannot be pinned

| Installer | Why the script cannot be pinned | What is pinned instead |
|---|---|---|
| `https://bun.sh/install` | Bun serves the installer from its website; the release tags do not contain the script | The first argument is the release tag `bun-v1.4.5`, so the downloaded runtime is a fixed release |
| `https://fly.io/install.sh` | fly.io serves the installer itself; no copy exists at a `flyctl` tag | The version argument is `v0.5.19`; the asset URL for that version comes from `api.fly.io` |
| `https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb` | Google publishes only the `_current_` file name; there is no per-version URL | The `.deb` sha256 must match an entry for `google-chrome-stable` in `https://dl.google.com/linux/chrome/deb/dists/stable/main/binary-amd64/Packages`; the install stops if the index cannot be read or the digest differs |

The Chrome check catches a corrupted or substituted download and a mismatch
between the `.deb` and the metadata apt uses. The index is fetched over HTTPS
from Google and is not signature-verified here, so it does not defend against a
compromised Google CDN; upgrades that go through Google's apt repository are
signature-verified by apt.

## What we will not do

- Run a background service.
- Add telemetry, analytics or update pings.
- Require an account, token or network call to audit an offline machine.
