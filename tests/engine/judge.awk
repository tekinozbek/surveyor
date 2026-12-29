# Decides whether a check passed, from the lines it wrote to the game's log. Run by run-check.sh.
#   awk -v check=<name> -v ticks=<ticks> -f judge.awk <lines>
# Prints every line that shows a fault, then RESULT PASS or RESULT FAIL.

function fail(why) { print "FAIL " why ": " substr($0, 1, 330); failed = 1 }
# The number right after a word, or "" if the word is not there.
function after(word,   i) { for (i = 1; i < NF; i++) if ($i == word) return $(i + 1) + 0; return "" }

{ lines++ }
/USELESS BEACON|cannot place|changed by the save|no layout [0-9]+ [0-9]+$|no oil layout/ { fail("fault") }
/ missing \{./ && !/ missing \{\}/ { fail("missing pictures") }
/[{ ]bad = [1-9]/ { fail("bad plans") }
after("bad") > 0 { fail("bad plans") }
after("badplace") > 0 { fail("can't be placed") }
after("wrong-way") > 0 { fail("turned the wrong way") }
after("lone-ug") > 0 { fail("underground belt without a partner") }
/ not built / && !/ not built 0 / { fail("not built") }
/ without power / && !/ without power 0$/ { fail("without power") }
/ placed [0-9]+ of [0-9]+ / { if (after("placed") != after("of")) fail("not all placed") }
after("revived") != "" { if (after("revived") != after("entities") || after("placed") != after("entities")) fail("not all built") }
# Burner drills need no poles.
after("networks") != "" { if (after("networks") != (/burner-mining-drill/ ? 0 : 1)) fail("poles not all connected") }
/ did not change: / { if ($(NF - 2) != $NF) fail("changed by a save") }
# What the outpost delivers must be close to what the planner says.
/ measured\/s / {
  got = $0; sub(/.* measured\/s /, "", got); sub(/ .*/, "", got); sub(/.*=/, "", got)
  want = after("predicted")
  if (got < want * 0.95 || got > want * 1.05) fail("delivers " got ", predicted " want)
}

# The line each check ends with. Without it, the check has not run to the end.
/oil plans/ { seen["apart"] = 1 }
/ totals / { seen["replace"] = 1 }
/ measured\/s / { seen["fluids"] = seen["dense"] = seen["poles"] = 1 }
/ did not change: / { seen["patches"] = 1 }
/ without power / { seen["choice"] = 1 }

END {
  if (!lines) { print "FAIL the check wrote nothing"; failed = 1 }
  else if (!seen[check] && (ticks > 0 || check == "apart" || check == "replace")) { print "FAIL the check did not run to the end"; failed = 1 }
  print failed ? "RESULT FAIL" : "RESULT PASS"
  exit failed
}
