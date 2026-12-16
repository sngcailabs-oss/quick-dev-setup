#!/usr/bin/env bash
# Copyright 2026 SNGC AI Labs OSS
# SPDX-License-Identifier: Apache-2.0
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

# =============================================================================
#  lib/platform-macos.sh — macOS platform layer for devsetup
#
#  This file owns everything that only makes sense on macOS:
#    * OS detection and the CLT/Rosetta checks
#    * Homebrew bootstrap, install, upgrade and revert commands
#    * the Phase 0 preflight
#    * the shell block written into the user's profile
#    * post-install wiring for keg-only formulae and services
#
#  The catalog, the phases, the UI and the state format live in lib/common.sh
#  and are identical on every platform. Do not fork them here.
# =============================================================================

# PLATFORM_LABEL and ARCH are read by lib/common.sh in the same process.
# shellcheck disable=SC2034
platform_detect() {
    if [[ -n "${DEVSETUP_OS_OVERRIDE:-}" ]] && [[ "${DRY_RUN:-0}" == "1" ]]; then
        case "$DEVSETUP_OS_OVERRIDE" in
            macos) OS="macos"; PLATFORM_LABEL="macOS" ;;
            linux) OS="linux"; PLATFORM_LABEL="Linux" ;;
            wsl)   OS="wsl";   PLATFORM_LABEL="Linux (WSL)" ;;
            *)     warn "ignoring DEVSETUP_OS_OVERRIDE=$DEVSETUP_OS_OVERRIDE" ;;
        esac
    fi
    if [[ -z "${OS:-}" ]]; then
        if [[ "$(uname -s)" != "Darwin" ]]; then
            error "This entrypoint is for macOS. Use devsetup-linux.sh on Linux."
            exit 1
        fi
        OS="macos"
        # shellcheck disable=SC2034  # consumed by lib/common.sh
        PLATFORM_LABEL="macOS"
    fi
    ARCH="$(uname -m)"
}

# ── Command Line Tools ──────────────────────────────────────────────────────
# Do not call xcode-select here: on a machine without the Command Line Tools it
# can open the macOS installer dialog. Probe the known install locations first.
clt_ok() {
    if [[ "${OS:-}" != "macos" ]]; then return 0; fi
    # Cache as a string, not as an exit code: in shell, `return 0` means
    # success, so returning the cached 0 would report "installed".
    if [[ "${CLT_CACHE:-}" == "1" ]]; then return 0; fi
    if [[ "${CLT_CACHE:-}" == "0" ]]; then return 1; fi
    if [[ -x /Library/Developer/CommandLineTools/usr/bin/git ]] \
        || { [[ -n "${DEVELOPER_DIR:-}" ]] && [[ -x "${DEVELOPER_DIR}/usr/bin/git" ]]; } \
        || [[ -x /Applications/Xcode.app/Contents/Developer/usr/bin/git ]]; then
        CLT_CACHE=1
        return 0
    fi
    CLT_CACHE=0
    return 1
}

clt_forget() { CLT_CACHE=""; }

# A git binary on PATH is not proof that git works: /usr/bin/git is a shim that
# prompts for the Command Line Tools. Treat it as unavailable until they exist.
platform_git_ok() { clt_ok; }

# Check Rosetta without running an x86_64 binary, which can itself trigger the
# Rosetta install prompt on Apple Silicon.
rosetta_installed() {
    if command -v pkgutil >/dev/null 2>&1; then
        pkgutil --pkg-info com.apple.pkg.RosettaUpdateAuto >/dev/null 2>&1 && return 0
        pkgutil --pkg-info com.apple.pkg.Rosetta >/dev/null 2>&1 && return 0
    fi
    [[ -d /Library/Apple/usr/libexec/oah ]] && pgrep -x oahd >/dev/null 2>&1 && return 0
    return 1
}

