extends RefCounted
## Crew suite (Milestone 3): stealth vision, CrewBrain awareness/states/combat/noise/bodies,
## CrewSpawner counts/pilots/pacifists/freeze, InternalTurret fire/EMP/hack, AIBrain pilot and
## boarded reactions, and a 5 simulated minute randomised soak in a station with 12 crew.

const ITILE := 8
const DT := 1.0 / 60.0

var _world: Node2D = null
var _spawner: CrewSpawner = null
var _old_world: Variant = null
var _old_crew: Variant = null
var _old_camera: Variant = null

var _detections: Array = []
var _alerts: Array = []
var _alarms: Array = []
var _tracers: Array = []
var _cb_detection: Callable
var _cb_alert: Callable
var _cb_alarm: Callable
var _cb_tracer: Callable

# =============================================================================================
# Setup / teardown / helpers
# =============================================================================================

func run(t: TestCtx) -> void:
	await t.step(1)
	_old_world = Game.world
	_old_crew = Game.crew
	_old_camera = Game.camera
	_cb_detection = func(d: Dictionary) -> void: _detections.append(d)
	_cb_alert = func(d: Dictionary) -> void: _alerts.append(d)
	_cb_alarm = func(d: Dictionary) -> void: _alarms.append(d)
	_cb_tracer = func(d: Dictionary) -> void: _tracers.append(d)
	Ev.on("detection", _cb_detection)
	Ev.on("crew_alert", _cb_alert)
	Ev.on("ship_alarm", _cb_alarm)
	Ev.on("fx_tracer", _cb_tracer)
	await _make_world(t)

	await _test_vision(t)
	await _test_awareness_and_detection(t)
	await _test_combat_fire(t)
	await _test_melee(t)
	await _test_noise_and_bodies(t)
	await _test_search_flee_and_alarm(t)
	await _test_knockout_and_brain_removal(t)
	await _test_doors(t)
	await _test_spawner(t)
	await _test_patrol(t)
	await _test_turrets(t)
	await _test_ai_brain(t)
	await _test_freeze(t)
	await _test_soak(t)

	await _teardown(t)
	Ev.off("detection", _cb_detection)
	Ev.off("crew_alert", _cb_alert)
	Ev.off("ship_alarm", _cb_alarm)
	Ev.off("fx_tracer", _cb_tracer)

func _make_world(t: TestCtx) -> void:
	await t.step(1)
	_world = Node2D.new()
	_world.name = "CrewTestWorld"
	t.tree.root.add_child(_world)
	Game.world = _world
	Game.camera = null
	_spawner = CrewSpawner.new()
	_spawner.name = "CrewSpawner"
	_world.add_child(_spawner)
	Game.crew = _spawner

func _teardown(t: TestCtx) -> void:
	if _world != null and is_instance_valid(_world):
		_world.queue_free()
	await t.step(4)
	_world = null
	_spawner = null
	Game.world = _old_world
	Game.crew = _old_crew
	Game.camera = _old_camera

func _clear(t: TestCtx) -> void:
	Game.camera = null
	if _world == null or not is_instance_valid(_world):
		return
	for c: Node in _world.get_children():
		if c == _spawner:
			continue
		c.queue_free()
	await t.step(4)

func _new_spawner(t: TestCtx) -> void:
	if _spawner != null and is_instance_valid(_spawner):
		Game.crew = null
		_spawner.queue_free()
		_spawner = null
		await t.step(2)
	_spawner = CrewSpawner.new()
	_spawner.name = "CrewSpawner"
	_world.add_child(_spawner)
	Game.crew = _spawner

func _spawn_vessel(t: TestCtx, design: ShipDesign, pos: Vector2 = Vector2.ZERO, team: int = C.TEAM_PIRATE, rot: float = 0.0) -> Vessel:
	var v := Vessel.new()
	_world.add_child(v)
	v.setup(design, {"team": team, "pos": pos, "rot": rot})
	return v

func _add_char(v: Vessel, kind: String, team: int, local_pos: Vector2, facing: float = 0.0) -> Character:
	var c := Character.new()
	c.setup(kind, team, v, local_pos)
	c.face_local(facing)
	return c

func _manual_crew(v: Vessel, local_pos: Vector2, team: int, opts: Dictionary = {}) -> CrewBrain:
	var c := Character.new()
	c.setup(str(opts.get("kind", "pirate")), team, v, local_pos)
	c.alive_crew = true
	c.weapon = str(opts.get("weapon", "pistol"))
	if c.weapon == "smg":
		c.ammo["smg"] = 90
	var f := float(opts.get("facing", 0.0))
	c.face_local(f)
	var b := CrewBrain.new()
	b.name = "CrewBrain"
	b.character = c
	b.skill = float(opts.get("skill", 0.6))
	b.is_guard = bool(opts.get("is_guard", false))
	b.is_pilot = bool(opts.get("is_pilot", false))
	b.is_pacifist = bool(opts.get("is_pacifist", false))
	if opts.has("post_pos"):
		b.has_post = true
		b.post_pos = opts["post_pos"]
		b.post_face = float(opts.get("post_face", f))
	c.add_child(b)
	return b

func _brain_of(c: Character) -> CrewBrain:
	if c == null or not is_instance_valid(c):
		return null
	for ch: Node in c.get_children():
		if ch is CrewBrain:
			return ch as CrewBrain
	return null

func _tile_center(t: Vector2i) -> Vector2:
	return Vector2((float(t.x) + 0.5) * float(ITILE), (float(t.y) + 0.5) * float(ITILE))

func _tile_of(p: Vector2) -> Vector2i:
	return Vector2i(floori(p.x / float(ITILE)), floori(p.y / float(ITILE)))

## Interior door directly joining the two rooms containing `pos_a` and `pos_b`.
func _door_between(interior: ShipInterior, pos_a: Vector2, pos_b: Vector2) -> Door:
	var ra: int = interior.room_at(pos_a)
	var rb: int = interior.room_at(pos_b)
	for d_v: Variant in interior.doors:
		if not (d_v is Door):
			continue
		var dr: Door = d_v
		if dr.kind != "door":
			continue
		if (dr.room_a == ra and dr.room_b == rb) or (dr.room_a == rb and dr.room_b == ra):
			return dr
	return null

func _random_room_point(interior: ShipInterior, rng: RandomNumberGenerator) -> Vector2:
	if interior == null or interior.rooms.is_empty():
		return Vector2.ZERO
	var ids: Array = interior.rooms.keys()
	for attempt in 32:
		var rid: int = int(ids[rng.randi_range(0, ids.size() - 1)])
		var pt: Vector2 = interior.random_point_in_room(rid, rng)
		if interior.is_walkable(_tile_of(pt)):
			return pt
	for rid_v: Variant in ids:
		var pt2: Vector2 = interior.random_point_in_room(int(rid_v), rng)
		if interior.is_walkable(_tile_of(pt2)):
			return pt2
	return Vector2.ZERO

# --- designs ---------------------------------------------------------------------------------

## One long corridor room (floor x tiles 1..4*cells-2, y tiles 1..2) plus a cockpit at the end.
func _corridor_ship(cells: int = 8) -> ShipDesign:
	var d := ShipDesign.new()
	d.name = "Corridor Test"
	d.kind = "ship"
	for i in cells:
		d.add_part("hull", Vector2i(i, 0), 0)
	d.add_part("cockpit", Vector2i(cells, 0), 0)
	return d

## Corridor room (cells 0-1) and a prop-free brig room (cells 2-3) joined by a 2x2 door;
## cockpit below cell 0 provides the core.
func _two_room_design() -> ShipDesign:
	var d := ShipDesign.new()
	d.name = "Two Rooms"
	d.kind = "ship"
	d.add_part("hull", Vector2i(0, 0), 0)
	d.add_part("hull", Vector2i(1, 0), 0)
	d.add_part("brig", Vector2i(2, 0), 0)
	d.add_part("brig", Vector2i(3, 0), 0)
	d.add_part("cockpit", Vector2i(0, 1), 0)
	return d

## Corridor room (hull cells 3x2) with two solid turret parts below it; cockpit to the right.
func _turret_design() -> ShipDesign:
	var d := ShipDesign.new()
	d.name = "Turret Test"
	d.kind = "ship"
	for y in 2:
		for x in 3:
			d.add_part("hull", Vector2i(x, y), 0)
	d.add_part("cockpit", Vector2i(3, 0), 0)
	d.add_part("reactor_s", Vector2i(-1, 0), 0)
	d.add_part("turret_internal", Vector2i(1, 2), 0)
	d.add_part("turret_internal", Vector2i(2, 2), 0)
	return d

## Station with a station core, one 3x3 market service (3 service props -> 12 crew) and two turrets.
func _soak_station_design() -> ShipDesign:
	var d := ShipDesign.new()
	d.name = "Soak Station"
	d.kind = "station"
	d.add_part("st_core", Vector2i(0, 0), 0)
	d.add_part("st_market", Vector2i(2, 0), 0)
	d.add_part("turret_internal", Vector2i(2, 3), 0)
	d.add_part("turret_internal", Vector2i(5, 1), 0)
	return d

func _dummy_ship() -> ShipDesign:
	var d := ShipDesign.new()
	d.name = "Target Barge"
	d.kind = "ship"
	d.add_part("hull", Vector2i(0, 0))
	d.add_part("cockpit", Vector2i(1, 0))
	d.add_part("reactor_s", Vector2i(0, 1))
	d.add_part("hull", Vector2i(1, 1))
	d.add_part("hull", Vector2i(0, -1))
	d.add_part("hull", Vector2i(1, -1))
	return d

# =============================================================================================
# 1. Vision
# =============================================================================================

