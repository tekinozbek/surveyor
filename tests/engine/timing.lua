local layout=require("__surveyor__.planner.layout") local survey=require("__surveyor__.scripts.survey") local equipment=require("__surveyor__.scripts.equipment")
script.on_init(function()
  local f=game.forces.player f.research_all_technologies()
  for _,r in ipairs{40,56} do local s=game.create_surface("t"..r,{width=256,height=256,default_enable_all_autoplace_controls=false,autoplace_settings={entity={treat_missing_as_default=false},decorative={treat_missing_as_default=false},tile={treat_missing_as_default=false,settings={["grass-1"]={}}}}})
    s.request_to_generate_chunks({0,0},4) s.force_generate_chunk_requests() for _,e in ipairs(s.find_entities_filtered{}) do e.destroy() end
    local g=game.create_random_generator(5)
    for y=-r,r do for x=-r,r do if x*x+y*y<=r*r then s.create_entity{name="iron-ore",position={x+.5,y+.5},amount=100000} end end end
    for i=1,r*r/60 do local x,y=g(-r,r),g(-r,r) if s.can_place_entity{name="stone-wall",position={x+.5,y+.5}} then s.create_entity{name="stone-wall",position={x+.5,y+.5},force=f} end end
    for _,pole in ipairs{"medium-electric-pole","substation"} do local tag="r"..r.."-"..pole
      local p=helpers.create_profiler() local a={{-r-2,-r-2},{r+3,r+3}} survey.ores(s,a) local q=survey.request(s,a,"iron-ore",false,equipment.drill(f,"electric-mining-drill"),equipment.belt(f,"express-transport-belt","electric-mining-drill"),{equipment.pole(pole)}) p.stop() log({"","TIME ",tag," survey ",p})
      p.reset() q.direction="auto" q.goal="default" local j=layout.start(q) if layout.prefer then layout.prefer(j,"auto") end p.stop() log({"","TIME ",tag," start ",p})
      local n,first=0,nil local d repeat p.reset() d=layout.step(j,layout.prefer and 20000 or 10000) p.stop() n=n+1 log({"","TIME ",tag," tick ",p}) if not first and layout.partial and layout.partial(j,"auto") then first=n end until d
      log("TIME "..tag.." ticks "..n.." first "..(first or n)) end end
end)
