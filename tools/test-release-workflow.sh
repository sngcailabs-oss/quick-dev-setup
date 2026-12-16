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

# Static checks for the release authorization gates in release.yml.
#
# The release workflow is the last line of defence between a tag and a public
# GitHub release, so its gates are asserted here as text: this test needs no
# network, no git history and no GitHub token. It fails when a gate is removed
# or weakened, including an unconditional success path in the signature step.
#
# Usage: tools/test-release-workflow.sh [path-to-release.yml]
# Exit:  0 all gates present, 1 otherwise.

set -u

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
workflow="${1:-${RELEASE_WORKFLOW:-$repo_root/.github/workflows/release.yml}}"

checks=0
fails=0

pass() {
  checks=$((checks + 1))
  printf 'ok   %s\n' "$1"
}

fail() {
  checks=$((checks + 1))
  fails=$((fails + 1))
  printf 'FAIL %s\n' "$1"
}

if [ ! -f "$workflow" ]; then
  printf 'FAIL release workflow not found: %s\n' "$workflow"
  exit 1
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
shell="$tmp/shell.sh"

# Extract the body of every `run: |` block. Only shell that actually executes
# is checked, so a comment or a name that mentions a gate does not count.
awk '
  function indent(s,   n) { n = match(s, /[^ ]/); return n ? n - 1 : length(s) }
  /^[[:space:]]*run:[[:space:]]*\|[[:space:]]*$/ {
    base = indent($0)
    inblock = 1
    next
  }
  inblock {
    if ($0 ~ /^[[:space:]]*$/) { print ""; next }
    if (indent($0) <= base) { inblock = 0; next }
    print
  }
' "$workflow" > "$shell"

if [ ! -s "$shell" ]; then
  printf 'FAIL no shell blocks found in %s\n' "$workflow"
  exit 1
fi

contains() { # description, literal, file
  if grep -qF -- "$2" "$3"; then
    pass "$1"
  else
    fail "$1 (missing: $2)"
  fi
}

matches() { # description, extended regex, file
  if grep -qE -- "$2" "$3"; then
    pass "$1"
  else
    fail "$1 (no match: $2)"
  fi
}

# --- (a) the tag exists and resolves to a commit ---------------------------
contains "tag gate: resolves the tag with rev-parse --verify" \
  'rev-parse --verify' "$shell"
contains "tag gate: peels annotated tags to their commit" \
  '^{commit}' "$shell"
matches "tag gate: a missing tag is rejected" \
  '^[[:space:]]*exit 1[[:space:]]*$' "$shell"
contains "tag gate: dispatch input is the first tag source" \
  'INPUT_TAG:-' "$shell"

# --- (b) the tag commit is an ancestor of main -----------------------------
contains "ancestry gate: fetches tags and main with --force" \
  'git fetch --tags --force origin main' "$shell"
contains "ancestry gate: uses merge-base --is-ancestor" \
  'git merge-base --is-ancestor' "$shell"
contains "ancestry gate: compares against origin/main" \
  'origin/main' "$shell"
contains "ancestry gate: history is not shallow" \
  'fetch-depth: 0' "$workflow"

# --- (c) strict SemVer vMAJOR.MINOR.PATCH ---------------------------------
contains "semver gate: strict vX.Y.Z POSIX regex" \
  '^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$' "$shell"
contains "semver gate: regex is applied with =~" \
  '=~' "$shell"

# --- (d) a successful CI run for the exact tag commit ----------------------
contains "ci gate: looks up ci.yml runs for the exact commit" \
  'gh run list --commit "$SHA" --workflow ci.yml --json conclusion,headSha' "$shell"
contains "ci gate: filters on headSha" \
  'headSha == $sha' "$shell"
contains "ci gate: requires a successful conclusion" \
  'conclusion == "success"' "$shell"

# --- (e) signed tag, bypassable only by an explicit repository variable ----
contains "signature gate: verifies the tag" \
  'git verify-tag "$TAG"' "$shell"
contains "signature gate: bypass reads vars.RELEASE_ALLOW_UNSIGNED_TAG" \
  'vars.RELEASE_ALLOW_UNSIGNED_TAG' "$workflow"
contains "signature gate: bypass value is compared" \
  'ALLOW_UNSIGNED' "$shell"
contains "signature gate: bypass requires the literal value true" \
  '= "true"' "$shell"
contains "signature gate: bypass emits a loud warning" \
  '::warning::tag $TAG is unsigned and RELEASE_ALLOW_UNSIGNED_TAG=true' "$shell"

# The signature step is inspected on its own: a stray `exit 1` elsewhere must
# not satisfy the check, and no unconditional success path may exist in it.
sigstep="$tmp/signed-step.yml"
awk '
  /^      - name:/ {
    if (emit) exit
    if (tolower($0) ~ /signed tag/) { emit = 1; print; next }
  }
  emit { print }
' "$workflow" > "$sigstep"

if [ -s "$sigstep" ]; then
  pass "signature step: found"
  contains "signature step: verifies the tag" 'git verify-tag' "$sigstep"
  matches "signature step: failure exits non-zero" \
    '^[[:space:]]*exit 1[[:space:]]*$' "$sigstep"
  contains "signature step: bypass warns loudly" \
    '::warning::tag $TAG is unsigned and RELEASE_ALLOW_UNSIGNED_TAG=true' "$sigstep"
  contains "signature step: ssh allowed signers come from a repository variable" \
    'ALLOWED_SIGNERS' "$sigstep"
  contains "signature step: ssh verification is configured" \
    'gpg.ssh.allowedSignersFile' "$sigstep"
  contains "signature step: ssh key format is selected" \
    'gpg.format ssh' "$sigstep"
  if grep -qE '^[[:space:]]*exit 0[[:space:]]*$' "$sigstep"; then
    fail "signature step: has an unconditional exit 0 path"
  else
    pass "signature step: no unconditional exit 0 path"
  fi
else
  fail "signature step: found (no step named like 'signed tag')"
fi

# --- token permissions ----------------------------------------------------
top_perms="$tmp/top-permissions.txt"
awk '
  /^permissions:/ { found = 1; print; next }
  found && /^[^ ]/ { exit }
  found { print }
' "$workflow" > "$top_perms"

if grep -qF 'contents: read' "$top_perms" && ! grep -qF 'write' "$top_perms"; then
  pass "permissions: workflow level is contents: read only"
else
  fail "permissions: workflow level must be contents: read with no write scope"
fi

job_perms="$tmp/job-permissions.txt"
awk '
  /^    permissions:/ { found = 1; print; next }
  found && /^    [^ ]/ { exit }
  found { print }
' "$workflow" > "$job_perms"

for scope in 'contents: write' 'id-token: write' 'attestations: write'; do
  contains "permissions: publish job has $scope" "$scope" "$job_perms"
done

unexpected="$(grep -E '^[[:space:]]+[a-z-]+: write' "$job_perms" \
  | grep -vE '(contents|id-token|attestations): write' || true)"
if [ -z "$unexpected" ]; then
  pass "permissions: publish job has no unexpected write scope"
else
  fail "permissions: publish job has an unexpected write scope: $unexpected"
fi

printf '\n%d checks, %d failed\n' "$checks" "$fails"
if [ "$fails" -ne 0 ]; then
  printf 'release workflow gates: FAILED\n'
  exit 1
fi
printf 'release workflow gates: ok\n'
