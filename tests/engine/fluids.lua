local layout=require("__surveyor__.planner.layout") local wells=require("__surveyor__.planner.wells")
local survey=require("__surveyor__.scripts.survey") local equipment=require("__surveyor__.scripts.equipment")
local build=require("__surveyor__.scripts.build") local shared=require("__surveyor__.shared")
local function say(...) local t={} for i=1,select("#",...) do local v=select(i,...) t[i]=type(v)=="table" and serpent.line(v) or tostring(v) end log("CHECK "..table.concat(t," ")) end
script.on_init(function()
  local f=game.forces.player f.research_all_technologies() f.mining_drill_productivity_bonus=0 f.belt_stack_size_bonus=0
  say("research",f.mining_with_fluid) local pipe=equipment.pipe(f) say("pipe",pipe)
  local miss,ok={},0 local function pic(...) local p=shared.preview_sprite(...) if helpers.is_valid_sprite_path(p) then ok=ok+1 else miss[#miss+1]=p end end
  for i=0,15 do pic("pipe","north","sides-"..i) end for _,d in pairs(shared.direction_names) do pic("pipe-to-ground",d) pic("pumpjack",d) pic("pumpjack",d,"mirrored") end say("pictures",ok,"missing",miss)
  say("burner offered",equipment.contains(equipment.drills(f,"basic-solid",true),"burner-mining-drill"),equipment.drills(f,"basic-solid",true)) say("jacks",equipment.jacks(f,"basic-fluid")) say("jack",equipment.jack(f,"pumpjack"))
  storage.cases={} local n=0
  local function surface() n=n+1 local s=game.create_surface("t"..n,{width=128,height=128,default_enable_all_autoplace_controls=false,autoplace_settings={entity={treat_missing_as_default=false},decorative={treat_missing_as_default=false},tile={treat_missing_as_default=false,settings={["grass-1"]={}}}}})
    s.request_to_generate_chunks({0,0},3) s.force_generate_chunk_requests() s.destroy_decoratives{} for _,e in ipairs(s.find_entities_filtered{}) do e.destroy() end return s end
  local function finish(s,plan,name)
    local bad=0 for _,e in ipairs(plan.entities) do if not s.can_place_entity{name=e.name,position={e.x,e.y},direction=e.direction,force=f,build_check_type=defines.build_check_type.blueprint_ghost,forced=true} then bad=bad+1 end end
    assert(build.is_clear(plan,s),"not clear") local placed=build.place(plan,s,f,nil) local revived,asked=0,0
    for _,g in ipairs(s.find_entities_filtered{type="entity-ghost"}) do local want=g.insert_plan local _,ent=g.revive() if ent then revived=revived+1
      if want and #want>0 then for _,w in ipairs(want) do for _,slot in ipairs(w.items.in_inventory) do slot.count=slot.count or 1 asked=asked+slot.count local inv=ent.get_inventory(slot.inventory) assert(inv[slot.stack+1].set_stack{name=w.id.name,count=slot.count}) end end end end end
    if plan.stats.beacons then local reached,seen=0,{} for _,b in ipairs(s.find_entities_filtered{type="beacon"}) do if #b.get_beacon_effect_receivers()==0 then say("USELESS BEACON") end end
      local counts={} for _,m in ipairs(s.find_entities_filtered{type="mining-drill"}) do counts[#counts+1]=m.beacons_count.."("..string.format("%.2f",(m.effects or {}).consumption or 0)..")" end say(name,"beacons",plan.stats.beacons,"modules",asked,"short",plan.stats.short_of_beacons,"per jack",table.concat(counts," ")) end
    local wrong=0 for _,e in ipairs(plan.entities) do if e.kind=="drill" then local x=s.find_entity(e.name,{e.x,e.y}) if not x or (x.mirroring or false)~=(e.mirror or false) or x.direction~=e.direction then wrong=wrong+1 end end end
    local ps=s.find_entities_filtered{type="electric-pole"} local nets,nc={},0 for _,p in ipairs(ps) do if not nets[p.electric_network_id] then nets[p.electric_network_id]=true nc=nc+1 end end
    s.create_entity{name="electric-energy-interface",position={-58,-58},force=f} local q=s.create_entity{name="big-electric-pole",position={-56,-58},force=f}
    q.get_wire_connector(defines.wire_connector_id.pole_copper,true).connect_to(ps[1].get_wire_connector(defines.wire_connector_id.pole_copper,true),false,defines.wire_origin.script)
    say(name,"entities",#plan.entities,"badplace",bad,"placed",placed,"revived",revived,"wrong-way",wrong,"networks",nc)
    storage.cases[n]={surface=s,plan=plan,name=name}
  end
  for _,d in ipairs{"electric-mining-drill","big-mining-drill"} do if prototypes.entity[d] then for _,st in ipairs{"p"} do for _,dir in ipairs{"north","east","south","west"} do
    local s=surface() for y=-14,14 do for x=-14,14 do if x*x+y*y<=196 then s.create_entity{name="uranium-ore",position={x+.5,y+.5},amount=100000} end end end
    s.set_tiles{{name="water",position={0,0}},{name="water",position={1,0}},{name="water",position={0,1}},{name="water",position={1,1}}}
    local req,err=survey.request(s,{{-24,-24},{24,24}},"uranium-ore",false,equipment.drill(f,d,({north={"speed-module","none","productivity-module-3"},east={"productivity-module-3","productivity-module-3","productivity-module-3"},south={"none","efficiency-module"}})[dir]),equipment.belt(f,"transport-belt",d),{equipment.pole("medium-electric-pole")},pipe)
    assert(req,err) req.direction=dir local r,e=layout.plan(req) assert(r,e) finish(s,r.best,"uranium "..d.." "..dir.." "..r.best.style)
  end end end end
  do -- uranium on both sides of copper: the drills on copper pass no acid on
    for _,dir in ipairs{"east","south"} do local s=surface()
      for y=-9,9 do for x=-20,20 do s.create_entity{name=math.abs(x)>8 and "uranium-ore" or "copper-ore",position={x+.5,y+.5},amount=100000} end end
      local req,err=survey.request(s,{{-24,-24},{24,24}},"uranium-ore",{"uranium-ore","copper-ore"},equipment.drill(f,"electric-mining-drill"),equipment.belt(f,"fast-transport-belt","electric-mining-drill"),{equipment.pole("medium-electric-pole")},pipe)
      assert(req,err) req.direction=dir local r,e=layout.plan(req) assert(r,e) finish(s,r.best,"uranium and copper "..dir.." "..r.best.style) end
    say("can mix",survey.can_mix{"iron-ore","uranium-ore"},"mix picture",helpers.is_valid_sprite_path(shared.mix_sprite))
    local s=surface() for i=0,5 do s.create_entity{name="crude-oil",position={i*15-40+.5,.5},amount=300000} end s.create_entity{name="pumpjack",position={-9.5,.5},force=f}
    -- The game charts nothing without a player, so pretend that everything west of x = 0 is.
    say("missed wells: none if not charted",#survey.missed_wells(s,f,{{-42,-3},{-38,3}},"crude-oil",nil,60))
    local seen={is_chunk_charted=function(_,chunk) return chunk.x<0 end}
    say("missed wells: one, or two if the pumpjack may go",survey.missed_wells(s,seen,{{-42,-3},{-38,3}},"crude-oil",nil,60),#survey.missed_wells(s,seen,{{-42,-3},{-38,3}},"crude-oil",nil,60,f))
  end
  say("beacons",equipment.beacons(f,"pumpjack"),"modules",equipment.modules(f,"beacon","pumpjack"),equipment.beacon(f,"beacon",{"efficiency-module","efficiency-module"},"pumpjack")) say("beacon picture",helpers.is_valid_sprite_path(shared.preview_sprite("beacon","north")),helpers.is_valid_sprite_path("item/speed-module"),helpers.is_valid_sprite_path("utility/close"))
  local eachs={1,2,4,false}
  for seed=1,12 do local s=surface() local g=game.create_random_generator(seed*1000) local list={}
    while #list<3+seed do local x,y=g(-20,20)+.5,g(-20,20)+.5 local free=true for _,o in ipairs(list) do if math.abs(o[1]-x)<3 and math.abs(o[2]-y)<3 then free=false end end if free then list[#list+1]={x,y} s.create_entity{name="crude-oil",position={x,y},amount=g(300000,900000)} end end
    local inside=({{"none","none"},{"speed-module-3","productivity-module"},{"none","productivity-module-3"}})[seed%3+1]
    local beacon=seed>3 and equipment.beacon(f,"beacon",({{"speed-module","efficiency-module"},{"efficiency-module-3","speed-module-3"},{"none","efficiency-module"}})[math.floor(seed/4)],"pumpjack",inside) or nil
    local pole=({"medium-electric-pole","small-electric-pole","big-electric-pole","substation"})[seed%4+1]
    local req,err=survey.wells_request(s,{{-24,-24},{24,24}},"crude-oil",equipment.jack(f,"pumpjack",inside),{equipment.pole(pole)},pipe,beacon) assert(req,err) req.beacons_each=eachs[seed%4+1] or nil
    local r,e=wells.plan(req) assert(r,e) finish(s,r.best,"oil "..seed.." wells "..r.best.stats.drills.."/"..r.best.stats.wells) end
end)
local D={[0]={0,-1},[4]={1,0},[8]={0,1},[12]={-1,0}}
script.on_event(defines.events.on_tick,function(ev) local t=ev.tick
  for _,c in ipairs(storage.cases) do local oil=c.name:find("^oil")
    if not c.ends then c.ends={} c.n=0 local at={} for _,e in ipairs(c.plan.entities) do if e.kind=="belt" or e.kind:find("^tunnel") then at[e.x..","..e.y]=true end end
      for _,e in ipairs(c.plan.entities) do if (e.kind=="belt" or e.kind=="tunnel-out") and not at[(e.x+D[e.direction][1])..","..(e.y+D[e.direction][2])] then c.ends[#c.ends+1]=c.surface.find_entities_filtered{position={e.x,e.y},type={"transport-belt","underground-belt"}}[1] end end
      c.port=c.surface.find_entities_filtered{type={"pipe","pipe-to-ground"}}[1] or c.surface.find_entities_filtered{type="mining-drill"}[1] end
    if oil then local got=c.port.extract_fluid{name="crude-oil",amount=100000} if t>=5400 then c.n=c.n+got end
    else c.port.insert_fluid{name="sulfuric-acid",amount=1000} for _,b in ipairs(c.ends) do for l=1,2 do local L=b.get_transport_line(l) local k=L.get_item_count() if k>0 then if t>=5400 then c.n=c.n+k end L.clear() end end end end
    if t==8999 then local st={} for _,m in ipairs(c.surface.find_entities_filtered{type="mining-drill"}) do local k="?" for a,b in pairs(defines.entity_status) do if b==m.status then k=a end end st[k]=(st[k] or 0)+1 end
      say(c.name,"measured/s",string.format("%.2f",c.n/60),"predicted",string.format("%.2f",c.plan.stats.output),"pipes",c.plan.stats.pipes,st) end
  end end)
