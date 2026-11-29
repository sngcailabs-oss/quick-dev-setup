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
| Sudo ticket kept alive | No background keep-alive. The preflight runs `sudo -v` once, each privileged command goes through `run_sudo`, and vendor installers drop the ticket first (see [Privilege and sudo](#privilege-and-sudo)) |
| Unattended "yes" from a pipe | `confirm` fails closed when stdin is not a terminal and `--yes` was not passed |
| Mutable installer URLs | Most vendor installers come from release tags or commit SHAs, not branches. Tags can be moved by the upstream repository, so a tag is a stronger pin than a branch, not an immutable one. Bun and flyctl are the exception: their installer scripts come from mutable URLs, and only the binary version is pinned (see [Exceptions](#exceptions-remote-fetches-that-are-not-pinned)) |
| Repo-hosted installers | Resolve a **release tag** via the GitHub API and record it; the install fails loudly rather than falling back to a branch. The lookup is trust on first use (see below) |
| A vendor script changing under a pin | A commit SHA does not move. A tag can be re-pointed upstream, and devsetup does not compare installer content against a stored hash, so a changed tag is not detected automatically; a release has to review the upstream change before it moves a pin |
| Corrupted direct download | The Chrome `.deb` is checked against the sha256 in Google's apt `Packages` index; an unreadable index or a mismatch fails closed. Both files come from `dl.google.com` over HTTPS, so this detects corruption and mismatches, not a substituted or compromised CDN (see below) |
| Third-party apt repositories | Five repositories are added on Debian and Ubuntu: GitHub CLI, Kubernetes, HashiCorp, eza and Microsoft's Azure CLI repository. Each one is written only after its signing key matches a pinned fingerprint. Azure CLI no longer goes through the `aka.ms` redirector or snap (see [Apt signing keys](#apt-signing-keys)) |
| Predictable temp files | `mktemp -d` for downloaded packages, removed on both paths |
| Broken apt state | A repository's `.list` is written only after its signing key downloads, is non-empty and has the pinned primary-key fingerprints (see [Apt signing keys](#apt-signing-keys)) |
| Network-reachable databases | The local data stack binds to `127.0.0.1` |
| Dotfile damage | Managed blocks only, backup first, symlinks written through, unbalanced markers abort |
| Injection through data | Package ids are quoted everywhere and come from a static `case`; profile values are compared, never executed |
| Secrets in logs | The log records names, packages and URLs only; the private key is never read |

`--dry-run` prints every remote URL and every command it would run, so the whole
plan is reviewable before execution.

## Privilege and sudo

devsetup does not run as root. It refuses when `id -u` is 0, and each command that
needs root runs through `sudo` by itself. On Linux, the preflight asks with
`sudo -v` when a package-manager step needs it, and stops if sudo needs a
password with no terminal attached. Later steps may ask again after a vendor
installer drops the ticket.

- There is no background keep-alive. An earlier version ran a loop that refreshed
  the sudo ticket for the whole run, which kept root available between phases. That
  loop is removed.
- The ticket lasts for sudo's own timeout (5 minutes by default on most systems). A
  later step that needs root after the ticket expires prompts again at the terminal.
  Without a terminal, that step fails and is reported as failed.
- devsetup drops the ticket (`sudo -k`) before each vendor installer runs, so a
  `curl | bash` installer cannot use a cached root ticket. Apt steps prompt again
  through `run_sudo` when they need root.

## Apt signing keys

Debian and Ubuntu installs add five third-party apt repositories: GitHub CLI,
Kubernetes, HashiCorp, eza and Microsoft's Azure CLI repository. For each one,
devsetup downloads the signing key over HTTPS to a temp file and reads its
primary-key fingerprints with
`gpg --show-keys --with-colons`. The key is installed to `/etc/apt/keyrings/` only
when that set matches the fingerprints pinned in `lib/platform-linux.sh`. The
`.list` file that makes apt use the repository is written after the check, so a
mismatch leaves apt unchanged.

- The installed keyring is made from the file that was checked. There is no second
  download between verification and install. An ASCII-armored key is converted to a
  binary keyring with `gpg --dearmor` before it is installed as
  `/etc/apt/keyrings/<name>.gpg`; if the conversion fails, that repository is
  skipped. A binary key is installed unchanged.
- A mismatch, or a key with an extra or missing primary key, skips that repository
  and logs an error. The other repositories still run.
- If `gpg` is not installed, no key is verified and no repository is added. On a
  minimal image, install `gnupg` first.
- The pins were read from the keys these URLs served on 2026-11-29. The GitHub CLI
  keyring has two primary keys (an older one and a rotated one), and both are
  pinned. The Kubernetes pin is for the v1.34 repository line in its URL. The v1.34
  key served on that date is byte-for-byte the v1.31 key, so its fingerprint did not
  change.
- The eza key URL points at the `main` branch of a raw GitHub URL, so the URL can
  change under us. The URL is not the pin: the downloaded key must still match the
  eza fingerprint, and any other key skips that repository instead of being
  trusted.
- The Azure CLI repository uses the running suite when Microsoft publishes it
  (`bookworm`, `bullseye`, `focal`, `jammy`, `noble`). For a newer suite Microsoft
  has not published yet, it falls back to Microsoft's own choice (`bookworm` on
  Debian, `jammy` on Ubuntu). The key fingerprint is pinned, so the fallback
  changes which package set is offered, not who signed it.
- A repository whose `.list` file already exists is not touched again. A machine
  set up by an earlier version keeps the Kubernetes v1.31 line and any keyring written
  before this change until those files are removed or updated by hand.
- A vendor key rotation makes that repository skip until a release reviews the
  rotation and moves the pin. That is intended: a rotated key is not trusted by
  default.

## Vendor installers and downloaded artifacts

Pins travel with the release: `--update` reinstalls the pinned vendor version
until a new devsetup release moves the pin. Python and Node.js are the
exception: without a `--pin` they take the newest upstream stable/LTS at install
time, and the `version.*` values in `catalog.json` are only the offline
fallback. Every remote URL devsetup fetches is listed here with its disposition.

| URL or source | Used by | Disposition |
|---|---|---|
| `https://raw.githubusercontent.com/starship/starship/v1.27.0/install/install.sh` | Starship (Linux) | Pinned to tag `v1.27.0`; the installer is also passed `--version v1.27.0` |
| `https://github.com/astral-sh/uv/releases/download/0.13.10/uv-installer.sh` | uv (Linux) | Pinned release asset (tag `0.13.10`) |
| `https://raw.githubusercontent.com/Schniz/fnm/v1.39.0/.ci/install.sh` | fnm (Linux) | Pinned to tag `v1.39.0`; also passed `--release v1.39.0` |
| `https://raw.githubusercontent.com/rust-lang/rustup/1.29.3/rustup-init.sh` | Rust (macOS, Linux) | Pinned to tag `1.29.3`; toolchains still come from rustup's signed release channel |
| `https://raw.githubusercontent.com/ollama/ollama/v0.40.19/scripts/install.sh` | Ollama (Linux) | Pinned to tag `v0.40.19`; also passed `OLLAMA_VERSION=0.40.19` |
| `https://github.com/jenv/jenv.git` | jenv (Linux) | Cloned with `--branch 0.6.0` from the catalog's `#0.6.0` fragment |
| `https://github.com/pyenv/pyenv.git` | pyenv (Linux) | Cloned with `--branch v2.8.15` from the catalog's `#v2.8.15` fragment |
| `https://raw.githubusercontent.com/Homebrew/install/e09ddecb4d4f4a3e776c00c62e010276133d1eed/install.sh` | Homebrew bootstrap (macOS) | Pinned by commit; refreshed with each release |
| `jesseduffield/lazydocker` (`script-tag`) | lazydocker (Linux) | **Exception** — trust on first use: the latest release tag is looked up at install time and the installer is run from that tag. The tag is recorded in state; no hash is pinned. See below |
| `https://api.github.com/repos/jesseduffield/lazydocker/releases/latest` and `https://raw.githubusercontent.com/jesseduffield/lazydocker/<tag>/scripts/install_update_linux.sh` | lazydocker (Linux), the `script-tag` lookup and fetch | **Exception** — the tag comes from the API at install time; the script is fetched from that tag and piped to `bash`. Same trust as the row above. See below |
| npm globals: `pnpm`, `typescript`, `ts-node`, `@anthropic-ai/claude-code`, `@openai/codex`, `opencode-ai`, `@github/copilot` (`npm-g`) | Phase 4 tools | **Exception** — unpinned: `npm install -g <package>` takes the registry's current version. See below |
| Ollama tags: `qwen2.5-coder:7b`, `llama3.2`, `nomic-embed-text` (`ollama-model`) | Phase 8 models | **Exception** — mutable tags pulled at run time. See below |
| `uv python install --default` and `fnm install --lts` | Latest Python and Node.js LTS | **Exception** — the newest stable or LTS release is taken at run time. See below |
| `brew tap 1jehuang/jcode` | jcode (macOS) | **Package-manager verification**: Homebrew clones the tap at its default branch and `brew install jcode` checks the artifact against the sha256 in the tap's formula or cask. The tap commit is not pinned |
| `https://bun.sh/install` | Bun (Linux) | **Exception** — the script is not pinned. It is passed `bun-v1.4.5` as its version argument; see [Exceptions](#exceptions-remote-fetches-that-are-not-pinned) |
| `https://fly.io/install.sh` | flyctl (Linux) | **Exception** — the script is not pinned. It is passed `v0.5.19` as its version argument; see [Exceptions](#exceptions-remote-fetches-that-are-not-pinned) |
| `https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb` | Chrome (Linux) | **Exception** — checksum verification instead; see below |
| `https://dl.google.com/linux/chrome/deb/dists/stable/main` | Chrome `.deb` checksum index (Linux) | Read to obtain the sha256 for the `_current_` `.deb`. The index is not signature-verified; an unreadable index or a mismatch fails closed. See the Chrome note below |
| `https://cli.github.com/packages/githubcli-archive-keyring.gpg` | GitHub CLI apt repository (Linux) | Signing key checked against pinned fingerprints `2C6106201985B60E6C7AC87323F3D4EA75716059` and `7F38BBB59D064DBCB3D84D725612B36462313325` (the two primary keys in the vendor's keyring). A mismatch skips the repository. See [Apt signing keys](#apt-signing-keys) |
| `https://cli.github.com/packages` | GitHub CLI apt repository source (Linux) | The source apt reads. Packages are verified by apt's signature check against the pinned keyring above; the source URL itself is not pinned. See [Apt signing keys](#apt-signing-keys) |
| `https://pkgs.k8s.io/core:/stable:/v1.34/deb/Release.key` | Kubernetes apt repository (Linux) | Signing key checked against pinned fingerprint `DE15B14486CD377B9E876E1A234654DA9A296436`. A mismatch skips the repository. See [Apt signing keys](#apt-signing-keys) |
| `https://pkgs.k8s.io/core:/stable:/v1.34/deb/` | Kubernetes apt repository source (Linux) | The v1.34 source apt reads. Packages are verified by apt's signature check against the pinned keyring above; the source URL itself is not pinned. See [Apt signing keys](#apt-signing-keys) |
| `https://apt.releases.hashicorp.com/gpg` | HashiCorp apt repository (Linux) | Signing key checked against pinned fingerprint `D55C0D1AC78A8D8126CB631CFC9CA96ACA026560`. A mismatch skips the repository. See [Apt signing keys](#apt-signing-keys) |
| `https://apt.releases.hashicorp.com` | HashiCorp apt repository source (Linux) | The source apt reads. Packages are verified by apt's signature check against the pinned keyring above; the source URL itself is not pinned. See [Apt signing keys](#apt-signing-keys) |
| `https://raw.githubusercontent.com/eza-community/eza/main/deb.asc` | eza apt repository (Linux) | **Mutable URL, pinned key** — fetched from the `main` branch, but the key must match pinned fingerprint `1548BC8A4B4D2688F9B0DAF7EC29E2090CE3FD43`. A branch change that serves a different key skips the repository. See [Apt signing keys](#apt-signing-keys) |
| `https://deb.gierens.de` | eza apt repository source (Linux) | The source apt reads. Packages are verified by apt's signature check against the pinned eza keyring above; the source URL itself is not pinned. See [Apt signing keys](#apt-signing-keys) |
| `https://packages.microsoft.com/keys/microsoft.asc` | Azure CLI apt repository (Linux) | Signing key checked against pinned fingerprint `BC528686B50D79E339D3721CEB3E94ADBE1229CF`. A mismatch skips the repository. See [Apt signing keys](#apt-signing-keys) |
| `https://packages.microsoft.com/repos/azure-cli/` | Azure CLI apt repository source (Linux) | The source apt reads. Packages are verified by apt's signature check against the pinned keyring above; the source URL itself is not pinned. See [Apt signing keys](#apt-signing-keys) |
| `https://endoflife.date/api/*.json` | Version prompts and `--self-update` | Read-only version feed. It changes which version is offered, not the code that runs |
| `https://github.com/settings/keys` | SSH key instructions (macOS, Linux, Windows) | **Not fetched**: printed as text so you can paste a public key; devsetup makes no request to this URL |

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
| Bun installer script (`https://bun.sh/install`, Linux) | The script is served from a mutable URL and piped to `bash`. Its content is not pinned or hashed | The binary version is pinned: devsetup passes `bun-v1.4.5`, and the script downloads that GitHub release asset. A change to the script itself is not detected |
| flyctl installer script (`https://fly.io/install.sh`, Linux) | The script is served from a mutable URL and piped to `bash`. Its content is not pinned or hashed | The binary version is pinned: devsetup passes `v0.5.19`, and the script asks `api.fly.io` for the download URL of that version. The download is not checked against a stored hash |

For the npm, Ollama, lazydocker, runtime, Bun and flyctl rows, `--dry-run` prints
what each step would run before anything executes. If you need a fixed version,
install it yourself and leave that item unticked.

### Notes on the pinned rows

The Chrome check catches a corrupted download and a mismatch between the `.deb`
and the metadata apt uses. Both files come from `dl.google.com` over HTTPS, and the
index is not signature-verified here, so the check does not defend against a
substituted or compromised Google CDN. Upgrades that go through Google's apt
repository are signature-verified by apt.

Tag pins are only as strong as the upstream repository's tag protection. A pinned
tag is not a content hash.

## Data stack images

devsetup writes a `docker compose` file for the local databases in
`~/developer/data-stack`. Every service image uses a full version tag, so a
rebuild does not follow a new major release and no service uses `:latest`:

| Image | Tag |
|---|---|
| `postgres` | `16.10-alpine` |
| `mysql` | `8.4.6` |
| `mariadb` | `11.4.14` |
| `redis` | `7.4.2-alpine` |
| `chromadb/chroma` | `1.0.20` |

These are version tags, not digests. An image owner can re-push a tag, so the pin
is only as strong as the registry's tag protection. devsetup does not check digests.
The services bind to `127.0.0.1` (see the mitigations table).

The compose file uses fixed, well-known credentials. They are local-only defaults,
not random per-machine secrets, and anyone who reads this repository knows them:

| Service | Credentials in the compose file |
|---|---|
| PostgreSQL | user `dev_user`, password `dev_password`, database `dev_database` |
| MySQL | user `root`, password `root_password`, database `dev_db` |
| MariaDB | user `root`, password `root_password`, database `maria_db` |
| Redis | no password |
| Chroma | no authentication |

Do not reuse these passwords for anything else, and do not change the port bindings
to expose a service beyond `127.0.0.1`: a service that binds to a LAN address with
these defaults is open to anyone on that network.

## CI and development tools

The CI workflows in `.github/workflows` install lint and analysis tools on the
GitHub runners: `shellcheck` (apt), `actionlint` v1.7.7 (`go install`) and
PSScriptAnalyzer 1.22.0 (PowerShell Gallery). These are dev-only. devsetup never
installs or runs them on a user's machine.

## What we will not do

- Run a background service.
- Add telemetry, analytics or update pings.
- Require an account, token or network call to audit an offline machine.
