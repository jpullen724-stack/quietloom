extends RefCounted
## Safe-zone / weapons-stowed combat rule regressions on the real main scene:
##  - CombatRules classifies friendly/non-hostile stations as safe zones and hostile stations,
##    derelicts, normal ships and a null vessel (surface / EVA) as live zones;
##  - on foot inside a friendly station (ExampleDesigns.station() / Meridian Anchorage):
##    weapons_stowed() true, HUD state reports STOWED / SAFE ZONE, LMB/fire, reload, melee,
##    gadgets and weapon slot keys never fire, hit, consume ammo or emit tracers/noise, and a
##    rate-limited "Weapons stowed in friendly station" toast appears; releasing fire leaves no
##    stuck state; an in-progress reload is cancelled on entering the safe zone;
##  - hostile ship interior, hostile (pirate) station and a derelict: not stowed, firing damages
##    targets and consumes ammo as before;
##  - own ship interior: not stowed, firing and reload work;
##  - planet surface / EVA (Character.vessel == null): not stowed, real EVA exit/re-entry works;
##  - station interactions (prompts, hold-to-hack) and pause-and-aim do not get stuck while
##    stowed (a queued pause-aim shot aborts instead of firing or spinning).

const MAIN_SCENE := "res://src/main.tscn"
const DT := 1.0 / 60.0

var _main: Node = null
var _noise: Array = []
var _tracers: Array = []
var _muzzles: Array = []
var _toasts: Array = []
var _extra_vessels: Array = []
var _extra_chars: Array = []
var _saved_auto_pause: Variant = true

func run(t: TestCtx) -> void:
	_saved_auto_pause = Settings.get_value("auto_pause_aim")
	Settings.set_value("auto_pause_aim", false, false)
	Ev.on("noise", _on_noise)
	Ev.on("fx_tracer", _on_tracer)
	Ev.on("fx_muzzle", _on_muzzle)
	Ev.on("toast", _on_toast)
	await t.step(1)
	_main = (load(MAIN_SCENE) as PackedScene).instantiate()
	t.tree.root.add_child(_main)
	await t.step(4)

	await _test_rules_unit(t)
	await _test_friendly_station_stowed(t)
	await _test_hostile_and_derelict_live(t)
	await _test_own_ship_and_surface(t)
	await _test_eva_not_stowed(t)
	await _test_station_interactions_and_pause_aim(t)
	await _test_real_meridian_anchorage(t)

	# --- cleanup ---
	Ev.off("noise", _on_noise)
	Ev.off("fx_tracer", _on_tracer)
	Ev.off("fx_muzzle", _on_muzzle)
	Ev.off("toast", _on_toast)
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

func _on_toast(d: Dictionary) -> void:
	_toasts.append(d)

func _clear_events() -> void:
	_noise.clear()
	_tracers.clear()
	_muzzles.clear()
	_toasts.clear()

func _stowed_toast_count() -> int:
	var n := 0
	for tv: Variant in _toasts:
		if tv is Dictionary and str((tv as Dictionary).get("text", "")) == CombatRules.STOWED_TOAST:
			n += 1
	return n

# =============================================================================================
# Helpers
# =============================================================================================

func _player() -> Player:
	return Game.player as Player

func _world() -> Node2D:
	return Game.world as Node2D

## Gallery test ship: a long straight corridor ending in a cockpit (same as test_onfoot).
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
	var old_pv: Vessel = p.vessel if (p.vessel != null and is_instance_valid(p.vessel)) else null
	if old_pv != null and p.boarding != null and is_instance_valid(p.boarding):
		p.boarding.detach_and_cleanup(old_pv)
	if old_pv != null or p.state == Player.State.ON_FOOT or (p.character != null and is_instance_valid(p.character)):
		p.set_vessel(null)
	await _cleanup_extras(t)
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

## Removes the crew that the real CrewSpawner automatically puts aboard non-player vessels.
func _clear_auto_crew(t: TestCtx, v: Vessel) -> void:
	await t.step(1)
	var inter_v: Variant = v.get_interior()
	if inter_v != null:
		for occ_v: Variant in (inter_v.occupants as Array).duplicate():
			if occ_v is Character:
				var c: Character = occ_v
				if c.alive:
					c.die("test_cleanup")
				if is_instance_valid(c) and c.get_parent() == v:
					c.queue_free()
		v.pilot = null
	await t.step(2)

func _spawn_vessel(design: ShipDesign, xf: Transform2D, team: int, derelict: bool = false) -> Vessel:
	var v := Vessel.new()
	v.name = "TestVessel"
	_world().add_child(v)
	var opts := {"team": team, "pos": xf.origin}
	if derelict:
		opts["derelict"] = true
	v.setup(design, opts)
	v.global_transform = xf
	v.linear_velocity = Vector2.ZERO
	v.angular_velocity = 0.0
	# Real stations are frozen static bodies (inert: no reactor heat / drift).
	if v.kind == "station":
		v.freeze_mode = RigidBody2D.FREEZE_MODE_STATIC
		v.freeze = true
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

func _tile_center(tile: Vector2i) -> Vector2:
	return Vector2((float(tile.x) + 0.5) * float(C.ITILE), (float(tile.y) + 0.5) * float(C.ITILE))

