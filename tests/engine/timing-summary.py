# Sums up the log of timing.lua: python timing-summary.py <log>
import collections, re, sys

times = collections.defaultdict(list)
for line in open(sys.argv[1], errors="replace"):
    match = re.search(r"TIME (\S+) (survey|start|tick) .*?([\d.]+)ms", line)
    if match:
        times[match[1], match[2]].append(float(match[3]))
        continue
    match = re.search(r"TIME (\S+) ticks (\d+) first (\d+)", line)
    if match:
        name, ticks = match[1], sorted(times[match[1], "tick"])
        count = len(ticks)
        print(f"{name}: reading the ore {times[name, 'survey'][0]:.0f} ms, start {times[name, 'start'][0]:.0f} ms, "
              f"first layout after {int(match[3]) / 60:.1f} s, all after {count / 60:.1f} s, "
              f"average tick {sum(ticks) / count:.1f} ms, worst {ticks[-1]:.0f} ms")
