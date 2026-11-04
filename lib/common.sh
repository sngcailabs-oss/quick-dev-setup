#!/usr/bin/env bash
# =============================================================================
#  devsetup.sh  —  one interactive setup for a developer machine
#  macOS · Linux · WSL                                        v1.0.0
#
#  Same screens, same phases, same flags, same state format on every OS.
#  Only the package backend differs (brew on macOS, apt + snap on Linux).
#
#  DESIGN CONTRACT — read this before adding anything:
#
#   1. One catalog describes WHAT. One resolver describes HOW, per OS.
#      Never fork the catalog per OS. If a tool genuinely does not exist on a
#      platform, the resolver says "na" and the UI greys it out.
#
#   2. Every item is a capability key (lang.node, not "fnm"). Phases,
#      presets, the saved profile and the audit all speak capability keys.
#      That is what makes a profile portable between macOS, Linux and Windows.
#
#   3. Everything is idempotent. An item whose check passes renders as
#      installed, and is never reinstalled.
#
#   4. Nothing is destroyed. Dotfiles are edited only inside marked blocks,
#      with a timestamped backup first. --dry-run touches nothing at all.
#
#   5. The UI is a numeric checklist, not a raw-mode TUI. That is deliberate:
#      identical interaction on macOS zsh, Linux bash, over SSH and in
#      PowerShell, and it can be exercised by piping stdin in a test.
#
#   6. Never write `cond && action` as a bare statement. This script runs
#      under `set -e`; `[[ ]]` and `(( ))` return 1 when false, and an
#      unguarded failure kills the run. Use `if cond; then action; fi`.
# =============================================================================

set -euo pipefail

VERSION="1.0.0"
PROG="devsetup"

# Default Java when the user does not pin a major. This is the current LTS,
# not the newest GA release; users can --pin lang.java=27 for that.
JAVA_DEFAULT_LTS="${JAVA_DEFAULT_LTS:-25}"

DRY_RUN=0
ASSUME_YES=0
PRESET="standard"
PRESET_LEVEL=2
PRESET_GIVEN=0
NO_WRITE=0
READ_ONLY=0
HAD_FAILURE=0
ITEM_FILTER=""
ITEM_FILTER_GIVEN=0
# Version pins: "|lang.python=3.12|lang.node=22|". PINS holds persisted and
# run-time pins; PIN_CLI remembers only the ones passed on the command line, so
# the interactive prompt can skip those.
PINS=""
PIN_CLI=""
# shellcheck disable=SC2034  # read by lib/platform-macos.sh
CLT_CACHE=""
NEEDS_INPUT_SUMMARY=()

# ── Colours (respect NO_COLOR and non-tty) ──────────────────────────────────
if [[ -n "${NO_COLOR:-}" ]] || [[ ! -t 1 ]]; then
    RED=""; GREEN=""; YELLOW=""; BLUE=""; CYAN=""; DIM=""; BOLD=""; NC=""
else
    RED=$'\033[0;31m'; GREEN=$'\033[0;32m'; YELLOW=$'\033[1;33m'
    BLUE=$'\033[0;34m'; CYAN=$'\033[0;36m'; DIM=$'\033[2m'
    BOLD=$'\033[1m';    NC=$'\033[0m'
fi

info()    { printf '%s\n' "${BLUE}i${NC}  $*"; }
success() { printf '%s\n' "${GREEN}OK${NC}  $*"; }
warn()    { printf '%s\n' "${YELLOW}!${NC}   $*"; }
error()   { printf '%s\n' "${RED}X${NC}   $*"; }
step()    { printf '%s\n' "${DIM}    $*${NC}"; }

rule() {
    printf '%s\n' "${CYAN}──────────────────────────────────────────────────────────────────${NC}"
}

header() {
    printf '\n%s\n%s\n' "$(rule)" "${CYAN}${BOLD}  $*${NC}"
    printf '%s\n' "$(rule)"
}

# ── Platform selection ──────────────────────────────────────────────────────
OS=""
ARCH=""
PLATFORM_LABEL=""
# platform_detect() is provided by lib/platform-macos.sh or lib/platform-linux.sh.

os_label() {
    printf '%s' "${PLATFORM_LABEL:-$OS}"
}

# ── State, log, and profile locations ───────────────────────────────────────
STATE_DIR="${DEVSETUP_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/devsetup}"
STATE_FILE="$STATE_DIR/state"
PROFILE_FILE="$STATE_DIR/profile.tsv"
LOG_FILE=""

init_paths() {
    # Read-only modes and rehearsals must not create anything, not even a log.
    # Logging to /dev/null keeps every log call safe without touching $HOME.
    if [[ "$DRY_RUN" == "1" ]] || [[ "$NO_WRITE" == "1" ]] || [[ "$READ_ONLY" == "1" ]]; then
        LOG_FILE="/dev/null"
        return 0
    fi
    mkdir -p "$STATE_DIR"
    touch "$STATE_FILE"
    LOG_FILE="$STATE_DIR/setup-$(date +%Y%m%d-%H%M%S).log"
    touch "$LOG_FILE"
}

log() {
    local msg
    msg="[$(date '+%Y-%m-%d %H:%M:%S')] $1"
    printf '%s\n' "$msg" >> "$LOG_FILE"
}

log_info()    { log "i  $1"; }
log_success() { log "OK $1"; }
log_warn()    { log "!  $1"; }
log_error()   { log "X  $1"; }

# Flat key=value store. Rewritten with grep + append rather than `sed -i`,
# because BSD sed needs `-i ''` and GNU sed rejects it. One less portability trap.
get_state() {
    local key="$1" line
    line=$(grep "^${key}=" "$STATE_FILE" 2>/dev/null | head -n 1 || true)
    printf '%s' "${line#*=}"
}

set_state() {
    local key="$1" val="$2" tmp
    tmp="$STATE_FILE.tmp.$$"
    grep -v "^${key}=" "$STATE_FILE" > "$tmp" 2>/dev/null || true
    printf '%s=%s\n' "$key" "$val" >> "$tmp"
    mv "$tmp" "$STATE_FILE"
}

phase_status() { local v; v=$(get_state "PHASE_$1"); printf '%s' "${v:-PENDING}"; }
# A dry run must never leave progress behind, or the next real run would think
# the work is already done.
phase_set() {
    if [[ "$DRY_RUN" == "1" ]]; then return 0; fi
    if [[ "$NO_WRITE" == "1" ]]; then return 0; fi
    set_state "PHASE_$1" "$2"
}

is_skipped() {
    local list
    list=$(get_state "SKIP_PHASE_$1")
    case ",${list:-}," in
        *",$2,"*) return 0 ;;
        *) return 1 ;;
    esac
}

# Overrides loaded from an imported profile: "|cap=1|cap=0|"
OVERRIDES=""
profile_override() {
    local cap="$1"
    case "$OVERRIDES" in
        *"|${cap}=1|"*) printf '1' ;;
        *"|${cap}=0|"*) printf '0' ;;
        *)              printf '' ;;
    esac
}

# ── PATH bootstrap ──────────────────────────────────────────────────────────
# platform_bootstrap_path() adds the package manager and keg-only paths.
bootstrap_path() {
    platform_bootstrap_path
    export PATH="$HOME/.local/share/fnm:$HOME/.local/bin:$HOME/.cargo/bin:$HOME/.bun/bin:$HOME/go/bin:$HOME/.jenv/bin:$PATH"
}

# ── Catalog ─────────────────────────────────────────────────────────────────
# Item format:  capability | name | size_mb | description | tier | check
#   tier:  req  = always pre-selected
#          1    = Starter      2 = Standard     3 = Full       4 = AI
#   check: cmd:<binary> · pkg: · app:<path> · file:<path> · marker:<path>
#          node:<major>|lts · py:<version>|latest · model:<name> · gitcfg:<key>
#          java:lts|java:<major> · never (always available, e.g. an action)
CAT=()
add_item() { CAT[${#CAT[@]}]="$1|$2|$3|$4|$5|$6"; }

load_catalog() {
    CAT=()
    case "$1" in
    1)  add_item "shell.starship"              "Starship"              10   "fast shell prompt with git status"               1   "cmd:starship"
        add_item "shell.fzf"                   "fzf"                   3    "Ctrl-R fuzzy history, fuzzy file picker"         1   "cmd:fzf"
        add_item "shell.eza"                   "eza"                   3    "ls with icons and colours"                       1   "cmd:eza"
        add_item "shell.bat"                   "bat"                   5    "cat with syntax highlighting"                    1   "cmd:bat|batcat"
        add_item "shell.ripgrep"               "ripgrep"               3    "fast text search with rg"                        1   "cmd:rg"
        add_item "shell.fd"                    "fd"                    2    "fast, friendly file finder"                      1   "cmd:fd|fdfind"
        add_item "shell.tree"                  "tree"                  1    "show a folder as a tree"                         1   "cmd:tree"
        add_item "shell.jq"                    "jq"                    2    "read and format JSON"                            1   "cmd:jq"
        add_item "shell.htop"                  "htop"                  1    "interactive process viewer"                      1   "cmd:htop"
        add_item "shell.tldr"                  "tldr"                  5    "example-first man pages"                         1   "cmd:tldr"
        add_item "shell.tmux"                  "tmux"                  1    "sessions that survive a disconnect"              1   "cmd:tmux"
        add_item "shell.zoxide"                "zoxide"                1    "z jumps to folders you use often"                1   "cmd:zoxide"
        add_item "shell.wget"                  "wget"                  5    "download a file from a URL"                      1   "cmd:wget"
        add_item "shell.yq"                    "yq"                    12   "read and format YAML"                            2   "cmd:yq"
        add_item "shell.direnv"                "direnv"                3    "per-folder environment loading"                  2   "cmd:direnv"
        add_item "shell.zsh-autosuggestions"   "zsh-autosuggestions"   1    "ghost text from your history"                    1   "pkg:"
        add_item "shell.zsh-syntax-highlighting" "zsh-syntax-highlighting" 1 "colour commands as you type"                     1   "pkg:"
        add_item "shell.zsh-completions"       "zsh-completions"       2    "more tab completions"                            2   "pkg:"
        ;;
    2)  add_item "git.core"                    "Git"                   40   "newer than the copy Apple ships"                 req "cmd:git"
        add_item "git.identity"                "Git identity"          0    "set your name and email once"                    req "gitcfg:user.email"
        add_item "git.sshkey"                  "SSH key"               0    "Ed25519 key so GitHub stops asking for a password" req "file:~/.ssh/id_ed25519"
        add_item "git.gh"                      "GitHub CLI"            30   "login, open PRs, read issues from the terminal"  1   "cmd:gh"
        add_item "git.delta"                   "delta"                 5    "side-by-side diffs you can actually read"        1   "cmd:delta"
        add_item "git.lfs"                     "Git LFS"               5    "keep big binaries out of history"                2   "cmd:git-lfs"
        add_item "git.precommit"               "pre-commit"            10   "run linters before every commit"                 2   "cmd:pre-commit"
        add_item "git.gnupg"                   "GnuPG"                 10   "sign commits, encrypt secrets"                   3   "cmd:gpg"
        ;;
    3)  add_item "lang.uv"                     "uv"                    15   "fast Python installs and venvs"                  req "cmd:uv"
        add_item "lang.python"                 "Python (latest)"       60   "latest stable CPython, managed by uv"            req "py:latest"
        add_item "lang.fnm"                    "fnm"                   5    "fast Node version manager"                       req "cmd:fnm"
        add_item "lang.node"                   "Node.js (latest LTS)"  70   "latest LTS runtime"                              req "node:lts"
        add_item "lang.java"                   "OpenJDK (latest LTS)"  300  "latest Java LTS, pin for 21/17/etc"              2   "java:lts"
        add_item "lang.jenv"                   "jenv"                  1    "switch Java versions per project"                2   "cmd:jenv"
        add_item "lang.go"                     "Go"                    200  "Go toolchain"                                    2   "cmd:go"
        add_item "lang.bun"                    "Bun"                   40   "fast JS runtime and package manager"             2   "cmd:bun"
        add_item "lang.pyenv"                  "pyenv"                 600  "compile older Pythons when a repo needs one"     3   "cmd:pyenv"
        add_item "lang.rust"                   "Rust"                  700  "rustup toolchain"                                3   "cmd:cargo"
        ;;
    4)  add_item "js.pnpm"                     "pnpm"                  10   "disk-efficient node packages"                    1   "cmd:pnpm"
        add_item "js.typescript"               "TypeScript"            10   "tsc compiler"                                    1   "cmd:tsc"
        add_item "js.tsnode"                   "ts-node"               5    "run TypeScript without a build step"             2   "cmd:ts-node"
        add_item "ai.claude"                   "Claude Code"           30   "Anthropic terminal coding agent"                 2   "cmd:claude"
        add_item "ai.codex"                    "Codex CLI"             30   "OpenAI terminal coding agent"                    2   "cmd:codex"
        add_item "ai.opencode"                 "OpenCode"              40   "open-source agent, works with any model provider" 2  "cmd:opencode"
        add_item "ai.jcode"                    "jcode"                 30   "Rust agent harness for multi-agent workflows"    2   "cmd:jcode"
        add_item "ai.copilot"                  "Copilot CLI"           20   "GitHub Copilot in the terminal"                  3   "cmd:copilot"
        ;;
    5)  add_item "ops.orbstack"                "OrbStack"              250  "Docker and Linux VMs, lighter than Docker Desktop" req "app:/Applications/OrbStack.app"
        add_item "ops.docker"                  "Docker Desktop"        1200 "GUI Docker, needs a paid licence at work"        3   "app:/Applications/Docker.app|/usr/bin/docker"
        add_item "ops.kubectl"                 "kubectl"               60   "talk to Kubernetes clusters"                     2   "cmd:kubectl"
        add_item "ops.helm"                    "Helm"                  20   "Kubernetes package manager"                      2   "cmd:helm"
        add_item "ops.lazydocker"              "lazydocker"            15   "terminal UI for containers"                      2   "cmd:lazydocker"
        add_item "ops.awscli"                  "AWS CLI"               60   "AWS from the terminal"                           2   "cmd:aws"
        add_item "ops.k9s"                     "k9s"                   40   "terminal UI for Kubernetes"                      3   "cmd:k9s"
        add_item "ops.terraform"               "Terraform"             90   "infrastructure as code"                          3   "cmd:terraform"
        add_item "ops.flyctl"                  "flyctl"                40   "deploy to Fly.io"                                3   "cmd:flyctl"
        add_item "ops.gcloud"                  "Google Cloud SDK"      500  "gcloud and gsutil"                               3   "cmd:gcloud"
        add_item "ops.azure"                   "Azure CLI"             400  "az from the terminal"                            3   "cmd:az"
        ;;
    6)  add_item "data.libpq"                  "PostgreSQL client"     5    "psql"                                            2   "app:/usr/bin/psql|/opt/homebrew/opt/libpq/bin/psql|/usr/local/opt/libpq/bin/psql"
        add_item "data.rediscli"               "redis-cli"             10   "talk to Redis"                                   2   "cmd:redis-cli"
        add_item "data.pgcli"                  "pgcli"                 15   "psql with autocomplete"                          2   "cmd:pgcli"
        add_item "data.mkcert"                 "mkcert"                5    "trusted HTTPS on localhost"                      2   "cmd:mkcert"
        add_item "data.nss"                    "NSS tools"             3    "lets mkcert trust certs in Chrome"               2   "pkg:"
        add_item "data.tableplus"              "TablePlus"             150  "database GUI"                                    2   "app:/Applications/TablePlus.app"
        ;;
    7)  add_item "app.chrome"                  "Google Chrome"         250  "the browser everything is tested in"             1   "app:/Applications/Google Chrome.app|/usr/bin/google-chrome|/usr/bin/google-chrome-stable"
        add_item "app.vscode"                  "VS Code"               350  "editor with the extensions you need"             1   "app:/Applications/Visual Studio Code.app|/usr/bin/code|/snap/bin/code"
        add_item "app.warp"                    "Warp"                  150  "modern terminal with blocks"                     1   "app:/Applications/Warp.app"
        add_item "app.raycast"                 "Raycast"               100  "launcher, clipboard history, snippets"           1   "app:/Applications/Raycast.app"
        add_item "app.intellij"                "IntelliJ IDEA CE"      1200 "Java and Kotlin IDE"                             2   "app:/Applications/IntelliJ IDEA CE.app|/snap/bin/intellij-idea-community"
        add_item "app.iterm2"                  "iTerm2"                50   "classic macOS terminal"                          2   "app:/Applications/iTerm.app"
        add_item "app.obsidian"                "Obsidian"              200  "markdown notes for architecture docs"            3   "app:/Applications/Obsidian.app"
        add_item "app.postman"                 "Postman"               250  "API testing GUI"                                 3   "app:/Applications/Postman.app|/snap/bin/postman"
        add_item "app.stats"                   "Stats"                 15   "CPU and RAM in the menu bar"                     3   "app:/Applications/Stats.app"
        add_item "app.rectangle"               "Rectangle"             15   "snap windows to halves and corners (macOS)"      3   "app:/Applications/Rectangle.app"
        add_item "app.alt-tab"                 "AltTab"                10   "Windows-style window switcher (macOS)"           3   "app:/Applications/AltTab.app"
        add_item "app.dbeaver"                 "DBeaver CE"            400  "universal database GUI (Linux/Windows)"          3   "app:/snap/bin/dbeaver-ce"
        add_item "app.ulauncher"               "Ulauncher"             20   "keyboard launcher for Linux desktops"            3   "cmd:ulauncher"
        add_item "macos.mas"                   "mas"                   5    "Mac App Store from the terminal"                 3   "cmd:mas"
        add_item "macos.swiftlint"             "SwiftLint"             20   "lint Swift code the way Xcode does"              3   "cmd:swiftlint"
        add_item "macos.xcbeautify"            "xcbeautify"            5    "readable xcodebuild output"                      3   "cmd:xcbeautify"
        ;;
    8)  add_item "llm.ollama"                  "Ollama"                500  "run LLMs locally"                                4   "cmd:ollama"
        add_item "llm.qwen"                    "Qwen2.5 Coder 7B"      4700 "best small coding model"                         4   "model:qwen2.5-coder"
        add_item "llm.llama"                   "Llama 3.2 3B"          2000 "general purpose small model"                     4   "model:llama3.2"
        add_item "llm.nomic"                   "nomic-embed-text"      274  "embeddings for RAG"                              4   "model:nomic-embed-text"
        ;;
    9)  add_item "ws.dirs"                     "Workspace folders"     0    "a developer folder per kind of work"    req "file:~/developer"
        add_item "ws.datastack"                "Local data stack"      0    "Postgres, MySQL, MariaDB, Redis, Chroma"         2   "file:~/developer/data-stack/docker-compose.yml"
        add_item "ws.shellprofile"             "Shell profile"         0    "PATH and aliases, inside a marked block"         req "marker:~/.zshrc|~/.bashrc|~/.bash_profile"
        add_item "ws.brewfile"                 "Brewfile snapshot"     0    "rebuild this machine from one file"              3   "file:~/developer/Brewfile"
        ;;
    10) add_item "fin.mkcertca"                "Trust the local CA"    0    "browsers stop warning on localhost"              2   "never"
        add_item "fin.defaults"                "macOS tweaks"          0    "faster key repeat, hidden files, screenshot folder" 3 "never"
        add_item "fin.cleanup"                 "Cleanup"               0    "clear package caches (no removals)"              3   "never"
        ;;
    esac
}

