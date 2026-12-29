#!/bin/bash
# Runs one of the checks in this folder in the real game, without a window. It uses its own
# folder for mods, settings and saves, so it never touches yours. Needs bash (Git Bash on Windows).
#
#   tests/engine/run-check.sh apart        pipes and belts stay apart from the ones already there
#   tests/engine/run-check.sh replace      new plans over old outposts, with only the right things removed
#   tests/engine/run-check.sh fluids 9001  oil fields and uranium: build them, run them, measure
#   tests/engine/run-check.sh dense 9001   the Tight, Woven and Auto layouts, the same way
#   tests/engine/run-check.sh poles 9001   every drill and pole, the same way
#   tests/engine/run-check.sh timing       how long planning takes on big patches
#   tests/engine/run-check.sh patches 30   the same on real patches, and planning on after a save
#   tests/engine/run-check.sh choice 60    the automatic pole on real patches: the same, and build them
#
# The second value is how many ticks to run after the build. Set FACTORIO to the game's folder
# if it is somewhere else, and SPACE_AGE=false to test without Space Age.
#
# The last line is RESULT PASS or RESULT FAIL, by the rules in judge.awk. The timing check only measures.

set -e
check=$1 ticks=${2:-0}
here=$(cd "$(dirname "$0")" && pwd) root=$(cd "$(dirname "$0")/../.." && pwd)
game=${FACTORIO:-/c/Program Files (x86)/Steam/steamapps/common/Factorio}
space_age=${SPACE_AGE:-true}
[ -f "$here/$check.lua" ] || { echo "Usage: tests/engine/run-check.sh <check> [ticks]"; exit 1; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/mods/surveyor" "$work/mods/surveyor-check" "$work/data"
for item in control.lua data.lua data-final-fixes.lua info.json shared.lua graphics locale planner prototypes scripts; do
  cp -r "$root/$item" "$work/mods/surveyor/"
done
cp "$here/info.json" "$work/mods/surveyor-check/"
cp "$here/$check.lua" "$work/mods/surveyor-check/control.lua"
cp "$here/../patches.lua" "$work/mods/surveyor-check/"

list='{"name":"base","enabled":true},{"name":"surveyor","enabled":true},{"name":"surveyor-check","enabled":true}'
for mod in elevated-rails quality recycler space-age; do list="$list,{\"name\":\"$mod\",\"enabled\":$space_age}"; done
echo "{\"mods\":[$list]}" > "$work/mods/mod-list.json"

# The game wants Windows paths on Windows.
native() { if command -v cygpath > /dev/null; then cygpath -m "$1"; else echo "$1"; fi; }
printf '[path]\nread-data=%s\nwrite-data=%s\n' "$(native "$game/data")" "$(native "$work/data")" > "$work/config.ini"

run() {
  "$game/bin/x64/factorio" --config "$(native "$work/config.ini")" --mod-directory "$(native "$work/mods")" "$@" > "$work/log" 2>&1 || {
    tail -30 "$work/log"; exit 1; }
  if [ "$check" = timing ] || [ "$check" = patches ] || [ "$check" = choice ]; then "$(command -v python || command -v python3)" "$here/timing-summary.py" "$(native "$work/log")"; fi
  grep -E 'CHECK ' "$work/log" >> "$work/results" || true
  if [ "$check" != timing ]; then grep -E 'CHECK|rror while' -A3 "$work/log" | grep -vE 'Checksum|^--|Running update' | sed 's/.*CHECK/CHECK/' | cut -c1-330; fi
}
run --create "$(native "$work/map.zip")"
[ "$ticks" = 0 ] || run --benchmark "$(native "$work/map.zip")" --benchmark-ticks "$ticks"
[ "$check" = timing ] || awk -v check="$check" -v ticks="$ticks" -f "$here/judge.awk" "$work/results"
