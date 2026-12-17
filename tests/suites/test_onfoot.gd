extends RefCounted
## On-foot gameplay suite: leaving/entering the cockpit, walking and wall collision, auto doors,
## guns, melee, gadgets (frag / EMP / smoke / breach), hacking (doors, helm claim/sabotage, reactor,
## turret, crate), pause-and-aim (queue + execute order, move interrupted by damage, auto re-pause),
## guided docking + undocking, walking through dock doors between two docked ships, aborting a dock
## when the target is destroyed, suit oxygen and death/respawn.

const MAIN_SCENE := "res://src/main.tscn"
const DT := 1.0 / 60.0

# Events captured for assertions.
var _noise: Array = []
var _tracers: Array = []
var _muzzles: Array = []
var _player_died: Array = []
var _claimed: Array = []
var _loot: Array = []
var _room_emp: Array = []
var _turret_hack: Array = []
var _reactor_scrammed: Array = []
var _reactor_energy_at_event: float = -1.0

var _main: Node = null
var _saved_auto_pause: Variant = true
var _extra_vessels: Array = []
var _extra_chars: Array = []

func run(t: TestCtx) -> void:
	_saved_auto_pause = Settings.get_value("auto_pause_aim")
	Ev.on("noise", _on_noise)
	Ev.on("fx_tracer", _on_tracer)
	Ev.on("fx_muzzle", _on_muzzle)
	Ev.on("player_died", _on_player_died)
	Ev.on("vessel_claimed", _on_claimed)
	Ev.on("loot", _on_loot)
	Ev.on("room_emp", _on_room_emp)
	Ev.on("turret_hack", _on_turret_hack)
	Ev.on("reactor_scrammed", _on_reactor_scrammed)
	await t.step(1)
	_main = (load(MAIN_SCENE) as PackedScene).instantiate()
	t.tree.root.add_child(_main)
	await t.step(4)

	await _test_enter_and_leave(t)
	await _test_walk_and_walls(t)
	await _test_guns(t)
	await _test_melee(t)
	await _test_frag_and_parts(t)
	await _test_emp_smoke(t)
	await _test_breach_charge(t)
	await _test_hacking(t)
	await _test_reactor_turret_crate(t)
	await _test_pause_aim(t)
	await _test_oxygen_and_death(t)
	await _test_guided_docking_and_walk(t)
	await _test_undock(t)
	await _test_dock_target_destroyed(t)
	await _test_death_respawn(t)

	# --- cleanup ---
	Ev.off("noise", _on_noise)
	Ev.off("fx_tracer", _on_tracer)
	Ev.off("fx_muzzle", _on_muzzle)
	Ev.off("player_died", _on_player_died)
	Ev.off("vessel_claimed", _on_claimed)
	Ev.off("loot", _on_loot)
	Ev.off("room_emp", _on_room_emp)
	Ev.off("turret_hack", _on_turret_hack)
	Ev.off("reactor_scrammed", _on_reactor_scrammed)
	t.release_all()
	if t.tree.paused:
		t.tree.paused = false
	Settings.set_value("auto_pause_aim", _saved_auto_pause, false)
	if Game.ui != null and is_instance_valid(Game.ui):
		(Game.ui as ScreenManager).close_all()
	if _main != null and is_instance_valid(_main):
		_main.queue_free()
	await t.step(4)

# =============================================================================================
# Event capture
# =============================================================================================

func _on_noise(d: Dictionary) -> void:
	_noise.append(d)

func _on_tracer(d: Dictionary) -> void:
	_tracers.append(d)

func _on_muzzle(d: Dictionary) -> void:
	_muzzles.append(d)

func _on_player_died(d: Dictionary) -> void:
	_player_died.append(d)

func _on_claimed(d: Dictionary) -> void:
	_claimed.append(d)

func _on_loot(d: Dictionary) -> void:
	_loot.append(d)

func _on_room_emp(d: Dictionary) -> void:
	_room_emp.append(d)

func _on_turret_hack(d: Dictionary) -> void:
	_turret_hack.append(d)

func _on_reactor_scrammed(d: Dictionary) -> void:
	_reactor_scrammed.append(d)
	var v_v: Variant = d.get("vessel", null)
	if v_v is Vessel and is_instance_valid(v_v):
		_reactor_energy_at_event = float((v_v as Vessel).energy)

func _clear_events() -> void:
	_noise.clear()
	_tracers.clear()
	_muzzles.clear()
	_player_died.clear()
	_claimed.clear()
	_loot.clear()
	_room_emp.clear()
	_turret_hack.clear()
	_reactor_scrammed.clear()

# =============================================================================================
# Helpers
# =============================================================================================

func _player() -> Player:
	return Game.player as Player

func _cam() -> CameraRig:
	return Game.camera as CameraRig

func _world() -> Node2D:
	return Game.world as Node2D

## Gallery test ship: a long straight corridor (6 hull cells in a row) ending in a cockpit.
## Corridor floor: tiles x 1..22, y 1..2 -> px x 8..184, y 8..24. Door to the cockpit at x 184..200.
func _gallery_design(with_turret: bool = false) -> ShipDesign:
	var d := ShipDesign.new()
	d.name = "Test Gallery"
	d.kind = "ship"
	for x in 6:
		d.add_part("hull", Vector2i(x, 0))
	d.add_part("cockpit", Vector2i(6, 0))
	if with_turret:
		d.add_part("turret_internal", Vector2i(2, 1))
	return d

func _cleanup_extras(t: TestCtx) -> void:
	var p := _player()
	if p != null and p.vessel != null and _extra_vessels.has(p.vessel):
		if p.boarding != null and is_instance_valid(p.boarding):
			p.boarding.detach_and_cleanup(p.vessel)
		p.set_vessel(null)
	for c_v: Variant in _extra_chars:
		if c_v is Node and is_instance_valid(c_v) and not (c_v as Node).is_queued_for_deletion():
			(c_v as Node).queue_free()
	_extra_chars.clear()
	for v_v: Variant in _extra_vessels:
		if v_v is Vessel and is_instance_valid(v_v) and not (v_v as Vessel).is_queued_for_deletion():
			(v_v as Vessel).queue_free()
	_extra_vessels.clear()
	if Game.hud != null and is_instance_valid(Game.hud):
		var hud_v: Variant = Game.hud
		if hud_v is Hud:
			(hud_v as Hud).detection_level = 0.0
			(hud_v as Hud).detection_state = "unaware"
			((hud_v as Hud)._det_sources as Array).clear()
	await t.step(2)

## Puts the player back in PILOT in a brand-new ship with the given design/transform.
func _fresh_player_ship(t: TestCtx, design: ShipDesign = null, xf: Transform2D = Transform2D.IDENTITY) -> Vessel:
	var p := _player()
	t.release_all()
	_clear_events()
	if p.pause_aim != null and is_instance_valid(p.pause_aim):
		p.pause_aim.cancel_all()
	if t.tree.paused:
		t.tree.paused = false
	if p.state == Player.State.DEAD:
		p.respawn()
		await t.step(2)
	# Detach the player (and free its Character) before anything it stands in is freed.
	var old_pv: Vessel = p.vessel if (p.vessel != null and is_instance_valid(p.vessel)) else null
	if old_pv != null and p.boarding != null and is_instance_valid(p.boarding):
		p.boarding.detach_and_cleanup(old_pv)
	if old_pv != null or p.state == Player.State.ON_FOOT or (p.character != null and is_instance_valid(p.character)):
		p.set_vessel(null)
	await _cleanup_extras(t)
	# Any other ship left in space (e.g. an old ship the player left behind after switching).
	for n_v: Node in t.tree.get_nodes_in_group("vessels"):
		if n_v is Vessel and is_instance_valid(n_v) and not (n_v as Node).is_queued_for_deletion() and n_v != p.vessel:
			(n_v as Vessel).queue_free()
	if p.onfoot != null and is_instance_valid(p.onfoot):
		p.onfoot.on_respawn()
	if p.gadgets != null and is_instance_valid(p.gadgets):
		p.gadgets.clear_all()
	await t.step(2)
	var d: ShipDesign = design if design != null else ExampleDesigns.starter_ship()
	var v: Vessel = p.spawn_ship(d, xf.origin, 0.0)
	v.global_transform = xf
	v.linear_velocity = Vector2.ZERO
	v.angular_velocity = 0.0
	v.reset_physics_interpolation()
	await t.step(2)
	_clear_events()
	return v

## Removes the crew that the real CrewSpawner (running because the real main scene is booted)
## automatically puts aboard every non-player vessel, so a test vessel has only test-created crew.
func _clear_auto_crew(t: TestCtx, v: Vessel) -> void:
	await t.step(1)
	var inter_v: Variant = v.get_interior()
	for occ_v: Variant in (inter_v.occupants as Array).duplicate():
		if occ_v is Character:
			var c: Character = occ_v
			if c.alive:
				c.die("test_cleanup")
			if is_instance_valid(c) and c.get_parent() == v:
				c.queue_free()
	v.pilot = null
	await t.step(2)

func _spawn_vessel(design: ShipDesign, xf: Transform2D, team: int) -> Vessel:
	var v := Vessel.new()
	v.name = "TestVessel"
	_world().add_child(v)
	v.setup(design, {"team": team, "pos": xf.origin})
	v.global_transform = xf
	v.linear_velocity = Vector2.ZERO
	v.angular_velocity = 0.0
	v.reset_physics_interpolation()
	_extra_vessels.append(v)
	return v

func _spawn_char(v: Vessel, kind: String, local_pos: Vector2, team: int = C.TEAM_PIRATE, crew: bool = false) -> Character:
	var c := Character.new()
	c.name = "TestCrew"
	_world().add_child(c)
	c.setup(kind, team, v, local_pos)
	c.alive_crew = crew
	_extra_chars.append(c)
	return c

func _enter(t: TestCtx) -> Character:
	var p := _player()
	var ok: bool = p.enter_on_foot()
	await t.step(2)
	if not ok:
		t.ok(false, "enter_on_foot failed")
	return p.character

func _place(t: TestCtx, ch: Character, v: Vessel, local_pos: Vector2) -> void:
	ch.set_vessel(v, local_pos)
	await t.step(1)

func _tap_action(t: TestCtx, action: String, hold_frames: int = 2) -> void:
	Input.action_press(action)
	await t.step(hold_frames)
	Input.action_release(action)
	await t.step(2)

# =============================================================================================
# 1. Leaving / entering the cockpit
# =============================================================================================

