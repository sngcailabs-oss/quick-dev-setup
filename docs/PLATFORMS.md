# Platform support

What Quick Dev Setup supports, which entrypoint to use, and how much of each
platform is covered by CI. The [setup guide][guide] describes the phases
themselves; this page is only about platforms.

## Support matrix

| Platform | Status | Entry point | Package manager | CI coverage |
|---|---|---|---|---|
| macOS (Apple Silicon and Intel) | Supported | `./quick-dev-setup.sh` or `./devsetup-macos.sh` | Homebrew, Xcode Command Line Tools, Rosetta 2 on Apple Silicon | Self-test on `macos-latest`, plus a real Homebrew install and removal of `tree` + `ripgrep` |
| Debian / Ubuntu Linux | Supported | `./quick-dev-setup.sh` or `./devsetup-linux.sh` | `apt` and `snap` | Self-test and catalog parity on `ubuntu-latest`; real `apt` install/revert of `tree` + `ripgrep` in CI |
| WSL2 on Ubuntu | Supported, manual checklist | `./quick-dev-setup.sh` or `./devsetup-linux.sh` inside the distribution | `apt` and `snap` | **No CI job.** See the checklist below |
| Windows 10 / 11 | Supported | `.\devsetup.ps1` | `winget` (App Installer) | Self-test on `windows-latest` under PowerShell 7 and Windows PowerShell 5.1; real `winget` install/uninstall of `ripgrep` + `fd` in CI |

Other Linux distributions are not supported: the Linux layer assumes `apt` and
`snap` and the Debian/Ubuntu package names in `catalog.json`. macOS versions older
than the current Homebrew support window, and Windows builds without `winget`,
are not supported.

## macOS

The script handles Xcode Command Line Tools (including the GUI dialog), Rosetta 2
on Apple Silicon, and Homebrew. The Homebrew installer is allowed to ask for your
password rather than being forced into non-interactive mode. macOS-only extras
(OrbStack, Warp, Raycast, iTerm2, Rectangle, AltTab, `mas`, SwiftLint,
xcbeautify) are marked as macOS-only in the catalog and are skipped elsewhere.

## Linux

Debian and Ubuntu are supported. The Linux layer adds the GitHub CLI, Kubernetes,
HashiCorp, eza and Microsoft Azure CLI `apt` repositories itself. It elevates
per command with `sudo` only where a package manager needs it: it never runs a
root shell and keeps no background sudo ticket. A vendor installer clears the
cached ticket, so a later `apt` step may ask again. `snap`-based items require
`snapd`; the script reports a missing `snap` rather than installing it silently.

## Windows

Run `.\devsetup.ps1` from Windows PowerShell 5.1 or PowerShell 7. `winget`
(App Installer) is required and ships with Windows 11 and updated Windows 10. If
scripts are blocked for the session, run
`Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass` first. This is a
separate implementation from the Bash scripts; it reads the same catalog and uses
the same phase, state and profile formats.

## Known differences between the Bash and PowerShell implementations

The two entrypoints read the same `catalog.json`, use the same phase numbers,
state keys and profile format. They are still separate implementations, and the
differences below are deliberate. The [README commands table][commands] shows
the same flags side by side.

