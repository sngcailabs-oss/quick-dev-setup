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
#  devsetup.sh  —  one interactive setup for a developer machine
#  macOS · Linux · WSL                                        v1.0.1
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
#      with a timestamped backup first. --dry-run changes no state, installs
#      no catalog item and writes no profile. The single exception is the jq
#      bootstrap: if a reader is missing, jq is installed when the package
#      manager already exists. Read-only and dry-run modes never start a
#      system setup; they fall back to python3 instead.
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

VERSION="1.0.1"
PROG="devsetup"

DRY_RUN=0
ASSUME_YES=0
PRESET="standard"
PRESET_LEVEL=2
PRESET_GIVEN=0
NO_WRITE=0
READ_ONLY=0
HAD_FAILURE=0
RUN_TRACK=0
RUN_END_LOGGED=0
RUN_OUTCOME=""
ITEM_FILTER=""
ITEM_FILTER_GIVEN=0
# Version pins: "|lang.python=3.12|lang.node=22|". PINS holds persisted and
# run-time pins; PIN_CLI remembers only the ones passed on the command line, so
# the interactive prompt can skip those.
PINS=""
PIN_CLI=""
EXTRAS=""
EXTRA_CLI=""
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
error()   { printf '%s\n' "${RED}X${NC}   $*"; [[ -n "${LOG_FILE:-}" ]] && log_error "$*"; return 0; }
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
    # The log records the user's machine details and full command lines; keep
    # the state directory and the log private to the account that owns them.
    local old_umask
    old_umask=$(umask)
    umask 077
    mkdir -p "$STATE_DIR"
    chmod 700 "$STATE_DIR" 2>/dev/null || true
    touch "$STATE_FILE"
    chmod 600 "$STATE_FILE" 2>/dev/null || true
    LOG_FILE="$STATE_DIR/setup-$(date +%Y%m%d-%H%M%S)-$$.log"
    touch "$LOG_FILE"
    chmod 600 "$LOG_FILE" 2>/dev/null || true
    umask "$old_umask"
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

# Record how the run ended and show the log file by name and full path. This is
# called when setup completes and when the user quits from a phase checklist.
log_run_end() {
    local reason="$1" name
    if [[ "$DRY_RUN" == "1" || -z "${LOG_FILE:-}" || "$LOG_FILE" == "/dev/null" ]]; then
        printf '  Log:   (no log written for this run)\n'
        RUN_END_LOGGED=1
        return 0
    fi
    name=$(basename "$LOG_FILE")
    log "run ended: $reason"
    log "log file: $name"
    log "log path: $LOG_FILE"
    printf '  Log file: %s\n' "$name"
    printf '  Log path: %s\n' "$LOG_FILE"
    RUN_END_LOGGED=1
}

# EXIT/signal fallback for runs that stop before a normal quit or summary.
on_exit() {
    local rc=$?
    if [[ "${RUN_TRACK:-0}" != "1" || "${RUN_END_LOGGED:-0}" == "1" ]]; then
        return 0
    fi
    local reason="${RUN_OUTCOME:-}"
    if [[ -z "$reason" ]]; then
        if (( rc == 0 )); then
            reason="complete"
        else
            reason="failed (exit $rc)"
        fi
    fi
    log_run_end "$reason" || true
    return 0
}

# Flat key=value store. Rewritten with grep + append rather than `sed -i`,
# because BSD sed needs `-i ''` and GNU sed rejects it. One less portability trap.
get_state() {
    local key="$1" line
    line=$(grep "^${key}=" "$STATE_FILE" 2>/dev/null | head -n 1 || true)
    printf '%s' "${line#*=}"
}

set_state() {
    local key="$1" val="$2" tmp old_umask
    tmp="$STATE_FILE.tmp.$$"
    # The rewrite replaces the file init_paths created with 0600; use the same
    # private mode so saved progress never becomes group/world-readable.
    old_umask=$(umask)
    umask 077
    grep -v "^${key}=" "$STATE_FILE" > "$tmp" 2>/dev/null || true
    printf '%s=%s\n' "$key" "$val" >> "$tmp"
    mv "$tmp" "$STATE_FILE"
    umask "$old_umask"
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

# ── Read-only cache isolation ───────────────────────────────────────────────
# A rehearsal (--dry-run) and a read-only verb (--audit) must not leave caches
# behind in the real home, but they still have to see what is installed. Point
# uv, Homebrew, XDG caches/state and fnm's per-shell state at one throwaway
# directory and remove it on exit. FNM_DIR is only redirected when it does not
# exist yet: it holds installed Node versions, not a cache, so moving an
# existing one would hide that install from the plan.
DRY_RUN_TMP=""
dry_run_cleanup() {
    if [[ -n "${DRY_RUN_TMP:-}" && -d "$DRY_RUN_TMP" ]]; then
        rm -rf "$DRY_RUN_TMP"
    fi
}

isolate_cache_writes() {
    if [[ "$DRY_RUN" != "1" ]] && [[ "$READ_ONLY" != "1" ]]; then return 0; fi
    DRY_RUN_TMP=$(mktemp -d "${TMPDIR:-/tmp}/devsetup-dry-run.XXXXXX") || {
        DRY_RUN_TMP=""
        return 0
    }
    export UV_CACHE_DIR="$DRY_RUN_TMP/uv-cache"
    export HOMEBREW_CACHE="$DRY_RUN_TMP/homebrew-cache"
    export XDG_CACHE_HOME="$DRY_RUN_TMP/cache"
    # npm writes debug logs under its cache directory even for `npm ls`; keep
    # those out of $HOME so a read-only plan leaves nothing behind.
    export npm_config_cache="$DRY_RUN_TMP/npm-cache"
    # STATE_DIR was resolved from XDG_STATE_HOME when this file was sourced, so
    # moving it only affects fnm's per-shell state, not devsetup's own state.
    export XDG_STATE_HOME="$DRY_RUN_TMP/state"
    if [[ ! -d "${FNM_DIR:-$HOME/.local/share/fnm}" ]]; then
        export FNM_DIR="$DRY_RUN_TMP/fnm"
    fi
    mkdir -p "$UV_CACHE_DIR" "$HOMEBREW_CACHE" "$XDG_CACHE_HOME" "$XDG_STATE_HOME" "$npm_config_cache"
    # A read-only run never sets the run-tracking EXIT trap, so this one is the
    # only EXIT handler that can be installed.
    trap 'dry_run_cleanup' EXIT
}

# ── PATH bootstrap ──────────────────────────────────────────────────────────
# platform_bootstrap_path() adds the package manager and keg-only paths.
bootstrap_path() {
    # The self-test builds a fake PATH so host installs cannot satisfy checks.
    # The platform layers add Homebrew/linuxbrew paths by absolute location,
    # which would put the host back on PATH; this test-only switch skips that.
    if [[ "${DEVSETUP_TEST_NO_PLATFORM_PATH:-0}" != "1" ]]; then
        platform_bootstrap_path
    fi
    export PATH="$HOME/.local/share/fnm:$HOME/.local/bin:$HOME/.cargo/bin:$HOME/.bun/bin:$HOME/go/bin:$HOME/.jenv/bin:$PATH"
    # uv can put its python3 shims outside ~/.local/bin when XDG_DATA_HOME is
    # customised. Ask uv where they are instead of assuming.
    if has_cmd uv; then
        local uvbin
        uvbin=$(uv python dir --bin 2>/dev/null || true)
        if [[ -n "$uvbin" && -d "$uvbin" ]]; then
            case ":$PATH:" in
                *":$uvbin:"*) ;;
                *) PATH="$uvbin:$PATH" ;;
            esac
            export PATH
        fi
    fi
}

# ── Catalog (catalog.json) ───────────────────────────────────────────────────
# One JSON file is the source of truth for phases, items, checks and per-OS
# installers. The shell reads it with jq; PowerShell uses ConvertFrom-Json.
DEVSETUP_ROOT="${DEVSETUP_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
CATALOG_FILE="${DEVSETUP_CATALOG:-$DEVSETUP_ROOT/catalog.json}"
CATALOG_TSV=""
PHASE_TITLE=()
PHASE_OUTCOME=()

require_jq() {
    if [[ "${DEVSETUP_NO_JQ:-0}" != "1" ]] && has_cmd jq; then return 0; fi
    error "jq is required for this catalog operation."
    step "Install it first: brew install jq (macOS) or sudo apt-get install jq (Linux)."
    return 1
}

# Read-only modes fall back to Python when jq is absent, but the startup
# bootstrap below still tries to install jq first. Python 3 remains a
# best-effort fallback for hosts where the install cannot complete.
catalog_reader() {
    if [[ "${DEVSETUP_NO_JQ:-0}" != "1" ]] && has_cmd jq; then
        printf 'jq'
    elif has_cmd python3; then
        printf 'python3'
    fi
}

require_catalog_reader() {
    if [[ -n "$(catalog_reader)" ]]; then return 0; fi
    error "A JSON reader is required to read catalog.json."
    step "Install jq (brew install jq / sudo apt-get install jq) or python3."
    return 1
}

jq_bootstrap_skipped() {
    [[ "${DEVSETUP_NO_JQ:-0}" == "1" || "${DEVSETUP_SKIP_JQ_INSTALL:-0}" == "1" ]]
}

# Install jq through the platform package manager. The force flag bypasses the
# dry-run guard: the bootstrap is a prerequisite, not part of the plan, so a
# rehearsal still needs a real reader before it can read the catalog.
install_jq() {
    case "$OS" in
        macos)
            if ! has_cmd brew; then
                # Homebrew is the only supported backend here. A real install
                # may run Phase 0 to get it, but a read-only command or a
                # rehearsal must not start a system setup just to read the
                # catalog; fall back to Python instead.
                if [[ "$DRY_RUN" == "1" || "$READ_ONLY" == "1" ]]; then return 1; fi
                run_preflight || return 1
                bootstrap_path
            fi
            has_cmd brew || return 1
            install_brew jq "jq" 1
            ;;
        linux|wsl)
            if has_cmd apt-get; then
                # A fresh image may have no package lists yet.
                if ! install_apt jq "jq" 1; then
                    DEBIAN_FRONTEND=noninteractive run_sudo apt-get update >/dev/null 2>&1 || true
                    install_apt jq "jq" 1
                fi
            elif has_cmd snap; then
                install_snap jq "jq" "" 1
            else
                return 1
            fi
            ;;
        *)
            return 1
            ;;
    esac
}