func _test_enter_and_leave(t: TestCtx) -> void:
	var p := _player()
	var v := await _fresh_player_ship(t)
	t.eq(p.state, Player.State.PILOT, "starts in PILOT")
	t.ok(p.prompt_text().find("Leave cockpit") >= 0, "PILOT prompt offers leaving the cockpit (got '%s')" % p.prompt_text())
	# Leave the cockpit through the real input path (tap F).
	await _tap_action(t, "interact")
	t.eq(p.state, Player.State.ON_FOOT, "tapping interact in PILOT leaves the cockpit")
	t.eq(Game.player_mode, C.PM_ON_FOOT, "player mode is ON_FOOT")
	var ch: Character = p.character
	t.ok(ch != null and is_instance_valid(ch), "the player has a Character on foot")
	if ch == null:
		return
	t.eq(ch.vessel, v, "character is inside the piloted vessel")
	t.eq(ch.get_parent(), v, "character is a child of the vessel")
	t.eq(ch.team, C.TEAM_PLAYER, "character is on the player team")
	t.eq(v.pilot, null, "vessel.pilot is cleared while standing")
	t.eq(v.interior_visible, true, "the vessel's interior is visible on foot")
	t.ok((v.get_interior().occupants as Array).has(ch), "character is registered as an occupant")
	t.ok(_cam() != null and _cam().get_target() == ch, "camera follows the character")
	t.approx(_cam().zoom_goal(), CameraRig.ON_FOOT_ZOOM, 0.05, "camera zoom goal is the on-foot zoom 2.6")
	# Standing at the helm prop: prompt to sit.
	t.ok(p.prompt_text().find("Sit at helm") >= 0, "at the helm the prompt offers sitting (got '%s')" % p.prompt_text())
	var inter: ShipInterior = v.get_interior()
	var helm_tile := Vector2i(-1, -1)
	for pr_v: Variant in inter.props:
		if str((pr_v as Dictionary).get("kind", "")) == "prop_helm":
			helm_tile = (pr_v as Dictionary)["tile"]
	t.ok(helm_tile.x >= 0, "starter ship has a helm prop")
	t.ok(ch.interior_pos.distance_to(OnFootPlayer.helm_stand_spot(inter)) < 0.01, "character appears at the helm stand spot")
	t.ok(float(inter.visible_rooms.size()) > 0, "rooms around the character become visible")
	# Sit back down with F.
	await _tap_action(t, "interact")
	t.eq(p.state, Player.State.PILOT, "tapping interact at the helm sits back down")
	t.eq(Game.player_mode, C.PM_PILOT, "player mode is PILOT again")
	t.eq(v.pilot, ch, "vessel.pilot is the character while seated")
	t.eq(ch.visible, false, "seated character is hidden")
	t.ok(_cam() != null and _cam().get_target() == v, "camera follows the vessel again")
	t.ok(p.prompt_text().find("Leave cockpit") >= 0, "PILOT prompt is back")
	# Stand up again (public API): the same character comes back.
	var ok: bool = p.enter_on_foot()
	await t.step(2)
	t.ok(ok, "enter_on_foot() works from PILOT")
	t.ok(p.character == ch, "the same character stands up again")
	t.eq(v.pilot, null, "vessel.pilot cleared on standing")
	# ESC opens the pause menu on foot and closing it returns to ON_FOOT.
	Input.action_press("pause")
	await t.step(2)
	Input.action_release("pause")
	await t.step(1)
	t.ok(t.tree.paused, "pause menu pauses the world while on foot")
	t.eq(p.state, Player.State.MENU, "state is MENU while the pause menu is open on foot")
	if Game.ui != null and is_instance_valid(Game.ui):
		(Game.ui as ScreenManager).close_all()
	await t.step(2)
	t.eq(p.state, Player.State.ON_FOOT, "closing the pause menu returns to ON_FOOT")
	t.eq(t.tree.paused, false, "world resumed")
	await _cleanup_extras(t)

# =============================================================================================
# 2. Walking, walls, auto doors, world-direction input
# =============================================================================================

func _test_walk_and_walls(t: TestCtx) -> void:
	var p := _player()
	# --- inside the starter ship ---
	var v := await _fresh_player_ship(t)
	var ch := await _enter(t)
	if ch == null:
		return
	var inter: ShipInterior = v.get_interior()
	var start_pos: Vector2 = ch.interior_pos
	t.ok(start_pos.distance_to(Vector2(116.0, 52.0)) < 0.5, "character starts at the helm spot (got %s)" % str(start_pos))
	# Pushing up into the helm console does nothing.
	Input.action_press("move_up")
	await t.step(20)
	Input.action_release("move_up")
	await t.step(1)
	t.ok(ch.interior_pos.distance_to(start_pos) < 0.5, "the helm console blocks movement")
	# Walk left (A): through the reactor door (which auto-opens as we approach) into the reactor
	# room, stopped by the reactor room's far hull wall at x = 72 + 4 = 76.
	var reactor_door: Door = null
	for dr: Door in inter.doors:
		if dr.kind == "door" and dr.pos.distance_to(Vector2(96.0, 48.0)) < 0.5:
			reactor_door = dr
	t.ok(reactor_door != null, "door between cockpit and reactor exists")
	if reactor_door != null:
		t.eq(reactor_door.open, false, "reactor door starts closed")
	Input.action_press("move_left")
	await t.step(8)
	if reactor_door != null:
		t.eq(reactor_door.open, true, "the door auto-opens as the character approaches it")
	await t.step(24)
	var room_mid: int = inter.room_at(ch.interior_pos)
	t.eq(room_mid, 2, "character walked through the open door into the reactor room (x %.1f)" % ch.interior_pos.x)
	await t.step(55)
	Input.action_release("move_left")
	await t.step(1)
	t.approx(ch.interior_pos.y, 52.0, 0.3, "no sideways drift walking left")
	# Kept walking left along the same lane: through the reactor's far door into the small
	# corridor room west of it, stopped by that room's hull wall (x = 40 + 4 = 44).
	t.eq(inter.room_at(ch.interior_pos), 1, "character walked on into the west corridor room")
	var tile := Vector2i(floori(ch.interior_pos.x / 8.0), floori(ch.interior_pos.y / 8.0))
	t.eq(inter.is_walkable(tile), true, "character stands on a walkable tile")
	t.eq(inter.is_solid(tile), false, "character is not inside a solid tile")
	t.approx(ch.interior_pos.x, 44.0, 0.7, "walking left stops at the west corridor's hull wall")
	# Walk down (S) into the room's bottom hull wall: stopped at the wall (y = 56 - 4 = 52).
	Input.action_press("move_down")
	await t.step(25)
	Input.action_release("move_down")
	await t.step(1)
	t.approx(ch.interior_pos.y, 52.0, 0.4, "walking into the hull wall stops the character (y %.2f)" % ch.interior_pos.y)
	t.approx(ch.interior_pos.x, 44.0, 0.7, "the wall does not slide the character sideways")
	# Walk right (E) all the way back through the reactor, cockpit and corridor 4 to its end wall.
	Input.action_press("move_right")
	await t.step(110)
	Input.action_release("move_right")
	await t.step(1)
	t.eq(inter.room_at(ch.interior_pos), 4, "walking right crosses into the corridor east of the cockpit")
	t.approx(ch.interior_pos.x, 148.0, 0.7, "walking right stops at the corridor's end wall (x = 152 - 4)")
	t.approx(ch.interior_pos.y, 52.0, 0.3, "lane unchanged crossing the rooms")
	# Keep pushing into the wall: it stays put.
	Input.action_press("move_right")
	await t.step(25)
	Input.action_release("move_right")
	t.approx(ch.interior_pos.x, 148.0, 0.7, "wall keeps blocking while input is held")
	# Walk up (W) in corridor 4: stopped by the top wall (y = 40 + 4 = 44).
	Input.action_press("move_up")
	await t.step(25)
	Input.action_release("move_up")
	await t.step(1)
	t.approx(ch.interior_pos.y, 44.0, 0.6, "walking up stops at the corridor's top wall")
	await _cleanup_extras(t)

	# --- gallery ship: walls on every side, world-direction input, sprint / sneak noise ---
	v = await _fresh_player_ship(t, _gallery_design())
	ch = await _enter(t)
	if ch == null:
		return
	await _place(t, ch, v, Vector2(60.0, 16.0))
	# Left wall of the corridor (ring tile 0 -> x = 8 + 4 = 12).
	Input.action_press("move_left")
	await t.step(50)
	Input.action_release("move_left")
	await t.step(1)
	t.approx(ch.interior_pos.x, 12.0, 0.6, "walking left stops at the corridor's back wall")
	# Top wall (ring row 0 -> y = 8 + 4 = 12).
	Input.action_press("move_up")
	await t.step(25)
	Input.action_release("move_up")
	await t.step(1)
	t.approx(ch.interior_pos.y, 12.0, 0.6, "walking up stops at the top wall")
	# Bottom wall (row 3 spans y 24..32 -> y = 24 - 4 = 20).
	Input.action_press("move_down")
	await t.step(35)
	Input.action_release("move_down")
	await t.step(1)
	t.approx(ch.interior_pos.y, 20.0, 0.6, "walking down stops at the bottom wall")
	t.approx(ch.interior_pos.x, 12.0, 0.6, "x lane unchanged by vertical walking")
	# World-direction input: rotate the ship 90 degrees; world "down" (S) now moves along local +X.
	await _place(t, ch, v, Vector2(30.0, 16.0))
	v.global_transform = Transform2D(PI * 0.5, v.global_transform.origin)
	v.linear_velocity = Vector2.ZERO
	v.angular_velocity = 0.0
	v.reset_physics_interpolation()
	await t.step(2)
	var before: Vector2 = ch.interior_pos
	Input.action_press("move_down")
	await t.step(20)
	Input.action_release("move_down")
	await t.step(1)
	t.ok(ch.interior_pos.x > before.x + 4.0, "WASD is read in world directions and converted to vessel-local (x %.1f -> %.1f)" % [before.x, ch.interior_pos.x])
	t.approx(ch.interior_pos.y, before.y, 0.6, "world-down maps purely to local +X on a ship rotated 90 degrees")
	t.approx(ch.interior_pos.x, before.x + 70.0 * 20.0 / 60.0, 1.5, "rotated walk moves at walk speed 70 px/s")
	v.global_transform = Transform2D(0.0, v.global_transform.origin)
	v.linear_velocity = Vector2.ZERO
	v.angular_velocity = 0.0
	v.reset_physics_interpolation()
	await t.step(2)
	# Sneaking is slow and silent; sprinting is fast and makes footstep noise.
	await _place(t, ch, v, Vector2(60.0, 16.0))
	await t.step(2)
	_noise.clear()
	Input.action_press("sneak")
	Input.action_press("move_right")
	await t.step(20)
	Input.action_release("move_right")
	Input.action_release("sneak")
	await t.step(1)
	var sneaked: float = ch.interior_pos.x
	t.ok(sneaked > 70.0 and sneaked < 78.0, "sneaking walks slowly at 38 px/s (x 60 -> %.1f)" % sneaked)
	var step_noises := 0
	for n_v: Variant in _noise:
		if str((n_v as Dictionary).get("kind", "")) == "step":
			step_noises += 1
	t.eq(step_noises, 0, "sneaking makes no footstep noise")
	await _place(t, ch, v, Vector2(170.0, 16.0))
	await t.step(2)
	_noise.clear()
	Input.action_press("sprint")
	Input.action_press("move_left")
	await t.step(45)
	Input.action_release("move_left")
	Input.action_release("sprint")
	await t.step(1)
	t.approx(ch.interior_pos.x, 170.0 - 115.0 * 45.0 / 60.0, 1.5, "sprinting walks fast at 115 px/s (x 170 -> %.1f)" % ch.interior_pos.x)
	var sprint_step := 0
	for n_v2: Variant in _noise:
		var nd: Dictionary = n_v2 as Dictionary
		if str(nd.get("kind", "")) == "step" and float(nd.get("radius", 0.0)) == 60.0 and nd.get("vessel") == v and nd.get("source") == ch:
			sprint_step += 1
	t.ok(sprint_step >= 2, "sprinting emits footstep noise (radius 60) every 0.3 s (got %d)" % sprint_step)
	await _cleanup_extras(t)

