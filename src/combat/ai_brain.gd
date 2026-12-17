class_name AIBrain
extends Node
## Enemy / NPC ship brain. Lives as a child of a Vessel and writes `vessel.control` every physics
## tick. Works with any design: it requests a local thrust vector and a turn value, and the ship's
## thrusters and reaction wheels do whatever they can with it.
##
## States: "patrol" (drift between random points around `home` or follow `waypoints`),
## "engage" (hostile target in sensor range), "search" (go to the last known target position,
## give up after `search_time`), "flee" (low hull or badly outgunned), "dead" (derelict / freed),
## "boarded" (a hostile character is aboard: run directly away at full speed, boosting),
## "no_pilot" (the vessel has a pilot that is dead, knocked out, stunned or gone: controls zeroed).

var vessel: Vessel = null

# --- configuration --------------------------------------------------------------------------
var skill: float = 0.5                 # 0..1: scales aim wobble
var aggression: float = 0.5           # 0..1: how late it flees and how badly outgunned it tolerates
var home: Vector2 = Vector2.ZERO
var aim_wobble: float = deg_to_rad(4.0)   # peak wobble added to the desired aim heading
var reaction_delay: float = 0.5        # seconds before the first shot at a new target
var fire_angle: float = deg_to_rad(7.0)   # weapons only fire inside this aim error
var flee_hull: float = 0.28            # hull fraction below which the ship flees
var patrol_radius: float = 900.0
var search_time: float = 7.0
var pacifist: bool = false             # traders: never select targets, never fire
var waypoints: Array[Vector2] = []     # when non-empty patrol follows these points in a loop

# --- observable state -----------------------------------------------------------------------
var state: String = "patrol"
var target: Vessel = null
var last_known_pos: Vector2 = Vector2.ZERO
var last_known_vel: Vector2 = Vector2.ZERO
var band_min: float = 320.0
var band_max: float = 520.0
var weapon_range: float = 0.0
var orbit_sign: float = 1.0
var wp_index: int = 0

# --- internals ------------------------------------------------------------------------------
var _weapons: Array[Dictionary] = []
var _slot_keys: Array[String] = []
var _self_radius: float = 80.0
var _accel_max: float = 100.0
var _max_speed: float = 240.0
var _aim_speed: float = 1200.0
var _track: float = 600.0
var _reaction_left: float = 0.0
var _has_last_known: bool = false
var _search_left: float = 0.0
var _threat_pos: Vector2 = Vector2.ZERO
var _threat_valid: bool = false
## Escape heading captured when the ship becomes boarded. A boarder's world position rotates with
## the hull, so recomputing "away from the boarder" every tick just chases a spinning target.
var _boarded_away: Vector2 = Vector2.RIGHT
var _boarded_has_away: bool = false
var _time: float = 0.0
var _patrol_point: Vector2 = Vector2.ZERO
var _has_patrol_point: bool = false
var _patrol_idle: float = 0.0
var _wob_ph1: float = 0.0
var _wob_ph2: float = 0.0
var _wob_f1: float = 1.1
var _wob_f2: float = 2.3
var _rng: RandomNumberGenerator = RandomNumberGenerator.new()
var _attached: bool = false

func _init() -> void:
	_rng.randomize()
	_wob_ph1 = _rng.randf_range(0.0, TAU)
	_wob_ph2 = _rng.randf_range(0.0, TAU)
	_wob_f1 = _rng.randf_range(0.7, 1.3)
	_wob_f2 = _rng.randf_range(1.7, 2.7)
	orbit_sign = 1.0 if _rng.randf() < 0.5 else -1.0
	_patrol_idle = _rng.randf_range(0.2, 1.4)

func _ready() -> void:
	if vessel == null:
		var par: Node = get_parent()
		if par is Vessel:
			vessel = par as Vessel
	_attach()

func _exit_tree() -> void:
	if _attached and vessel != null and is_instance_valid(vessel):
		if vessel.structure_changed.is_connected(_on_structure_changed):
			vessel.structure_changed.disconnect(_on_structure_changed)
	_attached = false

func _attach() -> void:
	if _attached or vessel == null or not is_instance_valid(vessel):
		return
	_attached = true
	if home == Vector2.ZERO:
		home = Targeting.center(vessel)
	if not vessel.structure_changed.is_connected(_on_structure_changed):
		vessel.structure_changed.connect(_on_structure_changed)
	_rebuild_profile()
	_update_track_range()

