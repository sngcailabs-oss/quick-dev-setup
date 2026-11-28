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
| Mutable installer URLs | Vendor installers come from release tags or commit SHAs, not branches. Tags can be moved by the upstream repository, so a tag is a stronger pin than a branch, not an immutable one. The vendor installers that cannot be pinned are listed below with a pinned artifact instead |
| Repo-hosted installers | Resolve a **release tag** via the GitHub API and record it; the install fails loudly rather than falling back to a branch. The lookup is trust on first use (see below) |
| A vendor script changing under a pin | A commit SHA does not move. A tag can be re-pointed upstream, and devsetup does not compare installer content against a stored hash, so a changed tag is not detected automatically; a release has to review the upstream change before it moves a pin |
| Corrupted direct download | The Chrome `.deb` is checked against the sha256 in Google's apt `Packages` index; an unreadable index or a mismatch fails closed. Both files come from `dl.google.com` over HTTPS, so this detects corruption and mismatches, not a substituted or compromised CDN (see below) |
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
| `jesseduffield/lazydocker` (`script-tag`) | lazydocker (Linux) | **Exception** — trust on first use: the latest release tag is looked up at install time and the installer is run from that tag. The tag is recorded in state; no hash is pinned. See below |
| npm globals: `pnpm`, `typescript`, `ts-node`, `@anthropic-ai/claude-code`, `@openai/codex`, `opencode-ai`, `@github/copilot` (`npm-g`) | Phase 4 tools | **Exception** — unpinned: `npm install -g <package>` takes the registry's current version. See below |
| Ollama tags: `qwen2.5-coder:7b`, `llama3.2`, `nomic-embed-text` (`ollama-model`) | Phase 8 models | **Exception** — mutable tags pulled at run time. See below |
| `uv python install --default` and `fnm install --lts` | Latest Python and Node.js LTS | **Exception** — the newest stable or LTS release is taken at run time. See below |
| `https://bun.sh/install` | Bun (Linux) | **Exception** — pinned artifact instead; see below |
| `https://fly.io/install.sh` | flyctl (Linux) | **Exception** — pinned artifact instead; see below |
| `https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb` | Chrome (Linux) | **Exception** — checksum verification instead; see below |
| `https://endoflife.date/api/*.json` | Version prompts and `--self-update` | Read-only version feed. It changes which version is offered, not the code that runs |

Manual entries (`https://github.com/1jehuang/jcode`,
`https://github.com/pyenv-win/pyenv-win`) are printed as instructions and never
fetched or executed.

### Exceptions: remote fetches that are not pinned

| Source | Why it is not pinned | What devsetup does instead |
|---|---|---|
| npm globals (`npm-g`) | `npm install -g <package>` installs the version the registry currently serves as `latest`. devsetup stores no version and no hash for these | npm checks each tarball against the integrity metadata the registry publishes. That does not protect against a malicious or hijacked publish. `--update` runs `npm install -g <package>@latest` |
| Ollama models (`ollama-model`) | `ollama pull` resolves a mutable tag, and a publisher can re-push a tag | The model is pulled by name; devsetup records neither a digest nor a version |
| lazydocker (`script-tag`) | The installer is fetched from the latest GitHub release at install time. Nothing pins that tag or the script's content | The tag used is written to the state file, so you can see which release you trusted. The first install trusts whatever release is latest at that moment |
| uv Python and fnm Node.js (`uv-py`, `fnm-node`) | `uv python install --default` and `fnm install --lts` take the newest stable or LTS build when the run happens | `--pin` selects a version line (for example `3.12`); the exact build still comes from upstream at install time |

For the npm, Ollama, lazydocker and runtime rows, `--dry-run` prints what each
step would run before anything executes. If you need a fixed version, install it
yourself and leave that item unticked.

### Notes on the pinned rows

The Chrome check catches a corrupted download and a mismatch between the `.deb`
and the metadata apt uses. Both files come from `dl.google.com` over HTTPS, and the
index is not signature-verified here, so the check does not defend against a
substituted or compromised Google CDN. Upgrades that go through Google's apt
repository are signature-verified by apt.

Tag pins are only as strong as the upstream repository's tag protection. A pinned
tag is not a content hash.

## What we will not do

- Run a background service.
- Add telemetry, analytics or update pings.
- Require an account, token or network call to audit an offline machine.
