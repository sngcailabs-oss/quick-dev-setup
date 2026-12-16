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
#  lib/platform-linux.sh — Linux / WSL platform layer for devsetup
#
#  This file owns everything that only makes sense on Debian/Ubuntu:
#    * OS detection (including WSL)
#    * apt, snap and third-party repositories
#    * the Phase 0 preflight and the sudo prompt
#    * the shell block written into the user's profile
#    * post-install wiring for services and git integrations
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
        if [[ "$(uname -s)" != "Linux" ]]; then
            error "This entrypoint is for Linux/WSL. Use devsetup-macos.sh on macOS."
            exit 1
        fi
        if grep -qi microsoft /proc/version 2>/dev/null; then
            OS="wsl"
            # shellcheck disable=SC2034  # consumed by lib/common.sh
            PLATFORM_LABEL="Linux (WSL)"
        else
            OS="linux"
            # shellcheck disable=SC2034  # consumed by lib/common.sh
            PLATFORM_LABEL="Linux"
        fi
    fi
    # shellcheck disable=SC2034  # consumed by lib/common.sh
    ARCH="$(uname -m)"
}

platform_git_ok() { return 0; }

platform_bootstrap_path() {
    if [[ -x /home/linuxbrew/.linuxbrew/bin/brew ]]; then
        eval "$(/home/linuxbrew/.linuxbrew/bin/brew shellenv)"
    fi
    # pyenv is cloned into ~/.pyenv (there is no pyenv package in Ubuntu), so
    # add its bin directory before any check runs in a later session.
    if [[ -d "$HOME/.pyenv/bin" ]]; then
        export PYENV_ROOT="$HOME/.pyenv"
        export PATH="$PYENV_ROOT/bin:$PATH"
    fi
}

platform_pkg_installed() {
    local type="$1" pkg="$2"
    case "$type" in
        apt)               dpkg -s "$pkg" >/dev/null 2>&1 ;;
        snap|snap-classic) has_cmd snap && snap list "$pkg" >/dev/null 2>&1 ;;
        brew)              has_cmd brew && brew list --formula "$pkg" >/dev/null 2>&1 ;;
        cask)              has_cmd brew && brew list --cask "$pkg" >/dev/null 2>&1 ;;
        *)                 return 1 ;;
    esac
}

# ── Installers ──────────────────────────────────────────────────────────────
install_apt() {
    local pkg="$1" name="$2" force="${3:-0}"
    if pkg_installed apt "$pkg"; then log_info "$name already installed"; return 0; fi
    if [[ "$DRY_RUN" == "1" && "$force" != "1" ]]; then info "[dry-run] sudo apt-get install -y $pkg"; return 0; fi
    info "Installing $name..."
    if DEBIAN_FRONTEND=noninteractive run_sudo apt-get install -y "$pkg"; then
        log_success "$name installed"; return 0
    fi
    log_error "apt-get install $pkg failed"
    return 1
}

install_snap() {
    local pkg="$1" name="$2" extra="${3:-}" force="${4:-0}"
    if pkg_installed snap "$pkg"; then log_info "$name already installed"; return 0; fi
    if [[ "$DRY_RUN" == "1" && "$force" != "1" ]]; then info "[dry-run] sudo snap install $pkg $extra"; return 0; fi
    info "Installing $name..."
    # shellcheck disable=SC2086
    if run_sudo snap install "$pkg" $extra; then
        log_success "$name installed"; return 0
    fi
    log_error "snap install $pkg failed"
    return 1
}

# ── Updates ─────────────────────────────────────────────────────────────────
upd_apt() {
    local pkg="$1" name="$2"
    if [[ "$DRY_RUN" == "1" ]]; then info "[dry-run] apt-get install --only-upgrade $pkg"; return 0; fi
    info "Updating $name..."
    if DEBIAN_FRONTEND=noninteractive run_sudo apt-get install --only-upgrade -y "$pkg" >/dev/null 2>&1; then
        log_success "$name updated"; return 0
    fi
    log_error "could not update $pkg"; return 1
}