platform_bootstrap_path() {
    if [[ -x /opt/homebrew/bin/brew ]]; then
        eval "$(/opt/homebrew/bin/brew shellenv)"
    elif [[ -x /usr/local/bin/brew ]]; then
        eval "$(/usr/local/bin/brew shellenv)"
    fi
    local keg jver
    jver=$(java_runtime_major)
    for keg in "/opt/homebrew/opt/openjdk@${jver}/bin" "/usr/local/opt/openjdk@${jver}/bin" \
               /opt/homebrew/opt/openjdk/bin /usr/local/opt/openjdk/bin \
               /opt/homebrew/opt/libpq/bin /usr/local/opt/libpq/bin; do
        if [[ -d "$keg" ]]; then PATH="$keg:$PATH"; fi
    done
}

platform_pkg_installed() {
    local type="$1" pkg="$2"
    case "$type" in
        brew) has_cmd brew && brew list --formula "$pkg" >/dev/null 2>&1 ;;
        cask) has_cmd brew && brew list --cask "$pkg" >/dev/null 2>&1 ;;
        *)    return 1 ;;
    esac
}

# ── Installers ──────────────────────────────────────────────────────────────
install_brew() {
    local pkg="$1" name="$2" force="${3:-0}"
    if pkg_installed brew "$pkg"; then log_info "$name already installed"; return 0; fi
    if [[ "$DRY_RUN" == "1" && "$force" != "1" ]]; then info "[dry-run] brew install $pkg"; return 0; fi
    if ! has_cmd brew; then log_error "Homebrew missing — run the setup again and complete Phase 0"; return 1; fi
    info "Installing $name..."
    if HOMEBREW_NO_AUTO_UPDATE=1 brew install "$pkg"; then
        log_success "$name installed"; return 0
    fi
    log_error "brew install $pkg failed"
    return 1
}

install_cask() {
    local pkg="$1" name="$2"
    if pkg_installed cask "$pkg"; then log_info "$name already installed"; return 0; fi
    if [[ "$DRY_RUN" == "1" ]]; then info "[dry-run] brew install --cask $pkg"; return 0; fi
    info "Installing $name (may ask for your password)..."
    if HOMEBREW_NO_AUTO_UPDATE=1 brew install --cask "$pkg"; then
        log_success "$name installed"; return 0
    fi
    log_error "brew install --cask $pkg failed"
    return 1
}

install_brew_tap() {
    local tap="$1" name="$2" formula="$3"
    if has_cmd "$formula"; then log_info "$name already installed"; return 0; fi
    if [[ "$DRY_RUN" == "1" ]]; then info "[dry-run] brew tap $tap && brew install $formula"; return 0; fi
    if ! has_cmd brew; then log_error "Homebrew missing — run the setup again and complete Phase 0"; return 1; fi
    info "Installing $name (via Homebrew tap)..."
    HOMEBREW_NO_AUTO_UPDATE=1 brew tap "$tap" >/dev/null 2>&1 || true
    if HOMEBREW_NO_AUTO_UPDATE=1 brew install "$formula"; then
        log_success "$name installed"; return 0
    fi
    log_error "brew install $formula failed"
    return 1
}

# ── Updates ─────────────────────────────────────────────────────────────────
upd_brew() {
    local pkg="$1" name="$2"
    if [[ "$DRY_RUN" == "1" ]]; then info "[dry-run] brew upgrade $pkg"; return 0; fi
    info "Updating $name..."
    if HOMEBREW_NO_AUTO_UPDATE=1 brew upgrade "$pkg" >/dev/null 2>&1; then
        log_success "$name updated"; return 0
    fi
    log_error "brew upgrade $pkg failed"; return 1
}