func _on_structure_changed() -> void:
	_rebuild_profile()
	_update_track_range()

# --- profile / weapons ----------------------------------------------------------------------

func _update_track_range() -> void:
	var s := 0.0
	if vessel != null and is_instance_valid(vessel) and not vessel.stats.is_empty():
		s = float(vessel.stats.get("sensor_range", 0.0))
	_track = maxf(s, 600.0)

func _rebuild_profile() -> void:
	if vessel == null or not is_instance_valid(vessel) or vessel.design == null:
		return
	_self_radius = Targeting.radius(vessel)
	_weapons.clear()
	_slot_keys.clear()
	weapon_range = 0.0
	_aim_speed = 0.0
	var d: ShipDesign = vessel.design
	for uid_v: Variant in d.parts.keys():
		var uid: int = int(uid_v)
		var p: Dictionary = d.parts[uid]
		var def: Dictionary = DB.parts.get(str(p.get("def", "")), {})
		if not def.has("weapon"):
			continue
		var wid := str(def.get("weapon", ""))
		var wdef: Dictionary = DB.weapons.get(wid, {})
		if wdef.is_empty():
			continue
		var speed := float(wdef.get("speed", 0.0))
		var life := float(wdef.get("life", 0.0))
		var rng_w := speed * life
		if rng_w <= 0.0:
			rng_w = 600.0
		var key := str(p.get("key", ""))
		if key == "":
			# Unbound weapon on an AI ship: bind it to the primary slot so weapon controllers fire it.
			key = ShipGenerator.WEAPON_SLOT
			p["key"] = key
		var entry := {
			"uid": uid,
			"key": key,
			"range": rng_w,
			"speed": maxf(speed, 100.0),
			"rot": float(posmod(int(p.get("rot", 0)), 4)) * PI * 0.5,
		}
		_weapons.append(entry)
		if not _slot_keys.has(key):
			_slot_keys.append(key)
		weapon_range = maxf(weapon_range, rng_w)
		_aim_speed = maxf(_aim_speed, speed)
	if _aim_speed <= 1.0:
		_aim_speed = 1200.0
	_update_track_range()
	if weapon_range > 1.0:
		# 55..75 % of the longest weapon range, clamped to what the sensors can actually track.
		band_min = minf(0.55 * weapon_range, _track * 0.70)
		band_max = minf(0.75 * weapon_range, _track * 0.90)
		band_max = maxf(band_max, band_min + 40.0)
	else:
		band_min = 320.0
		band_max = 520.0
	band_min = maxf(band_min, 90.0)
	var st: Dictionary = vessel.stats
	var mass := maxf(float(st.get("mass", 1.0)), 0.001)
	var th := maxf(maxf(float(st.get("thrust_fwd", 0.0)), float(st.get("thrust_back", 0.0))), maxf(float(st.get("thrust_left", 0.0)), float(st.get("thrust_right", 0.0))))
	_accel_max = maxf(th / mass, 5.0)
	var base_acc := maxf(float(st.get("accel_fwd", 0.0)), _accel_max * 0.5)
	_max_speed = clampf(base_acc * 1.5, 100.0, 380.0)
	_reset_fire_dict()

func _fire_dict() -> Dictionary:
	var fv: Variant = vessel.control.get("fire", null)
	if fv is Dictionary:
		return fv as Dictionary
	var nd: Dictionary = {}
	vessel.control["fire"] = nd
	return nd

func _clear_fire() -> void:
	var fv: Variant = vessel.control.get("fire", null)
	if not (fv is Dictionary):
		return
	var f: Dictionary = fv
	for k: String in _slot_keys:
		if f.has(k):
			f[k] = false

func _reset_fire_dict() -> void:
	if vessel == null or not is_instance_valid(vessel):
		return
	var fv: Variant = vessel.control.get("fire", null)
	if fv is Dictionary:
		var f: Dictionary = fv
		for k_v: Variant in f.keys():
			f[k_v] = false

# --- helpers --------------------------------------------------------------------------------

func _center() -> Vector2:
	return Targeting.center(vessel)