func _free_tiles(inter: ShipInterior) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	for rid_v: Variant in inter.rooms.keys():
		var room: Dictionary = inter.rooms[rid_v]
		for t_v: Variant in room.get("tiles", []):
			var tile: Vector2i = t_v
			if inter.is_walkable(tile) and inter.prop_kind_at(tile) == "" and inter.door_at_tile(tile) == null:
				out.append(tile)
	return out

## Two nearby free walkable tiles in the same room, with a clear straight line between them.
func _two_spots(inter: ShipInterior) -> Dictionary:
	var tiles := _free_tiles(inter)
	for a_v: Vector2i in tiles:
		for b_v: Vector2i in tiles:
			if a_v == b_v:
				continue
			var d: Vector2i = b_v - a_v
			if d.x != 0 and d.y != 0:
				continue
			var steps: int = maxi(absi(d.x), absi(d.y))
			if steps < 1 or steps > 2:
				continue
			var ok := true
			for k in range(1, steps):
				var mid: Vector2i = a_v + Vector2i(signi(d.x) * k, signi(d.y) * k)
				if not inter.is_walkable(mid) or inter.prop_kind_at(mid) != "" or inter.door_at_tile(mid) != null:
					ok = false
					break
			if ok:
				return {"from": _tile_center(a_v), "to": _tile_center(b_v)}
	var one := _tile_center(tiles[0]) if not tiles.is_empty() else Vector2.ZERO
	return {"from": one, "to": one}

## A free walkable tile within interaction reach of a hackable door or prop in `inter`.
func _find_interaction_spot(inter: ShipInterior) -> Dictionary:
	var tiles := _free_tiles(inter)
	for dr: Door in inter.doors:
		if dr.kind != "door" or bool(dr.get("broken")):
			continue
		for tile: Vector2i in tiles:
			var c := _tile_center(tile)
			var d := Hacking.door_dist(dr, c)
			if d > 0.5 and d <= 12.0:
				return {"type": "door", "door": dr, "pos": c}
	for p_v: Variant in inter.props:
		if not (p_v is Dictionary):
			continue
		var prop: Dictionary = p_v as Dictionary
		var kind := str(prop.get("kind", ""))
		if kind != "prop_crate" and kind != "prop_core" and kind != "prop_turret":
			continue
		if kind == "prop_crate" and bool(prop.get("looted", false)):
			continue
		var pt_v: Variant = prop.get("tile", Vector2i.ZERO)
		if not (pt_v is Vector2i):
			continue
		var pt: Vector2i = pt_v
		var best_tile := Vector2i(-1, -1)
		var best_d := INF
		for tile2: Vector2i in tiles:
			var c2 := _tile_center(tile2)
			var d2 := Hacking.point_rect_dist(c2, Hacking.tile_rect(pt))
			if d2 > 0.5 and d2 <= 12.0 and d2 < best_d:
				best_d = d2
				best_tile = tile2
		if best_tile.x >= 0:
			return {"type": kind, "prop": prop, "pos": _tile_center(best_tile)}
	return {}

func _exterior_hatch(inter: ShipInterior) -> Door:
	for dr: Door in inter.doors:
		if dr.kind == "hatch" and dr.tiles.size() > 0 and ((dr.room_b < 0 and dr.room_a >= 0) or (dr.room_a < 0 and dr.room_b >= 0)):
			return dr
	return null

func _hatch_spot_local(inter: ShipInterior, hatch: Door) -> Vector2:
	var inside := hatch.room_a if hatch.room_a >= 0 else hatch.room_b
	var dirs: Array[Vector2i] = [Vector2i(1, 0), Vector2i(0, 1), Vector2i(-1, 0), Vector2i(0, -1)]
	var best := Vector2.INF
	var best_d := INF
	for t_v: Variant in hatch.tiles:
		var t: Vector2i = t_v
		for d: Vector2i in dirs:
			var nb: Vector2i = t + d
			if not inter.is_walkable(nb) or inter.prop_kind_at(nb) != "" or inter.door_at_tile(nb) != null:
				continue
			if inside >= 0 and inter.tile_room_id(nb) != inside:
				continue
			var c := _tile_center(nb)
			var dd := c.distance_squared_to(hatch.pos)
			if dd < best_d:
				best_d = dd
				best = c
	return best

# =============================================================================================
# 1. Pure rule helpers
# =============================================================================================