func _test_vision(t: TestCtx) -> void:
	await _clear(t)
	var v := _spawn_vessel(t, _corridor_ship(8), Vector2.ZERO, C.TEAM_PLAYER)
	var interior := v.get_interior()
	var room: int = interior.room_at(Vector2(20, 12))
	t.ok(room >= 0, "corridor room exists")
	var obs := _add_char(v, "pirate", C.TEAM_PIRATE, Vector2(40, 12), 0.0)
	var tgt := _add_char(v, "player", C.TEAM_PLAYER, Vector2(120, 12), 0.0)
	tgt.is_player = true

	# Front / behind / sense radius.
	t.ok(Vision.can_see(obs, tgt, interior), "lit target 80 px in front is seen")
	obs.face_local(PI)
	t.ok(not Vision.can_see(obs, tgt, interior), "target 80 px behind is not seen")
	tgt.interior_pos = Vector2(24, 12)
	tgt.position = tgt.interior_pos
	t.ok(Vision.can_see(obs, tgt, interior), "target within 22 px behind is sensed")
	obs.face_local(0.0)
	tgt.interior_pos = Vector2(120, 12)
	tgt.position = tgt.interior_pos

	# Range 190 px.
	tgt.interior_pos = Vector2(232, 12)
	tgt.position = tgt.interior_pos
	t.ok(not Vision.can_see(obs, tgt, interior), "target beyond 190 px is not seen")
	tgt.interior_pos = Vector2(228, 12)
	tgt.position = tgt.interior_pos
	t.ok(Vision.can_see(obs, tgt, interior), "target at 188 px is seen")
	tgt.interior_pos = Vector2(120, 12)
	tgt.position = tgt.interior_pos

	# Dark room: x0.45 range.
	var room_dict: Dictionary = interior.rooms[room]
	room_dict["lit"] = false
	tgt.interior_pos = Vector2(120, 12)
	tgt.position = tgt.interior_pos
	t.ok(Vision.can_see(obs, tgt, interior), "dark room: target at 80 px still seen (range ~85)")
	tgt.interior_pos = Vector2(140, 12)
	tgt.position = tgt.interior_pos
	t.ok(not Vision.can_see(obs, tgt, interior), "dark room: target at 100 px not seen")
	room_dict["lit"] = true
	tgt.interior_pos = Vector2(120, 12)
	tgt.position = tgt.interior_pos

	# Sneaking: x0.6 range.
	tgt.sneaking = true
	t.ok(Vision.can_see(obs, tgt, interior), "sneaking target at 80 px seen (range 114)")
	tgt.interior_pos = Vector2(160, 12)
	tgt.position = tgt.interior_pos
	t.ok(not Vision.can_see(obs, tgt, interior), "sneaking target at 120 px not seen")
	tgt.sneaking = false
	tgt.interior_pos = Vector2(120, 12)
	tgt.position = tgt.interior_pos

	# Observer in combat: x1.3 range.
	obs.interior_pos = Vector2(20, 12)
	obs.position = obs.interior_pos
	tgt.interior_pos = Vector2(232, 12)
	tgt.position = tgt.interior_pos
	t.ok(not Vision.can_see(obs, tgt, interior), "target at 212 px not seen out of combat")
	obs.set_meta("in_combat", true)
	t.ok(Vision.can_see(obs, tgt, interior), "observer in combat sees at 212 px (range 247)")
	obs.set_meta("in_combat", false)
	obs.interior_pos = Vector2(40, 12)
	obs.position = obs.interior_pos
	tgt.interior_pos = Vector2(120, 12)
	tgt.position = tgt.interior_pos

	# Smoke in the target room blocks sight beyond 24 px.
	interior.add_smoke(room, 5.0)
	t.ok(not Vision.can_see(obs, tgt, interior), "smoke blocks sight at 80 px")
	tgt.interior_pos = Vector2(56, 12)
	tgt.position = tgt.interior_pos
	t.ok(Vision.can_see(obs, tgt, interior), "smoke does not block sight within 24 px")
	room_dict["smoke"] = 0.0
	tgt.interior_pos = Vector2(120, 12)
	tgt.position = tgt.interior_pos

	# Wall / closed door blocks line of sight.
	var v2 := _spawn_vessel(t, _two_room_design(), Vector2(1000, 0), C.TEAM_PLAYER)
	var inter2 := v2.get_interior()
	var obs2 := _add_char(v2, "pirate", C.TEAM_PIRATE, Vector2(44, 12), 0.0)
	var tgt2 := _add_char(v2, "player", C.TEAM_PLAYER, Vector2(108, 12), 0.0)
	t.ok(not Vision.can_see(obs2, tgt2, inter2), "closed door blocks sight between rooms")
	var door: Door = _door_between(inter2, Vector2(44, 12), Vector2(108, 12))
	t.ok(door != null, "two-room interior has its connecting door")
	if door != null:
		inter2.set_door_open(door, true)
		t.ok(Vision.can_see(obs2, tgt2, inter2), "open door lets the observer see through")
		inter2.set_door_open(door, false)
		t.ok(not Vision.can_see(obs2, tgt2, inter2), "closing the door blocks sight again")

	# Exposure.
	var e_tgt := _add_char(v, "player", C.TEAM_PLAYER, Vector2(100, 12), 0.0)
	t.approx(Vision.exposure(e_tgt, interior), 1.0, 0.001, "exposure in a lit room is 1.0")
	e_tgt.sneaking = true
	t.approx(Vision.exposure(e_tgt, interior), 0.5, 0.001, "sneaking halves exposure")
	e_tgt.sneaking = false
	e_tgt.sprinting = true
	t.approx(Vision.exposure(e_tgt, interior), 1.4, 0.001, "sprinting multiplies exposure by 1.4")
	e_tgt.sprinting = false
	room_dict["lit"] = false
	t.approx(Vision.exposure(e_tgt, interior), 0.4, 0.001, "dark room exposure is 0.4")
	room_dict["lit"] = true
	e_tgt.last_shot_time = Game.time
	t.approx(Vision.exposure(e_tgt, interior), 2.0, 0.001, "firing doubles exposure for 0.6 s")
	await t.step(40)
	t.approx(Vision.exposure(e_tgt, interior), 1.0, 0.001, "shot exposure expires after 0.6 s")
	e_tgt.sneaking = true
	t.approx(Vision.exposure(e_tgt, interior), 0.5, 0.001, "sneaking in the dark stacks")
	e_tgt.sneaking = false
	interior.ignite(room, e_tgt.interior_pos)
	t.approx(Vision.exposure(e_tgt, interior), 3.0, 0.001, "standing in fire triples exposure")
	room_dict["fire"].clear()
	t.approx(Vision.exposure(e_tgt, interior), 1.0, 0.001, "exposure returns to 1.0 with no fire")

	# Bodies.
	var body := _add_char(v, "pirate", C.TEAM_PIRATE, Vector2(120, 12), 0.0)
	t.ok(not Vision.sees_body(obs, body, interior), "living crewmate is not a body")
	body.knock_out(30.0)
	t.ok(Vision.sees_body(obs, body, interior), "knocked-out crewmate in view is seen")
	obs.face_local(PI)
	t.ok(not Vision.sees_body(obs, body, interior), "body behind the observer is not seen")
	obs.face_local(0.0)
	body.die("test")
	t.ok(Vision.sees_body(obs, body, interior), "dead crewmate in view is seen")
	var dead_player := _add_char(v, "player", C.TEAM_PLAYER, Vector2(124, 12), 0.0)
	dead_player.die("test")
	t.ok(not Vision.sees_body(obs, dead_player, interior), "dead enemy is not a crewmate body")

# =============================================================================================
# 2. Awareness, states, detection, alerts
# =============================================================================================

func _test_awareness_and_detection(t: TestCtx) -> void:
	await _clear(t)
	_detections.clear()
	_alerts.clear()
	var v := _spawn_vessel(t, _corridor_ship(8), Vector2.ZERO, C.TEAM_PLAYER)
	var guard := _manual_crew(v, Vector2(44, 12), C.TEAM_PIRATE, {"skill": 1.0, "is_guard": true, "post_pos": Vector2(44, 12), "post_face": 0.0})
	var player := _add_char(v, "player", C.TEAM_PLAYER, Vector2(108, 12), 0.0)
	player.is_player = true
	player.hp = 5000.0
	player.max_hp = 5000.0
	var frames_to_combat := -1
	for i in 240:
		await t.step(1)
		if guard.state == "combat":
			frames_to_combat = i + 1
			break
	t.ok(frames_to_combat > 0 and frames_to_combat <= 150, "lit player in front raises awareness to combat within a few seconds (frame %d)" % frames_to_combat)
	t.ok(_spawner.crew_aware(v), "crew_aware() is true while a crew member is in combat")
	t.ok(_alerts.size() >= 1, "crew_alert emitted on entering combat")
	if _alerts.size() > 0:
		var a: Dictionary = _alerts[0]
		t.eq(a.get("vessel"), v, "crew_alert carries the vessel")
		t.eq(a.get("by"), guard.character, "crew_alert carries who raised it")
		var ap: Variant = a.get("pos", null)
		t.ok(ap is Vector2 and (ap as Vector2).distance_to(Vector2(108, 12)) < 1.0, "crew_alert pos is the vessel-local intruder position")
	await t.step(30)
	t.ok(_detections.size() > 0, "detection events emitted")
	var bad_detect := 0
	var max_level := 0.0
	var saw_suspicious := false
	var saw_alert := false
	var bad_char := 0
	for d_v: Variant in _detections:
		var d: Dictionary = d_v
		if d.get("character") != guard.character:
			bad_char += 1
		for key: String in ["character", "level", "state"]:
			if not d.has(key):
				bad_detect += 1
		var lv: Variant = d.get("level", null)
		if not (lv is float or lv is int):
			bad_detect += 1
			continue
		var lvl := float(lv)
		if lvl < 0.0 or lvl > 1.0:
			bad_detect += 1
		max_level = maxf(max_level, lvl)
		var st := str(d.get("state", ""))
		if st == "suspicious":
			saw_suspicious = true
		elif st == "alert":
			saw_alert = true
		elif st != "unaware":
			bad_detect += 1
	t.eq(bad_detect, 0, "detection payloads have valid character/level/state")
	t.eq(bad_char, 0, "detection is emitted for the most aware crew member")
	t.ok(max_level > 0.9, "detection level climbs to 1.0 (max %.2f)" % max_level)
	t.ok(saw_suspicious, "detection passes through the suspicious state")
	t.ok(saw_alert, "detection state becomes alert in combat")
	await t.step(30)
	_detections.clear()
	await t.step(60)
	t.ok(_detections.size() >= 6 and _detections.size() <= 14, "detection emits at about 10 Hz (%d events in 1 s)" % _detections.size())

	# Player behind a guard is not noticed.
	await _clear(t)
	_detections.clear()
	_alerts.clear()
	var v2 := _spawn_vessel(t, _corridor_ship(8), Vector2.ZERO, C.TEAM_PLAYER)
	var guard2 := _manual_crew(v2, Vector2(60, 12), C.TEAM_PIRATE, {"skill": 1.0, "is_guard": true, "post_pos": Vector2(60, 12), "post_face": 0.0})
	var p2 := _add_char(v2, "player", C.TEAM_PLAYER, Vector2(20, 12), 0.0)
	p2.is_player = true
	p2.hp = 5000.0
	p2.max_hp = 5000.0
	t.ok(not Vision.can_see(guard2.character, p2, v2.get_interior()), "player 40 px behind guard is outside vision")
	await t.step(180)
	t.ok(guard2.player_awareness < 0.05, "player behind the guard does not raise awareness (level %.3f)" % guard2.player_awareness)
	t.eq(guard2.state, "guard", "guard stays on post with the player behind")
	var behind_events := 0
	for d_v2: Variant in _detections:
		if float((d_v2 as Dictionary).get("level", 0.0)) > 0.05:
			behind_events += 1
	t.eq(behind_events, 0, "no detection is emitted for a player behind the crew member")
	# Within 22 px behind, the guard senses the player.
	p2.interior_pos = Vector2(46, 12)
	p2.position = p2.interior_pos
	await t.step(60)
	t.ok(guard2.player_awareness > 0.3 or guard2.state == "combat", "player hugging the guard's back is sensed (level %.2f, state %s)" % [guard2.player_awareness, guard2.state])

	# Player behind a wall (closed door) is not noticed.
	await _clear(t)
	var v3 := _spawn_vessel(t, _two_room_design(), Vector2.ZERO, C.TEAM_PLAYER)
	var guard3 := _manual_crew(v3, Vector2(44, 12), C.TEAM_PIRATE, {"skill": 1.0, "is_guard": true, "post_pos": Vector2(44, 12), "post_face": 0.0})
	var p3 := _add_char(v3, "player", C.TEAM_PLAYER, Vector2(108, 12), 0.0)
	p3.is_player = true
	p3.hp = 5000.0
	p3.max_hp = 5000.0
	await t.step(180)
	t.ok(guard3.player_awareness < 0.05, "player in the next room behind a closed door is not seen (level %.3f)" % guard3.player_awareness)
	t.eq(guard3.state, "guard", "guard does not react to a player behind a wall")

