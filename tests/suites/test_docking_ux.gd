extends RefCounted
## Docking UX + station entry regressions on the real main scene and the real Pathfinder / home
## station (Meridian Anchorage, ExampleDesigns.station()):
##  - docking through real boarding candidates/input, on-foot transfer both ways through every
##    st_dock port (and a dynamic hull door), plus walking on into the station interior;
##  - candidate search never latches onto solid station cells (armor/sensor/solar/turret);
##  - the procedural dock collar exists while docked (aligned to the seam) and cleans up on undock;
##  - HUD reports the docked station (persistent chip + transient banner) and clears on undock;
##  - dedicated Undock key (U) releases the clamps while F stays Station Services.

const MAIN_SCENE := "res://src/main.tscn"
const DT := 1.0 / 60.0
const HOLD_FRAMES := 35

var _main: Node = null

func run(t: TestCtx) -> void:
	await t.step(1)
	_main = (load(MAIN_SCENE) as PackedScene).instantiate()
	_main.set("forced_mode", "galaxy")
	t.tree.root.add_child(_main)
	await t.step(6)
	await _test_all_station_ports(t)
	await _test_dynamic_market_dock(t)
	await _test_solid_cell_candidate_filtered(t)
	await _test_dock_visual_lifecycle(t)
	await _test_docked_hud_and_undock_key(t)
	t.release_all()
	if Game.ui != null and is_instance_valid(Game.ui):
		(Game.ui as ScreenManager).close_all()
	if _main != null and is_instance_valid(_main):
		_main.queue_free()
	await t.step(4)

# --- helpers ----------------------------------------------------------------------------------

func _fresh(t: TestCtx) -> Dictionary:
	await _back_to_pilot(t)
	_main.call("new_game", Galaxy.DEFAULT_SEED, 0)
	await t.step(4)
	var p := Game.player as Player
	var st := Game.system.station_list[0] as Vessel
	var tut := _main.get("tutorial_guide") as TutorialGuide
	var comms := _main.get("comms_director") as CommsDirector
	var guide := _main.get("guide_ui") as GuideUI
	if tut != null:
		tut.start_tutorial(false)
	if comms != null:
		comms.clear_all()
	await t.step(2)
	if guide != null:
		guide._process(0.016)
	await t.step(2)
	return {"p": p, "st": st, "pv": p.vessel}

func _back_to_pilot(t: TestCtx) -> void:
	t.release_all()
	if Game.ui != null and is_instance_valid(Game.ui):
		(Game.ui as ScreenManager).close_all()
	var p := Game.player as Player
	if p == null or not is_instance_valid(p):
		return
	if p.boarding != null and is_instance_valid(p.boarding) and p.boarding.is_docking():
		p.boarding.abort_dock()
	if p.state == Player.State.ON_FOOT and p.character != null and is_instance_valid(p.character) and p.vessel != null and is_instance_valid(p.vessel):
		var inter: ShipInterior = p.vessel.get_interior()
		if inter != null and OnFootPlayer.find_helm_prop(inter).size() >= 0:
			p.character.set_vessel(p.vessel, OnFootPlayer.helm_stand_spot(inter))
			p.sit_at_helm()
	if p.vessel != null and is_instance_valid(p.vessel) and p.boarding != null and is_instance_valid(p.boarding):
		p.boarding.undock_now(p.vessel)
	await t.step(2)

func _clamp_uid(v: Vessel) -> int:
	for uid_v: Variant in v.design.parts.keys():
		var pd: Dictionary = v.design.parts[uid_v]
		if str(pd.get("def", "")) == "docking_clamp":
			return int(uid_v)
	return 0

func _clamp_dir(v: Vessel, clamp_uid: int) -> Vector2:
	var pd: Dictionary = v.design.parts[clamp_uid]
	var f := C.facing(posmod(int(pd.get("rot", 0)), 4))
	return Vector2(roundi(f.x), roundi(f.y))

func _clamp_start(v: Vessel, clamp_uid: int) -> Vector2:
	var pd: Dictionary = v.design.parts[clamp_uid]
	var cell: Vector2i = pd.get("cell", Vector2i.ZERO)
	return Vector2((float(cell.x) + 0.5) * float(C.PART), (float(cell.y) + 0.5) * float(C.PART))