upd_cask() {
    local pkg="$1" name="$2"
    if [[ "$DRY_RUN" == "1" ]]; then info "[dry-run] brew upgrade --cask $pkg"; return 0; fi
    info "Updating $name (may ask for your password)..."
    if HOMEBREW_NO_AUTO_UPDATE=1 brew upgrade --cask "$pkg" >/dev/null 2>&1; then
        log_success "$name updated"; return 0
    fi
    log_error "brew upgrade --cask $pkg failed"; return 1
}

# ── Phase 0 preflight ───────────────────────────────────────────────────────
platform_preflight() {
    local clt_missing=0
    if clt_ok; then
        success "Xcode Command Line Tools present."
    else
        clt_missing=1
        warn "The Xcode Command Line Tools are not installed."
        step "macOS needs them for git, make and every compiler."
    fi

    # A rehearsal must show the whole plan, including the two heaviest steps.
    # Do not return early just because the first step is missing.
    if [[ "$DRY_RUN" == "1" ]]; then
        if (( clt_missing == 1 )); then
            info "[dry-run] would run: xcode-select --install"
            info "[dry-run] would wait for the Command Line Tools to finish installing"
            info "[dry-run] would run: sudo xcodebuild -license accept"
        fi
        if [[ "$ARCH" == "arm64" ]]; then
            if rosetta_installed; then
                info "Rosetta 2 already available."
            else
                info "[dry-run] softwareupdate --install-rosetta --agree-to-license"
            fi
        fi
        if has_cmd brew; then
            info "Homebrew present at $(brew --prefix)."
        else
            info "[dry-run] install Homebrew from the official script (asks for your password)"
        fi
        info "[dry-run] Phase 0 would complete after those steps."
        return 0
    fi

    if (( clt_missing == 1 )); then
        # The CLT install is a GUI dialog, so a human must be present even with
        # --yes. Without a terminal, open nothing and fail fast instead of
        # leaving an invisible installer waiting for 15 minutes.
        if [[ ! -t 0 ]]; then
            error "The Command Line Tools are missing and no terminal is attached."
            error "Run 'xcode-select --install' yourself, finish it, then re-run ${PROG}."
            exit 3
        fi
        if confirm "Open the installer dialog now?"; then
            xcode-select --install >/dev/null 2>&1 || true
            printf '\n'
            info "Finish the dialog that just opened. Waiting for it to complete..."
            step "On an SSH or headless session, install the tools manually instead."
            local waited=0
            while :; do
                clt_forget
                if clt_ok; then break; fi
                sleep 10
                waited=$(( waited + 10 ))
                if (( waited > 900 )); then
                    error "Timed out waiting for the tools. Re-run ${PROG} once they are installed."
                    exit 3
                fi
                step "${waited}s elapsed..."
            done
            success "Command Line Tools installed."
        else
            error "Phase 0 cannot continue without the command line tools."
            exit 3
        fi
    fi

    # The Command Line Tools can be present but still need their licence
    # accepted before git and Homebrew will run.
    if has_cmd xcodebuild; then
        if ! xcodebuild -checkFirstLaunchStatus >/dev/null 2>&1; then
            info "Accepting the Xcode licence..."
            run_sudo xcodebuild -license accept >/dev/null 2>&1 \
                || warn "Could not accept the Xcode licence automatically. Run: sudo xcodebuild -license accept"
        fi
    fi

    if [[ "$ARCH" == "arm64" ]]; then
        if rosetta_installed; then
            info "Rosetta 2 already available."
        else
            info "Installing Rosetta 2 for older Intel-only tools..."
            softwareupdate --install-rosetta --agree-to-license >/dev/null 2>&1 \
                && success "Rosetta 2 installed." \
                || warn "Rosetta install skipped (only needed by Intel-only apps)."
        fi
    fi

    if ! has_cmd brew; then
        info "Homebrew is the package manager everything else uses."
        if ! confirm "Install Homebrew now (it will ask for your password)?"; then
            error "Homebrew is required. Exiting."
            exit 3
        fi
        local brew_installer rc=0
        local brew_installer_url='https://raw.githubusercontent.com/Homebrew/install/e09ddecb4d4f4a3e776c00c62e010276133d1eed/install.sh'
        brew_installer=$(mktemp) || { error "Could not create a temporary file"; exit 3; }
        info "Downloading the official Homebrew installer..."
        # Pinned by commit: `HEAD` is a moving branch. Refresh this pin in the
        # release that refreshes the other vendor pins (see SECURITY.md).
        if ! curl -fsSL "$brew_installer_url" -o "$brew_installer" \
            || [[ ! -s "$brew_installer" ]]; then
            rm -f "$brew_installer"
            error "Could not download the Homebrew installer. Check your network and try again."
            exit 3
        fi
        # NONINTERACTIVE makes the Homebrew installer use `sudo -n`. Only use
        # it when sudo really is passwordless; otherwise let it prompt.
        if sudo -n true >/dev/null 2>&1; then
            NONINTERACTIVE=1 /bin/bash "$brew_installer" || rc=$?
        else
            /bin/bash "$brew_installer" || rc=$?
        fi
        rm -f "$brew_installer"
        if (( rc != 0 )); then
            error "Homebrew install failed (exit $rc)."
            exit 3
        fi
        bootstrap_path
        if ! has_cmd brew; then
            error "Homebrew was not found after installation. Open a new terminal and re-run ${PROG}."
            exit 3
        fi
        success "Homebrew installed at $(brew --prefix)."
    else
        success "Homebrew present at $(brew --prefix)."
    fi

    info "Refreshing Homebrew metadata (one time)..."
    brew update >/dev/null 2>&1 || true
}