# jq is the first runtime dependency: install it before the first catalog read
# on every OS, including read-only and dry-run invocations. If the install
# cannot complete, Python 3 still reads the catalog; only a host with neither
# reader stops.
ensure_jq() {
    if has_cmd jq; then return 0; fi
    if jq_bootstrap_skipped; then
        if has_cmd python3; then return 0; fi
        require_jq || return 1
    fi
    info "jq is required to read catalog.json. Installing it first..."
    if install_jq; then
        bootstrap_path
        if has_cmd jq; then
            success "jq installed."
            return 0
        fi
    fi
    if has_cmd python3; then
        warn "Could not install jq automatically; continuing with the python3 fallback."
        return 0
    fi
    error "Could not install jq automatically and python3 is not available."
    step "Install it yourself: brew install jq (macOS) or sudo apt-get install jq (Linux)."
    return 1
}

catalog_python_rows() {
    # -B keeps the fallback read-only: on macOS the system Python otherwise
    # writes its stdlib bytecode cache into $HOME/Library/Caches/com.apple.python,
    # which would make --audit and --dry-run leave state behind on a fresh host.
    python3 -B - "$CATALOG_FILE" "$1" <<'PY'
import json
import sys

path, mode = sys.argv[1], sys.argv[2]
with open(path, encoding='utf-8') as fh:
    data = json.load(fh)
if data.get('version') != 1 or not isinstance(data.get('phases'), list):
    raise SystemExit(1)


def clean(value):
    return str(value if value is not None else '').replace('\t', ' ').replace('\n', ' ')


def install(phase_item, os_name, field):
    return (phase_item.get('install', {}).get(os_name, {}) or {}).get(field, '')


if mode == 'phases':
    for phase in data['phases']:
        print('\t'.join(clean(x) for x in (phase.get('id'), phase.get('title'), phase.get('outcome'))))
else:
    for phase in data['phases']:
        for item in phase.get('items', []):
            version = item.get('version', {}) or {}
            print('\t'.join(clean(x) for x in (
                phase.get('id'), item.get('capability'), item.get('name'),
                item.get('size_mb'), item.get('description'), item.get('tier'),
                item.get('check'), item.get('check_windows') or item.get('check'),
                install(item, 'macos', 'type') or 'na', install(item, 'macos', 'package'), install(item, 'macos', 'extra'),
                install(item, 'linux', 'type') or 'na', install(item, 'linux', 'package'), install(item, 'linux', 'extra'),
                install(item, 'windows', 'type') or 'na', install(item, 'windows', 'package'), install(item, 'windows', 'extra'),
                version.get('default', ''), version.get('latest', ''), version.get('lts', ''),
                version.get('stable', ''), 'true' if version.get('pin') else 'false', version.get('source', ''),
                item.get('post_install', ''),
            )))
PY
}

load_catalog_data() {
    local reader
    require_catalog_reader || return 1
    if [[ ! -f "$CATALOG_FILE" ]]; then
        error "catalog.json not found: $CATALOG_FILE"
        return 1
    fi
    reader=$(catalog_reader)
    if [[ "$reader" == "jq" ]]; then
        if ! jq -e '.version == 1 and (.phases | type == "array")' "$CATALOG_FILE" >/dev/null 2>&1; then
            error "catalog.json is not valid (version 1 expected)"
            return 1
        fi
        CATALOG_TSV=$(jq -r '
            .phases[] as $p
            | $p.items[]
            | [
                $p.id, .capability, .name, (.size_mb|tostring), .description, .tier,
                .check, (.check_windows // .check),
                (.install.macos.type // "na"), (.install.macos.package // ""), (.install.macos.extra // ""),
                (.install.linux.type // "na"), (.install.linux.package // ""), (.install.linux.extra // ""),
                (.install.windows.type // "na"), (.install.windows.package // ""), (.install.windows.extra // ""),
                (.version.default // ""), (.version.latest // ""), (.version.lts // ""),
                (.version.stable // ""), ((.version.pin // false)|tostring), (.version.source // ""),
                (.post_install // "")
              ]
            | @tsv
        ' "$CATALOG_FILE")
    else
        if ! CATALOG_TSV=$(catalog_python_rows items); then
            error "catalog.json is not valid (version 1 expected)"
            return 1
        fi
    fi
    PHASE_TITLE=(); PHASE_OUTCOME=()
    while IFS=$'\t' read -r id title outcome; do
        PHASE_TITLE[id]="$title"
        PHASE_OUTCOME[id]="$outcome"
    done < <(if [[ "$reader" == "jq" ]]; then
        jq -r '.phases[] | [.id, .title, .outcome] | @tsv' "$CATALOG_FILE"
    else
        catalog_python_rows phases
    fi)
}

catalog_row() {
    printf '%s\n' "$CATALOG_TSV" | awk -F'\t' -v c="$1" '$2==c{print; exit}'
}

catalog_phase_rows() {
    printf '%s\n' "$CATALOG_TSV" | awk -F'\t' -v p="$1" '$1==p'
}

load_catalog() {
    CAT=()
    local phase="$1" cap name mb desc tier check rest
    while IFS=$'\t' read -r _p cap name mb desc tier check rest; do
        [[ -n "$cap" ]] || continue
        CAT[${#CAT[@]}]="$cap|$name|$mb|$desc|$tier|$check"
    done < <(catalog_phase_rows "$phase")
}

phase_title() {
    if [[ "$1" == "0" ]]; then printf 'Ready to install'; return; fi
    printf '%s' "${PHASE_TITLE[$1]:-}"
}
phase_outcome() { printf '%s' "${PHASE_OUTCOME[$1]:-}"; }

# Catalog row fields (0-based indices):
# 0 phase 1 cap 2 name 3 mb 4 desc 5 tier 6 check 7 check_windows
# 8 mac_type 9 mac_pkg 10 mac_extra 11 linux_type 12 linux_pkg 13 linux_extra
# 14 win_type 15 win_pkg 16 win_extra 17 v_default 18 v_latest 19 v_lts
# 20 v_stable 21 v_pin 22 v_source 23 post_install
catalog_version() {
    local cap="$1" field="$2" row
    row=$(catalog_row "$cap")
    [[ -n "$row" ]] || return 0
    local -a f
    IFS=$'\x1f' read -r -a f <<< "${row//$'\t'/$'\x1f'}"
    case "$field" in
        default) printf '%s' "${f[17]}" ;;
        latest)  printf '%s' "${f[18]}" ;;
        lts)     printf '%s' "${f[19]}" ;;
        stable)  printf '%s' "${f[20]}" ;;
        pin)     printf '%s' "${f[21]}" ;;
        source)  printf '%s' "${f[22]}" ;;
    esac
}

catalog_post_install() {
    local row; row=$(catalog_row "$1")
    [[ -n "$row" ]] || return 0
    local -a f
    IFS=$'\x1f' read -r -a f <<< "${row//$'\t'/$'\x1f'}"
    printf '%s' "${f[23]}"
}

catalog_replace_version() {
    local pkg="$1" cap="$2" ver
    [[ "$pkg" == *"{version}"* ]] || { printf '%s' "$pkg"; return 0; }
    ver=$(pin_get "$cap")
    [[ -z "$ver" || "$ver" == "lts" ]] && ver=$(catalog_version "$cap" stable)
    [[ -z "$ver" ]] && ver=$(catalog_version "$cap" default)
    printf '%s' "${pkg//\{version\}/$ver}"
}

resolve_windows() {
    local cap="$1" row
    row=$(catalog_row "$cap")
    [[ -n "$row" ]] || { printf 'na|'; return 0; }
    local -a f
    IFS=$'\x1f' read -r -a f <<< "${row//$'\t'/$'\x1f'}"
    local type="${f[14]:-na}" pkg="${f[15]:-}" extra="${f[16]:-}"
    [[ -z "$type" ]] && type=na
    printf '%s|%s|%s' "$type" "$pkg" "$extra"
}

resolve_macos() {
    local cap="$1" row
    row=$(catalog_row "$cap")
    [[ -n "$row" ]] || { printf 'na|'; return 0; }
    local -a f
    IFS=$'\x1f' read -r -a f <<< "${row//$'\t'/$'\x1f'}"
    local type="${f[8]:-na}" pkg="${f[9]:-}" extra="${f[10]:-}"
    [[ -z "$type" ]] && type=na
    # `latest` and `lts` stay keywords so the installer resolves the newest
    # release at install time. catalog.json is only the offline fallback.
    pkg=$(catalog_replace_version "$pkg" "$cap")
    printf '%s|%s|%s' "$type" "$pkg" "$extra"
}

resolve_linux() {
    local cap="$1" row
    row=$(catalog_row "$cap")
    [[ -n "$row" ]] || { printf 'na|'; return 0; }
    local -a f
    IFS=$'\x1f' read -r -a f <<< "${row//$'\t'/$'\x1f'}"
    local type="${f[11]:-na}" pkg="${f[12]:-}" extra="${f[13]:-}"
    [[ -z "$type" ]] && type=na
    # As on macOS: keep the keyword, let uv/fnm pick the newest at run time.
    pkg=$(catalog_replace_version "$pkg" "$cap")
    printf '%s|%s|%s' "$type" "$pkg" "$extra"
}

resolve() {
    if [[ "$OS" == "macos" ]]; then
        resolve_macos "$1"
    else
        resolve_linux "$1"
    fi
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
    [[ -z "$ver" || "$ver" == "lts" ]] && ver=$(catalog_version lang.java stable)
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
        PINS)      current="$PINS" ;;
        PIN_CLI)   current="$PIN_CLI" ;;
        EXTRAS)    current="$EXTRAS" ;;
        EXTRA_CLI) current="$EXTRA_CLI" ;;
    esac
    local IFS='|'
    for entry in $current; do
        [[ -z "$entry" ]] && continue
        [[ "${entry%%=*}" == "$cap" ]] && continue
        out="${out}|${entry}"
    done
    case "$target" in
        PINS)      PINS="${out}|${cap}=${ver}" ;;
        PIN_CLI)   PIN_CLI="${out}|${cap}=${ver}" ;;
        EXTRAS)    EXTRAS="${out}|${cap}=${ver}" ;;
        EXTRA_CLI) EXTRA_CLI="${out}|${cap}=${ver}" ;;
    esac
}

_pin_lookup() {
    local target="$1" cap="$2" entry current
    case "$target" in
        PINS)      current="$PINS" ;;
        PIN_CLI)   current="$PIN_CLI" ;;
        EXTRAS)    current="$EXTRAS" ;;
        EXTRA_CLI) current="$EXTRA_CLI" ;;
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

extra_put()      { _pin_update EXTRAS "$1" "$2"; }
extra_cli_put()  { _pin_update EXTRAS "$1" "$2"; _pin_update EXTRA_CLI "$1" "$2"; }
extra_from_cli() { [[ -n "$(_pin_lookup EXTRA_CLI "$1")" ]]; }