phase_title() {
    case "$1" in
        0)  printf 'Ready to install' ;;
        1)  printf 'Comfortable terminal' ;;
        2)  printf 'Git and GitHub' ;;
        3)  printf 'Languages' ;;
        4)  printf 'Node.js and AI agents' ;;
        5)  printf 'Containers, Kubernetes and cloud' ;;
        6)  printf 'Databases and local HTTPS' ;;
        7)  printf 'Editors and apps' ;;
        8)  printf 'Local AI models' ;;
        9)  printf 'Workspace and shell profile' ;;
        10) printf 'Finishing touches' ;;
    esac
}

phase_outcome() {
    case "$1" in
        0)  printf 'Everything below can actually install.' ;;
        1)  printf 'Move around and search the shell without fighting it.' ;;
        2)  printf 'Clone a repo, commit as yourself, push to GitHub with no password.' ;;
        3)  printf 'Run Python, Node, Java, Go and Bun projects.' ;;
        4)  printf 'Use AI coding agents and the Node package ecosystem.' ;;
        5)  printf 'docker compose up, and talk to AWS, GCP, Azure and Kubernetes.' ;;
        6)  printf 'psql and redis-cli, plus trusted HTTPS on localhost.' ;;
        7)  printf 'An IDE, a browser and a launcher that stay out of your way.' ;;
        8)  printf 'Run a language model offline, no API key, no bill.' ;;
        9)  printf 'A tidy ~/developer workspace and a shell you can read.' ;;
        10) printf 'Trust your local certs, snapshot the machine, clean up.' ;;
    esac
}

# ── Resolver: capability → "type|package|extra" for this OS ─────────────────
# type: brew cask apt snap snap-classic script git-clone npm-g uv-py fnm-node
#       ollama-model chrome action   |   "na|" = not available on this OS
resolve() {
    if [[ "$OS" == "macos" ]]; then
        resolve_macos "$1"
    else
        resolve_linux "$1"
    fi
}

resolve_macos() {
    case "$1" in
        shell.starship)                 printf 'brew|starship|' ;;
        shell.fzf)                      printf 'brew|fzf|' ;;
        shell.eza)                      printf 'brew|eza|' ;;
        shell.bat)                      printf 'brew|bat|' ;;
        shell.ripgrep)                  printf 'brew|ripgrep|' ;;
        shell.fd)                       printf 'brew|fd|' ;;
        shell.tree)                     printf 'brew|tree|' ;;
        shell.jq)                       printf 'brew|jq|' ;;
        shell.htop)                     printf 'brew|htop|' ;;
        shell.tldr)                     printf 'brew|tldr|' ;;
        shell.tmux)                     printf 'brew|tmux|' ;;
        shell.zoxide)                   printf 'brew|zoxide|' ;;
        shell.wget)                     printf 'brew|wget|' ;;
        shell.yq)                       printf 'brew|yq|' ;;
        shell.direnv)                   printf 'brew|direnv|' ;;
        shell.zsh-autosuggestions)      printf 'brew|zsh-autosuggestions|' ;;
        shell.zsh-syntax-highlighting)  printf 'brew|zsh-syntax-highlighting|' ;;
        shell.zsh-completions)          printf 'brew|zsh-completions|' ;;
        git.core)                       printf 'brew|git|' ;;
        git.identity)                   printf 'action|git.identity|' ;;
        git.sshkey)                     printf 'action|git.sshkey|' ;;
        git.gh)                         printf 'brew|gh|' ;;
        git.delta)                      printf 'brew|git-delta|' ;;
        git.lfs)                        printf 'brew|git-lfs|' ;;
        git.precommit)                  printf 'brew|pre-commit|' ;;
        git.gnupg)                      printf 'brew|gnupg|' ;;
        lang.uv)                        printf 'brew|uv|' ;;
        lang.python)                    printf 'uv-py|latest|' ;;
        lang.fnm)                       printf 'brew|fnm|' ;;
        lang.node)                      printf 'fnm-node|lts|' ;;
        lang.java)                      printf 'brew|openjdk@%s|' "$JAVA_DEFAULT_LTS" ;;
        lang.jenv)                      printf 'brew|jenv|' ;;
        lang.go)                        printf 'brew|go|' ;;
        lang.bun)                       printf 'brew|bun|' ;;
        lang.pyenv)                     printf 'brew|pyenv|' ;;
        lang.rust)                      printf 'script|https://sh.rustup.rs|-y --no-modify-path' ;;
        js.pnpm)                        printf 'brew|pnpm|' ;;
        js.typescript)                  printf 'npm-g|typescript|' ;;
        js.tsnode)                      printf 'npm-g|ts-node|' ;;
        ai.claude)                      printf 'npm-g|@anthropic-ai/claude-code|' ;;
        ai.codex)                       printf 'npm-g|@openai/codex|' ;;
        ai.opencode)                    printf 'npm-g|opencode-ai|' ;;
        ai.jcode)                       printf 'brew-tap|1jehuang/jcode|jcode' ;;
        ai.copilot)                     printf 'npm-g|@github/copilot|' ;;
        ops.orbstack)                   printf 'cask|orbstack|' ;;
        ops.docker)                     printf 'cask|docker|' ;;
        ops.kubectl)                    printf 'brew|kubectl|' ;;
        ops.helm)                       printf 'brew|helm|' ;;
        ops.lazydocker)                 printf 'brew|lazydocker|' ;;
        ops.awscli)                     printf 'brew|awscli|' ;;
        ops.k9s)                        printf 'brew|k9s|' ;;
        ops.terraform)                  printf 'brew|terraform|' ;;
        ops.flyctl)                     printf 'brew|flyctl|' ;;
        ops.gcloud)                     printf 'cask|google-cloud-sdk|' ;;
        ops.azure)                      printf 'brew|azure-cli|' ;;
        data.libpq)                     printf 'brew|libpq|' ;;
        data.rediscli)                  printf 'brew|redis|' ;;
        data.pgcli)                     printf 'brew|pgcli|' ;;
        data.mkcert)                    printf 'brew|mkcert|' ;;
        data.nss)                       printf 'brew|nss|' ;;
        data.tableplus)                 printf 'cask|tableplus|' ;;
        app.chrome)                     printf 'cask|google-chrome|' ;;
        app.vscode)                     printf 'cask|visual-studio-code|' ;;
        app.warp)                       printf 'cask|warp|' ;;
        app.raycast)                    printf 'cask|raycast|' ;;
        app.intellij)                   printf 'cask|intellij-idea-ce|' ;;
        app.iterm2)                     printf 'cask|iterm2|' ;;
        app.obsidian)                   printf 'cask|obsidian|' ;;
        app.postman)                    printf 'cask|postman|' ;;
        app.stats)                      printf 'cask|stats|' ;;
        app.rectangle)                  printf 'cask|rectangle|' ;;
        app.alt-tab)                    printf 'cask|alt-tab|' ;;
        app.dbeaver)                    printf 'na|' ;;
        app.ulauncher)                  printf 'na|' ;;
        macos.mas)                      printf 'brew|mas|' ;;
        macos.swiftlint)                printf 'brew|swiftlint|' ;;
        macos.xcbeautify)               printf 'brew|xcbeautify|' ;;
        llm.ollama)                     printf 'brew|ollama|' ;;
        llm.qwen)                       printf 'ollama-model|qwen2.5-coder:7b|' ;;
        llm.llama)                      printf 'ollama-model|llama3.2|' ;;
        llm.nomic)                      printf 'ollama-model|nomic-embed-text|' ;;
        ws.dirs|ws.datastack|ws.shellprofile|ws.brewfile) \
                                        printf 'action|%s|' "$1" ;;
        fin.mkcertca|fin.defaults|fin.cleanup|fin.doctor) \
                                        printf 'action|%s|' "$1" ;;
        *)                              printf 'na|' ;;
    esac
}

resolve_linux() {
    case "$1" in
        shell.starship)                 printf 'script|https://starship.rs/install.sh|-s -- -y' ;;
        shell.fzf)                      printf 'apt|fzf|' ;;
        shell.eza)                      printf 'apt|eza|' ;;
        shell.bat)                      printf 'apt|bat|' ;;
        shell.ripgrep)                  printf 'apt|ripgrep|' ;;
        shell.fd)                       printf 'apt|fd-find|' ;;
        shell.tree)                     printf 'apt|tree|' ;;
        shell.jq)                       printf 'apt|jq|' ;;
        shell.htop)                     printf 'apt|htop|' ;;
        shell.tldr)                     printf 'apt|tldr|' ;;
        shell.tmux)                     printf 'apt|tmux|' ;;
        shell.zoxide)                   printf 'apt|zoxide|' ;;
        shell.wget)                     printf 'apt|wget|' ;;
        shell.yq)                       printf 'snap|yq|--classic' ;;
        shell.direnv)                   printf 'apt|direnv|' ;;
        shell.zsh-autosuggestions)      printf 'apt|zsh-autosuggestions|' ;;
        shell.zsh-syntax-highlighting)  printf 'apt|zsh-syntax-highlighting|' ;;
        shell.zsh-completions)          printf 'apt|zsh-completions|' ;;
        git.core)                       printf 'apt|git|' ;;
        git.identity)                   printf 'action|git.identity|' ;;
        git.sshkey)                     printf 'action|git.sshkey|' ;;
        git.gh)                         printf 'apt|gh|' ;;
        git.delta)                      printf 'apt|git-delta|' ;;
        git.lfs)                        printf 'apt|git-lfs|' ;;
        git.precommit)                  printf 'apt|pre-commit|' ;;
        git.gnupg)                      printf 'apt|gnupg|' ;;
        lang.uv)                        printf 'script|https://astral.sh/uv/install.sh|' ;;
        lang.python)                    printf 'uv-py|latest|' ;;
        lang.fnm)                       printf 'script|https://fnm.vercel.app/install|--skip-shell' ;;
        lang.node)                      printf 'fnm-node|lts|' ;;
        lang.java)                      printf 'apt|openjdk-%s-jdk|' "$JAVA_DEFAULT_LTS" ;;
        lang.jenv)                      printf 'git-clone|https://github.com/jenv/jenv.git|'"$HOME/.jenv" ;;
        lang.go)                        printf 'snap|go|--classic' ;;
        lang.bun)                       printf 'script|https://bun.sh/install|' ;;
        lang.pyenv)                     printf 'apt|pyenv|' ;;
        lang.rust)                      printf 'script|https://sh.rustup.rs|-y --no-modify-path' ;;
        js.pnpm)                        printf 'npm-g|pnpm|' ;;
        js.typescript)                  printf 'npm-g|typescript|' ;;
        js.tsnode)                      printf 'npm-g|ts-node|' ;;
        ai.claude)                      printf 'npm-g|@anthropic-ai/claude-code|' ;;
        ai.codex)                       printf 'npm-g|@openai/codex|' ;;
        ai.opencode)                    printf 'npm-g|opencode-ai|' ;;
        ai.jcode)                       printf 'manual|Install jcode from https://github.com/1jehuang/jcode|' ;;
        ai.copilot)                     printf 'npm-g|@github/copilot|' ;;
        ops.orbstack)                   printf 'na|' ;;
        ops.docker)                     printf 'apt|docker.io|' ;;
        ops.kubectl)                    printf 'apt|kubectl|' ;;
        ops.helm)                       printf 'snap|helm|--classic' ;;
        ops.lazydocker)                 printf 'script-tag|jesseduffield/lazydocker|scripts/install_update_linux.sh' ;;
        ops.awscli)                     printf 'snap|aws-cli|--classic' ;;
        ops.k9s)                        printf 'snap|k9s|' ;;
        ops.terraform)                  printf 'apt|terraform|' ;;
        ops.flyctl)                     printf 'script|https://fly.io/install.sh|' ;;
        ops.gcloud)                     printf 'snap|google-cloud-sdk|--classic' ;;
        ops.azure)                      printf 'snap|azure-cli|--classic' ;;
        data.libpq)                     printf 'apt|postgresql-client|' ;;
        data.rediscli)                  printf 'apt|redis-tools|' ;;
        data.pgcli)                     printf 'apt|pgcli|' ;;
        data.mkcert)                    printf 'apt|mkcert|' ;;
        data.nss)                       printf 'apt|libnss3-tools|' ;;
        data.tableplus)                 printf 'na|' ;;
        app.chrome)                     printf 'chrome|https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb|' ;;
        app.vscode)                     printf 'snap|code|--classic' ;;
        app.warp)                       printf 'na|' ;;
        app.raycast)                    printf 'na|' ;;
        app.intellij)                   printf 'snap|intellij-idea-community|--classic' ;;
        app.iterm2)                     printf 'na|' ;;
        app.obsidian)                   printf 'na|' ;;
        app.postman)                    printf 'snap|postman|' ;;
        app.stats)                      printf 'na|' ;;
        app.rectangle)                  printf 'na|' ;;
        app.alt-tab)                    printf 'na|' ;;
        app.dbeaver)                    printf 'snap|dbeaver-ce|' ;;
        app.ulauncher)                  printf 'snap|ulauncher|' ;;
        macos.mas)                      printf 'na|' ;;
        macos.swiftlint)                printf 'na|' ;;
        macos.xcbeautify)               printf 'na|' ;;
        llm.ollama)                     printf 'script|https://ollama.com/install.sh|' ;;
        llm.qwen)                       printf 'ollama-model|qwen2.5-coder:7b|' ;;
        llm.llama)                      printf 'ollama-model|llama3.2|' ;;
        llm.nomic)                      printf 'ollama-model|nomic-embed-text|' ;;
        ws.dirs|ws.datastack|ws.shellprofile) \
                                        printf 'action|%s|' "$1" ;;
        ws.brewfile)                    printf 'na|' ;;
        fin.mkcertca|fin.cleanup|fin.doctor) \
                                        printf 'action|%s|' "$1" ;;
        fin.defaults)                   printf 'na|' ;;
        *)                              printf 'na|' ;;
    esac
}

# Runtime resolution: apply a version pin after the OS resolver has chosen the
# default package type. Keeping this separate leaves `resolve` pure for docs.
effective_resolve() {
    local cap="$1" line type pkg extra pin
    line=$(resolve "$cap")
    IFS='|' read -r type pkg extra <<< "$line"
    pin=$(pin_get "$cap")
    case "$cap" in
        lang.python|lang.node)
            [[ -n "$pin" ]] && pkg="$pin"
            ;;
        lang.java)
            if [[ -n "$pin" && "$pin" != "lts" ]]; then
                case "$OS" in
                    macos) type=brew; pkg="openjdk@${pin}" ;;
                    *)     type=apt;  pkg="openjdk-${pin}-jdk" ;;
                esac
            fi
            ;;
    esac
    printf '%s|%s|%s' "$type" "$pkg" "$extra"
}

