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

# Validate catalog.json. Both scripts read the same file, so the old
# bash-vs-PowerShell key comparison is now a schema check.
#
#   ./tools/check-parity.sh              # validate the repository catalog
#   ./tools/check-parity.sh FILE.json    # validate a fixture (tools/test-catalog-schema.sh)
#
# Besides structure, the validator enforces the installer allow-list, per-type
# required fields, the check grammar and placeholder rules. A missing `why` on
# an `na` install entry is a warning on stderr, not a failure, so the launch
# catalog stays valid while the reason is supplied.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
catalog="${1:-$here/../catalog.json}"

exec python3 -B - "$catalog" <<'PY'
import json
import re
import sys

path = sys.argv[1]
try:
    data = json.load(open(path, encoding='utf-8'))
except Exception as exc:
    print(f'{path} is not valid JSON: {exc}', file=sys.stderr)
    sys.exit(1)

problems = []
warnings = []


def bad(message):
    problems.append(message)


def warn(message):
    warnings.append(message)


# The 19 installer types in catalog.json on 2026-11-29. Adding one is a schema
# change: update this set, the dispatch in lib/common.sh and devsetup.ps1, and
# the docs/catalog.md legend together.
ALLOWED_TYPES = {
    'action', 'apt', 'brew', 'brew-tap', 'builtin', 'cask', 'chrome',
    'fnm-node', 'git-clone', 'manual', 'na', 'npm-g', 'ollama-model',
    'script', 'script-tag', 'snap', 'uv-py', 'uv-tool', 'winget',
}

# Item level fields the readers understand. `why` is the new optional reason
# for an `na` install entry; `exception` is the documented marker for a script
# that genuinely cannot be pinned.
ITEM_FIELDS = {
    'capability', 'name', 'description', 'size_mb', 'tier', 'check',
    'check_windows', 'install', 'version', 'multiple_versions',
    'post_install', 'why',
}
INSTALL_FIELDS = {'type', 'package', 'extra', 'extras', 'exception', 'why'}

# Check grammar, as implemented by check_item() in lib/common.sh and
# Test-Check in devsetup.ps1. `pkg:` takes an empty argument because the
# package is carried by install.package; `any:` is Windows-only and nests
# leaf checks.
CHECK_KINDS = {'cmd', 'pkg', 'app', 'file', 'marker', 'node', 'py', 'model',
               'gitcfg', 'java'}
WINDOWS_CHECK_KINDS = CHECK_KINDS - {'pkg'}

# Action ids accepted by install_action() and Invoke-Action.
ACTION_PACKAGES = {
    'git.identity', 'git.sshkey', 'ws.dirs', 'ws.datastack',
    'ws.shellprofile', 'ws.brewfile', 'fin.mkcertca', 'fin.defaults',
    'fin.cleanup', 'fin.doctor',
}

OWNER_REPO_RE = re.compile(r'^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$')
TAG_RE = re.compile(r'(?<![0-9A-Za-z_.])(?:v[0-9]+(?:\.[0-9]+)*|[0-9]+(?:\.[0-9]+)+)(?![0-9A-Za-z_.])')
COMMIT_RE = re.compile(r'(?<![0-9A-Fa-f])[0-9A-Fa-f]{7,40}(?![0-9A-Fa-f])')
PACKAGE_RE = {
    'builtin': re.compile(r'^[A-Za-z0-9][A-Za-z0-9._-]*$'),
    'fnm-node': re.compile(r'^(lts|latest|v?[0-9]+(?:\.[0-9]+)*)$'),
    'npm-g': re.compile(r'^(?:@[A-Za-z0-9][A-Za-z0-9._-]*/)?[A-Za-z0-9][A-Za-z0-9._-]*$'),
    'ollama-model': re.compile(r'^[A-Za-z0-9][A-Za-z0-9._-]*(?::[A-Za-z0-9][A-Za-z0-9._-]*)?$'),
    'uv-py': re.compile(r'^(latest|stable|[0-9]+(?:\.[0-9]+)*)$'),
    'uv-tool': re.compile(r'^[A-Za-z0-9][A-Za-z0-9._-]*$'),
}


