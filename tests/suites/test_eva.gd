extends RefCounted
## EVA / zero-g spacewalk regressions on the real main scene and the real Wren-class Pathfinder:
##  - on foot inside your own ship in space, standing at the exterior airlock hatch shows the
##    "Exit to spacewalk" prompt (and not while landed or aboard a non-owned vessel);
##  - F exits: Character is reparented to Game.world just outside the hatch, hatch opens and stays
##    open, ship controls/velocity are neutralised, interiors hidden, camera follows in EVA zoom;
##  - WASD drifts the Character in world space, the tether clamps distance from the ship centre;
##  - suit O2 drains in vacuum (no refill) and kills safely when empty;
##  - F near the hatch re-enters onto a walkable airlock tile, restores hatch/interior/camera and
##    leaves the player ON_FOOT so walking to the helm and sitting still works;
##  - works on another airlock face/rotation too (custom test skiff, west-facing hatch).

const MAIN_SCENE := "res://src/main.tscn"
const DT := 1.0 / 60.0

var _main: Node = null
var _extra_vessels: Array = []

func run(t: TestCtx) -> void:
	await t.step(1)
	_main = (load(MAIN_SCENE) as PackedScene).instantiate()
	_main.set("forced_mode", "galaxy")
	t.tree.root.add_child(_main)
	await t.step(6)

	await _test_pathfinder_spacewalk_roundtrip(t)
	await _test_eva_death_and_respawn(t)
	await _test_other_hatch_face(t)

	# --- cleanup ---
	t.release_all()
	if t.tree.paused:
		t.tree.paused = false
	if Game.ui != null and is_instance_valid(Game.ui):
		(Game.ui as ScreenManager).close_all()
	if _main != null and is_instance_valid(_main):
		_main.queue_free()
	await t.step(4)

# =============================================================================================
# Helpers
# =============================================================================================

func _player() -> Player:
	return Game.player as Player

func _cam() -> CameraRig:
	return Game.camera as CameraRig

func _world() -> Node2D:
	return Game.world as Node2D

func _back_to_pilot(t: TestCtx) -> void:
	t.release_all()
	if Game.ui != null and is_instance_valid(Game.ui):
		(Game.ui as ScreenManager).close_all()
	var p := _player()
	if p == null or not is_instance_valid(p):
		return
	if p.boarding != null and is_instance_valid(p.boarding) and p.boarding.is_docking():
		p.boarding.abort_dock()
	if p.character != null and is_instance_valid(p.character):
		if p.onfoot != null and is_instance_valid(p.onfoot) and p.onfoot.eva_active:
			# Recover from a failed EVA sub-test: abort state and re-seat remotely.
			p.onfoot._abort_eva()
			p.character.set_vessel(p.vessel, OnFootPlayer.helm_stand_spot(p.vessel.get_interior()) if p.vessel != null and is_instance_valid(p.vessel) and p.vessel.get_interior() != null else Vector2.ZERO)
	if p.state == Player.State.ON_FOOT and p.character != null and is_instance_valid(p.character) and p.character.vessel != null and p.vessel != null and is_instance_valid(p.vessel):
		var inter: ShipInterior = p.vessel.get_interior()
		if inter != null and not OnFootPlayer.find_helm_prop(inter).is_empty():
			p.character.set_vessel(p.vessel, OnFootPlayer.helm_stand_spot(inter))
			p.sit_at_helm()
	if p.state != Player.State.PILOT and p.state != Player.State.DEAD and p.state != Player.State.LANDED:
		if p.character != null and is_instance_valid(p.character) and p.character.vessel != null:
			p.sit_at_helm()
	if p.vessel != null and is_instance_valid(p.vessel) and p.boarding != null and is_instance_valid(p.boarding):
		p.boarding.undock_now(p.vessel)
	await t.step(2)