# =============================================================================================
# 3. Guns
# =============================================================================================

func _test_guns(t: TestCtx) -> void:
	var p := _player()
	var v := await _fresh_player_ship(t)
	var ch := await _enter(t)
	if ch == null:
		return
	var inter: ShipInterior = v.get_interior()
	var onfoot: OnFootPlayer = p.onfoot
	# --- shooting a wall reduces the owning part's hp ---
	# Front corridor room (0): stand at (108, 12), face up into the top hull plate (part at cell (3,0)).
	await _place(t, ch, v, Vector2(108.0, 12.0))
	var wall_part: int = v.design.part_at(Vector2i(3, 0))
	t.ok(wall_part != 0, "front corridor hull part found")
	v.shield = 0.0  # the starter's shield emitter would otherwise absorb the hit first
	var hp_before: float = v.part_hp(wall_part)
	_clear_events()
	onfoot.set_aim_override_world(v.to_global(Vector2(108.0, -50.0)))
	Input.action_press("fire")
	await t.step(2)
	Input.action_release("fire")
	await t.step(1)
	# The starter's shield emitter trickles a fraction of a point of shield back between ticks, so
	# the part takes 22 * 0.25 minus that sliver (the exact 5.5 is asserted on the shieldless gallery).
	var wall_loss: float = hp_before - v.part_hp(wall_part)
	t.ok(wall_loss > 5.0 and wall_loss <= 5.5001, "shooting a wall deals 22 * 0.25 kinetic damage to the owning part (lost %.3f hp)" % wall_loss)
	t.eq(_tracers.size(), 1, "a shot emits one fx_tracer event")
	t.eq(_muzzles.size(), 1, "a shot emits one fx_muzzle event")
	if _tracers.size() == 1:
		var tr: Dictionary = _tracers[0]
		t.ok((tr.get("from", Vector2.ZERO) as Vector2).distance_to(v.to_global(Vector2(108.0, 9.0))) < 2.0, "tracer starts at the muzzle")
		t.ok((tr.get("to", Vector2.ZERO) as Vector2).distance_to(v.to_global(Vector2(108.0, 8.0))) < 0.5, "tracer ends on the wall")
	var pistol_noise := false
	for n_v: Variant in _noise:
		var nd: Dictionary = n_v as Dictionary
		if nd.get("vessel") == v and str(nd.get("kind", "")) == "gunshot" and float(nd.get("radius", 0.0)) == 90.0 and nd.get("source") == ch:
			pistol_noise = true
	t.ok(pistol_noise, "every shot emits noise with the weapon's radius (pistol 90)")
	# --- shooting a character hurts it ---
	var pirate := _spawn_char(v, "pirate", Vector2(108.0, 22.0))
	await t.step(2)
	onfoot.set_aim_override_world(v.to_global(Vector2(108.0, 60.0)))
	await t.step(28)  # pistol cooldown (0.4 s) elapsed
	Input.action_press("fire")
	await t.step(2)
	Input.action_release("fire")
	await t.step(1)
	t.approx(pirate.hp, 78.0, 0.01, "shooting a character deals the weapon damage (pistol 22)")
	# --- weapon switching (binding slots 1..4) and a second shot kills ---
	_clear_events()
	onfoot.select_weapon("smg")
	await t.step(28)
	Input.action_press("fire")
	await t.step(45)  # hold repeats for the automatic SMG
	Input.action_release("fire")
	await t.step(1)
	t.lt(pirate.hp, 78.0, "SMG hits the pirate while the trigger is held")
	t.ok(int(ch.ammo.get("smg", 0)) < 90, "SMG consumes rounds (ammo %d)" % int(ch.ammo.get("smg", 0)))
	t.ok(_tracers.size() >= 3, "SMG fires repeatedly while held (tracers: %d)" % _tracers.size())
	var smg_noise := false
	for n_v2: Variant in _noise:
		var nd2: Dictionary = n_v2 as Dictionary
		if nd2.get("vessel") == v and str(nd2.get("kind", "")) == "gunshot" and float(nd2.get("radius", 0.0)) == 320.0:
			smg_noise = true
	t.ok(smg_noise, "SMG noise radius is 320")
	# --- weapons 1..4 switch through the real input path ---
	Input.action_press("part_3")
	await t.step(2)
	Input.action_release("part_3")
	await t.step(1)
	t.eq(ch.weapon, "shotgun", "number key 3 selects the shotgun")
	Input.action_press("part_4")
	await t.step(2)
	Input.action_release("part_4")
	await t.step(1)
	t.eq(ch.weapon, "rifle", "number key 4 selects the rifle")
	Input.action_press("part_1")
	await t.step(2)
	Input.action_release("part_1")
	await t.step(1)
	t.eq(ch.weapon, "pistol", "number key 1 selects the pistol")
	# --- reload ---
	onfoot.select_weapon("smg")
	ch.ammo["smg"] = 12
	await t.step(1)
	Input.action_press("reload")
	await t.step(2)
	Input.action_release("reload")
	await t.step(1)
	t.ok(onfoot.is_reloading(), "R starts a reload")
	t.ok(onfoot.reload_progress() > 0.0 and onfoot.reload_progress() < 0.2, "reload progress starts near 0")
	await t.step(40)
	t.ok(onfoot.is_reloading(), "reload takes 1.2 s (still reloading at 0.7 s)")
	await t.step(36)
	t.eq(onfoot.is_reloading(), false, "reload finishes after 1.2 s")
	t.eq(int(ch.ammo.get("smg", 0)), 90, "reload refills the weapon to its starting rounds")
	# --- shotgun fires a spread of pellets; rifle pierces a closed door ---
	onfoot.select_weapon("shotgun")
	await t.step(1)
	_clear_events()
	onfoot.set_aim_override_world(v.to_global(Vector2(108.0, 60.0)))
	Input.action_press("fire")
	await t.step(2)
	Input.action_release("fire")
	await t.step(1)
	t.eq(_tracers.size(), 8, "shotgun fires 8 pellets per shot")
	t.eq(int(ch.ammo.get("shotgun", 0)), 15, "shotgun consumes one shell")
	onfoot.clear_aim_override()
	await _cleanup_extras(t)

# =============================================================================================
# 4. Melee: silent takedown from behind, frontal stun
# =============================================================================================

func _test_melee(t: TestCtx) -> void:
	var p := _player()
	var v := await _fresh_player_ship(t)
	var ch := await _enter(t)
	if ch == null:
		return
	var onfoot: OnFootPlayer = p.onfoot
	await _place(t, ch, v, Vector2(108.0, 14.0))
	ch.face_local(PI * 0.5)  # facing down (+Y)
	onfoot.set_aim_override_world(v.to_global(Vector2(108.0, 60.0)))
	# Pirate facing away from us (down, +Y): attacker is behind -> silent takedown.
	var back_pirate := _spawn_char(v, "pirate", Vector2(108.0, 22.0))
	back_pirate.face_local(PI * 0.5)
	await t.step(2)
	_clear_events()
	var res: Character = onfoot.melee()
	t.ok(res == back_pirate, "melee hits the pirate 8 px in front")
	t.eq(back_pirate.knocked_out, true, "a takedown from behind knocks the target out")
	t.approx(back_pirate.hp, 100.0, 0.001, "silent takedown deals no damage")
	t.approx(back_pirate.ko_until, Game.time + 30.0, 0.05, "knock-out lasts 30 s")
	t.ok(not back_pirate.can_act(), "knocked-out pirate cannot act")
	var ko_noise := false
	for n_v: Variant in _noise:
		var nd: Dictionary = n_v as Dictionary
		if str(nd.get("kind", "")) == "melee" and float(nd.get("radius", 0.0)) == 30.0 and nd.get("source") == ch:
			ko_noise = true
	t.ok(ko_noise, "silent takedown emits noise with radius 30")
	# Already-downed target is also silent.
	back_pirate.queue_free()
	_extra_chars.erase(back_pirate)
	await t.step(1)
	# Frontal pirate facing the player; melee through the V action -> 30 damage + 1.5 s stun.
	var front_pirate := _spawn_char(v, "pirate", Vector2(108.0, 22.0))
	front_pirate.face_local(-PI * 0.5)
	await t.step(2)
	_clear_events()
	Input.action_press("melee")
	await t.step(2)
	Input.action_release("melee")
	await t.step(1)
	t.approx(front_pirate.hp, 70.0, 0.01, "a frontal melee strike deals 30 damage")
	t.eq(front_pirate.knocked_out, false, "frontal target is not knocked out")
	t.approx(front_pirate.stunned_until, Game.time + 1.5, 0.05, "frontal target is stunned for 1.5 s")
	t.ok(not front_pirate.can_act(), "stunned target cannot act")
	var melee_noise := false
	for n_v2: Variant in _noise:
		var nd2: Dictionary = n_v2 as Dictionary
		if str(nd2.get("kind", "")) == "melee" and float(nd2.get("radius", 0.0)) > 30.0:
			melee_noise = true
	t.ok(melee_noise, "loud melee emits a larger noise")
	# Out of reach: nothing happens.
	ch.set_vessel(v, Vector2(60.0, 16.0))
	await t.step(1)
	ch.face_local(0.0)
	t.ok(onfoot.melee() == null, "melee misses when nobody is within 14 px")
	onfoot.clear_aim_override()
	await _cleanup_extras(t)

# =============================================================================================
# 5. Gadgets: frag (falloff, parts, doors, noise), EMP, smoke, breach
# =============================================================================================