func _forward() -> Vector2:
	return Vector2.RIGHT.rotated(vessel.global_rotation)

func _hull_fraction() -> float:
	if vessel == null or vessel.design == null:
		return 0.0
	var cur := 0.0
	var mx := 0.0
	for uid_v: Variant in vessel.design.parts.keys():
		var uid: int = int(uid_v)
		mx += vessel.part_hp_max(uid)
		cur += maxf(vessel.part_hp(uid), 0.0)
	if mx <= 0.0:
		return 0.0
	return clampf(cur / mx, 0.0, 1.0)

func _apply_dead() -> void:
	vessel.control["thrust"] = Vector2.ZERO
	vessel.control["turn"] = 0.0
	vessel.control["boost"] = false
	vessel.control["brake"] = false
	_reset_fire_dict()

## True when the vessel has a pilot that cannot fly: dead, knocked out, stunned, left the seat
## or was freed. A vessel without a pilot (null) is flown normally.
func _pilot_cannot_act() -> bool:
	var p_v: Variant = vessel.pilot
	if typeof(p_v) == TYPE_NIL:
		return false
	if not is_instance_valid(p_v):
		return true
	if p_v is Node and (p_v as Node).is_queued_for_deletion():
		return true
	if p_v is Character:
		var pc: Character = p_v
		if pc.vessel != vessel:
			return true
		return not pc.can_act()
	if p_v is Object and (p_v as Object).has_method("can_act"):
		return not bool((p_v as Object).call("can_act"))
	return false

## Number of hostile characters aboard this vessel (delegates to the CrewSpawner when present).
func _hostiles_aboard() -> int:
	var crew_v: Variant = Game.crew
	if crew_v != null and is_instance_valid(crew_v) and crew_v is Object and (crew_v as Object).has_method("hostiles_aboard"):
		return int((crew_v as Object).call("hostiles_aboard", vessel, vessel.team))
	var iv: Variant = vessel.get("_interior")
	if iv == null or not is_instance_valid(iv) or not (iv is Object):
		return 0
	var ov: Variant = (iv as Object).get("occupants")
	if not (ov is Array):
		return 0
	var n := 0
	for o_v: Variant in (ov as Array):
		if not is_instance_valid(o_v) or not (o_v is Character):
			continue
		var c: Character = o_v
		if c.alive and c.vessel == vessel and C.hostile(vessel.team, c.team):
			n += 1
	return n

func _nearest_aboard_threat_pos() -> Vector2:
	var pos := _center()
	var best_d := INF
	var best_pos := Vector2.ZERO
	var found := false
	var iv: Variant = vessel.get("_interior")
	if iv != null and is_instance_valid(iv) and iv is Object:
		var ov: Variant = (iv as Object).get("occupants")
		if ov is Array:
			for o_v: Variant in (ov as Array):
				if not is_instance_valid(o_v) or not (o_v is Character):
					continue
				var c: Character = o_v
				if not c.alive or c.vessel != vessel:
					continue
				if not C.hostile(vessel.team, c.team):
					continue
				var cp: Vector2 = c.world_pos()
				if not is_finite(cp.x) or not is_finite(cp.y):
					continue
				var d: float = pos.distance_squared_to(cp)
				if d < best_d:
					best_d = d
					best_pos = cp
					found = true
	if not found:
		var hv: Vessel = Targeting.nearest_hostile(pos, vessel.team, maxf(_track, 2000.0))
		if hv != null and is_instance_valid(hv):
			best_pos = Targeting.center(hv)
			found = true
	return best_pos if found else Vector2.INF

## Boarded: run directly away from the nearest threat at full speed, boosting while there is fuel.
func _apply_boarded() -> void:
	_reset_fire_dict()
	var pos := _center()
	if not _boarded_has_away:
		var threat := _nearest_aboard_threat_pos()
		var away := Vector2.ZERO
		if is_finite(threat.x) and is_finite(threat.y):
			away = pos - threat
		if away.length_squared() < 4.0:
			var lv := vessel.linear_velocity
			if is_finite(lv.x) and is_finite(lv.y) and lv.length_squared() > 25.0:
				away = lv
			elif pos.distance_to(home) > 40.0:
				away = pos - home
			else:
				away = _forward()
		if away.length_squared() < 1e-4:
			away = _forward()
		if away.length_squared() < 1e-4:
			away = Vector2.RIGHT
		_boarded_away = away.normalized()
		_boarded_has_away = true
	var away_out := _avoid_asteroids(pos, _boarded_away)
	if away_out.length_squared() > 0.0001 and is_finite(away_out.x) and is_finite(away_out.y):
		_steer_heading(away_out.angle())
	vessel.control["thrust"] = Vector2(1.0, 0.0)
	vessel.control["brake"] = false
	vessel.control["boost"] = vessel.fuel > 0.0

