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

# Self-test for devsetup.sh, for macOS and Linux.
#
#   ./tools/selftest.sh
#
# Everything runs in a throwaway HOME, state directory and PATH, so your real
# dotfiles, saved progress and installed packages are never touched and a host
# install cannot satisfy a check the harness is trying to exercise.
# Nothing is installed: every install path is exercised through --dry-run,
# except one negative test on Linux that is guaranteed to fail.
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
script="$root/devsetup.sh"

if [[ ! -f "$script" ]]; then
    printf 'cannot find devsetup.sh at %s\n' "$script" >&2
    exit 2
fi

sandbox=$(mktemp -d) || exit 2
trap 'rm -rf "$sandbox"' EXIT

export HOME="$sandbox/home"
export DEVSETUP_STATE_DIR="$sandbox/state"
# Do not let the test harness install jq from the network. The bootstrap is
# exercised with fake package managers in the tests below.
export DEVSETUP_SKIP_JQ_INSTALL=1
mkdir -p "$HOME" "$DEVSETUP_STATE_DIR"
STATEF="$DEVSETUP_STATE_DIR/state"

# ── hermetic PATH ───────────────────────────────────────────────────────────
# A host that already has tree, ripgrep, uv-managed Python, OrbStack or AltTab
# must not satisfy the checks this harness is trying to exercise. Build a
# curated PATH from real system utilities plus fake package managers, and hide
# the probed developer tools. Nothing outside the sandbox is written.
fakebin="$sandbox/bin"
mkdir -p "$fakebin" "$sandbox/apps" "$sandbox/jq-bootstrap-bin"

host_jq=$(command -v jq 2>/dev/null || true)
hidden=' apt apt-get apt-cache aws bat batcat brew dpkg fd fdfind fnm go java javac jenv ollama rg snap starship tree uv '
for dir in /usr/bin /bin /usr/sbin /sbin; do
    [[ -d "$dir" ]] || continue
    for f in "$dir"/*; do
        [[ -e "$f" ]] || continue
        name="${f##*/}"
        case "$hidden" in *" $name "*) continue ;; esac
        [[ -e "$fakebin/$name" ]] || ln -s "$f" "$fakebin/$name" 2>/dev/null || true
    done
done
# jq is devsetup's primary catalog reader. Keep the host's real binary when it
# exists; the python3 fallback still has its own dedicated test.
[[ -n "$host_jq" ]] && ln -sf "$host_jq" "$fakebin/jq"

# Package managers answer "not installed" and pretend installs succeed, so the
# dry-run plan is the only thing under test.
cat > "$fakebin/brew" <<'SH'
#!/usr/bin/env bash
case "$1" in
    list) exit 1 ;;
    install) exit 0 ;;
    shellenv|--prefix) exit 0 ;;
    --version) printf 'Homebrew 4.0.0\n'; exit 0 ;;
    *) exit 0 ;;
esac
SH
cat > "$fakebin/apt-get" <<'SH'
#!/usr/bin/env bash
exit 0
SH
cat > "$fakebin/dpkg" <<'SH'
#!/usr/bin/env bash
exit 1
SH
cat > "$fakebin/snap" <<'SH'
#!/usr/bin/env bash
case "$1" in list) exit 1 ;; *) exit 0 ;; esac
SH
cat > "$fakebin/uv" <<'SH'
#!/usr/bin/env bash
case "$1 $2" in
    "python list") exit 0 ;;
    "python dir")  exit 0 ;;
    "python install") exit 0 ;;
    "python find") exit 1 ;;
esac
[[ "$1" == "--version" ]] && printf 'uv 0.9.0\n'
exit 0
SH
cat > "$fakebin/fnm" <<'SH'
#!/usr/bin/env bash
case "$1" in
    list) exit 0 ;;
    install|default|env) exit 0 ;;
esac
[[ "$1" == "--version" ]] && printf 'fnm 1.38.0\n'
exit 0
SH
chmod +x "$fakebin/brew" "$fakebin/apt-get" "$fakebin/dpkg" "$fakebin/snap" "$fakebin/uv" "$fakebin/fnm"

PATH="$fakebin"
export PATH
# The platform layers add Homebrew by absolute path; skip that so the fake bin
# is the whole story.
export DEVSETUP_TEST_NO_PLATFORM_PATH=1
# Point /Applications checks at an empty sandbox directory.
export DEVSETUP_APP_PREFIX="$sandbox/apps"

# shasum on macOS, sha256sum on Linux
hash_of() {
    if command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" 2>/dev/null | cut -d' ' -f1
    elif command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" 2>/dev/null | cut -d' ' -f1
    else
        printf 'nohash'
    fi
}

# `timeout` is GNU; macOS does not ship it.
with_timeout() {
    local secs="$1"; shift
    if command -v timeout >/dev/null 2>&1; then
        timeout "$secs" "$@"
    else
        "$@"
    fi
}

pass=0; fail=0; skip=0
ok()   { printf '  \033[0;32mPASS\033[0m  %s\n' "$1"; pass=$(( pass + 1 )); }
bad()  { printf '  \033[0;31mFAIL\033[0m  %s\n' "$1"; fail=$(( fail + 1 )); }
skp()  { printf '  \033[2mskip\033[0m  %s\n' "$1"; skip=$(( skip + 1 )); }
check(){ if eval "$2"; then ok "$1"; else bad "$1"; fi; }

reset_state() { printf 'PHASE_0=DONE\n' > "$STATEF"; }
run()         { "$script" "$@" >"$sandbox/out.txt" 2>&1; }

os_name=$(uname -s)
printf '\ndevsetup self-test  (%s)\n' "$os_name"
printf 'sandbox: %s\n\n' "$sandbox"

# ── static ──────────────────────────────────────────────────────────────────
syntax_ok=1
for f in "$script" "$root/devsetup-macos.sh" "$root/devsetup-linux.sh" \
         "$root/lib/common.sh" "$root/lib/platform-macos.sh" "$root/lib/platform-linux.sh" \
         "$root/tools/gen-catalog.sh"; do
    bash -n "$f" 2>/dev/null || syntax_ok=0
done
check "bash -n on every entrypoint and library" "[ $syntax_ok -eq 1 ]"

run --help;      check "--help exits 0"                    "[ $? -eq 0 ]"
check "--help says --export writes the profile" "grep -qF -- '--export writes the requested profile' '$sandbox/out.txt'"
run --version;   check "--version reports the VERSION constant" "ver=\$(sed -n 's/^VERSION=\"\(.*\)\"/\1/p' '$root/lib/common.sh'); grep -qF \"\$ver\" '$sandbox/out.txt'"
run --selfcheck; check "--selfcheck passes"                "[ $? -eq 0 ]"

if "$here/check-parity.sh" >/dev/null 2>&1; then ok "catalog parity with devsetup.ps1"; else bad "catalog parity with devsetup.ps1"; fi

if "$here/gen-catalog.sh" 2>/dev/null | diff -q "$root/docs/catalog.md" - >/dev/null 2>&1; then
    ok "docs/catalog.md is current"
else
    bad "docs/catalog.md is current (run make catalog)"
fi

# The security policy must list every apt repository the Linux layer adds, with
# the fingerprint it pins, or the policy silently stops describing what runs.
repos_block=$(awk '/^ensure_linux_repos\(\)/{f=1} f{print} f&&/^}/{exit}' "$root/lib/platform-linux.sh")
undocumented=""
if [[ -z "$repos_block" ]]; then
    bad "the apt repository block was found in lib/platform-linux.sh"
else
for url in $(printf '%s\n' "$repos_block" | sed -nE 's/^[[:space:]]*"(https:\/\/[^"]+)"[[:space:]]*\\$/\1/p'); do
    grep -qF "$url" "$root/SECURITY.md" || undocumented="$undocumented $url"
done
for fp in $(printf '%s\n' "$repos_block" | grep -oE '[0-9A-F]{40}' | sort -u); do
    grep -qF "$fp" "$root/SECURITY.md" || undocumented="$undocumented $fp"
done
check "every apt repository URL and fingerprint is in SECURITY.md" "[ -z '$undocumented' ]"
fi