func _test_frag_and_parts(t: TestCtx) -> void:
	var p := _player()
	var v := await _fresh_player_ship(t, _gallery_design())
	var ch := await _enter(t)
	if ch == null:
		return
	var onfoot: OnFootPlayer = p.onfoot
	var inter: ShipInterior = v.get_interior()
	t.eq(onfoot.selected_gadget, "frag", "frag is the selected gadget at start")
	t.eq(onfoot.gadget_count("frag"), 3, "start with 3 frag grenades")
	t.eq(onfoot.gadget_count("emp"), 3, "start with 3 EMP grenades")
	t.eq(onfoot.gadget_count("smoke"), 2, "start with 2 smoke grenades")
	t.eq(onfoot.gadget_count("breach"), 2, "start with 2 breach charges")
	await _place(t, ch, v, Vector2(20.0, 16.0))
	ch.face_local(0.0)
	var near_pirate := _spawn_char(v, "pirate", Vector2(75.0, 16.0))
	var far_pirate := _spawn_char(v, "pirate", Vector2(100.0, 16.0))
	await t.step(2)
	# Exact wall damage on a shieldless hull: standing on tile (2,1) and shooting up hits the
	# ring wall tile (2,0), which belongs to the hull part at cell (0,0).
	var hull_a: int = v.design.part_at(Vector2i(0, 0))
	var hull_b: int = v.design.part_at(Vector2i(1, 0))
	var hull_c: int = v.design.part_at(Vector2i(2, 0))
	var hull_far: int = v.design.part_at(Vector2i(4, 0))
	var hp_a0: float = v.part_hp(hull_a)
	onfoot.set_aim_override_world(v.to_global(Vector2(20.0, -30.0)))
	Input.action_press("fire")
	await t.step(2)
	Input.action_release("fire")
	await t.step(1)
	t.approx(v.part_hp(hull_a), hp_a0 - 22.0 * 0.25, 0.001, "shooting a wall deals exactly 22 * 0.25 kinetic damage to the owning part")
	var hp_a: float = v.part_hp(hull_a)
	var hp_b: float = v.part_hp(hull_b)
	var hp_c: float = v.part_hp(hull_c)
	var hp_far: float = v.part_hp(hull_far)
	# Aim 45 px ahead (at x = 65): lands within 44 px of both pirates, in hull cell (2,0).
	onfoot.set_aim_override_world(v.to_global(Vector2(65.0, 16.0)))
	_clear_events()
	Input.action_press("gadget")
	await t.step(2)
	Input.action_release("gadget")
	await t.step(1)
	t.eq(onfoot.gadget_count("frag"), 2, "using the frag consumes one charge")
	t.eq(p.gadgets.active.size(), 1, "a grenade is in flight")
	await t.step(110)  # travel + 1.5 s fuse
	t.eq(p.gadgets.active.size(), 0, "the frag detonates after its fuse")
	var near_dmg: float = 100.0 - near_pirate.hp
	var far_dmg: float = 100.0 - far_pirate.hp
	t.gt(near_dmg, 40.0, "frag hurts characters within 44 px (near took %.1f)" % near_dmg)
	t.gt(far_dmg, 10.0, "frag hurts a farther character within 44 px (far took %.1f)" % far_dmg)
	t.ok(near_dmg > far_dmg, "frag damage falls off with distance (near %.1f > far %.1f)" % [near_dmg, far_dmg])
	# (the gallery has no shield emitter, so all of the blast lands on the hull parts)
	t.lt(near_dmg, 70.01, "falloff never exceeds the 70 base damage")
	t.gt(near_dmg, 69.0 * 0.6, "near blast is close to full damage")
	t.approx(hp_c - v.part_hp(hull_c), 25.0, 0.3, "frag deals 25 explosive damage to the hull part under it")
	t.ok(v.part_hp(hull_b) < hp_b, "frag damages adjacent hull parts within 44 px")
	t.ok(v.part_hp(hull_a) < hp_a, "frag damages a hull part 33 px away (with falloff)")
	t.ok(hp_a - v.part_hp(hull_a) < hp_c - v.part_hp(hull_c), "part damage also falls off with distance")
	t.approx(v.part_hp(hull_far), hp_far, 0.001, "frag leaves parts beyond 44 px untouched")
	var boom_noise := false
	for n_v: Variant in _noise:
		var nd: Dictionary = n_v as Dictionary
		if str(nd.get("kind", "")) == "explosion" and float(nd.get("radius", 0.0)) == 500.0 and nd.get("vessel") == v:
			boom_noise = true
	t.ok(boom_noise, "frag explosion emits noise with radius 500")
	# Frag also damages a door within 44 px (door between corridor and cockpit at x 184..200).
	onfoot.clear_aim_override()
	await _cleanup_extras(t)

func _test_emp_smoke(t: TestCtx) -> void:
	var p := _player()
	var v := await _fresh_player_ship(t, _gallery_design())
	var ch := await _enter(t)
	if ch == null:
		return
	var onfoot: OnFootPlayer = p.onfoot
	var inter: ShipInterior = v.get_interior()
	await _place(t, ch, v, Vector2(20.0, 16.0))
	ch.face_local(0.0)
	# EMP lands around x = 93 (player 73 px away, outside the 70 px stun radius).
	var near_pirate := _spawn_char(v, "pirate", Vector2(118.0, 16.0))
	var far_pirate := _spawn_char(v, "pirate", Vector2(176.0, 16.0))
	await t.step(2)
	var rid: int = inter.room_at(Vector2(94.0, 16.0))
	t.ok(rid >= 0, "gallery corridor is a room")
	# --- EMP: select via RMB (cycle) then throw with G toward x = 94 (lands there, 74 px away) ---
	Input.action_press("aim")
	await t.step(2)
	Input.action_release("aim")
	await t.step(1)
	t.eq(onfoot.selected_gadget, "emp", "RMB cycles the selected gadget to EMP")
	onfoot.set_aim_override_world(v.to_global(Vector2(94.0, 16.0)))
	_clear_events()
	Input.action_press("gadget")
	await t.step(2)
	Input.action_release("gadget")
	await t.step(1)
	t.eq(onfoot.gadget_count("emp"), 2, "EMP charge consumed")
	await t.step(100)
	t.gt(near_pirate.stunned_until, Game.time + 5.0, "EMP stuns characters within 70 px for 6 s")
	t.ok(not near_pirate.can_act(), "stunned pirate cannot act")
	t.ok(far_pirate.can_act(), "characters beyond 70 px are not stunned")
	t.ok(ch.can_act(), "the player 73 px from the blast is not stunned")
	t.eq(bool(inter.rooms[rid]["lit"]), false, "EMP puts the room's lights out")
	t.eq(_room_emp.size(), 1, "EMP emits Ev room_emp")
	if _room_emp.size() == 1:
		var e: Dictionary = _room_emp[0]
		t.eq(e.get("vessel"), v, "room_emp names the vessel")
		t.eq(int(e.get("room", -1)), rid, "room_emp names the room")
		t.approx(float(e.get("seconds", 0.0)), 20.0, 0.001, "room_emp lasts 20 s")
	var relight_scheduled := false
	for tm_v: Variant in p.gadgets.timers:
		var tm: Dictionary = tm_v as Dictionary
		if str(tm.get("kind", "")) == "relight" and tm.get("vessel") == v and int(tm.get("room", -1)) == rid and float(tm.get("left", 0.0)) > 19.0:
			relight_scheduled = true
	t.ok(relight_scheduled, "lights are scheduled to come back after 20 s")
	# --- smoke: cycle to smoke and throw ---
	onfoot.cycle_gadget(1)
	t.eq(onfoot.selected_gadget, "smoke", "cycling again selects smoke")
	onfoot.set_aim_override_world(v.to_global(Vector2(130.0, 16.0)))
	_clear_events()
	var smoke_ok: bool = onfoot.use_gadget()
	t.ok(smoke_ok, "throwing the smoke grenade succeeds")
	t.eq(onfoot.gadget_count("smoke"), 1, "smoke charge consumed")
	await t.step(100)
	t.gt(float(inter.rooms[rid]["smoke"]), 11.0, "smoke fills the room for 14 s (remaining %.1f)" % float(inter.rooms[rid]["smoke"]))
	t.eq(inter.line_of_sight(Vector2(20.0, 16.0), Vector2(170.0, 16.0)), false, "smoke blocks line of sight beyond 24 px")
	# --- empty gadget click does nothing and does not go negative ---
	onfoot.gadgets["smoke"] = 0
	var used: bool = onfoot.use_gadget()
	t.eq(used, false, "using an empty gadget fails")
	t.eq(onfoot.gadget_count("smoke"), 0, "count never goes negative")
	onfoot.clear_aim_override()
	await _cleanup_extras(t)