def check_problem(spec, where, allowed, allow_na=False, allow_any=False):
    """Return a problem string, or None when the check expression is valid."""
    if not isinstance(spec, str) or not spec.strip():
        return f'{where} must be a non-empty string'
    if spec == 'never':
        return None
    if spec == 'na':
        if allow_na:
            return None
        return f'{where} "na" is only valid in check_windows'
    if spec.startswith('any:'):
        if not allow_any:
            return f'{where} "any:" is only valid in check_windows'
        for part in spec[4:].split('|'):
            sub = part.strip()
            if not sub:
                return f'{where} "any:" has an empty alternative'
            problem = check_problem(sub, where, allowed)
            if problem:
                return f'{problem} (inside any:)'
        return None
    if ':' not in spec:
        return f'{where} "{spec}" must be "kind:value", "never" or "na"'
    kind, arg = spec.split(':', 1)
    if kind not in allowed:
        return f'{where} unknown check kind "{kind}" (allowed: {", ".join(sorted(allowed))})'
    if arg != arg.strip():
        return f'{where} check value has leading or trailing spaces'
    if kind != 'pkg' and not arg:
        return f'{where} check kind "{kind}" needs a value'
    return None


def version_resolvable(item):
    version = item.get('version')
    if not isinstance(version, dict):
        return False
    return any(isinstance(version.get(key), str) and version[key].strip()
               for key in ('stable', 'lts', 'latest', 'default'))


def placeholder_problem(item, cap, where, value):
    if not isinstance(value, str):
        return
    if 'OWNER' in value or '{owner}' in value.lower():
        bad(f'{cap}: {where} contains an unresolved OWNER placeholder')
    if '{version}' in value and not version_resolvable(item):
        bad(f'{cap}: {where} uses {{version}} but the item has no resolvable version object')


def validate_install(item, cap, os_name, entry):
    where = f'install.{os_name}'
    if not isinstance(entry, dict):
        bad(f'{cap}: {where} must be an object')
        return
    unknown = sorted(set(entry) - INSTALL_FIELDS)
    if unknown:
        bad(f'{cap}: {where} has unknown fields: {", ".join(unknown)}')
    kind = entry.get('type')
    if not isinstance(kind, str) or not kind:
        bad(f'{cap}: {where}.type is required')
        return
    if 'extras' in entry:
        extras = entry['extras']
        if not isinstance(extras, list) or not all(isinstance(x, str) and x for x in extras):
            bad(f'{cap}: {where}.extras must be an array of strings')
    if kind not in ALLOWED_TYPES:
        bad(f'{cap}: {where}.type "{kind}" is not in the installer allow-list')
        return

    if kind == 'na':
        for key in ('package', 'extra'):
            if entry.get(key) not in (None, ''):
                bad(f'{cap}: {where} is na but carries a {key}')
        reason = entry.get('why') or item.get('why')
        if not (isinstance(reason, str) and reason.strip()):
            warn(f'{cap}: {where} is na without a why reason')
        return

    pkg = entry.get('package')
    if not isinstance(pkg, str) or not pkg.strip():
        bad(f'{cap}: {where}.package is required')
        return
    if kind != 'manual' and re.search(r'\s', pkg):
        bad(f'{cap}: {where}.package must not contain whitespace')
    extra = entry.get('extra')
    if extra is not None and (not isinstance(extra, str) or not extra.strip()):
        bad(f'{cap}: {where}.extra must be a non-empty string when present')

    placeholder_problem(item, cap, f'{where}.package', pkg)
    if isinstance(extra, str):
        placeholder_problem(item, cap, f'{where}.extra', extra)

    pattern = PACKAGE_RE.get(kind)
    if pattern and not pattern.match(pkg):
        bad(f'{cap}: {where}.package "{pkg}" does not match the {kind} target grammar')

    if kind == 'script':
        if not pkg.startswith('https://'):
            bad(f'{cap}: {where}.package must be an https URL')
        pinned = bool(TAG_RE.search(pkg)
                      or COMMIT_RE.search(pkg)
                      or (isinstance(extra, str) and (TAG_RE.search(extra) or COMMIT_RE.search(extra))))
        exception = entry.get('exception')
        if not pinned and not (isinstance(exception, str) and exception.strip()):
            bad(f'{cap}: {where} script has no pin (tag or commit) and no exception marker')
    elif kind == 'script-tag':
        if not OWNER_REPO_RE.match(pkg):
            bad(f'{cap}: {where}.package must be "owner/repo"')
        if not isinstance(extra, str) or not extra.strip():
            bad(f'{cap}: {where}.extra must name the script path')
        elif extra.startswith(('http://', 'https://')):
            bad(f'{cap}: {where}.extra must be a repo path, not a URL')
    elif kind == 'git-clone':
        if not pkg.startswith('https://'):
            bad(f'{cap}: {where}.package must be an https URL')
        if '#' not in pkg or not pkg.split('#', 1)[1].strip():
            bad(f'{cap}: {where}.package must end in #ref (tag or commit)')
        if not isinstance(extra, str) or not extra.strip():
            bad(f'{cap}: {where}.extra must name the clone destination')
    elif kind == 'manual':
        if len(pkg.strip()) < 10:
            bad(f'{cap}: {where}.package must be a non-empty instruction')
    elif kind == 'action':
        if pkg not in ACTION_PACKAGES:
            bad(f'{cap}: {where}.package "{pkg}" is not a known action')
    elif kind == 'chrome':
        if not pkg.startswith('https://') or not pkg.lower().endswith('.deb'):
            bad(f'{cap}: {where}.package must be an https .deb URL')
    elif kind == 'brew-tap':
        if not OWNER_REPO_RE.match(pkg):
            bad(f'{cap}: {where}.package must be "owner/repo"')
        if not isinstance(extra, str) or not extra.strip():
            bad(f'{cap}: {where}.extra must name the formula')
    elif kind in ('apt', 'snap', 'brew', 'cask', 'winget'):
        if pkg.startswith('-'):
            bad(f'{cap}: {where}.package must not start with "-"')