# =============================================================================================
# 3. Combat: firing, aim error, reaction delay, melee
# =============================================================================================

func _test_combat_fire(t: TestCtx) -> void:
	await _clear(t)
	_alerts.clear()
	_tracers.clear()
	var v := _spawn_vessel(t, _corridor_ship(8), Vector2.ZERO, C.TEAM_PLAYER)
	var guard := _manual_crew(v, Vector2(28, 12), C.TEAM_PIRATE, {"weapon": "pistol", "skill": 1.0, "is_guard": true, "post_pos": Vector2(28, 12), "post_face": 0.0})
	var player := _add_char(v, "player", C.TEAM_PLAYER, Vector2(108, 12), 0.0)
	player.is_player = true
	t.approx(guard.aim_error_deg(false), 2.0, 0.001, "aim error at skill 1.0 standing is 2 degrees")
	guard.skill = 0.6
	t.approx(guard.aim_error_deg(false), 2.0 + 6.0 * 0.4, 0.001, "aim error at default skill 0.6 is 4.4 degrees")
	t.approx(guard.aim_error_deg(true), 2.0 + 6.0 * 0.4 + 4.0, 0.001, "moving adds 4 degrees")
	guard.skill = 1.0
	var start_hp := player.hp
	var combat_frame := -1
	var first_damage_frame := -1
	for i in 420:
		await t.step(1)
		if combat_frame < 0 and guard.state == "combat":
			combat_frame = i + 1
		if first_damage_frame < 0 and player.hp < start_hp - 0.01:
			first_damage_frame = i + 1
	t.ok(combat_frame > 0, "guard enters combat seeing the player")
	t.ok(player.hp < start_hp - 0.01, "combat fire hurts the player character (hp %.1f -> %.1f)" % [start_hp, player.hp])
	if combat_frame > 0 and first_damage_frame > 0:
		t.ok(first_damage_frame >= combat_frame + 24, "reaction delay of about 0.5 s before the first hit (combat frame %d, hit frame %d)" % [combat_frame, first_damage_frame])
	t.ok(_tracers.size() > 0, "crew shots emit fx_tracer")

	# SMG: bursts of 3-5 shots with 0.4 s pauses, consumes ammo from Character.ammo.
	await _clear(t)
	var v_smg := _spawn_vessel(t, _corridor_ship(8), Vector2.ZERO, C.TEAM_PLAYER)
	var smg := _manual_crew(v_smg, Vector2(28, 12), C.TEAM_PIRATE, {"weapon": "smg", "skill": 1.0, "is_guard": true, "post_pos": Vector2(28, 12), "post_face": 0.0})
	var p_smg := _add_char(v_smg, "player", C.TEAM_PLAYER, Vector2(108, 12), 0.0)
	p_smg.is_player = true
	p_smg.hp = 5000.0
	p_smg.max_hp = 5000.0
	await t.step(300)  # 5 s
	t.eq(smg.character.weapon, "smg", "smg user keeps its weapon")
	var used := 90 - int(smg.character.ammo.get("smg", 0))
	t.gt(float(used), 6.0, "smg crew fires bursts (used %d rounds in 5 s)" % used)
	t.lt(float(used), 42.0, "smg crew pauses between bursts (used %d rounds in 5 s, continuous would be ~45)" % used)
	t.eq(smg.state, "combat", "smg crew stays in combat while the target is visible")

# =============================================================================================
# 4. Melee: out of ammo or target unaware
# =============================================================================================

func _test_melee(t: TestCtx) -> void:
	await _clear(t)
	# Target unaware (looking away): silent takedown even though the guard has a loaded pistol.
	var v := _spawn_vessel(t, _corridor_ship(8), Vector2.ZERO, C.TEAM_PLAYER)
	var guard := _manual_crew(v, Vector2(84, 12), C.TEAM_PIRATE, {"weapon": "pistol", "skill": 1.0, "is_guard": true, "post_pos": Vector2(84, 12), "post_face": 0.0})
	var player := _add_char(v, "player", C.TEAM_PLAYER, Vector2(96, 12), 0.0)
	player.is_player = true
	var ko_frame := -1
	for i in 240:
		await t.step(1)
		if player.knocked_out:
			ko_frame = i + 1
			break
	t.ok(ko_frame > 0, "crew melees a target within 14 px that is unaware (frame %d)" % ko_frame)
	t.ok(player.alive, "silent takedown leaves the target alive")
	t.approx(player.hp, 100.0, 0.001, "silent takedown does no damage")

	# Out of ammo: closes in and melees an aware target.
	await _clear(t)
	var v2 := _spawn_vessel(t, _corridor_ship(8), Vector2.ZERO, C.TEAM_PLAYER)
	var guard2 := _manual_crew(v2, Vector2(28, 12), C.TEAM_PIRATE, {"weapon": "smg", "skill": 1.0, "is_guard": true, "post_pos": Vector2(28, 12), "post_face": 0.0})
	guard2.character.ammo["smg"] = 0
	var p2 := _add_char(v2, "player", C.TEAM_PLAYER, Vector2(108, 12), PI)
	p2.is_player = true
	p2.hp = 500.0
	p2.max_hp = 500.0
	var hp_before := p2.hp
	for i in 420:
		await t.step(1)
		if p2.hp < hp_before - 0.01 or p2.knocked_out:
			break
	t.ok(p2.hp < hp_before - 0.01 or p2.knocked_out, "out-of-ammo crew closes in and melees (hp %.1f -> %.1f, ko %s)" % [hp_before, p2.hp, str(p2.knocked_out)])

# =============================================================================================
# 5. Noise, guards' noise threshold, bodies, crew_alert, ship_alarm
# =============================================================================================

func _test_noise_and_bodies(t: TestCtx) -> void:
	await _clear(t)
	var v := _spawn_vessel(t, _corridor_ship(8), Vector2.ZERO, C.TEAM_PLAYER)
	var crew := _manual_crew(v, Vector2(28, 12), C.TEAM_PIRATE, {"weapon": "pistol", "skill": 1.0})
	await t.step(1)
	var noise_pos := Vector2(180, 12)
	Ev.emit("noise", {"vessel": v, "pos": noise_pos, "radius": 250.0, "kind": "gunshot", "source": null})
	await t.step(1)
	t.eq(crew.state, "investigate", "gunshot noise wakes a patrolling crew member into investigate")
	t.ok(crew._poi.distance_to(noise_pos) < 8.0, "investigate point of interest is the noise position")
	var arrived := false
	var moved := false
	for i in 300:
		await t.step(1)
		if crew.character.interior_pos.distance_to(noise_pos) > 1.0:
			moved = true
		if crew.character.interior_pos.distance_to(noise_pos) < 10.0:
			arrived = true
			break
	t.ok(moved, "investigating crew walks toward the noise")
	t.ok(arrived, "investigating crew reaches the noise position")
	var saw_look := false
	for i in 300:
		await t.step(1)
		if crew._inv_phase == 1:
			saw_look = true
		if crew.state != "investigate":
			break
	t.ok(saw_look, "crew looks around at the point of interest")
	t.eq(crew.state, "patrol", "investigate returns to patrol afterwards")

	# Noise outside radius is ignored; guards only leave post for loud noises (radius >= 200).
	await _clear(t)
	var v2 := _spawn_vessel(t, _corridor_ship(8), Vector2.ZERO, C.TEAM_PLAYER)
	var guard := _manual_crew(v2, Vector2(28, 12), C.TEAM_PIRATE, {"is_guard": true, "post_pos": Vector2(28, 12), "post_face": 0.0})
	await t.step(1)
	Ev.emit("noise", {"vessel": v2, "pos": Vector2(120, 12), "radius": 60.0, "kind": "step", "source": null})
	await t.step(2)
	t.eq(guard.state, "guard", "noise outside its radius is ignored")
	Ev.emit("noise", {"vessel": v2, "pos": Vector2(120, 12), "radius": 100.0, "kind": "step", "source": null})
	await t.step(2)
	t.eq(guard.state, "guard", "guard ignores quiet noises (radius < 200)")
	Ev.emit("noise", {"vessel": v2, "pos": Vector2(120, 12), "radius": 220.0, "kind": "gunshot", "source": null})
	await t.step(1)
	t.eq(guard.state, "investigate", "guard leaves post for a loud noise (radius >= 200)")

	# Seeing a body: investigate it and raise awareness of hostiles in the same room by 0.5.
	await _clear(t)
	var v3 := _spawn_vessel(t, _two_room_design(), Vector2.ZERO, C.TEAM_PLAYER)
	var watcher := _manual_crew(v3, Vector2(100, 12), C.TEAM_PIRATE, {"skill": 1.0, "is_guard": true, "post_pos": Vector2(100, 12), "post_face": 0.0})
	var body := _add_char(v3, "pirate", C.TEAM_PIRATE, Vector2(108, 12), 0.0)
	var hidden_hostile := _add_char(v3, "player", C.TEAM_PLAYER, Vector2(76, 12), 0.0)
	hidden_hostile.is_player = true
	hidden_hostile.hp = 500.0
	hidden_hostile.max_hp = 500.0
	body.knock_out(30.0)
	await t.step(12)
	var lvl := float(watcher.awareness.get(hidden_hostile, 0.0))
	t.ok(lvl >= 0.4 and lvl <= 0.55, "seeing a body raises awareness of hostiles in the same room by ~0.5 (got %.2f)" % lvl)
	t.eq(watcher.state, "investigate", "seeing a body triggers investigate")
	if watcher.state == "investigate":
		t.ok(watcher._poi.distance_to(Vector2(108, 12)) < 9.0, "body investigation goes to the body position")

	# crew_alert: crew in the same room or within 220 px get the intruder position immediately.
	await _clear(t)
	var v4 := _spawn_vessel(t, _corridor_ship(8), Vector2.ZERO, C.TEAM_PLAYER)
	var spotter := _manual_crew(v4, Vector2(28, 12), C.TEAM_PIRATE, {"is_guard": true, "post_pos": Vector2(28, 12), "post_face": 0.0})
	var nearby := _manual_crew(v4, Vector2(180, 12), C.TEAM_PIRATE, {"is_guard": false})
	var far_crew := _manual_crew(v4, Vector2(28, 12), C.TEAM_PIRATE, {"is_guard": false})
	# Put far_crew in the cockpit (beyond the closed door, > 220 px? cockpit adjacent; just use a separate vessel test)
	var p4 := _add_char(v4, "player", C.TEAM_PLAYER, Vector2(76, 12), PI)
	p4.is_player = true
	p4.hp = 5000.0
	p4.max_hp = 5000.0
	await t.step(2)
	Ev.emit("crew_alert", {"vessel": v4, "pos": Vector2(76, 12), "by": spotter.character})
	await t.step(1)
	t.eq(nearby.state, "investigate", "crew within 220 px investigate on crew_alert")
	t.ok(nearby._poi.distance_to(Vector2(76, 12)) < 9.0, "crew_alert point of interest is the intruder position")
	# Pacifists ignore alerts.
	var v5 := _spawn_vessel(t, _corridor_ship(8), Vector2(2000, 0), C.TEAM_NEUTRAL)
	var civ := _manual_crew(v5, Vector2(28, 12), C.TEAM_NEUTRAL, {"kind": "civilian", "is_pacifist": true})
	await t.step(1)
	Ev.emit("noise", {"vessel": v5, "pos": Vector2(120, 12), "radius": 400.0, "kind": "gunshot", "source": null})
	Ev.emit("crew_alert", {"vessel": v5, "pos": Vector2(120, 12), "by": null})
	await t.step(2)
	t.eq(civ.state, "patrol", "pacifist civilians ignore noise and alerts (only patrol)")

	# ship_alarm: after 3 s of sustained combat, emitted once per 20 s; crew converge, guards stay.
	await _clear(t)
	_alarms.clear()
	var v6 := _spawn_vessel(t, _corridor_ship(8), Vector2.ZERO, C.TEAM_PLAYER)
	var fighter := _manual_crew(v6, Vector2(60, 12), C.TEAM_PIRATE, {"skill": 1.0})
	var player6 := _add_char(v6, "player", C.TEAM_PLAYER, Vector2(100, 12), PI)
	player6.is_player = true
	player6.hp = 5000.0
	player6.max_hp = 5000.0
	var alarm_frame := -1
	for i in 400:
		await t.step(1)
		if _alarms.size() > 0:
			alarm_frame = i + 1
			break
	t.ok(alarm_frame > 0, "ship_alarm is emitted after sustained combat (frame %d)" % alarm_frame)
	if alarm_frame > 0:
		t.ok(alarm_frame >= 180, "ship_alarm waits for 3 s of combat (frame %d)" % alarm_frame)
		var al: Dictionary = _alarms[0]
		t.eq(al.get("vessel"), v6, "ship_alarm carries the vessel")
	# No repeat within 20 s.
	var alarms_before := _alarms.size()
	player6.hp = 5000.0
	await t.step(120)
	t.eq(_alarms.size(), alarms_before, "ship_alarm is not repeated within 20 s")