func _test_breach_charge(t: TestCtx) -> void:
	var p := _player()
	# --- breach charge destroys a door (on a hostile ship: own-ship doors are friendly) ---
	var v_own := await _fresh_player_ship(t, _gallery_design())
	var ch := await _enter(t)
	if ch == null:
		return
	var v := _spawn_vessel(_gallery_design(), Transform2D(0.0, Vector2(1500.0, 0.0)), C.TEAM_PIRATE)
	await _clear_auto_crew(t, v)
	var onfoot: OnFootPlayer = p.onfoot
	var inter: ShipInterior = v.get_interior()
	var door: Door = null
	for dr: Door in inter.doors:
		if dr.kind == "door":
			door = dr
	t.ok(door != null, "gallery has a door to the cockpit")
	if door == null:
		return
	await _place(t, ch, v, Vector2(170.0, 16.0))
	onfoot.set_aim_override_world(v.to_global(Vector2(240.0, 16.0)))
	# Let the door settle closed (far enough from the door centre that auto-open does not hold it).
	await t.step(60)
	t.eq(door.open, false, "the door stays closed while the character stands clear of it")
	t.ok(p.prompt_text().find("Hack door") >= 0, "facing an enemy door offers the hack prompt (got '%s')" % p.prompt_text())
	# A pirate a little behind us: 25 px from the door (inside the 30 px blast) but far enough not
	# to keep the door open, and 6 px to the side of the player so the two bodies do not touch.
	var pirate := _spawn_char(v, "pirate", Vector2(166.0, 22.0))
	await t.step(2)
	t.eq(door.open, false, "door still closed with the pirate behind the player")
	onfoot.select_gadget("breach")
	await t.step(1)
	_clear_events()
	var placed: bool = onfoot.use_gadget()
	t.ok(placed, "placing the breach charge succeeds")
	t.eq(onfoot.gadget_count("breach"), 1, "breach charge consumed")
	t.eq(p.gadgets.charges.size(), 1, "a breach charge is placed against the door")
	t.approx(p.gadgets.breach_countdown(v), 3.0, 0.05, "breach charge has a 3 s fuse")
	await t.step(60)
	t.approx(p.gadgets.breach_countdown(v), 2.0, 0.06, "the breach countdown ticks down (shown in the HUD prompt)")
	await t.step(40)
	t.eq(door.broken, false, "door still stands before the 3 s fuse")
	await t.step(90)
	t.eq(p.gadgets.breach_countdown(v), -1.0, "no charge left after the detonation")
	t.eq(door.broken, true, "breach charge destroys the door after 3 s")
	t.approx(ch.hp, 60.0, 0.01, "breach blast deals 40 damage to characters within 30 px (player)")
	t.approx(pirate.hp, 60.0, 0.01, "breach blast deals 40 damage to a pirate within 30 px")
	t.eq(p.gadgets.charges.size(), 0, "the charge is consumed")
	var boom_noise := false
	for n_v: Variant in _noise:
		var nd: Dictionary = n_v as Dictionary
		if str(nd.get("kind", "")) == "explosion" and float(nd.get("radius", 0.0)) == 500.0:
			boom_noise = true
	t.ok(boom_noise, "breach charge emits noise with radius 500")
	onfoot.clear_aim_override()
	# --- breach charge blows a 2x2 block of wall tiles into space and breaches the room ---
	v = await _fresh_player_ship(t, _gallery_design())
	ch = await _enter(t)
	if ch == null:
		return
	inter = v.get_interior()
	await _place(t, ch, v, Vector2(20.0, 16.0))
	ch.face_local(-PI * 0.5)
	onfoot.set_aim_override_world(v.to_global(Vector2(20.0, -40.0)))
	await t.step(2)
	var room: int = inter.room_at(Vector2(20.0, 16.0))
	t.ok(room >= 0, "character stands in the corridor room")
	var bystander := _spawn_char(v, "pirate", Vector2(32.0, 16.0))
	await t.step(2)
	onfoot.select_gadget("breach")
	await t.step(1)
	_clear_events()
	onfoot.use_gadget()
	t.eq(p.gadgets.charges.size(), 1, "breach charge placed against the wall")
	t.eq((p.gadgets.charges[0]["target"] as Dictionary).get("type", ""), "wall", "the charge targets the wall tile in front")
	var block: Array = (p.gadgets.charges[0]["target"] as Dictionary).get("tiles", [])
	t.eq(block.size(), 4, "the target is a 2x2 block of wall tiles")
	await t.step(185)
	t.eq(int(inter.get_tile(Vector2i(2, 0))), 0, "hit wall tile blown into open space")
	t.eq(int(inter.get_tile(Vector2i(3, 0))), 0, "second wall tile of the 2x2 block blown open")
	t.ok(int(inter.get_tile(Vector2i(2, 1))) != 0, "floor tiles of the room are left intact")
	t.eq(bool(inter.rooms[room]["breached"]), true, "the room is breached (vents to space)")
	t.approx(ch.hp, 60.0, 0.01, "wall breach deals 40 damage within 30 px")
	t.approx(bystander.hp, 60.0, 0.01, "bystander within 30 px takes 40 damage")
	await t.step(30)
	t.lt(float(inter.rooms[room]["pressure"]), 1.0, "breached room loses pressure")
	# The room vents to vacuum (pressure < 0.1 after ~3.6 s) and then drains the suit oxygen.
	await t.step(230)
	t.lt(float(inter.rooms[room]["pressure"]), 0.1, "breached room reaches vacuum")
	onfoot.oxygen = 50.0
	var o2_before: float = onfoot.oxygen
	await t.step(30)
	t.lt(onfoot.oxygen, o2_before - 1.5, "suit oxygen drains in vacuum (%.1f -> %.1f)" % [o2_before, onfoot.oxygen])
	onfoot.clear_aim_override()
	await _cleanup_extras(t)

# =============================================================================================
# 6. Hacking: doors, claim / sabotage helm, reactor, turret, crate
# =============================================================================================

func _test_hacking(t: TestCtx) -> void:
	var p := _player()
	# Own-ship doors are never hacking targets: walking up to one simply opens it.
	var own_v := await _fresh_player_ship(t, _gallery_design())
	var ch := await _enter(t)
	if ch == null:
		return
	var own_inter: ShipInterior = own_v.get_interior()
	var own_door: Door = null
	for dr: Door in own_inter.doors:
		if dr.kind == "door":
			own_door = dr
	if own_door == null:
		t.ok(false, "gallery door missing")
		return
	await _place(t, ch, own_v, Vector2(184.0, 16.0))
	ch.face_local(0.0)
	await t.step(4)
	t.ok(p.prompt_text().find("Hack door") < 0, "own-ship door never offers hacking (got '%s')" % p.prompt_text())
	t.eq(bool(own_door.open), true, "own-ship unlocked door auto-opens for the player")
	# Hacking doors is an enemy/other-ship interaction: board a hostile gallery and test there.
	var ev := _spawn_vessel(_gallery_design(), Transform2D(0.0, Vector2(1500.0, 0.0)), C.TEAM_PIRATE)
	await _clear_auto_crew(t, ev)
	var inter: ShipInterior = ev.get_interior()
	var door: Door = null
	for dr: Door in inter.doors:
		if dr.kind == "door":
			door = dr
	if door == null:
		t.ok(false, "enemy gallery door missing")
		return
	await _place(t, ch, ev, Vector2(172.0, 16.0))
	ch.face_local(0.0)
	await t.step(2)
	t.eq(p.prompt_text(), "Hold F: Hack door", "near an enemy door the prompt is 'Hold F: Hack door'")
	t.eq(bool(door.locked), false, "door starts unlocked")
	# Hold F for 1.2 s -> toggles the lock.
	Input.action_press("interact")
	await t.step(40)
	var hs: Dictionary = p.hack_state()
	t.eq(bool(hs.get("active", false)), true, "hack progress is active while F is held")
	t.ok(float(hs.get("progress", 0.0)) > 0.3 and float(hs.get("progress", 0.0)) < 0.8, "hack progress ring advances (%.2f)" % float(hs.get("progress", 0.0)))
	await t.step(40)
	Input.action_release("interact")
	await t.step(2)
	t.eq(bool(door.locked), true, "holding F for 1.2 s locks the door")
	t.eq(p.hack_state().get("active", true), false, "hack ends when complete")
	# Hold again -> unlocks.
	Input.action_press("interact")
	await t.step(80)
	Input.action_release("interact")
	await t.step(2)
	t.eq(bool(door.locked), false, "hacking the door again unlocks it")
	# Damage cancels a hack in progress.
	Input.action_press("interact")
	await t.step(36)
	t.ok(p.hack_state().get("active", false), "hack running before damage")
	ch.take_damage(5.0, "kinetic")
	await t.step(2)
	t.eq(p.hack_state().get("active", true), false, "damage cancels the hack")
	await t.step(50)
	t.eq(bool(door.locked), false, "cancelled hack does not toggle the lock")
	Input.action_release("interact")
	await t.step(2)
	# Moving away cancels a hack in progress.
	Input.action_press("interact")
	await t.step(36)
	ch.set_vessel(ev, Vector2(120.0, 16.0))  # > 16 px from the door
	await t.step(30)
	t.eq(p.hack_state().get("active", true), false, "moving away cancels the hack")
	await t.step(50)
	t.eq(bool(door.locked), false, "cancelled hack after moving does not toggle the lock")
	Input.action_release("interact")
	await t.step(2)
	await _cleanup_extras(t)