func _test_rules_unit(t: TestCtx) -> void:
	print("   -- CombatRules classification --")
	var ally_station := _spawn_vessel(ExampleDesigns.station(), Transform2D(0.0, Vector2(8000.0, 0.0)), C.TEAM_MERIDIAN)
	var neutral_station := _spawn_vessel(ExampleDesigns.station(), Transform2D(0.0, Vector2(8600.0, 0.0)), C.TEAM_NEUTRAL)
	var own_station := _spawn_vessel(ExampleDesigns.station(), Transform2D(0.0, Vector2(9200.0, 0.0)), C.TEAM_PLAYER)
	var hostile_station := _spawn_vessel(ExampleDesigns.station(), Transform2D(0.0, Vector2(9800.0, 0.0)), C.TEAM_PIRATE)
	var neutral_ship := _spawn_vessel(ExampleDesigns.starter_ship(), Transform2D(0.0, Vector2(10400.0, 0.0)), C.TEAM_MERIDIAN)
	var derelict_station := _spawn_vessel(ExampleDesigns.station(), Transform2D(0.0, Vector2(11000.0, 0.0)), C.TEAM_NEUTRAL, true)
	await t.step(2)

	t.eq(Inventory.is_station(ally_station), true, "ExampleDesigns.station() is a station")
	t.eq(CombatRules.is_friendly_station(ally_station), true, "allied (Meridian) station is a friendly safe zone")
	t.eq(CombatRules.weapons_stowed_in(ally_station), true, "weapons stowed in an allied station")
	t.eq(CombatRules.is_friendly_station(neutral_station), true, "neutral (non-hostile) station is a safe zone")
	t.eq(CombatRules.is_friendly_station(own_station), true, "player-owned station is a safe zone")
	t.eq(CombatRules.is_friendly_station(hostile_station), false, "pirate station is NOT a safe zone")
	t.eq(CombatRules.is_friendly_station(neutral_ship), false, "a non-station ship is not a safe zone even when allied")
	t.eq(CombatRules.is_friendly_station(derelict_station), false, "a derelict station is not a safe zone")
	t.eq(CombatRules.is_friendly_station(null), false, "null vessel is not a safe zone")
	t.eq(CombatRules.weapons_stowed_for_character(null), false, "null character has no stowed weapons")
	t.eq(CombatRules.station_display_name(ally_station) != "", true, "station display name helper returns a name")

	# A null-vessel character represents planet surface / EVA: never stowed.
	var free_ch := Character.new()
	_world().add_child(free_ch)
	_extra_chars.append(free_ch)
	free_ch.setup("player", C.TEAM_PLAYER, null, Vector2.ZERO)
	await t.step(1)
	t.eq(free_ch.vessel, null, "null-vessel character has vessel == null")
	t.eq(CombatRules.weapons_stowed_for_character(free_ch), false, "planet surface / EVA (vessel null) is not a safe zone")
	t.eq(CombatRules.weapons_stowed_for_character(_spawn_char(ally_station, "player", _tile_center(_free_tiles(ally_station.get_interior())[0]), C.TEAM_PLAYER)), true, "character inside friendly station is stowed")
	await _cleanup_extras(t)

# =============================================================================================
# 2. Friendly station: weapons stowed, no shots/ammo/damage, HUD reports stowed
# =============================================================================================

