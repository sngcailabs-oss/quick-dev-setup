#!/usr/bin/env bash
# quick-dev-setup.sh — public entrypoint.
#
# Delegates to devsetup.sh, the compatibility dispatcher, which picks the
# macOS or Linux/WSL implementation. The `devsetup` command, the DEVSETUP_*
# environment and state names and the existing entrypoints are unchanged:
#
#   ./quick-dev-setup.sh    public entrypoint (this file)
#   ./devsetup.sh           compatibility dispatcher
#   ./devsetup-macos.sh     macOS entrypoint
#   ./devsetup-linux.sh     Linux/WSL entrypoint
#   .\devsetup.ps1          Windows
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)

exec "$here/devsetup.sh" "$@"