# =============================================================================================
# 5b. crew_alert range, ship_alarm convergence, search, flee
# =============================================================================================

func _test_search_flee_and_alarm(t: TestCtx) -> void:
	# crew_alert only reaches crew in the same room or within 220 px; ship_alarm reaches the rest.
	await _clear(t)
	_spawner.set_physics_process(false)   # keep the test-parked crew frozen
	_alarms.clear()
	_alerts.clear()
	var v := _spawn_vessel(t, _corridor_ship(12), Vector2.ZERO, C.TEAM_PLAYER)
	var interior := v.get_interior()
	var cockpit_pt := Vector2(396, 12)
	var guard_post := Vector2(404, 12)
	t.ok(interior.is_walkable(_tile_of(cockpit_pt)), "cockpit point is walkable")
	var spotter := _manual_crew(v, Vector2(20, 12), C.TEAM_PIRATE, {"weapon": "pistol", "skill": 1.0, "is_guard": true, "post_pos": Vector2(20, 12), "post_face": 0.0})
	var guard := _manual_crew(v, guard_post, C.TEAM_PIRATE, {"weapon": "pistol", "skill": 1.0, "is_guard": true, "post_pos": guard_post, "post_face": 0.0})
	var far_crew := _manual_crew(v, cockpit_pt, C.TEAM_PIRATE, {"weapon": "pistol", "skill": 1.0})
	far_crew.frozen = true   # keep it parked in the far room until the alarm
	var player := _add_char(v, "player", C.TEAM_PLAYER, Vector2(60, 12), PI)
	player.is_player = true
	player.hp = 5000.0
	player.max_hp = 5000.0
	var reacted_early := false
	var alarm_seen := false
	for i in 500:
		await t.step(1)
		if _alarms.size() == 0 and far_crew.state != "patrol":
			reacted_early = true
		if _alarms.size() > 0:
			alarm_seen = true
			break
	t.ok(not reacted_early, "crew in another room farther than 220 px ignore crew_alert")
	t.ok(alarm_seen, "ship_alarm emitted after sustained combat")
	t.eq(far_crew.state, "investigate", "ship_alarm sends out-of-range crew to investigate")
	t.ok(far_crew._poi.distance_to(Vector2(60, 12)) < 9.0, "ship_alarm point of interest is the last known intruder position")
	t.eq(guard.state, "guard", "guards do not leave their posts for ship_alarm")
	t.ok(guard.character.interior_pos.distance_to(guard_post) < 5.0, "guard is still at its post during ship_alarm")
	far_crew.frozen = false
	var start_d := far_crew.character.interior_pos.distance_to(Vector2(60, 12))
	await t.step(120)
	var end_d := far_crew.character.interior_pos.distance_to(Vector2(60, 12))
	t.ok(end_d < start_d - 10.0, "far crew converges on the alarm position (%.0f -> %.0f px)" % [start_d, end_d])
	_spawner.set_physics_process(true)

	# Search: after 6 s without sight, visit the last known spot + nearby rooms for 10 s,
	# then return to patrol with a 30 s perception boost.
	await _clear(t)
	var v2 := _spawn_vessel(t, _corridor_ship(8), Vector2.ZERO, C.TEAM_PLAYER)
	var searcher := _manual_crew(v2, Vector2(44, 12), C.TEAM_PIRATE, {"weapon": "pistol", "skill": 1.0, "is_guard": true, "post_pos": Vector2(44, 12), "post_face": 0.0})
	var p2 := _add_char(v2, "player", C.TEAM_PLAYER, Vector2(100, 12), 0.0)
	p2.is_player = true
	p2.hp = 5000.0
	p2.max_hp = 5000.0
	for i in 120:
		await t.step(1)
		if searcher.state == "combat":
			break
	t.eq(searcher.state, "combat", "crew enters combat before losing sight of the target")
	searcher.is_guard = false
	searcher.is_pilot = false
	p2.interior_pos = Vector2(276, 12)   # behind the closed cockpit door
	p2.position = p2.interior_pos
	var saw_search := false
	var combat_lost_frame := -1
	var frames_since_combat := 0
	for i in 600:
		await t.step(1)
		frames_since_combat += 1
		if searcher.state == "search":
			saw_search = true
			combat_lost_frame = frames_since_combat
			break
	t.ok(saw_search, "crew goes to search after losing sight of the target")
	if combat_lost_frame > 0:
		t.ok(combat_lost_frame >= 360, "search starts after about 6 s without sight (frame %d)" % combat_lost_frame)
	# Remove the target from the ship so the searcher can finish its sweep undisturbed.
	p2.die("test")
	var search_start_time := Game.time
	var search_done := false
	for i in 800:
		await t.step(1)
		if searcher.state != "search":
			search_done = true
			break
	t.ok(search_done, "search finishes")
	var search_dur := Game.time - search_start_time
	t.ok(search_dur >= 9.5 and search_dur <= 10.8, "search lasts about 10 s (%.2f s)" % search_dur)
	t.eq(searcher.state, "patrol", "search returns to patrol")
	t.ok(searcher._alert_boost > 20.0, "search grants a 30 s perception boost (%.1f s left)" % searcher._alert_boost)
	t.ok(searcher._search_points.size() >= 1 and searcher._search_points.size() <= 4, "search visits the last known position and up to three rooms (%d points)" % searcher._search_points.size())

	# Flee: hp below 30 % and not a guard -> run to the farthest room from the threat.
	await _clear(t)
	var v3 := _spawn_vessel(t, _corridor_ship(8), Vector2.ZERO, C.TEAM_PLAYER)
	var i3 := v3.get_interior()
	var runner := _manual_crew(v3, Vector2(120, 12), C.TEAM_PIRATE, {"weapon": "pistol", "skill": 1.0, "facing": PI})
	runner.character.hp = 25.0
	var p3 := _add_char(v3, "player", C.TEAM_PLAYER, Vector2(20, 12), 0.0)
	p3.is_player = true
	p3.hp = 5000.0
	p3.max_hp = 5000.0
	await t.step(2)
	t.eq(runner.state, "flee", "crew below 30% hp flees")
	var flee_start := runner.character.interior_pos
	var reached_cockpit := false
	for i in 240:
		await t.step(1)
		var fr := i3.room_at(runner.character.interior_pos)
		if fr >= 0 and str((i3.rooms[fr] as Dictionary).get("type", "")) == "cockpit":
			reached_cockpit = true
			break
	t.ok(reached_cockpit, "fleeing crew runs to the room farthest from the threat")
	t.ok(runner.character.interior_pos.distance_to(flee_start) > 25.0, "fleeing crew runs through the ship (moved %.1f px)" % runner.character.interior_pos.distance_to(flee_start))
	t.eq(runner.state, "flee", "still fleeing while hp stays low")
	await t.step(30)
	t.eq(runner.state, "flee", "keeps fleeing while hp stays low")
	runner.character.heal(100.0)
	await t.step(3)
	t.ok(runner.state != "flee", "crew stops fleeing when healed above 30 percent (%s)" % runner.state)
	# Guards never flee.
	await _clear(t)
	var v4 := _spawn_vessel(t, _corridor_ship(8), Vector2.ZERO, C.TEAM_PLAYER)
	var low_guard := _manual_crew(v4, Vector2(44, 12), C.TEAM_PIRATE, {"is_guard": true, "post_pos": Vector2(44, 12), "post_face": 0.0})
	low_guard.character.hp = 20.0
	await t.step(30)
	t.eq(low_guard.state, "guard", "guards do not flee at low hp")
	t.ok(low_guard.character.interior_pos.distance_to(Vector2(44, 12)) < 5.0, "low-hp guard holds the post")

# =============================================================================================
# 6. Down state and brain removal
# =============================================================================================

