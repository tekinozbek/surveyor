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

You only see equipment that you can already make.

## Ore

- Choose the drill, the belt and the power pole.
- The button with the letter A in the pole row picks the pole for you. Surveyor plans with the best
  1x1 pole and the best larger one, and keeps the better plan. If water splits the ore, it also tries
  the pole with the longest wire. The menu shows which pole it chose. You see the plan
  with the first pole as soon as it is ready, and it changes if another pole turns out better.
- Pick a module for each slot of the drills, or leave it empty. The output counts them.
- **Layout** is the pattern of the drills. **Standard**, **Compact** and **Sparse** have straight
  rows. **Tight** and **Woven** fit more drills, but they need small or medium poles.
  Layouts that don't work with your equipment are gray in the list.
- The **Auto** layout mixes these patterns to fit the patch and what is in the way. It uses one of
  the others if that is better. It looks at the output until half of the ore is mined, so drills that
  soon run out count for less.
  With the goal **Fewest drills**, it still reaches all the ore it can.
- Belts can end inside the patch, but you can always lead them out from there. On an island, the
  tile after the end of each belt is free.
- **Goal** is what matters most: a bit of everything, the most output, or the fewest drills.
- **Belt direction** is the side where the belts leave. **Auto** picks one for you.
- Belts and drills go around water, cliffs and buildings, and reach ore behind them where they can.
- If you selected several ores, pick one, or the last button to mix them all on the same belts.
- Ore that needs a fluid, such as uranium, gets pipes to all drills that mine it.
- The menu shows the output, how full the belts are, and how much ore is missed. Missed ore has a
  red shade in the preview.

## Oil

- Every well gets a pumpjack, joined by as few pipes as Surveyor can find.
- The button with the letter A in the pole row picks the pole here too. It takes hardly any extra time.
- Pick a module for each slot of the pumpjacks, or leave it empty.
- If there are more wells close by that you did not select, the menu tells you, and a button adds
  them to the plan.
- You can add beacons, with speed modules, efficiency modules or none.

## Build over an old outpost

Turn on **Destroy entities** to plan as if your old outpost was not there. A mark shows on
everything that will be taken down. Robots only start on it when you approve.

- Your drills on the selected ore always go.
- Belts, inserters, pipes, power poles and beacons only go if they are in the way, or if they would
  connect to the new belts or pipes.
- All other buildings stay, and so does everything that belongs to someone else.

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
3. Copy all of the text. It holds the patch, your options, and a list of your mods.
4. Open a [new issue](https://github.com/tekinozbek/surveyor/issues/new), paste the text, and say
   what went wrong. A screenshot helps too.

If the game shows an error or closes, add your [log file](https://wiki.factorio.com/Log_file) instead.
It is `factorio-current.log`, or `factorio-previous.log` if you have started the game again since. The
log can show your Factorio user name, and issues are public, so remove it first if you want to.

## Thanks

Surveyor was inspired by [Mining Patch Planner](https://mods.factorio.com/mod/mining-patch-planner).

## License

[MIT](LICENSE)