java_runtime_major() {
    local ver
    ver=$(pin_get lang.java)
    [[ -z "$ver" || "$ver" == "lts" ]] && ver="$JAVA_DEFAULT_LTS"
    printf '%s' "$ver"
}

# ── Checks ──────────────────────────────────────────────────────────────────
item_matches_filter() {
    local cap="$1"
    if [[ "${ITEM_FILTER_GIVEN:-0}" != "1" ]]; then return 0; fi
    case " ${ITEM_FILTER:-} " in
        *" $cap "*) return 0 ;;
        *) return 1 ;;
    esac
}

ensure_node_env() {
    if has_cmd fnm; then
        eval "$(fnm env 2>/dev/null)" || true
    fi
}

has_cmd() {
    # On macOS /usr/bin/git is a Command Line Tools shim. It exists on a fresh
    # machine but cannot run, and invoking it can open the installer dialog.
    if [[ "$1" == "git" ]] && ! platform_git_ok; then
        return 1
    fi
    command -v "$1" >/dev/null 2>&1
}
expand_tilde() { printf '%s' "${1/#\~/$HOME}"; }

java_major() {
    has_cmd java || return 1
    java -version 2>&1 | head -n 1 | sed 's/.*version "\([0-9]*\).*/\1/' | tr -d '\n'
}

# ── Version pins ────────────────────────────────────────────────────────────
# The catalog names a capability, not a version. A pin narrows one of the
# version-aware capabilities; without a pin they default to the latest release.
_pin_update() {
    local target="$1" cap="$2" ver="$3" out="" entry current
    case "$target" in
        PINS)    current="$PINS" ;;
        PIN_CLI) current="$PIN_CLI" ;;
    esac
    local IFS='|'
    for entry in $current; do
        [[ -z "$entry" ]] && continue
        [[ "${entry%%=*}" == "$cap" ]] && continue
        out="${out}|${entry}"
    done
    case "$target" in
        PINS)    PINS="${out}|${cap}=${ver}" ;;
        PIN_CLI) PIN_CLI="${out}|${cap}=${ver}" ;;
    esac
}

_pin_lookup() {
    local target="$1" cap="$2" entry current
    case "$target" in
        PINS)    current="$PINS" ;;
        PIN_CLI) current="$PIN_CLI" ;;
    esac
    local IFS='|'
    for entry in $current; do
        [[ "${entry%%=*}" == "$cap" ]] && { printf '%s' "${entry#*=}"; return 0; }
    done
    return 0
}

pin_put()      { _pin_update PINS "$1" "$2"; }
pin_cli_put()  { _pin_update PINS "$1" "$2"; _pin_update PIN_CLI "$1" "$2"; }
pin_from_cli() { [[ -n "$(_pin_lookup PIN_CLI "$1")" ]]; }

pin_get() {
    local cap="$1" ver
    ver=$(_pin_lookup PINS "$cap")
    if [[ -z "$ver" ]]; then ver=$(get_state "PIN_${cap}"); fi
    printf '%s' "$ver"
}

load_pins() {
    PINS=""
    [[ -f "$STATE_FILE" ]] || return 0
    local key val
    while IFS='=' read -r key val; do
        case "$key" in
            PIN_*) pin_put "${key#PIN_}" "$val" ;;
        esac
    done < "$STATE_FILE"
}

pin_set() {
    local cap="$1" ver="$2"
    pin_put "$cap" "$ver"
    if [[ "$DRY_RUN" != "1" && "$READ_ONLY" != "1" && "$NO_WRITE" != "1" ]]; then
        set_state "PIN_${cap}" "$ver"
    fi
}

versioned_cap() {
    case "$1" in
        lang.python|lang.node|lang.java) return 0 ;;
        *) return 1 ;;
    esac
}

pin_default() {
    case "$1" in
        lang.python) printf 'latest' ;;
        lang.node)   printf 'lts' ;;
        lang.java)   printf 'lts' ;;
        *)           printf '' ;;
    esac
}

validate_pin() {
    local cap="$1" ver="$2"
    if ! versioned_cap "$cap"; then
        error "$cap does not accept a version pin (only lang.python, lang.node, lang.java)"
        return 1
    fi
    if [[ -z "$ver" ]]; then
        error "Version pin for $cap is empty"
        return 1
    fi
    if [[ ! "$ver" =~ ^[A-Za-z0-9._/@:+-]+$ ]]; then
        error "Invalid version '$ver' for $cap"
        return 1
    fi
    if [[ "$cap" == "lang.java" && "$ver" != "lts" && ! "$ver" =~ ^[0-9]+$ ]]; then
        error "Java pin must be an LTS/GA major such as 21, 25 or 27 (or 'lts')"
        return 1
    fi
    return 0
}

# ── Latest-version resolution ───────────────────────────────────────────────
# `uv python list` includes the versions bundled with the installed uv, so this
# needs no network. There is deliberately no hardcoded fallback: without uv we
# cannot know what "latest" means, and guessing an old version is worse than
# failing with a clear message.
latest_python_version() {
    has_cmd uv || return 0
    uv python list 2>/dev/null \
        | sed -nE 's/^[[:space:]]*cpython-([0-9]+\.[0-9]+)\.[0-9]+-.*/\1/p' \
        | sort -t. -k1,1n -k2,2n \
        | tail -n 1
}

latest_python_patch() {
    local minor="${1:-}"
    has_cmd uv || return 0
    uv python list 2>/dev/null \
        | sed -nE 's/^[[:space:]]*cpython-([0-9]+\.[0-9]+\.[0-9]+)-.*/\1/p' \
        | awk -v m="$minor" 'm == "" || index($0, m ".") == 1' \
        | sort -t. -k1,1n -k2,2n -k3,3n \
        | tail -n 1
}

installed_python_patch() {
    local minor="${1:-}"
    has_cmd uv || return 0
    uv python list --only-installed --managed-python 2>/dev/null \
        | sed -nE 's/^[[:space:]]*cpython-([0-9]+\.[0-9]+\.[0-9]+)-.*/\1/p' \
        | awk -v m="$minor" 'm == "" || index($0, m ".") == 1' \
        | sort -t. -k1,1n -k2,2n -k3,3n \
        | tail -n 1
}

latest_node_lts() {
    has_cmd fnm || return 0
    fnm list-remote --lts --latest 2>/dev/null \
        | tail -n 1 \
        | tr -d 'v[:space:]'
}

fnm_default_version() {
    local ver
    has_cmd fnm || return 0
    ver=$(fnm default 2>/dev/null | tr -d 'v[:space:]' | sed 's/.*->//')
    if [[ ! "$ver" =~ ^[0-9] ]]; then
        ver=$(fnm list 2>/dev/null | sed -nE 's/.*\* v([0-9.]+).*/\1/p' | head -n 1)
    fi
    printf '%s' "$ver"
}

# True only for a uv-managed interpreter, so a system Python with the same
# major.minor does not make devsetup skip the install. Accepts a full patch
# version as well as a major.minor request.
uv_python_installed() {
    local ver="$1" pattern
    [[ -n "$ver" ]] || return 1
    has_cmd uv || return 1
    pattern="${ver//./\\.}"
    uv python list --only-installed --managed-python 2>/dev/null \
        | grep -qE "cpython-${pattern}([.-]|$)"
}

# The newest interpreter is only useful if `python3` actually points at it.
# Do not execute python3 here: on a fresh macOS it can open the Command Line
# Tools installer dialog. Compare the shim and the requested interpreter.
uv_python_default_ok() {
    local ver="$1" bindir py want_path
    uv_python_installed "$ver" || return 1
    py=$(command -v python3 2>/dev/null) || return 1
    want_path=$(uv python find "$ver" 2>/dev/null) || return 1
    if [[ -n "$want_path" ]] && [[ "$(resolve_link "$py")" == "$(resolve_link "$want_path")" ]]; then
        return 0
    fi
    bindir=$(uv python dir --bin 2>/dev/null) || return 1
    [[ "$(cd "$(dirname "$py")" 2>/dev/null && pwd -P)" == "$(cd "$bindir" 2>/dev/null && pwd -P)" ]] || return 1
    if [[ -L "$py" ]]; then
        case "$(readlink "$py")" in
            *"$ver"*) return 0 ;;
            *)        return 1 ;;
        esac
    fi
    return 0
}

# Profiles written before capability keys stopped naming a version still work.
canonical_capability() {
    case "$1" in
        lang.python312) printf 'lang.python' ;;
        lang.node22)    printf 'lang.node' ;;
        lang.java21)    printf 'lang.java' ;;
        *)              printf '%s' "$1" ;;
    esac
}

# Package-manager queries and privilege escalation are implemented per
# platform; these thin wrappers keep the shared code readable.
pkg_installed() { platform_pkg_installed "$@"; }

run_sudo() {
    if [[ "$(id -u)" == "0" ]]; then
        "$@"
    else
        sudo "$@"
    fi
}

check_any_cmd() {
    local c
    for c in ${1//|/ }; do
        if has_cmd "$c"; then return 0; fi
    done
    return 1
}

check_any_path() {
    local p
    for p in ${1//|/ }; do
        if [[ -e "$(expand_tilde "$p")" ]]; then return 0; fi
    done
    return 1
}

check_item() {
    local spec="$1" type="$2" pkg="$3" cap="${4:-}"
    local kind="${spec%%:*}" arg="${spec#*:}"
    case "$kind" in
        cmd)    check_any_cmd "$arg" ;;
        pkg)    pkg_installed "$type" "$pkg" ;;
        app|file) check_any_path "$arg" ;;
        marker)
            local mf
            for mf in ${arg//|/ }; do
                if grep -q '>>> devsetup >>>' "$(expand_tilde "$mf")" 2>/dev/null; then return 0; fi
            done
            return 1
            ;;
        node)
            local want="$arg" pat
            if [[ "$want" == "lts" ]]; then
                want=$(pin_get "$cap")
                [[ -z "$want" ]] && want="lts"
            fi
            if [[ "$want" == "lts" ]]; then
                has_cmd fnm && fnm list 2>/dev/null | grep -q 'lts-latest'
            else
                pat="${want//./\\.}"
                has_cmd fnm && fnm list 2>/dev/null | grep -qE "v${pat}([.][0-9]|[[:space:]]|$)"
            fi
            ;;
        py)
            local want="$arg" pat
            if [[ "$want" == "latest" ]]; then
                want=$(pin_get "$cap")
                [[ -z "$want" ]] && want=$(latest_python_version)
            fi
            [[ -n "$want" ]] || return 1
            if [[ "$want" == "latest" ]]; then return 1; fi
            pat="${want//./\\.}"
            if uv_python_installed "$want"; then
                uv_python_default_ok "$want"
            else
                has_cmd uv && uv python list 2>/dev/null | grep -qE "cpython-${pat}([.-]|$)"
            fi
            ;;
        model)  has_cmd ollama && ollama list 2>/dev/null | grep -q "$arg" ;;
        gitcfg)
            platform_git_ok || return 1
            [[ -n "$(git config --global "$arg" 2>/dev/null || true)" ]] || return 1
            # user.email alone is not enough: a commit needs a name too.
            if [[ "$arg" == "user.email" ]]; then
                [[ -n "$(git config --global user.name 2>/dev/null || true)" ]] || return 1
            fi
            ;;
        java)
            local want="$arg"
            if [[ "$want" == "lts" ]]; then
                want=$(pin_get "$cap")
                [[ -z "$want" || "$want" == "lts" ]] && want="$JAVA_DEFAULT_LTS"
            fi
            [[ "$(java_major || true)" == "$want" ]]
            ;;
        never)  return 1 ;;
        *)      return 1 ;;
    esac
}

tier_included() {
    local tier="$1"
    if [[ "$tier" == "req" ]]; then return 0; fi
    if (( PRESET_LEVEL >= ${tier:-9} )); then return 0; fi
    return 1
}

human_mb() {
    local mb="$1"
    if (( mb >= 1000 )); then
        printf '%d.%d GB' $(( mb / 1000 )) $(( (mb % 1000) / 100 ))
    else
        printf '%d MB' "$mb"
    fi
}

# ── Installers ──────────────────────────────────────────────────────────────





install_script() {
    local url="$1" name="$2" extra="${3:-}"
    if [[ "$DRY_RUN" == "1" ]]; then info "[dry-run] curl -fsSL $url | bash -s -- $extra"; return 0; fi
    info "Installing $name from $url ..."
    # shellcheck disable=SC2086
    if curl -fsSL "$url" | bash -s -- $extra; then
        log_success "$name installed"; return 0
    fi
    log_error "installer for $name failed"
    return 1
}

latest_github_tag() {
    local repo="$1" tag
    tag=$(curl -fsSL "https://api.github.com/repos/${repo}/releases/latest" 2>/dev/null \
        | grep '"tag_name"' | head -n 1 | cut -d'"' -f4 || true)
    printf '%s' "${tag:-}"
}

# Installers that live in a repo and are fetched from a branch (master) are a
# moving target. Resolve a release tag instead, and remember which tag was
# installed so --update can move to a newer one deliberately.
install_script_tag() {
    local repo="$1" name="$2" path="$3" cap="${4:-}" tag url
    if [[ "$DRY_RUN" == "1" ]]; then
        info "[dry-run] look up latest tag of $repo, then run $path at that tag"
        return 0
    fi
    info "Looking up the latest release tag for $name..."
    tag=$(latest_github_tag "$repo")
    if [[ -z "$tag" ]]; then
        log_error "could not look up a release tag for $repo"
        warn "$name not installed: refusing to fall back to an unpinned branch"
        return 1
    fi
    url="https://raw.githubusercontent.com/${repo}/${tag}/${path}"
    info "Installing $name at $tag..."
    if curl -fsSL "$url" | bash; then
        if [[ -n "$cap" ]]; then set_state "TAG_${cap}" "$tag"; fi
        log_success "$name installed at $tag"
        return 0
    fi
    log_error "installer for $name failed at $tag"
    return 1
}

install_git_clone() {
    local url="$1" name="$2" dest="${3:-}"
    if [[ -d "$dest" ]]; then log_info "$name already installed"; return 0; fi
    if [[ "$DRY_RUN" == "1" ]]; then info "[dry-run] git clone $url $dest"; return 0; fi
    info "Installing $name..."
    if git clone --depth 1 "$url" "$dest" >/dev/null 2>&1; then
        log_success "$name installed"; return 0
    fi
    log_error "could not clone $name"
    return 1
}

install_npm_g() {
    local pkg="$1" name="$2"
    if [[ "$DRY_RUN" == "1" ]]; then
        info "[dry-run] npm install -g $pkg (after Node.js from Phase 3)"
        return 0
    fi
    if ! has_cmd npm; then log_warn "npm not on PATH — install Node.js first (Phase 3)"; return 1; fi
    info "Installing $name..."
    if npm install -g "$pkg"; then log_success "$name installed"; return 0; fi
    log_error "npm install -g $pkg failed"
    return 1
}

install_uv_py() {
    local ver="$1" cap="${2:-}"
    if [[ "$ver" == "latest" ]]; then ver=$(latest_python_version); fi
    if [[ -z "$ver" ]]; then
        if [[ "$DRY_RUN" == "1" ]]; then
            info "[dry-run] uv python install --default (latest stable; resolved after uv is installed)"
            return 0
        fi
        log_error "could not resolve the latest Python version; install uv first (lang.uv)"
        error "Python needs uv to resolve the latest stable version. Add lang.uv to --items or run Phase 3."
        return 1
    fi
    if uv_python_default_ok "$ver"; then
        log_info "Python $ver already installed and on PATH"
        if [[ -n "$cap" && "$DRY_RUN" != "1" ]]; then set_state "TAG_${cap}" "$ver"; fi
        return 0
    fi
    if [[ "$DRY_RUN" == "1" ]]; then info "[dry-run] uv python install --default $ver"; return 0; fi
    if ! has_cmd uv; then log_warn "uv not on PATH — install uv first"; warn "uv is not on PATH; install lang.uv first."; return 1; fi
    info "Installing Python $ver via uv (no compiling)..."
    if uv python install --default "$ver"; then
        if [[ -n "$cap" ]]; then set_state "TAG_${cap}" "$ver"; fi
        log_success "Python $ver installed (python3 and python point to it)"
        return 0
    fi
    log_error "uv python install $ver failed"
    return 1
}

