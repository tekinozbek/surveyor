#!/usr/bin/env bash
# Runs some parts of the full set of planner tests, so that several machines can share it (see
# .github/workflows/tests.yml). To run all of it on one machine, use `lua5.2 tests/run.lua full`.
#   bash tests/run-parts.sh <parts in all> <first part> <how many parts, all at the same time>
set -euo pipefail
all=$1 first=$2 count=$3
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
pids=() failed=0
for ((part = first; part < first + count; part++)); do
  "${LUA:-lua5.2}" tests/run.lua full "$all" "$part" "$work/stop" > "$work/$part" 2>&1 &
  pids+=($!)
done
for pid in "${pids[@]}"; do wait "$pid" || { echo "A part ended too early."; failed=1; }; done
cat "$work"/* | grep -v "^PASS" && failed=1
passed=$(cat "$work"/* | grep -c "^PASS" || true)
echo "Parts $first to $((first + count - 1)) of $all: $passed passed."
[ "$passed" -gt 0 ] && [ "$failed" = 0 ]
