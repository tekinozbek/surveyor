# Surveyor

A Factorio mod for planning mining outposts on ore patches and oil fields.

The rules, Factorio notes and release steps shared by all mods are in `../AGENTS.md`. Read that file too.

## Testing

The layout code in `planner/` never touches the game, so it runs in plain Lua 5.2. Other versions,
such as 5.4, give false failures. From the repo root, run `lua5.2 tests/run.lua` after every change.
This quick set takes about 10 seconds and stops at the first failure. Before a release
or after a big change to the planner, run `lua5.2 tests/run.lua full`, which takes about two minutes.
It uses all processor cores, on Windows and Linux. New cases go in `tests/cases.lua`.

The in-game scripts are tested against a small stand-in for Factorio's API. Run
`lua5.2 tests/scripts.lua`, which takes about a minute. If a script starts to use a new part of
the API, add that part to `tests/fake_game.lua`.

`tests/engine/run-check.sh` runs a check in the real game, without a window and without touching
your own saves, mods or settings. Run the checks before a release or after a change to how things are
built. The top of the script lists them. `tests/engine/judge.awk` decides whether a check passes, so add a
rule there when a check prints something new that can go wrong.
