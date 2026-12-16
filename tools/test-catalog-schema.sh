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

# Fixture tests for the strict catalog schema in tools/check-parity.sh.
#
# Each case writes a throwaway catalog.json in a temp directory, runs the
# validator against it and asserts the outcome:
#
#   ok    exit 0 and no warning on stderr
#   warn  exit 0 and a warning on stderr  (a missing `why` is not fatal)
#   fail  non-zero exit
#
#   ./tools/test-catalog-schema.sh
#
# Bash 3.2 compatible: no associative arrays, no mapfile.
set -u

here=$(cd "$(dirname "$0")" && pwd)
validator="$here/check-parity.sh"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/catalog-schema.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT HUP INT TERM

python3 -B - "$tmp" <<'PY'
import json
import os
import sys

out = sys.argv[1]


def install(macos=None, linux=None, windows=None):
    def entry(kind, package):
        value = {'type': kind}
        if package is not None:
            value['package'] = package
        return value

    return {
        'macos': macos or entry('brew', 'fixture'),
        'linux': linux or entry('apt', 'fixture'),
        'windows': windows or entry('winget', 'Fixture.Tool'),
    }


def item(cap, check='cmd:tool', installs=None, **extra):
    value = {
        'capability': cap,
        'name': cap,
        'size_mb': 1,
        'description': 'schema fixture',
        'tier': '1',
        'check': check,
        'install': installs or install(),
    }
    value.update(extra)
    return value


def base():
    return {
        'version': 1,
        'phases': [{
            'id': 1,
            'title': 'fixtures',
            'outcome': 'validator cases',
            'items': [
                item('lang.python', 'cmd:python3'),
                item('lang.node', 'cmd:node'),
                item('lang.java', 'cmd:java'),
            ],
        }],
    }


def add(catalog, entry):
    catalog['phases'][0]['items'].append(entry)


def write(name, mutate):
    catalog = base()
    mutate(catalog)
    with open(os.path.join(out, name + '.json'), 'w', encoding='utf-8') as handle:
        json.dump(catalog, handle, indent=2)
        handle.write('\n')


def na_item(why=None):
    macos = {'type': 'na'}
    if why is not None:
        macos['why'] = why
    return item('fixture.na', installs=install(
        macos=macos,
        linux={'type': 'apt', 'package': 'fixture'},
        windows={'type': 'winget', 'package': 'Fixture.Tool'},
    ))


write('valid', lambda catalog: None)

write('na-with-why', lambda catalog: add(catalog, na_item('no macOS build upstream')))

write('unknown-type', lambda catalog: add(catalog, item(
    'fixture.type',
    installs=install(macos={'type': 'exe', 'package': 'tool'}),
)))

write('apt-missing-package', lambda catalog: add(catalog, item(
    'fixture.apt',
    installs=install(linux={'type': 'apt'}),
)))

write('script-unpinned', lambda catalog: add(catalog, item(
    'fixture.script',
    installs=install(linux={'type': 'script', 'package': 'https://example.com/install.sh'}),
)))

write('version-placeholder', lambda catalog: add(catalog, item(
    'fixture.version',
    installs=install(linux={'type': 'apt', 'package': 'tool-{version}'}),
)))

write('owner-placeholder', lambda catalog: add(catalog, item(
    'fixture.owner',
    installs=install(linux={
        'type': 'git-clone',
        'package': 'https://github.com/OWNER/tool.git#v1.0.0',
        'extra': '~/tool',
    }),
)))

write('bad-check-grammar', lambda catalog: add(catalog, item('fixture.check', 'exec:tool')))

write('unknown-item-field', lambda catalog: add(catalog, item('fixture.field', colour='red')))

write('git-clone-no-ref', lambda catalog: add(catalog, item(
    'fixture.clone',
    installs=install(linux={
        'type': 'git-clone',
        'package': 'https://github.com/x/y.git',
        'extra': '~/y',
    }),
)))

write('manual-not-an-instruction', lambda catalog: add(catalog, item(
    'fixture.manual',
    installs=install(windows={'type': 'manual', 'package': 'TODO'}),
)))

write('action-unknown', lambda catalog: add(catalog, item(
    'fixture.action',
    installs=install(macos={'type': 'action', 'package': 'not.an.action'}),
)))

write('script-exception', lambda catalog: add(catalog, item(
    'fixture.exception',
    installs=install(linux={
        'type': 'script',
        'package': 'https://example.com/install.sh',
        'exception': 'vendor publishes no tagged releases',
    }),
)))

write('any-check-windows', lambda catalog: add(catalog, item(
    'fixture.any',
    check_windows='any:cmd:tool|app:C:\\Tools\\tool.exe',
)))

write('na-no-why', lambda catalog: add(catalog, na_item()))
PY

pass=0
failed=0

report() {
    printf '  %-4s %s\n' "$1" "$2"
}

run_case() {
    name=$1
    want=$2
    pattern=${3:-}
    file="$tmp/$name.json"
    out="$tmp/$name.out"
    err="$tmp/$name.err"
    "$validator" "$file" >"$out" 2>"$err"
    status=$?
    warned=0
    reason=0
    if grep -q 'warning:' "$err" 2>/dev/null; then
        warned=1
    fi
    if [ -z "$pattern" ] || grep -q -- "$pattern" "$out" "$err" 2>/dev/null; then
        reason=1
    fi

    case "$want" in
        ok)
            if [ "$status" -eq 0 ] && [ "$warned" -eq 0 ]; then
                report PASS "$name (exit 0, no warning)"
                pass=$((pass + 1))
            else
                report FAIL "$name (wanted exit 0 without warning, got exit $status, warned=$warned)"
                sed 's/^/       /' "$err"
                sed 's/^/       /' "$out"
                failed=$((failed + 1))
            fi
            ;;
        warn)
            if [ "$status" -eq 0 ] && [ "$warned" -eq 1 ] && [ "$reason" -eq 1 ]; then
                report PASS "$name (exit 0 with warning)"
                pass=$((pass + 1))
            else
                report FAIL "$name (wanted exit 0 with warning, got exit $status, warned=$warned, reason=$reason)"
                sed 's/^/       /' "$err"
                failed=$((failed + 1))
            fi
            ;;
        fail)
            if [ "$status" -ne 0 ] && [ "$reason" -eq 1 ]; then
                report PASS "$name (exit $status)"
                pass=$((pass + 1))
            else
                report FAIL "$name (wanted non-zero exit for \"$pattern\", got exit $status, reason=$reason)"
                sed 's/^/       /' "$out"
                failed=$((failed + 1))
            fi
            ;;
        *)
            report FAIL "$name (bad expectation: $want)"
            failed=$((failed + 1))
            ;;
    esac
}

printf 'catalog schema fixtures (%s)\n' "$validator"
run_case valid ok
run_case na-with-why ok
run_case unknown-type fail 'not in the installer allow-list'
run_case apt-missing-package fail 'install.linux.package is required'
run_case script-unpinned fail 'script has no pin'
run_case version-placeholder fail 'uses {version}'
run_case owner-placeholder fail 'OWNER placeholder'
run_case bad-check-grammar fail 'unknown check kind "exec"'
run_case unknown-item-field fail 'unknown item fields: colour'
run_case git-clone-no-ref fail 'must end in #ref'
run_case manual-not-an-instruction fail 'non-empty instruction'
run_case action-unknown fail 'not a known action'
run_case script-exception ok
run_case any-check-windows ok
run_case na-no-why warn 'na without a why reason'

printf '\n%d passed, %d failed\n' "$pass" "$failed"
if [ "$failed" -ne 0 ]; then
    exit 1
fi