upd_snap() {
    local pkg="$1" name="$2"
    if [[ "$DRY_RUN" == "1" ]]; then info "[dry-run] snap refresh $pkg"; return 0; fi
    info "Updating $name..."
    if run_sudo snap refresh "$pkg" >/dev/null 2>&1; then
        log_success "$name updated"; return 0
    fi
    log_error "could not update $pkg"; return 1
}

upd_chrome() {
    if [[ "$DRY_RUN" == "1" ]]; then info "[dry-run] apt-get install --only-upgrade google-chrome-stable"; return 0; fi
    info "Updating Google Chrome..."
    if DEBIAN_FRONTEND=noninteractive run_sudo apt-get install --only-upgrade -y google-chrome-stable >/dev/null 2>&1; then
        log_success "Chrome updated"; return 0
    fi
    log_error "could not update Chrome"; return 1
}

# ── apt index refresh ───────────────────────────────────────────────────────
# A failed `apt-get update` used to be silent (`|| true`), so an install could
# fail later for a package the host actually publishes. It stays non-fatal by
# default, but the run now names the repositories that failed and, when a
# person is watching, asks before continuing on stale indexes. Automation that
# cannot tolerate stale indexes sets DEVSETUP_REQUIRE_APT_FRESH=1 to fail closed.
APT_STALE_WARNING='apt indexes may be stale because apt-get update did not succeed'

# Returns 0 to continue with whatever indexes are on disk, 1 to stop.
apt_update_indexes() {
    local message="${1:-Updating package lists...}" output rc=0 repo line
    if [[ "${DRY_RUN:-0}" == "1" ]]; then
        info "[dry-run] sudo apt-get update"
        warn "[dry-run] $APT_STALE_WARNING; a real run warns and asks before continuing"
        return 0
    fi
    info "$message"
    output=$(DEBIAN_FRONTEND=noninteractive run_sudo apt-get update 2>&1) || rc=$?
    if [[ "$rc" -eq 0 ]]; then return 0; fi

    # apt prints "Err:1 <url> ..." and "W: Failed to fetch <url>" lines. Name
    # the repository instead of the whole transcript so the warning stays short
    # and the failed mirror can be fixed.
    while IFS= read -r line; do
        case "$line" in
            Err:*)                repo="${line#* }" ;;
            *"Failed to fetch "*) repo="${line#*Failed to fetch }" ;;
            *)                    continue ;;
        esac
        repo="${repo%% *}"
        [[ -n "$repo" ]] || continue
        warn "  repository failed: $repo"
        log_warn "apt repository failed: $repo"
    done <<< "$output"

    warn "$APT_STALE_WARNING"
    log_warn "apt-get update failed (exit $rc): $APT_STALE_WARNING"

    if [[ "${DEVSETUP_REQUIRE_APT_FRESH:-0}" == "1" ]]; then
        error "DEVSETUP_REQUIRE_APT_FRESH=1: refusing to continue with stale apt indexes."
        return 1
    fi
    # --yes means "do not ask". Keep the historical non-fatal behaviour there;
    # a person at a terminal still gets the choice.
    if [[ "${ASSUME_YES:-0}" != "1" ]] && [[ -t 0 ]]; then
        if ! confirm "Continue with possibly stale apt indexes?"; then
            error "Stopped: the apt indexes could not be refreshed."
            return 1
        fi
    fi
    return 0
}

