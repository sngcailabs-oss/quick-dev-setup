# Uninstalling Quick Dev Setup

Quick Dev Setup has no automatic uninstaller. It never uninstalls a package,
never deletes a file of yours and keeps no journal that could undo a whole run.
This page is the exit path: what `--revert-plan` prints, what it cannot undo, and
the manual steps for macOS, Debian/Ubuntu and WSL, and Windows.

Read the [change manifest][changes] alongside this page. It is the per-area
contract for every file, service and setting a run can touch. The
[FAQ][faq] has the short answer, and [PLATFORMS.md][platforms] lists what runs
where.

## Before you remove

Remove in this order: stop services and containers, remove packages, undo
configuration, then delete state and folders. Removing a package first can leave
a service pointing at a missing binary.

Do not uninstall a package manager unless you mean to remove everything it
manages. Removing Homebrew, for example, removes every formula and cask it
installed, not only the ones devsetup added. Some data is yours, not the
tool's: database volumes, Ollama models, Docker images, SSH keys, Git identity
and anything you added to the workspace can predate the run.

### Save the removal plan first

`--revert-plan` is read-only. It prints package-manager removal commands and
never runs them. It also does not create state, a log or a profile. Save its
output before you delete anything, because the plan reads the install history
stored in the state directory.

```sh
./quick-dev-setup.sh --revert-plan > ~/devsetup-revert-plan.txt
```

```powershell
.\devsetup.ps1 -RevertPlan | Out-File "$HOME\devsetup-revert-plan.txt"
```

Review the file. The tool name is a comment line and the removal command is on
the line below it, one command per line.

### Back up your shell profile

The profile block is between `# >>> devsetup >>>` and `# <<< devsetup <<<`.
devsetup writes a timestamped backup next to the profile when the file already
exists, but take your own copy before a manual edit.

```sh
cp ~/.zshrc ~/.zshrc.before-uninstall
```

Use `~/.bash_profile` for bash on macOS or `~/.bashrc` for bash on Linux.

```powershell
Copy-Item $PROFILE.CurrentUserAllHosts "$($PROFILE.CurrentUserAllHosts).before-uninstall"
```

### Record the Git values you had

A normal run can set the global Git identity, the delta pager settings and the
Git LFS filters. Write down the current values before you unset anything.

```sh
git config --global user.name
git config --global user.email
git config --global --get core.pager
git config --global --get interactive.diffFilter
git config --global --get delta.navigate
git config --global --get merge.conflictStyle
git config --global --get-regexp '^filter\.lfs\.'
```

The same commands work in PowerShell once Git is on `PATH`.

### Decide about the database volumes

The generated compose file defines named volumes for PostgreSQL, MySQL, MariaDB,
Redis and Chroma. Running `docker compose down -v` in that folder deletes those
volumes and every database stored in them. This is destructive and cannot be
undone with the removal plan.

```sh
cd ~/developer/data-stack
docker compose down
```

Use `docker compose down` if you only want to stop and remove the containers.
Use `docker compose down -v` only when you also want the data gone.

On Windows the folder is `$HOME\dev\data-stack`.

### Keep a key you did not create

devsetup creates `~/.ssh/id_ed25519` only when it is missing, so an existing
key is never overwritten. If your key predates the run, keep it. The run does
set `~/.ssh` to mode `0700` even when the directory already existed, and the
revert plan does not restore the previous mode.

## What `--revert-plan` does

The plan walks the catalog phase by phase and prints the native removal command
for each capability it can attribute to devsetup.

| Platform | Commands the plan can print |
|---|---|
| macOS | `brew uninstall --formula`, `brew uninstall --cask`, `npm uninstall -g`, `uv python uninstall`, `fnm uninstall`, `ollama rm` |
| Debian/Ubuntu/WSL | `sudo apt-get remove -y`, `sudo snap remove`, `npm uninstall -g`, `uv python uninstall`, `fnm uninstall`, `ollama rm` |
| Windows | `winget uninstall --id <id> --exact`, `npm uninstall -g`, `uv tool uninstall`, `uv python uninstall`, `fnm uninstall`, `ollama rm` |

### Attribution limits

The plan is guidance, not a transaction log. It is careful about attribution in
these ways:

- When the state file contains any `INSTALLED_<capability>` marker, only those
  capabilities are considered. Progress saved by earlier runs is what makes the
  plan attributable.
- For package-manager types it also asks the manager whether the package is
  really installed, for example `brew list`, `apt`, `snap` and `npm ls -g`. A
  tool that merely exists on the machine, such as Apple's `/usr/bin/jq`, is not
  listed.