func _fresh(t: TestCtx) -> Dictionary:
	await _back_to_pilot(t)
	_main.call("new_game", Galaxy.DEFAULT_SEED, 0)
	await t.step(4)
	var p := _player()
	var st: Vessel = Game.system.station_list[0] as Vessel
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

func _enter(t: TestCtx, p: Player) -> Character:
	var ok: bool = p.enter_on_foot()
	await t.step(2)
	if not ok:
		t.ok(false, "enter_on_foot() failed")
	return p.character

func _tap(t: TestCtx, action: String, hold_frames: int = 2) -> void:
	Input.action_press(action)
	await t.step(hold_frames)
	Input.action_release(action)
	await t.step(2)

func _exterior_hatch(inter: ShipInterior) -> Door:
	for dr: Door in inter.doors:
		if dr.kind == "hatch" and dr.tiles.size() > 0 and ((dr.room_b < 0 and dr.room_a >= 0) or (dr.room_a < 0 and dr.room_b >= 0)):
			return dr
	return null

## Walkable, prop-free airlock floor tile right next to the hatch (within interaction reach).
func _hatch_spot_local(inter: ShipInterior, hatch: Door) -> Vector2:
	var inside := hatch.room_a if hatch.room_a >= 0 else hatch.room_b
	var dirs: Array[Vector2i] = [Vector2i(1, 0), Vector2i(0, 1), Vector2i(-1, 0), Vector2i(0, -1)]
	var best := Vector2.INF
	var best_d := INF
	for t_v: Variant in hatch.tiles:
		var t: Vector2i = t_v
		for d: Vector2i in dirs:
			var nb := t + d
			if not inter.is_walkable(nb) or inter.prop_kind_at(nb) != "" or inter.door_at_tile(nb) != null:
				continue
			if inside >= 0 and inter.tile_room_id(nb) != inside:
				continue
			var c := Vector2((float(nb.x) + 0.5) * float(C.ITILE), (float(nb.y) + 0.5) * float(C.ITILE))
			var dd := c.distance_squared_to(hatch.pos)
			if dd < best_d:
				best_d = dd
				best = c
	return best

func _spawn_test_ship(t: TestCtx, design: ShipDesign, xf: Transform2D) -> Vessel:
	await _back_to_pilot(t)
	var p := _player()
	if p.boarding != null and is_instance_valid(p.boarding) and p.boarding.is_docking():
		p.boarding.abort_dock()
	var old_pv: Vessel = p.vessel if (p.vessel != null and is_instance_valid(p.vessel)) else null
	if old_pv != null and p.boarding != null and is_instance_valid(p.boarding):
		p.boarding.detach_and_cleanup(old_pv)
	if old_pv != null or p.state == Player.State.ON_FOOT or (p.character != null and is_instance_valid(p.character)):
		p.set_vessel(null)
	if old_pv != null and is_instance_valid(old_pv) and not old_pv.is_queued_for_deletion():
		old_pv.queue_free()
	for v_v: Variant in _extra_vessels:
		if v_v is Vessel and is_instance_valid(v_v) and not (v_v as Vessel).is_queued_for_deletion():
			(v_v as Vessel).queue_free()
	_extra_vessels.clear()
	if p.onfoot != null and is_instance_valid(p.onfoot):
		p.onfoot.on_respawn()
	await t.step(3)
	var v: Vessel = p.spawn_ship(design, xf.origin, xf.get_rotation())
	v.linear_velocity = Vector2.ZERO
	v.angular_velocity = 0.0
	v.reset_physics_interpolation()
	await t.step(3)
	return v

# =============================================================================================
# 1. Real Pathfinder: prompt, exit, EVA movement/tether/O2/camera, re-entry, sit at helm
# =============================================================================================