# ── Phase 0 preflight ───────────────────────────────────────────────────────
platform_preflight() {
    if [[ "$DRY_RUN" == "1" ]]; then
        apt_update_indexes
        info "[dry-run] add third-party repositories for GitHub CLI, Kubernetes, HashiCorp, eza and Azure CLI"
        if ! has_cmd apt-get; then
            warn "apt-get was not found; a real run would stop here."
        fi
        return 0
    fi

    if ! has_cmd apt-get; then
        error "This script supports Debian and Ubuntu (apt)."
        exit 3
    fi
    success "apt-get present."

    if has_cmd sudo && [[ "$(id -u)" != "0" ]]; then
        if ! sudo -n true 2>/dev/null; then
            # Prompt only when there is a terminal to prompt on. The test
            # harness redirects stdin, and sudo otherwise blocks on /dev/tty.
            if [[ ! -t 0 ]]; then
                error "sudo needs a password, but no terminal is attached."
                error "Run this from a terminal, or configure passwordless sudo."
                exit 3
            fi
            info "Some installs need administrator rights. You may be asked when a package-manager step needs it."
            sudo -v || { error "sudo is required"; exit 3; }
        fi
        # No background keep-alive. The ticket from sudo -v lasts for sudo's own
        # timeout, and each privileged command goes through run_sudo. Vendor
        # installers drop the ticket before they run (see drop_sudo_ticket).
    fi
    apt_update_indexes || return 1
    ensure_linux_repos
}

# Succeeds only when the primary-key fingerprints in a key file are exactly the
# expected set (space-separated). Extra or missing keys fail closed.
apt_key_matches() {
    local key_file="$1" expected="$2" actual
    actual=$(gpg --batch --no-default-keyring --show-keys --with-colons "$key_file" 2>/dev/null \
        | awk -F: '/^pub:/ { want = 1; next } want && /^fpr:/ { print $10; want = 0 }' \
        | sort) || return 1
    [[ -n "$actual" && "$actual" == "$(tr ' ' '\n' <<<"$expected" | sort)" ]]
}

# Add an apt repository only if its signing key arrived and matches the pinned
# fingerprints. The previous version wrote the .list file even when the key
# download failed, which leaves apt permanently broken and never retries.
add_apt_repo() {
    local name="$1" key_url="$2" list_path="$3" list_line="$4" expected_fprs="$5"
    local tmp bin keyring
    if [[ -f "$list_path" ]]; then return 0; fi
    tmp=$(mktemp) || { log_warn "could not create a temp file"; return 1; }
    if ! curl -fsSL "$key_url" -o "$tmp" 2>/dev/null || [[ ! -s "$tmp" ]]; then
        rm -f "$tmp"
        log_warn "could not fetch the $name signing key, repository skipped"
        return 1
    fi
    if ! has_cmd gpg; then
        rm -f "$tmp"
        log_error "gpg is not installed, so the $name signing key cannot be verified; repository skipped"
        return 1
    fi
    if ! apt_key_matches "$tmp" "$expected_fprs"; then
        rm -f "$tmp"
        log_error "the $name signing key does not match its pinned fingerprint; repository skipped"
        return 1
    fi
    keyring="/etc/apt/keyrings/${name}.gpg"
    bin=$(mktemp) || { rm -f "$tmp"; log_warn "could not create a temp file"; return 1; }
    # apt's signed-by needs a binary keyring. ASCII-armored keys are converted
    # from the verified bytes; binary keys are installed as they are.
    if grep -q -- '^-----BEGIN PGP PUBLIC KEY BLOCK-----' "$tmp"; then
        if ! gpg --batch --yes --dearmor -o "$bin" "$tmp" >/dev/null 2>&1 || [[ ! -s "$bin" ]]; then
            rm -f "$tmp" "$bin"
            log_error "could not convert the $name signing key to a binary keyring; repository skipped"
            return 1
        fi
    else
        if ! cat "$tmp" > "$bin" || [[ ! -s "$bin" ]]; then
            rm -f "$tmp" "$bin"
            log_error "could not prepare the $name signing key; repository skipped"
            return 1
        fi
    fi
    run_sudo mkdir -p /etc/apt/keyrings
    if ! run_sudo install -m 0644 "$bin" "$keyring"; then
        rm -f "$tmp" "$bin"
        log_warn "could not install the $name signing key"
        return 1
    fi
    rm -f "$tmp" "$bin"
    if printf '%s\n' "$list_line" | run_sudo tee "$list_path" >/dev/null; then
        log_success "$name apt repository added"
        return 0
    fi
    log_warn "could not write $list_path"
    return 1
}