func _test_friendly_station_stowed(t: TestCtx) -> void:
	print("   -- friendly station: weapons stowed --")
	var p := _player()
	var pv := await _fresh_player_ship(t)
	var ch := await _enter(t)
	if ch == null:
		return
	var onfoot: OnFootPlayer = p.onfoot
	var st := _spawn_vessel(ExampleDesigns.station(), Transform2D(0.0, Vector2(600.0, 0.0)), C.TEAM_MERIDIAN)
	st.set_meta("station_name", "Meridian Anchorage")
	await _clear_auto_crew(t, st)
	var inter: ShipInterior = st.get_interior()
	var spots := _two_spots(inter)
	var from_pos: Vector2 = spots.get("from", Vector2.ZERO)
	var to_pos: Vector2 = spots.get("to", Vector2.ZERO)
	await _place(t, ch, st, from_pos)
	await t.step(2)
	t.eq(ch.vessel, st, "character stands inside the friendly station")
	t.eq(onfoot.weapons_stowed(), true, "weapons_stowed() is true in a friendly station")
	t.eq(CombatRules.weapons_stowed_for_character(ch), true, "CombatRules agrees the character is in a safe zone")
	# HUD helper reports the stowed / safe-zone state instead of a loaded weapon.
	var hs: Dictionary = onfoot.weapon_hud_state()
	t.eq(bool(hs.get("stowed", false)), true, "HUD state reports stowed")
	t.eq(str(hs.get("title", "")), "WEAPONS STOWED", "HUD title is WEAPONS STOWED")
	t.eq(str(hs.get("subtitle", "")), "SAFE ZONE", "HUD subtitle is SAFE ZONE")
	t.eq(str(hs.get("ammo_text", "")), "STOWED", "HUD ammo text is replaced with STOWED")
	t.eq(str(hs.get("weapon_name", "")), "Pistol", "HUD still knows the holstered weapon name")
	t.ok(str(hs.get("status", "")).find("SAFE ZONE") >= 0, "HUD status line names the safe zone")
	t.eq(bool(hs.get("reloading", true)), false, "HUD state is not reloading while stowed")
	# If the HUD node exists, its weapon draw path consumes the same state without error.
	var hud := Game.hud as Hud
	if hud != null:
		t.eq(hud._onfoot_player() == onfoot, true, "HUD resolves the on-foot player")

	var civ := _spawn_char(st, "civilian", to_pos, C.TEAM_NEUTRAL)
	await t.step(2)
	onfoot.set_aim_override_world(st.to_global(to_pos))
	await t.step(2)
	var ammo_pistol_before: int = int(ch.ammo.get("pistol", 0))
	var ammo_smg_before: int = int(ch.ammo.get("smg", 0))
	var hp_before: float = civ.hp
	var part_uid := 0
	for uid_v: Variant in st.hp.keys():
		if float(st.hp[uid_v]) > 0.0:
			part_uid = int(uid_v)
			break
	var part_hp_before: float = float(st.hp.get(part_uid, 0.0))
	var shot_time_before: float = ch.last_shot_time
	var frag_before: int = onfoot.gadget_count("frag")

	# --- LMB / fire via real input: no shot, no ammo, no damage, no noise, toast shown ---
	_clear_events()
	Input.action_press("fire")
	await t.step(12)
	Input.action_release("fire")
	await t.step(3)
	t.eq(_tracers.size(), 0, "holding fire in a friendly station emits no tracer")
	t.eq(_muzzles.size(), 0, "holding fire in a friendly station emits no muzzle flash")
	t.eq(_noise.size(), 0, "holding fire in a friendly station emits no gunshot noise")
	t.eq(int(ch.ammo.get("pistol", 0)), ammo_pistol_before, "fire does not consume pistol ammo")
	t.approx(civ.hp, hp_before, 0.0001, "the civilian NPC takes no damage")
	t.approx(float(st.hp.get(part_uid, 0.0)), part_hp_before, 0.0001, "the station takes no part damage")
	t.approx(ch.last_shot_time, shot_time_before, 0.0001, "last_shot_time does not change")
	t.eq(onfoot.is_reloading(), false, "no reload starts from an empty trigger")
	t.eq(_stowed_toast_count(), 1, "pressing fire shows the 'Weapons stowed in friendly station' toast once")

	# Rate-limited: another press right away does not spam the toast.
	await t.step(1)
	Input.action_press("fire")
	await t.step(2)
	Input.action_release("fire")
	await t.step(2)
	t.eq(_stowed_toast_count(), 1, "stowed toast is rate-limited")
	# After the rate-limit window a new press shows it again.
	await t.step(int(ceil(CombatRules.STOWED_TOAST_INTERVAL * 60.0)) + 5)
	Input.action_press("fire")
	await t.step(2)
	Input.action_release("fire")
	await t.step(2)
	t.eq(_stowed_toast_count(), 2, "stowed toast reappears after the rate-limit window")

	# --- automatic SMG held down: still nothing ---
	onfoot.select_weapon("smg")
	await t.step(1)
	_clear_events()
	Input.action_press("fire")
	await t.step(25)
	Input.action_release("fire")
	await t.step(3)
	t.eq(_tracers.size(), 0, "holding SMG fire in the station emits no tracer")
	t.eq(_noise.size(), 0, "holding SMG fire in the station emits no noise")
	t.eq(int(ch.ammo.get("smg", 0)), ammo_smg_before, "holding SMG fire consumes no ammo")
	t.eq(onfoot.is_reloading(), false, "holding SMG fire does not start a reload")

	# --- direct fire_direction and reload/melee/gadget APIs are blocked too ---
	await t.step(30)
	_clear_events()
	var res: Dictionary = onfoot.fire_direction(Vector2.RIGHT)
	t.eq(bool(res.get("fired", false)), false, "fire_direction returns fired=false while stowed")
	t.eq(str(res.get("blocked", "")), "stowed", "fire_direction reports the stowed block reason")
	t.eq(_tracers.size(), 0, "blocked fire_direction emits no tracer")
	t.eq(int(ch.ammo.get("smg", 0)), ammo_smg_before, "blocked fire_direction consumes no ammo")

	ch.ammo["smg"] = 5
	await t.step(1)
	t.eq(onfoot.start_reload(), false, "start_reload() returns false in a safe zone")
	Input.action_press("reload")
	await t.step(2)
	Input.action_release("reload")
	await t.step(2)
	t.eq(onfoot.is_reloading(), false, "R does not start a reload in a safe zone")
	t.eq(int(ch.ammo.get("smg", 0)), 5, "blocked reload leaves ammo untouched")

	# Melee: a civilian right in front is unharmed (and not knocked out).
	Input.action_press("melee")
	await t.step(2)
	Input.action_release("melee")
	await t.step(2)
	t.eq(onfoot.melee(), null, "melee() returns null while stowed")
	t.approx(civ.hp, hp_before, 0.0001, "melee in a safe zone deals no damage")
	t.eq(civ.knocked_out, false, "melee in a safe zone does not knock out the NPC")
	t.eq(_noise.size(), 0, "blocked melee emits no noise")

	# Gadgets: grenades/breach cannot be used in the safe zone.
	Input.action_press("gadget")
	await t.step(2)
	Input.action_release("gadget")
	await t.step(2)
	t.eq(onfoot.use_gadget(), false, "use_gadget() returns false while stowed")
	t.eq(onfoot.gadget_count("frag"), frag_before, "gadget charges are not consumed")

	# Weapon slot keys never fire while holstered (selecting the holstered weapon is harmless).
	_clear_events()
	Input.action_press("part_3")
	await t.step(2)
	Input.action_release("part_3")
	await t.step(2)
	t.eq(_tracers.size(), 0, "weapon slot key emits no tracer in a safe zone")
	t.eq(_noise.size(), 0, "weapon slot key emits no noise in a safe zone")
	t.eq(int(ch.ammo.get("smg", 0)), 5, "weapon slot key consumes no ammo")
	onfoot.select_weapon("pistol")
	await t.step(1)

	# --- freeing the trigger leaves no stuck state, and entering a safe zone cancels a reload ---
	await _place(t, ch, pv, Vector2(108.0, 12.0))
	await t.step(2)
	t.eq(onfoot.weapons_stowed(), false, "own ship interior is not a safe zone")
	t.eq(bool(onfoot.weapon_hud_state().get("stowed", true)), false, "HUD not stowed in own ship")
	onfoot.select_weapon("smg")
	ch.ammo["smg"] = 5
	await t.step(1)
	t.eq(onfoot.start_reload(), true, "reload starts normally in own ship interior")
	t.ok(onfoot.is_reloading(), "reload is in progress before entering the station")
	await _place(t, ch, st, from_pos)
	await t.step(2)
	t.eq(onfoot.weapons_stowed(), true, "back inside the station weapons are stowed")
	t.eq(onfoot.is_reloading(), false, "entering a safe zone cancels an in-progress reload")
	await t.step(90)
	t.eq(int(ch.ammo.get("smg", 0)), 5, "the cancelled reload never refills ammo later")
	t.eq(bool(onfoot.weapon_hud_state().get("stowed", true)), true, "HUD returns to stowed state")
	onfoot.clear_aim_override()
	await _cleanup_extras(t)

