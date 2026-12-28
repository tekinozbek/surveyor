local layout=require("__surveyor__.planner.layout") local wells=require("__surveyor__.planner.wells") local equipment=require("__surveyor__.scripts.equipment") local maps=require("patches")
-- Plans real patches in the game: times each tick, and plans some again with a save in the middle.
local function request(f,m)
  local ore,blocked=maps.read(m) local wet=m.target=="uranium-ore" for _,o in ipairs(ore) do wet=wet or m.is_mixed and o.name=="uranium-ore" end
  local pipe=equipment.pipe(f) if m.wells then return {wells=m.wells,blocked=blocked,jack=equipment.jack(f,"pumpjack"),pipe=pipe,pole=equipment.pole("medium-electric-pole")},wells end
  return {resources=ore,blocked=blocked,drill=equipment.drill(f,"big-mining-drill"),belt=equipment.belt(f,"transport-belt","big-mining-drill"),pole=equipment.pole("medium-electric-pole"),pipe=wet and pipe or nil,fluid_ores={["uranium-ore"]=true},target=m.target,allow_mixed=m.is_mixed,direction="auto"},layout end
local function whole(planner,job) while not planner.step(job,20000) do end return serpent.line(planner.result(job)) end
script.on_init(function() local f=game.forces.player f.research_all_technologies() storage.jobs={}
  for _,i in ipairs{5,9,13,14,15,16,82,92} do local q,planner=request(f,maps[i]) local p=helpers.create_profiler() log({"","TIME patch-"..i," survey ",p}) p.reset() local j=planner.start(q) if planner==layout then layout.prefer(j,"auto") end p.stop() log({"","TIME patch-"..i," start ",p})
    local n,first=0,nil local d repeat p.reset() d=planner.step(j,20000) p.stop() n=n+1 log({"","TIME patch-"..i," tick ",p}) if not first and planner==layout and layout.partial(j,"auto") then first=n end until d
    log("TIME patch-"..i.." ticks "..n.." first "..(first or n))
    if i~=14 and i<80 then local expected=whole(planner,j) for part=1,3 do local k=planner.start(q) if planner==layout then layout.prefer(k,"auto") end for _=1,math.floor(n*part/4) do planner.step(k,20000) end storage.jobs[#storage.jobs+1]={job=k,is_wells=planner==wells,expected=expected,name="patch "..i.." part "..part} end end end
end)
script.on_event(defines.events.on_tick,function() local job=table.remove(storage.jobs) if job then local same=whole(job.is_wells and wells or layout,job.job)==job.expected storage.same=(storage.same or 0)+(same and 1 or 0) if not same then log("CHECK changed by the save: "..job.name) end if #storage.jobs==0 then log("CHECK plans that a save in the middle did not change: "..storage.same.." of 15") end end end)