ensure_linux_repos() {
    local arch codename os_id azure_suite
    arch=$(dpkg --print-architecture 2>/dev/null || printf 'amd64')
    codename=$(. /etc/os-release 2>/dev/null && printf '%s' "${VERSION_CODENAME:-stable}")
    os_id=$(. /etc/os-release 2>/dev/null && printf '%s' "${ID:-}")

    azure_suite="$codename"
    case "$codename" in
        # Suites Microsoft publishes (checked against the repository's dists
        # index): use the running one, because a newer suite's package can need
        # a newer libc than an older distribution has. Only a suite Microsoft
        # has not published yet falls back to its own choice.
        bookworm|bullseye|focal|jammy|noble) ;;
        *)
            # Microsoft publishes azure-cli for the releases above, not for every
            # newer suite. Its own installer falls back to bookworm on Debian and
            # jammy on Ubuntu; match that here.
            if [[ "$os_id" == "debian" ]]; then azure_suite="bookworm"; else azure_suite="jammy"; fi
            ;;
    esac

    # Expected fingerprints were read from the keys these URLs served. GitHub CLI
    # has two primary keys in its keyring (the older one and the rotated one).
    add_apt_repo "githubcli" \
        "https://cli.github.com/packages/githubcli-archive-keyring.gpg" \
        "/etc/apt/sources.list.d/github-cli.list" \
        "deb [arch=${arch} signed-by=/etc/apt/keyrings/githubcli.gpg] https://cli.github.com/packages stable main" \
        "2C6106201985B60E6C7AC87323F3D4EA75716059 7F38BBB59D064DBCB3D84D725612B36462313325"

    add_apt_repo "kubernetes" \
        "https://pkgs.k8s.io/core:/stable:/v1.34/deb/Release.key" \
        "/etc/apt/sources.list.d/kubernetes.list" \
        "deb [signed-by=/etc/apt/keyrings/kubernetes.gpg] https://pkgs.k8s.io/core:/stable:/v1.34/deb/ /" \
        "DE15B14486CD377B9E876E1A234654DA9A296436"

    add_apt_repo "hashicorp" \
        "https://apt.releases.hashicorp.com/gpg" \
        "/etc/apt/sources.list.d/hashicorp.list" \
        "deb [signed-by=/etc/apt/keyrings/hashicorp.gpg] https://apt.releases.hashicorp.com ${codename} main" \
        "D55C0D1AC78A8D8126CB631CFC9CA96ACA026560"

    # eza is missing from some supported suites (Debian 12, for example). Its
    # maintainer publishes one apt repository that covers Debian and Ubuntu.
    add_apt_repo "eza" \
        "https://raw.githubusercontent.com/eza-community/eza/main/deb.asc" \
        "/etc/apt/sources.list.d/eza.list" \
        "deb [signed-by=/etc/apt/keyrings/eza.gpg] https://deb.gierens.de stable main" \
        "1548BC8A4B4D2688F9B0DAF7EC29E2090CE3FD43"

    # Azure CLI has no official snap. Microsoft ships it through its own apt
    # repository; use the suite fallback computed above for newer releases.
    add_apt_repo "microsoft-azure" \
        "https://packages.microsoft.com/keys/microsoft.asc" \
        "/etc/apt/sources.list.d/microsoft-azure.list" \
        "deb [arch=${arch} signed-by=/etc/apt/keyrings/microsoft-azure.gpg] https://packages.microsoft.com/repos/azure-cli/ ${azure_suite} main" \
        "BC528686B50D79E339D3721CEB3E94ADBE1229CF"

    apt_update_indexes "Refreshing package lists with the new repositories..." || return 1
}