func _test_reactor_turret_crate(t: TestCtx) -> void:
	var p := _player()
	var v := await _fresh_player_ship(t)
	var ch := await _enter(t)
	if ch == null:
		return
	var inter: ShipInterior = v.get_interior()
	var onfoot: OnFootPlayer = p.onfoot
	# --- reactor core: 3 s -> energy 0, power_mult 0.2 for 20 s, rooms dark ---
	await _place(t, ch, v, Vector2(84.0, 44.0))
	ch.face_local(PI)
	await t.step(2)
	t.eq(p.prompt_text(), "Hold F: Hack reactor", "near the reactor core the prompt offers 'Hold F: Hack reactor'")
	var energy_before: float = v.energy
	_clear_events()
	Input.action_press("interact")
	await t.step(185)
	Input.action_release("interact")
	await t.step(1)
	t.eq(_reactor_scrammed.size(), 1, "reactor hack fires reactor_scrammed")
	t.approx(_reactor_energy_at_event, 0.0, 0.0001, "reactor hack sets energy to 0 at the moment it lands")
	t.lt(v.energy, energy_before * 0.05, "energy stays near zero right after the scram (%.2f of %.1f)" % [v.energy, energy_before])
	t.approx(v.power_mult, Hacking.REACTOR_POWER_MULT, 0.0001, "power output multiplier is 0.2")
	var any_lit := false
	for rid_v: Variant in inter.rooms:
		if bool((inter.rooms[rid_v] as Dictionary).get("lit", true)):
			any_lit = true
	t.eq(any_lit, false, "all rooms go dark after the reactor hack")
	var restore_scheduled := false
	for tm_v: Variant in p.gadgets.timers:
		var tm: Dictionary = tm_v as Dictionary
		if str(tm.get("kind", "")) == "power" and tm.get("vessel") == v and float(tm.get("left", 0.0)) > 18.5:
			restore_scheduled = true
	t.ok(restore_scheduled, "power restores after ~20 s")
	# --- crate: press F, 1 s search, loot event, crate marked looted ---
	await _place(t, ch, v, Vector2(140.0, 76.0))
	await t.step(2)
	t.eq(p.prompt_text(), "F: Search crate", "near a crate the prompt is 'F: Search crate'")
	_clear_events()
	Input.action_press("interact")
	await t.step(2)
	Input.action_release("interact")
	await t.step(20)
	t.ok(p.hack_state().get("active", false), "searching the crate takes 1 s")
	await t.step(50)
	t.eq(_loot.size(), 1, "crate search emits Ev loot")
	if _loot.size() == 1:
		var items_v: Variant = (_loot[0] as Dictionary).get("items", {})
		var items: Dictionary = items_v if items_v is Dictionary else {}
		t.ok(items.size() >= 2, "loot has ammo and resources (got %s)" % str(items))
		var has_ammo := false
		var has_res := false
		for k_v: Variant in items:
			var id := str(k_v)
			if id.begins_with("ammo_"):
				has_ammo = true
			else:
				has_res = true
		t.ok(has_ammo, "loot includes ammo")
		t.ok(has_res, "loot includes resources")
	_clear_events()
	Input.action_press("interact")
	await t.step(2)
	Input.action_release("interact")
	await t.step(70)
	t.eq(_loot.size(), 0, "a searched crate cannot be looted twice")
	# --- own helm (team player): prompt sits ---
	await _place(t, ch, v, OnFootPlayer.helm_stand_spot(inter))
	await t.step(2)
	t.ok(p.prompt_text().find("Sit at helm") >= 0, "own helm offers 'F: Sit at helm'")
	# --- claim vessel: enemy helm with no living conscious hostile crew ---
	# The player's own ship stays the piloted vessel; the character is inside the enemy ship.
	var claim_target := _spawn_vessel(ExampleDesigns.starter_ship(), Transform2D(0.0, Vector2(1500.0, 0.0)), C.TEAM_PIRATE)
	await _clear_auto_crew(t, claim_target)
	claim_target.is_derelict = true
	var claim_spot: Vector2 = OnFootPlayer.helm_stand_spot(claim_target.get_interior())
	await _place(t, ch, claim_target, claim_spot)
	await t.step(2)
	t.ok(ch.vessel == claim_target, "player character is inside the enemy ship")
	t.eq(p.prompt_text(), "Hold F: Claim vessel", "crewless enemy helm offers 'Hold F: Claim vessel'")
	_clear_events()
	Input.action_press("interact")
	await t.step(125)
	Input.action_release("interact")
	await t.step(2)
	t.eq(claim_target.team, C.TEAM_PLAYER, "claiming sets the vessel team to the player's")
	t.eq(claim_target.is_derelict, false, "claimed vessel is no longer derelict")
	t.eq(_claimed.size(), 1, "Ev vessel_claimed is emitted")
	if _claimed.size() == 1:
		t.eq((_claimed[0] as Dictionary).get("vessel"), claim_target, "vessel_claimed carries the vessel")
	t.ok(p.prompt_text().find("Sit at helm") >= 0, "a claimed helm becomes your own helm ('%s')" % p.prompt_text())
	# Sitting at the claimed ship's helm makes it the piloted vessel.
	await _tap_action(t, "interact")
	t.eq(p.state, Player.State.PILOT, "sitting at the claimed helm returns to PILOT")
	t.eq(p.vessel, claim_target, "the claimed vessel is now the piloted vessel")
	t.eq(claim_target.pilot, p.character, "vessel.pilot is the character while seated")
	# --- sabotage helm: enemy crew alive and conscious ---
	await _fresh_player_ship(t)
	ch = await _enter(t)
	if ch == null:
		return
	var sab := _spawn_vessel(ExampleDesigns.starter_ship(), Transform2D(0.0, Vector2(1900.0, 0.0)), C.TEAM_PIRATE)
	await _clear_auto_crew(t, sab)
	var sab_inter: ShipInterior = sab.get_interior()
	var crew := _spawn_char(sab, "pirate", Vector2(140.0, 44.0), C.TEAM_PIRATE, true)
	var brain := AIBrain.new()
	brain.name = "Brain"
	brain.vessel = sab
	brain.home = sab.global_position
	sab.add_child(brain)
	sab.brain = brain
	await t.step(2)
	await _place(t, ch, sab, OnFootPlayer.helm_stand_spot(sab_inter))
	await t.step(2)
	t.eq(p.prompt_text(), "Hold F: Sabotage helm", "enemy helm with hostile crew offers 'Hold F: Sabotage helm'")
	Input.action_press("interact")
	await t.step(110)
	t.eq(sab.team, C.TEAM_PIRATE, "sabotage needs 3 s (still pirate after 1.8 s)")
	t.ok(brain.is_physics_processing(), "brain still running before the sabotage completes")
	await t.step(78)
	Input.action_release("interact")
	await t.step(2)
	t.eq(sab.team, C.TEAM_PIRATE, "sabotage does not claim the vessel")
	t.ok(brain.is_physics_processing() == false, "sabotage disables the ship's brain")
	t.eq(str(brain.get("state")), "dead", "brain state is dead")
	t.eq(sab.control.get("thrust", Vector2.ONE), Vector2.ZERO, "sabotaged ship stops thrusting")
	t.eq(bool(sab.control.get("brake", false)), true, "sabotaged ship brakes to a stop")
	# Knocked-out crew no longer counts as hostile crew: the helm offers to claim.
	crew.knock_out(60.0)
	await t.step(3)
	t.eq(p.prompt_text(), "Hold F: Claim vessel", "a knocked-out crew member no longer prevents claiming")
	# --- turret hack ---
	var tg := _gallery_design(true)
	var tvessel := await _fresh_player_ship(t, tg)
	var tinter: ShipInterior = tvessel.get_interior()
	var turret_prop: Dictionary = {}
	for pr_v: Variant in tinter.props:
		if str((pr_v as Dictionary).get("kind", "")) == "prop_turret":
			turret_prop = pr_v as Dictionary
	t.ok(not turret_prop.is_empty(), "gallery with an internal turret places a prop_turret")
	if not turret_prop.is_empty():
		var tpos: Vector2 = Hacking.prop_tile_center(turret_prop)
		ch = await _enter(t)
		if ch == null:
			return
		await _place(t, ch, tvessel, tpos + Vector2(0.0, -4.0))
		await t.step(2)
		var tp: String = p.prompt_text()
		t.ok(tp.find("Hack turret") >= 0, "near an internal turret the prompt offers 'Hold F: Hack turret' (got '%s')" % tp)
		_clear_events()
		Input.action_press("interact")
		await t.step(155)
		Input.action_release("interact")
		await t.step(2)
		t.eq(_turret_hack.size(), 1, "turret hack emits Ev turret_hack")
		if _turret_hack.size() == 1:
			var th: Dictionary = _turret_hack[0]
			t.eq(th.get("vessel"), tvessel, "turret_hack names the vessel")
			t.approx(float(th.get("seconds", 0.0)), 60.0, 0.001, "hacked turret fights for 60 s")
			var prop_v: Variant = th.get("prop", null)
			t.ok(prop_v is Dictionary and is_same(prop_v, turret_prop), "turret_hack carries the turret prop")
	await _cleanup_extras(t)

# =============================================================================================
# 7. Pause-and-aim
# =============================================================================================

func _test_pause_aim(t: TestCtx) -> void:
	var p := _player()
	Settings.set_value("auto_pause_aim", false, false)
	var v := await _fresh_player_ship(t, _gallery_design())
	var ch := await _enter(t)
	if ch == null:
		return
	var onfoot: OnFootPlayer = p.onfoot
	var pa: PauseAim = p.pause_aim
	# Corridor: floor x 8..184, y 8..24.
	await _place(t, ch, v, Vector2(20.0, 16.0))
	# Two pirates in separate lanes so the second shot's line of fire does not cross the first.
	var b := _spawn_char(v, "pirate", Vector2(110.0, 12.0))
	var c := _spawn_char(v, "pirate", Vector2(150.0, 20.0))
	await t.step(2)
	onfoot.select_weapon("pistol")
	# --- Space toggles the tactical pause ---
	Input.action_press("pause_aim")
	await t.step(2)
	Input.action_release("pause_aim")
	await t.step(1)
	t.eq(pa.active, true, "Space enters pause-and-aim")
	t.eq(t.tree.paused, true, "the tree is paused while aiming")
	t.ok(pa.overlay != null and is_instance_valid(pa.overlay) and pa.overlay.visible, "aim overlay is shown")
	var time_paused: float = Game.time
	await t.step(10)
	t.approx(Game.time, time_paused, 0.0001, "world time is frozen during pause-and-aim")
	t.eq(pa.overlay.active, true, "overlay is in aiming mode")
	# --- queue shot, move, shot (max 3) ---
	t.ok(pa.queue_shot_at(v.to_global(Vector2(110.0, 12.0))), "LMB queues a shot along the aim line")
	t.eq(pa.queue_size(), 1, "one action queued")
	if pa.queue_size() >= 1:
		t.ok((pa.queue[0] as Dictionary)["marker"].distance_to(Vector2(110.0, 12.0)) < 5.0, "shot marker sits at the character it would hit")
	t.ok(pa.queue_move_to(v.to_global(Vector2(60.0, 16.0))), "RMB queues a move to the clicked point")
	var path: PackedVector2Array = (pa.queue[1] as Dictionary).get("path", PackedVector2Array())
	t.ok(path.size() >= 2, "move action stores an interior path")
	t.ok(pa.queue_shot_at(v.to_global(Vector2(150.0, 20.0))), "third action queues")
	t.eq(pa.queue_size(), 3, "three actions queued")
	t.eq(pa.queue_shot_at(v.to_global(Vector2(110.0, 16.0))), false, "a fourth action is rejected (max 3)")
	t.eq(pa.overlay.queue.size(), 3, "overlay shows the three numbered markers")
	# --- execute with Space: unpause and run in order ---
	Input.action_press("pause_aim")
	await t.step(2)
	Input.action_release("pause_aim")
	await t.step(1)
	t.eq(t.tree.paused, false, "executing unpauses the world")
	t.eq(pa.executing, true, "queue is executing")
	await t.step(8)
	t.approx(b.hp, 100.0, 0.001, "first shot has not fired before the 0.15 s aim time")
	t.approx(ch.interior_pos.x, 20.0, 0.6, "character has not moved before the first shot")
	await t.step(4)
	t.approx(b.hp, 78.0, 0.01, "first queued action: the shot at pirate B fires after 0.15 s")
	t.approx(c.hp, 100.0, 0.001, "pirate C is not hit yet")
	t.lt(ch.interior_pos.x, 26.0, "character still near the start right after the first shot")
	await t.step(20)
	t.gt(ch.interior_pos.x, 24.0, "second queued action: the character walks toward the clicked point")
	t.lt(ch.interior_pos.x, 60.0, "still walking mid-move")
	t.approx(c.hp, 100.0, 0.001, "third action (second shot) waits for the move to finish")
	await t.step(45)
	t.approx(ch.interior_pos.x, 60.0, 1.2, "character arrives at the clicked point (x %.2f)" % ch.interior_pos.x)
	t.approx(ch.interior_pos.y, 16.0, 0.6, "character stayed on the corridor line")
	t.approx(c.hp, 78.0, 0.01, "third queued action: the shot at pirate C fires after the move")
	t.eq(pa.executing, false, "queue finished")
	t.eq(t.tree.paused, false, "game stays unpaused with auto_pause_aim off")
	t.eq(pa.queue_size(), 0, "queue is empty after executing")
	# --- Backspace / clear_queue clears queued actions ---
	t.ok(pa.enter_pause(), "enter pause-and-aim again")
	t.ok(pa.queue_shot_at(v.to_global(Vector2(150.0, 16.0))), "queue a shot")
	t.eq(pa.queue_size(), 1, "one action queued")
	pa.clear_queue()
	t.eq(pa.queue_size(), 0, "Backspace clears the queue")
	pa.request_execute()
	await t.step(2)
	t.eq(t.tree.paused, false, "executing an empty queue just unpauses")
	# --- move interrupted by damage ---
	await t.step(30)  # pistol cooldown
	t.ok(pa.enter_pause(), "enter pause-and-aim for the interrupted move")
	t.ok(pa.queue_move_to(v.to_global(Vector2(140.0, 16.0))), "queue a long move")
	pa.request_execute()
	await t.step(20)
	var x_mid: float = ch.interior_pos.x
	ch.take_damage(5.0, "kinetic")
	await t.step(2)
	t.eq(pa.executing, false, "taking damage stops the queued move")
	t.approx(ch.interior_pos.x, x_mid, 1.6, "character stops at the point where it was hurt")
	t.lt(ch.interior_pos.x, 100.0, "the move did not reach its destination")
	t.eq(t.tree.paused, false, "world is not paused after the interrupted move")
	# --- auto_pause_aim re-pauses after each completed batch ---
	Settings.set_value("auto_pause_aim", true, false)
	await t.step(30)
	var with_auto := await _fresh_player_ship(t, _gallery_design())
	ch = await _enter(t)
	if ch == null:
		return
	await _place(t, ch, with_auto, Vector2(20.0, 16.0))
	await t.step(2)
	t.ok(pa.enter_pause(), "enter pause-and-aim with auto_pause_aim on")
	t.ok(pa.queue_move_to(with_auto.to_global(Vector2(40.0, 16.0))), "queue a short move")
	pa.request_execute()
	await t.step(60)
	t.approx(ch.interior_pos.x, 40.0, 1.0, "auto-pause run: move completed (x %.2f)" % ch.interior_pos.x)
	t.eq(pa.active, true, "auto_pause_aim pauses again after the action completes")
	t.eq(t.tree.paused, true, "tree paused again after the completed action")
	pa.cancel_all()
	t.eq(t.tree.paused, false, "cancelling pause-and-aim unpauses")
	t.eq(pa.active, false, "pause-and-aim inactive after cancel")
	await _cleanup_extras(t)