# ── Shell profile block ─────────────────────────────────────────────────────
platform_shell_block() {
    local jver
    jver=$(java_runtime_major)
    cat <<'BLOCK' | sed "s/__JAVA_MAJOR__/${jver}/g"
eval "$(/opt/homebrew/bin/brew shellenv 2>/dev/null || /usr/local/bin/brew shellenv 2>/dev/null)"
export PATH="$HOME/.local/bin:$HOME/.cargo/bin:$HOME/.bun/bin:$HOME/go/bin:$HOME/.jenv/bin:$PATH"
export GOPATH="$HOME/go"

# Homebrew keg-only tools that are not linked on purpose
for _keg in /opt/homebrew/opt/openjdk@__JAVA_MAJOR__/bin /usr/local/opt/openjdk@__JAVA_MAJOR__/bin \
            /opt/homebrew/opt/openjdk/bin /usr/local/opt/openjdk/bin \
            /opt/homebrew/opt/libpq/bin /usr/local/opt/libpq/bin; do
  [ -d "$_keg" ] && PATH="$_keg:$PATH"
done
unset _keg

# Node versions (instant, unlike nvm)
if command -v fnm >/dev/null 2>&1; then
  eval "$(fnm env --use-on-cd 2>/dev/null)"
fi

# Java versions
if [ -d "$HOME/.jenv" ]; then
  export PATH="$HOME/.jenv/bin:$PATH"
  eval "$(jenv init -)"
fi

# zsh plugins (Homebrew installs them but does not activate them)
if [ -n "${ZSH_VERSION:-}" ]; then
  for _dir in /opt/homebrew/share/zsh-autosuggestions /usr/local/share/zsh-autosuggestions \
              /opt/homebrew/share/zsh-syntax-highlighting /usr/local/share/zsh-syntax-highlighting \
              /opt/homebrew/share/zsh-completions /usr/local/share/zsh-completions; do
    [ -d "$_dir" ] && fpath=("$_dir" $fpath)
  done
  unset _dir
  [ -f /opt/homebrew/share/zsh-autosuggestions/zsh-autosuggestions.zsh ] && \
    source /opt/homebrew/share/zsh-autosuggestions/zsh-autosuggestions.zsh
  [ -f /usr/local/share/zsh-autosuggestions/zsh-autosuggestions.zsh ] && \
    source /usr/local/share/zsh-autosuggestions/zsh-autosuggestions.zsh
  [ -f /opt/homebrew/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh ] && \
    source /opt/homebrew/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh
  [ -f /usr/local/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh ] && \
    source /usr/local/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh
  command -v compinit >/dev/null 2>&1 && compinit -i
fi

# Prompt and shell hooks (work in both zsh and bash)
if command -v starship >/dev/null 2>&1; then
  if [ -n "${ZSH_VERSION:-}" ]; then eval "$(starship init zsh)"; else eval "$(starship init bash)"; fi
fi
if command -v fzf >/dev/null 2>&1; then
  if [ -n "${ZSH_VERSION:-}" ]; then source <(fzf --zsh) 2>/dev/null || true; else source <(fzf --bash) 2>/dev/null || true; fi
fi
if command -v zoxide >/dev/null 2>&1; then
  if [ -n "${ZSH_VERSION:-}" ]; then eval "$(zoxide init zsh)"; else eval "$(zoxide init bash)"; fi
fi
if command -v direnv >/dev/null 2>&1; then
  if [ -n "${ZSH_VERSION:-}" ]; then eval "$(direnv hook zsh)"; else eval "$(direnv hook bash)"; fi
fi

# ── Aliases ──
alias ll='ls -lah'
alias ports='lsof -iTCP -sTCP:LISTEN -P -n'
alias gs='git status -sb'
alias gd='git diff'
alias gl='git log --oneline --graph --decorate -20'
alias dps='docker ps --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}"'

# cd into the workspace by short name:  c work
c() {
  if [ -z "${1:-}" ]; then
    ls -1 "$HOME/developer" 2>/dev/null
    return 0
  fi
  cd "$HOME/developer/$1" 2>/dev/null || echo "No such folder: $HOME/developer/$1"
}

# Local databases
datastack() { ( cd "$HOME/developer/data-stack" && docker compose "$@" ); }
BLOCK
}