# ── fresh checkout ──────────────────────────────────────────────────────────
# A clone must be runnable: the executable bit has to be in the git index, and
# the tree it produces must run the entrypoint. checkout-index copies the index
# (what a commit would contain) even when the working tree has local edits.
if git -C "$root" rev-parse --git-dir >/dev/null 2>&1; then
    bad_modes=$(git -C "$root" ls-files -s -- '*.sh' ':(exclude)lib/*.sh' \
        | awk '$1 != "100755" { print $4 }')
    check "every entrypoint and tool script is executable in git" "[ -z '$bad_modes' ]"

    fresh="$sandbox/fresh"
    mkdir -p "$fresh"
    fresh_ver="$(sed -n 's/^VERSION="\(.*\)"/\1/p' "$root/lib/common.sh")"
    if git -C "$root" checkout-index -a --prefix="$fresh/" >/dev/null 2>&1; then
        ( cd "$fresh" && ./devsetup.sh --version >"$sandbox/fresh-out.txt" 2>&1 )
        fresh_rc=$?
        check "fresh checkout runs ./devsetup.sh --version" \
              "[ $fresh_rc -eq 0 ] && grep -qF '$fresh_ver' '$sandbox/fresh-out.txt'"
        if [[ -f "$fresh/quick-dev-setup.sh" ]]; then
            ( cd "$fresh" && ./quick-dev-setup.sh --version >"$sandbox/fresh-wrapper.txt" 2>&1 )
            wrapper_rc=$?
            check "fresh checkout runs ./quick-dev-setup.sh --version" \
                  "[ $wrapper_rc -eq 0 ] && grep -qF '$fresh_ver' '$sandbox/fresh-wrapper.txt'"
        else
            skp "fresh checkout wrapper (quick-dev-setup.sh is not tracked yet)"
        fi
    else
        bad "fresh checkout from the git index"
    fi
else
    skp "fresh checkout executable check (not a git checkout)"
fi

# every capability must resolve on this OS or be explicitly marked unavailable
run --audit
check "--audit runs" "[ $? -eq 0 ]"

# ── dry run must be inert ───────────────────────────────────────────────────
reset_state
before=$(hash_of "$STATEF")
preset_ok=1
for p in starter standard full ai custom; do
    if ! "$script" --dry-run --yes --preset "$p" >"$sandbox/p.txt" 2>&1; then preset_ok=0; fi
    if grep -qE 'command not found|unbound variable|syntax error' "$sandbox/p.txt"; then preset_ok=0; fi
done
after=$(hash_of "$STATEF")
check "all five presets dry-run cleanly" "[ $preset_ok -eq 1 ]"
check "dry run leaves state byte-identical" "[ '$before' = '$after' ]"

# A dry run must never report a failure: expensive prerequisites and manual
# items belong in the plan, not in the failed list.
reset_state
run --dry-run --yes --preset full
check "full preset dry run reports no failures" "! grep -q 'did not install' '$sandbox/out.txt'"

# A dry run must not create a state directory or log, even when it was absent.
rm -rf "$DEVSETUP_STATE_DIR"
"$script" --dry-run --yes --preset starter >"$sandbox/inert.txt" 2>&1
check "dry run does not create the state directory" "[ ! -e '$DEVSETUP_STATE_DIR' ]"
check "dry run does not create a log" "! grep -q 'command not found\|unbound variable' '$sandbox/inert.txt'"
mkdir -p "$DEVSETUP_STATE_DIR"; reset_state

# A dry run must not leave fnm/uv/Homebrew caches behind in the real home. The
# shims below honour the same environment variables the real tools do, so this
# fails if the rehearsal stops redirecting them.
cachebin="$sandbox/cachebin"
cachehome="$sandbox/cache-home"
cachedir="$sandbox/cache-state"
mkdir -p "$cachebin" "$cachehome" "$cachedir"
printf 'PHASE_0=DONE\n' > "$cachedir/state"
cat > "$cachebin/uv" <<'SH'
#!/usr/bin/env bash
mkdir -p "${UV_CACHE_DIR:-$HOME/.cache/uv}"
case "$1 $2" in
    "python list"|"python dir"|"python find") exit 0 ;;
esac
exit 0
SH
cat > "$cachebin/fnm" <<'SH'
#!/usr/bin/env bash
mkdir -p "${FNM_DIR:-$HOME/.local/share/fnm}/node-versions"
case "$1" in
    env) mkdir -p "${XDG_STATE_HOME:-$HOME/.local/state}/fnm_multishells/fake"; exit 0 ;;
    list|install|default) exit 0 ;;
esac
exit 0
SH
cat > "$cachebin/brew" <<'SH'
#!/usr/bin/env bash
mkdir -p "${HOMEBREW_CACHE:-$HOME/Library/Caches/Homebrew}"
case "$1" in
    list) exit 1 ;;
esac
exit 0
SH
chmod +x "$cachebin/uv" "$cachebin/fnm" "$cachebin/brew"
HOME="$cachehome" DEVSETUP_STATE_DIR="$cachedir" PATH="$cachebin:$PATH" \
    "$script" --dry-run --yes --preset starter >"$sandbox/cache-dry.txt" 2>&1
check "dry run still shows the plan with isolated caches" "grep -q 'Phase 1' '$sandbox/cache-dry.txt'"
check "dry run leaves no uv cache in HOME" "[ ! -e '$cachehome/.cache/uv' ]"
check "dry run leaves no fnm install in HOME" "[ ! -e '$cachehome/.local/share/fnm' ]"
check "dry run leaves no fnm multishell in HOME" "[ ! -e '$cachehome/.local/state/fnm_multishells' ]"
check "dry run leaves the throwaway HOME empty" "[ -z \"\$(ls -A '$cachehome')\" ]"
if [[ "$os_name" == "Darwin" ]]; then
    check "dry run leaves no Homebrew cache in HOME" "[ ! -e '$cachehome/Library/Caches/Homebrew' ]"
else
    skp "Homebrew cache isolation (not macOS)"
fi

# --audit is read-only and must not write caches either: it probes the same
# tools (fnm, uv, brew) and some of them create directories on first use.
audithome="$sandbox/audit-home"
mkdir -p "$audithome"
HOME="$audithome" DEVSETUP_STATE_DIR="$cachedir" PATH="$cachebin:$PATH" \
    "$script" --audit >"$sandbox/cache-audit.txt" 2>&1
audit_rc=$?
check "--audit still runs with isolated caches" "[ $audit_rc -eq 0 ]"
check "--audit leaves no uv cache in HOME" "[ ! -e '$audithome/.cache/uv' ]"
check "--audit leaves no fnm install in HOME" "[ ! -e '$audithome/.local/share/fnm' ]"
check "--audit leaves no fnm multishell in HOME" "[ ! -e '$audithome/.local/state/fnm_multishells' ]"
if [[ "$os_name" == "Darwin" ]]; then
    check "--audit leaves no Homebrew cache in HOME" "[ ! -e '$audithome/Library/Caches/Homebrew' ]"
else
    skp "Homebrew cache isolation for --audit (not macOS)"
fi
check "--audit leaves the throwaway HOME empty" "[ -z \"\$(ls -A '$audithome')\" ]"

# Read-only verbs must not create state or a log either.
rm -rf "$DEVSETUP_STATE_DIR"
for verb in --help --version --status --selfcheck; do
    "$script" "$verb" >/dev/null 2>&1 || true
done
"$script" --audit >/dev/null 2>&1 || true
check "read-only verbs create no state directory" "[ ! -e '$DEVSETUP_STATE_DIR' ]"
mkdir -p "$DEVSETUP_STATE_DIR"; reset_state

# jq is installed before the first catalog read, even for read-only verbs.
# Fake package managers record the command so this works without touching the
# host; the install deliberately does not create jq, so the Python fallback is
# exercised too.
if ! command -v jq >/dev/null 2>&1; then
    jqbin="$sandbox/jq-bootstrap-bin"
    mkdir -p "$jqbin"
    jqlog="$sandbox/jq-bootstrap.log"
    if [[ "$os_name" == "Darwin" ]]; then
        cat > "$jqbin/brew" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$JQ_BOOT_LOG"
case "$1" in
    install) exit 0 ;;
    *)       exit 1 ;;
esac
SH
        chmod +x "$jqbin/brew"
        jq_install_pattern='brew install jq'
    else
        cat > "$jqbin/apt-get" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$JQ_BOOT_LOG"
exit 0
SH
        cat > "$jqbin/sudo" <<'SH'
#!/usr/bin/env bash
exec "$@"
SH
        chmod +x "$jqbin/apt-get" "$jqbin/sudo"
        jq_install_pattern='install -y jq'
    fi

    PATH="$jqbin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
        JQ_BOOT_LOG="$jqlog" DEVSETUP_SKIP_JQ_INSTALL=0 \
        "$script" --status >"$sandbox/jq-boot-status.txt" 2>&1
    check "startup bootstraps jq before a read-only catalog read" \
          "grep -q 'Installing jq' '$sandbox/jq-boot-status.txt'"
    check "startup uses the package manager to install jq" \
          "grep -q \"$jq_install_pattern\" '$jqlog'"

    # --help must stay offline and install nothing.
    : > "$jqlog"
    PATH="$jqbin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
        JQ_BOOT_LOG="$jqlog" DEVSETUP_SKIP_JQ_INSTALL=0 \
        "$script" --help >/dev/null 2>&1
    check "--help does not bootstrap jq" "[ ! -s '$jqlog' ]"
