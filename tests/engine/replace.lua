local layout=require("__surveyor__.planner.layout") local wells=require("__surveyor__.planner.wells")
local survey=require("__surveyor__.scripts.survey") local equipment=require("__surveyor__.scripts.equipment") local build=require("__surveyor__.scripts.build") local replace=require("__surveyor__.scripts.replace")
local function say(...) local t={} for i=1,select("#",...) do local v=select(i,...) t[i]=type(v)=="table" and serpent.line(v) or tostring(v) end log("CHECK "..table.concat(t," ")) end
script.on_init(function()
  local f=game.forces.player f.research_all_technologies() f.mining_drill_productivity_bonus=0 f.belt_stack_size_bonus=0
  local other=game.create_force("other") f.set_friend(other,true) other.set_friend(f,true)
  local pipe=equipment.pipe(f) local n=0
  local function surface(sz) n=n+1 sz=sz or 128 local s=game.create_surface("t"..n,{width=sz,height=sz,default_enable_all_autoplace_controls=false,autoplace_settings={entity={treat_missing_as_default=false},decorative={treat_missing_as_default=false},tile={treat_missing_as_default=false,settings={["grass-1"]={}}}}})
    s.request_to_generate_chunks({0,0},sz/64+1) s.force_generate_chunk_requests() s.destroy_decoratives{} for _,e in ipairs(s.find_entities_filtered{}) do e.destroy() end return s end
  local D={{0,-1},{1,0},{0,1},{-1,0}}
  local function junk(s,g,count,kinds,free)
    local function put(name,x,y,d,extra) if free and not free(x,y) then return end local o={name=name,position={x+.5,y+.5},direction=d,force=f} for k,v in pairs(extra or {}) do o[k]=v end
      if not s.can_place_entity{name=name,position=o.position,direction=d,force=f} then return end
      if g()<0.3 then o.inner_name=name o.name="entity-ghost" end if name~="burner-mining-drill" and g()<0.2 then o.force=other end local e=s.create_entity(o) end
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
  -- Everything on a surface, by where it is and what it is.
  local function census(s) local all={} for _,e in ipairs(s.find_entities_filtered{type="resource",invert=true}) do all[#all+1]=e end return all end
  -- Builds the plan over what is there, the way Approve does. Returns what went wrong.
  local function build_over(s,plan,scope,wrong)
    for _,g in ipairs(s.find_entities_filtered{type="entity-ghost"}) do if g.valid and g.force==f then g.revive() end end
    if not build.is_clear(plan,s,f) then wrong[#wrong+1]="not clear" end
    local before=census(s) local old=replace.find(plan,s,f,scope) local going={} for _,e in ipairs(old) do going[e.unit_number]=true if e.force~=f then wrong[#wrong+1]="not ours" end end
    local placed=build.place(plan,s,f,nil,old) if placed~=#plan.entities then wrong[#wrong+1]="placed "..placed.." of "..#plan.entities end
    local gone=0 for _,e in ipairs(before) do if not e.valid then if e.type~="tree" then wrong[#wrong+1]="gone at once" end elseif e.unit_number and e.to_be_deconstructed()~=(going[e.unit_number] or false) then wrong[#wrong+1]="marks "..e.name end end
    for _,e in ipairs(before) do if e.valid and e.to_be_deconstructed() then e.destroy() gone=gone+1 end end
    local isnew,rev={},0 local ghosts={} for _,g in ipairs(s.find_entities_filtered{type="entity-ghost",force=f}) do ghosts[#ghosts+1]=g end
    for _,g in ipairs(ghosts) do if g.valid then local _,e=g.revive() if e then rev=rev+1 isnew[e.unit_number]=true end end end
    if rev~=#plan.entities then wrong[#wrong+1]="revived "..rev.." of "..#plan.entities end
    local mix,out=links(s,isnew) if mix>0 then wrong[#wrong+1]="links "..serpent.line(out) end
    for _,m in ipairs(s.find_entities_filtered{type="mining-drill",force=f}) do if not isnew[m.unit_number] then local a=m.mining_area
      if s.count_entities_filtered{area=a,name=scope.ores}>0 then wrong[#wrong+1]="old drill stays" end end end
    return gone,#before end
  local totals={}
  local function count(kind,wrong,gone,before) local t=totals[kind] or {plans=0,bad=0,removed=0,stood=0} totals[kind]=t t.plans=t.plans+1 t.removed=t.removed+gone t.stood=t.stood+before if #wrong>0 then t.bad=t.bad+1 say(kind,wrong) end end
  local kinds={"belt","ug","split","drill","ins","pipe","pug","drill","belt","ug","tank"}
  for seed=1,24 do local g=game.create_random_generator(seed*977) local s=surface() local acid=seed%2==0 local ore=acid and "uranium-ore" or "iron-ore"
    for y=-12,12 do for x=-12,12 do if x*x+y*y<=150 then s.create_entity{name=ore,position={x+.5,y+.5},amount=100000} end end end
    junk(s,g,26,kinds)
    -- The second plan goes over the first one, with another drill and direction.
    for round=1,2 do local d=({"electric-mining-drill",prototypes.entity["big-mining-drill"] and "big-mining-drill" or "electric-mining-drill"})[(seed+round)%2+1]
      local req,scope=survey.request(s,{{-24,-24},{24,24}},ore,false,equipment.drill(f,d,{"speed-module"}),equipment.belt(f,"transport-belt",d),{equipment.pole("medium-electric-pole")},acid and pipe or nil,f)
      req.direction=({"north","east","south","west"})[(seed+round)%4+1] local r=layout.plan(req)
      if not r then say("no layout",seed,round) else local wrong={} count("ore round "..round,wrong,build_over(s,r.plans[seed%#r.plans+1],scope,wrong)) end end
    game.delete_surface(s) end
  for seed=1,16 do local g=game.create_random_generator(seed*577) local s=surface() local list={}
    while #list<3+seed%6 do local x,y=g(-16,16),g(-16,16) local ok=true for _,o in ipairs(list) do if math.abs(o[1]-x)<4 and math.abs(o[2]-y)<4 then ok=false end end if ok then list[#list+1]={x,y} s.create_entity{name="crude-oil",position={x+.5,y+.5},amount=300000} end end
    junk(s,g,20,{"pipe","pug","belt","drill","ins","tank"},function(x,y) for _,o in ipairs(list) do if math.abs(o[1]-x)<5 and math.abs(o[2]-y)<5 then return false end end return true end)
    for round=1,2 do local beacon=round==2 and equipment.beacon(f,"beacon",{"none","speed-module"},"pumpjack") or nil
      local req,scope=survey.wells_request(s,{{-20,-20},{20,20}},"crude-oil",equipment.jack(f,"pumpjack",{"none","speed-module"}),{equipment.pole(round==1 and "medium-electric-pole" or "substation")},pipe,beacon,f)
      local r=wells.plan(req) if not r then say("no oil layout",seed,round) else local wrong={} count("oil round "..round,wrong,build_over(s,r.best,scope,wrong)) end end
    game.delete_surface(s) end
  say("totals",totals)
end)