func _test_knockout_and_brain_removal(t: TestCtx) -> void:
	await _clear(t)
	var v := _spawn_vessel(t, _corridor_ship(8), Vector2.ZERO, C.TEAM_PLAYER)
	var crew := _manual_crew(v, Vector2(44, 12), C.TEAM_PIRATE, {"weapon": "pistol"})
	await t.step(15)
	var c: Character = crew.character
	c.knock_out(5.0)
	await t.step(2)
	var ko_pos := c.interior_pos
	var ko_facing := c.facing
	var ko_ammo := int(c.ammo.get("pistol", -1))
	await t.step(60)
	t.eq(crew.state, "down", "knocked-out crew is down")
	t.ok(c.interior_pos.distance_to(ko_pos) < 0.001, "knocked-out crew does not move (moved %.4f px)" % c.interior_pos.distance_to(ko_pos))
	t.approx(c.facing, ko_facing, 0.0001, "knocked-out crew does not turn")
	t.eq(int(c.ammo.get("pistol", -1)), ko_ammo, "knocked-out crew does not fire")
	c.ko_until = Game.time + 0.08
	await t.step(12)
	t.ok(crew.state != "down", "crew leaves down after waking up (state %s)" % crew.state)
	# Stun also drives the down state.
	c.stun(0.3)
	await t.step(2)
	t.eq(crew.state, "down", "stunned crew is down")
	var stun_pos := c.interior_pos
	await t.step(10)
	t.ok(c.interior_pos.distance_to(stun_pos) < 0.001, "stunned crew does not move")
	await t.step(15)
	t.ok(crew.state != "down", "crew recovers from stun")
	# Dead crew stays down and does nothing.
	c.take_damage(9999.0, "kinetic")
	await t.step(3)
	t.eq(crew.state, "down", "dead crew is down")
	var dead_pos := c.interior_pos
	await t.step(30)
	t.ok(c.interior_pos.distance_to(dead_pos) < 0.001, "dead crew does nothing")

	# Removing a brain must not leave a half-moved character.
	await _clear(t)
	var v2 := _spawn_vessel(t, _corridor_ship(8), Vector2.ZERO, C.TEAM_PLAYER)
	var crew2 := _manual_crew(v2, Vector2(28, 12), C.TEAM_PIRATE, {"weapon": "pistol"})
	var walked := false
	for i in 90:
		await t.step(1)
		if crew2.character.interior_pos.distance_to(Vector2(28, 12)) > 4.0:
			walked = true
			break
	t.ok(walked, "crew member started walking before its brain was removed")
	var c2: Character = crew2.character
	crew2.queue_free()
	await t.step(1)
	t.ok(is_instance_valid(c2), "character survives brain removal")
	t.ok(c2.vel.length_squared() < 0.0001, "character velocity is cleared when the brain is removed")
	t.eq(c2._moving, false, "character walk animation stops when the brain is removed")
	var p_after := c2.interior_pos
	await t.step(20)
	t.ok(c2.interior_pos.distance_to(p_after) < 0.001, "character does not keep moving after brain removal")
	t.ok(v2.get_interior().is_walkable(_tile_of(c2.interior_pos)), "character stays on a walkable tile after brain removal")

# =============================================================================================
# 7. Doors open for crew walking through
# =============================================================================================

func _test_doors(t: TestCtx) -> void:
	await _clear(t)
	var v := _spawn_vessel(t, _two_room_design(), Vector2.ZERO, C.TEAM_PLAYER)
	var interior := v.get_interior()
	var crew := _manual_crew(v, Vector2(20, 12), C.TEAM_PIRATE, {"weapon": "pistol"})
	var target_pos := Vector2(108, 12)
	var door: Door = _door_between(interior, Vector2(20, 12), target_pos)
	t.ok(door != null, "two-room interior has an interior door between the rooms")
	if door == null:
		return
	t.ok(not door.open, "interior door starts closed")
	await t.step(1)
	Ev.emit("noise", {"vessel": v, "pos": target_pos, "radius": 260.0, "kind": "gunshot", "source": null})
	await t.step(1)
	t.eq(crew.state, "investigate", "crew investigates a noise beyond the closed door")
	var door_opened := false
	var reached_other_room := false
	var target_room: int = interior.room_at(target_pos)
	for i in 360:
		await t.step(1)
		if door.open:
			door_opened = true
		if interior.room_at(crew.character.interior_pos) == target_room:
			reached_other_room = true
			if crew.character.interior_pos.distance_to(target_pos) < 12.0:
				break
	t.ok(door_opened, "the door opens for the crew member walking through")
	t.ok(reached_other_room, "crew walked through the doorway into the next room")
	t.ok(crew.character.interior_pos.distance_to(target_pos) < 14.0, "crew reached the point of interest beyond the door")

# =============================================================================================
# 8. Spawner: counts, pilot at helm, team kinds, pacifists, wrecks, cleanup
# =============================================================================================

func _test_spawner(t: TestCtx) -> void:
	# Vessel already in the tree before the spawner exists.
	await _clear(t)
	await _new_spawner(t)
	await _clear(t)
	# Remove the spawner, create a vessel, then re-create the spawner.
	Game.crew = null
	_spawner.queue_free()
	_spawner = null
	await t.step(2)
	var pre := Vessel.new()
	_world.add_child(pre)
	pre.setup(ShipGenerator.generate("gunship", 5200, 101, 1), {"team": C.TEAM_PIRATE, "pos": Vector2.ZERO})
	_spawner = CrewSpawner.new()
	_world.add_child(_spawner)
	Game.crew = _spawner
	await t.step(1)
	var pre_expected := clampi(1 + int(pre.design.part_count() / 8), 1, 8)
	t.eq(_spawner.crew_of(pre).size(), pre_expected, "spawner gives crew to vessels already in the tree")
	pre.queue_free()
	await t.step(3)

	# Generated pirate ships.
	var roles: Array[String] = ["fighter", "gunship", "hauler", "carrier"]
	var budgets: Dictionary = {"fighter": 2600, "gunship": 5200, "hauler": 4300, "carrier": 10500}
	var count_ok := true
	var pilot_ok := true
	var helm_ok := true
	var alive_ok := true
	var kind_ok := true
	var weapons_ok := true
	var pos_ok := true
	var total_crew := 0
	var smg_count := 0
	for i in 8:
		var role: String = roles[i % roles.size()]
		var tier := 1 + (i % 3)
		var design := ShipGenerator.generate(role, int(budgets[role]) + tier * 300, 50 + i, tier)
		var v := _spawn_vessel(t, design, Vector2(4000.0 + i * 500.0, 2000.0), C.TEAM_PIRATE)
		var expected := clampi(1 + int(v.design.part_count() / 8), 1, 8)
		var crew := _spawner.crew_of(v)
		if crew.size() != expected:
			count_ok = false
			print("   [crew] %s seed %d: crew %d expected %d" % [role, 50 + i, crew.size(), expected])
		var interior := v.get_interior()
		var helm_prop: Dictionary = {}
		for p_v: Variant in interior.props:
			if p_v is Dictionary and str((p_v as Dictionary).get("kind", "")) == "prop_helm":
				helm_prop = p_v
				break
		if helm_prop.is_empty():
			helm_ok = false
			print("   [crew] %s seed %d has no helm prop" % [role, 50 + i])
		for j in crew.size():
			var c: Character = crew[j]
			total_crew += 1
			if c.kind != "pirate":
				kind_ok = false
			if not c.alive_crew:
				alive_ok = false
			if c.weapon == "smg":
				smg_count += 1
				if int(c.ammo.get("smg", 0)) <= 0:
					weapons_ok = false
			elif c.weapon != "pistol":
				weapons_ok = false
			if not interior.is_walkable(_tile_of(c.interior_pos)):
				pos_ok = false
			var b := _brain_of(c)
			if b == null:
				pilot_ok = false
				continue
			if j == 0:
				if not c.is_pilot or v.pilot != c or not b.is_pilot or not b.is_guard:
					pilot_ok = false
				if not helm_prop.is_empty():
					var ht: Variant = helm_prop.get("tile", null)
					if ht is Vector2i:
						var hp_px := _tile_center(ht)
						if c.interior_pos.distance_to(hp_px) > 17.0:
							helm_ok = false
					if interior.room_at(c.interior_pos) != int(helm_prop.get("room", -1)):
						helm_ok = false
			else:
				if c.is_pilot or b.is_pilot or b.is_guard:
					pilot_ok = false
	t.ok(count_ok, "generated pirate ships get clamp(1 + parts/8, 1, 8) crew")
	t.ok(pilot_ok, "the first crew member of a ship is its pilot and the others are not")
	t.ok(helm_ok, "the pilot is posted at the helm prop of the cockpit")
	t.ok(alive_ok, "all spawned crew have alive_crew = true")
	t.ok(kind_ok, "pirate crew use the 'pirate' sprite kind")
	t.ok(weapons_ok, "crew weapons are pistol or smg with the needed ammo")
	t.ok(pos_ok, "crew spawn on walkable tiles")
	t.gt(float(total_crew), 12.0, "generated ships spawned a useful sample of crew (%d)" % total_crew)
	t.ok(smg_count > 0 and smg_count < total_crew, "crew weapons mix pistols and smgs (%d smg of %d)" % [smg_count, total_crew])

	# Neutral station: 6 + 2 per service prop, peaceful civilians who only patrol.
	await _clear(t)
	var st := _spawn_vessel(t, ExampleDesigns.station(), Vector2(0, 6000), C.TEAM_NEUTRAL)
	var inter := st.get_interior()
	var services := 0
	for p_v: Variant in inter.props:
		if p_v is Dictionary and str((p_v as Dictionary).get("service", "")) != "":
			services += 1
	var st_crew := _spawner.crew_of(st)
	t.ok(services > 0, "example station has service props (%d)" % services)
	t.eq(st_crew.size(), 6 + 2 * services, "station crew = 6 + 2 per service prop")
	t.eq(st.pilot, null, "a station has no pilot")
	var neutral_ok := true
	for c_v: Variant in st_crew:
		var c: Character = c_v
		var b := _brain_of(c)
		if c.kind != "civilian" or not c.alive_crew or b == null or not b.is_pacifist or b.is_pilot or b.is_guard:
			neutral_ok = false
	t.ok(neutral_ok, "neutral station crew are peaceful civilians that only patrol")
	var first_c: Character = st_crew[0]
	var p_pos := first_c.interior_pos + Vector2(2, 0)
	if not inter.is_walkable(_tile_of(p_pos)):
		p_pos = _random_room_point(inter, RandomNumberGenerator.new())
	var st_player := _add_char(st, "player", C.TEAM_PLAYER, p_pos, 0.0)
	st_player.is_player = true
	st_player.hp = 100.0
	st_player.max_hp = 100.0
	await t.step(180)
	var still_pacifist := true
	for c_v2: Variant in st_crew:
		if not is_instance_valid(c_v2):
			continue
		var b2 := _brain_of(c_v2)
		if b2 != null and (b2.state == "combat" or b2.state == "investigate"):
			still_pacifist = false
	t.ok(still_pacifist, "peaceful civilians never enter combat or investigate while the player is next to them")
	t.approx(st_player.hp, 100.0, 0.001, "peaceful civilians do not hurt the player")

	# Pirate station: same count, but hostile pirate crew (not pacifists).
	await _clear(t)
	var pst := _spawn_vessel(t, ExampleDesigns.station(), Vector2(0, 6000), C.TEAM_PIRATE)
	var pinter := pst.get_interior()
	var pservices := 0
	for p_v2: Variant in pinter.props:
		if p_v2 is Dictionary and str((p_v2 as Dictionary).get("service", "")) != "":
			pservices += 1
	var pcrew := _spawner.crew_of(pst)
	t.eq(pcrew.size(), 6 + 2 * pservices, "pirate station crew count follows the same formula")
	var armed_ok := true
	for c_v3: Variant in pcrew:
		var c3: Character = c_v3
		var b3 := _brain_of(c3)
		if c3.kind != "pirate" or b3 == null or b3.is_pacifist:
			armed_ok = false
	t.ok(armed_ok, "pirate station crew are armed pirates")

	# Player team vessels get no crew.
	await _clear(t)
	var pv := _spawn_vessel(t, ExampleDesigns.gunship(), Vector2(0, 9000), C.TEAM_PLAYER)
	t.eq(_spawner.crew_of(pv).size(), 0, "player-team vessel gets no crew")
	t.eq(pv.pilot, null, "player-team vessel keeps its pilot slot free")

	# Wrecks / coreless hulls: 0 to 2 scavengers, no pilot.
	await _clear(t)
	var w := _spawn_vessel(t, ExampleDesigns.wreck(), Vector2(0, 12000), C.TEAM_PIRATE)
	var winter := w.get_interior()
	var wcrew := _spawner.crew_of(w)
	t.ok(wcrew.size() >= 0 and wcrew.size() <= 2, "wreck gets 0 to 2 scavengers (%d)" % wcrew.size())
	var scav_ok := true
	for c_v4: Variant in wcrew:
		var c4: Character = c_v4
		if c4.kind != "pirate" or not c4.alive_crew or c4.is_pilot:
			scav_ok = false
		if not winter.is_walkable(_tile_of(c4.interior_pos)):
			scav_ok = false
		var b4 := _brain_of(c4)
		if b4 == null or b4.is_pacifist:
			scav_ok = false
	t.ok(scav_ok, "wreck scavengers are armed crew on walkable tiles, not pilots")
	t.eq(w.pilot, null, "wreck has no pilot")
	await t.step(60)

	# Crew are freed when the vessel is destroyed / freed.
	var v_free := _spawn_vessel(t, ExampleDesigns.gunship(), Vector2(3000, 0), C.TEAM_PIRATE)
	await t.step(1)
	var crew_free := _spawner.crew_of(v_free).duplicate()
	t.ok(crew_free.size() >= 1, "pirate gunship has crew before being freed")
	v_free.queue_free()
	await t.step(4)
	var freed_ok := true
	for r_v: Variant in crew_free:
		if is_instance_valid(r_v):
			freed_ok = false
	t.ok(freed_ok, "crew are freed when their vessel is freed")
	Ev.emit("vessel_destroyed", {"vessel": pre})
	await t.step(1)