if data.get('version') != 1:
    bad('version must be 1')
phases = data.get('phases')
if not isinstance(phases, list) or not phases:
    bad('phases must be a non-empty array')
    phases = []

seen = set()
items = []
for phase in phases:
    pid = phase.get('id')
    if not isinstance(pid, int):
        bad('phase id must be a number')
    for key in ('title', 'outcome'):
        if not isinstance(phase.get(key), str) or not phase[key]:
            bad(f'phase {pid}: {key} is required')
    for item in phase.get('items', []):
        items.append(item)
        cap = item.get('capability')
        if not isinstance(cap, str) or not cap:
            bad(f'phase {pid}: item without capability')
            continue
        if cap in seen:
            bad(f'duplicate capability: {cap}')
        seen.add(cap)

        unknown = sorted(set(item) - ITEM_FIELDS)
        if unknown:
            bad(f'{cap}: unknown item fields: {", ".join(unknown)}')
        if 'why' in item and (not isinstance(item['why'], str) or not item['why'].strip()):
            bad(f'{cap}: why must be a non-empty string when present')
        if 'post_install' in item and (not isinstance(item['post_install'], str) or not item['post_install']):
            bad(f'{cap}: post_install must be a non-empty string')

        for key in ('name', 'description', 'check'):
            if not isinstance(item.get(key), str) or not item[key]:
                bad(f'{cap}: {key} is required')
        if not isinstance(item.get('size_mb'), int) or item['size_mb'] < 0:
            bad(f'{cap}: size_mb must be a non-negative number')
        if str(item.get('tier')) not in ('req', '1', '2', '3', '4'):
            bad(f'{cap}: tier must be req or 1-4')

        problem = check_problem(item.get('check'), f'{cap}: check', CHECK_KINDS)
        if problem:
            bad(problem)
        placeholder_problem(item, cap, 'check', item.get('check'))
        if 'check_windows' in item:
            win_check = item['check_windows']
            problem = check_problem(win_check, f'{cap}: check_windows',
                                    WINDOWS_CHECK_KINDS, allow_na=True, allow_any=True)
            if problem:
                bad(problem)
            placeholder_problem(item, cap, 'check_windows', win_check)

        install = item.get('install')
        if not isinstance(install, dict):
            bad(f'{cap}: install is required')
            continue
        for os_name in ('macos', 'linux', 'windows'):
            entry = install.get(os_name)
            if not isinstance(entry, dict) or not isinstance(entry.get('type'), str):
                bad(f'{cap}: install.{os_name}.type is required')
            else:
                validate_install(item, cap, os_name, entry)
        if 'multiple_versions' in item and not isinstance(item['multiple_versions'], bool):
            bad(f'{cap}: multiple_versions must be true or false')
        version = item.get('version')
        if version is not None:
            if not isinstance(version, dict):
                bad(f'{cap}: version must be an object')
            else:
                if not isinstance(version.get('source'), str) or not version['source']:
                    bad(f'{cap}: version.source is required')
                if not isinstance(version.get('latest'), str) or not version['latest']:
                    bad(f'{cap}: version.latest is required')
                if not isinstance(version.get('pin'), bool):
                    bad(f'{cap}: version.pin must be true or false')

for cap in ('lang.python', 'lang.node', 'lang.java'):
    if cap not in seen:
        bad(f'missing versioned capability: {cap}')

for warning in warnings:
    print(f'warning: {warning}', file=sys.stderr)

if problems:
    print('catalog problems:')
    for problem in problems:
        print(f'  - {problem}')
    sys.exit(1)

print(f'catalog ok: {len(items)} capabilities across {len(phases)} phases')
PY