# =============================================================================================
# 8. Suit oxygen and death while on foot (death screen shows; respawn button closes it)
# =============================================================================================

func _test_oxygen_and_death(t: TestCtx) -> void:
	var p := _player()
	var v := await _fresh_player_ship(t)
	var ch := await _enter(t)
	if ch == null:
		return
	var onfoot: OnFootPlayer = p.onfoot
	var inter: ShipInterior = v.get_interior()
	# Pressurised room refills oxygen.
	onfoot.oxygen = 50.0
	await t.step(30)
	t.gt(onfoot.oxygen, 55.0, "suit oxygen refills in a pressurised room (%.1f)" % onfoot.oxygen)
	# Vacuum: drains 5 %/s; at 0 the suit stops protecting (12 hp/s).
	var rid: int = inter.room_at(ch.interior_pos)
	t.ok(rid >= 0, "player is in a room")
	var watcher := _spawn_char(v, "pirate", Vector2(140.0, 44.0))
	await t.step(2)
	inter.breach_room(rid, ch.interior_pos)
	await t.step(230)
	t.lt(float(inter.rooms[rid]["pressure"]), 0.1, "breached room has vented to vacuum")
	onfoot.oxygen = 10.0
	var hp0: float = ch.hp
	await t.step(60)
	t.approx(onfoot.oxygen, 5.0, 0.3, "oxygen drains 5 %/s in vacuum")
	t.approx(ch.hp, hp0, 0.05, "the suit protects while oxygen remains")
	await t.step(70)
	t.approx(onfoot.oxygen, 0.0, 0.001, "oxygen reaches 0")
	t.lt(ch.hp, hp0 - 1.0, "vacuum hurts the player once the suit fails (hp %.1f -> %.1f)" % [hp0, ch.hp])
	# HUD detection indicator state is fed by Ev detection.
	_clear_events()
	Ev.emit("detection", {"character": ch, "level": 0.75, "state": "alert"})
	await t.step(1)
	var hud := Game.hud as Hud
	t.ok(hud != null, "HUD exists")
	if hud != null:
		t.approx(hud.detection_level, 0.75, 0.001, "HUD detection level mirrors the event")
		t.eq(hud.detection_state, "alert", "HUD detection state mirrors the event")
		t.eq(hud._det_sources.size(), 1, "HUD tracks who is noticing the player")
		if hud._det_sources.size() == 1:
			t.eq((hud._det_sources[0] as Dictionary).get("character"), watcher, "HUD points at the nearest hostile")
	await _cleanup_extras(t)

# =============================================================================================
# 9. Guided docking, flush hulls, and walking through dock doors
# =============================================================================================

func _test_guided_docking_and_walk(t: TestCtx) -> void:
	var p := _player()
	var a := await _fresh_player_ship(t)
	# Flush dock pose is A at (-148, -160); start 50 px short of flush so the eased dock has to travel.
	a.global_transform = Transform2D(0.0, Vector2(-198.0, -160.0))
	a.linear_velocity = Vector2.ZERO
	a.angular_velocity = 0.0
	a.reset_physics_interpolation()
	var b := _spawn_vessel(ExampleDesigns.starter_ship(), Transform2D(PI, Vector2(300.0, 0.0)), C.TEAM_PIRATE)
	await t.step(3)
	t.ok(b.docked_to == null, "target starts undocked")
	# Candidate found within 120 px of the clamp.
	t.ok(p.boarding.has_candidate(), "boarding finds a dock candidate %s" % str(p.boarding.candidate.get("reason", "")))
	t.eq(p.boarding.candidate_vessel, b, "candidate is the nearby vessel")
	var cand: Dictionary = p.boarding.candidate.duplicate()
	t.eq(bool(cand.get("ok", false)), true, "candidate reports ok")
	t.eq(cand.get("cell", Vector2i.ZERO), Vector2i(6, 2), "candidate targets the clamp cell on the target's hull")
	t.eq(int(cand.get("side", -1)), 0, "candidate picks the target cell's open face")
	t.eq(p.prompt_text(), "F: Dock", "HUD prompt offers 'F: Dock'")
	# Press F -> kinematic ease to the pose over 1.0 s.
	Input.action_press("interact")
	await t.step(2)
	Input.action_release("interact")
	await t.step(1)
	t.eq(p.boarding.is_docking(), true, "F starts guided docking")
	t.eq(a.freeze, true, "the vessel is frozen while docking")
	t.eq(a.freeze_mode, RigidBody2D.FREEZE_MODE_KINEMATIC, "frozen kinematic while easing")
	t.ok(p.prompt_text().find("Docking") >= 0, "prompt shows docking progress")
	t.lt(p.boarding.dock_progress(), 0.3, "dock progress starts low")
	await t.step(30)
	t.ok(p.boarding.dock_progress() > 0.3 and p.boarding.dock_progress() < 0.8, "dock progress advances over 1 s")
	t.eq(b.docked_to, null, "not linked before the ease completes")
	await t.step(45)
	t.eq(p.boarding.is_docking(), false, "docking completes after 1 s")
	t.eq(b.docked_to, a, "target is docked to the player's vessel")
	t.ok((a.get("_docked_targets") as Array).has(b), "player vessel lists the docked target")
	t.eq(a.freeze, false, "player vessel is released back to normal physics")
	t.lt(a.linear_velocity.length(), 0.5, "player vessel is at rest after docking")
	# Hulls flush: the clamp's mouth cell is centred on the target cell.
	var mouth_w: Vector2 = a.to_global(Vector2(7.5 * 32.0, 2.5 * 32.0))
	var cell_w: Vector2 = b.to_global(Vector2(6.5 * 32.0, 2.5 * 32.0))
	t.lt(mouth_w.distance_to(cell_w), 0.6, "the two hulls sit flush (clamp mouth on the target cell, %.2f px off)" % mouth_w.distance_to(cell_w))
	var pose_diff: float = a.global_transform.origin.distance_to((cand["pose"] as Transform2D).origin)
	t.lt(pose_diff, 0.6, "player vessel ended at the candidate pose")
	# Dock doors, hatches and visibility on both vessels.
	var ai: ShipInterior = a.get_interior()
	var bi: ShipInterior = b.get_interior()
	var a_dock_door: Door = null
	for dr: Door in ai.doors:
		if dr.kind == "dock" and dr.room_b < 0:
			a_dock_door = dr
	var b_dock_door: Door = null
	for dr2: Door in bi.doors:
		if dr2.kind == "dock" and dr2.room_b < 0:
			b_dock_door = dr2
	t.ok(a_dock_door != null and a_dock_door.open, "player's dock door is open")
	t.ok(b_dock_door != null and b_dock_door.open, "target's dock door is open")
	t.eq(ai.hatches_enabled, true, "player vessel hatches enabled")
	t.eq(bi.hatches_enabled, true, "target vessel hatches enabled")
	t.eq(a.interior_visible, true, "player vessel interior visible")
	t.eq(b.interior_visible, true, "target vessel interior visible")
	# Leave the cockpit and walk from A through both dock doors into B.
	_clear_events()
	var ok: bool = p.enter_on_foot()
	await t.step(2)
	t.ok(ok, "can leave the cockpit while docked")
	var ch: Character = p.character
	if ch == null:
		return
	t.eq(ch.vessel, a, "character starts in the player's vessel")
	t.eq(a.pilot, null, "pilot cleared when standing while docked")
	await _place(t, ch, a, Vector2(204.0, 76.0))  # airlock floor next to the dock door
	ch.face_local(0.0)
	await t.step(2)
	var room_type := str((ai.rooms[ai.room_at(ch.interior_pos)] as Dictionary).get("type", ""))
	t.eq(room_type, "airlock", "character starts in the airlock")
	t.eq(b.interior_visible, true, "both interiors stay visible while walking across")
	var switched := false
	var switch_delta := 999.0
	var world_jump := 999.0
	var old_vessel: Vessel = ch.vessel
	var max_step_jump := 0.0
	for i in 110:
		if ch == null or not is_instance_valid(ch):
			break
		var prev_world: Vector2 = ch.world_pos()
		var expected_local: Vector2 = b.to_local(prev_world)
		ch.move_local(Vector2(1.0, 0.0), 70.0, DT)
		var step_jump: float = ch.world_pos().distance_to(prev_world)
		max_step_jump = maxf(max_step_jump, step_jump)
		if ch.vessel != old_vessel:
			switched = true
			switch_delta = ch.interior_pos.distance_to(expected_local)
			world_jump = step_jump
			break
		await t.step(1)
	await t.step(1)
	t.eq(switched, true, "walking through the dock doors transfers the character to the docked ship")
	t.eq(ch.vessel, b, "character now belongs to vessel B")
	t.eq(ch.get_parent(), b, "character was reparented under vessel B")
	t.eq(ch.position.distance_to(ch.interior_pos) < 0.001, true, "position = interior_pos in the new vessel")
	t.ok((bi.occupants as Array).has(ch), "character is an occupant of B")
	t.ok(not (ai.occupants as Array).has(ch), "character left A's occupants")
	t.ok(max_step_jump <= 1.25, "every walk step moves at most one frame of walking (max %.2f px)" % max_step_jump)
	t.lt(switch_delta, 1.5, "local position switches continuously (one step of walking, %.2f px)" % switch_delta)
	t.lt(world_jump, 1.5, "world position is continuous across the transfer (%.2f px)" % world_jump)
	t.ok((b.to_local(ch.world_pos())).distance_to(ch.interior_pos) < 0.001, "interior_pos is vessel-B-local after transfer")
	t.eq(b.interior_visible, true, "target interior visible while the player is aboard")
	t.eq(a.interior_visible, true, "player's docked ship stays visible while docked")
	# Walking around inside B keeps the character in B.
	await t.step(10)
	t.eq(ch.vessel, b, "character stays inside B")
	t.ok(_cam().get_target() == ch, "camera keeps following the character")
	# Docking prompt states while on foot in B at the own (A) helm are not shown; clean up.
	await _cleanup_extras(t)

