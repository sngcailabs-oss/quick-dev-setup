# What a run changes on your machine

This is the pre-run contract for Quick Dev Setup: every path, service, setting and
privilege a normal run can touch, on macOS, Debian/Ubuntu Linux, WSL and Windows.
Read it before the first real run. Item selection still decides which rows apply.

Read-only modes (`--audit`, `--status`, `--dry-run`, `--revert-plan`, `--help`,
`--version`) create no state, no log and no profile. `--dry-run` prints every command
it would run, including every remote URL, and changes nothing.

**How to read the table**

- **Backed up? Yes** means a timestamped copy is written next to the original
  (`<file>.bak.YYYYMMDD-HHMMSS`) before the edit.
- **Revert** names what `--revert-plan` prints and what it does not. See
  [Reverting is guidance, not a rollback](#reverting-is-guidance-not-a-rollback).
- **Privilege** is what the row itself needs. `sudo` is used per command, never as a
  root shell, and the script refuses to run as root.

| Area / capability | Creates | Modifies | Privilege | Network | Backed up? | Revert |
|---|---|---|---|---|---|---|
| **Shell profile managed block** (all platforms) | The profile file if missing: `~/.zshrc`, `~/.bash_profile` (macOS bash), `~/.bashrc` (Linux bash), or the PowerShell `$PROFILE.CurrentUserAllHosts` | One block between `# >>> devsetup >>>` and `# <<< devsetup <<<`. Text outside is preserved. A symlink is written through, not replaced. Unbalanced markers abort without touching the file | User | None | **Yes**, `<profile>.bak.YYYYMMDD-HHMMSS`, only when the file already exists | Delete the block or restore the `.bak`. `--revert-plan` does not do this |
| **Global Git identity** (all platforms) | Nothing | `user.name` and `user.email` through `git config --global` (normally `~/.gitconfig`). Only runs when the pair is incomplete. A value you type replaces an existing one | User | None | No | `git config --global --unset user.name` and `--unset user.email`, only if devsetup wrote them. Restore earlier values yourself. `--revert-plan` does not touch Git config |
| **delta pager, including `merge.conflictStyle zdiff3`** (all platforms) | Nothing (the delta package is a separate install) | Global `core.pager=delta`, `interactive.diffFilter='delta --color-only'`, `delta.navigate=true`, `merge.conflictStyle=zdiff3`. Guarded only on `core.pager` being unset, so an existing `merge.conflictStyle` is replaced when this runs | User | None | No | `git config --global --unset core.pager`, `--unset interactive.diffFilter`, `--unset delta.navigate`, `--unset merge.conflictStyle`. Restore earlier values yourself. `--revert-plan` only uninstalls the delta package |
| **Git LFS filters** (all platforms) | `filter.lfs.*` entries in the global Git config | Global Git config through `git lfs install --skip-repo`. No repository-local hooks | User | None | No | `git lfs uninstall`. `--revert-plan` only uninstalls the `git-lfs` package |
| **Five apt repositories and their keyrings** (Linux and WSL only) | `/etc/apt/keyrings/{githubcli,kubernetes,hashicorp,eza,microsoft-azure}.gpg` and `/etc/apt/sources.list.d/{github-cli,kubernetes,hashicorp,eza,microsoft-azure}.list` | apt sources. A repository whose `.list` already exists is left untouched. A key that fails its pinned fingerprint check is skipped, so that repository is not added | Root, through `sudo` per command | **Yes**: HTTPS key downloads from cli.github.com, pkgs.k8s.io, apt.releases.hashicorp.com, raw.githubusercontent.com (eza) and packages.microsoft.com, then `apt-get update` | No | `sudo rm` those five `.list` files and five `.gpg` keyrings, then `sudo apt-get update`. `--revert-plan` does not remove repositories |
| **Homebrew** (macOS, Phase 0) | `/opt/homebrew` on Apple Silicon or `/usr/local` on Intel, plus Homebrew's own metadata | The system package tree. The shell profile block adds `brew shellenv` | Homebrew's installer asks for your password and may use sudo internally | **Yes**: the installer from raw.githubusercontent.com at a pinned commit, `brew update`, then formula downloads | No | devsetup has no revert for Homebrew itself. Use Homebrew's own uninstall instructions. `--revert-plan` only uninstalls individual formulae |
| **Xcode Command Line Tools** (macOS, Phase 0) | `/Library/Developer/CommandLineTools` and the git, make and compiler binaries | The active developer directory. Accepts the Xcode licence | GUI installer opened by `xcode-select --install`, then `sudo xcodebuild -license accept` | **Yes** (Apple) | No | devsetup has no revert for this. Removing the directory is manual. Not in `--revert-plan` |
| **Rosetta 2** (macOS on Apple Silicon, Phase 0) | The Rosetta runtime under `/Library/Apple` | Nothing user-visible | System install. The script calls `softwareupdate` without a sudo wrapper | **Yes** (Apple) | No | devsetup has no revert for this. Leave it installed |
| **macOS defaults** (Phase 10 only, opt-in) | No files | `NSGlobalDomain KeyRepeat=2` and `InitialKeyRepeat=15`; `com.apple.finder AppleShowAllFiles=true`; `com.apple.screencapture location=$HOME/Desktop`; `com.apple.dock autohide=true`; restarts Finder | User | None | No. Nothing here changes unless you tick the item | The per-key `defaults delete` or `defaults write` commands in [setup-guide.md](../setup-guide.md#macos-tweaks-in-phase-10-and-how-to-undo-them), then restart Finder or Dock. Not in `--revert-plan` |
| **SSH key** (all platforms) | `~/.ssh` (mode 0700 if missing), `~/.ssh/id_ed25519`, `~/.ssh/id_ed25519.pub` | The mode of `~/.ssh`, which is set to 0700 even if the directory already exists. Skips when `id_ed25519` exists, so an existing key is never overwritten | User | None. Adding the key to GitHub is a manual step | No (an existing key is untouched) | Delete the two files if devsetup created them. Not in `--revert-plan` |
| **Database stack compose file** (all platforms) | `~/developer/data-stack/docker-compose.yml` (`~/dev/data-stack` on Windows) with five services: postgres `127.0.0.1:5432`, mysql `127.0.0.1:3306`, mariadb `127.0.0.1:3307`, redis `127.0.0.1:6379`, chroma `127.0.0.1:8000`. All bind to loopback only | Nothing. An existing file is left alone | User for the file. The Docker engine or daemon has its own privilege and must be running | None to write the file. `docker compose up -d` downloads images from their registries | No | Delete the file and run `docker compose down -v` in that folder. Not in `--revert-plan` |
| **Ollama service and models** (all platforms) | The Ollama service or unit (Homebrew service on macOS, systemd unit on Linux, service or login app on Windows), model files in Ollama's own store outside this repository, and the `ollama` package | Service state: started, and enabled on Linux | macOS user. Linux root for `systemctl enable --now`. Windows service management may require elevation | **Yes**. Model pulls are multi-GB downloads | No | `ollama rm <model>` for each model, which is what `--revert-plan` prints. Disable the service manually (`brew services stop ollama`, `sudo systemctl disable --now ollama`, or Windows Services). Uninstall the package with its package-manager line |
| **`~/developer` workspace** (all platforms) | `~/developer/{personal,work,open-source,data-stack,ai-experiments,automation,playground}`. `~/dev/...` on Windows | Nothing | User | None | No | Remove the empty folders. Not in `--revert-plan` |
| **State, log and saved profile** (all platforms) | `~/.local/state/devsetup/` (mode 0700) holding `state` (0600), `profile.tsv` and `setup-<timestamp>-<pid>.log` (0600). Honours `DEVSETUP_STATE_DIR` and `XDG_STATE_HOME`. On Windows, `%LOCALAPPDATA%\devsetup` plus `%USERPROFILE%\.devsetup\profile-applied` | Progress after each run | User | None | No. This directory is the record | `rm -rf ~/.local/state/devsetup`. On Windows, `Remove-Item -Recurse -Force "$env:LOCALAPPDATA\devsetup"`. No packages are removed |
| **Package-manager dependencies, installed implicitly** (all platforms) | Whatever the native manager creates: transitive packages, caches, symlinks and sometimes services. If `jq` is missing it is installed at startup (winget on Windows) | The package manager's own database and cache | Depends: `sudo` for apt and snap, Homebrew as your user plus its installer's password, winget elevation as needed | **Yes** | No | `--revert-plan` lists only the named package. Transitive dependencies and caches are left to the manager. devsetup does not run `apt autoremove` or uninstall packages |
| **Brewfile or winget snapshot** (all platforms) | `~/developer/Brewfile` on macOS. `~/dev/winget-apps.json` on Windows | Overwrites the snapshot on each run | User | None | No (overwritten) | Delete the file |
| **Local HTTPS certificate authority** (Phase 10 only, opt-in) | A local CA in mkcert's store and in the system or user trust store | The trust store | User. Trusting the CA may prompt for approval | None | No | devsetup has no revert for this. `mkcert -uninstall` removes the trusted CA. `--revert-plan` does not list it |

## Reverting is guidance, not a rollback

`--revert-plan` is read-only. It prints package-manager removal commands and never
runs them. It is guidance, not a transactional rollback: there is no journal,
snapshot or whole-run undo.

Several changes are not in the plan at all, so they must be reverted by hand:

- the shell profile block (delete the block or restore the `.bak`)
- global Git settings (identity, delta, LFS filters)
- the apt repositories and keyrings
- the SSH key
- macOS `defaults`
- `~/developer` and the compose file
- the state directory

The plan also asks the package manager whether a package is really installed, so a
tool you installed yourself is not attributed to devsetup.

The full step-by-step exit guide, with per-platform package removal commands and
the state directory notes, is [UNINSTALL.md](UNINSTALL.md).

## Package managers make their own changes

devsetup calls the native manager (`brew install`, `apt-get install -y`,
`snap install`, `winget install`). Those managers resolve and install their own
dependencies, create caches, and can start or enable services. devsetup does not pin
or enumerate that transitive set, and `--revert-plan` only knows the package names
in the catalog. A package manager can therefore change more of the system than the
row for that tool suggests.

## Known limitations

- The phase screen lists the items you selected and their sizes, but the
  confirmation line itself shows only the item count and total download size
  (`Install N item(s), about X MB?`). It does not yet name the high-impact actions:
  package repositories and keyrings, services and ports, global Git config keys, or
  any single download over 1 GB.
- `--revert-plan` does not undo the shell profile block, global Git settings, apt
  repositories, the SSH key, macOS `defaults`, the workspace or the compose file.
- Transitive package-manager changes are not tracked.
- Script installers, clones, GUI apps and downloaded binaries cannot be attributed
  safely, so the plan leaves them out entirely.

## Sources

Every row above is traced to code, not inferred:

- `lib/common.sh:117-141` state, log and profile paths, modes 0700/0600, read-only
  modes write no log.
- `lib/common.sh:1618-1670` managed block: markers, timestamped backup, symlink
  write-through, unbalanced-marker abort.
- `lib/common.sh:1439-1470` global Git identity.
- `lib/common.sh:1472-1490` SSH key creation and the existing-key skip.
- `lib/common.sh:1492-1499` `~/developer` folders.
- `lib/common.sh:1501-1591` compose file, five services and loopback ports.
- `lib/common.sh:1395-1405` model pulls.
- `lib/common.sh:345-405` and `4103` implicit `jq` install before the catalog read.
- `devsetup.ps1:776-798` implicit `jq` install through winget on Windows.
- `lib/common.sh:1903-1912` and `2243` `confirm()` and the install prompt.
- `lib/platform-macos.sh:176-308` Command Line Tools, Rosetta 2, Homebrew.
- `lib/platform-macos.sh:393-413` profile selection and macOS `defaults`.
- `lib/platform-macos.sh:422-436` Brewfile snapshot.
- `lib/platform-macos.sh:437-519` post-install wiring and revert commands.
- `lib/platform-linux.sh:234-356` keyring verification, five repositories,
  `apt-get update` and the stale-index warning.
- `lib/platform-linux.sh:431-438` profile selection.
- `lib/platform-linux.sh:460-538` post-install wiring and revert commands.
- `devsetup.ps1:100-143` state and log under `%LOCALAPPDATA%`.
- `devsetup.ps1:930-987` Git identity and SSH key.
- `devsetup.ps1:989-1066` `~/dev` workspace and data stack.
- `devsetup.ps1:1070-1154` PowerShell profile block, backup and profile-applied mark.
- `devsetup.ps1:1235-1255` delta and Git LFS.
- `devsetup.ps1:1257-1289` Ollama service or app.
- `devsetup.ps1:1310-1407` revert plan.
- `catalog.json` phases 1-11: items, tiers and per-OS installers. `fin.defaults` is
  Phase 10 and `na` on Linux and Windows.
- `setup-guide.md:867-874` macOS defaults revert commands.
- `SECURITY.md:50-70` "Mitigations already in place", including the "Secrets in
  logs" row.