# =============================================================================================
# 3. Hostile vessel, hostile station, derelict: weapons live
# =============================================================================================

func _test_hostile_and_derelict_live(t: TestCtx) -> void:
	print("   -- hostile vessel / hostile station / derelict: firing works --")
	var p := _player()
	await _fresh_player_ship(t)
	var ch := await _enter(t)
	if ch == null:
		return
	var onfoot: OnFootPlayer = p.onfoot

	# --- enemy (pirate) ship interior: same shooting behaviour as before ---
	var enemy := _spawn_vessel(_gallery_design(), Transform2D(0.0, Vector2(500.0, 0.0)), C.TEAM_PIRATE)
	await _clear_auto_crew(t, enemy)
	await _place(t, ch, enemy, Vector2(108.0, 12.0))
	await t.step(2)
	t.eq(onfoot.weapons_stowed(), false, "weapons are live inside a hostile vessel")
	t.eq(CombatRules.weapons_stowed_for_character(ch), false, "CombatRules agrees the hostile vessel is live")
	var hs: Dictionary = onfoot.weapon_hud_state()
	t.eq(bool(hs.get("stowed", true)), false, "HUD is not stowed in a hostile vessel")
	t.eq(str(hs.get("title", "")), "PISTOL", "HUD shows the loaded weapon name in a hostile vessel")
	var pirate := _spawn_char(enemy, "pirate", Vector2(108.0, 22.0))
	await t.step(2)
	# Shotgun: consumes shells (ammo 16 -> 15) and lands all 8 pellets on the nearby pirate.
	onfoot.select_weapon("shotgun")
	onfoot.set_aim_override_world(enemy.to_global(Vector2(108.0, 60.0)))
	await t.step(1)
	var ammo_before: int = int(ch.ammo.get("shotgun", 0))
	t.eq(ammo_before, 16, "shotgun starts with 16 shells")
	_clear_events()
	Input.action_press("fire")
	await t.step(2)
	Input.action_release("fire")
	await t.step(2)
	t.eq(_tracers.size(), 8, "firing in a hostile vessel emits 8 shotgun pellet tracers")
	t.eq(_muzzles.size(), 1, "firing in a hostile vessel emits a muzzle flash")
	t.approx(pirate.hp, 44.0, 0.01, "firing in a hostile vessel deals shotgun pellet damage (8 x 7)")
	t.eq(int(ch.ammo.get("shotgun", 0)), ammo_before - 1, "firing in a hostile vessel consumes one shell")
	var gun_noise := false
	for n_v: Variant in _noise:
		if str((n_v as Dictionary).get("kind", "")) == "gunshot":
			gun_noise = true
	t.eq(gun_noise, true, "firing in a hostile vessel emits gunshot noise")

	# --- hostile (pirate) station: station shape but hostile team => live zone ---
	var pst := _spawn_vessel(ExampleDesigns.station(), Transform2D(0.0, Vector2(900.0, 0.0)), C.TEAM_PIRATE)
	await _clear_auto_crew(t, pst)
	var pinter: ShipInterior = pst.get_interior()
	var pspots := _two_spots(pinter)
	var pfrom: Vector2 = pspots.get("from", Vector2.ZERO)
	var pto: Vector2 = pspots.get("to", Vector2.ZERO)
	await _place(t, ch, pst, pfrom)
	await t.step(2)
	t.eq(Inventory.is_station(pst), true, "pirate station is still recognised as a station")
	t.eq(CombatRules.is_friendly_station(pst), false, "pirate station is not friendly")
	t.eq(onfoot.weapons_stowed(), false, "weapons are live inside a hostile station")
	var ptarget := _spawn_char(pst, "pirate", pto, C.TEAM_PIRATE)
	await t.step(2)
	onfoot.set_aim_override_world(pst.to_global(pto))
	await t.step(65)
	_clear_events()
	Input.action_press("fire")
	await t.step(2)
	Input.action_release("fire")
	await t.step(2)
	t.eq(_tracers.size(), 8, "firing inside a hostile station emits shotgun pellet tracers")
	t.approx(ptarget.hp, 44.0, 0.01, "firing inside a hostile station damages the pirate target")
	t.eq(int(ch.ammo.get("shotgun", 0)), ammo_before - 2, "firing inside a hostile station consumes a shell")

	# --- derelict ship: not a safe zone, firing works ---
	var der := _spawn_vessel(ExampleDesigns.starter_ship(), Transform2D(0.0, Vector2(1300.0, 0.0)), C.TEAM_NEUTRAL, true)
	await _clear_auto_crew(t, der)
	t.eq(der.is_derelict, true, "derelict vessel is flagged as derelict")
	var der_spot := OnFootPlayer.helm_stand_spot(der.get_interior())
	await _place(t, ch, der, der_spot)
	await t.step(2)
	t.eq(onfoot.weapons_stowed(), false, "weapons are live inside a derelict")
	await t.step(65)
	_clear_events()
	var dres: Dictionary = onfoot.fire_direction(Vector2.UP)
	t.eq(bool(dres.get("fired", false)), true, "fire_direction works inside a derelict")
	t.ok(_tracers.size() >= 1, "firing inside a derelict emits a tracer")
	t.eq(int(ch.ammo.get("shotgun", 0)), ammo_before - 3, "firing inside a derelict consumes a shell")
	onfoot.clear_aim_override()
	await _cleanup_extras(t)