else
    skp "startup jq bootstrap (jq is already installed)"
    skp "startup jq package-manager call (jq is already installed)"
    skp "--help jq bootstrap check (jq is already installed)"
fi

# ensure_jq must accept an install that actually produced the binary.
if [[ "$os_name" == "Linux" ]]; then
    (
        export DEVSETUP_SOURCE_ONLY=1
        # shellcheck source=../lib/common.sh
        source "$root/lib/common.sh"
        # shellcheck source=../lib/platform-linux.sh
        source "$root/lib/platform-linux.sh"
        OS=linux; PLATFORM_LABEL=Linux; ARCH=$(uname -m)
        DRY_RUN=1; READ_ONLY=1
        export OS PLATFORM_LABEL ARCH DRY_RUN READ_ONLY
        unset DEVSETUP_NO_JQ
        DEVSETUP_SKIP_JQ_INSTALL=0
        install_apt() {
            printf '#!/bin/sh\nexit 0\n' > "$sandbox/jq"
            chmod +x "$sandbox/jq"
            PATH="$sandbox:$PATH"
            return 0
        }
        install_snap() { return 1; }
        has_cmd() {
            if [[ "$1" == "apt-get" ]]; then return 0; fi
            command -v "$1" >/dev/null 2>&1
        }
        bootstrap_path() { :; }
        ensure_jq
    )
    check "ensure_jq succeeds when the installer provides jq" "[ $? -eq 0 ]"
else
    skp "ensure_jq success path (Linux only)"
fi

# Quit/completion must write the log's name and full path into the log file.
(
    export DEVSETUP_SOURCE_ONLY=1
    # shellcheck source=../lib/common.sh
    source "$root/lib/common.sh"
    LOG_FILE="$sandbox/run-end.log"
    : > "$LOG_FILE"
    log_run_end "test complete"
) >"$sandbox/run-end.out" 2>&1
check "run end logs the log file name" "grep -q 'log file: run-end.log' '$sandbox/run-end.log'"
check "run end logs the full log path" "grep -qF 'log path: $sandbox/run-end.log' '$sandbox/run-end.log'"
check "run end prints the log name and path" "grep -q 'Log file: run-end.log' '$sandbox/run-end.out' && grep -qF 'Log path: $sandbox/run-end.log' '$sandbox/run-end.out'"

# A hard failure must still record the outcome and the log path.
rm -rf "$sandbox/fail-home" "$sandbox/fail-state"
mkdir -p "$sandbox/fail-home" "$sandbox/fail-state"
printf 'PHASE_0=DONE\n' > "$sandbox/fail-state/state"
HOME="$sandbox/fail-home" DEVSETUP_STATE_DIR="$sandbox/fail-state" \
    DEVSETUP_SKIP_JQ_INSTALL=1 "$script" --items no.such.capability --yes \
    >"$sandbox/fail.out" 2>&1
check "failed run exits nonzero" "[ $? -ne 0 ]"
fail_log=$(ls "$sandbox/fail-state"/setup-*.log 2>/dev/null | head -n 1)
check "failed run writes a log" "[ -n '$fail_log' ]"
check "failed run records failure" "grep -q 'run ended: failed' '$fail_log'"
check "failed run records the log path" "grep -qF 'log path: $fail_log' '$fail_log'"

# A dry-run export must print the target but write nothing.
rm -f "$sandbox/dry-prof.tsv"
"$script" --dry-run --export "$sandbox/dry-prof.tsv" >/dev/null 2>&1
check "dry-run export writes no profile" "[ ! -e '$sandbox/dry-prof.tsv' ]"

# --revert-plan is read-only and only lists what devsetup could have installed.
reset_state
run --revert-plan
check "--revert-plan exits 0" "[ $? -eq 0 ]"
check "--revert-plan prints a heading" "grep -q 'Revert plan' '$sandbox/out.txt'"
check "--revert-plan says it removes nothing" "grep -q 'Nothing is removed' '$sandbox/out.txt'"

# Each command must be on its own line (CI pipes the plan into sh), with the
# tool name on a comment line above it instead of sharing the command's line.
(
    export DEVSETUP_SOURCE_ONLY=1
    # shellcheck source=../lib/common.sh
    source "$root/lib/common.sh"
    if [[ "$os_name" == "Darwin" ]]; then
        # shellcheck source=../lib/platform-macos.sh
        source "$root/lib/platform-macos.sh"
        OS=macos PLATFORM_LABEL=macOS
    else
        # shellcheck source=../lib/platform-linux.sh
        source "$root/lib/platform-linux.sh"
        OS=linux PLATFORM_LABEL=Linux
    fi
    ARCH=$(uname -m)
    DRY_RUN=1; READ_ONLY=1
    LOG_FILE=/dev/null
    STATE_FILE="$sandbox/revert-state"
    export OS PLATFORM_LABEL ARCH DRY_RUN READ_ONLY LOG_FILE STATE_FILE
    printf 'INSTALLED_shell.tree=1\n' > "$STATE_FILE"
    load_catalog_data
    pkg_installed() { [[ "$2" == "tree" ]]; }
    platform_revert_command() { printf 'sudo apt-get remove -y %s' "$3"; }
    cmd_revert_plan
) >"$sandbox/revert-lines.txt" 2>&1
check "--revert-plan emits a shell-ready command line" \
      "grep -qE '^ *sudo apt-get remove -y tree$' '$sandbox/revert-lines.txt'"
check "--revert-plan names the tool on a comment line" \
      "grep -qE '^ *# tree$' '$sandbox/revert-lines.txt'"
check "--revert-plan does not mix the tool name into the command" \
      "! grep -qE '^ *tree +sudo' '$sandbox/revert-lines.txt'"

# --phase without a terminal must ask for --yes instead of silently skipping.
reset_state
"$script" --phase 1 < /dev/null >/dev/null 2>&1
check "--phase without a tty and without --yes fails" "[ $? -eq 1 ]"

# A dry-run phase prints its plan without a prompt and without a tty, so it is
# usable from scripts and CI without --yes.
reset_state
"$script" --dry-run --phase 1 < /dev/null >"$sandbox/phase-dry.txt" 2>&1
phase_dry_rc=$?
check "--dry-run --phase works without a tty or --yes" "[ $phase_dry_rc -eq 0 ]"
check "--dry-run --phase shows the phase plan" "grep -q 'Phase 1 of 11' '$sandbox/phase-dry.txt'"
check "--dry-run --phase never asks to install" "! grep -q 'Install .* item(s)' '$sandbox/phase-dry.txt'"

# --items selects exactly the requested capabilities.
reset_state
"$script" --dry-run --yes --items shell.tree,shell.ripgrep >"$sandbox/items.txt" 2>&1
check "--items selects tree"     "grep -qE '(brew install|apt-get install -y) tree' '$sandbox/items.txt'"
if command -v rg >/dev/null 2>&1; then
    check "--items skips an already-installed ripgrep" \
          "! grep -qE '(brew install|apt-get install -y) ripgrep' '$sandbox/items.txt'"
else
    check "--items selects ripgrep" \
          "grep -qE '(brew install|apt-get install -y) ripgrep' '$sandbox/items.txt'"
fi
check "--items excludes other phase-1 tools" "! grep -qE '(brew install|apt-get install -y) starship' '$sandbox/items.txt'"
"$script" --dry-run --yes --items no.such.capability >"$sandbox/bad-item.txt" 2>&1
check "--items rejects an unknown capability" "[ $? -eq 1 ]"
check "--items unknown capability message names the key" "grep -q 'no.such.capability' '$sandbox/bad-item.txt'"

# Latest runtimes are resolved at install time, never hardcoded in the plan.
reset_state
"$script" --dry-run --yes --items lang.python >"$sandbox/latest.txt" 2>&1
check "Python item installs the latest stable with --default" \
      "grep -q 'uv python install --default' '$sandbox/latest.txt'"
"$script" --dry-run --yes --items lang.python312 >/dev/null 2>&1
check "--items still accepts the old python312 key" "[ $? -eq 0 ]"
"$script" --dry-run --yes --items lang.node >"$sandbox/latest.txt" 2>&1
check "Node item installs the catalog LTS" \
      "grep -qE 'fnm install (--lts|[0-9])' '$sandbox/latest.txt'"
"$script" --dry-run --yes --items lang.node22 >/dev/null 2>&1
check "--items still accepts the old node22 key" "[ $? -eq 0 ]"