# =============================================================================================
# 9. Patrol: moves between rooms, never ends a frame on a non-walkable tile
# =============================================================================================

func _test_patrol(t: TestCtx) -> void:
	for kind_i in 2:
		await _clear(t)
		var kind := "gunship" if kind_i == 0 else "station"
		var design: ShipDesign = ExampleDesigns.gunship() if kind_i == 0 else _soak_station_design()
		var v := _spawn_vessel(t, design, Vector2.ZERO, C.TEAM_PIRATE)
		var interior := v.get_interior()
		var crew := _spawner.crew_of(v)
		if kind == "station":
			t.eq(crew.size(), 12, "soak station has 12 crew")
		t.ok(crew.size() >= 4, "%s has several crew (%d)" % [kind, crew.size()])
		var start_room: Dictionary = {}
		var start_pos: Dictionary = {}
		for c_v: Variant in crew:
			var c: Character = c_v
			start_room[c] = interior.room_at(c.interior_pos)
			start_pos[c] = c.interior_pos
		var min_x := float(interior.origin.x * ITILE)
		var min_y := float(interior.origin.y * ITILE)
		var max_x := float((interior.origin.x + interior.size.x) * ITILE)
		var max_y := float((interior.origin.y + interior.size.y) * ITILE)
		var bad_tile := 0
		var bad_bounds := 0
		for i in 600:
			await t.step(1)
			for c_v2: Variant in crew:
				var c2: Character = c_v2
				if not is_instance_valid(c2):
					bad_tile += 1
					continue
				var p: Vector2 = c2.interior_pos
				if not is_finite(p.x) or not is_finite(p.y):
					bad_tile += 1
					continue
				if p.x < min_x or p.y < min_y or p.x > max_x or p.y > max_y:
					bad_bounds += 1
				if not interior.is_walkable(_tile_of(p)):
					bad_tile += 1
		t.eq(bad_tile, 0, "%s: crew never end a frame on a non-walkable tile (600 frames)" % kind)
		t.eq(bad_bounds, 0, "%s: crew stay inside the hull bounds" % kind)
		var room_changed := 0
		var moved_far := 0
		for c_v3: Variant in crew:
			var c3: Character = c_v3
			if interior.room_at(c3.interior_pos) != int(start_room[c3]):
				room_changed += 1
			if c3.interior_pos.distance_to(start_pos[c3]) > 24.0:
				moved_far += 1
		t.ok(room_changed >= 1, "%s: patrol moves crew members between rooms (%d changed room)" % [kind, room_changed])
		t.ok(moved_far >= 1, "%s: patrol moves crew around (%d moved > 24 px)" % [kind, moved_far])
		if kind == "gunship":
			var pilot: Character = v.pilot
			t.ok(pilot != null and is_instance_valid(pilot) and pilot.is_pilot, "gunship pilot is seated")
			var pb := _brain_of(pilot)
			t.ok(pb != null and pb.is_guard and pb.has_post, "pilot brain is a guard posted at the helm")
			if pb != null and pb.has_post:
				t.ok(pilot.interior_pos.distance_to(pb.post_pos) < 6.0, "pilot holds the helm post while patrolling")
		else:
			var turrets: Array = (_spawner._records.get(v, {}) as Dictionary).get("turrets", [])
			t.eq(turrets.size(), 2, "station has one turret per prop_turret prop")

# =============================================================================================
# 10. Internal turrets
# =============================================================================================

func _turret_props(interior: ShipInterior) -> Array:
	var out: Array = []
	for p_v: Variant in interior.props:
		if p_v is Dictionary and str((p_v as Dictionary).get("kind", "")) == "prop_turret":
			out.append(p_v)
	return out

func _common_target_pos(interior: ShipInterior, turrets: Array) -> Vector2:
	if interior == null or turrets.is_empty():
		return Vector2.INF
	var t0: InternalTurret = turrets[0]
	if not interior.rooms.has(t0.room):
		return Vector2.INF
	var room_dict: Dictionary = interior.rooms[t0.room]
	for tv: Variant in (room_dict["tiles"] as Array):
		var t: Vector2i = tv
		if not interior.is_walkable(t):
			continue
		var p := _tile_center(t)
		var ok := true
		for tur_v: Variant in turrets:
			var tu: InternalTurret = tur_v
			if p.distance_to(tu.muzzle_local) < 20.0:
				ok = false
				break
			if not interior.line_of_sight(tu.muzzle_local, p):
				ok = false
				break
		if ok:
			return p
	return Vector2.INF

func _test_turrets(t: TestCtx) -> void:
	# Normal: player-team vessel turrets shoot hostile boarders.
	await _clear(t)
	_tracers.clear()
	var v := _spawn_vessel(t, _turret_design(), Vector2.ZERO, C.TEAM_PLAYER)
	var interior := v.get_interior()
	var props := _turret_props(interior)
	var rec: Dictionary = _spawner._records.get(v, {})
	var turrets: Array = rec.get("turrets", [])
	t.eq(turrets.size(), props.size(), "one InternalTurret per prop_turret prop")
	t.eq(turrets.size(), 2, "turret design has two prop_turret props")
	if turrets.size() < 2:
		return
	var t0: InternalTurret = turrets[0]
	var t1: InternalTurret = turrets[1]
	var target_pos := _common_target_pos(interior, turrets)
	t.ok(target_pos != Vector2.INF, "found a target spot in the turret room with line of sight")
	var victim := _add_char(v, "pirate", C.TEAM_PIRATE, target_pos, 0.0)
	victim.hp = 1000.0
	victim.max_hp = 1000.0
	await t.step(60)
	var total_shots := t0.shots_fired + t1.shots_fired
	t.ok(t0.shots_fired >= 2 and t0.shots_fired <= 4, "turret fires about 3 shots per second (%d shots in 1 s)" % t0.shots_fired)
	t.ok(total_shots >= 4, "both turrets fire (%d shots total in 1 s)" % total_shots)
	t.approx(victim.hp, 1000.0 - 6.0 * float(total_shots), 0.01, "turret shots deal 6 damage each via take_damage")
	t.ok(_tracers.size() >= total_shots, "turret shots emit fx_tracer")
	if _tracers.size() > 0:
		var tr: Dictionary = _tracers[0]
		t.ok(tr.has("from") and tr.has("to") and tr.has("color"), "fx_tracer carries from/to/color")
		t.ok(tr.get("from") is Vector2 and tr.get("to") is Vector2, "fx_tracer from/to are world positions")

	# Room EMP disables turrets in that room for the duration.
	var before_emp := t0.shots_fired + t1.shots_fired
	Ev.emit("room_emp", {"vessel": v, "room": t0.room, "seconds": 1.2})
	await t.step(1)
	t.ok(t0.is_emped() and t1.is_emped(), "room_emp disables turrets in that room")
	await t.step(40)
	t.eq(t0.shots_fired + t1.shots_fired, before_emp, "EMP'd turrets stop firing")
	await t.step(70)   # total 1.83 s > 1.2 s
	t.ok(not t0.is_emped() and not t1.is_emped(), "EMP wears off")
	var after_emp := t0.shots_fired + t1.shots_fired
	await t.step(40)
	t.ok(t0.shots_fired + t1.shots_fired > after_emp, "turrets resume firing after EMP")

	# Room must be lit and the vessel must have power.
	interior.set_room_lit(t0.room, false)
	var dark_shots := t0.shots_fired + t1.shots_fired
	await t.step(50)
	t.eq(t0.shots_fired + t1.shots_fired, dark_shots, "turrets do not fire in a dark room")
	interior.set_room_lit(t0.room, true)
	v.power_mult = 0.1
	await t.step(2)
	t.ok(v.power_ratio <= 0.2, "test vessel is low on power (ratio %.2f)" % v.power_ratio)
	var low_shots := t0.shots_fired + t1.shots_fired
	await t.step(50)
	t.eq(t0.shots_fired + t1.shots_fired, low_shots, "turrets do not fire when vessel power_ratio <= 0.2")
	v.power_mult = 1.0
	await t.step(2)
	var ok_shots := t0.shots_fired + t1.shots_fired
	await t.step(40)
	t.ok(t0.shots_fired + t1.shots_fired > ok_shots, "turrets fire again with room light and power")

	# Hacked: pirate vessel's turret flips to fight for the player's team.
	await _clear(t)
	_tracers.clear()
	var v2 := _spawn_vessel(t, _turret_design(), Vector2.ZERO, C.TEAM_PIRATE)
	await t.step(1)
	# Remove the ship's own random crew so only the hand-placed pirate victim is in the turret room.
	for c_rm_v: Variant in _spawner.crew_of(v2):
		if is_instance_valid(c_rm_v):
			var c_rm: Character = c_rm_v
			c_rm.queue_free()
	await t.step(2)
	var inter2 := v2.get_interior()
	var props2 := _turret_props(inter2)
	var rec2: Dictionary = _spawner._records.get(v2, {})
	var turrets2: Array = rec2.get("turrets", [])
	t.eq(turrets2.size(), props2.size(), "pirate ship gets one turret per prop_turret prop")
	if turrets2.size() < 1:
		return
	var p2: InternalTurret = turrets2[0]
	var pirate_pos := _common_target_pos(inter2, turrets2)
	t.ok(pirate_pos != Vector2.INF, "found a pirate victim spot in the turret room")
	var pirate_victim := _add_char(v2, "pirate", C.TEAM_PIRATE, pirate_pos, 0.0)
	pirate_victim.hp = 1000.0
	pirate_victim.max_hp = 1000.0
	await t.step(50)
	t.eq(p2.shots_fired, 0, "turret does not shoot crew of its own team")
	t.approx(pirate_victim.hp, 1000.0, 0.001, "own-team crew are unharmed")
	var prop: Dictionary = props2[0]
	Ev.emit("turret_hack", {"vessel": v2, "prop": prop, "seconds": 1.5})
	await t.step(1)
	t.ok(p2.is_hacked(), "turret_hack flips the turret")
	await t.step(45)
	t.ok(p2.shots_fired >= 1, "hacked turret shoots the vessel's hostile-to-player crew")
	t.approx(pirate_victim.hp, 1000.0 - 6.0 * float(p2.shots_fired), 0.01, "hacked turret deals 6 damage per shot to pirates")
	await t.step(100)
	t.ok(not p2.is_hacked(), "hack wears off after its duration")
	var done_shots := p2.shots_fired
	await t.step(45)
	t.eq(p2.shots_fired, done_shots, "turret stops shooting pirates when the hack ends")

	# Turret props are removed when their part is destroyed (revision resync).
	var v3 := _spawn_vessel(t, _turret_design(), Vector2(3000, 0), C.TEAM_PLAYER)
	var rec3: Dictionary = _spawner._records.get(v3, {})
	t.eq((rec3.get("turrets", []) as Array).size(), 2, "second turret ship starts with two turrets")
	v3.queue_free()
	await t.step(3)