# ── Shell profile block ─────────────────────────────────────────────────────
platform_shell_block() {
    cat <<'BLOCK'
eval "$(/home/linuxbrew/.linuxbrew/bin/brew shellenv 2>/dev/null)"
export PATH="$HOME/.local/bin:$HOME/.cargo/bin:$HOME/.bun/bin:$HOME/go/bin:$HOME/.jenv/bin:$PATH"
export GOPATH="$HOME/go"

# Node versions (instant, unlike nvm)
if command -v fnm >/dev/null 2>&1; then
  eval "$(fnm env --use-on-cd 2>/dev/null)"
fi

# Java versions
if [ -d "$HOME/.jenv" ]; then
  export PATH="$HOME/.jenv/bin:$PATH"
  eval "$(jenv init -)"
fi

# Python versions (pyenv, cloned by devsetup)
if [ -d "$HOME/.pyenv" ]; then
  export PYENV_ROOT="$HOME/.pyenv"
  export PATH="$PYENV_ROOT/bin:$PATH"
  if command -v pyenv >/dev/null 2>&1; then
    eval "$(pyenv init -)"
  fi
fi

# zsh plugins installed by apt
if [ -n "${ZSH_VERSION:-}" ]; then
  [ -f /usr/share/zsh-autosuggestions/zsh-autosuggestions.zsh ] && \
    source /usr/share/zsh-autosuggestions/zsh-autosuggestions.zsh
  [ -f /usr/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh ] && \
    source /usr/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh
  [ -d /usr/share/zsh-completions ] && fpath=(/usr/share/zsh-completions $fpath)
fi

# Prompt
if command -v starship >/dev/null 2>&1; then
  if [ -n "${ZSH_VERSION:-}" ]; then eval "$(starship init zsh)"; else eval "$(starship init bash)"; fi
fi

# fzf, zoxide, direnv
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
alias ports='ss -tulpn'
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

platform_login_profile() {
    case "${SHELL:-/bin/bash}" in
        */zsh) printf '%s' "$HOME/.zshrc" ;;
        *)     printf '%s' "$HOME/.bashrc" ;;
    esac
}

# ── Actions ─────────────────────────────────────────────────────────────────
platform_defaults() {
    log_info "macOS-only tweaks skipped"
    return 0
}

platform_cleanup() {
    if [[ "$DRY_RUN" == "1" ]]; then info "[dry-run] apt-get autoclean"; return 0; fi
    info "Cleaning up..."
    # Caches only. `autoremove` would uninstall packages, and this script
    # promises never to remove anything.
    run_sudo apt-get autoclean >/dev/null 2>&1 || true
    log_success "Cleanup done"
    return 0
}

platform_brewfile() {
    log_warn "Brewfile snapshots are macOS-only"
    return 1
}

# ── Post-install wiring ─────────────────────────────────────────────────────
platform_post_install() {
    local cap="$1"
    case "$cap" in
        git.lfs)
            if has_cmd git-lfs && has_cmd git; then
                git lfs install --skip-repo >/dev/null 2>&1 || true
                log_success "Git LFS filters installed"
            fi
            ;;
        lang.pyenv)
            if [[ -d "$HOME/.pyenv/bin" ]]; then
                export PYENV_ROOT="$HOME/.pyenv"
                export PATH="$PYENV_ROOT/bin:$PATH"
                log_success "pyenv ready; restart your shell to load its shims"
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
            if has_cmd systemctl; then
                run_sudo systemctl enable --now ollama >/dev/null 2>&1 || true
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
        apt)               printf 'sudo apt-get remove -y %s' "$pkg" ;;
        snap|snap-classic) printf 'sudo snap remove %s' "$pkg" ;;
        brew)              printf 'brew uninstall --formula %s' "$pkg" ;;
        cask)              printf 'brew uninstall --cask %s' "$pkg" ;;
        npm-g)             printf 'npm uninstall -g %s' "$pkg" ;;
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
        ollama-model)      printf 'ollama rm %s' "$pkg" ;;
        action)            printf '# action: %s (no package to remove)' "$cap" ;;
        script|script-tag|git-clone|manual|chrome)
                           printf '# %s is managed by its own installer; remove it manually' "$cap" ;;
        *)                 printf '# no revert command for %s' "$cap" ;;
    esac
    if [[ "$cap" == "lang.java" ]]; then
        for extra in $(extra_list "$cap"); do
            case "$type" in
                apt) printf '\nsudo apt-get remove -y openjdk-%s-jdk' "$extra" ;;
            esac
        done
    fi
}
