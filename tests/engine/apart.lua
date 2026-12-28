local layout=require("__surveyor__.planner.layout") local wells=require("__surveyor__.planner.wells")
local survey=require("__surveyor__.scripts.survey") local equipment=require("__surveyor__.scripts.equipment") local build=require("__surveyor__.scripts.build")
local function say(...) local t={} for i=1,select("#",...) do local v=select(i,...) t[i]=type(v)=="table" and serpent.line(v) or tostring(v) end log("CHECK "..table.concat(t," ")) end
script.on_init(function()
  local f=game.forces.player f.research_all_technologies() f.mining_drill_productivity_bonus=0 f.belt_stack_size_bonus=0
  local pipe=equipment.pipe(f) local n=0
  local function surface(sz) n=n+1 sz=sz or 128 local s=game.create_surface("t"..n,{width=sz,height=sz,default_enable_all_autoplace_controls=false,autoplace_settings={entity={treat_missing_as_default=false},decorative={treat_missing_as_default=false},tile={treat_missing_as_default=false,settings={["grass-1"]={}}}}})
    s.request_to_generate_chunks({0,0},sz/64+1) s.force_generate_chunk_requests() s.destroy_decoratives{} for _,e in ipairs(s.find_entities_filtered{}) do e.destroy() end return s end
  local D={{0,-1},{1,0},{0,1},{-1,0}}
  local function junk(s,g,count,kinds,free)
    local function put(name,x,y,d,extra) if free and not free(x,y) then return end local o={name=name,position={x+.5,y+.5},direction=d,force=f} for k,v in pairs(extra or {}) do o[k]=v end
      if not s.can_place_entity{name=name,position=o.position,direction=d,force=f} then return end
      if g()<0.3 then o.inner_name=name o.name="entity-ghost" end local e=s.create_entity(o) end
    for _=1,count do local x,y,k,di=g(-22,22),g(-22,22),kinds[g(#kinds)],g(4) local v,d=D[di],(di-1)*4 local len=g(1,4)
      if k=="belt" then for i=0,len do put("transport-belt",x+v[1]*i,y+v[2]*i,d) end
      elseif k=="ug" then put("underground-belt",x,y,d,{type="input"}) if g()<.7 then put("underground-belt",x+v[1]*len,y+v[2]*len,d,{type="output"}) end
      elseif k=="split" then put("splitter",x,y,d) elseif k=="drill" then put("burner-mining-drill",x,y,d) elseif k=="ins" then put("inserter",x,y,d)
      elseif k=="pipe" then for i=0,len do put("pipe",x+v[1]*i,y+v[2]*i,0) end
      elseif k=="pug" then put("pipe-to-ground",x,y,(d+8)%16) if g()<.7 then put("pipe-to-ground",x+v[1]*(len+3),y+v[2]*(len+3),d) end
      elseif k=="tank" then put("storage-tank",x,y,d) elseif k=="chem" then put("chemical-plant",x,y,d) elseif k=="boil" then put("boiler",x,y,d) elseif k=="turb" then put("steam-engine",x,y,d) elseif k=="mir" then put("chemical-plant",x,y,d,{mirror=true}) end end end
  local BT={["transport-belt"]=1,["underground-belt"]=1,["splitter"]=1}
  local function links(s,isnew) local out,mix={},0
    for _,e in ipairs(s.find_entities_filtered{}) do local a=isnew[e.unit_number or 0] or false local l={}
      if BT[e.type] then local nb=e.belt_neighbours for _,k in ipairs{"inputs","outputs"} do for _,o in ipairs(nb[k]) do l[#l+1]=o end end if e.type=="underground-belt" and e.underground_belt_neighbour then l[#l+1]=e.underground_belt_neighbour end end
      for _,gr in ipairs(e.fluidbox_neighbours or {}) do for _,o in ipairs(gr) do l[#l+1]=o end end
      for _,o in ipairs(l) do if (isnew[o.unit_number] or false)~=a then mix=mix+1 out[#out+1]=e.name.."@"..e.position.x..","..e.position.y.."->"..o.name end end end return mix,out end
  local function finish(s,plan) for _,g in ipairs(s.find_entities_filtered{type="entity-ghost"}) do if g.valid then g.revive() end end
    local old={} for _,e in ipairs(s.find_entities_filtered{}) do if e.unit_number then old[e.unit_number]=true end end
    local clear=build.is_clear(plan,s) local placed=build.place(plan,s,f,nil) local rev,isnew=0,{} for _,g in ipairs(s.find_entities_filtered{type="entity-ghost"}) do local e if g.valid then local _ _,e=g.revive() end if e then rev=rev+1 end end
    for _,e in ipairs(s.find_entities_filtered{}) do if e.unit_number and not old[e.unit_number] then isnew[e.unit_number]=true end end
    local mix,out=links(s,isnew) return clear,#plan.entities,rev,mix,out end
  local bad,off,plans,nores,offmix=0,0,0,0,0
  for seed=1,28 do for _,with in ipairs{true,false} do
    local g=game.create_random_generator(seed*977) local s=surface() local acid=seed%2==0 local ore=acid and "uranium-ore" or "iron-ore"
    for y=-12,12 do for x=-12,12 do if x*x+y*y<=150 then s.create_entity{name=ore,position={x+.5,y+.5},amount=100000} end end end
    junk(s,g,seed%3==0 and 26 or 11,{"belt","ug","split","drill","ins","pipe","pug","tank","chem","boil","mir","belt","ug"})
    local req=survey.request(s,{{-24,-24},{24,24}},ore,false,equipment.drill(f,"electric-mining-drill"),equipment.belt(f,"transport-belt","electric-mining-drill"),{equipment.pole("medium-electric-pole")},acid and pipe or nil)
    req.direction=({"north","east","south","west"})[seed%4+1] if not with then req.existing=nil end
    local r=layout.plan(req) if not r then nores=nores+1 else local plan=r.plans[seed%#r.plans+1] local c,e,rev,mix,out=finish(s,plan)
      if with then plans=plans+1 if mix>0 or rev~=e or not c then bad=bad+1 say("ORE",seed,plan.style,c,e,rev,mix,out) end elseif mix>0 then off=off+1 offmix=offmix+mix end end
    game.delete_surface(s) end end
  say("ore plans",plans,"bad",bad,"without the lists: joined in",off,"links",offmix,"no layout",nores)
  bad,off,plans,nores,offmix=0,0,0,0,0
  for seed=1,28 do for _,with in ipairs{true,false} do
    local g=game.create_random_generator(seed*577) local s=surface() local list={}
    while #list<3+seed%6 do local x,y=g(-16,16),g(-16,16) local ok=true for _,o in ipairs(list) do if math.abs(o[1]-x)<4 and math.abs(o[2]-y)<4 then ok=false end end if ok then list[#list+1]={x,y} s.create_entity{name="crude-oil",position={x+.5,y+.5},amount=300000} end end
    junk(s,g,14,{"pipe","pug","tank","chem","boil","mir","turb"},function(x,y) for _,o in ipairs(list) do if math.abs(o[1]-x)<5 and math.abs(o[2]-y)<5 then return false end end return true end)
    local req=survey.wells_request(s,{{-20,-20},{20,20}},"crude-oil",equipment.jack(f,"pumpjack"),{equipment.pole("medium-electric-pole")},pipe,nil)
    if not with then req.existing=nil end local r=wells.plan(req) if not r then nores=nores+1 else local c,e,rev,mix,out=finish(s,r.best)
      if with then plans=plans+1 if mix>0 or rev~=e or not c then bad=bad+1 say("OIL",seed,c,e,rev,mix,out) end elseif mix>0 then off=off+1 offmix=offmix+mix end end
    game.delete_surface(s) end end
  say("oil plans",plans,"bad",bad,"without the lists: joined in",off,"links",offmix,"no layout",nores)
end)