extra_get() {
    local cap="$1" val
    val=$(_pin_lookup EXTRAS "$cap")
    if [[ -z "$val" ]]; then val=$(get_state "EXTRA_${cap}"); fi
    printf '%s' "$val"
}

load_extras() {
    EXTRAS=""
    [[ -f "$STATE_FILE" ]] || return 0
    local key val
    while IFS='=' read -r key val; do
        case "$key" in
            EXTRA_*) extra_put "${key#EXTRA_}" "$val" ;;
        esac
    done < "$STATE_FILE"
}

extra_set() {
    local cap="$1" list="$2" out="" ver
    local -a vals=()
    # Split on commas only: word splitting would turn "3.13 3.14" into two
    # innocent-looking tokens before validate_extra can reject the space.
    IFS=',' read -r -a vals <<< "$list"
    for ver in "${vals[@]}"; do
        [[ -z "$ver" ]] && continue
        validate_extra "$cap" "$ver" || return 1
        case ",${out}," in
            *",${ver},"*) ;;
            *) out="${out:+${out},}${ver}" ;;
        esac
    done
    extra_put "$cap" "$out"
    if [[ "$DRY_RUN" != "1" && "$READ_ONLY" != "1" && "$NO_WRITE" != "1" ]]; then
        set_state "EXTRA_${cap}" "$out"
    fi
}

extra_list() {
    local cap="$1" list ver
    list=$(extra_get "$cap")
    for ver in ${list//,/ }; do
        [[ -n "$ver" ]] && printf '%s\n' "$ver"
    done
    return 0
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
    case "$cap" in
        lang.python)
            if [[ ! "$ver" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]]; then
                error "Python pin must be a version such as 3.12 or 3.12.4 (got '$ver')"
                return 1
            fi
            ;;
        lang.node)
            if [[ ! "$ver" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]]; then
                error "Node pin must be a version such as 22 or 22.14.0 (got '$ver')"
                return 1
            fi
            ;;
    esac
    if [[ "$cap" == "lang.java" && "$ver" != "lts" && ! "$ver" =~ ^[0-9]+$ ]]; then
        error "Java pin must be an LTS/GA major such as 21, 25 or 27 (or 'lts')"
        return 1
    fi
    return 0
}

# Extra runtime versions reach uv/fnm as arguments. A value that starts with a
# dash could be read as a flag, and whitespace or control characters could split
# it into another argument, so reject those before any installer sees them.
validate_extra() {
    local cap="$1" ver="$2"
    if ! versioned_cap "$cap"; then
        error "$cap does not accept extra versions (only lang.python, lang.node, lang.java)"
        return 1
    fi
    if [[ -z "$ver" ]]; then
        error "Extra version for $cap is empty"
        return 1
    fi
    if [[ "$ver" == -* || ! "$ver" =~ ^[A-Za-z0-9._/@:+-]+$ ]]; then
        error "Invalid extra version '$ver' for $cap"
        return 1
    fi
    if [[ "$cap" == "lang.java" && "$ver" != "lts" && ! "$ver" =~ ^[0-9]+$ ]]; then
        error "Java extra version must be an LTS/GA major such as 21, 25 or 27 (or 'lts')"
        return 1
    fi
    return 0
}

# ── Latest-version resolution ───────────────────────────────────────────────
# `uv python list` is uv's own index, so "latest" follows the newest stable
# CPython without another hardcoded feed. Pre-releases (`3.16.0a2`, `...rc1`)
# and free-threaded variants do not match the version pattern below. Without
# uv (or with no network on its first run) the catalog snapshot is the
# fallback, so a read-only command still works offline.
newest_python_available() {
    has_cmd uv || return 0
    uv python list --all-versions --managed-python 2>/dev/null \
        | sed -nE 's/^cpython-([0-9]+\.[0-9]+\.[0-9]+)-(macos|linux|windows)-.*/\1/p' \
        | sort -t. -k1,1n -k2,2n -k3,3n \
        | tail -n 1
}

latest_python_version() {
    local ver
    ver=$(newest_python_available)
    printf '%s' "${ver:-$(catalog_version lang.python latest)}"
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

# fnm's remote LTS list is already ordered, so the last line is the newest LTS.
# Without fnm (or offline) the catalog snapshot is the fallback.
latest_node_lts() {
    local ver
    if has_cmd fnm; then
        ver=$(fnm ls-remote --lts 2>/dev/null | tail -n 1 \
            | sed -E 's/^[[:space:]]*v//; s/[[:space:]].*$//')
    fi
    printf '%s' "${ver:-$(catalog_version lang.node lts)}"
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
    local ver="$1" bindir py want_path minor target
    uv_python_installed "$ver" || return 1
    py=$(command -v python3 2>/dev/null) || return 1
    want_path=$(uv python find "$ver" 2>/dev/null) || return 1
    if [[ -n "$want_path" ]] && [[ "$(resolve_link "$py")" == "$(resolve_link "$want_path")" ]]; then
        return 0
    fi
    bindir=$(uv python dir --bin 2>/dev/null) || return 1
    [[ "$(cd "$(dirname "$py")" 2>/dev/null && pwd -P)" == "$(cd "$bindir" 2>/dev/null && pwd -P)" ]] || return 1
    if [[ -L "$py" ]]; then
        minor="$ver"
        case "$ver" in *.*.*) minor="${ver%.*}" ;; esac
        target=$(readlink "$py")
        case "$target" in
            *"$minor"*) return 0 ;;
            *)          return 1 ;;
        esac
    fi
    return 0
}

runtime_extras_ok() {
    local cap="$1" ver
    for ver in $(extra_list "$cap"); do
        case "$cap" in
            lang.python) uv_python_installed "$ver" || return 1 ;;
            lang.node)
                has_cmd fnm && fnm list 2>/dev/null \
                    | grep -qE "v${ver//./\\.}([.][0-9]|[[:space:]]|$)" || return 1 ;;
            lang.java)
                case "$OS" in
                    macos) pkg_installed brew "openjdk@${ver}" || return 1 ;;
                    *)     pkg_installed apt "openjdk-${ver}-jdk" || return 1 ;;
                esac ;;
        esac
    done
    return 0
}

runtime_versions() {
    local cap="$1" ver out=""
    case "$cap" in
        lang.python)
            if has_cmd uv; then
                out=$(uv python list --only-installed --managed-python 2>/dev/null \
                    | sed -nE 's/^[[:space:]]*cpython-([0-9]+\.[0-9]+\.[0-9]+)-.*/\1/p' \
                    | sort -u -t. -k1,1n -k2,2n -k3,3n | tr '\n' ' ')
            fi ;;
        lang.node)
            if has_cmd fnm; then
                out=$(fnm list 2>/dev/null \
                    | sed -nE 's/.*v([0-9]+\.[0-9]+\.[0-9]+).*/\1/p' \
                    | sort -u -t. -k1,1n -k2,2n -k3,3n | tr '\n' ' ')
            fi ;;
        lang.java)
            out="$(java_major 2>/dev/null || true)"
            for ver in $(extra_list "$cap"); do out="${out:+$out }$ver"; done ;;
    esac
    printf '%s' "${out% }"
    return 0
}

runtime_version_info() {
    local cap="$1" extra
    case "$cap" in
        lang.python) printf 'latest %s' "$(catalog_version "$cap" latest)" ;;
        lang.node)   printf 'lts %s, latest %s' "$(catalog_version "$cap" lts)" "$(catalog_version "$cap" latest)" ;;
        lang.java)   printf 'lts %s, latest %s' "$(catalog_version "$cap" stable)" "$(catalog_version "$cap" latest)" ;;
    esac
    extra=$(extra_list "$cap" | tr '\n' ' ')
    [[ -n "${extra% }" ]] && printf ', extras %s' "${extra% }"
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

# A check expression lists alternatives separated by "|". Split on that
# separator only: a path may legitimately contain a space
# ("/Applications/Google Chrome.app"), so splitting on whitespace would cut the
# path in half and the check could never pass.
check_any_cmd() {
    local c
    local IFS='|'
    for c in $1; do
        [[ -z "$c" ]] && continue
        if has_cmd "$c"; then return 0; fi
    done
    return 1
}