install_fnm_node() {
    local ver="$1" cap="${2:-}"
    if [[ "$ver" == "lts" ]]; then
        if has_cmd fnm && fnm list 2>/dev/null | grep -q 'lts-latest'; then
            log_info "Node.js latest LTS already installed"; return 0
        fi
        if [[ "$DRY_RUN" == "1" ]]; then info "[dry-run] fnm install --lts && fnm default lts-latest"; return 0; fi
        if ! has_cmd fnm; then log_warn "fnm not on PATH — install fnm first"; warn "fnm is not on PATH; install lang.fnm first."; return 1; fi
        info "Installing Node.js latest LTS..."
        if fnm install --lts; then
            fnm default lts-latest >/dev/null 2>&1 || true
            # Make npm/npx usable immediately, not just after a new shell.
            eval "$(fnm env 2>/dev/null)" || true
            if [[ -n "$cap" ]]; then set_state "TAG_${cap}" "lts"; fi
            log_success "Node.js latest LTS installed"
            return 0
        fi
        log_error "fnm install --lts failed"
        return 1
    fi
    if has_cmd fnm && fnm list 2>/dev/null | grep -q "v${ver}"; then
        log_info "Node.js $ver already installed"; return 0
    fi
    if [[ "$DRY_RUN" == "1" ]]; then info "[dry-run] fnm install $ver"; return 0; fi
    if ! has_cmd fnm; then log_warn "fnm not on PATH — install fnm first"; warn "fnm is not on PATH; install lang.fnm first."; return 1; fi
    info "Installing Node.js $ver..."
    if fnm install "$ver"; then
        fnm default "$ver" >/dev/null 2>&1 || true
        # Make npm/npx usable immediately, not just after a new shell.
        eval "$(fnm env 2>/dev/null)" || true
        log_success "Node.js $ver installed"
        return 0
    fi
    log_error "fnm install $ver failed"
    return 1
}


install_ollama_model() {
    local model="$1"
    if has_cmd ollama && ollama list 2>/dev/null | grep -q "$model"; then
        log_info "$model already pulled"; return 0
    fi
    if [[ "$DRY_RUN" == "1" ]]; then info "[dry-run] ollama pull $model"; return 0; fi
    if ! has_cmd ollama; then log_warn "ollama not on PATH — install Ollama first"; return 1; fi
    info "Pulling $model (this is the slow one)..."
    if ollama pull "$model"; then log_success "$model pulled"; return 0; fi
    log_error "could not pull $model"
    return 1
}

install_manual() {
    local name="$1" instruction="$2" answer=""
    info "$name has no unattended installer on $(os_label)."
    step "$instruction"
    if [[ "$DRY_RUN" == "1" ]]; then
        info "[dry-run] $name would be left for you to install manually"
        return 0
    fi
    if [[ "$ASSUME_YES" == "1" ]] || [[ ! -t 0 ]]; then
        log_warn "$name skipped: install it manually, then re-run"
        return 2
    fi
    read -r -p "    Press Enter once installed, or type skip: " answer || answer="skip"
    if [[ "$answer" == "skip" ]]; then
        log_info "$name skipped by you"
        return 0
    fi
    log_success "$name marked as installed by you"
    return 0
}

# ── Actions ─────────────────────────────────────────────────────────────────
ask_text() {
    local prompt="$1" default="${2:-}" answer=""
    if [[ "$ASSUME_YES" == "1" ]] || [[ ! -t 0 ]]; then
        printf '%s' "$default"; return 0
    fi
    read -r -p "    $prompt " answer || answer=""
    printf '%s' "${answer:-$default}"
}

act_git_identity() {
    local cur_name cur_email name email
    if [[ "$DRY_RUN" == "1" ]]; then info "[dry-run] git config --global user.name / user.email"; return 0; fi
    if ! platform_git_ok; then
        warn "Git cannot run until the Xcode Command Line Tools are installed."
        return 1
    fi
    cur_name=$(git config --global user.name 2>/dev/null || true)
    cur_email=$(git config --global user.email 2>/dev/null || true)
    if [[ -n "$cur_name" ]] && [[ -n "$cur_email" ]]; then
        log_info "Git identity already set ($cur_name <$cur_email>)"; return 0
    fi
    info "Git needs a name and email on every commit."
    name=$(ask_text "Your name:" "${DEVSETUP_GIT_NAME:-}")
    if [[ -n "$name" ]]; then
        git config --global user.name "$name"
    else
        warn "No name given — set it later with: git config --global user.name \"Your Name\""
    fi
    email=$(ask_text "Your email:" "${DEVSETUP_GIT_EMAIL:-}")
    if [[ -n "$email" ]]; then
        git config --global user.email "$email"
    else
        warn "No email given — set it later with: git config --global user.email \"you@example.com\""
    fi
    if [[ -z "$name" ]] || [[ -z "$email" ]]; then
        warn "Git identity is incomplete; rerun without --yes, or set DEVSETUP_GIT_NAME and DEVSETUP_GIT_EMAIL."
        return 2
    fi
    log_success "Git identity configured"
    return 0
}

act_ssh_key() {
    local email
    if [[ -f "$HOME/.ssh/id_ed25519" ]]; then
        log_info "SSH key already exists at ~/.ssh/id_ed25519"; return 0
    fi
    if [[ "$DRY_RUN" == "1" ]]; then info "[dry-run] ssh-keygen -t ed25519"; return 0; fi
    email=$(platform_git_ok && git config --global user.email 2>/dev/null || printf 'user@localhost')
    mkdir -p "$HOME/.ssh" && chmod 700 "$HOME/.ssh"
    info "Creating an Ed25519 SSH key (no passphrase, so git can use it unattended)..."
    if ssh-keygen -t ed25519 -C "$email" -f "$HOME/.ssh/id_ed25519" -N "" >/dev/null 2>&1; then
        success "Key created."
        step "Public key (paste into GitHub → Settings → SSH keys):"
        printf '\n%s\n\n' "$(cat "$HOME/.ssh/id_ed25519.pub")"
        log_success "SSH key created"
        return 0
    fi
    log_error "ssh-keygen failed"
    return 1
}

act_workspace() {
    local base="$HOME/developer"
    if [[ "$DRY_RUN" == "1" ]]; then info "[dry-run] mkdir -p $base/..."; return 0; fi
    mkdir -p "$base"/personal "$base"/work "$base"/open-source \
             "$base"/data-stack "$base"/ai-experiments "$base"/automation "$base"/playground
    log_success "Workspace folders ready at $base"
    return 0
}

act_datastack() {
    local base="$HOME/developer/data-stack"
    local file="$base/docker-compose.yml"
    if [[ -f "$file" ]]; then
        log_info "Data stack file already exists"; return 0
    fi
    if [[ "$DRY_RUN" == "1" ]]; then info "[dry-run] write $file"; return 0; fi
    mkdir -p "$base"
    cat > "$file" <<'COMPOSE'
# Local dev data stack. Start:  docker compose up -d
# Stop: docker compose down      Wipe: docker compose down -v
services:
  postgres:
    image: postgres:16-alpine
    container_name: dev_postgres
    restart: unless-stopped
    ports: ["127.0.0.1:5432:5432"]
    environment:
      POSTGRES_USER: dev_user
      POSTGRES_PASSWORD: dev_password
      POSTGRES_DB: dev_database
    volumes: [postgres_data:/var/lib/postgresql/data]
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U dev_user"]
      interval: 5s
      timeout: 5s
      retries: 5

  mysql:
    image: mysql:8.0
    container_name: dev_mysql
    restart: unless-stopped
    ports: ["127.0.0.1:3306:3306"]
    environment:
      MYSQL_ROOT_PASSWORD: root_password
      MYSQL_DATABASE: dev_db
    volumes: [mysql_data:/var/lib/mysql]
    healthcheck:
      test: ["CMD", "mysqladmin", "ping", "-h", "localhost"]
      interval: 5s
      timeout: 5s
      retries: 5

  mariadb:
    image: mariadb:11
    container_name: dev_mariadb
    restart: unless-stopped
    ports: ["127.0.0.1:3307:3306"]
    environment:
      MARIADB_ROOT_PASSWORD: root_password
      MARIADB_DATABASE: maria_db
    volumes: [mariadb_data:/var/lib/mysql]
    healthcheck:
      test: ["CMD", "healthcheck.sh", "--connect", "--innodb_initialized"]
      interval: 5s
      timeout: 5s
      retries: 5

  redis:
    image: redis:7-alpine
    container_name: dev_redis
    restart: unless-stopped
    ports: ["127.0.0.1:6379:6379"]
    volumes: [redis_data:/data]
    healthcheck:
      test: ["CMD", "redis-cli", "ping"]
      interval: 5s
      timeout: 5s
      retries: 5

  chroma:
    image: chromadb/chroma:latest
    container_name: dev_chroma
    restart: unless-stopped
    ports: ["127.0.0.1:8000:8000"]
    environment:
      IS_PERSISTENT: "TRUE"
      PERSIST_DIRECTORY: /chroma/chroma
    volumes: [chroma_data:/chroma/chroma]

volumes:
  postgres_data:
  mysql_data:
  mariadb_data:
  redis_data:
  chroma_data:
COMPOSE
    log_success "Data stack written to $file"
    step "Start it with: cd ~/developer/data-stack && docker compose up -d"
    return 0
}