func _test_pathfinder_spacewalk_roundtrip(t: TestCtx) -> void:
	print("   -- Pathfinder: airlock hatch prompt, EVA roundtrip --")
	var f := await _fresh(t)
	var p: Player = f["p"]
	var v: Vessel = f["pv"]
	var onfoot: OnFootPlayer = p.onfoot
	t.ok(v != null and v.design != null, "fresh game spawned the Pathfinder")
	if v == null:
		return
	t.eq(v.design.name, "Wren-class Pathfinder", "real Wren-class Pathfinder is the starter ship")
	var inter: ShipInterior = v.get_interior()
	var hatch := _exterior_hatch(inter)
	t.ok(hatch != null, "Pathfinder has an exterior airlock hatch")
	if hatch == null:
		return
	t.eq(hatch.room_b, -1, "exterior hatch opens to space (room_b == -1)")
	t.ok(hatch.room_a >= 0 and inter.rooms.has(hatch.room_a), "exterior hatch leads into an airlock room")
	if hatch.room_a >= 0:
		t.eq(str((inter.rooms[hatch.room_a] as Dictionary).get("type", "")), "airlock", "the room behind the hatch is the airlock")
	t.eq(hatch.open, false, "hatch starts closed while in space")
	t.eq(inter.hatches_enabled, false, "hatches are disabled while in space")

	var ch := await _enter(t, p)
	if ch == null:
		return
	t.eq(p.state, Player.State.ON_FOOT, "on foot inside the Pathfinder")
	t.eq(onfoot.is_eva_outside(), false, "not in EVA before using the hatch")
	# Not standing at the hatch (at helm): no spacewalk prompt.
	t.eq(p.prompt_text().find("spacewalk"), -1, "no spacewalk prompt away from the hatch")

	# Stand at the real airlock hatch: prompt offers the spacewalk.
	var spot := _hatch_spot_local(inter, hatch)
	t.ok(spot.is_finite(), "found a walkable floor tile next to the hatch")
	ch.set_vessel(v, spot)
	await t.step(3)
	t.ok(p.prompt_text().find("Exit to spacewalk") >= 0, "F prompt near the real hatch offers 'Exit to spacewalk' (got '%s')" % p.prompt_text())
	t.ok(p.prompt_text().begins_with("F:"), "prompt shows the interact key F (got '%s')" % p.prompt_text())

	# Landed ships must NOT offer EVA (even if standing near the hatch).
	var fake_planet := Node2D.new()
	fake_planet.name = "FakeLandedPlanet"
	_world().add_child(fake_planet)
	p.set("_landed_planet", fake_planet)
	p.set("_landed_vessel", v)
	await t.step(2)
	t.eq(p.prompt_text().find("spacewalk"), -1, "no EVA prompt while landed on a planet surface (got '%s')" % p.prompt_text())
	p.set("_landed_planet", null)
	p.set("_landed_vessel", null)
	if is_instance_valid(fake_planet):
		fake_planet.queue_free()
	await t.step(2)
	t.ok(p.prompt_text().find("Exit to spacewalk") >= 0, "EVA prompt returns once in space again")

	# A non-owned vessel with an exterior hatch must NOT offer EVA.
	var other := Vessel.new()
	other.name = "OtherPathfinder"
	_world().add_child(other)
	other.setup(ExampleDesigns.pathfinder_ship(), {"team": C.TEAM_PIRATE, "pos": v.global_position + Vector2(600.0, 0.0)})
	_extra_vessels.append(other)
	await t.step(2)
	var other_inter: ShipInterior = other.get_interior()
	var other_hatch := _exterior_hatch(other_inter)
	if other_hatch != null:
		var other_spot := _hatch_spot_local(other_inter, other_hatch)
		ch.set_vessel(other, other_spot)
		await t.step(3)
		t.eq(p.prompt_text().find("spacewalk"), -1, "no EVA prompt aboard a vessel that is not yours (got '%s')" % p.prompt_text())
	# Back to our own hatch for the exit.
	ch.set_vessel(v, spot)
	if is_instance_valid(other):
		other.queue_free()
		_extra_vessels.clear()
	await t.step(3)
	t.ok(p.prompt_text().find("Exit to spacewalk") >= 0, "back at our hatch the EVA prompt is shown again")

	# Give the ship a small drift so we can prove EVA neutralises it.
	v.linear_velocity = Vector2(30.0, -12.0)
	v.angular_velocity = 0.4
	var ship_xf0 := v.global_transform
	# Press F: exit through the hatch to EVA.
	await _tap(t, "interact")
	t.eq(onfoot.eva_active, true, "F at the hatch enters EVA")
	t.eq(onfoot.is_eva_outside(), true, "is_eva_outside() true during EVA")
	t.eq(onfoot.is_surface_outside(), false, "EVA is not confused with the planet surface mode")
	t.eq(p.state, Player.State.ON_FOOT, "Player.state stays ON_FOOT during EVA")
	t.eq(Game.player_mode, C.PM_ON_FOOT, "Game.player_mode stays ON_FOOT during EVA")
	t.eq(onfoot.eva_vessel, v, "EVA remembers the parent vessel")
	t.eq(ch.vessel, null, "Character.vessel is cleared during EVA")
	t.eq(ch.get_parent(), Game.world, "Character is reparented to Game.world during EVA")
	t.eq(ch.visible, true, "EVA Character is visible")
	t.eq(ch.alive, true, "EVA Character is alive")
	# Exit position: just outside the hatch along the exterior normal.
	var outward_w: Vector2 = onfoot.eva_outward_world
	var hatch_w: Vector2 = onfoot.eva_hatch_world_pos()
	var expected_exit := hatch_w + outward_w * OnFootPlayer.EVA_EXIT_OFFSET
	t.lt(ch.world_pos().distance_to(expected_exit), 0.75, "Character exits just outside the hatch (%.2f px from expected)" % ch.world_pos().distance_to(expected_exit))
	t.lt(hatch_w.distance_to(v.to_global(hatch.pos)), 0.5, "hatch world position matches the Pathfinder's hatch")
	var exit_local: Vector2 = v.to_local(ch.world_pos())
	var exit_cell := Vector2i(floori(exit_local.x / float(C.PART)), floori(exit_local.y / float(C.PART)))
	t.eq(v.design.part_at(exit_cell), 0, "exit spot is outside the hull (no hull part at %s)" % str(exit_cell))
	t.ok(exit_cell.y == 7 and exit_local.y > 7.0 * float(C.PART), "ventral hatch exit sits below the Pathfinder's airlock row (local y %.1f cell %s)" % [exit_local.y, str(exit_cell)])
	# Facing aims at the cursor (world mouse); point the aim outward and verify the sprite turns.
	onfoot.set_aim_override_world(ch.world_pos() + outward_w * 40.0)
	await t.step(2)
	t.approx(ch.facing, outward_w.angle(), 0.03, "EVA Character faces its aim direction (outward)")
	onfoot.clear_aim_override()
	# Hatch open and enabled, and held open for the whole spacewalk.
	t.eq(hatch.open, true, "exterior hatch is open while EVA is active")
	t.eq(inter.hatches_enabled, true, "hatches are enabled while EVA is active")
	t.eq(v.interior_visible, false, "cutaway interior is hidden while outside on EVA")
	var ship_pos_after_exit := v.global_position
	await t.step(70)
	t.eq(hatch.open, true, "airlock hatch stays open after the 0.8 s auto-close delay")
	t.lt(v.global_position.distance_to(ship_pos_after_exit), 0.25, "vessel holds still for the whole spacewalk")
	# Ship neutralised and not drifting.
	t.eq((v.control.get("thrust", Vector2.ONE) as Vector2).length(), 0.0, "vessel thrust control neutralised")
	t.approx(float(v.control.get("turn", 1.0)), 0.0, 0.0001, "vessel turn control neutralised")
	t.eq(v.linear_velocity.length(), 0.0, "vessel linear velocity zeroed for the spacewalk")
	t.approx(v.angular_velocity, 0.0, 0.0001, "vessel angular velocity zeroed for the spacewalk")
	t.lt(v.global_position.distance_to(ship_xf0.origin), 2.0, "vessel did not drift away during EVA")
	t.eq(v.freeze, false, "EVA does not alter the vessel freeze state")

	# HUD state helpers.
	var hud := Game.hud as Hud
	if hud != null:
		t.eq(hud.ch_is_eva(onfoot), true, "HUD detects EVA mode")
		t.eq(hud.ch_is_surface(onfoot), false, "HUD does not misreport EVA as planet surface")
		t.eq(onfoot.oxygen <= onfoot.o2_capacity() + 0.01, true, "O2 within capacity during EVA")

	# Camera: follows the EVA character at the wide EVA zoom and recovers its target if dropped.
	var cam := _cam()
	t.ok(cam != null and cam.get_target() == ch, "camera follows the EVA Character")
	if cam != null:
		t.approx(cam.zoom_goal(), CameraRig.EVA_ZOOM, 0.002, "camera zoom goal is the EVA zoom")
		t.ok(CameraRig.EVA_ZOOM < 2.0, "EVA camera zoom is much wider than the 3.2 surface/interior close-up")
		t.eq(cam.is_eva_view(), true, "camera recognises the EVA view")
		t.eq(cam.is_interior_view(), false, "camera does not treat EVA as an interior view")
		# Mouse wheel still nudges the zoom.
		cam.nudge_zoom(1)
		t.gt(cam.zoom_goal(), CameraRig.EVA_ZOOM + 0.02, "mouse wheel zoom-in still works during EVA")
		cam.reset_zoom_nudge()
		t.approx(cam.zoom_goal(), CameraRig.EVA_ZOOM, 0.002, "zoom goal back to EVA zoom after reset")
		# If the target is dropped (e.g. reparent), _ensure_camera_target restores it on the next tick.
		cam.set_target(null)
		await t.step(2)
		t.ok(cam.get_target() == ch, "_ensure_camera_target keeps the camera on the EVA Character")

	# Prompt near the hatch offers re-entry; the exit F press did not instantly re-board.
	t.ok(p.prompt_text().find("Re-enter ship") >= 0, "near the hatch the prompt offers 'Re-enter ship' (got '%s')" % p.prompt_text())
	t.eq(onfoot.eva_active, true, "still outside after the exit key press is released")

	# WASD zero-g movement changes the world position (screen-relative).
	var pos0 := ch.world_pos()
	Input.action_press("move_left")
	await t.step(20)
	Input.action_release("move_left")
	await t.step(2)
	var pos1 := ch.world_pos()
	t.ok(pos1.x < pos0.x - 6.0, "holding A drifts the EVA Character left (dx %.1f)" % (pos1.x - pos0.x))
	t.lt(absf(pos1.y - pos0.y), 6.0, "pure left drift does not wander vertically (dy %.2f)" % (pos1.y - pos0.y))
	Input.action_press("move_right")
	await t.step(20)
	Input.action_release("move_right")
	await t.step(2)
	var pos2 := ch.world_pos()
	t.ok(pos2.x > pos1.x + 6.0, "holding D drifts the EVA Character right (dx %.1f)" % (pos2.x - pos1.x))
	# Auto-brake brings the drift to rest.
	await t.step(30)
	t.lt(onfoot.eva_vel.length(), 2.0, "zero-g drift brakes to a stop without input (vel %.2f)" % onfoot.eva_vel.length())
	# Sprint boost is faster than the normal drift speed.
	Input.action_press("move_up")
	Input.action_press("sprint")
	await t.step(24)
	Input.action_release("sprint")
	Input.action_release("move_up")
	await t.step(2)
	t.ok(onfoot.eva_vel.length() <= OnFootPlayer.EVA_BOOST_SPEED + 1.0, "boost stays within the EVA boost speed")
	t.ok(ch.world_pos().y < pos2.y - 6.0, "holding W drifts the EVA Character up (dy %.1f)" % (ch.world_pos().y - pos2.y))

	# Suit O2 drains in vacuum and never refills while outside.
	onfoot.oxygen = 40.0
	await t.step(60)
	t.approx(onfoot.oxygen, 40.0 - OnFootPlayer.EVA_O2_DRAIN_RATE, 0.15, "suit O2 drains at the EVA rate in vacuum")
	t.lt(onfoot.oxygen, 40.0, "suit O2 does not refill during EVA")

	# Tether: drift outward past the limit and verify the Character is clamped near the ship.
	onfoot.eva_vel = Vector2.ZERO
	var anchor := onfoot.eva_anchor_world()
	var tether_max: float = onfoot._eva_tether
	onfoot._place_character_world(anchor + Vector2(tether_max - 12.0, 0.0))
	await t.step(1)
	Input.action_press("move_right")
	await t.step(70)
	Input.action_release("move_right")
	await t.step(2)
	var tether_d := ch.world_pos().distance_to(onfoot.eva_anchor_world())
	t.ok(tether_d <= tether_max + 0.05, "tether clamps the EVA distance from the ship centre (%.2f <= %.2f)" % [tether_d, tether_max])
	t.ok(tether_d >= tether_max - 6.0, "the Character really reached the tether limit (%.2f px)" % tether_d)
	t.ok(tether_max >= OnFootPlayer.EVA_TETHER_RADIUS - 0.01, "Pathfinder tether is at least the configured radius")

	# Float back to the hatch and re-enter with F.
	onfoot._place_character_world(hatch_w + outward_w * 10.0)
	onfoot.eva_vel = Vector2.ZERO
	await t.step(3)
	t.ok(ch.world_pos().distance_to(hatch_w) <= OnFootPlayer.EVA_REENTRY_RANGE, "Character is within re-entry range of the hatch")
	t.ok(p.prompt_text().find("Re-enter ship") >= 0, "re-entry prompt shown near the hatch (got '%s')" % p.prompt_text())
	await _tap(t, "interact")
	t.eq(onfoot.eva_active, false, "F near the hatch re-enters and clears eva_active")
	t.eq(onfoot.is_eva_outside(), false, "is_eva_outside() false after re-entry")
	t.eq(onfoot.eva_vessel, null, "stored EVA vessel cleared on re-entry")
	t.eq(ch.vessel, v, "Character belongs to the Pathfinder again")
	t.eq(ch.get_parent(), v, "Character is parented under the Pathfinder again")
	t.eq(ch.visible, true, "re-entered Character is visible")
	t.eq(p.state, Player.State.ON_FOOT, "Player.state is ON_FOOT after re-entry")
	t.eq(Game.player_mode, C.PM_ON_FOOT, "Game.player_mode is ON_FOOT after re-entry")
	t.eq(hatch.open, false, "airlock hatch closes on re-entry")
	t.eq(inter.hatches_enabled, false, "hatches return to disabled in space after re-entry")
	t.eq(v.interior_visible, true, "Pathfinder interior visible again after re-entry")
	var rid_after: int = inter.room_at(ch.interior_pos)
	t.eq(rid_after, hatch.room_a, "Character re-enters inside the airlock room")
	var tile_after := Vector2i(floori(ch.interior_pos.x / float(C.ITILE)), floori(ch.interior_pos.y / float(C.ITILE)))
	t.eq(inter.is_walkable(tile_after), true, "re-entry tile is walkable (%s)" % str(tile_after))
	t.eq(inter.prop_kind_at(tile_after), "", "re-entry tile is not inside a prop")
	t.eq(inter.door_at_tile(tile_after), null, "re-entry tile is not a door tile")
	t.ok(ch.interior_pos.distance_to(hatch.pos) < 32.0, "re-entry spot is close to the hatch (%.1f px)" % ch.interior_pos.distance_to(hatch.pos))
	t.ok((inter.occupants as Array).has(ch), "Character is registered as an interior occupant again")
	if cam != null:
		t.ok(cam.get_target() == ch, "camera follows the Character after re-entry")
		t.approx(cam.zoom_goal(), CameraRig.ON_FOOT_ZOOM, 0.002, "camera zoom goal returns to ON_FOOT interior zoom")
		t.eq(cam.is_eva_view(), false, "camera no longer in EVA view")
	# Interior oxygen refill resumes once back in the pressurised airlock.
	var o2_back: float = onfoot.oxygen
	await t.step(30)
	t.gt(onfoot.oxygen, o2_back + 1.0, "suit O2 refills inside the pressurised ship after re-entry")
	# The player can still walk to the helm and sit back down.
	var helm_spot := OnFootPlayer.helm_stand_spot(inter)
	ch.set_vessel(v, helm_spot)
	await t.step(3)
	t.ok(p.prompt_text().find("Sit at helm") >= 0, "at the helm the prompt offers sitting after returning from EVA (got '%s')" % p.prompt_text())
	await _tap(t, "interact")
	t.eq(p.state, Player.State.PILOT, "F at the helm sits back down after returning from EVA")
	t.eq(v.pilot, ch, "vessel.pilot is the Character while seated")
	t.eq(ch.visible, false, "seated Character hidden")
	t.ok(cam != null and cam.get_target() == v, "camera follows the vessel in PILOT again")
	await _back_to_pilot(t)