# The system-wide locations where macOS keeps zsh. `$SHELL` may point at a
# bash that does not source .bashrc in a login shell, so choose deliberately.
platform_login_profile() {
    case "${SHELL:-/bin/zsh}" in
        */bash) printf '%s' "$HOME/.bash_profile" ;;
        *)      printf '%s' "$HOME/.zshrc" ;;
    esac
}

# ── Actions ─────────────────────────────────────────────────────────────────
platform_defaults() {
    if [[ "$DRY_RUN" == "1" ]]; then info "[dry-run] apply macOS defaults"; return 0; fi
    info "Applying a few macOS quality-of-life settings..."
    defaults write NSGlobalDomain KeyRepeat -int 2
    defaults write NSGlobalDomain InitialKeyRepeat -int 15
    defaults write com.apple.finder AppleShowAllFiles -bool true
    defaults write com.apple.screencapture location -string "$HOME/Desktop"
    defaults write com.apple.dock autohide -bool true
    killall Finder >/dev/null 2>&1 || true
    log_success "Tweaks applied (details and revert commands are in setup-guide.md)"
    return 0
}

platform_cleanup() {
    if [[ "$DRY_RUN" == "1" ]]; then info "[dry-run] brew cleanup"; return 0; fi
    info "Cleaning up..."
    if has_cmd brew; then brew cleanup >/dev/null 2>&1 || true; fi
    log_success "Cleanup done"
    return 0
}

platform_brewfile() {
    local out="$HOME/developer/Brewfile"
    if [[ "$DRY_RUN" == "1" ]]; then info "[dry-run] brew bundle dump --file=$out"; return 0; fi
    if ! has_cmd brew; then log_warn "Homebrew not present — skipping snapshot"; return 1; fi
    mkdir -p "$HOME/developer"
    if brew bundle dump --file="$out" --force >/dev/null 2>&1; then
        log_success "Snapshot written to $out"
        step "On a new machine: brew bundle install --file=$out"
        return 0
    fi
    log_warn "Could not write Brewfile snapshot"
    return 1
}