- With no install history at all, it warns that the list may include tools you
  installed yourself, then falls back to what the package manager reports.
- Script installers, `git-clone` installs, manual installs, the Chrome `.deb`
  path and `action` items are left out entirely. They cannot be attributed
  safely.
- On Windows, `winget` packages are checked against `winget list`. `builtin`,
  `action` and `na` items are skipped.
- The plan prints only the named package. Transitive dependencies, caches and
  services that a package manager created are left to that manager. devsetup
  does not run `apt autoremove`.

The plan does not touch configuration. Everything in the next section is manual.

### Tools the plan leaves for you

Script installers, git clones, manual items and the Linux Chrome `.deb` cannot
be attributed, so the plan omits them. Remove them with the uninstaller the tool
provides, or delete the directory the installer reported at the end of its run.
The script-installer section below lists the common ones, including uv, fnm,
pyenv-win and the Linux Chrome package.

## What it does not undo

| What remains | Where it lives | Manual step |
|---|---|---|
| Shell profile managed block | `~/.zshrc`, `~/.bash_profile` or `~/.bashrc` on macOS and Linux. `$PROFILE.CurrentUserAllHosts` on Windows | Delete the block or restore the `.bak` file |
| Global Git identity | `user.name` and `user.email` in the global Git config | `git config --global --unset user.name` and `--unset user.email`, only if devsetup wrote them |
| delta pager and merge style | `core.pager`, `interactive.diffFilter`, `delta.navigate`, `merge.conflictStyle=zdiff3` | Unset each key. Restore any earlier values yourself |
| Git LFS filters | `filter.lfs.*` in the global Git config | `git lfs uninstall` |
| Five apt repositories and keyrings | `/etc/apt/sources.list.d/` and `/etc/apt/keyrings/` | Remove the five devsetup files and run `sudo apt-get update` |
| SSH key | `~/.ssh/id_ed25519` and `~/.ssh/id_ed25519.pub` | Delete both only if devsetup created them |
| macOS defaults | `NSGlobalDomain`, Finder, screenshot and Dock settings | The per-key `defaults` commands below |
| Workspace | `~/developer` on macOS and Linux, `%USERPROFILE%\dev` on Windows | Remove only the folders devsetup created and you no longer use |
| Database compose file | `~/developer/data-stack/docker-compose.yml` or `$HOME\dev\data-stack\docker-compose.yml` | Delete the file after stopping the stack, if you want it gone |
| Ollama models and service | Ollama's own model store, plus the macOS, Linux or Windows service | `ollama rm` each model, stop the service, uninstall the package |
| mkcert certificate authority | The system or user trust store | `mkcert -uninstall` |
| State, saved profile and logs | `~/.local/state/devsetup` or `%LOCALAPPDATA%\devsetup` | Remove the directory, see below |
| Homebrew, Xcode Command Line Tools, Rosetta 2 | System locations | devsetup has no revert for these. Leave them or use the vendor's own uninstall steps |
| Package caches and transitive dependencies | The package manager's own store | Leave them to the package manager |

## Script installers, cloned tools and downloaded binaries

These install types are left out of `--revert-plan` entirely: a script installer,
a `git clone`, a downloaded `.deb` or a manual install leaves no package-manager
record to attribute. Remove them by hand. Start by finding the binary:

```sh
command -v starship uv fnm bun rustup flyctl lazydocker jenv pyenv
```

On Windows use `Get-Command <tool>` instead. The path it prints is the file the
installer created.

| Tool | How the run may have installed it | What to remove |
|---|---|---|
| Starship | Linux install script, macOS Homebrew, Windows winget | The binary `command -v starship` prints. Use the plan's `brew uninstall` or `winget uninstall` line when it installed the package |
| uv | Linux install script, macOS Homebrew, Windows winget | Managed Pythons and tools first, then the binary and data directories. See below |
| fnm | Linux install script, macOS Homebrew, Windows winget | Node versions first, then the binary and `$FNM_DIR`. See below |
| Bun | Linux install script, macOS Homebrew, Windows winget | `rm -rf ~/.bun`, plus the package-manager line when one was used |
| rustup and Rust | install script on macOS/Linux, winget on Windows | `rustup self uninstall`, plus the winget line on Windows |
| flyctl | Linux install script, macOS Homebrew, Windows winget | `rm -rf ~/.fly`, plus the package-manager line when one was used |
| lazydocker | Linux install script at a release tag, macOS Homebrew, Windows winget | The binary `command -v lazydocker` prints |
| jenv | Linux git clone, macOS Homebrew | `rm -rf ~/.jenv` for the Linux clone, or the plan's `brew uninstall` line on macOS |
| pyenv | Linux git clone, macOS Homebrew, manual pyenv-win on Windows | `rm -rf ~/.pyenv` on Linux, the plan's `brew uninstall` line on macOS, or `%USERPROFILE%\.pyenv` and the PATH entries pyenv-win added on Windows |
| Google Chrome | Linux verified `.deb`, macOS cask, Windows winget | `sudo apt-get remove --purge google-chrome-stable` on Linux, or the plan's package line elsewhere |
| Manual items | jcode on Linux and Windows, ulauncher on Linux, pyenv-win on Windows | Use the installer's own uninstaller or remove what its instructions added |