| Area | Bash (macOS/Linux/WSL) | PowerShell (Windows) | Why |
|---|---|---|---|
| Catalog contract | Reads `catalog.json`. Phases 0-11, capability keys, tiers, presets, state keys and the exported profile format are shared | Same | The data contract is common. `tools/check-parity.sh` validates the catalog, not the two implementations |
| Flags | `--dry-run`, `--audit`, `--revert-plan`, `-y`/`--yes`, `--items`, `--phase` | `-DryRun`, `-Audit`, `-RevertPlan`, `-Yes`, `-Items`, `-Phase` | Bash parses long options. PowerShell uses parameter binding, so switches are single-dash and capitalised. |
| Flags with no twin | `--selfcheck` validates the catalog. `--version` prints the version | No `-SelfCheck` or `-Version` switch. `-Help` prints the version in its header, and CI runs `tools/selftest.ps1` | PowerShell reads the catalog natively, so the Bash self-check is not mirrored. The cross-platform catalog check is `tools/check-parity.sh` |
| Pin and extra syntax | Repeat the flag: `--pin a=1 --pin b=2`, or comma-separate one value: `--pin a=1,b=2` | Comma-separate values in one parameter: `-Pin a=1,b=2`, or pass an array: `-Pin @('a=1','b=2')`. Repeating the switch is an error in PowerShell | PowerShell binds a `[string[]]` parameter once. The Bash parser accumulates repeated flags and also splits commas |
| Entry point | `./quick-dev-setup.sh`, with `devsetup-macos.sh` and `devsetup-linux.sh` selecting the platform layer | `.\devsetup.ps1` | The platform layers differ, but the catalog, phases, state keys and profile format are shared. |
| Package backends | `brew`, `cask`, `brew-tap`, `apt`, `snap`, `snap-classic`, `chrome`, `script`, `script-tag`, `git-clone`, `npm-g`, `uv-py`, `fnm-node`, `ollama-model`, `manual`, `action` | `winget`, `builtin`, `npm-g`, `uv-tool`, `uv-py`, `fnm-node`, `ollama-model`, `manual`, `action` | Windows has no Homebrew, `apt` or `snap`. `uv tool` is used for two Windows tools where the Bash side uses another backend, and `tree.com` ships with Windows, so `shell.tree` is `builtin`. |
| First-run dependency | Installs `jq` through `brew`, `apt` or `snap` when missing, then falls back to `python3` if the install cannot complete | Installs `jq` through `winget` even though PowerShell reads the catalog natively, so the same machine is ready for the Bash entrypoints | `jq` is the shared catalog reader. One install keeps both entrypoints working |
| Phase 0 | macOS installs Xcode Command Line Tools, Rosetta 2 on Apple Silicon, and Homebrew when missing. Linux checks `apt` and `sudo`, refreshes the apt indexes and adds the five repositories | Checks `winget` and installs Git through winget when missing | Each preflight verifies the package backend the platform layer will use |
| GUI app detection | `check` accepts `app:/Applications/...` and Linux paths such as `/snap/bin/...` and `/usr/bin/...` | `check_windows` accepts `any:cmd:...` or `app:C:\...`, including `%LOCALAPPDATA%` paths and wildcards for JetBrains installs | A GUI app often adds no command to `PATH`, and each platform stores apps in a different place. |
| Shell profile | `~/.zshrc` for zsh, `~/.bash_profile` for bash on macOS, `~/.bashrc` for bash on Linux | `$PROFILE.CurrentUserAllHosts` | The managed block goes in the file each shell actually reads at startup. |
| Profile contents | Homebrew `shellenv`, Go path, fnm, jenv, pyenv on Linux, zsh plugins, starship, fzf, zoxide, direnv, POSIX aliases and the `c`/`datastack` functions | fnm, starship, zoxide, direnv, PowerShell aliases and the `c`/`datastack` functions | Each block initialises the shells and tools that exist on that platform. Both use the same markers and timestamped backup |
| State location | `~/.local/state/devsetup`, honouring `XDG_STATE_HOME` and `DEVSETUP_STATE_DIR`. Holds `state`, `profile.tsv` and logs | `%LOCALAPPDATA%\devsetup`, honouring `DEVSETUP_STATE_DIR`. Also writes `%USERPROFILE%\.devsetup\profile-applied` | Each platform has its own per-user state convention. |
| Update mode | `--update` covers brew, cask, brew-tap, apt, snap, Chrome, script and script-tag installers, npm globals, uv Python, fnm Node and Ollama models | `-Update` covers winget, npm globals, uv tools, uv Python, fnm Node and Ollama models. Script installers do not exist on Windows | The set follows the installer types each implementation actually has |
| Elevation | Refuses `id -u` 0. Runs each privileged command through `sudo`, keeps no ticket alive, and drops the ticket before a vendor installer | No root check and no self-elevation. `winget` runs at the caller's privilege and some packages raise a UAC prompt | Windows elevation is per-process UAC, not `sudo`. |
| Safety refusals | Refuses root, `confirm` fails closed when stdin is not a terminal and `--yes` was not passed, and an unknown `--items` key exits before any phase | Exits when stdin is redirected and `-Yes` was not passed. Phase 0 exits 3 when `winget` is missing or Git cannot be installed. Under `-Yes` it refuses to guess between multiple `winget` search matches. An invalid `-Items` key or pin exits 1 | Unattended installs must fail closed, and a package search can be ambiguous. |
| Manual-only items | `lang.pyenv` is a `git-clone` on Linux, `lang.jcode` is manual on Linux, and `app.ulauncher` is a manual `.deb` on Linux | `lang.pyenv` is manual pyenv-win, and `lang.jcode` is manual | No safe unattended installer exists for those items on that platform. |
| Revert commands | `brew uninstall --formula/--cask`, `sudo apt-get remove -y`, `sudo snap remove`, `npm uninstall -g`, `uv python uninstall`, `fnm uninstall`, `ollama rm` | `winget uninstall --id ... --exact`, `npm uninstall -g`, `uv tool uninstall`, `uv python uninstall`, `fnm uninstall`, `ollama rm` | The plan prints the native removal command for each platform. Neither plan uninstalls anything. |