# ── Post-install wiring ─────────────────────────────────────────────────────
platform_post_install() {
    local cap="$1" prefix jhome
    case "$cap" in
        lang.java)
            # Refresh PATH so the post-install check can find the keg-only JDK.
            platform_bootstrap_path
            prefix=$(brew --prefix 2>/dev/null || true)
            jhome="$prefix/opt/openjdk@$(java_runtime_major)/libexec/openjdk.jdk/Contents/Home"
            if [[ -d "$jhome" ]] && has_cmd jenv; then
                jenv add "$jhome" >/dev/null 2>&1 || true
                log_success "Registered OpenJDK $(java_runtime_major) with jenv"
            elif [[ -d "$jhome" ]]; then
                step "OpenJDK $(java_runtime_major) is keg-only; its bin directory is added to PATH by the shell block"
            fi
            ;;
        git.lfs)
            if has_cmd git-lfs && has_cmd git; then
                git lfs install --skip-repo >/dev/null 2>&1 || true
                log_success "Git LFS filters installed"
            fi
            ;;
        git.delta)
            if has_cmd delta && has_cmd git; then
                if ! git config --global core.pager >/dev/null 2>&1; then
                    git config --global core.pager delta
                    git config --global interactive.diffFilter 'delta --color-only'
                    git config --global delta.navigate true
                    git config --global merge.conflictStyle zdiff3
                    log_success "Git configured to use delta"
                fi
            fi
            ;;
        llm.ollama)
            local waited=0
            if has_cmd brew; then
                brew services start ollama >/dev/null 2>&1 || true
            fi
            while ! (has_cmd ollama && ollama list >/dev/null 2>&1); do
                sleep 2
                waited=$(( waited + 2 ))
                if (( waited >= 30 )); then
                    warn "Ollama is installed but not answering yet; model pulls may fail."
                    break
                fi
            done
            ;;
    esac
    return 0
}

# ── Revert plan ─────────────────────────────────────────────────────────────
platform_revert_command() {
    local cap="$1" type="$2" pkg="$3" ver extra
    case "$type" in
        brew)        printf 'brew uninstall --formula %s' "$pkg" ;;
        cask)        printf 'brew uninstall --cask %s' "$pkg" ;;
        brew-tap)    printf 'brew uninstall %s' "$3" ;;
        npm-g)       printf 'npm uninstall -g %s' "$pkg" ;;
        uv-py)
            if [[ "$pkg" == "latest" ]]; then
                ver=$(get_state "TAG_${cap}")
                if [[ -n "$ver" ]]; then printf 'uv python uninstall %s' "$ver"; else printf '# Python was installed by uv; run: uv python uninstall <version>'; fi
            else
                printf 'uv python uninstall %s' "$pkg"
            fi
            for extra in $(extra_list "$cap"); do printf '\nuv python uninstall %s' "$extra"; done ;;
        fnm-node)
            if [[ "$pkg" == "lts" ]]; then printf 'fnm uninstall lts-latest'; else printf 'fnm uninstall %s' "$pkg"; fi
            for extra in $(extra_list "$cap"); do printf '\nfnm uninstall %s' "$extra"; done ;;
        ollama-model) printf 'ollama rm %s' "$pkg" ;;
        action)      printf '# action: %s (no package to remove)' "$cap" ;;
        script|script-tag|git-clone|manual)
                     printf '# %s is managed by its own installer; remove it manually' "$cap" ;;
        *)           printf '# no revert command for %s' "$cap" ;;
    esac
    if [[ "$cap" == "lang.java" ]]; then
        for extra in $(extra_list "$cap"); do
            case "$type" in
                brew) printf '\nbrew uninstall --formula openjdk@%s' "$extra" ;;
            esac
        done
    fi
}