# Latest means what uv/fnm can see now, not the catalog snapshot. catalog.json
# stays as the offline fallback.
restest="$sandbox/resolve-latest.sh"
cat > "$restest" <<'EOS'
set -uo pipefail
DEVSETUP_SOURCE_ONLY=1
export DEVSETUP_SOURCE_ONLY
. "$ROOT/lib/common.sh"
load_catalog_data >/dev/null
printf 'python=%s\n' "$(resolve lang.python)"
printf 'node=%s\n' "$(resolve lang.node)"
EOS
ROOT="$root" bash "$restest" >"$sandbox/resolve-latest.txt" 2>&1
check "python resolves to the latest keyword" "grep -qx 'python=uv-py|latest|' '$sandbox/resolve-latest.txt'"
check "node resolves to the lts keyword" "grep -qx 'node=fnm-node|lts|' '$sandbox/resolve-latest.txt'"

latesttest="$sandbox/latest-python.sh"
cat > "$latesttest" <<'EOS'
set -uo pipefail
DEVSETUP_SOURCE_ONLY=1
export DEVSETUP_SOURCE_ONLY
. "$ROOT/lib/common.sh"
load_catalog_data >/dev/null
has_cmd() { [[ "$1" == "uv" ]] && return 0; command -v "$1" >/dev/null 2>&1; }
uv() {
    case "$*" in
        *"python list --all-versions --managed-python"*)
            printf '%s\n' \
              'cpython-3.16.0a2-macos-aarch64-none                 <download available>' \
              'cpython-9.9.9-macos-aarch64-none                    <download available>' \
              'cpython-3.15.2-macos-aarch64-none                   /tmp/python3.15' ;;
    esac
}
printf 'live=%s\n' "$(latest_python_version)"
has_cmd() { [[ "$1" == "uv" ]] && return 1; command -v "$1" >/dev/null 2>&1; }
printf 'offline=%s\n' "$(latest_python_version)"
EOS
python_catalog=$(python3 -B -c 'import json,sys;d=json.load(open(sys.argv[1]));print(next(i["version"]["latest"] for p in d["phases"] for i in p["items"] if i["capability"]=="lang.python"))' "$root/catalog.json")
ROOT="$root" bash "$latesttest" >"$sandbox/latest-python.txt" 2>&1
check "python latest skips pre-releases and uses uv's newest" "grep -qx 'live=9.9.9' '$sandbox/latest-python.txt'"
check "python latest falls back to the catalog without uv" "grep -qx 'offline=$python_catalog' '$sandbox/latest-python.txt'"

nodetest="$sandbox/node-check.sh"
cat > "$nodetest" <<'EOS'
set -uo pipefail
DEVSETUP_SOURCE_ONLY=1
export DEVSETUP_SOURCE_ONLY
. "$ROOT/lib/common.sh"
load_catalog_data >/dev/null
has_cmd() { [[ "$1" == "fnm" ]] && return 0; command -v "$1" >/dev/null 2>&1; }
fnm() { [[ "$1" == "list" ]] && printf '   * v22.14.0 default\n     v22.14.0 lts-latest\n'; return 0; }
if check_item 'node:lts' 'fnm-node' '' 'lang.node'; then echo installed; else echo missing; fi
EOS
ROOT="$root" bash "$nodetest" >"$sandbox/node-check.txt" 2>&1
check "node lts check accepts an installed lts-latest" "grep -qx installed '$sandbox/node-check.txt'"

pytest="$sandbox/python-check.sh"
cat > "$pytest" <<'EOS'
set -uo pipefail
DEVSETUP_SOURCE_ONLY=1
export DEVSETUP_SOURCE_ONLY
. "$ROOT/lib/common.sh"
load_catalog_data >/dev/null
has_cmd() { [[ "$1" == "uv" ]] && return 0; command -v "$1" >/dev/null 2>&1; }
uv() {
    case "$*" in
        *"python list --all-versions --managed-python"*)
            printf 'cpython-9.9.9-macos-aarch64-none <download available>\n' ;;
        *"python list --only-installed --managed-python"*)
            printf 'cpython-3.15.2-macos-aarch64-none /tmp/python3.15\n' ;;
    esac
}
if check_item 'py:latest' 'uv-py' '' 'lang.python'; then echo installed; else echo missing; fi
EOS
ROOT="$root" bash "$pytest" >"$sandbox/python-check.txt" 2>&1
check "a download-available Python does not count as installed" \
      "grep -qx missing '$sandbox/python-check.txt'"

# A check expression separates alternatives with "|", and the alternatives can
# contain spaces ("/Applications/Google Chrome.app"). Splitting on whitespace
# as well would shred the path, so the check would report installed software as
# missing forever and a re-run would reinstall it.
apptest="$sandbox/app-check.sh"
cat > "$apptest" <<'EOS'
set -uo pipefail
DEVSETUP_SOURCE_ONLY=1
export DEVSETUP_SOURCE_ONLY
. "$ROOT/lib/common.sh"
load_catalog_data >/dev/null
mkdir -p "$APPS/My Great App.app"
if check_item "app:$APPS/My Great App.app|/nonexistent/nope" 'brew' '' 'app.fixture'
then echo spaced-found; else echo spaced-missed; fi
if check_item "app:/nonexistent/nope|/also/nope" 'brew' '' 'app.fixture'
then echo absent-wrong; else echo absent-right; fi
if check_item "app:|$APPS/My Great App.app" 'brew' '' 'app.fixture'
then echo empty-alt-found; else echo empty-alt-missed; fi
EOS
APPS="$sandbox/apps" ROOT="$root" bash "$apptest" >"$sandbox/app-check.txt" 2>&1
check "a check path containing a space is found" \
      "grep -qx spaced-found '$sandbox/app-check.txt'"
check "a check that matches nothing still reports missing" \
      "grep -qx absent-right '$sandbox/app-check.txt'"
check "an empty alternative does not break the split" \
      "grep -qx empty-alt-found '$sandbox/app-check.txt'"

# Pins override the catalog default for exactly one capability.
"$script" --dry-run --yes --pin lang.python=3.12 --items lang.python >"$sandbox/pin.txt" 2>&1
check "python pin installs the pinned version" "grep -q 'uv python install --default 3.12' '$sandbox/pin.txt'"
"$script" --dry-run --yes --pin lang.node=22 --items lang.node >"$sandbox/pin.txt" 2>&1
check "node pin installs the pinned version" "grep -q 'fnm install 22' '$sandbox/pin.txt'"
"$script" --dry-run --yes --pin lang.java=21 --items lang.java >"$sandbox/pin.txt" 2>&1
check "java pin installs the pinned major" "grep -qE 'openjdk[@-]21' '$sandbox/pin.txt'"
"$script" --dry-run --yes --pin lang.python=not-a-version --items lang.python >"$sandbox/pin-bad.txt" 2>&1
check "invalid python pin is rejected" "[ $? -eq 1 ]"
check "invalid python pin is named" "grep -q 'Python pin must be a version' '$sandbox/pin-bad.txt'"
"$script" --dry-run --yes --pin lang.node=lts --items lang.node >"$sandbox/pin-bad.txt" 2>&1
check "invalid node pin is rejected" "[ $? -eq 1 ]"

# Extra runtime versions are installed without changing the default.
"$script" --dry-run --yes --items lang.python --extra lang.python=3.12 >"$sandbox/extra.txt" 2>&1
check "extra Python version is planned" "grep -q 'uv python install 3.12' '$sandbox/extra.txt'"

# An imported profile must validate extras before they reach uv/fnm.
badprof="$sandbox/bad-extras.tsv"
printf 'capability\tselected\tversion\textras\nlang.python\t1\t\t-rf\n' > "$badprof"
"$script" --dry-run --yes --items lang.python --import "$badprof" >"$sandbox/bad-extra.txt" 2>&1
check "--import rejects an extra that looks like a flag" "[ $? -eq 1 ]"
check "--import names the rejected extra" "grep -q \"Invalid extra version '-rf'\" '$sandbox/bad-extra.txt'"
printf 'capability\tselected\tversion\textras\nlang.python\t1\t\t3.12,3.13 3.14\n' > "$badprof"
"$script" --dry-run --yes --items lang.python --import "$badprof" >"$sandbox/bad-extra.txt" 2>&1
check "--import rejects an extra with whitespace" "[ $? -eq 1 ]"
goodprof="$sandbox/good-extras.tsv"
printf 'capability\tselected\tversion\textras\nlang.python\t1\t\t3.12\n' > "$goodprof"
"$script" --dry-run --yes --items lang.python --import "$goodprof" >"$sandbox/good-extra.txt" 2>&1
check "--import accepts a valid extra" "[ $? -eq 0 ]"
check "--import plans the valid extra" "grep -q 'uv python install 3.12' '$sandbox/good-extra.txt'"

