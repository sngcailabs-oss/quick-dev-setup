#!/usr/bin/env bash
# devsetup-linux.sh — Linux and WSL entrypoint.
#
# The shared engine (catalog, phases, UI, state) lives in lib/common.sh.
# Everything that is Linux-only lives in lib/platform-linux.sh.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)

# Load the shared engine without letting it run main() yet.
DEVSETUP_SOURCE_ONLY=1
export DEVSETUP_SOURCE_ONLY
# shellcheck source=lib/common.sh
source "$here/lib/common.sh"
# shellcheck source=lib/platform-linux.sh
source "$here/lib/platform-linux.sh"

PROG="${DEVSETUP_PROG:-${0##*/}}"
PROG="${PROG%.sh}"

main "$@"