## WSL manual checklist

WSL is supported but is **not** part of CI. Work through this list on the WSL
distribution you intend to use:

- [ ] Windows 11, or Windows 10 with virtualization enabled, and WSL2 installed.
      From an elevated PowerShell: `wsl --install -d Ubuntu`, then reboot if asked.
- [ ] `wsl -l -v` shows the distribution on version `2`.
- [ ] Inside WSL, `cat /etc/os-release` shows Ubuntu (or Debian) and `uname -r`
      shows a WSL kernel.
- [ ] `sudo -v` succeeds, so the per-command `apt`/`snap` elevation can run.
- [ ] Network access works: `curl -I https://github.com` and `apt-get update`
      both succeed.
- [ ] Clone the repository inside the WSL filesystem (for example
      `~/src/quick-dev-setup`), not under `/mnt/c`, so executable bits and file
      permissions behave normally.
- [ ] `./quick-dev-setup.sh --dry-run --yes` prints the plan and changes nothing.
- [ ] `./quick-dev-setup.sh --audit` lists what is already installed.
- [ ] A real run completes; `./quick-dev-setup.sh --status` and `--verify` agree.
- [ ] Git identity and an SSH key exist in the WSL home. The WSL home is separate
      from your Windows home, so keys and `git config` do not carry over by
      default.
- [ ] If you selected Docker, Docker Desktop's WSL integration is enabled for this
      distribution; the Linux layer does not install Docker Desktop.
- [ ] GUI applications (browsers, editors, launchers) are installed by the Windows
      path, not by the Linux path. Use the Windows entrypoint for those.
- [ ] `~/developer/` and `~/.local/state/devsetup` are inside the distribution.
      Back them up with the distribution, not with a Windows folder copy.

If a step fails, include the distribution name and version, `uname -r`, the
failing command and the log path printed at the end of the run when you open an
issue.

## Where the guarantees stop

The safety guarantees in the [README][guarantees] apply on every platform.
Platform-specific limits:

- The Xcode GUI dialog, the Rosetta install and a passworded `sudo` prompt need a
  human at the keyboard.
- Package IDs and installer URLs change upstream. CI catches drift in the
  self-tests, but a real package-manager install is still the final check after a
  catalog change.
- `--revert-plan` prints removal commands; it does not uninstall anything. The
  manual exit path is [UNINSTALL.md](UNINSTALL.md).

[guide]: ../setup-guide.md
[guarantees]: ../README.md#what-it-guarantees
[commands]: ../README.md#commands