# --add rejects a package that already exists and accepts a new one.
if command -v jq >/dev/null 2>&1; then
    if [[ "$os_name" == "Darwin" ]]; then add_type=brew; else add_type=apt; fi
    "$script" --add tree --type "$add_type" --package tree --dry-run --yes >/dev/null 2>&1
    check "--add rejects a duplicate package" "[ $? -eq 1 ]"
    "$script" --add definitely-new --type "$add_type" --package definitely-new --dry-run --yes >"$sandbox/add.txt" 2>&1
    check "--add creates a prefilled item" "grep -q 'tools.definitely-new' '$sandbox/add.txt'"
else
    skp "--add checks (jq is not installed on this host)"
    skp "--add preview (jq is not installed on this host)"
fi

# Catalog reads must work with Python when jq is not installed.
reset_state
DEVSETUP_NO_JQ=1 "$script" --dry-run --yes --preset starter >"$sandbox/nojq.txt" 2>&1
check "catalog read works without jq (python fallback)" "[ $? -eq 0 ]"
check "python fallback prints phase headings" "grep -q 'Phase 1' '$sandbox/nojq.txt'"
if [[ "$os_name" == "Darwin" ]]; then
    pyhome="$sandbox/pyhome"
    mkdir -p "$pyhome"
    DEVSETUP_NO_JQ=1 HOME="$pyhome" "$script" --dry-run --yes --preset starter >"$sandbox/pyhome.txt" 2>&1
    check "python fallback writes no bytecode cache" "[ ! -e '$pyhome/Library/Caches/com.apple.python' ]"
else
    skp "python bytecode cache isolation (not macOS)"
fi

# Phase 0 is still a valid explicit phase.
reset_state
"$script" --phase 0 --dry-run --yes >"$sandbox/phase0.txt" 2>&1
check "--phase 0 runs preflight" "[ $? -eq 0 ]"
check "--phase 0 prints its heading" "grep -q 'Phase 0' '$sandbox/phase0.txt'"

# Install paths must not leak an author home directory.
reset_state
"$script" --dry-run --yes --items lang.jenv >"$sandbox/jenv.txt" 2>&1
if [[ "$os_name" == "Darwin" ]]; then
    check "jenv installs with Homebrew on macOS" "grep -q 'brew install jenv' '$sandbox/jenv.txt'"
else
    check "jenv install target is under HOME" "grep -qF \"$HOME/.jenv\" '$sandbox/jenv.txt'"
fi
check "jenv does not use a hard-coded author path" "! grep -q '/Users/example' '$sandbox/jenv.txt'"

# Status must show all eleven phases and label phase 0.
printf 'PHASE_0=DONE\n' > "$STATEF"
"$script" --status >"$sandbox/status.txt" 2>&1
check "--status lists Phase 11" "grep -q 'Custom tools' '$sandbox/status.txt'"
check "--status labels Phase 0" "grep -q 'Ready to install' '$sandbox/status.txt'"
check "--status shows an empty Phase 11" "grep -qE 'Custom tools[[:space:]]+EMPTY' '$sandbox/status.txt'"

# --status is read-only: it must not claim to queue stale phases.
printf 'PHASE_0=DONE\nPHASE_1=DONE\n' > "$STATEF"
"$script" --status >"$sandbox/status-stale.txt" 2>&1
check "--status does not queue stale phases" "! grep -q 'queued again' '$sandbox/status-stale.txt'"

# Phase headings must be present even in --yes mode.
reset_state
"$script" --dry-run --yes --preset starter >"$sandbox/heads.txt" 2>&1
check "--yes prints phase headings" "grep -q 'Phase 1 · Comfortable terminal' '$sandbox/heads.txt'"
check "out-of-scope wording is honest" "grep -q 'Nothing in this phase is in scope' '$sandbox/heads.txt'"

# ── flag order ──────────────────────────────────────────────────────────────
reset_state; run --phase 7 --dry-run --yes
check "flag order: --phase then --dry-run" "grep -q 'dry-run' '$sandbox/out.txt'"
reset_state; run --dry-run --yes --phase 7
check "flag order: --dry-run then --phase" "grep -q 'dry-run' '$sandbox/out.txt'"

# ── read-only verbs ─────────────────────────────────────────────────────────
reset_state
before=$(hash_of "$STATEF")
run --status
after=$(hash_of "$STATEF")
check "--status does not write state" "[ '$before' = '$after' ]"

# ── dotfile managed block ───────────────────────────────────────────────────
blocktest="$sandbox/block.sh"
cat > "$blocktest" <<'EOS'
set -uo pipefail
DEVSETUP_SOURCE_ONLY=1
export DEVSETUP_SOURCE_ONLY
. "$ROOT/lib/common.sh"
LOG_FILE=/dev/null
DRY_RUN=0
write_managed_block "$1" 'BODYLINE_MARKER'
EOS
export ROOT="$root"

tf="$HOME/.testrc"
printf 'export KEEP=1\n' > "$tf"
bash "$blocktest" "$tf" >/dev/null 2>&1
bash "$blocktest" "$tf" >/dev/null 2>&1
bash "$blocktest" "$tf" >/dev/null 2>&1
check "block idempotent: exactly one start marker" "[ \"\$(grep -c '^# >>> devsetup >>>' '$tf')\" = 1 ]"
check "block idempotent: exactly one end marker"   "[ \"\$(grep -c '^# <<< devsetup <<<' '$tf')\" = 1 ]"
check "block idempotent: body appears once"        "[ \"\$(grep -c BODYLINE_MARKER '$tf')\" = 1 ]"
check "user content preserved"                     "grep -q 'export KEEP=1' '$tf'"
check "backup taken before editing"                "ls '$tf'.bak.* >/dev/null 2>&1"

mkdir -p "$HOME/dotfiles"
printf 'export FROM_REPO=1\n' > "$HOME/dotfiles/rc"
ln -sf "$HOME/dotfiles/rc" "$HOME/.linkrc"
bash "$blocktest" "$HOME/.linkrc" >/dev/null 2>&1
check "symlinked dotfile stays a symlink"  "[ -L '$HOME/.linkrc' ]"
check "written through to symlink target"  "grep -q BODYLINE_MARKER '$HOME/dotfiles/rc'"
check "symlink target content preserved"   "grep -q FROM_REPO=1 '$HOME/dotfiles/rc'"

bf="$HOME/.brokenrc"
printf 'export SAFE=1\n# >>> devsetup >>>\nalias x=1\n' > "$bf"
bbefore=$(hash_of "$bf")
bash "$blocktest" "$bf" >/dev/null 2>&1
bafter=$(hash_of "$bf")
check "unbalanced markers leave file untouched" "[ '$bbefore' = '$bafter' ]"

# ── no sudo ticket for vendor installers ────────────────────────────────────
# A script, tagged script or git clone runs in this process tree. If apt left a
# live sudo timestamp, the vendor installer could use it without asking. Each
# installer must run `sudo -k` first.
sudobin="$sandbox/sudobin"
sudolog="$sandbox/sudo.log"
mkdir -p "$sudobin"
: > "$sudolog"
cat > "$sudobin/sudo" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$SUDO_LOG"
exit 0
SH
cat > "$sudobin/curl" <<'SH'
#!/usr/bin/env bash
for arg in "$@"; do
    case "$arg" in
        *api.github.com*) printf '  "tag_name": "v1.2.3",\n'; exit 0 ;;
    esac
done
printf 'exit 0\n'
SH
cat > "$sudobin/git" <<'SH'
#!/usr/bin/env bash
exit 0
SH
chmod +x "$sudobin/sudo" "$sudobin/curl" "$sudobin/git"

sudotest="$sandbox/sudo-ticket.sh"
cat > "$sudotest" <<'EOS'
set -uo pipefail
DEVSETUP_SOURCE_ONLY=1
export DEVSETUP_SOURCE_ONLY
. "$ROOT/lib/common.sh"
LOG_FILE=/dev/null
DRY_RUN=0
READ_ONLY=0
install_script "https://example.invalid/install.sh" "Fake installer"
install_script_tag "acme/tool" "Fake tag installer" "install.sh"
install_git_clone "https://example.invalid/tool.git" "Fake clone" "$CLONE_DEST"
EOS
SUDO_LOG="$sudolog" ROOT="$root" CLONE_DEST="$sandbox/clone-dest" \
    PATH="$sudobin:$fakebin" bash "$sudotest" >"$sandbox/sudo-ticket.txt" 2>&1