# =============================================================================================
# 2. Death during EVA is handled by the existing death/respawn flow
# =============================================================================================

func _test_eva_death_and_respawn(t: TestCtx) -> void:
	print("   -- EVA vacuum death and respawn --")
	var f := await _fresh(t)
	var p: Player = f["p"]
	var v: Vessel = f["pv"]
	var onfoot: OnFootPlayer = p.onfoot
	var inter: ShipInterior = v.get_interior()
	var hatch := _exterior_hatch(inter)
	if hatch == null:
		t.ok(false, "Pathfinder hatch missing for death test")
		return
	var ch := await _enter(t, p)
	if ch == null:
		return
	ch.set_vessel(v, _hatch_spot_local(inter, hatch))
	await t.step(3)
	await _tap(t, "interact")
	t.eq(onfoot.eva_active, true, "entered EVA for the death test")
	onfoot.oxygen = 0.0
	ch.hp = 0.4
	await t.step(20)
	t.eq(ch.alive, false, "Character dies when suit O2 is empty in EVA")
	t.eq(p.state, Player.State.DEAD, "Player enters DEAD state on EVA death")
	t.eq(onfoot.eva_active, false, "EVA state is cleared when the Character dies")
	t.eq(p.prompt_text(), "", "no interaction prompt while dead in EVA")
	t.eq(hatch.open, false, "hatch restored/closed when EVA ends by death")
	t.eq(inter.hatches_enabled, false, "hatches disabled again after EVA death")
	# Respawn through the normal flow: must not crash and must land back in PILOT.
	p.respawn()
	await t.step(6)
	t.eq(p.state, Player.State.PILOT, "respawn after EVA death returns to PILOT")
	t.eq(onfoot.eva_active, false, "respawn keeps EVA inactive")
	t.ok(p.vessel != null and is_instance_valid(p.vessel), "respawn spawns a fresh vessel")
	await _back_to_pilot(t)