## Places the player's ship `short_px` behind the flush dock pose at (cell, side) and waits.
func _stage_dock(t: TestCtx, pv: Vessel, st: Vessel, cell: Vector2i, side: int, short_px: float = 48.0) -> Transform2D:
	var cuid := _clamp_uid(pv)
	var pose: Transform2D = pv.dock_transform(st, cuid, cell, side)
	var cd: Dictionary = pv.design.parts[cuid]
	var facing: Vector2 = C.facing(posmod(int(cd.get("rot", 0)), 4))
	var normal: Vector2 = pose.basis_xform(facing).normalized()
	var start := Transform2D(pose.get_rotation(), pose.origin - normal * short_px)
	pv.global_transform = start
	pv.linear_velocity = Vector2.ZERO
	pv.angular_velocity = 0.0
	pv.reset_physics_interpolation()
	await t.step(4)
	return pose

func _dock_via_interact(t: TestCtx) -> void:
	Input.action_press("interact")
	await t.step(2)
	Input.action_release("interact")
	await t.step(72)
	await t.step(2)

func _enter_and_place_at_clamp(t: TestCtx, p: Player, pv: Vessel) -> Character:
	var ok: bool = p.enter_on_foot()
	await t.step(2)
	var ch: Character = p.character
	if ch == null or not is_instance_valid(ch):
		return null
	if not ok:
		return null
	var cuid := _clamp_uid(pv)
	ch.set_vessel(pv, _clamp_start(pv, cuid))
	await t.step(1)
	return ch

## Walks `dir_local` in the character's current vessel frame until it switches vessel.
func _walk_until_transfer(t: TestCtx, ch: Character, dir_local: Vector2, max_frames: int = 280) -> Dictionary:
	var out := {"switched": false, "frames": -1, "max_jump": 0.0, "switch_delta": 999.0, "world_jump": 999.0, "from": ch.vessel}
	var old_v: Vessel = ch.vessel
	for i in max_frames:
		if ch == null or not is_instance_valid(ch):
			break
		var prev_w: Vector2 = ch.world_pos()
		ch.move_local(dir_local, 70.0, DT)
		var step_jump: float = ch.world_pos().distance_to(prev_w)
		out["max_jump"] = maxf(float(out["max_jump"]), step_jump)
		if ch.vessel != old_v:
			out["switched"] = true
			out["frames"] = i
			out["world_jump"] = step_jump
			var new_v: Vessel = ch.vessel
			out["switch_delta"] = ch.interior_pos.distance_to(new_v.to_local(prev_w))
			break
		await t.step(1)
	await t.step(1)
	return out

func _walk_until_room(t: TestCtx, ch: Character, dir_local: Vector2, want_type: String, max_frames: int = 220) -> bool:
	for i in max_frames:
		if ch == null or not is_instance_valid(ch) or ch.vessel == null:
			break
		ch.move_local(dir_local, 70.0, DT)
		await t.step(1)
		var inter: ShipInterior = ch.vessel.get_interior()
		if inter != null:
			var rid: int = inter.room_at(ch.interior_pos)
			if rid >= 0 and inter.rooms.has(rid) and str((inter.rooms[rid] as Dictionary).get("type", "")) == want_type:
				return true
	return false

func _station_name(st: Vessel) -> String:
	return str(st.get_meta("station_name", st.design.name if st.design != null else "Station"))

func _door_at_cell_side(inter: ShipInterior, cell: Vector2i, side: int) -> Door:
	var tx0 := cell.x * C.IPART
	var ty0 := cell.y * C.IPART
	var x1 := tx0 + C.IPART - 1
	var y1 := ty0 + C.IPART - 1
	var a := Vector2i.ZERO
	var b := Vector2i.ZERO
	match side & 3:
		0:
			a = Vector2i(x1, ty0 + 1)
			b = Vector2i(x1, ty0 + 2)
		1:
			a = Vector2i(tx0 + 1, y1)
			b = Vector2i(tx0 + 2, y1)
		2:
			a = Vector2i(tx0, ty0 + 1)
			b = Vector2i(tx0, ty0 + 2)
		_:
			a = Vector2i(tx0 + 1, ty0)
			b = Vector2i(tx0 + 2, ty0)
	for dr: Door in inter.doors:
		if dr.kind == "dock" and dr.tiles.has(a) and dr.tiles.has(b):
			return dr
	return null

# --- 1. every st_dock port on Meridian Anchorage, both ways + into the station interior -------