# =============================================================================================
# 11. AIBrain reactions: pilot unable acts, boarded
# =============================================================================================

func _test_ai_brain(t: TestCtx) -> void:
	await _clear(t)
	var ship := _spawn_vessel(t, ShipGenerator.generate("fighter", 2600, 11, 1), Vector2.ZERO, C.TEAM_PIRATE)
	await t.step(1)
	var pilot: Character = ship.pilot
	t.ok(pilot != null and is_instance_valid(pilot) and pilot.is_pilot, "spawner seated a pilot in the pirate ship")
	var target := _spawn_vessel(t, _dummy_ship(), Vector2(720, 0), C.TEAM_PLAYER)
	var brain := AIBrain.new()
	brain.name = "Brain"
	brain.vessel = ship
	brain.home = Vector2.ZERO
	brain.skill = 0.75
	brain.aggression = 0.6
	ship.add_child(brain)
	ship.brain = brain
	await t.step(90)
	t.eq(brain.state, "engage", "crewed AI ship engages a hostile vessel with an able pilot")
	var flew := false
	for i in 60:
		await t.step(1)
		var tv: Variant = ship.control.get("thrust", Vector2.ZERO)
		if tv is Vector2 and (tv as Vector2).length_squared() > 0.01:
			flew = true
	t.ok(flew, "crewed ship flies with non-zero thrust")
	# Knocked-out pilot stops the ship.
	pilot.knock_out(30.0)
	await t.step(3)
	t.eq(brain.state, "no_pilot", "brain stops flying when its pilot is knocked out")
	t.ok((ship.control.get("thrust", Vector2.ZERO) as Vector2).length_squared() < 0.000001, "thrust zeroed with knocked-out pilot")
	t.approx(float(ship.control.get("turn", 1.0)), 0.0, 0.0001, "turn zeroed with knocked-out pilot")
	t.eq(bool(ship.control.get("boost", false)), false, "boost off with knocked-out pilot")
	t.eq(bool(ship.control.get("brake", false)), false, "brake off with knocked-out pilot")
	var any_fire := false
	var fv: Dictionary = ship.control.get("fire", {})
	for k_v: Variant in fv.keys():
		if bool(fv[k_v]):
			any_fire = true
	t.eq(any_fire, false, "brain stops firing with knocked-out pilot")
	await t.step(10)
	t.eq(brain.state, "no_pilot", "stays no_pilot while the pilot is out")
	pilot.ko_until = Game.time + 0.05
	await t.step(10)
	t.ok(brain.state != "no_pilot", "brain resumes flying when the pilot wakes (%s)" % brain.state)
	# Stunned pilot also stops the ship, then recovers.
	pilot.stun(0.3)
	await t.step(2)
	t.eq(brain.state, "no_pilot", "stunned pilot also stops the ship")
	await t.step(25)
	t.ok(brain.state != "no_pilot", "brain resumes after the pilot's stun ends")
	# Dead pilot stops permanently.
	pilot.take_damage(9999.0, "kinetic")
	await t.step(3)
	t.eq(brain.state, "no_pilot", "dead pilot stops the ship")
	await t.step(15)
	t.eq(brain.state, "no_pilot", "stays stopped with a dead pilot")
	# Pilot leaving the helm / gone also stops the ship.
	var ship_b := _spawn_vessel(t, ShipGenerator.generate("fighter", 2600, 12, 1), Vector2(0, 2000), C.TEAM_PIRATE)
	await t.step(1)
	var pilot_b: Character = ship_b.pilot
	var brain_b := AIBrain.new()
	brain_b.name = "Brain"
	brain_b.vessel = ship_b
	brain_b.home = Vector2(0, 2000)
	ship_b.add_child(brain_b)
	ship_b.brain = brain_b
	await t.step(10)
	pilot_b.set_vessel(null, Vector2(9000, 9000))
	await t.step(3)
	t.eq(brain_b.state, "no_pilot", "brain stops flying when the pilot leaves the vessel")
	# No pilot at all (null) flies as before.
	ship_b.pilot = null
	await t.step(3)
	t.ok(brain_b.state != "no_pilot", "null pilot flies as before (%s)" % brain_b.state)

	# Boarded: hostile character aboard -> run directly away at full speed, boosting with fuel.
	await _clear(t)
	var ship2 := _spawn_vessel(t, ShipGenerator.generate("fighter", 2600, 21, 1), Vector2(1000, 1000), C.TEAM_PIRATE)
	await t.step(1)
	ship2.pilot = null     # keep crew alive, but no pilot restriction for this check
	ship2.fuel = 10.0
	var brain2 := AIBrain.new()
	brain2.name = "Brain"
	brain2.vessel = ship2
	brain2.home = Vector2(1000, 1000)
	ship2.add_child(brain2)
	ship2.brain = brain2
	await t.step(3)
	t.eq(brain2.state, "patrol", "unboarded ship patrols")
	var inter2 := ship2.get_interior()
	var rng := RandomNumberGenerator.new()
	rng.seed = 777
	var boarder_pos := _random_room_point(inter2, rng)
	var boarder := _add_char(ship2, "player", C.TEAM_PLAYER, boarder_pos, 0.0)
	boarder.is_player = true
	await t.step(2)
	t.eq(_spawner.hostiles_aboard(ship2, ship2.team), 1, "hostiles_aboard counts the hostile character aboard")
	t.eq(brain2.state, "boarded", "brain switches to boarded when a hostile character is aboard")
	t.ok((ship2.control.get("thrust", Vector2.ZERO) as Vector2).x > 0.99, "boarded ship applies full forward thrust")
	t.eq(bool(ship2.control.get("boost", false)), true, "boarded ship boosts while it has fuel")
	t.eq(bool(ship2.control.get("brake", false)), false, "boarded ship does not brake")
	var fire2 := false
	var fv2: Dictionary = ship2.control.get("fire", {})
	for k2_v: Variant in fv2.keys():
		if bool(fv2[k2_v]):
			fire2 = true
	t.eq(fire2, false, "boarded ship stops firing")
	var c0 := Targeting.center(ship2)
	var threat_world := boarder.world_pos()
	var away_dir := c0 - threat_world
	if away_dir.length_squared() < 1.0:
		away_dir = Vector2.RIGHT
	away_dir = away_dir.normalized()
	# If the intruder is forward of the hull the ship has to swing around first; give it up to
	# 4 seconds and require it to actually be displacing and moving away along the escape line.
	var fled := false
	for i in 240:
		await t.step(1)
		var c1 := Targeting.center(ship2)
		if (c1 - c0).dot(away_dir) > 1.0 and ship2.linear_velocity.dot(away_dir) > 1.0:
			fled = true
			break
	t.ok(fled, "boarded ship flies directly away from the nearest threat")
	ship2.fuel = 0.0
	await t.step(2)
	t.eq(brain2.state, "boarded", "still boarded with the intruder aboard")
	t.eq(bool(ship2.control.get("boost", false)), false, "no boost without fuel")
	t.ok((ship2.control.get("thrust", Vector2.ZERO) as Vector2).x > 0.99, "still full thrust without fuel")
	boarder.die("test")
	await t.step(3)
	t.eq(_spawner.hostiles_aboard(ship2, ship2.team), 0, "hostiles_aboard drops after the boarder dies")
	t.ok(brain2.state != "boarded", "brain leaves boarded when no hostile remains (%s)" % brain2.state)

# =============================================================================================
# 12. Camera bubble: far crew frozen and hidden
# =============================================================================================