# =============================================================================================
# 4. Own ship interior: not stowed, firing + reload work; surface helper covered above
# =============================================================================================

func _test_own_ship_and_surface(t: TestCtx) -> void:
	print("   -- own ship interior: firing and reload still work --")
	var p := _player()
	var v := await _fresh_player_ship(t)
	var ch := await _enter(t)
	if ch == null:
		return
	var onfoot: OnFootPlayer = p.onfoot
	await _place(t, ch, v, Vector2(108.0, 12.0))
	await t.step(2)
	t.eq(onfoot.weapons_stowed(), false, "own ship interior is not stowed")
	var hs: Dictionary = onfoot.weapon_hud_state()
	t.eq(bool(hs.get("stowed", true)), false, "HUD state shows a loaded weapon in own ship")
	t.eq(str(hs.get("title", "n/a")), "PISTOL", "HUD title shows the loaded weapon in own ship")
	t.eq(str(hs.get("ammo_text", "")), onfoot.ammo_text(), "HUD ammo text matches the loaded weapon HUD text")
	var pirate := _spawn_char(v, "pirate", Vector2(108.0, 22.0), C.TEAM_PIRATE)
	await t.step(2)
	onfoot.select_weapon("smg")
	onfoot.set_aim_override_world(v.to_global(Vector2(108.0, 60.0)))
	await t.step(1)
	var ammo_before: int = int(ch.ammo.get("smg", 0))
	t.eq(ammo_before, 90, "SMG starts with 90 rounds")
	_clear_events()
	Input.action_press("fire")
	await t.step(2)
	Input.action_release("fire")
	await t.step(2)
	t.eq(_tracers.size(), 1, "firing in own ship emits a tracer")
	t.approx(pirate.hp, 91.0, 0.01, "firing in own ship damages the boarder (SMG 9)")
	t.eq(int(ch.ammo.get("smg", 0)), ammo_before - 1, "firing in own ship consumes one SMG round")
	# Releasing fire and pressing again fires again (no stuck trigger state).
	await t.step(10)
	_clear_events()
	Input.action_press("fire")
	await t.step(2)
	Input.action_release("fire")
	await t.step(2)
	t.eq(_tracers.size(), 1, "a second press after release fires again in own ship")
	t.approx(pirate.hp, 82.0, 0.01, "second shot deals damage as before (82 hp left)")
	t.eq(int(ch.ammo.get("smg", 0)), ammo_before - 2, "second shot consumes another SMG round")
	# Reload still works in own ship.
	ch.ammo["smg"] = 12
	await t.step(1)
	Input.action_press("reload")
	await t.step(2)
	Input.action_release("reload")
	await t.step(2)
	t.eq(onfoot.is_reloading(), true, "R starts a reload in own ship")
	await t.step(80)
	t.eq(onfoot.is_reloading(), false, "reload finishes after 1.2 s in own ship")
	t.eq(int(ch.ammo.get("smg", 0)), int(OnFootData.START_AMMO.get("smg", 0)), "reload refills the weapon to starting rounds")
	# Surface / EVA style null vessel is not stowed (also covered in the unit test).
	ch.set_vessel(null, v.global_position)
	await t.step(1)
	t.eq(onfoot.weapons_stowed(), false, "character with vessel == null is not stowed")
	onfoot.clear_aim_override()
	await _cleanup_extras(t)

# =============================================================================================
# 5. EVA: not stowed, existing exit/re-entry behaviour preserved
# =============================================================================================