func _test_all_station_ports(t: TestCtx) -> void:
	print("   -- real Pathfinder <-> Meridian Anchorage station ports --")
	# (station cell, dock face, adjacent room the airlock opens into)
	var cases: Array = [
		[Vector2i(3, 9), 1, "missions"],
		[Vector2i(6, 9), 1, "bar"],
		[Vector2i(9, 9), 1, "crew_office"],
	]
	for c_v: Variant in cases:
		var c: Array = c_v
		var cell: Vector2i = c[0]
		var side: int = int(c[1])
		var room_type: String = str(c[2])
		var label := "port %s" % str(cell)
		var f := await _fresh(t)
		var p: Player = f["p"]
		var st: Vessel = f["st"]
		var pv: Vessel = f["pv"]
		t.ok(st != null and st.design != null and pv != null and pv.design != null, "%s: home station and Pathfinder exist" % label)
		if st == null or pv == null:
			continue
		var cuid := _clamp_uid(pv)
		t.gt(cuid, 0, "%s: Pathfinder has a docking clamp" % label)
		var pose := await _stage_dock(t, pv, st, cell, side, 48.0)
		t.ok(p.boarding.has_candidate(), "%s: guided docking offers a candidate" % label)
		t.eq(p.boarding.candidate_vessel, st, "%s: candidate targets the station" % label)
		t.eq(p.boarding.candidate.get("cell", Vector2i.ZERO), cell, "%s: candidate targets the station port cell" % label)
		t.eq(int(p.boarding.candidate.get("side", -1)), side, "%s: candidate uses the port's open face" % label)
		t.eq(p.prompt_text(), "F: Dock", "%s: prompt offers F: Dock" % label)
		await _dock_via_interact(t)
		t.eq(Boarding.is_docked(pv), true, "%s: F completes the guided dock" % label)
		t.eq(st.docked_to, pv, "%s: station is clamped to the player's Pathfinder" % label)
		t.lt(pv.global_position.distance_to(pose.origin), 0.75, "%s: Pathfinder ends flush at the dock pose" % label)
		var si: ShipInterior = st.get_interior()
		var pvi: ShipInterior = pv.get_interior()
		var port_door := _door_at_cell_side(si, cell, side)
		t.ok(port_door != null and port_door.open, "%s: station's port door is open" % label)
		if port_door != null:
			t.ok(port_door.room_a >= 0, "%s: station's port door leads into an interior room" % label)
		var cpd: Dictionary = pv.design.parts[cuid]
		var own_cell: Vector2i = cpd.get("cell", Vector2i.ZERO)
		var own_side := posmod(int(cpd.get("rot", 0)), 4)
		var own_door := _door_at_cell_side(pvi, own_cell, own_side)
		t.ok(own_door != null and own_door.open, "%s: Pathfinder clamp door is open" % label)
		# Dock visual collar exists, visible, aligned to the seam between the two open doors.
		t.eq(p.boarding.dock_visual_count(), 1, "%s: one dock collar visual exists while docked" % label)
		var dv: Node2D = p.boarding.dock_visual
		t.ok(dv != null and is_instance_valid(dv) and dv.visible, "%s: dock collar node is visible" % label)
		t.eq(dv.get_parent() if dv != null else null, Game.world, "%s: dock collar lives in the world" % label)
		var side_dir: Vector2 = C.facing(side)
		var cell_centre := Vector2((float(cell.x) + 0.5) * float(C.PART), (float(cell.y) + 0.5) * float(C.PART))
		var seam_w: Vector2 = st.to_global(cell_centre + side_dir * (float(C.PART) * 0.5))
		var vs: Array[Vector2] = p.boarding.dock_visual_positions()
		t.eq(vs.size(), 1, "%s: dock collar reports one seam position" % label)
		if not vs.is_empty():
			t.lt(vs[0].distance_to(seam_w), 0.5, "%s: dock collar sits on the seam between the open doors (%.2f px off)" % [label, vs[0].distance_to(seam_w)])
		# Step out of the cockpit and walk from the clamp cell through the dock door into the station.
		var ch := await _enter_and_place_at_clamp(t, p, pv)
		t.ok(ch != null, "%s: player can step out of the cockpit while docked" % label)
		if ch == null:
			continue
		t.eq(ch.vessel, pv, "%s: character starts in the Pathfinder" % label)
		var cdir := _clamp_dir(pv, cuid)
		var to_st := await _walk_until_transfer(t, ch, cdir)
		t.eq(bool(to_st["switched"]), true, "%s: walking through the dock door transfers into the station" % label)
		t.eq(ch.vessel, st, "%s: character now belongs to the station" % label)
		t.eq(ch.get_parent(), st, "%s: character was reparented under the station" % label)
		t.ok((si.occupants as Array).has(ch), "%s: character is a station occupant" % label)
		t.ok(not (pvi.occupants as Array).has(ch), "%s: character left the Pathfinder occupants" % label)
		t.lt(float(to_st["switch_delta"]), 1.5, "%s: local position is continuous across the transfer (%.2f px)" % [label, float(to_st["switch_delta"])])
		t.lt(float(to_st["world_jump"]), 1.5, "%s: world position is continuous across the transfer (%.2f px)" % [label, float(to_st["world_jump"])])
		t.ok(float(to_st["max_jump"]) <= 1.25, "%s: no wedging/jump while crossing (max %.2f px)" % [label, float(to_st["max_jump"])])
		t.eq(st.interior_visible, true, "%s: station interior visible on foot" % label)
		t.eq(pv.interior_visible, true, "%s: own ship interior stays visible while docked" % label)
		t.ok(Game.camera != null and is_instance_valid(Game.camera) and (Game.camera as CameraRig).get_target() == ch, "%s: camera keeps following the character after transfer" % label)
		await t.step(3)
		t.gt(float(si.visible_rooms.size()), 0.0, "%s: station rooms around the character become visible" % label)
		# Continue north from the dock airlock through its interior door into the adjacent room.
		var entered := await _walk_until_room(t, ch, Vector2(0.0, -1.0), room_type)
		t.eq(entered, true, "%s: character can walk from the dock port into the %s room" % [label, room_type])
		# Walk back south through the room door, dock door and clamp door into the Pathfinder.
		var south := Vector2(0.0, 1.0)
		# Keep to the door column at the airlock centre while leaving the room (x may have drifted).
		var airlock_cx: float = (float(cell.x) + 0.5) * float(C.PART)
		for i in 240:
			if ch.vessel != st:
				break
			var dx: float = airlock_cx - ch.interior_pos.x
			var dir_back := Vector2(clampf(dx, -0.6, 0.6), 1.0)
			if absf(dx) < 1.0:
				dir_back = south
			var old_v: Vessel = ch.vessel
			var prev_w: Vector2 = ch.world_pos()
			ch.move_local(dir_back.normalized(), 70.0, DT)
			if ch.vessel != old_v:
				var jump: float = ch.world_pos().distance_to(prev_w)
				t.lt(jump, 1.5, "%s: world position continuous on the way back (%.2f px)" % [label, jump])
				break
			await t.step(1)
		await t.step(2)
		t.eq(ch.vessel, pv, "%s: walking back through the dock door returns to the Pathfinder" % label)
		t.eq(ch.get_parent(), pv, "%s: character was reparented under the Pathfinder" % label)
		t.ok((pvi.occupants as Array).has(ch), "%s: character is a Pathfinder occupant again" % label)
		t.ok(not (si.occupants as Array).has(ch), "%s: character left the station occupants" % label)
		t.ok(Game.camera != null and is_instance_valid(Game.camera) and (Game.camera as CameraRig).get_target() == ch, "%s: camera keeps following the character back aboard" % label)
		await _back_to_pilot(t)

