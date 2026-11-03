#!/usr/bin/env bash
# Compare the capability catalogs of lib/common.sh and devsetup.ps1.
#
# The two implementations are allowed to differ in packages and checks, but the
# set of capability keys must match, or a profile written on one platform will
# silently skip tools on the other. Exit 1 on a mismatch, so CI can gate it.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
sh_file="${1:-$here/../lib/common.sh}"
ps_file="${2:-$here/../devsetup.ps1}"

for f in "$sh_file" "$ps_file"; do
    if [[ ! -f "$f" ]]; then
        printf 'missing file: %s\n' "$f" >&2
        exit 2
    fi
done

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# capability keys, one per line, sorted
awk '
    match($0, /add_item "[^"]+"/) {
        s = substr($0, RSTART + 10, RLENGTH - 11)
        print s
    }
' "$sh_file" | sort -u > "$tmp/bash.txt"

awk '
    match($0, /Add-Item '"'"'[^'"'"']+'"'"'/) {
        s = substr($0, RSTART + 10, RLENGTH - 11)
        print s
    }
' "$ps_file" | sort -u > "$tmp/ps.txt"

printf 'bash catalogs: %s capabilities\n' "$(wc -l < "$tmp/bash.txt" | tr -d ' ')"
printf 'ps1  catalogs: %s capabilities\n' "$(wc -l < "$tmp/ps.txt" | tr -d ' ')"

status=0
if ! diff -u "$tmp/bash.txt" "$tmp/ps.txt" > "$tmp/diff.txt"; then
    printf '\ncapability keys differ:\n'
    sed -e '1,2d' -e 's/^/  /' "$tmp/diff.txt"
    status=1
fi

if [[ "$status" == "0" ]]; then
    printf '\nok: capability keys match\n'
fi
exit "$status"