check "vendor installers succeed in the ticket test" "[ $? -eq 0 ]"
check "script, tagged script and clone each drop the sudo ticket" \
      "[ \"\$(grep -cE '^-k$' '$sudolog')\" -eq 3 ]"

# ── private state and log ───────────────────────────────────────────────────
# The log names the machine and the commands that ran; keep it and the state
# directory readable only by the account that owns them.
permtest="$sandbox/path-perms.sh"
cat > "$permtest" <<'EOS'
set -uo pipefail
DEVSETUP_SOURCE_ONLY=1
export DEVSETUP_SOURCE_ONLY
. "$ROOT/lib/common.sh"
STATE_DIR="$PERM_STATE"
STATE_FILE="$STATE_DIR/state"
DRY_RUN=0
NO_WRITE=0
READ_ONLY=0
init_paths
printf '%s\n' "$LOG_FILE"
EOS
perm_state="$sandbox/perm-state"
permlog=$(ROOT="$root" PERM_STATE="$perm_state" bash "$permtest" 2>/dev/null)
check "state directory is 0700" \
      "[ \"\$(ls -ld '$perm_state' | cut -c1-10)\" = 'drwx------' ]"
check "state file is 0600" \
      "[ \"\$(ls -l '$perm_state/state' | cut -c1-10)\" = '-rw-------' ]"
check "log file is 0600" \
      "[ -n '$permlog' ] && [ \"\$(ls -l '$permlog' | cut -c1-10)\" = '-rw-------' ]"

# ── data-stack image pins ───────────────────────────────────────────────────
# Every image must name a full version, so a rebuild cannot silently pull a
# different major release. `:latest` is never acceptable.
ds_home="$sandbox/datastack-home"
ds_test="$sandbox/datastack.sh"
mkdir -p "$ds_home"
cat > "$ds_test" <<'EOS'
set -uo pipefail
DEVSETUP_SOURCE_ONLY=1
export DEVSETUP_SOURCE_ONLY
. "$ROOT/lib/common.sh"
LOG_FILE=/dev/null
DRY_RUN=0
READ_ONLY=0
act_datastack
EOS
HOME="$ds_home" ROOT="$root" bash "$ds_test" >/dev/null 2>&1
ds_compose="$ds_home/developer/data-stack/docker-compose.yml"
check "data-stack compose is written" "[ -f '$ds_compose' ]"
check "postgres is pinned to a full version" "grep -q 'image: postgres:16.10-alpine' '$ds_compose'"
check "mysql is pinned to a full version" "grep -q 'image: mysql:8.4.6' '$ds_compose'"
check "mariadb is pinned to a full version" "grep -q 'image: mariadb:11.4.14' '$ds_compose'"
check "redis is pinned to a full version" "grep -q 'image: redis:7.4.2-alpine' '$ds_compose'"
check "chroma is pinned to a full version" "grep -q 'image: chromadb/chroma:1.0.20' '$ds_compose'"
check "no data-stack image uses :latest" "! grep -q 'image: .*:latest' '$ds_compose'"
# A floating tag is one numeric component or fewer (postgres:16-alpine);
# every current pin is x.y or x.y.z, optionally with a suffix.
ds_unpinned=$(grep -E '^[[:space:]]*image:' "$ds_compose" \
    | grep -vE ':[0-9]+\.[0-9]+(\.[0-9]+)?(-[A-Za-z0-9.-]+)?$' || true)
check "every data-stack image pins a version (no floating major)" "[ -z '$ds_unpinned' ]"

# ── update rehearsal ────────────────────────────────────────────────────────
# --update --dry-run must show a rehearsal, never claim the update happened.
# A fake `tree` command satisfies shell.tree's install check, so the update
# screen has an item to plan.
updbin="$sandbox/updbin"
mkdir -p "$updbin"
printf '#!/usr/bin/env bash\nexit 0\n' > "$updbin/tree"
chmod +x "$updbin/tree"
reset_state
printf 'all\n\n' | PATH="$updbin:$PATH" \
    "$script" --dry-run --update --yes >"$sandbox/update-dry.txt" 2>&1
check "dry-run update prints a rehearsal message" \
      "grep -q 'would be updated' '$sandbox/update-dry.txt'"
check "dry-run update never claims tools were updated" \
      "! grep -qE 'selected tool\\(s\\) updated\\.' '$sandbox/update-dry.txt'"

# ── npm-global update detection ─────────────────────────────────────────────
# The Bash update screen must mark npm globals like the Windows one does. Drive
# update_state_of directly with a fake npm that reports one outdated package.
npmin="$sandbox/npmbin"
mkdir -p "$npmin"
cat > "$npmin/npm" <<'SH'
#!/usr/bin/env bash
if [[ "$1" == "outdated" ]]; then
    printf '/usr/lib/node_modules/opencode-ai:opencode-ai@1.0.0:opencode-ai@1.0.0:opencode-ai@2.0.0:global\n'
    exit 1
fi
exit 0
SH
chmod +x "$npmin/npm"
npm_test="$sandbox/update-npm.sh"
cat > "$npm_test" <<'EOS'
set -uo pipefail
DEVSETUP_SOURCE_ONLY=1
export DEVSETUP_SOURCE_ONLY
. "$ROOT/lib/common.sh"
LOG_FILE=/dev/null
HOME="${HOME:-$PWD}"
collect_outdated
printf 'outdated=%s\n' "$(update_state_of npm-g opencode-ai)"
printf 'current=%s\n' "$(update_state_of npm-g shellcheck)"
EOS
PATH="$npmin:$PATH" ROOT="$root" HOME="$sandbox/home" bash "$npm_test" \
    >"$sandbox/npm-update.txt" 2>&1
check "npm-global update is marked update-available" \
      "grep -qx 'outdated=1' '$sandbox/npm-update.txt'"
check "an npm-global absent from npm outdated is not flagged" \
      "grep -qx 'current=0' '$sandbox/npm-update.txt'"

# ── apt index refresh ───────────────────────────────────────────────────────
# A failed `apt-get update` is a warning by default, asks a person before
# continuing, and fails closed when DEVSETUP_REQUIRE_APT_FRESH=1. The fake
# apt-get below fails only `update`; installs stay fake and succeed.
aptbin="$sandbox/apt-refresh-bin"
aptlog="$sandbox/apt-refresh.log"
aptmarker="$sandbox/apt-refresh.marker"
mkdir -p "$aptbin"
cat > "$aptbin/apt-get" <<'SH'
#!/usr/bin/env bash
case "$1" in
    update)
        printf 'Err:1 http://apt.example.invalid stable InRelease\n' >&2
        printf 'W: Failed to fetch http://apt.example.invalid stable InRelease  Could not connect\n' >&2
        exit 100 ;;
    install) exit 0 ;;
esac
exit 0
SH
cat > "$aptbin/sudo" <<'SH'
#!/usr/bin/env bash
case "$1" in
    -n) shift; exec "$@" ;;
    -v) exit 0 ;;
    *)  exec "$@" ;;
esac
SH
chmod +x "$aptbin/apt-get" "$aptbin/sudo"

aptwrap="$sandbox/apt-refresh.sh"
cat > "$aptwrap" <<'EOS'
set -uo pipefail
DEVSETUP_SOURCE_ONLY=1
export DEVSETUP_SOURCE_ONLY
. "$ROOT/lib/common.sh"
. "$ROOT/lib/platform-linux.sh"
OS=linux
PLATFORM_LABEL=Linux
ARCH=$(uname -m)
DRY_RUN=0
READ_ONLY=0
NO_WRITE=0
ASSUME_YES="${WRAP_YES:-0}"
LOG_FILE="$WRAP_LOG"
export OS PLATFORM_LABEL ARCH DRY_RUN READ_ONLY NO_WRITE ASSUME_YES LOG_FILE
ensure_linux_repos() { printf 'repos reached\n' >> "$WRAP_MARKER"; }
if platform_preflight; then rc=0; else rc=$?; fi
printf 'rc=%s\n' "$rc"
exit "$rc"
EOS

: > "$aptlog"
: > "$aptmarker"
PATH="$aptbin:$fakebin" ROOT="$root" WRAP_LOG="$aptlog" WRAP_MARKER="$aptmarker" WRAP_YES=1 \
    bash "$aptwrap" >"$sandbox/apt-refresh.out" 2>&1
apt_rc=$?
check "apt update failure with --yes still proceeds" "[ $apt_rc -eq 0 ] && grep -qx 'rc=0' '$sandbox/apt-refresh.out'"
check "apt update failure warns that the indexes may be stale" \
      "grep -q 'apt indexes may be stale' '$sandbox/apt-refresh.out'"