# --- 2. dynamic dock door cut into a walkable station hull cell (Market west face) -------------

func _test_dynamic_market_dock(t: TestCtx) -> void:
	print("   -- dynamic dock door on station hull (market west face) --")
	var f := await _fresh(t)
	var p: Player = f["p"]
	var st: Vessel = f["st"]
	var pv: Vessel = f["pv"]
	var cell := Vector2i(0, 4)
	var side := 2
	var pose := await _stage_dock(t, pv, st, cell, side, 44.0)
	var started: bool = p.boarding.begin_dock(st, p.boarding.candidate)
	t.eq(started, true, "dynamic face: dock begins on the station hull edge")
	await t.step(74)
	t.eq(Boarding.is_docked(pv), true, "dynamic face: docked at the market's west hull cell")
	t.lt(pv.global_position.distance_to(pose.origin), 0.75, "dynamic face: flush pose reached")
	var si: ShipInterior = st.get_interior()
	var dyn_open := _door_at_cell_side(si, cell, side)
	t.ok(dyn_open != null and dyn_open.open, "dynamic face: station side opened a dock door for the hull cell")
	if dyn_open != null:
		t.eq(dyn_open.dynamic, true, "dynamic face: the door was cut dynamically into the hull wall")
	t.eq(p.boarding.dock_visual_count(), 1, "dynamic face: dock collar visual exists")
	var ch := await _enter_and_place_at_clamp(t, p, pv)
	if ch == null:
		return
	var to_st := await _walk_until_transfer(t, ch, _clamp_dir(pv, _clamp_uid(pv)))
	t.eq(bool(to_st["switched"]), true, "dynamic face: walking through the dock door transfers into the station")
	t.eq(ch.vessel, st, "dynamic face: character belongs to the station")
	await t.step(2)
	# The dock door opens straight onto the Market Hall floor: walk east into it, then back out.
	var entered := await _walk_until_room(t, ch, Vector2(1.0, 0.0), "market", 120)
	t.eq(entered, true, "dynamic face: character walks from the dock door into the MARKET room")
	var back := await _walk_until_transfer(t, ch, Vector2(-1.0, 0.0), 220)
	t.eq(bool(back["switched"]), true, "dynamic face: walking back through the dock door returns to the Pathfinder")
	t.eq(ch.vessel, pv, "dynamic face: character belongs to the Pathfinder again")
	await _back_to_pilot(t)