# Test-only application prefix. Production leaves /Applications alone; the
# self-test points this at an empty sandbox directory so an app the host has
# already installed cannot hide the install path under test.
app_path() {
    local p="$1"
    if [[ -n "${DEVSETUP_APP_PREFIX:-}" && "$p" == /Applications/* ]]; then
        printf '%s/%s' "${DEVSETUP_APP_PREFIX%/}" "${p#/Applications/}"
    else
        printf '%s' "$p"
    fi
}

check_any_path() {
    local p
    local IFS='|'
    for p in $1; do
        [[ -z "$p" ]] && continue
        if [[ -e "$(app_path "$(expand_tilde "$p")")" ]]; then return 0; fi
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
                # No pin: fnm labels the release it installed with --lts.
                want=$(pin_get "$cap")
                if [[ -z "$want" ]]; then
                    has_cmd fnm || return 1
                    fnm list 2>/dev/null | grep -q 'lts-latest' && runtime_extras_ok "$cap"
                    return $?
                fi
            fi
            [[ -n "$want" ]] || return 1
            pat="${want//./\\.}"
            if has_cmd fnm && fnm list 2>/dev/null | grep -qE "v${pat}([.][0-9]|[[:space:]]|$)"; then
                runtime_extras_ok "$cap"
            else
                return 1
            fi
            ;;
        py)
            local want="$arg" pat
            [[ "$want" == "latest" ]] && want=$(pin_get "$cap")
            [[ -z "$want" || "$want" == "latest" ]] && want=$(latest_python_version)
            [[ -n "$want" ]] || return 1
            pat="${want//./\\.}"
            if uv_python_installed "$want"; then
                uv_python_default_ok "$want" && runtime_extras_ok "$cap"
            else
                # Only-installed: a plain list also shows versions uv could
                # download, which must not count as installed.
                has_cmd uv && uv python list --only-installed --managed-python 2>/dev/null \
                    | grep -qE "cpython-${pat}([.-]|$)" && runtime_extras_ok "$cap"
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
            [[ "$want" == "lts" ]] && want=$(pin_get "$cap")
            [[ -z "$want" || "$want" == "lts" ]] && want=$(catalog_version "$cap" stable)
            [[ "$(java_major || true)" == "$want" ]] && runtime_extras_ok "$cap"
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

# Third-party installers (curl | bash, a tagged script, a git clone) run in
# this process tree. A sudo ticket cached earlier by apt must not be usable by
# them, because they would then get root without asking. Drop the timestamp
# first; apt installs still prompt through run_sudo when they need it. `sudo -k`
# is best-effort: sudo may be absent or configured without a ticket cache.
drop_sudo_ticket() {
    if [[ "$DRY_RUN" == "1" ]]; then return 0; fi
    if [[ "$(id -u)" == "0" ]]; then return 0; fi
    if has_cmd sudo; then sudo -k >/dev/null 2>&1 || true; fi
    return 0
}

install_script() {
    local url="$1" name="$2" extra="${3:-}" word envs="" args=""
    # A NAME=value token is an installer environment variable, not an argument:
    # Ollama's installer reads OLLAMA_VERSION from the environment and ignores
    # arguments. Everything else is passed to the script after `bash -s --`.
    for word in $extra; do
        case "$word" in
            [A-Z_][A-Z0-9_]*=*) envs="$envs $word" ;;
            *)                  args="$args $word" ;;
        esac
    done
    if [[ "$DRY_RUN" == "1" ]]; then info "[dry-run] curl -fsSL $url |$envs bash -s --$args"; return 0; fi
    info "Installing $name from $url ..."
    drop_sudo_ticket
    # shellcheck disable=SC2086
    if curl -fsSL "$url" | env $envs bash -s -- $args; then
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
    drop_sudo_ticket
    if curl -fsSL "$url" | bash; then
        if [[ -n "$cap" ]]; then set_state "TAG_${cap}" "$tag"; fi
        log_success "$name installed at $tag"
        return 0
    fi
    log_error "installer for $name failed at $tag"
    return 1
}

install_git_clone() {
    local url="$1" name="$2" dest="${3:-}" ref=""
    # A clone can carry its pin in the URL fragment (repo.git#tag), so a
    # catalog entry cannot silently follow a moving default branch.
    if [[ "$url" == *#* ]]; then
        ref="${url#*#}"
        url="${url%%#*}"
    fi
    if [[ -n "$dest" ]]; then dest=$(expand_tilde "$dest"); fi
    if [[ -d "$dest" ]]; then log_info "$name already installed"; return 0; fi
    if [[ "$DRY_RUN" == "1" ]]; then
        if [[ -n "$ref" ]]; then
            info "[dry-run] git clone --depth 1 --branch $ref $url $dest"
        else
            info "[dry-run] git clone $url $dest"
        fi
        return 0
    fi
    info "Installing $name..."
    local -a clone=(clone --depth 1)
    if [[ -n "$ref" ]]; then clone+=(--branch "$ref"); fi
    drop_sudo_ticket
    if git "${clone[@]}" "$url" "$dest" >/dev/null 2>&1; then
        log_success "$name installed"; return 0
    fi
    log_error "could not clone $name"
    return 1
}

# ── Chrome .deb ─────────────────────────────────────────────────────────────
# Google publishes only a `_current_` .deb, so the artifact cannot be pinned to
# a version or a digest in catalog.json. Check the download against the sha256
# Google publishes in its apt Packages index before installing it. If the
# index cannot be read or the digest does not match, stop instead of installing
# an unverified package (fail closed).
CHROME_APT_INDEX="https://dl.google.com/linux/chrome/deb/dists/stable/main"

file_sha256() {
    if has_cmd sha256sum; then
        sha256sum "$1" | awk '{print $1}'
    elif has_cmd shasum; then
        shasum -a 256 "$1" | awk '{print $1}'
    else
        return 1
    fi
}

# One SHA256 line per published google-chrome-stable package stanza.
chrome_index_sha256() {
    local arch="$1" index tmp
    index="$CHROME_APT_INDEX/binary-${arch}/Packages"
    tmp=$(mktemp -d) || return 1
    if ! curl -fsSL "$index" -o "$tmp/Packages" 2>/dev/null || [[ ! -s "$tmp/Packages" ]]; then
        rm -rf "$tmp"
        return 1
    fi
    awk '
        /^Package: google-chrome-stable$/ { stable = 1; next }
        /^$/ { stable = 0 }
        stable && /^SHA256:/ { print $2 }
    ' "$tmp/Packages"
    rm -rf "$tmp"
}

install_chrome_deb() {
    local url="$1" name="${2:-Google Chrome}" arch="amd64" dir deb want have
    if has_cmd google-chrome || has_cmd google-chrome-stable; then
        log_info "$name already installed"; return 0
    fi
    case "$url" in *_arm64.deb) arch="arm64" ;; esac
    if [[ "$DRY_RUN" == "1" ]]; then
        info "[dry-run] download $url"
        info "[dry-run] verify sha256 against $CHROME_APT_INDEX/binary-${arch}/Packages"
        info "[dry-run] sudo apt-get install -y <verified .deb>"
        return 0
    fi
    info "Installing $name..."
    dir=$(mktemp -d) || { log_error "could not create a temp dir"; return 1; }
    deb="$dir/chrome.deb"
    if ! curl -fsSL "$url" -o "$deb"; then
        rm -rf "$dir"; log_error "could not download Chrome"; return 1
    fi
    if ! have=$(file_sha256 "$deb"); then
        rm -rf "$dir"
        log_error "no sha256 tool (sha256sum or shasum) — refusing to install an unverified Chrome"
        return 1
    fi
    want=$(chrome_index_sha256 "$arch")
    if [[ -z "$want" ]]; then
        rm -rf "$dir"
        log_error "could not read Google's apt Packages index — refusing to install an unverified Chrome"
        warn "Install Chrome yourself, or add Google's apt repository and install google-chrome-stable."
        return 1
    fi
    if ! printf '%s\n' "$want" | grep -qx "$have"; then
        rm -rf "$dir"
        log_error "Chrome download does not match Google's apt index (sha256 $have); not installing"
        return 1
    fi
    if DEBIAN_FRONTEND=noninteractive run_sudo apt-get install -y "$deb"; then
        rm -rf "$dir"
        log_success "$name installed (sha256 verified against Google's apt index)"
        return 0
    fi
    rm -rf "$dir"
    log_error "could not install Chrome"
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
        bootstrap_path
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
    image: postgres:16.10-alpine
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
    image: mysql:8.4.6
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
    image: mariadb:11.4.14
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
    image: redis:7.4.2-alpine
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
    image: chromadb/chroma:1.0.20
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
catalog_extras() {
    local cap="$1" os_name="$2"
    jq -r --arg c "$cap" --arg os "$os_name" \
        '.phases[].items[] | select(.capability==$c) | .install[$os].extras[]?' \
        "$CATALOG_FILE" 2>/dev/null
}

install_extras() {
    local cap="$1" type="$2" default_pkg="$3" e rc=0
    local -a extras=()
    while IFS= read -r e; do
        [[ -n "$e" ]] && extras+=("$e")
    done < <(catalog_extras "$cap" "$OS")
    case "$cap" in
        lang.python|lang.node)
            while IFS= read -r e; do
                [[ -n "$e" ]] && extras+=("$e")
            done < <(extra_list "$cap") ;;
        lang.java)
            while IFS= read -r e; do
                case "$OS" in
                    macos) extras+=("openjdk@${e}") ;;
                    *)     extras+=("openjdk-${e}-jdk") ;;
                esac
            done < <(extra_list "$cap") ;;
    esac
    if (( ${#extras[@]} > 0 )); then
    for e in "${extras[@]}"; do
        [[ -z "$e" || "$e" == "$default_pkg" ]] && continue
        case "$type" in
            brew)        install_brew "$e" "$cap extra" || rc=1 ;;
            cask)        install_cask "$e" "$cap extra" || rc=1 ;;
            apt)         install_apt "$e" "$cap extra" || rc=1 ;;
            snap|snap-classic) install_snap "$e" "$cap extra" "" || rc=1 ;;
            uv-py)
                if [[ "$DRY_RUN" == "1" ]]; then info "[dry-run] uv python install $e"; else uv python install "$e" || rc=1; fi ;;
            fnm-node)
                if [[ "$DRY_RUN" == "1" ]]; then info "[dry-run] fnm install $e"; else fnm install "$e" || rc=1; fi ;;
            *)
                log_warn "no extra-version installer for type '$type'"; rc=1 ;;
        esac
    done
    fi
    return $rc
}

install_capability() {
    local cap="$1" name="$2" check="${3:-}" info_line type pkg extra rc=0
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
        chrome)         install_chrome_deb "$pkg" "$name" ;;
        manual)         install_manual "$name" "$pkg" ;;
        action)         install_action "$pkg" ;;
        *)              log_warn "no installer for type '$type'"; return 1 ;;
    esac
    rc=$?
    if (( rc == 0 )); then
        case "$type" in
            brew|cask|apt|snap|snap-classic|uv-py|fnm-node)
                install_extras "$cap" "$type" "$pkg" || rc=1 ;;
        esac
    fi
    return $rc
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
    local p i cap name mb desc tier check type pkg extra cmd found=0 attributed=0 line
    header "Revert plan"
    printf '  %s\n' "${DIM}Commands are printed only. Nothing is removed.${NC}"
    if has_install_markers; then
        attributed=1
    else
        warn "No install history found; this may list tools you installed yourself."
    fi
    for p in $(seq 1 11); do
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
            # One command per line, so the output can be piped straight into a
            # shell. The tool name goes on its own comment line above it.
            printf '    %s\n' "# $name"
            while IFS= read -r line; do
                if [[ -n "$line" ]]; then printf '    %s\n' "$line"; fi
            done <<< "$cmd"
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
        for p in $(seq 1 11); do
            load_catalog "$p"
            (( ${#CAT[@]} == 0 )) && continue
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
        if [[ "$DRY_RUN" == "1" ]]; then
            printf '  %s\n' "${DIM}skip = skip this phase   ·   ? = help   ·   q = quit without saving${NC}"
        else
            printf '  %s\n' "${DIM}skip = skip this phase   ·   ? = help   ·   q = save and quit${NC}"
        fi
    fi
    printf '\n'
}

render_phase() {
    local p="$1" i item cap name mb desc tier check type pkg extra pin shown
    local box tierlabel sizeh idx total_mb=0 selected_n=0

    printf '\n'
    rule
    printf '  %s\n' "${CYAN}${BOLD}Phase ${p} of 11 · $(phase_title "$p")${NC}"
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
        extra=$(extra_get "$cap")
        shown="$name"
        if [[ -n "$pin" ]]; then
            shown="$name [$pin${extra:+, +$extra}]"
        elif [[ -n "$extra" ]]; then
            shown="$name [+$extra]"
        fi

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
                    if [[ "$DRY_RUN" == "1" ]]; then
                        info "Dry run: nothing was saved. Run again without --dry-run to apply it."
                    else
                        info "Progress saved. Run the same command again to carry on."
                    fi
                    log_run_end "quit by user"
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
        local vi cur v ans
        for vi in "${!CAT[@]}"; do
            if [[ "${INST[$vi]}" != "0" ]] || [[ "${SEL[$vi]}" != "1" ]]; then continue; fi
            IFS='|' read -r cap name mb desc tier check <<< "${CAT[$vi]}"
            versioned_cap "$cap" || continue
            if ! pin_from_cli "$cap"; then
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
            fi
            if ! extra_from_cli "$cap"; then
                read -r -p "  Add another $name version? [y/N]: " ans || ans=""
                case "$ans" in
                    y|Y)
                        read -r -p "  Additional version(s), comma-separated: " v || v=""
                        if [[ -n "$v" ]]; then
                            if ! extra_set "$cap" "$v"; then
                                warn "Not adding an invalid extra version for $cap"
                            fi
                        fi
                        ;;
                esac
            fi
        done
    fi

    # A rehearsal prints the plan; it must not stop at an install confirmation.
    if [[ "$DRY_RUN" != "1" ]]; then
        if ! confirm "Install $count item(s), about $(human_mb "$total")?"; then
            info "Skipped."
            record_skips "$p"
            phase_set "$p" "SKIPPED"
            return 0
        fi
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
OUTDATED_NPM=""

word_in() {
    case " $2 " in
        *" $1 "*) return 0 ;;
    esac
    return 1
}

# One query per backend instead of one per tool.
collect_outdated() {
    OUTDATED_BREW=""; OUTDATED_CASK=""; OUTDATED_APT=""; OUTDATED_SNAP=""; OUTDATED_NPM=""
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
    if has_cmd npm; then
        # `npm outdated` exits 1 when it finds anything, so keep the output and
        # ignore the status. --parseable lines look like
        #   <path>:<pkg>@<current>:<pkg>@<wanted>:<pkg>@<latest>:global
        OUTDATED_NPM=$(npm outdated -g --parseable 2>/dev/null | tr '\n' ' ' || true)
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
    if versioned_cap "$cap" && ! runtime_extras_ok "$cap"; then
        printf '1'
        return 0
    fi
    case "$type" in
        brew)              if word_in "$pkg" "$OUTDATED_BREW"; then printf '1'; else printf '0'; fi ;;
        brew-tap)          if word_in "$extra" "$OUTDATED_BREW"; then printf '1'; else printf '0'; fi ;;
        cask)              if word_in "$pkg" "$OUTDATED_CASK"; then printf '1'; else printf '0'; fi ;;
        apt)               if word_in "$pkg" "$OUTDATED_APT"; then printf '1'; else printf '0'; fi ;;
        snap|snap-classic) if word_in "$pkg" "$OUTDATED_SNAP"; then printf '1'; else printf '0'; fi ;;
        npm-g)
            # Matches the Windows screen: no npm (or no output to compare) is
            # "unknown", a listed package is an update, anything else is current.
            if [[ -z "$OUTDATED_NPM" ]]; then printf '2'
            elif printf '%s\n' "$OUTDATED_NPM" | tr ' ' '\n' | grep -qF -- "${pkg}@"; then printf '1'
            else printf '0'; fi ;;
        script-tag)
            stored=$(get_state "TAG_${cap}")
            latest=$(latest_github_tag "$pkg")
            if [[ -n "$latest" ]] && [[ "$latest" != "$stored" ]]; then printf '1'; else printf '2'; fi ;;
        uv-py)
            local pin want have
            pin=$(pin_get "$cap")
            if [[ -z "$pin" ]]; then
                want=$(latest_python_version)
                have=$(installed_python_patch "${want%.*}")
                if [[ -n "$want" && "$want" == "$have" ]]; then printf '0'; else printf '1'; fi
            else
                printf '2'
            fi ;;
        fnm-node)
            local pin want have
            pin=$(pin_get "$cap")
            if [[ -z "$pin" ]]; then
                want=$(latest_node_lts)
                have=$(fnm_default_version)
                if [[ -n "$want" && -n "$have" && "$want" != "$have" ]]; then printf '1'; else printf '0'; fi
            else
                printf '2'
            fi ;;
        script)            printf '2' ;;
        *)                 printf '2' ;;   # no cheap way to ask, so do not guess
    esac
}

build_update_list() {
    UPD_CAPS=(); UPD_NAMES=(); UPD_SEL=(); UPD_STATE=(); UPD_INFO=()
    local p i item cap name mb desc tier check type pkg extra st n info
    for p in $(seq 1 11); do
        load_catalog "$p"
        for i in "${!CAT[@]}"; do
            item="${CAT[$i]}"
            IFS='|' read -r cap name mb desc tier check <<< "$item"
            IFS='|' read -r type pkg extra <<< "$(effective_resolve "$cap")"
            if ! update_capable "$type"; then continue; fi
            if ! check_item "$check" "$type" "$pkg" "$cap"; then continue; fi
            st=$(update_state_of "$type" "$pkg" "$extra" "$cap")
            info=""
            if versioned_cap "$cap"; then
                info="installed: $(runtime_versions "$cap")  |  $(runtime_version_info "$cap")"
            fi
            n=${#UPD_CAPS[@]}
            UPD_CAPS[$n]="$cap"
            UPD_NAMES[$n]="$name"
            UPD_STATE[$n]="$st"
            UPD_INFO[$n]="$info"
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
        if [[ -n "${UPD_INFO[$i]:-}" ]]; then
            printf '       %s\n' "${DIM}${UPD_INFO[$i]}${NC}"
        fi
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
        local minor="$ver"
        case "$ver" in *.*.*) minor="${ver%.*}" ;; esac
        uv python upgrade "$minor" >/dev/null 2>&1 || true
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
    local cap="$1" name="$2" line type pkg extra rc=0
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
    rc=$?
    if (( rc == 0 )) && versioned_cap "$cap"; then
        install_extras "$cap" "$type" "$pkg" || rc=1
    fi
    return $rc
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
        log_run_end "update complete (nothing to update)"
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
            q|quit|exit)
                info "Nothing was updated."
                log_run_end "update quit by user"
                return 0 ;;
            *)        select_update_numbers "$answer" ;;
        esac
        if [[ -n "$trimmed" ]]; then continue; fi
    done

    for i in "${!UPD_CAPS[@]}"; do
        if [[ "${UPD_SEL[$i]}" == "1" ]]; then count=$(( count + 1 )); fi
    done

    if (( count == 0 )); then
        info "Nothing selected, so nothing was updated."
        log_run_end "update complete (nothing selected)"
        return 0
    fi

    if ! confirm "Update $count tool(s)?"; then
        info "Cancelled."
        log_run_end "update cancelled"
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
        if [[ "$DRY_RUN" == "1" ]]; then
            info "Dry run: all $count selected tool(s) would be updated; nothing was changed."
            log_run_end "update rehearsal complete"
        else
            success "All $count selected tool(s) updated."
            log_run_end "update complete"
        fi
    else
        warn "$failed of $count could not be updated. See $LOG_FILE"
        log_run_end "update finished with failures"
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
    printf '   1  Starter     ~1.4 GB   essentials only, best for a first machine\n'
    printf '   2  Standard    ~3.7 GB   adds Java, databases, IntelliJ   %s\n' "${GREEN}(recommended)${NC}"
    printf '   3  Full        ~8.2 GB   everything except local AI models\n'
    printf '   4  AI          ~15.7 GB  Standard plus local language models\n'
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
        warn "Less than 15 GB free. A Standard install needs about 4 GB plus room to work."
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
    local p st icon label
    for p in $(seq 0 11); do
        st=$(phase_status "$p")
        label="$st"
        case "$st" in
            DONE)    icon="${GREEN}ok  ${NC}" ;;
            FAILED)  icon="${RED}fail${NC}" ;;
            SKIPPED) icon="${DIM}skip${NC}" ;;
            *)       icon="${DIM}--  ${NC}" ;;
        esac
        # Phase 11 is empty until --add creates something. Calling that
        # "pending" looks like unfinished work, so show it as empty.
        if [[ "$p" == "11" ]] && [[ -z "$(catalog_phase_rows 11)" ]]; then
            label="EMPTY"
            icon="${DIM}--  ${NC}"
        fi
        printf '  %s  %-2s  %-34s %s\n' "$icon" "$p" "$(phase_title "$p")" "$label"
    done
    printf '\n'
}

cmd_audit() {
    local p i item cap name mb desc tier check type pkg extra vinfo
    local ok=0 missing=0 unavailable=0 skipped=0
    printf '\n'
    rule
    printf '  %s\n' "${CYAN}${BOLD}Audit of this machine${NC}   $(os_label)   $(date '+%Y-%m-%d %H:%M')"
    rule
    for p in $(seq 1 11); do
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
                vinfo=""
                if versioned_cap "$cap"; then
                    vinfo="  [versions: $(runtime_versions "$cap" | sed 's/ /, /g'); $(runtime_version_info "$cap")]"
                fi
                printf '       %s %-28s %s%s\n' "${GREEN}ok${NC}" "$name" "${DIM}installed${NC}" "$vinfo"
            elif is_skipped "$p" "$cap"; then
                skipped=$(( skipped + 1 ))
                printf '       %s %-28s %s\n' "${DIM}--${NC}" "$name" "${DIM}skipped by you${NC}"
            else
                missing=$(( missing + 1 ))
                vinfo=""
                if versioned_cap "$cap"; then vinfo="  ($(runtime_version_info "$cap"))"; fi
                printf '       %s %-28s %s%s\n' "${YELLOW}..${NC}" "$name" "missing" "$vinfo"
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
    for p in $(seq 1 11); do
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
    for p in $(seq 1 11); do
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

# ── Catalog self-update ─────────────────────────────────────────────────────
# The JSON holds the versions the scripts install. This refreshes those values
# from a small set of upstream feeds; it never touches installed tools.
cmd_self_update() {
    require_jq || return 1
    local tmp py node_latest node_lts java_latest java_lts pg_latest pg_stable
    info "Checking upstream versions..."
    py=$(curl -fsSL https://endoflife.date/api/python.json 2>/dev/null \
        | jq -r '[.[] | select(.cycle|startswith("3."))][0].latest' 2>/dev/null) || py=""
    node_latest=$(curl -fsSL https://endoflife.date/api/nodejs.json 2>/dev/null \
        | jq -r '.[0].latest' 2>/dev/null) || node_latest=""
    node_lts=$(curl -fsSL https://endoflife.date/api/nodejs.json 2>/dev/null \
        | jq -r '[.[] | select(.lts != false)] | sort_by(.lts) | last | .latest' 2>/dev/null) || node_lts=""
    java_latest=$(curl -fsSL https://endoflife.date/api/eclipse-temurin.json 2>/dev/null \
        | jq -r '.[0].cycle' 2>/dev/null) || java_latest=""
    java_lts=$(curl -fsSL https://endoflife.date/api/eclipse-temurin.json 2>/dev/null \
        | jq -r '[.[] | select(.lts == true)][0].cycle' 2>/dev/null) || java_lts=""
    pg_latest=$(curl -fsSL https://endoflife.date/api/postgresql.json 2>/dev/null \
        | jq -r '.[0].latest' 2>/dev/null) || pg_latest=""
    pg_stable=$(curl -fsSL https://endoflife.date/api/postgresql.json 2>/dev/null \
        | jq -r '.[0].cycle' 2>/dev/null) || pg_stable=""

    if [[ -z "$py" || -z "$node_latest" || -z "$node_lts" || -z "$java_latest" || -z "$java_lts" || -z "$pg_latest" || -z "$pg_stable" ]]; then
        error "Could not fetch upstream version information."
        step "Check your network and try again; catalog.json was not changed."
        return 1
    fi

    tmp="$CATALOG_FILE.tmp.$$"
    if ! jq --arg py "$py" \
            --arg nl "$node_latest" --arg nlts "$node_lts" \
            --arg jl "$java_latest" --arg jlts "$java_lts" \
            --arg pgl "$pg_latest" --arg pgs "$pg_stable" '
        .phases[].items[] |= (
            if .version.source == "python" then
                .version.latest = $py | .version.stable = $py
            elif .version.source == "nodejs" then
                .version.latest = $nl | .version.lts = $nlts | .version.stable = $nlts
            elif .version.source == "eclipse-temurin" then
                .version.latest = $jl | .version.lts = $jlts | .version.stable = $jlts
            elif .version.source == "postgresql" then
                .version.latest = $pgl | .version.stable = $pgs
            else . end
        )
    ' "$CATALOG_FILE" > "$tmp"; then
        rm -f "$tmp"
        error "Could not rewrite catalog.json."
        return 1
    fi

    printf '\n'
    printf '  %-24s %s\n' "Python latest:" "$py"
    printf '  %-24s %s\n' "Node latest:" "$node_latest"
    printf '  %-24s %s\n' "Node LTS:" "$node_lts"
    printf '  %-24s %s\n' "Java latest:" "$java_latest"
    printf '  %-24s %s\n' "Java LTS:" "$java_lts"
    printf '  %-24s %s\n' "PostgreSQL latest:" "$pg_latest"
    printf '  %-24s %s\n' "PostgreSQL major:" "$pg_stable"
    printf '\n'

    if [[ "$DRY_RUN" == "1" ]]; then
        diff -u "$CATALOG_FILE" "$tmp" || true
        rm -f "$tmp"
        info "Dry run: catalog.json was not changed."
        return 0
    fi
    if ! confirm "Update catalog.json to these versions?"; then
        rm -f "$tmp"
        RUN_OUTCOME="self-update cancelled"
        info "Cancelled."
        return 0
    fi
    mv "$tmp" "$CATALOG_FILE"
    load_catalog_data
    success "catalog.json updated"
    step "Commit catalog.json so other machines use the same versions."
}

# ── Add a catalog item ──────────────────────────────────────────────────────
# Minimal flow: one name -> search the current OS -> pick a result -> confirm
# or edit the prefilled fields. Other OS entries default to "na" and are
# editable, because a single host cannot run every package manager.
ADD_RESULTS=()

add_search_brew() {
    local query="$1" name ver desc names all info
    ADD_RESULTS=()
    all=$(HOMEBREW_NO_AUTO_UPDATE=1 brew search --formula "$query" 2>/dev/null || true)
    if printf '%s\n' "$all" | grep -Fxq "$query"; then
        names="$query
$(printf '%s\n' "$all" | grep -Fxv "$query" | head -n 7)"
    else
        names=$(printf '%s\n' "$all" | head -n 8)
    fi
    while IFS= read -r name; do
        [[ -z "$name" || "$name" == "==>"* ]] && continue
        ver=""
        desc=""
        info=$(HOMEBREW_NO_AUTO_UPDATE=1 brew info --json=v2 "$name" 2>/dev/null || true)
        if [[ -n "$info" ]]; then
            ver=$(printf '%s' "$info" | jq -r '.formulae[0].versions.stable // .casks[0].version // ""' 2>/dev/null || true)
            desc=$(printf '%s' "$info" | jq -r '.formulae[0].desc // .casks[0].desc // ""' 2>/dev/null || true)
        fi
        ADD_RESULTS+=("brew|$name|$ver|$desc")
    done <<< "$names"
    if (( ${#ADD_RESULTS[@]} == 0 )); then
        all=$(HOMEBREW_NO_AUTO_UPDATE=1 brew search "$query" 2>/dev/null || true)
        if printf '%s\n' "$all" | grep -Fxq "$query"; then
            names="$query
$(printf '%s\n' "$all" | grep -Fxv "$query" | head -n 7)"
        else
            names=$(printf '%s\n' "$all" | head -n 8)
        fi
        while IFS= read -r name; do
            [[ -z "$name" || "$name" == "==>"* ]] && continue
            info=$(HOMEBREW_NO_AUTO_UPDATE=1 brew info --json=v2 "$name" 2>/dev/null || true)
            ver=$(printf '%s' "$info" | jq -r '.casks[0].version // .formulae[0].versions.stable // ""' 2>/dev/null || true)
            desc=$(printf '%s' "$info" | jq -r '.casks[0].desc // .formulae[0].desc // ""' 2>/dev/null || true)
            ADD_RESULTS+=("cask|$name|$ver|$desc")
        done <<< "$names"
    fi
}

add_search_apt() {
    local query="$1" line pkg desc ver
    ADD_RESULTS=()
    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        pkg="${line%% - *}"
        desc="${line#* - }"
        ver=$(apt-cache policy "$pkg" 2>/dev/null | awk '/Candidate:/{print $2; exit}')
        ADD_RESULTS+=("apt|$pkg|$ver|$desc")
    done < <(apt-cache search "$query" 2>/dev/null | head -n 8)
}

add_search_snap() {
    local query="$1" line pkg ver desc
    ADD_RESULTS=()
    while IFS= read -r line; do
        [[ -z "$line" || "$line" == Name* || "$line" == ---* ]] && continue
        pkg=$(printf '%s' "$line" | awk '{print $1}')
        ver=$(printf '%s' "$line" | awk '{print $2}')
        desc=$(printf '%s' "$line" | cut -d' ' -f4-)
        ADD_RESULTS+=("snap|$pkg|$ver|$desc")
    done < <(snap find "$query" 2>/dev/null | head -n 9)
}

add_search() {
    local query="$1" source="${2:-}"
    ADD_RESULTS=()
    case "$OS" in
        macos)
            if [[ "$source" == "brew" || -z "$source" ]]; then
                if has_cmd brew; then add_search_brew "$query"; fi
            fi
            ;;
        linux|wsl)
            if [[ "$source" == "apt" || -z "$source" ]]; then
                if has_cmd apt-cache; then add_search_apt "$query"; fi
            fi
            if (( ${#ADD_RESULTS[@]} == 0 )); then
                if [[ "$source" == "snap" || -z "$source" ]] && has_cmd snap; then add_search_snap "$query"; fi
            fi
            ;;
    esac
}

add_pick_result() {
    local i choice src pkg ver desc
    if (( ${#ADD_RESULTS[@]} == 0 )); then
        error "No package found for '$1'."
        step "Try a different name, --source brew|apt|snap, or --type/--package."
        return 1
    fi
    if (( ${#ADD_RESULTS[@]} == 1 )); then
        IFS='|' read -r ADD_SOURCE ADD_PACKAGE ADD_VERSION ADD_DESC <<< "${ADD_RESULTS[0]}"
        confirm "Use $ADD_SOURCE package '$ADD_PACKAGE' ($ADD_VERSION)?" && return 0
        info "Cancelled."
        return 1
    fi
    printf '\n  Found %d matches for "%s":\n\n' "${#ADD_RESULTS[@]}" "$1"
    for i in "${!ADD_RESULTS[@]}"; do
        IFS='|' read -r src pkg ver desc <<< "${ADD_RESULTS[$i]}"
        printf '  %2d  %-6s %-24s %-12s %s\n' "$((i+1))" "$src" "$pkg" "$ver" "$desc"
    done
    if [[ "$ASSUME_YES" == "1" ]]; then
        for i in "${!ADD_RESULTS[@]}"; do
            IFS='|' read -r src pkg ver desc <<< "${ADD_RESULTS[$i]}"
            if [[ "$pkg" == "$1" || "$pkg" == "$1@"* || "${pkg%%@*}" == "$1" ]]; then
                ADD_SOURCE="$src"; ADD_PACKAGE="$pkg"; ADD_VERSION="$ver"; ADD_DESC="$desc"
                return 0
            fi
        done
        error "Multiple matches for '$1'; rerun without --yes or use --type/--package."
        return 1
    fi
    while :; do
        read -r -p "  Choose 1-${#ADD_RESULTS[@]}, r to refine, q to cancel: " choice || choice=""
        case "$choice" in
            q|Q) info "Cancelled."; return 1 ;;
            r|R) return 1 ;;
            ''|*[!0-9]*) warn "Enter a number from 1 to ${#ADD_RESULTS[@]}."; continue ;;
        esac
        if (( choice < 1 || choice > ${#ADD_RESULTS[@]} )); then
            warn "Enter a number from 1 to ${#ADD_RESULTS[@]}."
            continue
        fi
        IFS='|' read -r ADD_SOURCE ADD_PACKAGE ADD_VERSION ADD_DESC <<< "${ADD_RESULTS[$((choice-1))]}"
        return 0
    done
}

add_infer_area() {
    case "$1" in
        python|node|go|rust|java|ruby|php|elixir|erlang|kotlin|scala|clojure|haskell|perl|lua|zig|nim)
            printf 'lang' ;;
        kubectl|helm|docker|terraform|aws|gcloud|az|k9s|flyctl|lazydocker)
            printf 'ops' ;;
        psql|pgcli|redis-cli|mongo|mysql)
            printf 'data' ;;
        code|cursor|warp|iterm|postman|dbeaver)
            printf 'app' ;;
        *)
            printf 'tools' ;;
    esac
}

add_default_capability() {
    local name="$1" slug area
    slug=$(printf '%s' "$name" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9._-]/-/g')
    area=$(add_infer_area "$name")
    printf '%s.%s' "$area" "$slug"
}

add_existing_package() {
    local os_name="$1" type="$2" pkg="$3"
    [[ -z "$pkg" || "$type" == "na" ]] && return 0
    jq -r --arg os "$os_name" --arg t "$type" --arg p "$pkg" '
        .phases[].items[]
        | select(.install[$os].type == $t and .install[$os].package == $p)
        | .capability' "$CATALOG_FILE" 2>/dev/null | head -n 1
}

add_check_duplicates() {
    local cap="$1" name="$2" mt="$3" mp="$4" lt="$5" lp="$6" wt="$7" wp="$8" existing
    existing=$(jq -r --arg c "$cap" '.phases[].items[] | select(.capability==$c) | .capability' "$CATALOG_FILE" 2>/dev/null | head -n 1)
    if [[ -n "$existing" ]]; then
        error "$cap already exists."
        step "Edit that item or choose a different capability."
        return 1
    fi
    existing=$(jq -r --arg n "$name" '.phases[].items[] | select((.name | ascii_downcase) == ($n | ascii_downcase)) | .capability' "$CATALOG_FILE" 2>/dev/null | head -n 1)
    if [[ -n "$existing" ]]; then
        error "$name already exists as $existing."
        step "Edit that item instead of adding a duplicate."
        return 1
    fi
    existing=$(add_existing_package macos "$mt" "$mp")
    [[ -n "$existing" ]] && { error "macOS package '$mp' already belongs to $existing."; return 1; }
    existing=$(add_existing_package linux "$lt" "$lp")
    [[ -n "$existing" ]] && { error "Linux package '$lp' already belongs to $existing."; return 1; }
    existing=$(add_existing_package windows "$wt" "$wp")
    [[ -n "$existing" ]] && { error "Windows package '$wp' already belongs to $existing."; return 1; }
    return 0
}

cmd_add() {
    local query="$1" source="${2:-}" force_type="${3:-}" force_package="${4:-}"
    local cap name phase=1 tier=3 size=5 desc check checkwin
    local mt=na mp='' me='' lt=na lp='' le='' wt=na wp='' we=''
    local multi=0 mextras="" lextras="" wextras=""
    local item tmp choice field answer
    require_jq || return 1

    if [[ -n "$force_type" || -n "$force_package" ]]; then
        [[ -n "$force_type" && -n "$force_package" ]] || {
            error "Manual add needs both --type and --package."
            return 1
        }
        ADD_SOURCE="$force_type"
        ADD_PACKAGE="$force_package"
        ADD_VERSION=""
        ADD_DESC=""
    else
        if [[ -z "$query" ]]; then
            error "--add needs a tool or package name."
            return 1
        fi
        info "Searching for '$query'..."
        add_search "$query" "$source"
        add_pick_result "$query" || return 1
    fi

    if [[ -n "$force_type" && -n "$force_package" && -n "$query" ]]; then
        name="${query%%@*}"
    else
        name="${ADD_PACKAGE%%@*}"
    fi
    desc="${ADD_DESC:-$name}"
    local binary="${ADD_PACKAGE%%@*}"
    cap=$(add_default_capability "$name")
    phase=11
    check="cmd:$binary"
    checkwin="$check"

    case "$OS" in
        macos)
            mt="$ADD_SOURCE"; mp="$ADD_PACKAGE"
            ;;
        linux|wsl)
            lt="$ADD_SOURCE"; lp="$ADD_PACKAGE"
            ;;
    esac
    [[ "$wt" == "na" ]] && checkwin="na"

    add_check_duplicates "$cap" "$name" "$mt" "$mp" "$lt" "$lp" "$wt" "$wp" || return 1

    while :; do
        printf '\n  Add "%s"?\n\n' "$name"
        printf '    1  capability   %s\n' "$cap"
        printf '    2  phase        %s\n' "$phase"
        printf '    3  tier         %s\n' "$tier"
        printf '    4  size_mb      %s\n' "$size"
        printf '    5  description  %s\n' "$desc"
        printf '    6  check        %s\n' "$check"
        printf '    7  macOS        %s:%s\n' "$mt" "$mp"
        printf '    8  Linux        %s:%s\n' "$lt" "$lp"
        printf '    9  Windows      %s:%s\n' "$wt" "$wp"
        printf '   10  multiple_versions  %s\n' "$([[ "$multi" == "1" ]] && echo true || echo false)"
        if [[ "$multi" == "1" ]]; then
            printf '   11  extra versions      %s %s %s\n' "${mextras:--}" "${lextras:--}" "${wextras:--}"
        fi
        printf '\n'
        if [[ "$ASSUME_YES" == "1" ]]; then break; fi
        read -r -p "  Enter = save   e = edit   q = cancel: " choice || choice=""
        case "$choice" in
            '') break ;;
            q|Q) RUN_OUTCOME="add cancelled"; info "Cancelled."; return 0 ;;
            e|E|*) ;;
        esac
        read -r -p "  Edit which field (1-9): " field || field=""
        case "$field" in
            1) read -r -p "  capability [$cap]: " answer; cap="${answer:-$cap}" ;;
            2) read -r -p "  phase [$phase]: " answer; phase="${answer:-$phase}" ;;
            3) read -r -p "  tier [$tier]: " answer; tier="${answer:-$tier}" ;;
            4) read -r -p "  size_mb [$size]: " answer; size="${answer:-$size}" ;;
            5) read -r -p "  description [$desc]: " answer; desc="${answer:-$desc}" ;;
            6) read -r -p "  check [$check]: " answer; check="${answer:-$check}" ;;
            7) read -r -p "  macOS type:package [$mt:$mp]: " answer
               [[ -n "$answer" ]] && { mt="${answer%%:*}"; mp="${answer#*:}"; } ;;
            8) read -r -p "  Linux type:package [$lt:$lp]: " answer
               [[ -n "$answer" ]] && { lt="${answer%%:*}"; lp="${answer#*:}"; } ;;
            9) read -r -p "  Windows type:package [$wt:$wp]: " answer
               [[ -n "$answer" ]] && { wt="${answer%%:*}"; wp="${answer#*:}"; } ;;
            10) read -r -p "  Support multiple versions? [y/N]: " answer
                case "$answer" in
                    y|Y)
                        multi=1
                        read -r -p "  Extra packages/versions for $(os_label) (comma-separated): " answer
                        case "$OS" in
                            macos) mextras="$answer" ;;
                            linux|wsl) lextras="$answer" ;;
                        esac
                        ;;
                    *) multi=0 ;;
                esac ;;
            11) read -r -p "  Extra macOS packages: [$mextras]: " answer; [[ -n "$answer" ]] && mextras="$answer"
                read -r -p "  Extra Linux packages: [$lextras]: " answer; [[ -n "$answer" ]] && lextras="$answer"
                read -r -p "  Extra Windows packages: [$wextras]: " answer; [[ -n "$answer" ]] && wextras="$answer" ;;
            *) warn "Choose 1-11." ;;
        esac
    done

    case "$phase" in ''|*[!0-9]*) error "phase must be 1-11"; return 1 ;; esac
    if (( phase < 1 || phase > 11 )); then error "phase must be 1-11"; return 1; fi
    if [[ ! "$tier" =~ ^(req|[1-4])$ ]]; then error "tier must be req or 1-4"; return 1; fi
    if [[ ! "$size" =~ ^[0-9]+$ ]]; then error "size_mb must be a number"; return 1; fi
    if [[ ! "$cap" =~ ^[a-z0-9._-]+\.[a-z0-9._-]+$ ]]; then
        error "capability must look like area.tool (lowercase, dots/dashes/underscores)"
        return 1
    fi
    add_check_duplicates "$cap" "$name" "$mt" "$mp" "$lt" "$lp" "$wt" "$wp" || return 1

    item=$(jq -n \
        --arg cap "$cap" --arg name "$name" --argjson size "$size" --arg desc "$desc" \
        --arg tier "$tier" --arg check "$check" --arg checkwin "$checkwin" \
        --arg mt "$mt" --arg mp "$mp" --arg me "$me" \
        --arg lt "$lt" --arg lp "$lp" --arg le "$le" \
        --arg wt "$wt" --arg wp "$wp" --arg we "$we" \
        --arg multi "$multi" --arg mextras "$mextras" --arg lextras "$lextras" --arg wextras "$wextras" '
        def xlist($s): ($s | split(",") | map(gsub("^\\s+|\\s+$"; "")) | map(select(length>0)));
        def inst($t;$p;$e;$x): {type:$t}
            + (if $p=="" then {} else {package:$p} end)
            + (if $e=="" then {} else {extra:$e} end)
            + (if ($x|length)>0 then {extras:$x} else {} end);
        {capability:$cap,name:$name,size_mb:$size,description:$desc,tier:$tier,check:$check,
         install:{macos:inst($mt;$mp;$me;xlist($mextras)),linux:inst($lt;$lp;$le;xlist($lextras)),windows:inst($wt;$wp;$we;xlist($wextras))}}
        + (if $checkwin != $check then {check_windows:$checkwin} else {} end)
        + (if $multi == "1" then {multiple_versions:true} else {} end)')

    if [[ "$DRY_RUN" == "1" ]]; then
        printf '%s\n' "$item"
        info "Dry run: catalog.json was not changed."
        return 0
    fi

    tmp="$CATALOG_FILE.tmp.$$"
    if ! jq --argjson p "$phase" --argjson item "$item" \
        '.phases |= map(if .id==$p then .items += [$item] else . end)' \
        "$CATALOG_FILE" > "$tmp"; then
        rm -f "$tmp"
        error "Could not update catalog.json."
        return 1
    fi
    if ! jq -e '.version == 1 and (.phases | type == "array")' "$tmp" >/dev/null 2>&1; then
        rm -f "$tmp"
        error "The new catalog.json failed validation; the file was not changed."
        return 1
    fi
    mv "$tmp" "$CATALOG_FILE"
    load_catalog_data
    success "Added $cap to phase $phase."
    step "Run 'make catalog' to refresh docs/catalog.md."
    return 0
}

# ── Profile export / import ─────────────────────────────────────────────────
cmd_export() {
    local out="${1:-$PROFILE_FILE}" p i item cap name mb desc tier check pin extra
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
        printf 'capability\tselected\tversion\textras\n'
        for p in $(seq 1 11); do
            load_catalog "$p"
            for i in "${!CAT[@]}"; do
                item="${CAT[$i]}"
                IFS='|' read -r cap name mb desc tier check <<< "$item"
                IFS='|' read -r x_type x_pkg _ <<< "$(effective_resolve "$cap")"
                pin=$(pin_get "$cap")
                extra=$(extra_get "$cap")
                if [[ "$x_type" == "na" ]]; then
                    printf '%s\t0\t%s\t%s\n' "$cap" "$pin" "$extra"
                elif check_item "$check" "$x_type" "$x_pkg" "$cap"; then
                    printf '%s\t1\t%s\t%s\n' "$cap" "$pin" "$extra"     # you already have it
                elif is_skipped "$p" "$cap"; then
                    printf '%s\t0\t%s\t%s\n' "$cap" "$pin" "$extra"     # you said no
                elif tier_included "$tier"; then
                    printf '%s\t1\t%s\t%s\n' "$cap" "$pin" "$extra"     # your preset asks for it
                else
                    printf '%s\t0\t%s\t%s\n' "$cap" "$pin" "$extra"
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
    local file="$1" line cap val ver rest orig_cap extras count=0
    if [[ ! -f "$file" ]]; then error "No such profile: $file"; return 1; fi
    while IFS= read -r line; do
        case "$line" in
            capability*) continue ;;
            \#*) continue ;;
            '') continue ;;
        esac
        ver=""; extras=""
        case "$line" in
            *$'\t'*$'\t'*$'\t'*)
                extras="${line##*$'\t'}"
                rest="${line%$'\t'*}"
                ver="${rest##*$'\t'}"
                rest="${rest%$'\t'*}"
                cap="${rest%%$'\t'*}"
                val="${rest##*$'\t'}"
                ;;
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
        extras="${extras%$'\r'}"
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
            if [[ -n "$extras" ]]; then
                if ! extra_set "$cap" "$extras"; then
                    error "Profile rejected: invalid extras for $cap in $file"
                    return 1
                fi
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
    for p in $(seq 1 11); do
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
    for p in $(seq 1 11); do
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
  $PROG --phase 3            run just one phase (0-11)
  $PROG --items a,b          install or audit only these capability keys
  $PROG --pin cap=version    pin a runtime (lang.python=3.12, lang.node=22, lang.java=21)
  $PROG --extra cap=version  also install another runtime version (repeatable)
  $PROG --audit              what is installed, what is missing
  $PROG --selfcheck          validate the catalog (no changes)
  $PROG --update             update installed tools, pick which ones
  $PROG --self-update        refresh latest/stable versions in catalog.json
  $PROG --add name           search and add a tool to catalog.json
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
  --help, --version, --audit, --selfcheck, --status, --project,
  --revert-plan and --dry-run never create state, a log or a profile.
  --export writes the requested profile file (the default profile lives under
  the state directory); with --dry-run it writes nothing.
  jq is installed first if it is missing, because catalog.json needs it.

PRESETS
  starter    ~1.4 GB   essentials only, best for a first machine
  standard   ~3.7 GB   adds Java, databases, an IDE
  full       ~8.2 GB   everything except local AI models
  ai         ~15.7 GB  standard plus local language models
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
    printf '   7  Update catalog versions\n'
    printf '   8  Add a catalog item\n'
    printf '\n'
    local c="" p=""
    read -r -p "  Choose: " c || c=""
    case "$c" in
        1) DRY_RUN=1; do_setup 1 ;;
        2) read -r -p "  Phase number (0-11): " p || p=""; do_phase_filter "${p}" ;;
        3) show_status ;;
        4) verify_state_integrity; show_status ;;
        5) cmd_export "$PROFILE_FILE" ;;
        6) do_reset ;;
        7) cmd_self_update ;;
        8) read -r -p "  Tool/package name: " n || n=""; [[ -n "$n" ]] && cmd_add "$n" ;;
        *) info "Nothing chosen." ;;
    esac
}

do_phase_filter() {
    local p="$1"
    case "$p" in
        ''|*[!0-9]*) error "Phase must be a number 0-11"; return 1 ;;
    esac
    if (( p < 0 )) || (( p > 11 )); then error "Phase must be between 0 and 11"; return 1; fi
    if (( p == 0 )); then
        run_preflight
        show_status
        log_run_end "phase 0 complete"
        return 0
    fi
    if [[ "$(phase_status 0)" != "DONE" ]]; then run_preflight; fi
    run_phase "$p"
    show_status
    if (( ${#FAILED_SUMMARY[@]} > 0 )); then
        log_run_end "phase $p finished with failures"
        return 1
    fi
    log_run_end "phase $p complete"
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
    for p in $(seq 1 11); do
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
    if (( ${#FAILED_SUMMARY[@]} > 0 )); then
        log_run_end "setup finished with failures"
    else
        log_run_end "setup complete"
    fi
    printf '  State: %s\n' "$STATE_FILE"
    printf '\n'

    local q
    for q in $(seq 0 11); do
        if [[ "$(phase_status "$q")" == "FAILED" ]]; then HAD_FAILURE=1; fi
    done
}

# ── Main ────────────────────────────────────────────────────────────────────
main() {
    # Never run the whole thing as root: the remote installers, npm globals
    # and profile edits would all land in /root instead of the user's account.
    # There is deliberately no override; a test that runs as root is testing a
    # configuration devsetup does not support.
    if [[ "$(id -u)" == "0" ]]; then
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
    local add_arg="" add_source="" add_type="" add_package="" extra_args=""
    while (( $# > 0 )); do
        case "$1" in
            -h|--help)    mode="help";    shift ;;
            --version)    mode="version"; shift ;;
            --audit)      mode="audit";   shift ;;
            --selfcheck)  mode="selfcheck"; shift ;;
            --update)     mode="update";  shift ;;
            --self-update) mode="self_update"; shift ;;
            --add)
                if [[ -z "${2:-}" ]]; then error "--add needs a tool or package name"; exit 1; fi
                mode="add"; add_arg="$2"; shift 2 ;;
            --source)
                if [[ -z "${2:-}" ]]; then error "--source needs brew, apt or snap"; exit 1; fi
                add_source="$2"; shift 2 ;;
            --type)
                if [[ -z "${2:-}" ]]; then error "--type needs an installer type"; exit 1; fi
                add_type="$2"; shift 2 ;;
            --package)
                if [[ -z "${2:-}" ]]; then error "--package needs a package name"; exit 1; fi
                add_package="$2"; shift 2 ;;
            --extra)
                if [[ -z "${2:-}" ]]; then error "--extra needs cap=version (e.g. lang.python=3.12)"; exit 1; fi
                extra_args="${extra_args} ${2}"; shift 2 ;;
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
                if [[ -z "${2:-}" ]]; then error "--phase needs a number 0-11"; exit 1; fi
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

    # Keep everything a rehearsal's or audit's checks touch out of the real
    # home. This runs after the flags are parsed (so READ_ONLY is known) and
    # before the PATH bootstrap, catalog reads and package-manager probes.
    isolate_cache_writes

    # Track a final log entry only for runs that actually do work and create a
    # log. Read-only, dry-run, help and reset modes stay untouched.
    case "$mode" in
        ""|phase|import|verify|update|add|self_update) RUN_TRACK=1 ;;
        *) RUN_TRACK=0 ;;
    esac
    if [[ "$READ_ONLY" == "1" ]]; then RUN_TRACK=0; fi

    # A phase run without a terminal cannot answer the confirmation. A dry run
    # never asks, so it is allowed through without --yes. Validate the phase
    # number first, so a typo reports the real problem instead of the missing
    # terminal. Do this before any catalog read or prerequisite install, so it
    # cannot hang on a sudo/jq prompt.
    if [[ "$mode" == "phase" ]]; then
        case "$phase_arg" in
            ''|*[!0-9]*) error "Phase must be a number 0-11"; exit 1 ;;
        esac
        if (( phase_arg < 0 )) || (( phase_arg > 11 )); then
            error "Phase must be between 0 and 11"; exit 1
        fi
    fi
    if [[ "$mode" == "phase" ]] && [[ ! -t 0 ]] && [[ "$ASSUME_YES" != "1" ]] && [[ "$DRY_RUN" != "1" ]]; then
        error "No terminal attached for --phase. Add --yes to run it unattended."
        exit 1
    fi

    init_paths
    if [[ "$RUN_TRACK" == "1" ]]; then
        trap 'on_exit' EXIT
        trap 'RUN_OUTCOME="interrupted"; exit 130' INT TERM
    fi
    load_pins
    load_extras
    bootstrap_path

    # catalog.json is the source of truth. jq is a startup dependency on every
    # OS: install it before the first catalog read, even for read-only and
    # dry-run invocations, so a fresh host needs neither jq nor python3.
    case "$mode" in
        help|version|reset) ;;
        *)
            ensure_jq || exit 3
            load_catalog_data || exit 3
            ;;
    esac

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

    if [[ -n "$extra_args" ]]; then
        for _extra in $(printf '%s' "$extra_args" | tr ',' ' '); do
            [[ -z "$_extra" ]] && continue
            if [[ "$_extra" != *=* ]]; then error "--extra needs cap=version: $_extra"; exit 1; fi
            _cap=$(canonical_capability "${_extra%%=*}")
            _ver="${_extra#*=}"
            if ! validate_extra "$_cap" "$_ver"; then exit 1; fi
            extra_cli_put "$_cap" "$_ver"
            extra_set "$_cap" "$_ver"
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

    # Second pass: dispatch. Flags are fully known by now.
    case "$mode" in
        help)     print_help; exit 0 ;;
        version)  printf '%s %s\n' "$PROG" "$VERSION"; exit 0 ;;
        audit)    cmd_audit; exit 0 ;;
        selfcheck) cmd_selfcheck; exit $? ;;
        update)   run_update; if (( ${#FAILED_SUMMARY[@]} > 0 )); then exit 1; fi; exit 0 ;;
        self_update)
            if cmd_self_update; then log_run_end "${RUN_OUTCOME:-self-update complete}"; exit 0; fi
            log_run_end "self-update finished with failures"; exit 1 ;;
        add)
            if cmd_add "$add_arg" "$add_source" "$add_type" "$add_package"; then log_run_end "${RUN_OUTCOME:-add complete}"; exit 0; fi
            log_run_end "add finished with failures"; exit 1 ;;
        status)   NO_WRITE=1; show_status; exit 0 ;;
        verify)   verify_state_integrity; show_status; log_run_end "verify complete"; exit 0 ;;
        reset)    do_reset; exit 0 ;;
        project)  cmd_project "$project_arg"; exit $? ;;
        export)   cmd_export "$export_arg"; exit 0 ;;
        revert)   cmd_revert_plan; exit 0 ;;
        phase)    do_phase_filter "$phase_arg"; exit $? ;;
    esac

    if [[ -n "$import_arg" ]]; then
        cmd_import "$import_arg" || exit 1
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