# --- main tick ------------------------------------------------------------------------------

func _physics_process(delta: float) -> void:
	if vessel == null or not is_instance_valid(vessel):
		return
	if vessel.design == null:
		return
	if not _attached:
		_attach()
	if vessel.is_queued_for_deletion():
		return
	_time += delta
	if not _attached:
		return
	# --- dead: derelict or gone ---
	if vessel.is_derelict:
		if state != "dead":
			state = "dead"
			target = null
			_has_last_known = false
			_search_left = 0.0
			_reset_fire_dict()
		_apply_dead()
		return
	if state == "dead":
		state = "patrol"
	# --- crewed ship: a pilot that cannot act stops the ship ---
	if _pilot_cannot_act():
		if state != "no_pilot":
			state = "no_pilot"
			target = null
			_has_last_known = false
			_search_left = 0.0
			_reaction_left = 0.0
		_apply_dead()
		return
	if state == "no_pilot":
		state = "patrol"
	# --- boarded: a hostile character is aboard, run ---
	if _hostiles_aboard() > 0:
		if state != "boarded":
			state = "boarded"
			target = null
			_has_last_known = false
			_search_left = 0.0
			_reaction_left = 0.0
			_boarded_has_away = false
		_apply_boarded()
		return
	if state == "boarded":
		state = "patrol"
		target = null
		_has_last_known = false
		_search_left = 0.0
		_boarded_has_away = false
	_update_target(delta)
	_update_state(delta)
	if state == "dead":
		_apply_dead()
		return
	_clear_fire()
	match state:
		"flee":
			_fly_flee(delta)
		"engage":
			_fly_engage(delta)
		"search":
			_fly_search(delta)
		_:
			_fly_patrol(delta)

func _set_target(t: Vessel) -> void:
	target = t
	_reaction_left = maxf(reaction_delay, 0.0)
	_has_last_known = false
	_search_left = 0.0

func _update_target(delta: float) -> void:
	if _reaction_left > 0.0:
		_reaction_left = maxf(0.0, _reaction_left - delta)
	if pacifist:
		if target != null:
			target = null
		return
	var pos := _center()
	_update_track_range()
	if _search_left > 0.0 and target == null:
		_search_left -= delta
	if target != null:
		if not is_instance_valid(target) or target.is_queued_for_deletion() or target.design == null or target.is_derelict or not C.hostile(vessel.team, target.team):
			target = null
		else:
			var tp := Targeting.center(target)
			var td := pos.distance_to(tp)
			if td > _track:
				# Remember where it was and where it was going when it left sensor range.
				last_known_pos = tp
				last_known_vel = target.linear_velocity
				_has_last_known = true
				_search_left = search_time
				target = null
	if target == null:
		var cand := Targeting.nearest_hostile(pos, vessel.team, _track)
		if cand != null:
			_set_target(cand)
	else:
		# Sticky with hysteresis: only switch to a clearly closer hostile.
		var cur_d := pos.distance_to(Targeting.center(target))
		var cand2 := Targeting.nearest_hostile(pos, vessel.team, _track, target)
		if cand2 != null:
			var cd := pos.distance_to(Targeting.center(cand2))
			if cd < cur_d * 0.72:
				_set_target(cand2)