# --- 3. solid station cells are never chosen as dock targets -------------------------------

func _test_solid_cell_candidate_filtered(t: TestCtx) -> void:
	print("   -- solid station cells are not dock targets --")
	var f := await _fresh(t)
	var p: Player = f["p"]
	var st: Vessel = f["st"]
	var pv: Vessel = f["pv"]
	# Armor cell (5,3) is a solid (non-walkable) part with an open west face.
	var solid_cell := Vector2i(5, 3)
	var armor_uid: int = st.design.part_at(solid_cell)
	t.gt(armor_uid, 0, "solid cell: station has armor at (5,3)")
	if armor_uid > 0:
		var adef: Dictionary = DB.parts.get(str((st.design.parts[armor_uid] as Dictionary).get("def", "")), {})
		t.eq(str(adef.get("interior", "")), "solid", "solid cell: (5,3) really is a solid part")
	await _stage_dock(t, pv, st, solid_cell, 2, 40.0)
	t.ok(p.boarding.has_candidate(), "solid cell: a dock candidate is still offered near the solid hull cell")
	var cand: Dictionary = p.boarding.candidate
	var target_cell: Vector2i = cand.get("cell", Vector2i.ZERO)
	t.ok(target_cell != solid_cell, "solid cell: candidate avoids docking onto the solid armor cell (got %s)" % str(target_cell))
	var tuid: int = st.design.part_at(target_cell)
	var tdef: Dictionary = DB.parts.get(str((st.design.parts[tuid] as Dictionary).get("def", "")) if tuid != 0 else "", {})
	t.ok(str(tdef.get("interior", "solid")) != "solid", "solid cell: fallback candidate targets a walkable part (%s)" % str(tdef.get("def", "?")))
	var started: bool = p.boarding.begin_dock(st, p.boarding.candidate)
	t.eq(started, true, "solid cell: docking onto the walkable fallback starts")
	await t.step(74)
	t.eq(Boarding.is_docked(pv), true, "solid cell: dock completes at the walkable fallback")
	var si: ShipInterior = st.get_interior()
	var linked_open := 0
	for dr: Door in si.doors:
		if dr.kind == "dock" and dr.open and dr.room_a >= 0:
			linked_open += 1
	t.ok(linked_open >= 1, "solid cell: station door is open after the fallback dock")
	var ch := await _enter_and_place_at_clamp(t, p, pv)
	if ch != null:
		var tr := await _walk_until_transfer(t, ch, _clamp_dir(pv, _clamp_uid(pv)))
		t.eq(bool(tr["switched"]), true, "solid cell: player can still walk into the station from the fallback dock")
	await _back_to_pilot(t)

# --- 4. dock collar visual lifecycle ---------------------------------------------------------