func _test_eva_not_stowed(t: TestCtx) -> void:
	print("   -- EVA spacewalk: not stowed, exit/re-entry preserved --")
	var p := _player()
	var v := await _fresh_player_ship(t, ExampleDesigns.pathfinder_ship())
	var ch := await _enter(t)
	if ch == null:
		return
	var onfoot: OnFootPlayer = p.onfoot
	var inter: ShipInterior = v.get_interior()
	var hatch := _exterior_hatch(inter)
	t.ok(hatch != null, "Pathfinder has an exterior airlock hatch")
	if hatch == null:
		await _cleanup_extras(t)
		return
	var spot := _hatch_spot_local(inter, hatch)
	t.ok(spot.is_finite(), "found a walkable tile next to the airlock hatch")
	await _place(t, ch, v, spot)
	await t.step(3)
	t.eq(onfoot.weapons_stowed(), false, "not stowed inside own Pathfinder")
	t.ok(p.prompt_text().find("Exit to spacewalk") >= 0, "hatch prompt offers the spacewalk (got '%s')" % p.prompt_text())
	await _tap_action(t, "interact")
	t.eq(onfoot.eva_active, true, "F at the hatch enters EVA")
	t.eq(ch.vessel, null, "Character.vessel is null during EVA")
	t.eq(onfoot.is_eva_outside(), true, "is_eva_outside() is true during EVA")
	t.eq(onfoot.weapons_stowed(), false, "weapons are not stowed during EVA")
	t.eq(bool(onfoot.weapon_hud_state().get("stowed", true)), false, "HUD is not stowed during EVA")
	# Existing EVA behaviour: weapons are not handled by the EVA tick; pressing fire is harmless.
	var ammo_before: int = int(ch.ammo.get("pistol", 0))
	_clear_events()
	Input.action_press("fire")
	await t.step(4)
	Input.action_release("fire")
	await t.step(2)
	t.eq(_tracers.size(), 0, "EVA fire press does not emit interior tracers")
	t.eq(int(ch.ammo.get("pistol", 0)), ammo_before, "EVA fire press does not consume ammo")
	t.eq(onfoot.is_reloading(), false, "EVA fire press does not start a reload")
	# Re-enter through the hatch.
	onfoot._place_character_world(onfoot.eva_hatch_world_pos() + onfoot.eva_outward_world * 10.0)
	onfoot.eva_vel = Vector2.ZERO
	await t.step(3)
	t.ok(p.prompt_text().find("Re-enter ship") >= 0, "near the hatch the prompt offers re-entry (got '%s')" % p.prompt_text())
	await _tap_action(t, "interact")
	t.eq(onfoot.eva_active, false, "F re-enters the ship and clears eva_active")
	t.eq(ch.vessel, v, "Character belongs to the Pathfinder again")
	t.eq(onfoot.weapons_stowed(), false, "not stowed after EVA re-entry")
	await _cleanup_extras(t)

# =============================================================================================
# 6. Station interactions + pause-and-aim while stowed
# =============================================================================================

func _test_station_interactions_and_pause_aim(t: TestCtx) -> void:
	print("   -- station interactions and pause-aim while stowed --")
	var p := _player()
	await _fresh_player_ship(t)
	var ch := await _enter(t)
	if ch == null:
		return
	var onfoot: OnFootPlayer = p.onfoot
	var st := _spawn_vessel(ExampleDesigns.station(), Transform2D(0.0, Vector2(600.0, 0.0)), C.TEAM_MERIDIAN)
	await _clear_auto_crew(t, st)
	var inter: ShipInterior = st.get_interior()

	# --- interaction prompts + hold-to-hack still work while guns are stowed ---
	var spot: Dictionary = _find_interaction_spot(inter)
	if spot.is_empty():
		t.ok(false, "friendly station has a hackable door/prop")
		await _cleanup_extras(t)
		return
	var spot_pos: Vector2 = spot.get("pos", Vector2.ZERO)
	await _place(t, ch, st, spot_pos)
	await t.step(3)
	t.eq(onfoot.weapons_stowed(), true, "still stowed during station interaction test")
	var prompt := onfoot.prompt_text()
	t.ok(prompt.begins_with("Hold ") and prompt.find(":") >= 0, "hold interaction prompt still shows while stowed (got '%s')" % prompt)
	# Use the target the station scan actually selected (a nearer prop can win over the door).
	var target: Dictionary = onfoot.current_interaction()
	var tgt_type := str(target.get("type", ""))
	t.ok(tgt_type == "door" or tgt_type == "crate" or tgt_type == "reactor" or tgt_type == "turret", "station scan picked a hackable target (%s)" % tgt_type)
	var door: Door = target.get("door", null) if tgt_type == "door" else null
	var prop_v: Variant = target.get("prop", {})
	var prop: Dictionary = prop_v if prop_v is Dictionary else {}
	var door_locked_before: bool = door.locked if door != null else false
	var crate_looted_before: bool = bool(prop.get("looted", false)) if not prop.is_empty() else false
	_clear_events()
	Input.action_press("interact")
	await t.step(20)
	t.eq(onfoot.is_hacking(), true, "holding F starts the hack while guns are stowed (%s)" % tgt_type)
	var hold_duration := 1.2
	match tgt_type:
		"door":
			hold_duration = Hacking.TIME_DOOR
		"crate":
			hold_duration = Hacking.TIME_CRATE
		"reactor":
			hold_duration = Hacking.TIME_REACTOR
		"turret":
			hold_duration = Hacking.TIME_TURRET
	var extra_frames: int = int(ceil(hold_duration * 60.0)) + 8 - 20
	if extra_frames > 0:
		await t.step(extra_frames)
	Input.action_release("interact")
	await t.step(3)
	t.eq(onfoot.is_hacking(), false, "hack is no longer active after releasing F")
	if door != null:
		t.eq(door.locked != door_locked_before, true, "hacking a station door still toggles its lock while stowed")
	elif tgt_type == "crate":
		t.eq(bool(prop.get("looted", false)) != crate_looted_before, true, "searching a station crate still loots it while stowed")
	elif tgt_type == "reactor":
		t.approx(st.power_mult, Hacking.REACTOR_POWER_MULT, 0.0001, "hacking a station reactor still scrams it while stowed")
	else:
		t.eq(onfoot.weapons_stowed(), true, "still stowed after the station hack")
	t.eq(onfoot.weapons_stowed(), true, "interaction did not change the safe-zone state")
	# Prompts/walking still work after the hack.
	var spots := _two_spots(inter)
	var from_pos: Vector2 = spots.get("from", Vector2.ZERO)
	var to_pos: Vector2 = spots.get("to", Vector2.ZERO)
	await _place(t, ch, st, from_pos)
	await t.step(2)

	# --- pause-and-aim: a queued shot aborts cleanly instead of firing or staying stuck ---
	var pa: PauseAim = p.pause_aim
	pa.cancel_all()
	onfoot.select_weapon("pistol")
	await t.step(1)
	onfoot.set_aim_override_world(st.to_global(to_pos))
	var civ := _spawn_char(st, "civilian", to_pos, C.TEAM_NEUTRAL)
	await t.step(2)
	var ammo_before: int = int(ch.ammo.get("pistol", 0))
	var civ_hp_before: float = civ.hp
	_clear_events()
	t.eq(pa.enter_pause(), true, "pause-and-aim can still be entered in a safe zone")
	t.eq(pa.queue_shot_at(st.to_global(to_pos)), true, "a shot can be queued in the pause-aim UI")
	pa.request_execute()
	await t.step(30)
	t.eq(pa.is_busy(), false, "a stowed queued shot aborts instead of spinning in pause-aim")
	t.eq(t.tree.paused, false, "the tree is unpaused after the stowed shot aborts")
	t.eq(pa.queue_size(), 0, "the pause-aim queue is empty after the abort")
	t.eq(_tracers.size(), 0, "the aborted pause-aim shot emits no tracer")
	t.eq(_muzzles.size(), 0, "the aborted pause-aim shot emits no muzzle flash")
	t.eq(_noise.size(), 0, "the aborted pause-aim shot emits no noise")
	t.eq(int(ch.ammo.get("pistol", 0)), ammo_before, "the aborted pause-aim shot consumes no ammo")
	t.approx(civ.hp, civ_hp_before, 0.0001, "the aborted pause-aim shot does no damage")
	t.eq(onfoot.is_reloading(), false, "no reload state left behind")
	# After leaving the safe zone firing works again immediately (no stuck trigger/state).
	pa.cancel_all()
	onfoot.clear_aim_override()
	await _cleanup_extras(t)