func _update_state(_delta: float) -> void:
	var hull := _hull_fraction()
	var target_ok: bool = target != null and is_instance_valid(target) and not target.is_queued_for_deletion()
	var agg := clampf(aggression, 0.0, 1.0)
	var flee_line := flee_hull * (1.25 - 0.5 * agg)
	var outgunned := false
	if target_ok:
		_threat_pos = Targeting.center(target)
		_threat_valid = true
		var own_dps := float(vessel.stats.get("dps", 0.0))
		var tdps := 0.0
		if target.stats != null:
			tdps = float(target.stats.get("dps", 0.0))
		if own_dps <= 0.01 and tdps > 0.01:
			outgunned = true
		elif own_dps > 0.01 and tdps > own_dps * (2.5 + 1.5 * agg):
			outgunned = true
	if hull < flee_line or outgunned:
		state = "flee"
		return
	if target_ok and not pacifist:
		state = "engage"
		return
	if not pacifist and _has_last_known and _search_left > 0.0:
		state = "search"
		return
	_has_last_known = false
	_search_left = 0.0
	state = "patrol"

# --- steering / thrusting -------------------------------------------------------------------

func _steer_heading(desired_angle: float) -> void:
	if not is_finite(desired_angle):
		vessel.control["turn"] = 0.0
		return
	var rot := vessel.global_rotation
	var err := wrapf(desired_angle - rot, -PI, PI)
	if not is_finite(err):
		vessel.control["turn"] = 0.0
		return
	var accel := 1.0
	if not vessel.stats.is_empty():
		accel = float(vessel.stats.get("turn_accel", 1.0))
	accel = maxf(accel * maxf(vessel.power_ratio, 0.2), 0.05)
	var omega := vessel.angular_velocity
	if not is_finite(omega):
		omega = 0.0
	var max_omega := minf(8.0, sqrt(maxf(accel * absf(err) * 2.2, 0.0)))
	var want := clampf(err * 6.0, -max_omega, max_omega)
	var turn := clampf((want - omega) * 7.0 / accel, -1.0, 1.0)
	if absf(err) < 0.015 and absf(omega) < 0.12:
		turn = 0.0
	if not is_finite(turn):
		turn = 0.0
	vessel.control["turn"] = turn

func _apply_velocity(desired_vel: Vector2, allow_brake: bool = false) -> void:
	if not is_finite(desired_vel.x) or not is_finite(desired_vel.y):
		desired_vel = Vector2.ZERO
	var vel := vessel.linear_velocity
	if not is_finite(vel.x) or not is_finite(vel.y):
		vel = Vector2.ZERO
	var err := desired_vel - vel
	var accel := maxf(_accel_max * maxf(vessel.power_ratio, 0.15), 8.0)
	var local := err.rotated(-vessel.global_rotation) / (accel * 0.9)
	if not is_finite(local.x) or not is_finite(local.y):
		local = Vector2.ZERO
	local.x = clampf(local.x, -1.0, 1.0)
	local.y = clampf(local.y, -1.0, 1.0)
	if allow_brake and local.x < -0.35 and vel.length_squared() > 900.0:
		vessel.control["thrust"] = Vector2.ZERO
		vessel.control["brake"] = true
	else:
		vessel.control["thrust"] = local
		vessel.control["brake"] = false

## Returns a unit direction steered away from nearby / ahead-lying asteroids.
func _avoid_asteroids(pos: Vector2, dir: Vector2) -> Vector2:
	if not is_finite(dir.x) or not is_finite(dir.y):
		return Vector2.RIGHT
	var dl := dir.length()
	if dl < 0.0001:
		return Vector2.ZERO
	var out := dir / dl
	var world_v: Variant = Game.world
	if world_v == null or not is_instance_valid(world_v):
		return out
	var list_v: Variant = (world_v as Object).get("asteroids")
	if not (list_v is Array):
		return out
	var look := 300.0
	var push_total := Vector2.ZERO
	for a_v: Variant in (list_v as Array):
		if not is_instance_valid(a_v):
			continue
		if not (a_v is Node2D):
			continue
		var a: Node2D = a_v
		var rv: Variant = a.get("radius")
		var ar := float(rv) if (rv is float or rv is int) else 80.0
		if not is_finite(ar):
			ar = 80.0
		var ap := a.global_position
		var min_d := ar + _self_radius + 70.0
		var rel := pos - ap
		var d := rel.length()
		if d < 0.001:
			rel = -out
			d = 1.0
		if d < min_d:
			push_total += (rel / d) * ((min_d - d) / min_d) * 2.2
		var to_a := ap - pos
		var along := to_a.dot(out)
		if along > -min_d * 0.1 and along < look + min_d:
			var perp_vec := to_a - out * along
			var perp := perp_vec.length()
			var danger := ar + _self_radius + 55.0
			if perp < danger:
				var side := Vector2(-out.y, out.x)
				if perp > 1.0:
					side = perp_vec / perp
				var near_f := 1.0 - clampf(along / (look + min_d), 0.0, 1.0)
				push_total += (-side) * ((danger - perp) / danger) * 1.6 * (0.4 + 0.6 * near_f)
	var res := out + push_total
	if res.length_squared() < 0.0001:
		res = out
	if not is_finite(res.x) or not is_finite(res.y):
		return out
	return res.normalized()

