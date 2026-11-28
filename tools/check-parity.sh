#!/usr/bin/env bash
# Validate catalog.json. Both scripts read the same file, so the old
# bash-vs-PowerShell key comparison is now a schema check.
#
#   ./tools/check-parity.sh
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
catalog="$here/../catalog.json"

exec python3 -B - "$catalog" <<'PY'
import json
import sys

path = sys.argv[1]
try:
    data = json.load(open(path, encoding='utf-8'))
except Exception as exc:
    print(f'catalog.json is not valid JSON: {exc}', file=sys.stderr)
    sys.exit(1)

problems = []


def bad(message):
    problems.append(message)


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
        for key in ('name', 'description', 'check'):
            if not isinstance(item.get(key), str) or not item[key]:
                bad(f'{cap}: {key} is required')
        if not isinstance(item.get('size_mb'), int) or item['size_mb'] < 0:
            bad(f'{cap}: size_mb must be a non-negative number')
        if str(item.get('tier')) not in ('req', '1', '2', '3', '4'):
            bad(f'{cap}: tier must be req or 1-4')
        install = item.get('install')
        if not isinstance(install, dict):
            bad(f'{cap}: install is required')
            continue
        for os_name in ('macos', 'linux', 'windows'):
            entry = install.get(os_name)
            if not isinstance(entry, dict) or not isinstance(entry.get('type'), str):
                bad(f'{cap}: install.{os_name}.type is required')
            elif 'extras' in entry:
                extras = entry['extras']
                if not isinstance(extras, list) or not all(isinstance(x, str) and x for x in extras):
                    bad(f'{cap}: install.{os_name}.extras must be an array of strings')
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

if problems:
    print('catalog problems:')
    for problem in problems:
        print(f'  - {problem}')
    sys.exit(1)

print(f'catalog ok: {len(items)} capabilities across {len(phases)} phases')
PY