# Resolve a symlink chain without `readlink -f` (absent on macOS).
resolve_link() {
    local p="$1" d
    while [[ -L "$p" ]]; do
        d=$(cd "$(dirname "$p")" && pwd)
        p=$(readlink "$p")
        case "$p" in
            /*) ;;
            *)  p="$d/$p" ;;
        esac
    done
    printf '%s' "$p"
}

file_mode() {
    if stat -c %a "$1" >/dev/null 2>&1; then
        stat -c %a "$1"
    else
        stat -f %Lp "$1"      # BSD
    fi
}

# Replace one marked block in a dotfile. Everything outside the markers is
# kept, a timestamped backup is taken, symlinks are followed rather than
# replaced, and an unbalanced marker pair aborts without touching the file.
write_managed_block() {
    local file="$1" body="$2" target tmp starts ends mode
    if [[ "$DRY_RUN" == "1" ]]; then info "[dry-run] update managed block in $file"; return 0; fi

    target="$file"
    if [[ -L "$file" ]]; then
        target=$(resolve_link "$file")
        info "$file is a symlink, writing through to $target"
    fi

    starts=0; ends=0
    if [[ -f "$target" ]]; then
        starts=$(grep -c '^# >>> devsetup >>>' "$target" 2>/dev/null || true)
        ends=$(grep -c '^# <<< devsetup <<<' "$target" 2>/dev/null || true)
        if [[ "$starts" != "$ends" ]]; then
            error "$target has an unbalanced devsetup block ($starts start markers, $ends end markers)."
            warn "Fix or remove those markers, then re-run. The file was left untouched."
            return 1
        fi
        mode=$(file_mode "$target")
        cp "$target" "$target.bak.$(date +%Y%m%d-%H%M%S)"
    fi

    tmp="$target.devsetup.$$"
    if [[ -f "$target" ]]; then
        awk '
            /^# >>> devsetup >>>/ { skip=1; next }
            /^# <<< devsetup <<</ { skip=0; next }
            skip!=1 { print }
        ' "$target" > "$tmp"
    else
        : > "$tmp"
    fi

    {
        printf '\n# >>> devsetup >>> managed by devsetup, edits below are overwritten\n'
        printf '%s\n' "$body"
        printf '# <<< devsetup <<<\n'
    } >> "$tmp"

    if [[ -n "${mode:-}" ]]; then chmod "$mode" "$tmp" 2>/dev/null || true; fi
    mv "$tmp" "$target"
}

shell_block() {
    platform_shell_block
}

act_shell_profile() {
    local body profile
    body=$(shell_block)
    profile=$(platform_login_profile)
    write_managed_block "$profile" "$body"
    log_success "Shell profile updated ($profile; backup kept alongside the original)"
    step "Reload with: source $profile"
    return 0
}

act_brewfile() {
    platform_brewfile
}

act_mkcert_ca() {
    if [[ "$DRY_RUN" == "1" ]]; then info "[dry-run] mkcert -install"; return 0; fi
    if ! has_cmd mkcert; then log_warn "mkcert not installed — skipping"; return 1; fi
    info "Installing the local certificate authority..."
    if mkcert -install; then log_success "Local CA trusted"; return 0; fi
    log_warn "Could not trust the local CA (you may need to allow it in Keychain)"
    return 1
}



act_doctor() {
    info "Running the health report..."
    cmd_audit
    return 0
}

install_action() {
    case "$1" in
        git.identity)     act_git_identity ;;
        git.sshkey)       act_ssh_key ;;
        ws.dirs)          act_workspace ;;
        ws.datastack)     act_datastack ;;
        ws.shellprofile)  act_shell_profile ;;
        ws.brewfile)      act_brewfile ;;
        fin.mkcertca)     act_mkcert_ca ;;
        fin.defaults)     platform_defaults ;;
        fin.cleanup)      platform_cleanup ;;
        fin.doctor)       act_doctor ;;
        *)                log_warn "unknown action $1"; return 1 ;;
    esac
}

# ── Dispatch ────────────────────────────────────────────────────────────────
install_capability() {
    local cap="$1" name="$2" check="${3:-}" info_line type pkg extra
    info_line=$(effective_resolve "$cap")
    IFS='|' read -r type pkg extra <<< "$info_line"
    case "$type" in
        na)             log_info "$name is not available on $(os_label) — skipped"; return 0 ;;
        brew)           install_brew "$pkg" "$name" ;;
        brew-tap)       install_brew_tap "$pkg" "$name" "$extra" ;;
        cask)           install_cask "$pkg" "$name" ;;
        apt)            install_apt "$pkg" "$name" ;;
        snap)           install_snap "$pkg" "$name" "$extra" ;;
        snap-classic)   install_snap "$pkg" "$name" "--classic" ;;
        script)         install_script "$pkg" "$name" "$extra" ;;
        script-tag)     install_script_tag "$pkg" "$name" "$extra" "$cap" ;;
        git-clone)      install_git_clone "$pkg" "$name" "$extra" ;;
        npm-g)          install_npm_g "$pkg" "$name" ;;
        uv-py)          install_uv_py "$pkg" "$cap" ;;
        fnm-node)       install_fnm_node "$pkg" "$cap" ;;
        ollama-model)   install_ollama_model "$pkg" ;;
        chrome)         install_chrome "$pkg" ;;
        manual)         install_manual "$name" "$pkg" ;;
        action)         install_action "$pkg" ;;
        *)              log_warn "no installer for type '$type'"; return 1 ;;
    esac
}

# Some tools need one more step after the package lands (register a JDK with
# jenv, install git-lfs filters, start Ollama). Each platform decides.
post_install() { platform_post_install "$1"; }

# ── Revert plan ─────────────────────────────────────────────────────────────
# Read-only: prints the commands that would remove what devsetup installed.
# It never runs them. Useful for a test run on a real machine.
has_install_markers() {
    [[ -f "$STATE_FILE" ]] && grep -q '^INSTALLED_' "$STATE_FILE" 2>/dev/null
}

cmd_revert_plan() {
    local p i cap name mb desc tier check type pkg extra cmd found=0 attributed=0
    header "Revert plan"
    printf '  %s\n' "${DIM}Commands are printed only. Nothing is removed.${NC}"
    if has_install_markers; then
        attributed=1
    else
        warn "No install history found; this may list tools you installed yourself."
    fi
    for p in $(seq 1 10); do
        load_catalog "$p"
        local printed_phase=0
        for i in "${!CAT[@]}"; do
            IFS='|' read -r cap name mb desc tier check <<< "${CAT[$i]}"
            IFS='|' read -r type pkg extra <<< "$(effective_resolve "$cap")"
            [[ "$type" == "na" ]] && continue
            [[ "$type" == "action" ]] && continue
            # Once devsetup has recorded installs, trust only that history.
            if (( attributed == 1 )) && [[ "$(get_state "INSTALLED_${cap}")" != "1" ]]; then continue; fi
            # For package-manager types, ask the package manager. A tool that
            # happens to exist (Apple's /usr/bin/jq, for example) was not
            # installed by devsetup and must not appear in the revert plan.
            case "$type" in
                brew|cask|apt|snap|snap-classic)
                    if ! pkg_installed "$type" "$pkg"; then continue; fi
                    ;;
                npm-g)
                    if ! has_cmd npm || ! npm ls -g --depth=0 "$pkg" >/dev/null 2>&1; then continue; fi
                    ;;
                uv-py)
                    if [[ "$pkg" == "latest" ]]; then
                        if ! has_cmd uv || ! uv python list --only-installed --managed-python 2>/dev/null | grep -q 'cpython-'; then continue; fi
                    elif ! has_cmd uv || ! uv python list 2>/dev/null | grep -q "$pkg"; then continue; fi
                    ;;
                fnm-node)
                    if [[ "$pkg" == "lts" ]]; then
                        if ! has_cmd fnm || ! fnm list 2>/dev/null | grep -q 'lts-latest'; then continue; fi
                    elif ! has_cmd fnm || ! fnm list 2>/dev/null | grep -q "v${pkg}"; then continue; fi
                    ;;
                ollama-model)
                    if ! has_cmd ollama || ! ollama list 2>/dev/null | grep -q "$pkg"; then continue; fi
                    ;;
                *)
                    # Script, git-clone, manual and Chrome installs cannot be
                    # attributed safely to devsetup, so leave them out.
                    continue
                    ;;
            esac
            cmd=$(platform_revert_command "$cap" "$type" "$pkg" "$extra")
            [[ -z "$cmd" ]] && continue
            if (( printed_phase == 0 )); then
                printf '\n  %s\n' "${BOLD}${p}. $(phase_title "$p")${NC}"
                printed_phase=1
            fi
            printf '    %-28s %s\n' "$name" "$cmd"
            found=1
        done
    done
    printf '\n'
    if (( found == 0 )); then
        info "Nothing installed by devsetup was found."
    else
        info "Copy the lines you need. Package caches and config are left alone."
    fi
}

# Validate an --items list before any phase runs, so a typo fails fast instead
# of silently selecting nothing.
validate_item_filter() {
    local list="$1" tok cap found p
    list="${list//,/ }"
    for tok in $list; do
        tok=$(canonical_capability "$tok")
        found=0
        for p in $(seq 1 10); do
            load_catalog "$p"
            for cap in "${CAT[@]}"; do
                if [[ "${cap%%|*}" == "$tok" ]]; then found=1; break 2; fi
            done
        done
        if (( found == 0 )); then
            error "Unknown capability in --items: $tok"
            error "Run '$PROG --selfcheck' or see the phase list for valid keys."
            return 1
        fi
    done
    return 0
}

# ── The one interactive screen ──────────────────────────────────────────────
FAILED_SUMMARY=()

confirm() {
    local prompt="$1" answer=""
    if [[ "$ASSUME_YES" == "1" ]]; then return 0; fi
    if [[ ! -t 0 ]]; then return 1; fi
    read -r -p "  $prompt [Y/n] " answer || answer=""
    answer="${answer:-Y}"
    if [[ "$answer" =~ ^[Yy] ]]; then return 0; fi
    return 1
}

print_keys() {
    local mode="${1:-install}"
    printf '  %s\n' "${DIM}Add items    type the numbers:   3   ·   3 7   ·   3,7${NC}"
    printf '  %s\n' "${DIM}Remove one   minus in front:     -3${NC}"
    if [[ "$mode" == "update" ]]; then
        printf '  %s\n' "${DIM}all = everything   ·   none = nothing   ·   enter = update the ticked ones${NC}"
        printf '  %s\n' "${DIM}? = help   ·   q = quit without changing anything${NC}"
    else
        printf '  %s\n' "${DIM}all = everything   ·   none = nothing   ·   enter = install the ticked ones${NC}"
        printf '  %s\n' "${DIM}skip = skip this phase   ·   ? = help   ·   q = save and quit${NC}"
    fi
    printf '\n'
}

render_phase() {
    local p="$1" i item cap name mb desc tier check type pkg extra pin shown
    local box tierlabel sizeh idx total_mb=0 selected_n=0

    printf '\n'
    rule
    printf '  %s\n' "${CYAN}${BOLD}Phase ${p} of 10 · $(phase_title "$p")${NC}"
    rule
    printf '  %s\n' "${DIM}$(phase_outcome "$p")${NC}"
    printf '\n'

    for i in "${!CAT[@]}"; do
        item="${CAT[$i]}"
        IFS='|' read -r cap name mb desc tier check <<< "$item"
        IFS='|' read -r type pkg extra <<< "$(effective_resolve "$cap")"
        idx=$(( i + 1 ))

        case "${INST[$i]}" in
            1)   box="${GREEN}[ok]${NC}" ;;
            0)   if [[ "${SEL[$i]}" == "1" ]]; then box="${CYAN}[x] ${NC}"; else box="${DIM}[ ] ${NC}"; fi ;;
            -1)  box="${DIM}[--]${NC}" ;;
        esac

        if [[ "$tier" == "req" ]]; then tierlabel="REQUIRED"; else tierlabel=""; fi
        sizeh=$(human_mb "$mb")
        pin=$(pin_get "$cap")
        shown="$name"
        [[ -n "$pin" ]] && shown="$name [$pin]"

        if [[ "${INST[$i]}" == "1" ]]; then
            printf '  %2d %s %-28s %-9s %8s  %s\n' "$idx" "$box" "$shown" "$tierlabel" "$sizeh" "$desc"
        elif [[ "${INST[$i]}" == "-1" ]]; then
            printf '  %2d %s %-28s %-9s %8s  %s %s(not on %s)%s\n' "$idx" "$box" "$shown" "$tierlabel" "$sizeh" "$desc" "$DIM" "$(os_label)" "$NC"
        else
            printf '  %2d %s %-28s %-9s %8s  %s\n' "$idx" "$box" "$shown" "$tierlabel" "$sizeh" "$desc"
            if [[ "${SEL[$i]}" == "1" ]]; then
                total_mb=$(( total_mb + mb ))
                selected_n=$(( selected_n + 1 ))
            fi
        fi
    done

    printf '\n'
    printf '  %s\n' "${DIM}[ok] installed   [x] will install   [ ] skipped   [--] not on this OS${NC}"
    printf '\n'
    print_keys install
    printf '  %s\n' "Selected ${BOLD}${selected_n}${NC} item(s), about ${BOLD}$(human_mb "$total_mb")${NC}"
    printf '\n'
}

select_numbers() {
    local input="$1" tok num want
    input="${input//,/ }"
    for tok in $input; do
        want=1
        case "$tok" in
            -*) tok="${tok#-}"; want=0 ;;
            !*) tok="${tok#!}"; want=0 ;;
        esac
        case "$tok" in
            ''|*[!0-9]*)
                warn "'$tok' is not a number, try 3, or 3 7, or -3 to remove"
                continue
                ;;
        esac
        num=$(( tok - 1 ))
        if (( num < 0 )) || (( num >= ${#CAT[@]} )); then
            warn "There is no item $tok"
            continue
        fi
        if [[ "${INST[$num]}" == "-1" ]]; then
            info "Item $tok is not available on $(os_label)"
            continue
        fi
        if [[ "$want" == "1" ]] && [[ "${INST[$num]}" == "1" ]]; then
            info "Item $tok is already installed"
            continue
        fi
        if [[ "$want" == "1" ]]; then SEL[$num]=1; else SEL[$num]=0; fi
    done
    return 0
}

set_all() {
    local want="$1" i
    for i in "${!CAT[@]}"; do
        if [[ "${INST[$i]}" == "0" ]]; then SEL[$i]="$want"; fi
    done
}

# Python needs uv and Node needs fnm. Select the dependency automatically
# instead of failing when a selective --items list names only the runtime.
ensure_phase_deps() {
    local i cap want_python=0 want_node=0
    for i in "${!CAT[@]}"; do
        [[ "${SEL[$i]}" == "1" ]] || continue
        cap="${CAT[$i]%%|*}"
        case "$cap" in
            lang.python) want_python=1 ;;
            lang.node)   want_node=1 ;;
        esac
    done
    for i in "${!CAT[@]}"; do
        [[ "${INST[$i]}" == "0" ]] || continue
        cap="${CAT[$i]%%|*}"
        if (( want_python == 1 )) && [[ "$cap" == "lang.uv" ]]; then SEL[$i]=1; fi
        if (( want_node == 1 )) && [[ "$cap" == "lang.fnm" ]]; then SEL[$i]=1; fi
    done
}

run_phase() {
    local p="$1"
    load_catalog "$p"
    if (( ${#CAT[@]} == 0 )); then return 0; fi

    # Make an existing fnm Node usable in this shell even when Node was
    # installed by an earlier run and no new install happens now.
    ensure_node_env

    # Interactive mode renders its own phase header. Non-interactive runs need
    # one too, otherwise the output is an unlabelled stream of item lines.
    if [[ "$ASSUME_YES" == "1" ]] || [[ ! -t 0 ]]; then
        header "Phase $p · $(phase_title "$p")"
    fi

    SEL=(); INST=(); DEFAULT_SEL=()
    local i item cap name mb desc tier check type pkg extra over
    for i in "${!CAT[@]}"; do
        item="${CAT[$i]}"
        IFS='|' read -r cap name mb desc tier check <<< "$item"
        IFS='|' read -r type pkg extra <<< "$(effective_resolve "$cap")"
        if [[ "$type" == "na" ]]; then
            INST[$i]=-1; SEL[$i]=0; DEFAULT_SEL[$i]=0
        elif check_item "$check" "$type" "$pkg" "$cap"; then
            INST[$i]=1;  SEL[$i]=0; DEFAULT_SEL[$i]=0
        else
            INST[$i]=0
            if [[ "$ITEM_FILTER_GIVEN" == "1" ]]; then
                # An explicit --items list wins over preset tiers and profile
                # overrides; it is the caller saying "this exact thing".
                if item_matches_filter "$cap"; then SEL[$i]=1; else SEL[$i]=0; fi
            else
                over=$(profile_override "$cap")
                if [[ -n "$over" ]]; then
                    SEL[$i]="$over"
                elif is_skipped "$p" "$cap"; then
                    SEL[$i]=0
                elif tier_included "$tier"; then
                    SEL[$i]=1
                else
                    SEL[$i]=0
                fi
            fi
            DEFAULT_SEL[$i]="${SEL[$i]}"
        fi
    done

    local answer answer_trimmed count=0 total=0

    # The selection screen loops until the user presses enter with something
    # selected. Pressing enter on an empty list must not silently skip a phase.
    while :; do
        ensure_phase_deps
        if [[ "$ASSUME_YES" != "1" ]]; then
            render_phase "$p"
            read -r -p "  > " answer || answer=""
            # Trim the ends only. Stripping all whitespace would turn "3 7" into 37.
            answer_trimmed=$(printf '%s' "$answer" \
                | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' \
                | tr '[:upper:]' '[:lower:]')
            case "$answer_trimmed" in
                "")             : ;;
                all|a)          set_all 1 ;;
                none|n)         set_all 0 ;;
                skip|s)
                    info "Skipping this whole phase"
                    mark_phase_skipped "$p"
                    phase_set "$p" "SKIPPED"
                    return 0
                    ;;
                "?"|help)       phase_help ;;
                q|quit|exit)
                    info "Progress saved. Run the same command again to carry on."
                    exit 0
                    ;;
                *)              select_numbers "$answer" ;;
            esac
            # Anything other than a bare enter means "show me the list again".
            if [[ -n "$answer_trimmed" ]]; then continue; fi
        fi

        count=0; total=0
        for i in "${!CAT[@]}"; do
            if [[ "${INST[$i]}" == "0" ]] && [[ "${SEL[$i]}" == "1" ]]; then
                IFS='|' read -r cap name mb desc tier check <<< "${CAT[$i]}"
                count=$(( count + 1 )); total=$(( total + mb ))
            fi
        done

        if (( count > 0 )); then break; fi

        # Nothing selected. These are four very different situations:
        # everything installed, a phase outside this preset, an --items list
        # that does not reach this phase, or the user cleared the list.
        local all_installed=1 selectable=0 in_phase=0 i2 t2 cap2
        for i2 in "${!CAT[@]}"; do
            if [[ "${INST[$i2]}" != "1" ]]; then all_installed=0; fi
            IFS='|' read -r cap2 _ _ _ t2 _ <<< "${CAT[$i2]}"
            if [[ "$ITEM_FILTER_GIVEN" == "1" ]]; then
                if item_matches_filter "$cap2"; then
                    in_phase=1
                    if [[ "${INST[$i2]}" == "0" ]]; then selectable=1; fi
                fi
            else
                if [[ "${INST[$i2]}" == "0" ]]; then
                    if tier_included "$t2" || [[ "$PRESET_LEVEL" == "0" ]]; then
                        selectable=1
                    fi
                fi
            fi
        done

        if (( all_installed == 1 )); then
            success "Everything in this phase is already installed."
            record_skips "$p"
            phase_set "$p" "DONE"
            return 0
        fi

        if [[ "$ITEM_FILTER_GIVEN" == "1" ]] && (( in_phase == 0 )); then
            info "No --items entry belongs to this phase."
            record_skips "$p"
            phase_set "$p" "DONE"
            return 0
        fi

        if (( selectable == 0 )); then
            if [[ "$ITEM_FILTER_GIVEN" == "1" ]]; then
                info "The --items entry for this phase is already installed or unavailable."
            else
                info "Nothing in this phase is in scope for preset $PRESET."
            fi
            record_skips "$p"
            phase_set "$p" "DONE"
            return 0
        fi

        if [[ "$ASSUME_YES" == "1" ]] || [[ ! -t 0 ]]; then
            info "Nothing selected in this phase; skipping."
            record_skips "$p"
            phase_set "$p" "DONE"
            return 0
        fi

        warn "Nothing is selected."
        if confirm "Skip this phase and remember that?"; then
            record_skips "$p"
            phase_set "$p" "SKIPPED"
            return 0
        fi
        # Otherwise fall through and show the list again.
    done

    # Ask for versions only for items the user actually selected. A value from
    # --pin skips the prompt; a previously saved pin becomes the default.
    if [[ "$ASSUME_YES" != "1" ]] && [[ -t 0 ]]; then
        local vi cur v
        for vi in "${!CAT[@]}"; do
            if [[ "${INST[$vi]}" != "0" ]] || [[ "${SEL[$vi]}" != "1" ]]; then continue; fi
            IFS='|' read -r cap name mb desc tier check <<< "${CAT[$vi]}"
            versioned_cap "$cap" || continue
            pin_from_cli "$cap" && continue
            cur=$(pin_get "$cap")
            [[ -z "$cur" ]] && cur=$(pin_default "$cap")
            printf '\n  %s\n' "${BOLD}${name}${NC}"
            read -r -p "  Version [$cur]: " v || v=""
            v="${v//[[:space:]]/}"
            [[ -z "$v" ]] && v="$cur"
            if validate_pin "$cap" "$v"; then
                pin_set "$cap" "$v"
            else
                warn "Keeping $cur for $cap"
            fi
        done
    fi

    if ! confirm "Install $count item(s), about $(human_mb "$total")?"; then
        info "Skipped."
        record_skips "$p"
        phase_set "$p" "SKIPPED"
        return 0
    fi

    # Phase 4 installs npm globals; without Node.js from Phase 3 they cannot
    # work. Say so before the first failure instead of after five of them.
    if [[ "$p" == "4" ]] && ! has_cmd npm; then
        warn "npm is not available yet. Run '--phase 3' first, or these items will fail."
    fi

    local failed=0 done_n=0 rc=0
    for i in "${!CAT[@]}"; do
        if [[ "${INST[$i]}" == "0" ]] && [[ "${SEL[$i]}" == "1" ]]; then
            IFS='|' read -r cap name mb desc tier check <<< "${CAT[$i]}"
            done_n=$(( done_n + 1 ))
            printf '\n  %s\n' "${BOLD}(${done_n}/${count}) ${name}${NC}"
            rc=0
            install_capability "$cap" "$name" "$check" || rc=$?
            if (( rc == 2 )); then
                warn "$name needs your input; rerun without --yes or set the documented environment variables."
                NEEDS_INPUT_SUMMARY[${#NEEDS_INPUT_SUMMARY[@]}]="$cap"
            elif (( rc != 0 )); then
                failed=1
                FAILED_SUMMARY[${#FAILED_SUMMARY[@]}]="$cap"
            else
                if [[ "$DRY_RUN" != "1" ]]; then post_install "$cap"; fi
                if [[ "$check" != "never" ]] && [[ "$DRY_RUN" != "1" ]]; then
                    # An installer can exit 0 and still leave nothing behind
                    # (a skipped prompt, a no-op action). Believe the check.
                    IFS='|' read -r v_type v_pkg _ <<< "$(effective_resolve "$cap")"
                    if [[ "$v_type" != "na" ]] && ! check_item "$check" "$v_type" "$v_pkg" "$cap"; then
                        warn "$name reported success, but the check still fails"
                        failed=1
                        FAILED_SUMMARY[${#FAILED_SUMMARY[@]}]="$cap (installed but not detected)"
                    else
                        # Remember what devsetup installed, so --revert-plan does
                        # not suggest removing tools that were already here.
                        set_state "INSTALLED_${cap}" "1"
                    fi
                fi
            fi
        fi
    done

    record_skips "$p"
    if (( failed == 1 )); then
        phase_set "$p" "FAILED"
        warn "Some items failed. They stay selected, so re-running retries them."
    else
        phase_set "$p" "DONE"
        success "Phase $p finished."
    fi
    return 0
}

# "skip this phase" means every item in it, not just the ones that happened
# to be unticked, so the audit can report them as skipped instead of missing.
mark_phase_skipped() {
    local p="$1" i cap list=""
    if [[ "$DRY_RUN" == "1" ]]; then return 0; fi
    for i in "${!CAT[@]}"; do
        if [[ "${INST[$i]}" != "0" ]]; then continue; fi
        cap="${CAT[$i]}"
        cap="${cap%%|*}"
        list="${list}${cap},"
    done
    set_state "SKIP_PHASE_$p" "${list%,}"
}

record_skips() {
    local p="$1" skips="" i
    # Dry runs must not rewrite somebody's remembered choices.
    if [[ "$DRY_RUN" == "1" ]]; then return 0; fi
    # Only remember items the user actively removed. Items that were merely
    # out of scope for the chosen preset are left out, so raising the preset
    # later can still pick them up.
    for i in "${!CAT[@]}"; do
        if [[ "${INST[$i]}" == "0" ]] \
            && [[ "${SEL[$i]}" == "0" ]] \
            && [[ "${DEFAULT_SEL[$i]:-0}" == "1" ]]; then
            local cap
            cap="${CAT[$i]}"
            cap="${cap%%|*}"
            skips="${skips}${cap},"
        fi
    done
    set_state "SKIP_PHASE_$p" "${skips%,}"
}

phase_help() {
    cat <<'HELP'

  How this screen works

    3          add item 3 to the list
    3 7        add both
    3,7        same thing
    -3         remove item 3 from the list
    all        select everything that is not installed yet
    none       clear the whole list
    skip       skip this entire phase and remember that
    ?          this text
    q          save and quit; run the same command again to continue
    enter      install what is ticked

  Anything already installed shows [ok] and is never touched again.

HELP
}

# ── Update mode ─────────────────────────────────────────────────────────────
# Updating is a separate screen on purpose. The install checklist only ever
# adds things; this one only touches what is already installed, and lets you
# pick a subset. Nothing here can remove or downgrade a tool.

UPD_CAPS=()
UPD_NAMES=()
UPD_SEL=()
UPD_STATE=()        # 1 = update available · 0 = up to date · 2 = unknown

OUTDATED_BREW=""
OUTDATED_CASK=""
OUTDATED_APT=""
OUTDATED_SNAP=""

word_in() {
    case " $2 " in
        *" $1 "*) return 0 ;;
    esac
    return 1
}

# One query per backend instead of one per tool.
collect_outdated() {
    OUTDATED_BREW=""; OUTDATED_CASK=""; OUTDATED_APT=""; OUTDATED_SNAP=""
    if has_cmd brew; then
        OUTDATED_BREW=$(brew outdated --quiet 2>/dev/null | tr '\n' ' ' || true)
        OUTDATED_CASK=$(brew outdated --cask --quiet 2>/dev/null | tr '\n' ' ' || true)
    fi
    if has_cmd apt-get; then
        OUTDATED_APT=$(apt list --upgradable 2>/dev/null | cut -d/ -f1 | tr '\n' ' ' || true)
    fi
    if has_cmd snap; then
        OUTDATED_SNAP=$(snap refresh --list 2>/dev/null | tail -n +2 | awk '{print $1}' | tr '\n' ' ' || true)
    fi
}

update_capable() {
    case "$1" in
        brew|cask|apt|snap|snap-classic|brew-tap|npm-g|uv-py|fnm-node|ollama-model|chrome|script|script-tag) return 0 ;;
        *) return 1 ;;
    esac
}

update_state_of() {
    local type="$1" pkg="$2" extra="${3:-}" cap="${4:-}"
    local latest stored
    case "$type" in
        brew)              if word_in "$pkg" "$OUTDATED_BREW"; then printf '1'; else printf '0'; fi ;;
        brew-tap)          if word_in "$extra" "$OUTDATED_BREW"; then printf '1'; else printf '0'; fi ;;
        cask)              if word_in "$pkg" "$OUTDATED_CASK"; then printf '1'; else printf '0'; fi ;;
        apt)               if word_in "$pkg" "$OUTDATED_APT"; then printf '1'; else printf '0'; fi ;;
        snap|snap-classic) if word_in "$pkg" "$OUTDATED_SNAP"; then printf '1'; else printf '0'; fi ;;
        script-tag)
            stored=$(get_state "TAG_${cap}")
            latest=$(latest_github_tag "$pkg")
            if [[ -n "$latest" ]] && [[ "$latest" != "$stored" ]]; then printf '1'; else printf '2'; fi ;;
        uv-py)
            if [[ "$pkg" == "latest" ]]; then
                local want_minor want_patch have_patch
                want_minor=$(latest_python_version)
                want_patch=$(latest_python_patch "$want_minor")
                have_patch=$(installed_python_patch "$want_minor")
                if [[ -n "$want_patch" && -n "$have_patch" && "$want_patch" == "$have_patch" ]]; then
                    printf '0'
                elif [[ -n "$want_minor" ]] && uv_python_installed "$want_minor"; then
                    printf '1'
                else
                    printf '1'
                fi
            else
                printf '2'
            fi ;;
        fnm-node)
            if [[ "$pkg" == "lts" ]]; then
                local want_lts have_lts
                want_lts=$(latest_node_lts)
                have_lts=$(fnm_default_version)
                if [[ -n "$want_lts" && -n "$have_lts" && "$want_lts" != "$have_lts" ]]; then
                    printf '1'
                else
                    printf '0'
                fi
            else
                printf '2'
            fi ;;
        script)            printf '2' ;;
        *)                 printf '2' ;;   # no cheap way to ask, so do not guess
    esac
}

build_update_list() {
    UPD_CAPS=(); UPD_NAMES=(); UPD_SEL=(); UPD_STATE=()
    local p i item cap name mb desc tier check type pkg extra st n
    for p in $(seq 1 10); do
        load_catalog "$p"
        for i in "${!CAT[@]}"; do
            item="${CAT[$i]}"
            IFS='|' read -r cap name mb desc tier check <<< "$item"
            IFS='|' read -r type pkg extra <<< "$(effective_resolve "$cap")"
            if ! update_capable "$type"; then continue; fi
            if ! check_item "$check" "$type" "$pkg" "$cap"; then continue; fi
            st=$(update_state_of "$type" "$pkg" "$extra" "$cap")
            n=${#UPD_CAPS[@]}
            UPD_CAPS[$n]="$cap"
            UPD_NAMES[$n]="$name"
            UPD_STATE[$n]="$st"
            if [[ "$st" == "1" ]]; then UPD_SEL[$n]="1"; else UPD_SEL[$n]="0"; fi
        done
    done
}

render_update() {
    local i box status sel_n=0 out_n=0
    printf '\n'
    rule
    printf '  %s\n' "${CYAN}${BOLD}Update installed tools${NC}"
    rule
    printf '  %s\n' "${DIM}Only tools already on this machine are listed. Nothing is ever removed.${NC}"
    printf '\n'
    for i in "${!UPD_CAPS[@]}"; do
        if [[ "${UPD_SEL[$i]}" == "1" ]]; then
            box="${CYAN}[x] ${NC}"; sel_n=$(( sel_n + 1 ))
        else
            box="${DIM}[ ] ${NC}"
        fi
        case "${UPD_STATE[$i]}" in
            1) status="${YELLOW}update available${NC}"; out_n=$(( out_n + 1 )) ;;
            0) status="${DIM}up to date${NC}" ;;
            *) status="${DIM}installed${NC}" ;;
        esac
        printf '  %2d %s %-28s %s\n' "$(( i + 1 ))" "$box" "${UPD_NAMES[$i]}" "$status"
    done
    printf '\n'
    printf '  %s\n' "${DIM}[x] will update   [ ] left alone${NC}"
    printf '\n'
    print_keys update
    printf '  %s\n' "${BOLD}${out_n}${NC} with updates known, ${BOLD}${sel_n}${NC} selected"
    printf '\n'
}

select_update_numbers() {
    local input="$1" tok num want
    input="${input//,/ }"
    for tok in $input; do
        want=1
        case "$tok" in
            -*) tok="${tok#-}"; want=0 ;;
            !*) tok="${tok#!}"; want=0 ;;
        esac
        case "$tok" in
            ''|*[!0-9]*) warn "'$tok' is not a number"; continue ;;
        esac
        num=$(( tok - 1 ))
        if (( num < 0 )) || (( num >= ${#UPD_CAPS[@]} )); then
            warn "There is no item $tok"
            continue
        fi
        if [[ "$want" == "1" ]]; then UPD_SEL[$num]=1; else UPD_SEL[$num]=0; fi
    done
    return 0
}





upd_npm() {
    local pkg="$1" name="$2"
    if [[ "$DRY_RUN" == "1" ]]; then info "[dry-run] npm install -g $pkg@latest"; return 0; fi
    info "Updating $name..."
    if npm install -g "$pkg@latest" >/dev/null 2>&1; then
        log_success "$name updated"; return 0
    fi
    log_error "could not update $pkg"; return 1
}

upd_uv_py() {
    local ver="$1" cap="${2:-}" want_latest=0
    if [[ "$ver" == "latest" ]]; then want_latest=1; ver=$(latest_python_version); fi
    if [[ -z "$ver" ]]; then
        if [[ "$DRY_RUN" == "1" ]]; then
            info "[dry-run] uv python install --default (latest stable; resolved after uv is installed)"
            return 0
        fi
        log_error "could not resolve the latest Python version"
        error "Python needs uv to resolve the latest stable version."
        return 1
    fi
    if [[ "$DRY_RUN" == "1" ]]; then info "[dry-run] uv python install --default $ver"; return 0; fi
    info "Updating Python $ver..."
    if [[ "$want_latest" == "1" ]]; then
        # Upgrade the installed patch first, then make sure python3 points at it.
        uv python upgrade "$ver" >/dev/null 2>&1 || true
    fi
    if uv python install --default "$ver" >/dev/null 2>&1; then
        if [[ -n "$cap" ]]; then set_state "TAG_${cap}" "$ver"; fi
        log_success "Python $ver updated"; return 0
    fi
    log_error "could not update Python $ver"; return 1
}

upd_fnm_node() {
    local ver="$1" cap="${2:-}"
    if [[ "$ver" == "lts" ]]; then
        if [[ "$DRY_RUN" == "1" ]]; then info "[dry-run] fnm install --lts && fnm default lts-latest"; return 0; fi
        info "Updating Node.js latest LTS..."
        if fnm install --lts >/dev/null 2>&1; then
            fnm default lts-latest >/dev/null 2>&1 || true
            if [[ -n "$cap" ]]; then set_state "TAG_${cap}" "lts"; fi
            log_success "Node.js latest LTS updated"; return 0
        fi
        log_error "could not update Node.js latest LTS"; return 1
    fi
    if [[ "$DRY_RUN" == "1" ]]; then info "[dry-run] fnm install $ver"; return 0; fi
    info "Updating Node.js $ver..."
    if fnm install "$ver" >/dev/null 2>&1; then
        fnm default "$ver" >/dev/null 2>&1 || true
        log_success "Node.js $ver updated"; return 0
    fi
    log_error "could not update Node.js $ver"; return 1
}

upd_model() {
    local model="$1"
    if [[ "$DRY_RUN" == "1" ]]; then info "[dry-run] ollama pull $model"; return 0; fi
    info "Refreshing $model (this is the slow one)..."
    if ollama pull "$model" >/dev/null 2>&1; then
        log_success "$model refreshed"; return 0
    fi
    log_error "could not refresh $model"; return 1
}


update_capability() {
    local cap="$1" name="$2" line type pkg extra
    line=$(effective_resolve "$cap")
    IFS='|' read -r type pkg extra <<< "$line"
    case "$type" in
        brew)              upd_brew "$pkg" "$name" ;;
        brew-tap)          upd_brew "$extra" "$name" ;;
        cask)              upd_cask "$pkg" "$name" ;;
        apt)               upd_apt "$pkg" "$name" ;;
        snap|snap-classic) upd_snap "$pkg" "$name" ;;
        npm-g)             upd_npm "$pkg" "$name" ;;
        uv-py)             upd_uv_py "$pkg" "$cap" ;;
        fnm-node)          upd_fnm_node "$pkg" "$cap" ;;
        ollama-model)      upd_model "$pkg" ;;
        chrome)            upd_chrome ;;
        script)            install_script "$pkg" "$name" "$extra" ;;
        script-tag)        install_script_tag "$pkg" "$name" "$extra" "$cap" ;;
        *)                 log_warn "no update path for type '$type'"; return 1 ;;
    esac
}

update_help() {
    cat <<'HELP'

  How the update screen works

    3          add item 3 to the update list
    3 7        add both
    -3         leave item 3 alone
    all        select every installed tool listed
    none       clear the list
    ?          this text
    q          quit
    enter      update what is ticked

  Only tools that are already installed appear here. A tool with a known
  update is ticked for you; the rest are unticked until you ask for them.

HELP
}

run_update() {
    if [[ "$DRY_RUN" != "1" ]]; then
        info "Checking for updates..."
    fi
    collect_outdated
    build_update_list

    if (( ${#UPD_CAPS[@]} == 0 )); then
        warn "Nothing on this machine can be updated by this script yet."
        printf '\n'
        return 0
    fi

    local answer trimmed i count=0 failed=0
    while :; do
        render_update
        read -r -p "  > " answer || answer=""
        trimmed=$(printf '%s' "$answer" \
            | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' \
            | tr '[:upper:]' '[:lower:]')
        case "$trimmed" in
            "")       break ;;
            all|a)
                for i in "${!UPD_CAPS[@]}"; do UPD_SEL[$i]=1; done
                ;;
            none|n)
                for i in "${!UPD_CAPS[@]}"; do UPD_SEL[$i]=0; done
                ;;
            "?"|help) update_help ;;
            q|quit|exit) info "Nothing was updated."; return 0 ;;
            *)        select_update_numbers "$answer" ;;
        esac
        if [[ -n "$trimmed" ]]; then continue; fi
    done

    for i in "${!UPD_CAPS[@]}"; do
        if [[ "${UPD_SEL[$i]}" == "1" ]]; then count=$(( count + 1 )); fi
    done

    if (( count == 0 )); then
        info "Nothing selected, so nothing was updated."
        return 0
    fi

    if ! confirm "Update $count tool(s)?"; then
        info "Cancelled."
        return 0
    fi

    local done_n=0 cap name
    for i in "${!UPD_CAPS[@]}"; do
        if [[ "${UPD_SEL[$i]}" != "1" ]]; then continue; fi
        cap="${UPD_CAPS[$i]}"
        name="${UPD_NAMES[$i]}"
        done_n=$(( done_n + 1 ))
        printf '\n  %s\n' "${BOLD}(${done_n}/${count}) ${name}${NC}"
        if ! update_capability "$cap" "$name"; then
            failed=$(( failed + 1 ))
            FAILED_SUMMARY[${#FAILED_SUMMARY[@]}]="update: $cap"
        fi
    done

    printf '\n'
    if (( failed == 0 )); then
        success "All $count selected tool(s) updated."
    else
        warn "$failed of $count could not be updated. See $LOG_FILE"
    fi
    printf '\n'
}

# ── Presets ─────────────────────────────────────────────────────────────────
pick_preset() {
    printf '\n'
    rule
    printf '  %s\n' "${CYAN}${BOLD}How much do you want?${NC}"
    rule
    printf '  %s\n' "${DIM}You can still change every single item afterwards.${NC}"
    printf '\n'
    printf '   1  Starter     ~3.5 GB   essentials only, best for a first machine\n'
    printf '   2  Standard    ~7 GB     adds Java, databases, IntelliJ   %s\n' "${GREEN}(recommended)${NC}"
    printf '   3  Full        ~9 GB     everything except local AI models\n'
    printf '   4  AI          ~16 GB    Standard plus local language models\n'
    printf '   5  Custom      pick every item yourself\n'
    printf '\n'

    local choice=""
    if [[ "$ASSUME_YES" == "1" ]] || [[ ! -t 0 ]]; then
        return 0
    fi
    read -r -p "  Choose [1-5, enter = 2]: " choice || choice=""
    case "${choice:-2}" in
        1) PRESET="starter";  PRESET_LEVEL=1 ;;
        2) PRESET="standard"; PRESET_LEVEL=2 ;;
        3) PRESET="full";     PRESET_LEVEL=3 ;;
        4) PRESET="ai";       PRESET_LEVEL=4 ;;
        5) PRESET="custom";   PRESET_LEVEL=0 ;;
        *) PRESET="standard"; PRESET_LEVEL=2 ;;
    esac
}

preset_level() {
    case "$1" in
        starter)  printf '1' ;;
        standard) printf '2' ;;
        full)     printf '3' ;;
        ai)       printf '4' ;;
        custom)   printf '0' ;;
        *)        printf '2' ;;
    esac
}

# ── Phase 0: preflight ──────────────────────────────────────────────────────
run_preflight() {
    header "Phase 0 · Ready to install"

    local free_gb=0 sysver
    free_gb=$(df -Pk "$HOME" 2>/dev/null | awk 'NR==2 { print int($4 / 1048576) }' || printf '0')
    if [[ "$OS" == "macos" ]]; then
        sysver=$(sw_vers -productVersion 2>/dev/null || uname -r)
    else
        sysver=$(uname -r)
    fi
    info "System:   $(os_label) $sysver on $ARCH"
    info "Free disk: ${free_gb} GB"
    if [[ "$DRY_RUN" == "1" ]]; then
        info "Log:      (dry run — nothing is written)"
        info "Progress: (dry run — nothing is saved)"
    else
        info "Log:      $LOG_FILE"
        info "Progress: $STATE_FILE"
    fi

    if (( free_gb > 0 )) && (( free_gb < 15 )); then
        warn "Less than 15 GB free. A Standard install needs about 7 GB plus room to work."
        if ! confirm "Continue anyway?"; then exit 3; fi
    fi

    platform_preflight

    if [[ "$DRY_RUN" == "1" ]]; then
        success "Dry run: the Phase 0 plan was shown; nothing was changed."
        return 0
    fi
    phase_set 0 "DONE"
    success "Phase 0 complete — this machine can install things now."
}

show_status() {
    printf '\n'
    rule
    printf '  %s\n' "${CYAN}${BOLD}Progress${NC}   preset: ${PRESET}   $(os_label)"
    rule
    local p st icon
    for p in $(seq 0 10); do
        st=$(phase_status "$p")
        case "$st" in
            DONE)    icon="${GREEN}ok  ${NC}" ;;
            FAILED)  icon="${RED}fail${NC}" ;;
            SKIPPED) icon="${DIM}skip${NC}" ;;
            *)       icon="${DIM}--  ${NC}" ;;
        esac
        printf '  %s  %-2s  %-34s %s\n' "$icon" "$p" "$(phase_title "$p")" "$st"
    done
    printf '\n'
}

cmd_audit() {
    local p i item cap name mb desc tier check type pkg extra
    local ok=0 missing=0 unavailable=0 skipped=0
    printf '\n'
    rule
    printf '  %s\n' "${CYAN}${BOLD}Audit of this machine${NC}   $(os_label)   $(date '+%Y-%m-%d %H:%M')"
    rule
    for p in $(seq 1 10); do
        load_catalog "$p"
        local printed=0
        for i in "${!CAT[@]}"; do
            item="${CAT[$i]}"
            IFS='|' read -r cap name mb desc tier check <<< "$item"
            if ! item_matches_filter "$cap"; then continue; fi
            if (( printed == 0 )); then
                printf '\n  %s\n' "${BOLD}${p}. $(phase_title "$p")${NC}"
                printed=1
            fi
            IFS='|' read -r type pkg extra <<< "$(effective_resolve "$cap")"
            if [[ "$type" == "na" ]]; then
                unavailable=$(( unavailable + 1 ))
                printf '       %s %-28s %s\n' "${DIM}--${NC}" "$name" "${DIM}not on this OS${NC}"
            elif check_item "$check" "$type" "$pkg" "$cap"; then
                ok=$(( ok + 1 ))
                printf '       %s %-28s %s\n' "${GREEN}ok${NC}" "$name" "${DIM}installed${NC}"
            elif is_skipped "$p" "$cap"; then
                skipped=$(( skipped + 1 ))
                printf '       %s %-28s %s\n' "${DIM}--${NC}" "$name" "${DIM}skipped by you${NC}"
            else
                missing=$(( missing + 1 ))
                printf '       %s %-28s %s\n' "${YELLOW}..${NC}" "$name" "missing"
            fi
        done
    done
    printf '\n'
    rule
    printf '  installed %s   missing %s   skipped %s   unavailable %s\n' \
        "$ok" "$missing" "$skipped" "$unavailable"
    printf '  Fix the missing ones by re-running: %s\n' "$PROG"
    rule
    printf '\n'
}

cmd_health() {
    local p i item cap name mb desc tier check type pkg extra
    local ok total grand_ok=0 grand_total=0 line
    printf '\n'
    rule
    printf '  %s\n' "${CYAN}${BOLD}Health of this machine${NC}   $(os_label)"
    rule
    for p in $(seq 1 10); do
        load_catalog "$p"
        ok=0; total=0
        for i in "${!CAT[@]}"; do
            item="${CAT[$i]}"
            IFS='|' read -r cap name mb desc tier check <<< "$item"
            IFS='|' read -r type pkg extra <<< "$(effective_resolve "$cap")"
            if [[ "$type" == "na" ]]; then continue; fi
            if [[ "$check" == "never" ]]; then continue; fi
            if ! item_matches_filter "$cap"; then continue; fi
            if is_skipped "$p" "$cap"; then continue; fi
            total=$(( total + 1 ))
            if check_item "$check" "$type" "$pkg" "$cap"; then ok=$(( ok + 1 )); fi
        done
        grand_ok=$(( grand_ok + ok ))
        grand_total=$(( grand_total + total ))
        if (( total == 0 )); then continue; fi
        if (( ok == total )); then
            line="${GREEN}ok${NC}"
        else
            line="${YELLOW}${ok}/${total}${NC}"
        fi
        printf '   %-2s %-34s %s\n' "$p" "$(phase_title "$p")" "$line"
    done
    printf '\n'
    if (( grand_total > 0 )); then
        printf '  %d of %d checked items are installed.\n' "$grand_ok" "$grand_total"
    fi
    rule
}

verify_state_integrity() {
    local p i item cap name mb desc tier check type pkg extra stale
    for p in $(seq 1 10); do
        if [[ "$(phase_status "$p")" != "DONE" ]]; then continue; fi
        load_catalog "$p"
        stale=0
        for i in "${!CAT[@]}"; do
            item="${CAT[$i]}"
            IFS='|' read -r cap name mb desc tier check <<< "$item"
            IFS='|' read -r type pkg extra <<< "$(effective_resolve "$cap")"
            if [[ "$type" == "na" ]]; then continue; fi
            if [[ "$check" == "never" ]]; then continue; fi
            if is_skipped "$p" "$cap"; then continue; fi
            # Out-of-scope for the current preset means "not yet", not "missing".
            if ! tier_included "$tier"; then continue; fi
            if ! check_item "$check" "$type" "$pkg" "$cap"; then stale=1; break; fi
        done
        if [[ "$stale" == "1" ]]; then
            phase_set "$p" "PENDING"
            warn "Phase $p was marked done but something is missing — queued again."
        fi
    done
}

# ── Profile export / import ─────────────────────────────────────────────────
cmd_export() {
    local out="${1:-$PROFILE_FILE}" p i item cap name mb desc tier check pin
    local tmp="$out.tmp.$$"
    if [[ "$DRY_RUN" == "1" ]]; then
        info "[dry-run] would write a profile to $out"
        step "Nothing was written."
        return 0
    fi
    mkdir -p "$(dirname "$out")"
    {
        printf '# devsetup profile v1\n'
        printf '# os\t%s\n' "$(os_label)"
        printf '# preset\t%s\n' "$PRESET"
        printf '# created\t%s\n' "$(date '+%Y-%m-%d %H:%M:%S')"
        printf '# ver\t%s\n' "$VERSION"
        printf 'capability\tselected\tversion\n'
        for p in $(seq 1 10); do
            load_catalog "$p"
            for i in "${!CAT[@]}"; do
                item="${CAT[$i]}"
                IFS='|' read -r cap name mb desc tier check <<< "$item"
                IFS='|' read -r x_type x_pkg _ <<< "$(effective_resolve "$cap")"
                pin=$(pin_get "$cap")
                if [[ "$x_type" == "na" ]]; then
                    printf '%s\t0\t%s\n' "$cap" "$pin"
                elif check_item "$check" "$x_type" "$x_pkg" "$cap"; then
                    printf '%s\t1\t%s\n' "$cap" "$pin"     # you already have it
                elif is_skipped "$p" "$cap"; then
                    printf '%s\t0\t%s\n' "$cap" "$pin"     # you said no
                elif tier_included "$tier"; then
                    printf '%s\t1\t%s\n' "$cap" "$pin"     # your preset asks for it
                else
                    printf '%s\t0\t%s\n' "$cap" "$pin"
                fi
            done
        done
    } > "$tmp"
    mv "$tmp" "$out"
    success "Profile written to $out"
    step "Apply it on another machine with: $PROG --import $out"
    return 0
}

cmd_import() {
    local file="$1" line cap val ver rest orig_cap count=0
    if [[ ! -f "$file" ]]; then error "No such profile: $file"; return 1; fi
    while IFS= read -r line; do
        case "$line" in
            capability*) continue ;;
            \#*) continue ;;
            '') continue ;;
        esac
        ver=""
        case "$line" in
            *$'\t'*$'\t'*)
                rest="${line%$'\t'*}"
                ver="${line##*$'\t'}"
                cap="${rest%%$'\t'*}"
                val="${rest##*$'\t'}"
                ;;
            *)
                cap="${line%%$'\t'*}"
                val="${line##*$'\t'}"
                ;;
        esac
        val="${val%$'\r'}"
        ver="${ver%$'\r'}"
        orig_cap="$cap"
        cap=$(canonical_capability "$cap")
        if [[ -z "$ver" ]]; then
            case "$orig_cap" in
                lang.python312) ver="3.12" ;;
                lang.node22)    ver="22" ;;
                lang.java21)    ver="21" ;;
            esac
        fi
        if [[ -n "$cap" ]]; then
            OVERRIDES="${OVERRIDES}|${cap}=${val}|"
            if [[ -n "$ver" ]] && validate_pin "$cap" "$ver"; then
                pin_set "$cap" "$ver"
            fi
            count=$(( count + 1 ))
        fi
    done < "$file"
    success "Loaded $count choices from $file"
    step "Those choices now override the preset for this run."
    return 0
}

# ── Project requirements check ──────────────────────────────────────────────
# Some capabilities are OS-specific but mean the same thing. If the native
# one is unavailable here, point the user at the equivalent.
cap_alias() {
    local cap="$1" line type
    line=$(resolve "$cap")
    type="${line%%|*}"
    if [[ "$type" != "na" ]]; then
        printf '%s' "$cap"
        return 0
    fi
    case "$cap" in
        ops.orbstack) printf 'ops.docker' ;;
        *)            printf '' ;;
    esac
}

cmd_project() {
    local dir="${1:-.}" need="" file nodever="" nodeeng="" pyver="" pyreq=""
    local pat cap found=0 missing=0
    printf '\n'
    rule
    printf '  %s\n' "${CYAN}${BOLD}What this project needs${NC}   $dir"
    rule

    file="$dir/.nvmrc"
    if [[ -f "$file" ]]; then
        nodever=$(head -n 1 "$file" | tr -d 'v\r\n ')
        step "Node pinned to $nodever by .nvmrc"
    fi
    file="$dir/package.json"
    if [[ -f "$file" ]]; then
        step "Node project detected (package.json)"
        need="${need}lang.fnm "
        [[ -z "$nodever" ]] && need="${need}lang.node "
        nodeeng=$(sed -nE 's/.*"node"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/p' "$file" | head -n 1)
        if grep -q '"pnpm"' "$file" 2>/dev/null; then need="${need}js.pnpm "; fi
        if grep -q '"typescript"' "$file" 2>/dev/null; then need="${need}js.typescript "; fi
    fi
    file="$dir/.python-version"
    if [[ -f "$file" ]]; then
        pyver=$(head -n 1 "$file" | tr -d '\r\n ')
        step "Python pinned to $pyver by .python-version"
    fi
    file="$dir/pyproject.toml"
    if [[ -f "$file" ]]; then
        step "Python project detected (pyproject.toml)"
        need="${need}lang.uv "
        [[ -z "$pyver" ]] && need="${need}lang.python "
        pyreq=$(sed -nE 's/^[[:space:]]*requires-python[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' "$file" | head -n 1)
    fi
    if [[ -f "$dir/docker-compose.yml" ]] || [[ -f "$dir/compose.yaml" ]]; then
        step "Docker Compose file found"
        need="${need}ops.orbstack "
    fi
    [[ -f "$dir/Dockerfile" ]] && { step "Dockerfile found"; need="${need}ops.orbstack "; }
    [[ -d "$dir/.git" ]] && { step "Git repository"; need="${need}git.core git.gh "; }

    printf '\n'
    if [[ -z "$need" ]] && [[ -z "$nodever" ]] && [[ -z "$nodeeng" ]] && [[ -z "$pyver" ]] && [[ -z "$pyreq" ]]; then
        info "Nothing recognised. This check knows package.json, pyproject.toml, .nvmrc, .python-version, Dockerfile and compose files."
        return 0
    fi

    for cap in $need; do
        cap=$(cap_alias "$cap")
        if [[ -z "$cap" ]]; then continue; fi
        if has_capability "$cap"; then
            printf '  %s %s\n' "${GREEN}ok${NC}" "$cap"
            found=$(( found + 1 ))
        else
            printf '  %s %s  %s\n' "${YELLOW}..${NC}" "$cap" "missing"
            missing=$(( missing + 1 ))
        fi
    done

    if [[ -n "$nodever" ]]; then
        pat="${nodever//./\\.}"
        if has_cmd fnm && fnm list 2>/dev/null | grep -qE "v${pat}([.][0-9]|[[:space:]]|$)"; then
            printf '  %s Node %s (from .nvmrc)\n' "${GREEN}ok${NC}" "$nodever"
        else
            printf '  %s Node %s (from .nvmrc)  %s\n' "${YELLOW}..${NC}" "$nodever" "missing"
            step "Install it with: fnm install $nodever"
            missing=$(( missing + 1 ))
        fi
    fi
    if [[ -n "$nodeeng" ]]; then
        step "Node engines.node: $nodeeng"
        pat=$(printf '%s' "$nodeeng" | grep -oE '[0-9]+(\.[0-9]+)*' | head -n 1 || true)
        if [[ -n "$pat" ]] && has_cmd fnm && fnm list 2>/dev/null | grep -qE "v${pat//./\\.}([.][0-9]|[[:space:]]|$)"; then
            printf '  %s Node %s (from engines.node)\n' "${GREEN}ok${NC}" "$pat"
        elif [[ -n "$pat" ]]; then
            printf '  %s Node %s (from engines.node)  %s\n' "${YELLOW}..${NC}" "$pat" "missing"
            step "Install it with: fnm install $pat"
            missing=$(( missing + 1 ))
        fi
    fi
    if [[ -n "$pyver" ]]; then
        if has_cmd uv && uv python find "$pyver" >/dev/null 2>&1; then
            printf '  %s Python %s (from .python-version)\n' "${GREEN}ok${NC}" "$pyver"
        else
            printf '  %s Python %s (from .python-version)  %s\n' "${YELLOW}..${NC}" "$pyver" "missing"
            step "Install it with: uv python install $pyver"
            missing=$(( missing + 1 ))
        fi
    fi
    if [[ -n "$pyreq" ]]; then
        step "Python requires-python: $pyreq"
        pat=$(printf '%s' "$pyreq" | grep -oE '3\.[0-9]+' | head -n 1 || true)
        if [[ -n "$pat" ]] && has_cmd uv && uv python find "$pat" >/dev/null 2>&1; then
            printf '  %s Python %s (from requires-python)\n' "${GREEN}ok${NC}" "$pat"
        elif [[ -n "$pat" ]]; then
            printf '  %s Python %s (from requires-python)  %s\n' "${YELLOW}..${NC}" "$pat" "missing"
            step "Install it with: uv python install $pat"
            missing=$(( missing + 1 ))
        fi
    fi
    printf '\n'
    if (( missing == 0 )); then
        success "This machine has everything the project asks for."
    else
        warn "$missing requirement(s) missing. Run '$PROG' and tick them, or use --preset standard."
    fi
    printf '\n'
    if (( missing > 0 )); then return 4; fi
    return 0
}

has_capability() {
    local cap="$1" line type pkg extra p found=0
    for p in $(seq 1 10); do
        load_catalog "$p"
        local i item check name mb desc tier
        for i in "${!CAT[@]}"; do
            item="${CAT[$i]}"
            IFS='|' read -r _c name mb desc tier check <<< "$item"
            if [[ "${item%%|*}" == "$cap" ]]; then
                IFS='|' read -r type pkg extra <<< "$(effective_resolve "$cap")"
                if [[ "$type" == "na" ]]; then return 1; fi
                if check_item "$check" "$type" "$pkg" "$cap"; then return 0; fi
                return 1
            fi
        done
    done
    return 1
}

# ── Self check ──────────────────────────────────────────────────────────────
# Invariant test for the catalog: unique capability keys, a valid tier, a
# numeric size, a recognisable check expression, and a resolver that is not
# "na" on every platform. Catches typos that would otherwise show up as a
# silently greyed-out row.
cmd_selfcheck() {
    local p i cap name mb desc tier check t_mac t_lin kind problems=0 total=0
    local seen=" "
    printf '\n'
    rule
    printf '  %s\n' "${CYAN}${BOLD}Self-check${NC}"
    rule
    for p in $(seq 1 10); do
        load_catalog "$p"
        for i in "${!CAT[@]}"; do
            IFS='|' read -r cap name mb desc tier check <<< "${CAT[$i]}"
            total=$(( total + 1 ))

            case " $seen " in
                *" $cap "*)
                    printf '  %s %-28s duplicate capability key\n' "${RED}fail${NC}" "$cap"
                    problems=$(( problems + 1 ))
                    ;;
            esac
            seen="${seen}${cap} "

            if [[ "$tier" != "req" && "$tier" != "1" && "$tier" != "2" && "$tier" != "3" && "$tier" != "4" ]]; then
                printf '  %s %-28s invalid tier "%s"\n' "${RED}fail${NC}" "$cap" "$tier"
                problems=$(( problems + 1 ))
            fi
            if [[ ! "$mb" =~ ^[0-9]+$ ]]; then
                printf '  %s %-28s size is not a number ("%s")\n' "${RED}fail${NC}" "$cap" "$mb"
                problems=$(( problems + 1 ))
            fi

            kind="${check%%:*}"
            case "$kind" in
                cmd|pkg|app|file|marker|node|py|model|gitcfg|java|never) ;;
                *)
                    printf '  %s %-28s unknown check kind "%s"\n' "${RED}fail${NC}" "$cap" "$kind"
                    problems=$(( problems + 1 ))
                    ;;
            esac

            t_mac=$(resolve_macos "$cap"); t_mac="${t_mac%%|*}"
            t_lin=$(resolve_linux "$cap"); t_lin="${t_lin%%|*}"
            if [[ "$t_mac" == "na" ]] && [[ "$t_lin" == "na" ]]; then
                printf '  %s %-28s resolves to na on every OS\n' "${RED}fail${NC}" "$cap"
                problems=$(( problems + 1 ))
            fi
        done
    done
    printf '\n  %d capabilities checked, %d problem(s)\n' "$total" "$problems"
    rule
    printf '\n'
    if (( problems > 0 )); then return 1; fi
    return 0
}

# ── Help ────────────────────────────────────────────────────────────────────
print_help() {
    cat <<HELP
devsetup $VERSION — set up a developer machine, on your terms

USAGE
  $PROG                      guided setup (recommended)
  $PROG --preset starter     choose how much to install up front
  $PROG --phase 3            run just one phase
  $PROG --items a,b          install or audit only these capability keys
  $PROG --pin cap=version    pin a runtime (lang.python=3.12, lang.node=22, lang.java=21)
  $PROG --audit              what is installed, what is missing
  $PROG --selfcheck          validate the catalog (no changes)
  $PROG --update             update installed tools, pick which ones
  $PROG --project [dir]      what does this repo need
  $PROG --export [file]      save your choices for another machine
  $PROG --import <file>      apply saved choices
  $PROG --dry-run            show the plan, change nothing
  $PROG --revert-plan        print removal commands for what is installed
  $PROG --status             phase progress
  $PROG --verify             re-check and fix stale progress
  $PROG --reset              forget everything and start over
  $PROG -y, --yes            no prompts, use the preset as-is
  $PROG -h, --help           this text

READ-ONLY MODES
  --help, --version, --audit, --selfcheck, --status, --project, --export,
  --revert-plan and --dry-run never create state, a log or a profile.

PRESETS
  starter    ~3.5 GB   essentials only, best for a first machine
  standard   ~7 GB     adds Java, databases, an IDE
  full       ~9 GB     everything except local AI models
  ai         ~16 GB    standard plus local language models
  custom     nothing preselected except the required items

EXIT CODES
  0 done   1 error   3 prerequisites missing   4 project requirement missing

Re-running is always safe: installed items are detected and skipped, items
you unticked are remembered, and nothing is ever removed.

State:   $STATE_FILE
Profile: $PROFILE_FILE
HELP
}

# ── Menu ────────────────────────────────────────────────────────────────────
menu() {
    printf '\n'
    rule
    printf '  %s\n' "${CYAN}${BOLD}Developer machine setup${NC}   v$VERSION"
    printf '  %s\n' "${DIM}$(os_label) · $ARCH · Homebrew/apt checked during setup${NC}"
    rule
    printf '\n'
    printf '  %s\n' "${BOLD}What do you want to do?${NC}"
    printf '\n'
    printf '   1  Set up this machine            guided, safe, recommended\n'
    printf '   2  Check what is installed        read-only, changes nothing\n'
    printf '   3  Update installed tools         pick which ones, no removals\n'
    printf '   4  Finish or repair               retry what failed or was skipped\n'
    printf '   5  Check project needs            run inside a repo\n'
    printf '   6  Save my setup                  one file, for your next machine\n'
    printf '   7  Apply a saved setup            from a profile file\n'
    printf '   8  Advanced                       one phase, dry-run, reset\n'
    printf '\n'

    local choice=""
    if [[ ! -t 0 ]]; then
        choice="1"
    else
        read -r -p "  Choose [1-8, enter = 1]: " choice || choice=""
        choice="${choice:-1}"
    fi

    case "$choice" in
        1) if [[ "${PRESET_GIVEN:-0}" == "1" ]]; then do_setup 0; else do_setup 1; fi ;;
        2) cmd_audit ;;
        3) run_update ;;
        4) do_setup 0 ;;
        5) read -r -p "  Directory [.]: " d || d="."; cmd_project "${d:-.}" ;;
        6) cmd_export "$PROFILE_FILE" ;;
        7) read -r -p "  Profile file: " f || f=""; if [[ -n "$f" ]]; then cmd_import "$f"; do_setup 0; fi ;;
        8) menu_advanced ;;
        *) do_setup 1 ;;
    esac
}

menu_advanced() {
    printf '\n'
    printf '   1  Dry run          show what would install\n'
    printf '   2  One phase        run a single phase by number\n'
    printf '   3  Status           phase progress\n'
    printf '   4  Verify           re-check and fix stale progress\n'
    printf '   5  Export profile\n'
    printf '   6  Reset progress\n'
    printf '\n'
    local c="" p=""
    read -r -p "  Choose: " c || c=""
    case "$c" in
        1) DRY_RUN=1; do_setup 1 ;;
        2) read -r -p "  Phase number (1-10): " p || p=""; do_phase_filter "${p}" ;;
        3) show_status ;;
        4) verify_state_integrity; show_status ;;
        5) cmd_export "$PROFILE_FILE" ;;
        6) do_reset ;;
        *) info "Nothing chosen." ;;
    esac
}

do_phase_filter() {
    local p="$1"
    case "$p" in
        ''|*[!0-9]*) error "Phase must be a number 1-10"; return 1 ;;
    esac
    if (( p < 1 )) || (( p > 10 )); then error "Phase must be between 1 and 10"; return 1; fi
    if [[ "$(phase_status 0)" != "DONE" ]]; then run_preflight; fi
    run_phase "$p"
    show_status
    if (( ${#FAILED_SUMMARY[@]} > 0 )); then return 1; fi
    return 0
}

do_reset() {
    if [[ "$DRY_RUN" == "1" ]]; then
        info "[dry-run] would clear $STATE_FILE"
        return 0
    fi
    if [[ "$ASSUME_YES" != "1" ]]; then
        if ! confirm "Forget all saved progress? Installed tools stay installed."; then
            info "Cancelled."; return 0
        fi
    fi
    rm -f "$STATE_FILE"
    touch "$STATE_FILE"
    success "Progress cleared. Nothing was uninstalled."
}

do_setup() {
    local ask_preset="$1"
    bootstrap_path

    # A phase marked done at tier 1 is not done at tier 3. Re-check before the
    # loop so raising the preset actually installs the newly in-scope tools.
    verify_state_integrity

    if [[ "$ask_preset" == "1" ]]; then
        pick_preset
    else
        PRESET_LEVEL=$(preset_level "$PRESET")
    fi
    if [[ "$DRY_RUN" != "1" ]]; then set_state "PRESET" "$PRESET"; fi

    if [[ "$(phase_status 0)" != "DONE" ]]; then
        run_preflight
    else
        info "Phase 0 already done."
    fi

    local p st
    for p in $(seq 1 10); do
        st=$(phase_status "$p")
        if [[ "$st" == "DONE" ]]; then continue; fi
        if [[ "$st" == "SKIPPED" ]]; then continue; fi
        run_phase "$p"
    done

    print_summary
}

print_summary() {
    printf '\n'
    rule
    if [[ "$DRY_RUN" == "1" ]]; then
        printf '  %s\n' "${CYAN}${BOLD}Dry run complete${NC}"
    else
        printf '  %s\n' "${CYAN}${BOLD}Done${NC}"
    fi
    rule

    if [[ "$DRY_RUN" == "1" ]]; then
        printf '  %s\n' "${DIM}Nothing was installed, changed or saved.${NC}"
        printf '  %s\n' "${DIM}Run again without --dry-run to install the plan above.${NC}"
        printf '\n'
    fi

    if [[ "$DRY_RUN" != "1" ]]; then
        show_status
        cmd_health
    fi

    if (( ${#FAILED_SUMMARY[@]} > 0 )); then
        HAD_FAILURE=1
        printf '  %s\n' "${YELLOW}These did not install. Re-run to retry them:${NC}"
        local f
        for f in "${FAILED_SUMMARY[@]}"; do printf '     - %s\n' "$f"; done
        printf '\n'
    fi

    if (( ${#NEEDS_INPUT_SUMMARY[@]} > 0 )); then
        printf '  %s\n' "${YELLOW}These need input and were left unchanged:${NC}"
        local n
        for n in "${NEEDS_INPUT_SUMMARY[@]}"; do printf '     - %s\n' "$n"; done
        printf '       Set DEVSETUP_GIT_NAME and DEVSETUP_GIT_EMAIL, or rerun without --yes.\n'
        printf '\n'
    fi

    if [[ "$DRY_RUN" == "1" ]]; then
        printf '  %s\n' "${BOLD}Nothing to do yet${NC}"
        printf '     Re-run without --dry-run to apply this plan.\n'
        printf '\n'
        return 0
    fi

    printf '  %s\n' "${BOLD}Next steps${NC}"
    if [[ "$(platform_login_profile)" == "$HOME/.zshrc" ]]; then
        printf '     1. Reload your shell:      source ~/.zshrc\n'
    else
        printf '     1. Reload your shell:      source %s\n' "$(platform_login_profile)"
    fi
    printf '     2. Sign in to GitHub:      gh auth login\n'
    printf '     3. Add your SSH key:       cat ~/.ssh/id_ed25519.pub\n'
    printf '        paste it at https://github.com/settings/keys\n'
    printf '     4. Start local databases:  cd ~/developer/data-stack && docker compose up -d\n'
    printf '     5. Check this machine:     %s --audit\n' "$PROG"
    printf '\n'
    printf '  Log:   %s\n' "$LOG_FILE"
    printf '  State: %s\n' "$STATE_FILE"
    printf '\n'

    local q
    for q in $(seq 0 10); do
        if [[ "$(phase_status "$q")" == "FAILED" ]]; then HAD_FAILURE=1; fi
    done
}

# ── Main ────────────────────────────────────────────────────────────────────
main() {
    # Never run the whole thing as root: the remote installers, npm globals
    # and profile edits would all land in /root instead of the user's account.
    if [[ "$(id -u)" == "0" ]] && [[ "${DEVSETUP_ALLOW_ROOT:-0}" != "1" ]]; then
        error "Run this as your normal user, not with sudo or as root."
        error "It asks for sudo only where a package manager needs it."
        exit 1
    fi

    # --dry-run has to be known before platform_detect, because the OS override
    # is only honoured during a rehearsal.
    local a
    for a in "$@"; do
        if [[ "$a" == "--dry-run" ]]; then DRY_RUN=1; fi
    done
    if [[ "$DRY_RUN" == "1" ]]; then READ_ONLY=1; fi

    platform_detect

    # Restore the preset from the last run so a re-run behaves the same way.
    local saved
    saved=$(get_state "PRESET")
    if [[ -n "$saved" ]]; then
        PRESET="$saved"
        PRESET_LEVEL=$(preset_level "$saved")
    fi

    # First pass: read every flag. Nothing is executed until the whole command
    # line is understood, so `--phase 3 --dry-run` cannot install anything.
    local mode="" project_arg="" export_arg="" import_arg="" phase_arg="" items_arg="" pin_args=""
    while (( $# > 0 )); do
        case "$1" in
            -h|--help)    mode="help";    shift ;;
            --version)    mode="version"; shift ;;
            --audit)      mode="audit";   shift ;;
            --selfcheck)  mode="selfcheck"; shift ;;
            --update)     mode="update";  shift ;;
            --status)     mode="status";  shift ;;
            --verify)     mode="verify";  shift ;;
            --reset)      mode="reset";   shift ;;
            --revert-plan) mode="revert"; shift ;;
            --dry-run)    DRY_RUN=1; READ_ONLY=1; shift ;;
            -y|--yes)     ASSUME_YES=1;   shift ;;
            --items|--only)
                if [[ -z "${2:-}" ]]; then error "$1 needs a comma-separated list of capability keys"; exit 1; fi
                items_arg="$2"; ITEM_FILTER_GIVEN=1; shift 2 ;;
            --pin)
                if [[ -z "${2:-}" ]]; then error "--pin needs cap=version (e.g. lang.python=3.12)"; exit 1; fi
                pin_args="${pin_args} ${2}"; shift 2 ;;
            --project)
                mode="project"
                if [[ -n "${2:-}" ]]; then project_arg="$2"; shift 2; else project_arg="."; shift; fi
                ;;
            --export)
                mode="export"
                if [[ -n "${2:-}" ]]; then export_arg="$2"; shift 2; else export_arg="$PROFILE_FILE"; shift; fi
                ;;
            --import)
                if [[ -z "${2:-}" ]]; then error "--import needs a file"; exit 1; fi
                import_arg="$2"; shift 2 ;;
            --phase)
                if [[ -z "${2:-}" ]]; then error "--phase needs a number 1-10"; exit 1; fi
                mode="phase"; phase_arg="$2"; shift 2 ;;
            --preset)
                case "${2:-}" in
                    starter|standard|full|ai|custom) ;;
                    *) error "--preset needs starter|standard|full|ai|custom"; exit 1 ;;
                esac
                PRESET="$2"
                PRESET_LEVEL=$(preset_level "$2")
                PRESET_GIVEN=1
                shift 2
                ;;
            *)
                error "Unknown option: $1"
                print_help
                exit 1
                ;;
        esac
    done

    # Modes that only read must never create state, a log or a profile.
    case "$mode" in
        help|version|audit|selfcheck|status|project|export|revert) READ_ONLY=1 ;;
    esac

    init_paths
    load_pins
    bootstrap_path

    # --pin is validated before any phase runs. In a dry run it only affects
    # this process; a real run also records it in the state file.
    if [[ -n "$pin_args" ]]; then
        for _pin in $(printf '%s' "$pin_args" | tr ',' ' '); do
            [[ -z "$_pin" ]] && continue
            if [[ "$_pin" != *=* ]]; then error "--pin needs cap=version: $_pin"; exit 1; fi
            _cap=$(canonical_capability "${_pin%%=*}")
            _ver="${_pin#*=}"
            if ! validate_pin "$_cap" "$_ver"; then exit 1; fi
            pin_cli_put "$_cap" "$_ver"
            pin_set "$_cap" "$_ver"
        done
    fi

    # A capability filter is validated before any phase runs, so a typo fails
    # immediately instead of silently selecting nothing.
    if [[ "$ITEM_FILTER_GIVEN" == "1" ]]; then
        ITEM_FILTER=""
        for _token in $(printf '%s' "$items_arg" | tr ',' ' '); do
            ITEM_FILTER="${ITEM_FILTER} $(canonical_capability "$_token")"
        done
        if ! validate_item_filter "$items_arg"; then exit 1; fi
    fi

    if [[ "${PRESET_GIVEN:-0}" == "1" ]] && [[ "$DRY_RUN" != "1" ]] && [[ "$READ_ONLY" != "1" ]]; then
        set_state "PRESET" "$PRESET"
    fi

    # A phase run without a terminal cannot answer the final confirmation.
    if [[ "$mode" == "phase" ]] && [[ ! -t 0 ]] && [[ "$ASSUME_YES" != "1" ]]; then
        error "No terminal attached for --phase. Add --yes to run it unattended."
        exit 1
    fi

    # Second pass: dispatch. Flags are fully known by now.
    case "$mode" in
        help)     print_help; exit 0 ;;
        version)  printf '%s %s\n' "$PROG" "$VERSION"; exit 0 ;;
        audit)    cmd_audit; exit 0 ;;
        selfcheck) cmd_selfcheck; exit $? ;;
        update)   run_update; if (( ${#FAILED_SUMMARY[@]} > 0 )); then exit 1; fi; exit 0 ;;
        status)   NO_WRITE=1; verify_state_integrity; show_status; exit 0 ;;
        verify)   verify_state_integrity; show_status; exit 0 ;;
        reset)    do_reset; exit 0 ;;
        project)  cmd_project "$project_arg"; exit $? ;;
        export)   cmd_export "$export_arg"; exit 0 ;;
        revert)   cmd_revert_plan; exit 0 ;;
        phase)    do_phase_filter "$phase_arg"; exit $? ;;
    esac

    if [[ -n "$import_arg" ]]; then
        cmd_import "$import_arg"
        do_setup 0
    elif [[ "$ASSUME_YES" == "1" ]] || [[ -n "${DEVSETUP_NO_MENU:-}" ]]; then
        if [[ "$DRY_RUN" == "1" ]]; then
            printf '\n  Log:   (dry run — no log written)\n'
            printf '  State: (dry run — progress not saved)\n'
        else
            printf '\n  Log:   %s\n' "$LOG_FILE"
            printf '  State: %s\n' "$STATE_FILE"
        fi
        do_setup 0
    elif [[ ! -t 0 ]]; then
        error "No terminal attached. Use -y to run without prompts."
        exit 1
    else
        if [[ "$DRY_RUN" == "1" ]]; then
            printf '\n  Log:   (dry run — no log written)\n'
            printf '  State: (dry run — progress not saved)\n'
        else
            printf '\n  Log:   %s\n' "$LOG_FILE"
            printf '  State: %s\n' "$STATE_FILE"
        fi
        if [[ "$DRY_RUN" == "1" ]]; then
            printf '  %s\n' "${YELLOW}DRY RUN, nothing will be installed or changed.${NC}"
        fi
        menu
    fi

    if (( HAD_FAILURE )); then exit 1; fi
    exit 0
}

# The test harness sources this file to reach the functions directly.
if [[ "${DEVSETUP_SOURCE_ONLY:-0}" != "1" ]]; then
    main "$@"
fi