# =============================================================================================
# 7. Real home station (Meridian Anchorage): stowed on foot
# =============================================================================================

func _test_real_meridian_anchorage(t: TestCtx) -> void:
	print("   -- real Meridian Anchorage (galaxy main): stowed --")
	# Free the arena main instance and boot the galaxy mode main for the real home station.
	var p0 := _player()
	if p0 != null and p0.onfoot != null and is_instance_valid(p0.onfoot):
		p0.onfoot.clear_aim_override()
	await _cleanup_extras(t)
	if _main != null and is_instance_valid(_main):
		_main.queue_free()
	await t.step(4)
	_clear_events()
	_main = (load(MAIN_SCENE) as PackedScene).instantiate()
	_main.set("forced_mode", "galaxy")
	t.tree.root.add_child(_main)
	await t.step(6)
	_main.call("new_game", Galaxy.DEFAULT_SEED, 0)
	await t.step(4)
	var p := _player()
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
	var st: Vessel = Game.system.station_list[0] as Vessel
	t.ok(st != null and is_instance_valid(st), "new_game built the home station")
	if st == null:
		return
	t.eq(Game.system.sid, Galaxy.HOME_ID, "home system is Meridian Anchorage (HOME_ID)")
	t.eq(CombatRules.station_display_name(st), "Meridian Station", "home station is Meridian Station")
	t.eq(Inventory.is_station(st), true, "Meridian Anchorage is recognised as a station")
	t.eq(CombatRules.is_friendly_station(st), true, "Meridian Anchorage is a friendly safe zone")
	var ch := await _enter(t)
	if ch == null:
		return
	var onfoot: OnFootPlayer = p.onfoot
	await _clear_auto_crew(t, st)
	var inter: ShipInterior = st.get_interior()
	var spots := _two_spots(inter)
	var from_pos: Vector2 = spots.get("from", Vector2.ZERO)
	var to_pos: Vector2 = spots.get("to", Vector2.ZERO)
	await _place(t, ch, st, from_pos)
	await t.step(2)
	t.eq(ch.vessel, st, "character is inside Meridian Anchorage")
	t.eq(onfoot.weapons_stowed(), true, "weapons are stowed inside Meridian Anchorage")
	var hs: Dictionary = onfoot.weapon_hud_state()
	t.eq(bool(hs.get("stowed", false)), true, "HUD reports stowed in Meridian Anchorage")
	t.eq(str(hs.get("subtitle", "")), "SAFE ZONE", "HUD shows SAFE ZONE in Meridian Anchorage")
	var civ := _spawn_char(st, "civilian", to_pos, C.TEAM_NEUTRAL)
	await t.step(2)
	onfoot.set_aim_override_world(st.to_global(to_pos))
	await t.step(2)
	var ammo_before: int = int(ch.ammo.get("pistol", 0))
	var hp_before: float = civ.hp
	_clear_events()
	Input.action_press("fire")
	await t.step(15)
	Input.action_release("fire")
	await t.step(3)
	t.eq(_tracers.size(), 0, "cannot shoot inside Meridian Anchorage")
	t.eq(_noise.size(), 0, "no gunshot noise inside Meridian Anchorage")
	t.eq(int(ch.ammo.get("pistol", 0)), ammo_before, "no ammo consumed inside Meridian Anchorage")
	t.approx(civ.hp, hp_before, 0.0001, "no NPC damage inside Meridian Anchorage")
	t.ok(_stowed_toast_count() >= 1, "pressing fire shows the stowed toast inside Meridian Anchorage")
	onfoot.clear_aim_override()
	await _cleanup_extras(t)
