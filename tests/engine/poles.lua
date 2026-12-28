local shared=require("__surveyor__.shared")
local layout=require("__surveyor__.planner.layout")
local equipment=require("__surveyor__.scripts.equipment")
local survey=require("__surveyor__.scripts.survey")
local build=require("__surveyor__.scripts.build")
local function say(...) local t={...} for i,v in ipairs(t) do t[i]=type(v)=="table" and serpent.line(v) or tostring(v) end log("CHECK "..table.concat(t," ")) end
script.on_init(function()
  local f=game.forces.player
  say("start-of-game drills",equipment.drills(f,"basic-solid"),"belts",equipment.belts(f),"poles",equipment.poles(f))
  f.research_all_technologies()
  local drills,belts,poles=equipment.drills(f,"basic-solid"),equipment.belts(f),equipment.poles(f)
  say("researched drills",drills,"belts",belts,"poles",poles)
  for _,d in ipairs(drills) do say(d,equipment.drill(f,d),equipment.belt(f,"transport-belt",d)) end
  for _,p in ipairs(poles) do say(p,equipment.pole(p)) end
  f.mining_drill_productivity_bonus=0 f.belt_stack_size_bonus=0
  local miss,okc={},0
  for _,n in ipairs(drills) do for _,d in pairs(shared.direction_names) do if helpers.is_valid_sprite_path(shared.preview_sprite(n,d)) then okc=okc+1 else miss[#miss+1]=n..d end end end
  for _,n in ipairs(belts) do for _,d in pairs(shared.direction_names) do if helpers.is_valid_sprite_path(shared.preview_sprite(n,d)) then okc=okc+1 else miss[#miss+1]=n..d end local u=prototypes.entity[n].related_underground_belt.name for _,p in ipairs{"in","out"} do if helpers.is_valid_sprite_path(shared.preview_sprite(u,d,p)) then okc=okc+1 else miss[#miss+1]=u..d..p end end end end
  for _,n in ipairs(poles) do if helpers.is_valid_sprite_path(shared.preview_sprite(n,"north")) then okc=okc+1 else miss[#miss+1]=n end end
  say("pictures ok",okc,"missing",miss)
  for _,l in ipairs{"transport-belt","object","higher-object-above"} do local o=rendering.draw_sprite{sprite=shared.preview_sprite("transport-belt","north"),x_scale=1,y_scale=1,tint={r=.5,g=.65,b=.75,a=.7},render_layer=l,target={0,0},surface=1} assert(o.valid) o.destroy() end
  local n=0 storage.cases={}
  for di,d in ipairs(drills) do for _,dir in ipairs{"north","east","south","west"} do
    n=n+1 local s=game.create_surface("t"..n,{width=128,height=128,default_enable_all_autoplace_controls=false,autoplace_settings={entity={treat_missing_as_default=false},decorative={treat_missing_as_default=false},tile={treat_missing_as_default=false,settings={["grass-1"]={}}}}})
    s.request_to_generate_chunks({0,0},3) s.force_generate_chunk_requests()
    s.destroy_decoratives{}
    for _,e in ipairs(s.find_entities_filtered{}) do e.destroy() end
    for y=-17,17 do for x=-17,17 do if x*x+y*y<=17*17 then s.create_entity{name="iron-ore",position={x+.5,y+.5},amount=100000} end end end
    for x=16,19 do for y=16,19 do s.create_entity{name="copper-ore",position={x+.5,y+.5},amount=1000} end end
    s.set_tiles{{name="water",position={0,0}},{name="water",position={1,0}},{name="water",position={0,1}},{name="water",position={1,1}}}
    local tree=s.create_entity{name="tree-01",position={-4.5,3.5}}
    local rock=s.create_entity{name="big-rock",position={5,-4}}
    s.create_entity{name="cliff",position={-8,-8}}
    s.create_entity{name="stone-wall",position={3.5,6.5},force=f}
    local area={{-24,-24},{24,24}}
    local ores,fluid,counts=survey.ores(s,area)
    local drill=equipment.drill(f,d)
    local pole=drill.electric and equipment.pole(({"substation","big-electric-pole","medium-electric-pole"})[n%3+1]) or nil
    local belt=equipment.belt(f,"transport-belt",d)
    local req,err=survey.request(s,area,"iron-ore",false,drill,belt,{pole})
    assert(req,err) req.direction=dir req.style=({"compact","standard","sparse","compact"})[di%4+1] if n%2==0 then req.style="compact" end
    local res,e2=layout.plan(req)
    assert(res,e2)
    if n==1 then say("ores",ores,fluid,"blocked",#req.blocked) end
    local plan=res.best
    -- every part must be placeable by the engine's own check
    local bad=0
    for _,e in ipairs(plan.entities) do
      if not s.can_place_entity{name=e.name,position={e.x,e.y},direction=e.direction,force=f,build_check_type=defines.build_check_type.blueprint_ghost,forced=true} then bad=bad+1 say("cannot place",e) end end
    assert(build.is_clear(plan,s),"not clear")
    local placed=build.place(plan,s,f,nil)
    assert(not build.is_clear(plan,s),"ghosts should block")
    local ghosts=s.count_entities_filtered{type="entity-ghost"}
    local marked=(tree.valid and tree.to_be_deconstructed() and "tree " or "")..(rock.valid and rock.to_be_deconstructed() and "rock" or "")
    for _,e in ipairs(s.find_entities_filtered{type={"tree","simple-entity"}}) do if e.to_be_deconstructed() then e.destroy() end end
    local function nets_of(list) local seen,sizes={},{} for _,p in ipairs(list) do if not seen[p.unit_number] then local q={p} seen[p.unit_number]=true local i=1 while q[i] do local c=q[i].get_wire_connector(defines.wire_connector_id.pole_copper,true) for _,w in ipairs(c.connections) do local o=w.target.owner if not seen[o.unit_number] then seen[o.unit_number]=true q[#q+1]=o end end i=i+1 end sizes[#sizes+1]=#q end end return sizes end
    local gp=s.find_entities_filtered{type="entity-ghost",ghost_type="electric-pole"}
    if gp[1] then local w,far=0,0 for _,g in ipairs(gp) do w=w+#g.get_wire_connector(defines.wire_connector_id.pole_copper,true).connections end say("GHOSTPOLES",gp[1].ghost_name,#gp,"groups",nets_of(gp),"wires",w/2) end
    local revived=0
    for _,g in ipairs(s.find_entities_filtered{type="entity-ghost"}) do local _,ent=g.revive() if ent then revived=revived+1 if ent.type=="mining-drill" and ent.burner then ent.burner.inventory.insert{name="coal",count=50} end end end
    local np=0 for _,x in ipairs(s.find_entities_filtered{type="splitter"}) do if x.splitter_output_priority=="left" then np=np+1 end end say("splitters",s.count_entities_filtered{type="splitter"},"with priority",np)
    local ps=s.find_entities_filtered{type="electric-pole"} local nets={} local nc=0
    for _,p in ipairs(ps) do if not nets[p.electric_network_id] then nets[p.electric_network_id]=true nc=nc+1 end end
    if ps[1] then say("POLES after",nets_of(ps)) if n==7 then for _,p in ipairs(ps) do say("P",p.position.x,p.position.y,#p.get_wire_connector(defines.wire_connector_id.pole_copper,true).connections) end end end
    if ps[1] then local p=s.find_non_colliding_position("electric-energy-interface",{-48.5,-46},3,0.5) local i=s.create_entity{name="electric-energy-interface",position=p,force=f} local last=ps[1]
      -- link with substations
      local q=s.create_entity{name="big-electric-pole",position={-46,-46},force=f}
      for _,x in ipairs(ps) do last=x q.get_wire_connector(defines.wire_connector_id.pole_copper,true).connect_to(x.get_wire_connector(defines.wire_connector_id.pole_copper,true),false,defines.wire_origin.script) if q.electric_network_id==x.electric_network_id then break end end
    end
    -- belt pairs
    local lone=0 for _,u in ipairs(s.find_entities_filtered{type="underground-belt"}) do if not pcall(function() assert(u.underground_belt_neighbour or u.neighbours) end) then lone=lone+1 end end
    -- sinks: loader-less: count using a chest is hard, so watch last belt lanes
    say(d,dir,plan.style,"entities",#plan.entities,"badplace",bad,"placed",placed,"ghosts",ghosts,"revived",revived,"networks",nc,"lone-ug",lone,"marked",marked)
    storage.cases[n]={surface=s,plan=plan,drill=d,dir=dir}
  end end
end)

local D={[0]={0,-1},[4]={1,0},[8]={0,1},[12]={-1,0}}
script.on_event(defines.events.on_tick,function(ev)
  local t=ev.tick
  for _,c in ipairs(storage.cases) do
    if not c.ends then c.ends={} c.n={0,0} local at={}
      for _,e in ipairs(c.plan.entities) do if e.kind=="belt" or e.kind:find("tunnel") then at[e.x..","..e.y]=true elseif e.kind=="splitter" then local dx,dy=(e.width-1)/2,(e.height-1)/2 at[(e.x-dx)..","..(e.y-dy)]=true at[(e.x+dx)..","..(e.y+dy)]=true end end
      for _,e in ipairs(c.plan.entities) do if (e.kind=="belt" or e.kind=="tunnel-out") and not at[(e.x+D[e.direction][1])..","..(e.y+D[e.direction][2])] then
        local b=c.surface.find_entities_filtered{position={e.x,e.y},type={"transport-belt","underground-belt"}}[1] c.ends[#c.ends+1]=b end end end
    for _,b in ipairs(c.ends) do for l=1,2 do local L=b.get_transport_line(l) local k=L.get_item_count() if k>0 then if t>=5400 then c.n[l]=c.n[l]+k end L.clear() end end end
    if t==5399 then local st={} for _,m in ipairs(c.surface.find_entities_filtered{type="mining-drill"}) do local k="?" for a,b in pairs(defines.entity_status) do if b==m.status then k=a end end st[k]=(st[k] or 0)+1 if m.drop_target==nil then st.NOTARGET=(st.NOTARGET or 0)+1 end end c.st=st end
    if t==8999 then say(c.drill,c.dir,c.plan.style,"ends",#c.ends,"belts",c.plan.stats.belts,"full",c.plan.stats.full_belts,"drills",c.plan.stats.drills,"measured/s",string.format("%.2f+%.2f=%.2f",c.n[1]/60,c.n[2]/60,(c.n[1]+c.n[2])/60),"predicted",string.format("%.2f",c.plan.stats.output),"status",c.st) end
  end
end)
