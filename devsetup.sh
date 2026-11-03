#!/usr/bin/env bash
# devsetup.sh — compatibility dispatcher.
#
# The implementation was split so the shared engine stays identical on every
# platform while the OS-specific code lives on its own:
#
#   lib/common.sh          catalog, phases, UI, state, settings
#   lib/platform-macos.sh  CLT, Rosetta, Homebrew, keg-only tools
#   lib/platform-linux.sh  apt, snap, repositories, sudo
#   devsetup-macos.sh      macOS entrypoint
#   devsetup-linux.sh      Linux/WSL entrypoint
#
# `devsetup.sh` keeps working so existing commands and docs do not break.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)

target=""
if [[ -n "${DEVSETUP_OS_OVERRIDE:-}" ]]; then
    case "$DEVSETUP_OS_OVERRIDE" in
        macos) target="devsetup-macos.sh" ;;
        linux|wsl) target="devsetup-linux.sh" ;;
        *)
            printf '!   ignoring DEVSETUP_OS_OVERRIDE=%s\n' "$DEVSETUP_OS_OVERRIDE" >&2
            ;;
    esac
fi

if [[ -z "$target" ]]; then
    case "$(uname -s)" in
        Darwin) target="devsetup-macos.sh" ;;
        Linux)  target="devsetup-linux.sh" ;;
        *)
            printf 'X   Unsupported operating system: %s\n' "$(uname -s)" >&2
            printf '    Use devsetup.ps1 on Windows.\n' >&2
            exit 1
            ;;
    esac
fi

# Keep the name the user typed, so help and errors say "devsetup" when the
# dispatcher was used and "devsetup-macos" when the entrypoint was used.
DEVSETUP_PROG="${0##*/}"
DEVSETUP_PROG="${DEVSETUP_PROG%.sh}"
export DEVSETUP_PROG

exec "$here/$target" "$@"