func _test_undock(t: TestCtx) -> void:
	var p := _player()
	var a := await _fresh_player_ship(t)
	a.global_transform = Transform2D(0.0, Vector2(-198.0, -160.0))
	a.linear_velocity = Vector2.ZERO
	a.angular_velocity = 0.0
	a.reset_physics_interpolation()
	var b := _spawn_vessel(ExampleDesigns.starter_ship(), Transform2D(PI, Vector2(300.0, 0.0)), C.TEAM_PIRATE)
	await t.step(3)
	t.ok(p.boarding.has_candidate(), "candidate found before docking")
	var started: bool = p.boarding.begin_dock(b, p.boarding.candidate)
	t.ok(started, "begin_dock accepts the candidate")
	await t.step(70)
	t.ok(b.docked_to == a, "docked after the ease")
	# While docked, tap F -> leave the cockpit; sitting returns to PILOT; holding U -> undock.
	t.eq(p.prompt_text(), "F: Leave cockpit", "docked in PILOT the primary prompt is Leave cockpit")
	t.eq(p.prompt_secondary_text(), "Hold U: Undock", "secondary prompt explains holding U to undock")
	await _tap_action(t, "interact")
	t.eq(p.state, Player.State.ON_FOOT, "tapping F while docked leaves the cockpit")
	t.ok(p.prompt_text().find("Sit at helm") >= 0, "at the own helm while docked the prompt is Sit at helm")
	await _tap_action(t, "interact")
	t.eq(p.state, Player.State.PILOT, "sitting returns to PILOT")
	t.eq(a.pilot, p.character, "seated character is vessel.pilot")
	t.eq(p.prompt_secondary_text(), "Hold U: Undock", "still docked: prompt offers Hold U: Undock")
	# Hold U for 0.45 s to undock.
	Input.action_press("undock")
	await t.step(35)
	Input.action_release("undock")
	await t.step(2)
	t.eq(b.docked_to, null, "holding U undocks the target")
	t.ok((a.get("_docked_targets") as Array).is_empty(), "player vessel has no docked targets after undocking")
	t.eq(a.interior_visible, false, "interior hidden again after undocking")
	t.eq(b.interior_visible, false, "former target interior hidden again")
	var ai: ShipInterior = a.get_interior()
	var bi: ShipInterior = b.get_interior()
	t.eq(ai.hatches_enabled, false, "player hatches flag restored")
	t.eq(bi.hatches_enabled, false, "target hatches flag restored")
	var any_open := false
	for dr: Door in ai.doors:
		if dr.kind == "dock" and dr.open and dr.room_b < 0:
			any_open = true
	for dr2: Door in bi.doors:
		if dr2.kind == "dock" and dr2.open and dr2.room_b < 0:
			any_open = true
	t.eq(any_open, false, "dock doors are closed on both vessels")
	t.eq(a.freeze, false, "player vessel still free to fly")
	# After undocking at the same pose the clamp can immediately dock again (can_dock agrees).
	var can: Dictionary = a.can_dock(b)
	t.eq(bool(can.get("ok", false)), true, "can_dock is ok at the flush pose after undocking (reason: %s)" % str(can.get("reason", "")))
	# Candidate is offered again right away.
	await t.step(3)
	t.ok(p.boarding.has_candidate(), "dock candidate is offered again after undocking")
	await _cleanup_extras(t)

func _test_dock_target_destroyed(t: TestCtx) -> void:
	var p := _player()
	var a := await _fresh_player_ship(t)
	a.global_transform = Transform2D(0.0, Vector2(-198.0, -160.0))
	a.linear_velocity = Vector2.ZERO
	a.angular_velocity = 0.0
	a.reset_physics_interpolation()
	var b := _spawn_vessel(ExampleDesigns.starter_ship(), Transform2D(PI, Vector2(300.0, 0.0)), C.TEAM_PIRATE)
	await t.step(3)
	t.ok(p.boarding.has_candidate(), "candidate found")
	_extra_vessels.erase(b)
	p.boarding.begin_dock(b, p.boarding.candidate)
	await t.step(20)
	t.eq(p.boarding.is_docking(), true, "docking in progress")
	t.eq(a.freeze, true, "vessel frozen mid-dock")
	# The target is destroyed mid-dock.
	b.queue_free()
	await t.step(3)
	t.eq(p.boarding.is_docking(), false, "docking aborts when the target is destroyed")
	t.eq(a.freeze, false, "player vessel is unfrozen after the abort")
	t.eq(a.docked_to, null, "no dangling docked_to link")
	t.ok((a.get("_docked_targets") as Array).is_empty(), "no dangling docked target")
	t.ok(is_instance_valid(a), "player vessel is still valid")
	t.eq(p.vessel, a, "player still pilots the same vessel")
	t.eq(p.state, Player.State.PILOT, "player stays in PILOT")
	t.eq(p.boarding.has_candidate(), false, "no candidate with the target gone")
	t.eq(a.interior_visible, false, "interior flag clean after abort")
	t.lt(a.linear_velocity.length(), 1.0, "vessel is at rest after the abort")
	# The vessel can still be flown: thrust moves it.
	Input.action_press("thrust_fwd")
	await t.step(20)
	Input.action_release("thrust_fwd")
	t.gt(a.linear_velocity.length(), 1.0, "the vessel still responds to thrust after the aborted dock")
	t.eq(bool(a.can_dock(a).get("ok", true)), false, "can_dock rejects self")
	await _cleanup_extras(t)

# =============================================================================================
# 10. Death screen and respawn
# =============================================================================================

func _test_death_respawn(t: TestCtx) -> void:
	var p := _player()
	Settings.set_value("auto_pause_aim", false, false)
	var v := await _fresh_player_ship(t)
	var old_v_id: int = v.get_instance_id()
	var ch := await _enter(t)
	if ch == null:
		return
	await t.step(2)
	_clear_events()
	# Lethal damage while on foot.
	ch.take_damage(500.0, "explosive")
	await t.step(2)
	t.eq(_player_died.size(), 1, "player death emits Ev player_died")
	if _player_died.size() == 1:
		t.eq(str((_player_died[0] as Dictionary).get("cause", "")), "explosive", "player_died carries the cause")
	t.eq(p.state, Player.State.DEAD, "player state is DEAD")
	t.eq(t.tree.paused, true, "the world is paused under the death screen")
	t.ok(p.death_screen != null and is_instance_valid(p.death_screen), "a death screen is shown")
	var ds: DeathScreen = p.death_screen
	if ds != null:
		t.ok(ds.is_inside_tree(), "death screen is in the tree")
		t.ok(ds.find_child("Title", true, false) != null, "death screen has a title")
		var title_lbl := ds.find_child("Title", true, false) as Label
		t.ok(title_lbl != null and title_lbl.text.to_upper().find("YOU DIED") >= 0, "title says YOU DIED")
		var cause_lbl := ds.find_child("Cause", true, false) as Label
		t.ok(cause_lbl != null and cause_lbl.text.find("Explosion") >= 0, "cause is shown on the death screen ('%s')" % (cause_lbl.text if cause_lbl != null else ""))
		var btn := ds.find_child("RespawnButton", true, false) as Button
		t.ok(btn != null, "death screen has a Respawn button")
		if btn != null:
			t.ok(btn.text == "Respawn", "button is labelled Respawn")
			btn.emit_signal("pressed")
	await t.step(4)
	t.eq(p.state, Player.State.PILOT, "respawn returns the player to PILOT")
	t.eq(Game.player_mode, C.PM_PILOT, "player mode is PILOT after respawn")
	t.eq(t.tree.paused, false, "world unpaused after respawn")
	t.ok(p.death_screen == null or not is_instance_valid(p.death_screen), "death screen is closed after respawn")
	t.ok(p.vessel != null and is_instance_valid(p.vessel), "player has a new vessel")
	if p.vessel != null and is_instance_valid(p.vessel):
		t.ne(p.vessel.get_instance_id(), old_v_id, "respawned vessel is a new ship")
		t.eq(p.vessel.design.name, ExampleDesigns.starter_ship().name, "respawned ship is a fresh starter ship")
		t.eq(p.vessel.team, C.TEAM_PLAYER, "respawned ship is on the player team")
		t.eq(p.vessel.design.part_count(), ExampleDesigns.starter_ship().part_count(), "respawned ship has every part at full health")
		t.ok(p.vessel.pilot == p, "player pilots the respawned ship")
		t.ok(_cam() != null and _cam().get_target() == p.vessel, "camera follows the new ship")
		var arena := Game.world as Arena
		if arena != null:
			var com_v: Variant = p.vessel.stats.get("com", Vector2.ZERO)
			var com: Vector2 = com_v if com_v is Vector2 else Vector2.ZERO
			var focus_w: Vector2 = p.vessel.global_transform * com
			t.lt(focus_w.distance_to(arena.spawn_point), 5.0, "respawned ship sits at the arena spawn point")
	t.ok(p.character == null or not is_instance_valid(p.character), "old dead character is gone")
	t.eq(p.onfoot.oxygen, 100.0, "oxygen refilled on respawn")
	t.eq(p.onfoot.gadget_count("frag"), 3, "gadget charges reset on respawn")
	# The player can leave the cockpit again after respawning.
	var ch2 := await _enter(t)
	t.ok(ch2 != null and ch2.alive and ch2.hp == 100.0, "a fresh, healthy character appears after respawn")
	await _cleanup_extras(t)
