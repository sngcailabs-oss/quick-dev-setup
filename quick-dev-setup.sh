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