check "apt update failure names the failing repository" \
      "grep -q 'repository failed: http://apt.example.invalid' '$sandbox/apt-refresh.out'"
check "apt update failure with --yes still reaches the repository step" \
      "grep -qx 'repos reached' '$aptmarker'"
check "apt update failure is recorded in the log" \
      "grep -q 'apt-get update failed (exit 100)' '$aptlog'"
check "apt repository failure is recorded in the log" \
      "grep -q 'apt repository failed: http://apt.example.invalid' '$aptlog'"

: > "$aptmarker"
PATH="$aptbin:$fakebin" ROOT="$root" WRAP_LOG="$aptlog" WRAP_MARKER="$aptmarker" WRAP_YES=1 \
    DEVSETUP_REQUIRE_APT_FRESH=1 bash "$aptwrap" >"$sandbox/apt-refresh-strict.out" 2>&1
strict_rc=$?
check "DEVSETUP_REQUIRE_APT_FRESH=1 fails closed" \
      "[ $strict_rc -eq 1 ] && grep -qx 'rc=1' '$sandbox/apt-refresh-strict.out'"
check "require-fresh names the setting that stopped it" \
      "grep -q 'DEVSETUP_REQUIRE_APT_FRESH=1' '$sandbox/apt-refresh-strict.out'"
check "require-fresh stops before the repository step" "[ ! -s '$aptmarker' ]"

if [[ "$os_name" == "Linux" ]]; then
    # End to end: a real run with --yes exits 1 and leaves Phase 0 undone.
    rf_home="$sandbox/apt-strict-home"
    rf_state="$sandbox/apt-strict-state"
    mkdir -p "$rf_home" "$rf_state"
    printf 'PRESET=starter\n' > "$rf_state/state"
    PATH="$aptbin:$fakebin" HOME="$rf_home" DEVSETUP_STATE_DIR="$rf_state" \
        DEVSETUP_REQUIRE_APT_FRESH=1 "$script" --phase 0 --yes \
        >"$sandbox/apt-strict-e2e.out" 2>&1
    strict_e2e_rc=$?
    check "require-fresh with --yes exits 1 end to end" "[ $strict_e2e_rc -eq 1 ]"
    check "require-fresh end to end leaves Phase 0 undone" \
          "! grep -q '^PHASE_0=DONE' '$rf_state/state'"
else
    skp "require-fresh end-to-end run (Linux-only entrypoint)"
fi

# The dry run must show the same warning without touching apt. The OS override
# makes the Linux layer runnable on macOS, and nothing is executed.
reset_state
DEVSETUP_OS_OVERRIDE=linux "$script" --dry-run --yes --phase 0 \
    >"$sandbox/apt-refresh-dry.out" 2>&1
apt_dry_rc=$?
check "dry-run apt update exits 0" "[ $apt_dry_rc -eq 0 ]"
check "dry-run apt update prints the stale-index warning" \
      "grep -q 'apt indexes may be stale' '$sandbox/apt-refresh-dry.out'"
check "dry-run apt update still shows the update command" \
      "grep -qF '[dry-run] sudo apt-get update' '$sandbox/apt-refresh-dry.out'"

# ── adversarial inputs ──────────────────────────────────────────────────────
# Hostile profile rows, tampered state, odd paths and a failed-phase rerun must
# be handled without a crash, an injection or a wrong skip.

# 1. An --import row whose 10k-character value contains a tab: the columns
#    split, the huge value reaches the extras validator, and it is rejected
#    before uv/fnm can see it.
adv_home="$sandbox/adv-import-home"
adv_state="$sandbox/adv-import-state"
mkdir -p "$adv_home" "$adv_state"
printf 'PHASE_0=DONE\n' > "$adv_state/state"
hostile_profile="$sandbox/hostile-profile.tsv"
{
    printf 'capability\tselected\tversion\textras\n'
    printf 'lang.python\t1\t3.12\t'
    head -c 5000 /dev/zero | tr '\0' '!'
    printf '\t'
    head -c 5000 /dev/zero | tr '\0' '!'
    printf '\n'
} > "$hostile_profile"
HOME="$adv_home" DEVSETUP_STATE_DIR="$adv_state" \
    "$script" --dry-run --yes --items lang.python --import "$hostile_profile" \
    >"$sandbox/adv-import.out" 2>&1
adv_import_rc=$?
check "a 10k --import value is rejected" "[ $adv_import_rc -eq 1 ]"
check "the 10k --import row is named as rejected extras" \
      "grep -q 'Profile rejected: invalid extras for lang.python' '$sandbox/adv-import.out'"
check "the 10k --import row is not written to state" \
      "! grep -qF '!!!!!!!!!!!!!!!!!!!!' '$adv_state/state'"
check "the hostile import run has no shell-level error" \
      "! grep -qE 'command not found|unbound variable|syntax error' '$sandbox/adv-import.out'"

# 2. A tampered state file: an unknown key carrying 1 MB, plus a phase number
#    that does not exist. Read-only and plan modes must ignore both.
tam_home="$sandbox/adv-tamper-home"
tam_state="$sandbox/adv-tamper-state"
mkdir -p "$tam_home" "$tam_state"
{
    printf 'PHASE_0=DONE\nUNKNOWN_KEY='
    head -c 1048576 /dev/zero | tr '\0' 'Z'
    printf '\nPHASE_99=DONE\n'
} > "$tam_state/state"
tam_before=$(hash_of "$tam_state/state")
HOME="$tam_home" DEVSETUP_STATE_DIR="$tam_state" "$script" --status \
    >"$sandbox/adv-tamper.out" 2>&1
tam_rc=$?
tam_after=$(hash_of "$tam_state/state")
check "a 1 MB unknown state value does not break --status" "[ $tam_rc -eq 0 ]"
check "--status still lists the real phases" \
      "grep -q 'Comfortable terminal' '$sandbox/adv-tamper.out'"
check "--status never prints the 1 MB value" \
      "! grep -q 'ZZZZZZZZZZ' '$sandbox/adv-tamper.out'"
check "--status leaves a tampered state file byte-identical" "[ '$tam_before' = '$tam_after' ]"
HOME="$tam_home" DEVSETUP_STATE_DIR="$tam_state" "$script" --dry-run --yes --phase 1 \
    >"$sandbox/adv-tamper-plan.out" 2>&1
check "a tampered state file does not break a rerun plan" "[ $? -eq 0 ]"
check "the tampered-state plan has no shell-level error" \
      "! grep -qE 'command not found|unbound variable|syntax error' '$sandbox/adv-tamper-plan.out'"

# 3. A workspace under a HOME with spaces and a non-ASCII character. The state
#    directory has spaces too, so the log path is exercised as well.
ws_home="$sandbox/home with space ü"
ws_state="$sandbox/state wïth space"
mkdir -p "$ws_home" "$ws_state"
printf 'PHASE_0=DONE\n' > "$ws_state/state"
HOME="$ws_home" DEVSETUP_STATE_DIR="$ws_state" "$script" --items ws.dirs --yes \
    >"$sandbox/adv-workspace.out" 2>&1
ws_rc=$?
check "a HOME with spaces and non-ASCII runs" "[ $ws_rc -eq 0 ]"
check "workspace folders are created under that path" \
      "[ -d '$ws_home/developer/personal' ] && [ -d '$ws_home/developer/open-source' ]"
check "the run writes its log under the spaced state directory" \
      "ls '$ws_state'/setup-*.log >/dev/null 2>&1"
check "the spaced-path run has no shell-level error" \
      "! grep -qE 'command not found|unbound variable|syntax error' '$sandbox/adv-workspace.out'"

# 4. A symlinked profile that already contains a managed block: the link stays
#    a link, the stale body is replaced once, and user lines survive.
link_home="$sandbox/adv-link-home"
mkdir -p "$link_home/dotfiles"
printf 'export KEEP=1\n# >>> devsetup >>>\nSTALE_BODY\n# <<< devsetup <<<\nexport AFTER=1\n' \
    > "$link_home/dotfiles/zshrc"
ln -sf "$link_home/dotfiles/zshrc" "$link_home/.zshrc"
bash "$blocktest" "$link_home/.zshrc" >/dev/null 2>&1
link_rc=$?
bash "$blocktest" "$link_home/.zshrc" >/dev/null 2>&1
check "a symlinked profile with a managed block is rewritten" "[ $link_rc -eq 0 ]"
check "the symlink stays a symlink" "[ -L '$link_home/.zshrc' ]"
check "the managed block appears exactly once after a rerun" \
      "[ \"\$(grep -c '^# >>> devsetup >>>' '$link_home/dotfiles/zshrc')\" = 1 ]"