func _test_dock_visual_lifecycle(t: TestCtx) -> void:
	print("   -- dock collar visual lifecycle --")
	var f := await _fresh(t)
	var p: Player = f["p"]
	var st: Vessel = f["st"]
	var pv: Vessel = f["pv"]
	t.eq(p.boarding.dock_visual_count(), 0, "undocked: no dock collar exists")
	t.eq(p.boarding.has_dock_visual_node(), false, "undocked: dock collar node is not even created")
	await _stage_dock(t, pv, st, Vector2i(6, 9), 1, 44.0)
	t.eq(p.boarding.dock_visual_count(), 0, "candidate only: no dock collar before the clamp locks")
	await _dock_via_interact(t)
	t.eq(p.boarding.dock_visual_count(), 1, "docked: dock collar appears for the active clamp")
	var dv: Node2D = p.boarding.dock_visual
	t.ok(dv != null and is_instance_valid(dv), "docked: dock collar node exists")
	if dv != null:
		t.eq(dv.visible, true, "docked: dock collar layer is visible")
		t.gt(float(dv.z_index), 0.0, "docked: dock collar draws above the hull/interior layers")
	t.eq(p.boarding.undock_now(pv), true, "undock_now succeeds")
	t.eq(p.boarding.dock_visual_count(), 0, "undocked: dock collar link is removed immediately")
	if dv != null and is_instance_valid(dv):
		t.eq(dv.visible, false, "undocked: dock collar layer is hidden again")
	else:
		t.ok(true, "undocked: dock collar node was freed with the link")
	await t.step(3)
	t.eq(p.boarding.dock_visual_count(), 0, "undocked: dock collar stays gone after a frame")
	t.eq(Boarding.is_docked(pv), false, "undocked: vessel is no longer linked")

# --- 5. docked HUD status + dedicated undock key (U) vs F station services --------------------

func _test_docked_hud_and_undock_key(t: TestCtx) -> void:
	print("   -- docked HUD status + dedicated undock key --")
	t.eq(Keys.DEFAULTS.has("undock"), true, "keys: a dedicated 'undock' action exists")
	t.eq(Keys.label("undock"), "U", "keys: undock defaults to U")
	var f := await _fresh(t)
	var p: Player = f["p"]
	var st: Vessel = f["st"]
	var pv: Vessel = f["pv"]
	var hud := Game.hud as Hud
	var sname := _station_name(st)
	t.ok(hud != null, "HUD exists")
	await _stage_dock(t, pv, st, Vector2i(6, 9), 1, 44.0)
	t.eq(bool(hud.docked_status().get("docked", false)), false, "before docking HUD reports undocked")
	await _dock_via_interact(t)
	t.eq(Boarding.is_docked(pv), true, "docked at the station")
	var ds: Dictionary = hud.docked_status()
	t.eq(bool(ds.get("docked", false)), true, "HUD reports docked")
	t.eq(str(ds.get("name", "")), sname, "HUD names the docked station")
	t.eq(bool(ds.get("station", false)), true, "HUD knows the partner is a station")
	t.eq(bool(ds.get("banner_visible", false)), true, "HUD shows the arrival banner right after docking")
	t.eq(str(ds.get("banner_name", "")), sname, "arrival banner names the station")
	t.eq(p.prompt_secondary_text(), "Hold U: Undock   |   V: Walk ship", "station prompt advertises Hold U: Undock and V: Walk ship")
	# Banner fades out after a few seconds while the subtle persistent status stays.
	await t.step(268)
	var ds2: Dictionary = hud.docked_status()
	t.eq(bool(ds2.get("docked", false)), true, "HUD keeps reporting docked after the banner fades")
	t.eq(bool(ds2.get("banner_visible", false)), false, "arrival banner is transient (visible briefly only)")
	t.eq(str(ds2.get("name", "")), sname, "persistent docked status still names the station")
	# F is Station Services now: holding F for longer than the old undock delay must not undock.
	Input.action_press("interact")
	await t.step(HOLD_FRAMES)
	Input.action_release("interact")
	await t.step(4)
	var ui := Game.ui as ScreenManager
	t.eq(Boarding.is_docked(pv), true, "holding F at a station does not undock")
	t.eq(ui != null and ui.is_open("services"), true, "tapping F at a station opens Station Services")
	if ui != null:
		ui.close_all()
	await t.step(4)
	# U is dedicated to undocking: holding U for 0.45 s releases the clamps and opens no screen.
	Input.action_press("undock")
	await t.step(HOLD_FRAMES)
	Input.action_release("undock")
	await t.step(4)
	t.eq(Boarding.is_docked(pv), false, "holding U undocks from the station")
	t.eq(ui != null and ui.is_open("services"), false, "holding U does not open Station Services")
	t.eq(p.boarding.dock_visual_count(), 0, "undock clears the dock collar visual")
	var ds3: Dictionary = hud.docked_status()
	t.eq(bool(ds3.get("docked", false)), false, "HUD clears its docked status after undocking")
	t.eq(bool(ds3.get("banner_visible", false)), false, "HUD clears the docked banner after undocking")
	await t.step(3)
	t.ok(p.prompt_secondary_text() == "", "undocked prompt no longer offers Undock")
	await _back_to_pilot(t)
