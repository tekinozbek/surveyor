# Surveyor

A Factorio mod that plans mining outposts for you. Select an ore patch or an oil field, try
different layouts, and see each one on the map before anything is built. When you like one, approve
it, and your robots build it.

It works with and without Space Age.

## How to use it

1. Click the Surveyor button in the shortcut bar, or press `Alt + S`.
2. Drag over an ore patch or an oil field. A menu opens, and the plan shows on the map.
3. Change the options until you like the plan.
4. Click **Approve** to place ghosts. Trees and rocks in the way are marked for removal.

You see the equipment that you can already make and that can be built on this planet. If you can't
make any drill, belt or pole that works here yet, you see all that could, so that you can still
plan. Oil needs a pumpjack that you can make.

## Ore

- Choose the drill, the belt and the power pole.
- The button with the letter A in the pole row picks the pole for you. Surveyor plans with the best
  1x1 pole and the best larger one, and keeps the better plan. If water or something else splits the
  ore, and a longer wire could help, it also tries the pole with the longest wire. The menu shows
  which pole it chose. You see the plan with the first pole as soon as it is ready, and it changes
  if another pole turns out better.
- Pick a module for each slot of the drills, or leave it empty. The output counts them.
- **Layout** is the pattern of the drills. **Standard**, **Compact** and **Sparse** have straight
  rows. **Tight** and **Woven** fit more drills. With electric drills, they need 1x1 poles and
  underground belts. **Woven** also needs a drill with an odd width that drops its ore in the
  middle, and underground belts that are long enough to pass under it. It doesn't work for ore that
  needs a fluid. Layouts that don't work with your equipment are gray in the list.
- The **Auto** layout mixes these patterns to fit the patch and what is in the way. It uses one of
  the others if that is better. It looks at the output until half of the ore is mined, so drills that
  soon run out count for less.
  With the goal **Fewest drills**, it still reaches all the ore it can.
- Belts can end inside the patch, but you can always lead them out from there. On an island, the
  tile after the end of each belt is free.
- **Goal** is what matters most: a bit of everything, the most output, or the fewest drills.
- **Belt direction** is the side where the belts leave. **Auto** picks one for you.
- Belts and drills go around water, cliffs and buildings, and reach ore behind them where they can.
- **Skip drills the belts have no room for** adds no more drills to a side of a belt once it is full.
  The last drill can still dig more than fits. Some ore may not be mined.
- If you selected several ores, pick one. If one drill can mine them all, the last button mixes them
  on the same belts.
- For ore that needs a fluid, such as uranium, Surveyor connects the drills that mine it. You bring
  the fluid.
- The menu shows the output, how full the belts are, and how much ore is missed. Missed ore has a
  red shade in the preview.

## Oil

- The wells get pumpjacks, joined by as few pipes as Surveyor can find. A well is left out if there is
  no room for its pumpjack or pipes, or no way to get power to it. The menu shows how many are used.
- The button with the letter A in the pole row picks the pole here too. It takes hardly any extra time.
- Pick a module for each slot of the pumpjacks, or leave it empty.
- If there are more wells close by that you did not select, the menu tells you, and a button adds
  them to the plan, up to 60 wells in all.
- You can add beacons, with speed modules, efficiency modules or none.

## Build over an old outpost

Turn on **Destroy entities** to plan as if your old outpost was not there. A mark shows on
everything that will be taken down, so check the marks first. When you approve, robots take down the
marked buildings, and marked ghosts are gone right away.

- Drills and pumpjacks that mine the selected ore or wells always go.
- Other drills, belts, inserters, pipes, power poles and beacons only go if they are in the way, or if
  they would connect to the new belts or pipes.
- All other buildings stay, such as chests and walls. Everything of other teams stays too, but what
  others on your team built can go.

This option turns itself off again for the next patch.

## Good to know

- New belts and pipes never connect to the ones you already have.
- You connect the belts, pipes and power to the rest of your factory yourself.
- You can select up to 10,000 tiles of each ore, or 60 wells, at a time. To mix ores, 10,000 tiles is
  the most for all of them together. Patches that are far apart need a plan each.
- Ore and wells in parts of the map that you have not explored are left out.
- Equipment from other mods works too, if it is square and works like the normal kind.

## Report a problem

1. Select the patch again, and choose the options that cause the problem.
2. Click the small export button at the top of the menu, or type `/surveyor-export` in the console.
3. Copy all of the text. It holds the patch, your equipment, and a list of your mods.
4. Open a [new issue](https://github.com/tekinozbek/surveyor/issues/new), paste the text, and say
   what went wrong and which layout you chose. A screenshot helps too.

If the game shows an error or closes, add your [log file](https://wiki.factorio.com/Log_file) instead.
It is `factorio-current.log`, or `factorio-previous.log` if you have started the game again since. The
log can show your Factorio user name, and issues are public, so remove it first if you want to.

## Thanks

Surveyor was inspired by [Mining Patch Planner](https://mods.factorio.com/mod/mining-patch-planner).

## License

[MIT](LICENSE)