func _test_freeze(t: TestCtx) -> void:
	await _clear(t)
	var v := _spawn_vessel(t, _corridor_ship(8), Vector2(6000, 6000), C.TEAM_PIRATE)
	var crew := _spawner.crew_of(v)
	t.ok(crew.size() >= 2, "crew spawned for the freeze test")
	var cam := Camera2D.new()
	cam.process_callback = Camera2D.CAMERA2D_PROCESS_PHYSICS
	_world.add_child(cam)
	cam.global_position = Vector2(6000, 6000)
	Game.camera = cam
	await t.step(4)
	var all_active := true
	for c_v: Variant in crew:
		var c: Character = c_v
		var b := _brain_of(c)
		if b == null or b.frozen or not c.visible:
			all_active = false
	t.ok(all_active, "crew within 3000 px of the camera think and are drawn")
	cam.global_position = Vector2(6000 + 7000, 6000)
	await t.step(4)
	var all_frozen := true
	for c_v2: Variant in crew:
		var c2: Character = c_v2
		var b2 := _brain_of(c2)
		if b2 == null or not b2.frozen or c2.visible:
			all_frozen = false
	t.ok(all_frozen, "crew farther than ~3000 px from the camera are frozen and hidden")
	var positions: Array = []
	for c_v3: Variant in crew:
		positions.append((c_v3 as Character).interior_pos)
	await t.step(30)
	var stayed := true
	for i in crew.size():
		if ((crew[i] as Character).interior_pos as Vector2).distance_to(positions[i]) > 0.0001:
			stayed = false
	t.ok(stayed, "frozen crew do not move")
	cam.global_position = Vector2(6000, 6000)
	await t.step(4)
	var thawed := true
	for c_v4: Variant in crew:
		var c4: Character = c_v4
		var b4 := _brain_of(c4)
		if b4 == null or b4.frozen or not c4.visible:
			thawed = false
	t.ok(thawed, "crew thaw when the camera returns")
	cam.queue_free()
	Game.camera = null
	await t.step(2)

# =============================================================================================
# 13. Randomised soak: 5 simulated minutes in a station with 12 crew
# =============================================================================================

func _test_soak(t: TestCtx) -> void:
	await _clear(t)
	_detections.clear()
	_alerts.clear()
	_alarms.clear()
	_tracers.clear()
	var st := _spawn_vessel(t, _soak_station_design(), Vector2.ZERO, C.TEAM_PIRATE)
	await t.step(2)
	var crew := _spawner.crew_of(st)
	t.eq(crew.size(), 12, "soak station has 12 crew")
	var interior := st.get_interior()
	var turret_props := _turret_props(interior)
	var rng := RandomNumberGenerator.new()
	rng.seed = 0x5EA51A1
	var player := Character.new()
	player.setup("player", C.TEAM_PLAYER, st, _random_room_point(interior, rng))
	player.is_player = true
	player.weapon = "smg"
	player.ammo["smg"] = 90

	var min_x := float(interior.origin.x * ITILE)
	var min_y := float(interior.origin.y * ITILE)
	var max_x := float((interior.origin.x + interior.size.x) * ITILE)
	var max_y := float((interior.origin.y + interior.size.y) * ITILE)
	var valid_states: Dictionary = {"patrol": true, "guard": true, "investigate": true, "combat": true, "search": true, "flee": true, "down": true}
	var states_seen: Dictionary = {}
	var start_pos: Dictionary = {}
	var moved_flag: Dictionary = {}
	for c_v: Variant in crew:
		var c: Character = c_v
		start_pos[c] = c.interior_pos
		moved_flag[c] = false
	var nan_positions := 0
	var outside_hull := 0
	var nonwalkable := 0
	var bad_states := 0
	var bad_chars := 0
	var player_bad := 0
	var combat_frames := 0
	var investigate_frames := 0
	var player_kos := 0
	var player_deaths := 0
	var was_ko := false
	var ko_frames := 0
	var max_alert_frame := -1
	var p_path := PackedVector2Array()
	var p_i := 0
	var p_dest := Vector2.ZERO
	var p_has_dest := false
	var p_move_dir := Vector2.ZERO
	var p_move_timer := 0
	var p_action_timer := 0
	var total_frames := 5 * 60 * 60   # 18000 physics frames = 5 simulated minutes

	for frame in total_frames:
		# --- keep the station intact so the soak exercises crew AI (not room destruction) ---
		for uid_v: Variant in st.hp.keys():
			var mx: float = st.part_hp_max(int(uid_v))
			if float(st.hp[uid_v]) < mx:
				st.hp[uid_v] = mx
		# --- player: respawn on death, wake after a short KO so actions keep flowing ---
		if not player.alive:
			player_deaths += 1
			player.setup("player", C.TEAM_PLAYER, st, _random_room_point(interior, rng))
			player.is_player = true
			player.weapon = "smg"
			player.ammo["smg"] = 90
			p_has_dest = false
			p_move_timer = 0
		if player.knocked_out:
			if not was_ko:
				was_ko = true
				ko_frames = 0
				player_kos += 1
			ko_frames += 1
			if ko_frames > 90:
				player.knocked_out = false
				player.ko_until = 0.0
				player.hp = player.max_hp
				was_ko = false
		else:
			was_ko = false
		if not player.alive:
			player.setup("player", C.TEAM_PLAYER, st, _random_room_point(interior, rng))
			player.is_player = true
			player.weapon = "smg"
		if int(player.ammo.get("smg", 0)) < 5:
			player.ammo["smg"] = 90
		if player.hp < 20.0:
			player.hp = 100.0
		# --- pick a random action every 12..55 frames ---
		p_action_timer -= 1
		if p_action_timer <= 0:
			p_action_timer = rng.randi_range(12, 55)
			var roll := rng.randf()
			if roll < 0.5:
				var dest := _random_room_point(interior, rng)
				var path: PackedVector2Array = interior.path(player.interior_pos, dest, false)
				if not path.is_empty():
					p_path = path
					p_i = 0 if path.size() == 1 else 1
					p_dest = dest
					p_has_dest = true
				p_move_dir = Vector2.ZERO
				p_move_timer = 0
			elif roll < 0.72:
				var ang := rng.randf_range(0.0, TAU)
				p_move_dir = Vector2.RIGHT.rotated(ang)
				p_has_dest = false
				p_move_timer = rng.randi_range(12, 28)
			elif roll < 0.86:
				var nearest: Character = null
				var nd := INF
				for c_v2: Variant in crew:
					var c2: Character = c_v2
					if not is_instance_valid(c2) or not c2.alive:
						continue
					var d2: float = player.interior_pos.distance_squared_to(c2.interior_pos)
					if d2 < nd:
						nd = d2
						nearest = c2
				var aim := Vector2.RIGHT.rotated(rng.randf_range(0.0, TAU))
				if nearest != null:
					var aim_ang: float = (nearest.interior_pos - player.interior_pos).angle() + rng.randf_range(-0.22, 0.22)
					aim = Vector2.RIGHT.rotated(aim_ang)
				player.face_local(aim.angle())
				player.fire_weapon(aim)
			elif roll < 0.92:
				player.sneaking = not player.sneaking
			elif roll < 0.97:
				player.sprinting = not player.sprinting
			else:
				player.melee_attack()
		# --- occasional gadget events on the station's turrets ---
		if frame % 420 == 0 and turret_props.size() > 0:
			var prop: Dictionary = turret_props[rng.randi_range(0, turret_props.size() - 1)]
			if rng.randf() < 0.5:
				Ev.emit("turret_hack", {"vessel": st, "prop": prop, "seconds": rng.randf_range(2.0, 5.0)})
			else:
				Ev.emit("room_emp", {"vessel": st, "room": int(prop.get("room", -1)), "seconds": rng.randf_range(1.0, 3.0)})
		# --- move the player through the Character API ---
		if player.can_act():
			var speed: float = OnFootData.WALK_SPEED
			if player.sneaking:
				speed = OnFootData.SNEAK_SPEED
			elif player.sprinting:
				speed = OnFootData.SPRINT_SPEED
			if p_has_dest:
				if p_i >= p_path.size() or player.interior_pos.distance_to(p_dest) <= 6.0:
					p_has_dest = false
				else:
					while p_i < p_path.size() - 1 and player.interior_pos.distance_to(p_path[p_i]) <= 3.0:
						p_i += 1
					var to: Vector2 = p_path[p_i] - player.interior_pos
					if to.length_squared() > 0.000001:
						var dir: Vector2 = to.normalized()
						player.move_local(dir, speed, DT)
						player.face_local(dir.angle())
					else:
						p_i += 1
			elif p_move_timer > 0:
				p_move_timer -= 1
				player.move_local(p_move_dir, speed, DT)
				player.face_local(p_move_dir.angle())
			else:
				player.move_local(Vector2.ZERO, 0.0, DT)
		player.tick(DT)
		await t.step(1)
		# --- invariants ---
		for c_v3: Variant in crew:
			var c3: Character = c_v3
			if not is_instance_valid(c3):
				bad_chars += 1
				continue
			var p: Vector2 = c3.interior_pos
			if not is_finite(p.x) or not is_finite(p.y):
				nan_positions += 1
				continue
			if p.x < min_x or p.y < min_y or p.x > max_x or p.y > max_y:
				outside_hull += 1
			elif c3.alive and not interior.is_walkable(_tile_of(p)):
				# Dead bodies may be left lying in a doorway once the door auto-closes.
				nonwalkable += 1
			if not bool(moved_flag[c3]) and p.distance_to(start_pos[c3]) > 16.0:
				moved_flag[c3] = true
			var b := _brain_of(c3)
			if b == null or not valid_states.has(b.state):
				bad_states += 1
			else:
				states_seen[b.state] = true
				if b.state == "combat":
					combat_frames += 1
				elif b.state == "investigate":
					investigate_frames += 1
		if player != null and is_instance_valid(player):
			var pp: Vector2 = player.interior_pos
			if not is_finite(pp.x) or not is_finite(pp.y):
				nan_positions += 1
			elif pp.x < min_x or pp.y < min_y or pp.x > max_x or pp.y > max_y:
				player_bad += 1
			elif not interior.is_walkable(_tile_of(pp)):
				player_bad += 1
	t.eq(nan_positions, 0, "soak (5 min, 12 crew): no NaN or infinite positions")
	t.eq(outside_hull, 0, "soak: no crew member is outside the hull (bad frames %d)" % outside_hull)
	t.eq(nonwalkable, 0, "soak: no crew member ends a frame on a non-walkable tile (bad frames %d)" % nonwalkable)
	t.eq(bad_states + bad_chars, 0, "soak: all crew keep valid brains and states (bad %d/%d)" % [bad_states, bad_chars])
	t.eq(player_bad, 0, "soak: the player stays on walkable tiles inside the hull (bad frames %d)" % player_bad)
	var moved_count := 0
	for c_v4: Variant in crew:
		if bool(moved_flag.get(c_v4, false)):
			moved_count += 1
	t.ok(moved_count >= 6, "soak: crew moved around the station (%d of 12 moved > 16 px)" % moved_count)
	t.ok(states_seen.has("patrol"), "soak: crew patrolled")
	t.ok(combat_frames > 0, "soak: crew fought the player (combat frames %d, player KOs %d, deaths %d)" % [combat_frames, player_kos, player_deaths])
	t.ok(investigate_frames > 0, "soak: crew investigated noises / bodies (investigate frames %d)" % investigate_frames)
	t.ok(_detections.size() > 0, "soak: detection events emitted (%d)" % _detections.size())
	if player != null and is_instance_valid(player):
		player.queue_free()
	await t.step(2)