# =============================================================================================
# 3. Another airlock face/rotation (custom skiff, west-facing hatch) with a rotated vessel
# =============================================================================================

func _test_other_hatch_face(t: TestCtx) -> void:
	print("   -- custom skiff with a west-facing hatch on a rotated hull --")
	var f0 := await _fresh(t)
	var safe_origin: Vector2 = (f0["pv"] as Vessel).global_position
	var d := ShipDesign.new()
	d.name = "EVA Test Skiff"
	d.kind = "ship"
	d.add_part("airlock", Vector2i(0, 0), 2)   # hatch on the west (-X) face
	d.add_part("cockpit", Vector2i(1, 0), 0)   # interior door into a walkable cockpit with helm
	var xf := Transform2D(0.6, safe_origin)
	var v := await _spawn_test_ship(t, d, xf)
	var p := _player()
	var onfoot: OnFootPlayer = p.onfoot
	var inter: ShipInterior = v.get_interior()
	var hatch := _exterior_hatch(inter)
	t.ok(hatch != null, "custom skiff exposes a west-facing exterior hatch")
	if hatch == null:
		return
	var normal_local: Vector2 = onfoot._exterior_normal_local(inter, hatch)
	t.lt(normal_local.distance_to(Vector2(-1.0, 0.0)), 0.01, "west-facing hatch exterior normal points -X (got %s)" % str(normal_local))
	var spot := _hatch_spot_local(inter, hatch)
	t.ok(spot.is_finite(), "custom skiff airlock has a walkable tile by the hatch")
	var ch := await _enter(t, p)
	if ch == null:
		return
	ch.set_vessel(v, spot)
	await t.step(3)
	t.ok(p.prompt_text().find("Exit to spacewalk") >= 0, "prompt shown at the west-facing hatch (got '%s')" % p.prompt_text())
	await _tap(t, "interact")
	t.eq(onfoot.eva_active, true, "exits through the west-facing hatch")
	var expected_out_local := hatch.pos + normal_local * OnFootPlayer.EVA_EXIT_OFFSET
	var expected_out_w: Vector2 = v.to_global(expected_out_local)
	t.lt(ch.world_pos().distance_to(expected_out_w), 0.75, "west-hatch exit sits 22 px outward along -X")
	var exit_local: Vector2 = v.to_local(ch.world_pos())
	var exit_cell := Vector2i(floori(exit_local.x / float(C.PART)), floori(exit_local.y / float(C.PART)))
	t.eq(v.design.part_at(exit_cell), 0, "west-hatch exit cell is outside the hull (%s)" % str(exit_cell))
	t.ok(exit_local.x < 0.0, "west-hatch exit has negative local x (%.1f)" % exit_local.x)
	t.eq(hatch.open, true, "west hatch open during EVA")
	t.eq(v.linear_velocity.length(), 0.0, "custom skiff held still during EVA")
	t.ok(_cam() != null and _cam().get_target() == ch, "camera follows Character on rotated hull")
	t.approx(_cam().zoom_goal(), CameraRig.EVA_ZOOM, 0.002, "EVA zoom on rotated hull")
	# Re-enter at the hatch.
	onfoot._place_character_world(expected_out_w + normal_local.rotated(xf.get_rotation()) * 6.0)
	onfoot.eva_vel = Vector2.ZERO
	await t.step(3)
	t.ok(p.prompt_text().find("Re-enter ship") >= 0, "re-entry prompt at the west hatch (got '%s')" % p.prompt_text())
	await _tap(t, "interact")
	t.eq(onfoot.eva_active, false, "re-enters through the west-facing hatch")
	t.eq(ch.vessel, v, "Character back inside the custom skiff")
	t.eq(p.state, Player.State.ON_FOOT, "ON_FOOT after west-hatch re-entry")
	var tile_after := Vector2i(floori(ch.interior_pos.x / float(C.ITILE)), floori(ch.interior_pos.y / float(C.ITILE)))
	t.eq(inter.is_walkable(tile_after), true, "west-hatch re-entry tile is walkable (%s)" % str(tile_after))
	t.eq(inter.tile_room_id(tile_after), hatch.room_a, "west-hatch re-entry lands in the airlock room")
	t.eq(hatch.open, false, "west hatch closed on re-entry")
	t.eq(v.interior_visible, true, "custom skiff interior visible after re-entry")
	await _back_to_pilot(t)
	await _fresh(t)
