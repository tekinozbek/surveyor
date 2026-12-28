local planning=require("__surveyor__.planner.planning") local survey=require("__surveyor__.scripts.survey") local equipment=require("__surveyor__.scripts.equipment") local build=require("__surveyor__.scripts.build") local maps=require("patches")
-- The automatic pole on real patches: times each tick, builds the plans, and plans some again with a save in the middle.
local function say(...) local t={...} for i,v in ipairs(t) do t[i]=type(v)=="table" and serpent.line(v) or tostring(v) end log("CHECK "..table.concat(t," ")) end
local function whole(job) while not planning.step(job,20000) do end return serpent.line(planning.result(job)) end
script.on_init(function() local f=game.forces.player storage.jobs={}
  assert(helpers.is_valid_sprite_path("virtual-signal/signal-A"),"no picture for the button")
  say("poles at the start",equipment.poles(f)) f.research_all_technologies() local poles={} for i,name in ipairs(equipment.poles(f)) do poles[i]=equipment.pole(name) end say("poles later",equipment.poles(f))
  for n,i in ipairs{13,52,61,5,101,84} do local m=maps[i] local s=game.create_surface("t"..i,{width=512,height=512,default_enable_all_autoplace_controls=false,autoplace_settings={entity={treat_missing_as_default=false},decorative={treat_missing_as_default=false},tile={treat_missing_as_default=false,settings={["grass-1"]={}}}}})
    s.request_to_generate_chunks({64,64},6) s.force_generate_chunk_requests() for _,e in ipairs(s.find_entities_filtered{}) do e.destroy() end
    local ore,blocked=maps.read(m) for _,t in ipairs(blocked) do s.create_entity{name="stone-wall",position={t.x+.5,t.y+.5},force=f} end
    local area,q,err={{-100,-100},{250,250}} local pipe=equipment.pipe(f)
    if m.wells then for _,w in ipairs(m.wells) do s.create_entity{name="crude-oil",position={w.x,w.y},amount=300000} end
      q,err=survey.wells_request(s,area,"crude-oil",equipment.jack(f,"pumpjack"),poles,pipe,n%2==0 and equipment.beacon(f,"beacon",{"speed-module","speed-module"},"pumpjack") or nil)
    else for _,o in ipairs(ore) do s.create_entity{name=o.name,position={o.x+.5,o.y+.5},amount=1000} end
      local d=n%2==0 and "big-mining-drill" or "electric-mining-drill" if not prototypes.entity[d] then d="electric-mining-drill" end
      local wet=m.target=="uranium-ore" q,err=survey.request(s,area,m.target,false,equipment.drill(f,d),equipment.belt(f,"transport-belt",d),poles,wet and pipe or nil) assert(q,err) q.direction="auto" end
    assert(q,err) assert(#q.poles==#poles and not q.pole)
    local p=helpers.create_profiler() log({"","TIME patch-"..i," survey ",p}) p.reset() local j=assert(planning.start(q)) planning.prefer(j,"auto") p.stop() log({"","TIME patch-"..i," start ",p})
    local ticks,first,done=0,nil,nil repeat p.reset() done=planning.step(j,20000) p.stop() ticks=ticks+1 log({"","TIME patch-"..i," tick ",p}) if not first and planning.partial(j,"auto") then first=ticks end until done
    log("TIME patch-"..i.." ticks "..ticks.." first "..(first or ticks))
    local result=assert(planning.result(j)) local plan=result.best for _,other in ipairs(result.plans) do if other.style=="auto" then plan=other end end
    assert(build.is_clear(plan,s),"not clear") local placed=build.place(plan,s,f,nil) local lost=0
    for _,g in ipairs(s.find_entities_filtered{type="entity-ghost"}) do local _,e=g.revive() if not e then lost=lost+1 end end
    local nets,count={},0 for _,e in ipairs(s.find_entities_filtered{type="electric-pole"}) do assert(e.name==plan.pole) if not nets[e.electric_network_id] then nets[e.electric_network_id]=true count=count+1 end end
   
    -- Power from outside, by one wire.
    local tower=s.create_entity{name="big-electric-pole",position={-120,-120},force=f} s.create_entity{name="electric-energy-interface",position={-118,-118},force=f}
    tower.get_wire_connector(defines.wire_connector_id.pole_copper,true).connect_to(s.find_entities_filtered{name=plan.pole,limit=1}[1].get_wire_connector(defines.wire_connector_id.pole_copper,true),false,defines.wire_origin.script)
    say("patch",i,plan.style,"with",plan.pole,plan.stats.poles,"placed",placed,"of",#plan.entities,"not built",lost,"networks",count)
    do local expected=serpent.line(result) for part=1,i<100 and i~=52 and 3 or 0,2 do local k=planning.start(q) planning.prefer(k,"auto") for _=1,math.floor(ticks*part/4) do planning.step(k,20000) end storage.jobs[#storage.jobs+1]={job=k,expected=expected,name="patch "..i.." part "..part} end storage.count=#storage.jobs end end
end)
script.on_event(defines.events.on_tick,function(event)
  if event.tick==50 then for _,s in pairs(game.surfaces) do local all,dark=0,0 for _,e in ipairs(s.find_entities_filtered{type={"mining-drill","beacon"}}) do all=all+1 if e.energy==0 then dark=dark+1 end end if all>0 then say(s.name,"machines",all,"without power",dark) end end end
  local job=table.remove(storage.jobs) if job then local same=whole(job.job)==job.expected storage.same=(storage.same or 0)+(same and 1 or 0) if not same then log("CHECK changed by the save: "..job.name) end if #storage.jobs==0 then log("CHECK plans that a save in the middle did not change: "..storage.same.." of "..storage.count) end end end)