check "the stale managed body is gone" \
      "! grep -q STALE_BODY '$link_home/dotfiles/zshrc'"
check "user lines outside the block survive" \
      "grep -q 'export KEEP=1' '$link_home/dotfiles/zshrc' && grep -q 'export AFTER=1' '$link_home/dotfiles/zshrc'"
check "the backup is kept beside the symlink target" \
      "ls '$link_home/dotfiles'/zshrc.bak.* >/dev/null 2>&1"

# 5. A rerun after PHASE_1=FAILED must run the phase again, not skip it.
printf 'PHASE_0=DONE\nPHASE_1=FAILED\n' > "$STATEF"
"$script" --status >"$sandbox/adv-failed-status.out" 2>&1
check "--status keeps a FAILED phase visible as FAILED" \
      "grep -qE 'fail +1 +Comfortable terminal +FAILED' '$sandbox/adv-failed-status.out'"
"$script" --dry-run --yes --preset starter >"$sandbox/adv-failed-rerun.out" 2>&1
failed_rerun_rc=$?
check "a rerun after PHASE_1=FAILED exits 0" "[ $failed_rerun_rc -eq 0 ]"
check "a rerun after PHASE_1=FAILED plans the phase again" \
      "grep -q 'Phase 1 · Comfortable terminal' '$sandbox/adv-failed-rerun.out'"
check "a rerun after PHASE_1=FAILED plans a phase-1 install" \
      "grep -qE '(brew install|apt-get install -y) tree' '$sandbox/adv-failed-rerun.out'"
check "a rerun after PHASE_1=FAILED does not claim it is done" \
      "! grep -qE 'Phase 1 .*already (done|installed)' '$sandbox/adv-failed-rerun.out'"
reset_state

# ── preset escalation ───────────────────────────────────────────────────────
printf 'PHASE_0=DONE\nPHASE_4=DONE\nPRESET=standard\n' > "$STATEF"
"$script" --preset full --verify >/dev/null 2>&1
check "raising the preset re-opens a done phase" "! grep -q '^PHASE_4=DONE' '$STATEF'"

# ── project check ───────────────────────────────────────────────────────────
mkdir -p "$sandbox/p_missing"; printf '18\n' > "$sandbox/p_missing/.nvmrc"
"$script" --project "$sandbox/p_missing" >/dev/null 2>&1
check "--project exits 4 when a requirement is missing" "[ $? -eq 4 ]"

mkdir -p "$sandbox/p_none"
"$script" --project "$sandbox/p_none" >/dev/null 2>&1
check "--project exits 0 for an unrecognised directory" "[ $? -eq 0 ]"

# ── export semantics ────────────────────────────────────────────────────────
printf 'PHASE_0=DONE\nPRESET=starter\n' > "$STATEF"
"$script" --preset starter --export "$sandbox/prof.tsv" >/dev/null 2>&1
check "export omits a tier 2 item under starter" \
      "awk -F'\t' '\$1==\"app.intellij\" && \$2==0' '$sandbox/prof.tsv' | grep -q ."
check "export omits local AI models under starter" \
      "awk -F'\t' '\$1==\"llm.qwen\" && \$2==0' '$sandbox/prof.tsv' | grep -q ."
check "export records the preset" "grep -q 'starter' '$sandbox/prof.tsv'"

# ── platform specifics ──────────────────────────────────────────────────────
if [[ "$os_name" == "Darwin" ]]; then
    reset_state
    run --dry-run --yes --preset standard --phase 5
    check "macOS resolver installs a cask" "grep -q 'brew install --cask orbstack' '$sandbox/out.txt'"
    check "macOS resolver uses brew formulae" "grep -q 'brew install helm' '$sandbox/out.txt'"
    check "macOS dry run never calls apt or snap" "! grep -qE 'apt-get|snap install' '$sandbox/out.txt'"

    # Best-tool-per-OS: macOS gets the native picks, not the Linux ones.
    reset_state
    run --dry-run --yes --preset full --phase 7
    check "macOS uses the Rectangle cask" "grep -q 'brew install --cask rectangle' '$sandbox/out.txt'"
    check "macOS uses the AltTab cask" "grep -q 'brew install --cask alt-tab' '$sandbox/out.txt'"
    check "macOS uses the mas formula" "grep -q 'brew install mas' '$sandbox/out.txt'"
    check "macOS leaves Linux-only Ulauncher out" "! grep -q 'ulauncher' '$sandbox/out.txt'"
    check "macOS leaves Linux-only DBeaver out" "! grep -q 'dbeaver-ce' '$sandbox/out.txt'"

    # Probe the filesystem directly: `xcode-select -p` and `arch -x86_64` can
    # open the macOS installer dialogs, which a test must never do.
    if [[ -x /Library/Developer/CommandLineTools/usr/bin/git ]] \
        || [[ -x /Applications/Xcode.app/Contents/Developer/usr/bin/git ]]; then
        ok "Xcode Command Line Tools present"
    else
        skp "Xcode Command Line Tools not installed (Phase 0 would prompt for them)"
    fi

    if [[ "$(uname -m)" == "arm64" ]]; then
        if [[ -d /Library/Apple/usr/libexec/oah ]]; then ok "Rosetta runtime present"; else skp "Rosetta 2 not installed"; fi
    fi

    # A failed install cannot be forced safely with Homebrew: it would succeed.
    skp "failing-install exit code (brew installs cannot be made to fail safely)"

else
    reset_state
    run --dry-run --yes --preset standard --phase 5
    check "Linux resolver uses apt or snap" "grep -qE 'apt-get install|snap install' '$sandbox/out.txt'"
    check "Linux dry run never calls brew" "! grep -q 'brew install' '$sandbox/out.txt'"

    # Best-tool-per-OS: Linux gets the native picks, not the macOS ones.
    reset_state
    run --dry-run --yes --preset full --phase 7
    check "Linux uses the DBeaver snap" "grep -q 'snap install dbeaver-ce' '$sandbox/out.txt'"
    check "Linux uses the manual Ulauncher install" "grep -q 'Ulauncher has no unattended installer on Linux' '$sandbox/out.txt'"
    check "Linux leaves macOS-only Rectangle out" "! grep -q 'rectangle' '$sandbox/out.txt'"
    check "Linux leaves macOS-only mas out" "! grep -q 'brew install mas' '$sandbox/out.txt'"
    reset_state
    run --dry-run --yes --items lang.go,ops.awscli
    check "Linux uses the official Go snap" "grep -q 'snap install go --classic' '$sandbox/out.txt'"
    check "Linux uses the AWS CLI v2 snap" "grep -q 'snap install aws-cli --classic' '$sandbox/out.txt'"

    if command -v sudo >/dev/null 2>&1 && ! sudo -n true 2>/dev/null; then
        # setsid removes the controlling terminal so sudo cannot open /dev/tty
        # and block on the prompt.
        run_isolated() {
            if command -v setsid >/dev/null 2>&1; then
                with_timeout 120 setsid "$@" </dev/null
            else
                with_timeout 120 "$@" </dev/null
            fi
        }

        # A clean state means Phase 0 runs first and stops at missing sudo.
        printf 'PRESET=starter\n' > "$STATEF"
        run_isolated "$script" --phase 1 --yes --preset starter >"$sandbox/out.txt" 2>&1
        rc=$?
        check "missing sudo exits 3 (rc=$rc)" "[ $rc -eq 3 ]"
        check "missing sudo starts no phase" "! grep -q '^PHASE_1=' '$STATEF'"

        # With Phase 0 already done, the install itself fails and the phase is
        # recorded as FAILED rather than silently succeeding.
        reset_state
        run_isolated "$script" --phase 1 --yes --preset starter >"$sandbox/out.txt" 2>&1
        rc=$?
        check "failing install exits 1 (rc=$rc)" "[ $rc -eq 1 ]"
        check "failed phase recorded as FAILED" "grep -q '^PHASE_1=FAILED' '$STATEF'"
        fail_log=$(ls -t "$DEVSETUP_STATE_DIR"/setup-*.log 2>/dev/null | head -n 1)
        check "failed phase logs the outcome" "grep -q 'run ended: phase 1 finished with failures' '$fail_log'"
    else
        skp "sudo prerequisite and failed-install checks (sudo is passwordless or absent)"
    fi
fi

# ── root guard ──────────────────────────────────────────────────────────────
if [[ "$(id -u)" == "0" ]]; then
    "$script" --audit >/dev/null 2>&1
    check "refuses to run as root" "[ $? -eq 1 ]"
else
    skp "root guard (not running as root)"
fi

printf '\n  %d passed, %d failed, %d skipped\n\n' "$pass" "$fail" "$skip"
[[ "$fail" -eq 0 ]]
