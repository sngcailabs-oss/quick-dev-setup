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
- `--revert-plan` prints removal commands; it does not uninstall anything.

[guide]: ../setup-guide.md
[guarantees]: ../README.md#what-it-guarantees