An installer can also add a PATH line outside the devsetup markers. Check the
profile after removing a tool and delete any line the tool's own installer added.

### uv

```sh
uv python dir
uv cache dir
uv tool dir
uv python uninstall <version>
uv tool uninstall <tool>
# Only if `command -v uv` and `command -v uvx` print these paths:
rm -f ~/.local/bin/uv ~/.local/bin/uvx
```

`uv python dir` is where uv keeps its managed Python versions. Read
`TAG_lang.python` from the state file when the plan cannot name the version that
`latest` resolved to. Removing the uv binary does not remove the three
directories, so delete them yourself if you want uv gone completely. The Linux
installer normally puts `uv` and `uvx` in `~/.local/bin`, so remove those two
files only if `command -v` points there. On macOS, `brew uninstall uv` replaces
the `rm -f` line. On Windows, use
`winget uninstall --id astral-sh.uv --exact --accept-source-agreements`.

### fnm

```sh
fnm list
fnm uninstall lts-latest
fnm uninstall <version>
```

Node versions live under `$FNM_DIR`, normally `~/.local/share/fnm` on
macOS/Linux and `%APPDATA%\fnm` on Windows. Removing fnm does not remove them.
Check `command -v fnm` for the binary the Linux installer created. On macOS use
`brew uninstall fnm`, and on Windows use
`winget uninstall --id Schniz.fnm --exact --accept-source-agreements`.

### pyenv-win

The Windows entry is a `manual` item, so nothing is installed automatically.
Follow pyenv-win's own uninstall steps, remove `%USERPROFILE%\.pyenv`, and delete
the PATH entries its installer added.

## macOS

### Packages

Use the lines from `--revert-plan`. To see what is still installed:

```sh
brew list --formula
brew list --cask
```