# --- states ---------------------------------------------------------------------------------

func _fly_patrol(delta: float) -> void:
	vessel.control["boost"] = false
	var pos := _center()
	var following := not waypoints.is_empty()
	if following:
		if wp_index < 0 or wp_index >= waypoints.size():
			wp_index = 0
		var wp := waypoints[wp_index]
		if pos.distance_to(wp) < 170.0:
			wp_index = (wp_index + 1) % waypoints.size()
		var to_w := waypoints[wp_index] - pos
		var wdist := to_w.length()
		var wdir := to_w / maxf(wdist, 0.001) if wdist > 0.001 else _forward()
		wdir = _avoid_asteroids(pos, wdir)
		if wdir.length_squared() > 0.0001:
			_steer_heading(wdir.angle())
		var cruise := clampf(_max_speed * 0.55, 70.0, 170.0)
		var spd := cruise * clampf(wdist / 260.0, 0.0, 1.0)
		_apply_velocity(wdir * spd, false)
		return
	if _patrol_idle > 0.0:
		_patrol_idle -= delta
	elif _has_patrol_point and pos.distance_to(_patrol_point) < 110.0:
		_patrol_idle = _rng.randf_range(0.6, 2.6)
		_has_patrol_point = false
	if not _has_patrol_point and _patrol_idle <= 0.0:
		var ang := _rng.randf_range(0.0, TAU)
		var rad := _rng.randf_range(patrol_radius * 0.35, patrol_radius)
		_patrol_point = home + Vector2(cos(ang), sin(ang)) * rad
		_has_patrol_point = true
	if _patrol_idle > 0.0 and not _has_patrol_point:
		# Drift to a stop and wait.
		_apply_velocity(Vector2.ZERO, false)
		vessel.control["turn"] = 0.0
		vessel.control["brake"] = vessel.linear_velocity.length() > 25.0
		return
	var to_p := _patrol_point - pos
	var dist := to_p.length()
	var dir := to_p / maxf(dist, 0.001) if dist > 0.001 else _forward()
	dir = _avoid_asteroids(pos, dir)
	if dir.length_squared() > 0.0001:
		_steer_heading(dir.angle())
	var cruise := clampf(_max_speed * 0.45, 60.0, 140.0)
	var speed := cruise * clampf(dist / 260.0, 0.0, 1.0)
	if dist < 40.0:
		speed = 0.0
	_apply_velocity(dir * speed, true)

func _fly_search(delta: float) -> void:
	vessel.control["boost"] = false
	var pos := _center()
	var to_p := last_known_pos - pos
	var dist := to_p.length()
	if _search_left <= 0.0 or dist < 140.0:
		_has_last_known = false
		_search_left = 0.0
		state = "patrol"
		_fly_patrol(delta)
		return
	var dir := to_p / maxf(dist, 0.001)
	dir = _avoid_asteroids(pos, dir)
	if dir.length_squared() > 0.0001:
		_steer_heading(dir.angle())
	var speed := clampf(_max_speed * 0.7, 90.0, 220.0) * clampf(dist / 320.0, 0.15, 1.0)
	_apply_velocity(dir * speed, true)

func _fly_flee(_delta: float) -> void:
	var pos := _center()
	if target != null and is_instance_valid(target):
		_threat_pos = Targeting.center(target)
		_threat_valid = true
	var away := Vector2.ZERO
	if _threat_valid:
		away = pos - _threat_pos
	if away.length_squared() < 1.0:
		if pos.distance_to(home) > 50.0:
			away = pos - home
		else:
			away = _forward()
	if away.length_squared() < 1.0:
		away = Vector2.RIGHT
	away = away.normalized()
	away = _avoid_asteroids(pos, away)
	if away.length_squared() > 0.0001:
		_steer_heading(away.angle())
	vessel.control["thrust"] = Vector2(1.0, 0.0)
	vessel.control["brake"] = false
	vessel.control["boost"] = vessel.fuel > 0.0

