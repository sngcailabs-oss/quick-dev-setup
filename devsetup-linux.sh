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