The plan prints `brew uninstall --formula <name>` for formulae and
`brew uninstall --cask <app>` for applications. Homebrew itself has no revert in
devsetup. If this run installed Homebrew, use Homebrew's own [uninstall
instructions](https://docs.brew.sh/FAQ#how-do-i-uninstall-homebrew). That removes
Homebrew and everything installed through it. The plan removes packages, not
taps. If the run added the jcode tap, `brew untap 1jehuang/jcode` removes it only
if nothing else uses it. Xcode Command Line Tools and Rosetta 2 are system
installs with no devsetup revert. Leaving them installed is the safe choice.

### Shell profile

Open `~/.zshrc`, or `~/.bash_profile` if you use bash, and delete everything
from `# >>> devsetup >>>` through `# <<< devsetup <<<`. Keep the rest of the
file. Restore the timestamped `.bak` if you want the earlier file back.

### Git settings

```sh
git config --global --unset user.name
git config --global --unset user.email
git config --global --unset core.pager
git config --global --unset interactive.diffFilter
git config --global --unset delta.navigate
git config --global --unset merge.conflictStyle
git lfs uninstall
```

Run the identity lines only if devsetup wrote those values. The delta settings
are guarded only on `core.pager` being unset, so a run can replace an existing
`merge.conflictStyle`. Put your earlier values back yourself.

### macOS defaults

These change only if you selected the Phase 10 tweaks.

```sh
defaults delete NSGlobalDomain KeyRepeat
defaults delete NSGlobalDomain InitialKeyRepeat
defaults write com.apple.finder AppleShowAllFiles -bool false
killall Finder
defaults delete com.apple.screencapture location
defaults write com.apple.dock autohide -bool false
killall Dock
```

### SSH key

Delete `~/.ssh/id_ed25519` and `~/.ssh/id_ed25519.pub` only if the run created
them. If the key existed before, leave it alone. If you added the public key to
GitHub, remove it there before deleting the local files.

### Workspace and compose file

devsetup creates `~/developer/personal`, `work`, `open-source`, `data-stack`,
`ai-experiments`, `automation` and `playground`, plus `~/developer/Brewfile`.
Remove only the folders you did not put anything into. Do not delete a
`docker-compose.yml` you wrote yourself, because an existing file is left alone
by the run.

If you want the database data gone, run the destructive command in the folder:

```sh
cd ~/developer/data-stack
docker compose down -v
```

### Ollama

```sh
brew services stop ollama
ollama list
ollama rm <model>
```

Uninstall the `ollama` package with the line from the plan, normally
`brew uninstall --formula ollama`. Models live in `~/.ollama/models`. Remove that
directory only if you also want models you pulled yourself to go.

### mkcert

```sh
mkcert -uninstall
```

This removes the local certificate authority from the trust store. It also
affects any other project that trusts that CA.

### State directory

```sh
rm -rf "${DEVSETUP_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/devsetup}"
```

## Debian, Ubuntu and WSL

### Packages

`--revert-plan` prints `sudo apt-get remove -y <package>` for `apt` items and
`sudo snap remove <package>` for snap items. It prints `remove`, not `purge`, so
system configuration files owned by a package are left in place. devsetup does
not run `apt autoremove`.

### The five apt repositories and keyrings

The Linux layer can add repositories for GitHub CLI, Kubernetes, HashiCorp, eza
and the Microsoft Azure CLI. Remove only these devsetup files:

```sh
sudo rm -f /etc/apt/sources.list.d/github-cli.list
sudo rm -f /etc/apt/sources.list.d/kubernetes.list
sudo rm -f /etc/apt/sources.list.d/hashicorp.list
sudo rm -f /etc/apt/sources.list.d/eza.list
sudo rm -f /etc/apt/sources.list.d/microsoft-azure.list
sudo rm -f /etc/apt/keyrings/githubcli.gpg
sudo rm -f /etc/apt/keyrings/kubernetes.gpg
sudo rm -f /etc/apt/keyrings/hashicorp.gpg
sudo rm -f /etc/apt/keyrings/eza.gpg
sudo rm -f /etc/apt/keyrings/microsoft-azure.gpg
sudo apt-get update
```

Do not remove the whole `keyrings` directory. Other software may use it.

### Shell profile

On Linux the run edits `~/.zshrc` for zsh and `~/.bashrc` for bash. Delete the
managed block and keep the rest of the file.

### Git settings

The commands in the macOS Git section apply unchanged.

### SSH key

The key is `~/.ssh/id_ed25519`, created only when missing. Delete it only if the
run created it.

### Workspace and compose file

The workspace is `~/developer`, with the same seven folders as macOS and no
Brewfile. The compose file is `~/developer/data-stack/docker-compose.yml`.
`docker compose down -v` deletes the database volumes and is destructive.

### Ollama

```sh
sudo systemctl disable --now ollama
ollama list
ollama rm <model>
```

The Linux install uses Ollama's own install script, so the plan prints only the
model removals and leaves the package removal to you. This is the upstream
procedure:

```sh
sudo systemctl stop ollama
sudo systemctl disable ollama
sudo rm -f /etc/systemd/system/ollama.service
sudo rm -rf /usr/local/lib/ollama
sudo rm -f /usr/local/bin/ollama
sudo rm -rf /usr/share/ollama
sudo userdel ollama
sudo groupdel ollama
sudo systemctl daemon-reload
```

`/usr/share/ollama/.ollama/models` holds every model, including ones you pulled
yourself.

### mkcert

```sh
mkcert -uninstall
```

Run it with the same user that ran `mkcert -install`.

### State directory

```sh
rm -rf "${DEVSETUP_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/devsetup}"
```

### WSL notes

The WSL home is separate from your Windows home. Removing files inside the
distribution does not touch `C:\Users\<you>`. GUI applications are installed by
the Windows path, so remove them there. Docker Desktop and its WSL integration
are Windows-side too. Back up anything you need from the distribution before
you remove it.

## Windows

### Packages

```powershell
winget list
winget uninstall --id <Package.Id> --exact
```

`-RevertPlan` prints `winget uninstall --id <id> --exact
--accept-source-agreements` for packages it can attribute, and the same runtime
commands as the Bash side for npm, uv, fnm and Ollama models. `winget` is a
Windows component and is not removed by devsetup. `tree.com` is `builtin` and
has nothing to uninstall.

### PowerShell profile

The run edits `$PROFILE.CurrentUserAllHosts`. Find it, back it up, and delete
the block between the devsetup markers.

```powershell
$PROFILE.CurrentUserAllHosts
Copy-Item $PROFILE.CurrentUserAllHosts "$($PROFILE.CurrentUserAllHosts).before-uninstall"
notepad $PROFILE.CurrentUserAllHosts
```

Reload the profile after the edit:

```powershell
. $PROFILE
```

### Git settings

The commands in the macOS Git section apply unchanged in PowerShell.

### SSH key

The key is `%USERPROFILE%\.ssh\id_ed25519`. Delete it only if the run created
it. devsetup does not overwrite an existing key. If you added the public key to
GitHub, remove it there before deleting the local files.

### Workspace and compose file

The workspace is `%USERPROFILE%\dev`, with the same seven folders. The compose
file is `%USERPROFILE%\dev\data-stack\docker-compose.yml` and the winget
snapshot is `%USERPROFILE%\dev\winget-apps.json`. Remove only what you no longer
use.

The destructive volume command is:

```powershell
Set-Location $HOME\dev\data-stack
docker compose down -v
```

### Ollama

Ollama installs from `winget` as `Ollama.Ollama` and runs as a Windows service or
a login app. Stop it before removing it.

```powershell
Get-Service ollama
Stop-Service ollama
ollama list
ollama rm <model>
```

Uninstall the package with the line from the plan. The login app, when present,
is at `%LOCALAPPDATA%\Programs\Ollama\ollama app.exe`. Models live under
`%USERPROFILE%\.ollama\models`. Remove that directory only if you also want
models you pulled yourself to go.

### mkcert

```powershell
mkcert -uninstall
```

### State directory

```powershell
Remove-Item -Recurse -Force "$env:LOCALAPPDATA\devsetup"
Remove-Item -Recurse -Force "$env:USERPROFILE\.devsetup"
```

The first path holds state, the saved profile and logs. The second holds the
`profile-applied` marker written after the PowerShell profile block is updated.
If you set `DEVSETUP_STATE_DIR`, use that path for the first command.

## The state directory and what it forgets

On macOS and Linux the state directory is
`${DEVSETUP_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/devsetup}`. On
Windows it is `%LOCALAPPDATA%\devsetup` unless `DEVSETUP_STATE_DIR` overrides it.

It holds:

- `state`, with phase progress, skipped phases, the preset, runtime pins,
  resolved tags, extra versions and the `INSTALLED_<capability>` markers
- `profile.tsv`, the default file written by `--export`
- `setup-<timestamp>-<pid>.log`, one log per non-read-only run

Removing the directory forgets all of that. Your tools stay installed. A later
`--revert-plan` has no install history, so it warns and may list tools you
installed yourself. A later setup run re-detects installed tools by their normal
checks, but it no longer knows what an earlier run installed or which phases
were complete.

## `--reset` is not an uninstall

`--reset` only forgets progress. It clears the state file and uninstalls
nothing:

```sh
./quick-dev-setup.sh --reset
```

```powershell
.\devsetup.ps1 -Reset
```

It does not remove logs or `profile.tsv`. Because the state file also holds
pins, resolved tags, extra versions, the preset and the
`INSTALLED_<capability>` markers, a reset forgets those too, and a later
`--revert-plan` has no install history to attribute. It removes no packages. It
also does not remove the Windows `%USERPROFILE%\.devsetup\profile-applied`
marker.

## Check that the removals worked

```sh
grep -n 'devsetup' ~/.zshrc
brew list --formula
brew list --cask
apt list --installed
snap list
```

```powershell
Select-String -Path $PROFILE.CurrentUserAllHosts -Pattern devsetup
winget list
```

A remaining `devsetup` line in the profile means the managed block was not fully
removed. A remaining package in the package manager is yours to keep or remove.
Nothing in the state directory is required for the tools to work.

## Sources

Claims above are traced to code and to the change manifest:

- `lib/common.sh:117-140` state, log and profile paths, and the read-only guard.
- `lib/common.sh:1618-1670` managed block, markers and timestamped backup.
- `lib/common.sh:1798-1873` `--revert-plan`, attribution rules and output.
- `lib/platform-macos.sh:488-519` macOS revert commands and omitted types.
- `lib/platform-linux.sh:322-351` the five apt repositories and keyring paths.
- `lib/platform-linux.sh:506-538` Linux revert commands.
- `devsetup.ps1:100-107` Windows state, profile and log paths.
- `devsetup.ps1:1070-1152` PowerShell profile block, backup and marker.
- `devsetup.ps1:1309-1449` Windows revert plan, attribution and `winget` checks.
- `catalog.json` install types per platform, including `builtin`, `manual`,
  `script` and `ollama-model`.
- [docs/CHANGES.md][changes] for backups, privileges and the per-area contract.

[changes]: CHANGES.md
[faq]: FAQ.md
[platforms]: PLATFORMS.md