func _fly_engage(_delta: float) -> void:
	if target == null or not is_instance_valid(target) or target.is_queued_for_deletion():
		return
	vessel.control["boost"] = false
	var pos := _center()
	var tcenter := Targeting.center(target)
	var to_t := tcenter - pos
	var dist := to_t.length()
	if dist < 0.001:
		to_t = _forward()
		dist = 0.001
	var dir_to := to_t / dist
	var tvel := target.linear_velocity
	if not is_finite(tvel.x) or not is_finite(tvel.y):
		tvel = Vector2.ZERO
	var lead_time := dist / maxf(_aim_speed, 100.0)
	var lead := tcenter + tvel * lead_time
	var true_angle := (lead - pos).angle()
	var own_dps := float(vessel.stats.get("dps", 0.0))
	var target_armed := false
	if target.stats != null:
		target_armed = float(target.stats.get("dps", 0.0)) > 0.01
	if own_dps <= 0.01 and not target_armed:
		# No weapons left on either side: ram.
		var rdir := _avoid_asteroids(pos, dir_to)
		if rdir.length_squared() > 0.0001:
			_steer_heading(rdir.angle())
		vessel.control["thrust"] = Vector2(1.0, 0.0)
		vessel.control["brake"] = false
		vessel.control["boost"] = vessel.fuel > 0.0
		return
	# Aim wobble: low skill wobbles more.
	var wob_amp := aim_wobble * (1.5 - 0.6 * clampf(skill, 0.0, 1.0))
	var wob := wob_amp * (sin(_time * _wob_f1 + _wob_ph1) * 0.6 + sin(_time * _wob_f2 + _wob_ph2) * 0.4)
	var desired_angle := true_angle + wob
	# Preferred distance band and orbiting.
	var t_radius := Targeting.radius(target)
	var ram_dist := _self_radius + t_radius + 80.0
	var max_speed := _max_speed
	var orbit_dir := Vector2(-dir_to.y, dir_to.x) * orbit_sign
	var closing := (vessel.linear_velocity - tvel).dot(dir_to)
	var emergency := dist < ram_dist + 70.0
	var retreating := dist < band_min or emergency
	var desired_vel := Vector2.ZERO
	if emergency:
		desired_vel = -dir_to * max_speed * 1.15 + orbit_dir * 0.25 * max_speed
		if dist < ram_dist + 20.0:
			# Nose away when a collision is imminent and the guns cannot bear anyway.
			desired_angle = (-dir_to).angle() + wob * 0.3
	elif retreating:
		desired_vel = -dir_to * max_speed * 0.85 + orbit_dir * 0.35 * max_speed
	elif dist > band_max:
		var closing_speed := clampf((dist - band_max) * 1.6, 40.0, max_speed)
		desired_vel = dir_to * closing_speed
	else:
		var mid := (band_min + band_max) * 0.5
		var radial := clampf((dist - mid) * 0.7, -0.6, 0.6)
		desired_vel = orbit_dir * (0.55 * max_speed) + dir_to * (radial * max_speed)
	var dv_len := desired_vel.length()
	if dv_len > 0.001:
		var dv_dir := _avoid_asteroids(pos, desired_vel / dv_len)
		desired_vel = dv_dir * dv_len
	if is_finite(desired_angle):
		_steer_heading(desired_angle)
	_apply_velocity(desired_vel, retreating and closing > 15.0)
	vessel.control["boost"] = emergency and closing > 0.0 and vessel.fuel > 0.0
	# Fire each weapon slot when it bears on the lead point and the target is in its range.
	if _reaction_left <= 0.0 and not _weapons.is_empty():
		var rot := vessel.global_rotation
		var fire := _fire_dict()
		for w_v: Variant in _weapons:
			var w: Dictionary = w_v
			if dist > float(w["range"]) * 0.98:
				continue
			var wang := rot + float(w["rot"])
			var err := absf(wrapf(true_angle - wang, -PI, PI))
			if err <= fire_angle:
				fire[str(w["key"])] = true
