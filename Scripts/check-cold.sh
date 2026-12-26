#!/bin/bash
# Real pixels remain in each short-lived process. The general clipboard is untouched.
set -euo pipefail
cd "$(dirname "$0")/.."
runs="${1:-10}"
if ! [[ "$runs" =~ ^([1-9]|[1-9][0-9]|100)$ ]] || (( $# > 1 )); then
    echo "Usage: $0 [1..100]" >&2
    exit 2
fi
mkdir -p .build/checks
logs="$(mktemp -d "$PWD/.build/checks/cold.XXXXXXXX")"
echo "$logs"
for ((i=1; i<=runs; i++)); do
    log="$logs/$i.log"
    open -n -g -W --stdout "$log" --stderr "$log.err" ./dist/ElementShot.app --args --check-capture
    if ! grep -q '^private pasteboard PNG=' "$log"; then
        cat "$log" "$log.err" >&2
        exit 1
    fi
    grep -E '^processToVisible=|^displays=' "$log"
    sleep 0.35
done
# Nearest-rank percentiles. Keep the first sample, including first-launch costs.
for field in visible processToVisible; do
    sed -nE "s/.*${field}=([0-9]+)ms$/\\1/p" "$logs"/*.log | sort -n |
        awk -v field="$field" -v n="$runs" '
            { ms[NR]=$1; if ($1 <= 200) ok++ }
            END {
                if (NR != n) exit 1
                printf "%s p50=%dms p95=%dms max=%dms <=200ms %d/%d\n",
                    field,ms[int((n+1)/2)],ms[int((95*n+99)/100)],ms[n],ok,n
            }'
done
