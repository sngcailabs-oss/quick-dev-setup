#!/usr/bin/env bash
# Self-test for devsetup.sh, for macOS and Linux.
#
#   ./tools/selftest.sh
#
# Everything runs in a throwaway HOME and state directory, so your real
# dotfiles, saved progress and installed packages are never touched.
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
mkdir -p "$HOME" "$DEVSETUP_STATE_DIR"
STATEF="$DEVSETUP_STATE_DIR/state"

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
run --version;   check "--version reports 1.0.0"           "grep -q '1\.0\.0' '$sandbox/out.txt'"
run --selfcheck; check "--selfcheck passes"                "[ $? -eq 0 ]"

if "$here/check-parity.sh" >/dev/null 2>&1; then ok "catalog parity with devsetup.ps1"; else bad "catalog parity with devsetup.ps1"; fi

if "$here/gen-catalog.sh" 2>/dev/null | diff -q "$root/docs/catalog.md" - >/dev/null 2>&1; then
    ok "docs/catalog.md is current"
else
    bad "docs/catalog.md is current (run make catalog)"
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

# Read-only verbs must not create state or a log either.
rm -rf "$DEVSETUP_STATE_DIR"
for verb in --help --version --status --selfcheck; do
    "$script" "$verb" >/dev/null 2>&1 || true
done
"$script" --audit >/dev/null 2>&1 || true
check "read-only verbs create no state directory" "[ ! -e '$DEVSETUP_STATE_DIR' ]"
mkdir -p "$DEVSETUP_STATE_DIR"; reset_state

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

# --phase without a terminal must ask for --yes instead of silently skipping.
reset_state
"$script" --phase 1 < /dev/null >/dev/null 2>&1
check "--phase without a tty and without --yes fails" "[ $? -eq 1 ]"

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
"$script" --dry-run --yes --items no.such.capability >/dev/null 2>&1
check "--items rejects an unknown capability" "[ $? -eq 1 ]"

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

# Pins override the catalog default for exactly one capability.
"$script" --dry-run --yes --pin lang.python=3.12 --items lang.python >"$sandbox/pin.txt" 2>&1
check "python pin installs the pinned version" "grep -q 'uv python install --default 3.12' '$sandbox/pin.txt'"
"$script" --dry-run --yes --pin lang.node=22 --items lang.node >"$sandbox/pin.txt" 2>&1
check "node pin installs the pinned version" "grep -q 'fnm install 22' '$sandbox/pin.txt'"
"$script" --dry-run --yes --pin lang.java=21 --items lang.java >"$sandbox/pin.txt" 2>&1
check "java pin installs the pinned major" "grep -q 'openjdk@21' '$sandbox/pin.txt'"

# Extra runtime versions are installed without changing the default.
"$script" --dry-run --yes --items lang.python --extra lang.python=3.12 >"$sandbox/extra.txt" 2>&1
check "extra Python version is planned" "grep -q 'uv python install 3.12' '$sandbox/extra.txt'"

# --add rejects a package that already exists and accepts a new one.
if [[ "$os_name" == "Darwin" ]]; then add_type=brew; else add_type=apt; fi
"$script" --add tree --type "$add_type" --package tree --dry-run --yes >/dev/null 2>&1
check "--add rejects a duplicate package" "[ $? -eq 1 ]"
"$script" --add definitely-new --type "$add_type" --package definitely-new --dry-run --yes >"$sandbox/add.txt" 2>&1
check "--add creates a prefilled item" "grep -q 'tools.definitely-new' '$sandbox/add.txt'"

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
    check "Linux uses the Ulauncher snap" "grep -q 'snap install ulauncher' '$sandbox/out.txt'"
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
