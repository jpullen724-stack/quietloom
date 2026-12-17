class_name Character
extends Node2D
## On-foot body inside a vessel's interior (Milestone 3).
##
## Parenting: while inside a vessel the Character is a child of that vessel at
## `position = interior_pos` (vessel-local px), so it rides along with the ship and engine
## physics interpolation keeps it glued. In the open world it is a child of `Game.world` and
## `interior_pos` is its world position. The interior's `occupants` list holds every Character
## that is inside (added on set_vessel, removed on exit / death / free).
##
## `fire_weapon` returns `{fired: false}` when it cannot fire, otherwise
## `{fired: true, hit_kind, pos, local_pos, target, door, part_uid}`:
##   hit_kind  "character" | "prop" | "wall" | "door" | "none"
##   pos       world-space impact point (also the tracer end)
##   local_pos vessel-local impact point
##   target    the Character hit (for hit_kind "character"), else null
##   door      the Door damaged / passed through (if any), else null
##   part_uid  the vessel part damaged (prop or wall), else 0
## Doors are untyped here on purpose: the interior module is built in parallel and this script
## only uses the documented ShipInterior / Door API.

const STEP_INTERVAL := 0.3
const WALK_ANIM_FRAME_TIME := 0.14

var team: int = C.TEAM_NEUTRAL
var is_player: bool = false
var kind: String = "civilian"
var hp: float = 100.0
var max_hp: float = 100.0
var alive: bool = true
var knocked_out: bool = false
var ko_until: float = 0.0
var stunned_until: float = 0.0
var vessel: Vessel = null
var interior_pos: Vector2 = Vector2.ZERO
var radius: float = 4.0
var vel: Vector2 = Vector2.ZERO
var facing: float = 0.0
var sneaking: bool = false
var sprinting: bool = false
var weapon: String = "pistol"
var ammo: Dictionary = {}
var alive_crew: bool = false
var is_pilot: bool = false
var last_shot_time: float = -999.0

var _next_shot_time: float = -999.0
var _step_timer: float = STEP_INTERVAL
var _anim_time: float = 0.0
var _anim_frame: int = 0
var _moving: bool = false
var _prev_sneaking: bool = false
var _cause_hint: String = ""
var _rng: RandomNumberGenerator = RandomNumberGenerator.new()
var _tex_kind: String = ""
var _tex_cache: Dictionary = {}

func _init() -> void:
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	z_index = 1
	_rng.randomize()
	ammo = OnFootData.starting_ammo()

# --- setup / parenting ------------------------------------------------------------------------

func setup(p_kind: String, p_team: int, v: Vessel, local_pos: Vector2) -> void:
	kind = p_kind if p_kind != "" else "civilian"
	team = p_team
	is_player = kind == "player"
	hp = 100.0
	max_hp = 100.0
	alive = true
	knocked_out = false
	ko_until = 0.0
	stunned_until = 0.0
	radius = 4.0
	vel = Vector2.ZERO
	facing = 0.0
	sneaking = false
	sprinting = false
	weapon = "pistol"
	ammo = OnFootData.starting_ammo()
	alive_crew = false
	is_pilot = false
	last_shot_time = -999.0
	_next_shot_time = -999.0
	_step_timer = STEP_INTERVAL
	_anim_time = 0.0
	_anim_frame = 0
	_moving = false
	_prev_sneaking = false
	_cause_hint = ""
	_tex_kind = ""
	_tex_cache.clear()
	set_vessel(v, local_pos)

## Reparents the body: to `v` at vessel-local `local_pos` when `v != null`, or to `Game.world`
## at world-space `local_pos` when `v == null`. Keeps the world position when `local_pos` matches
## the current world position expressed in the new frame.
func set_vessel(v: Vessel, local_pos: Vector2) -> void:
	var old_interior: Variant = _get_interior()
	if old_interior != null:
		_occupants_of(old_interior).erase(self)
	var new_parent: Node = null
	if v != null and is_instance_valid(v):
		new_parent = v
	elif Game.world != null and is_instance_valid(Game.world):
		new_parent = Game.world
	else:
		new_parent = get_parent()
	vessel = v
	interior_pos = local_pos
	position = local_pos
	if new_parent != null and new_parent != get_parent():
		var cur: Node = get_parent()
		if cur != null:
			cur.remove_child(self)
		new_parent.add_child(self)
	if vessel != null and alive:
		_register_occupant()
	if is_inside_tree():
		reset_physics_interpolation()
	queue_redraw()

func world_pos() -> Vector2:
	if vessel != null and is_instance_valid(vessel):
		return vessel.to_global(interior_pos)
	if is_inside_tree():
		return global_position
	return position

## Vessel-local muzzle / eye point: interior_pos + facing direction * 3 px.
func eye_local() -> Vector2:
	return interior_pos + Vector2.RIGHT.rotated(facing) * 3.0

func _exit_tree() -> void:
	if vessel != null and is_instance_valid(vessel) and vessel.has_method("get_interior"):
		var interior: Variant = vessel.get_interior()
		if interior != null:
			_occupants_of(interior).erase(self)

func _get_interior() -> Variant:
	if vessel == null or not is_instance_valid(vessel):
		return null
	if not vessel.has_method("get_interior"):
		return null
	return vessel.get_interior()

func _occupants_of(interior: Variant) -> Array:
	if interior == null:
		return []
	var occ_v: Variant = interior.get("occupants")
	if occ_v is Array:
		return occ_v
	return []

func _register_occupant() -> void:
	var interior: Variant = _get_interior()
	if interior == null:
		return
	var occ: Array = _occupants_of(interior)
	if not occ.has(self):
		occ.append(self)

func _unregister_occupant() -> void:
	var interior: Variant = _get_interior()
	if interior == null:
		return
	_occupants_of(interior).erase(self)

# --- movement ---------------------------------------------------------------------------------

func face_local(angle: float) -> void:
	if not is_equal_approx(facing, angle):
		facing = angle
		queue_redraw()

## Moves in vessel-local space. `dir` is vessel-local with length 0..1. Resolves against the
## interior, separates softly from other living characters, resolves again, emits sprint
## footstep noise every 0.3 s and checks docked vessels for a transfer through a dock door.
func move_local(dir: Vector2, speed: float, delta: float) -> void:
	_check_visual_flags()
	if not can_act():
		vel = Vector2.ZERO
		_set_moving_anim(false, delta)
		_step_timer = STEP_INTERVAL
		return
	var interior: Variant = _get_interior()
	if vessel == null or interior == null or delta <= 0.0:
		vel = Vector2.ZERO
		_set_moving_anim(false, delta)
		return
	var d: Vector2 = dir
	var dl: float = d.length_squared()
	if dl > 1.0001:
		d = d.normalized()
	elif dl < 1e-8:
		vel = Vector2.ZERO
		_set_moving_anim(false, delta)
		_step_timer = STEP_INTERVAL
		return
	var spd: float = maxf(speed, 0.0)
	vel = d * spd
	var start_pos: Vector2 = interior_pos
	var open_rects: Array = _dock_open_rects(interior)
	var p: Vector2 = interior.resolve_circle(interior_pos + vel * delta, radius, open_rects)
	p = _separate_from_others(interior, p)
	p = interior.resolve_circle(p, radius, open_rects)
	interior_pos = p
	position = p
	var moved: bool = p.distance_squared_to(start_pos) > 1e-6
	if moved and sprinting and not sneaking:
		_step_timer -= delta
		while _step_timer <= 0.0:
			_step_timer += STEP_INTERVAL
			_emit_noise(OnFootData.STEP_NOISE_RADIUS, "step")
	else:
		_step_timer = STEP_INTERVAL
	_set_moving_anim(moved, delta)
	if moved:
		_try_docked_transfer()

func _separate_from_others(interior: Variant, pos: Vector2) -> Vector2:
	var occ: Array = _occupants_of(interior)
	if occ.is_empty():
		return pos
	for o_v: Variant in occ:
		if not is_instance_valid(o_v) or o_v == self or not (o_v is Character):
			continue
		var c: Character = o_v
		if not c.alive or c.knocked_out or c.vessel != vessel:
			continue
		var diff: Vector2 = pos - c.interior_pos
		var min_d: float = radius + c.radius
		var d2: float = diff.length_squared()
		if d2 >= min_d * min_d:
			continue
		if d2 < 1e-8:
			var away: Vector2 = Vector2.RIGHT.rotated(facing + PI * 0.5)
			pos += away * min_d
		else:
			var dist: float = sqrt(d2)
			pos += diff / dist * (min_d - dist)
	return pos

## Own-local rectangles covering the open dock doorways of every vessel docked to ours. Tiles
## outside our own hull map whose centres fall inside them are passable, so a body can walk
## through the doorway band that lies beyond the edge of our interior grid.
func _dock_open_rects(interior: Variant) -> Array:
	var out: Array = []
	if vessel == null or not is_instance_valid(vessel) or vessel.docked_to == null and not _has_docked_targets(vessel):
		return out
	var partners: Array = []
	var targets_v: Variant = vessel.get("_docked_targets")
	if targets_v is Array:
		for t_v: Variant in targets_v:
			if t_v is Vessel and t_v != vessel and is_instance_valid(t_v):
				partners.append(t_v)
	var lead: Vessel = vessel.docked_to
	if lead != null and lead != vessel and is_instance_valid(lead):
		partners.append(lead)
	if partners.is_empty():
		return out
	var own_xf: Transform2D = vessel.global_transform
	for other_v: Vessel in partners:
		if not other_v.has_method("get_interior"):
			continue
		var oi_v: Variant = other_v.get_interior()
		if oi_v == null:
			continue
		for d_v: Variant in oi_v.doors:
			if not (d_v is Object):
				continue
			var dr: Variant = d_v
			if str(dr.kind) != "dock":
				continue
			if not (bool(dr.open) or bool(dr.broken)):
				continue
			var tiles_v: Variant = dr.tiles
			if not (tiles_v is Array) or (tiles_v as Array).is_empty():
				continue
			var min_x := 1 << 30
			var min_y := 1 << 30
			var max_x := -(1 << 30)
			var max_y := -(1 << 30)
			var ts := float(C.ITILE)
			for tv: Variant in tiles_v:
				var t: Vector2i = tv
				min_x = mini(min_x, t.x)
				min_y = mini(min_y, t.y)
				max_x = maxi(max_x, t.x + 1)
				max_y = maxi(max_y, t.y + 1)
			var r := Rect2(float(min_x) * ts, float(min_y) * ts, float(max_x - min_x) * ts, float(max_y - min_y) * ts)
			# World-space corners mapped into our own local frame, then made an axis-aligned rect.
			var o_lo := Vector2(INF, INF)
			var o_hi := Vector2(-INF, -INF)
			for corner: Vector2 in [r.position, Vector2(r.end.x, r.position.y), r.end, Vector2(r.position.x, r.end.y)]:
				var wpt: Vector2 = other_v.to_global(corner)
				var lp: Vector2 = own_xf.affine_inverse() * wpt
				o_lo = Vector2(minf(o_lo.x, lp.x), minf(o_lo.y, lp.y))
				o_hi = Vector2(maxf(o_hi.x, lp.x), maxf(o_hi.y, lp.y))
			out.append(Rect2(o_lo, o_hi - o_lo).grow(0.01))
	return out

func _has_docked_targets(v: Vessel) -> bool:
	var tv: Variant = v.get("_docked_targets")
	return tv is Array and not (tv as Array).is_empty()

func _try_docked_transfer() -> bool:
	if vessel == null or not is_instance_valid(vessel):
		return false
	var wp: Vector2 = world_pos()
	var targets_v: Variant = vessel.get("_docked_targets")
	if targets_v is Array:
		for t_v: Variant in targets_v:
			if t_v is Vessel and t_v != vessel and is_instance_valid(t_v):
				if _transfer_into(t_v, wp):
					return true
	var other: Vessel = vessel.docked_to
	if other != null and other != vessel and is_instance_valid(other):
		if _transfer_into(other, wp):
			return true
	return false

func _transfer_into(other: Vessel, wp: Vector2) -> bool:
	if not other.has_method("get_interior"):
		return false
	var oi_v: Variant = other.get_interior()
	if oi_v == null:
		return false
	var lp: Vector2 = other.to_local(wp)
	var tile := Vector2i(floori(lp.x / float(C.ITILE)), floori(lp.y / float(C.ITILE)))
	if bool(oi_v.is_walkable(tile)):
		set_vessel(other, lp)
		return true
	return false

## Zero-g / EVA animation tick: no interior to collide with, just drive the walk/idle frames.
func tick_eva_anim(moving: bool, delta: float) -> void:
	_check_visual_flags()
	_set_moving_anim(moving, delta)

func _set_moving_anim(moving: bool, delta: float) -> void:
	if moving:
		_anim_time += delta
		var f: int = 1 + (int(_anim_time / WALK_ANIM_FRAME_TIME) & 1)
		if not _moving or f != _anim_frame:
			_moving = true
			_anim_frame = f
			queue_redraw()
	else:
		if _moving or _anim_frame != 0:
			_moving = false
			_anim_frame = 0
			_anim_time = 0.0
			queue_redraw()

func _check_visual_flags() -> void:
	if _prev_sneaking != sneaking:
		_prev_sneaking = sneaking
		queue_redraw()

# --- status / hazards -------------------------------------------------------------------------

func can_act() -> bool:
	return alive and not knocked_out and Game.time >= stunned_until

func tick(delta: float) -> void:
	if not alive:
		return
	_check_visual_flags()
	if knocked_out and Game.time >= ko_until:
		knocked_out = false
		ko_until = 0.0
		queue_redraw()
	if stunned_until > 0.0 and Game.time >= stunned_until:
		stunned_until = 0.0
	if vessel == null or not is_instance_valid(vessel) or delta <= 0.0:
		return
	var interior: Variant = _get_interior()
	if interior == null:
		return
	_register_occupant()
	var rid: int = int(interior.room_at(interior_pos))
	if rid < 0:
		return
	var rooms_v: Variant = interior.get("rooms")
	if not (rooms_v is Dictionary):
		return
	var rooms: Dictionary = rooms_v
	if not rooms.has(rid):
		return
	var room_v: Variant = rooms[rid]
	if not (room_v is Dictionary):
		return
	var room: Dictionary = room_v
	var pressure: float = float(room.get("pressure", 1.0))
	if pressure < 0.1 and not is_player:
		_hazard_damage(12.0 * delta, "vacuum", "vacuum")
		if not alive:
			return
	var fire_v: Variant = room.get("fire", null)
	if fire_v is Dictionary:
		var fire_d: Dictionary = fire_v
		if not fire_d.is_empty():
			var tile := Vector2i(floori(interior_pos.x / float(C.ITILE)), floori(interior_pos.y / float(C.ITILE)))
			if fire_d.has(tile) and float(fire_d[tile]) > 0.0:
				_hazard_damage(8.0 * delta, "thermal", "fire")

func _hazard_damage(amount: float, dmg_type: String, cause: String) -> void:
	if amount <= 0.0 or not alive:
		return
	_cause_hint = cause
	take_damage(amount, dmg_type, null)
	_cause_hint = ""

func environment() -> Dictionary:
	var env := {
		"vessel": vessel,
		"room": -1,
		"pressure": 1.0,
		"fire": false,
		"smoke": 0.0,
		"lit": true,
	}
	if vessel == null or not is_instance_valid(vessel):
		return env
	var interior: Variant = _get_interior()
	if interior == null:
		return env
	var rid: int = int(interior.room_at(interior_pos))
	env["room"] = rid
	if rid < 0:
		return env
	var rooms_v: Variant = interior.get("rooms")
	if not (rooms_v is Dictionary):
		return env
	var rooms: Dictionary = rooms_v
	if not rooms.has(rid):
		return env
	var room_v: Variant = rooms[rid]
	if not (room_v is Dictionary):
		return env
	var room: Dictionary = room_v
	env["pressure"] = float(room.get("pressure", 1.0))
	env["smoke"] = float(room.get("smoke", 0.0))
	env["lit"] = bool(room.get("lit", true))
	var fire_v: Variant = room.get("fire", null)
	if fire_v is Dictionary:
		var fire_d: Dictionary = fire_v
		if not fire_d.is_empty():
			var tile := Vector2i(floori(interior_pos.x / float(C.ITILE)), floori(interior_pos.y / float(C.ITILE)))
			env["fire"] = fire_d.has(tile) and float(fire_d[tile]) > 0.0
	return env

# --- damage / life ----------------------------------------------------------------------------

func take_damage(amount: float, dmg_type: String, source: Variant = null, _from_local: Vector2 = Vector2.INF) -> void:
	if amount <= 0.0 or not alive:
		return
	var actual: float = minf(amount, hp)
	hp = maxf(0.0, hp - actual)
	if knocked_out:
		# A downed body wakes up one second after it is hurt.
		ko_until = minf(ko_until, Game.time + 1.0)
	Ev.emit("character_hurt", {"character": self, "amount": actual, "source": source})
	queue_redraw()
	if hp <= 0.0:
		var cause: String = _cause_hint if _cause_hint != "" else dmg_type
		_cause_hint = ""
		die(cause)
	else:
		_cause_hint = ""

func knock_out(seconds: float) -> void:
	if not alive:
		return
	knocked_out = true
	ko_until = Game.time + maxf(seconds, 0.0)
	vel = Vector2.ZERO
	_set_moving_anim(false, 0.0)
	queue_redraw()

func stun(seconds: float) -> void:
	if not alive:
		return
	stunned_until = maxf(stunned_until, Game.time + maxf(seconds, 0.0))
	vel = Vector2.ZERO
	queue_redraw()

func heal(amount: float) -> void:
	if amount <= 0.0 or not alive:
		return
	hp = minf(max_hp, hp + amount)
	queue_redraw()

func die(cause: String) -> void:
	if not alive:
		return
	alive = false
	hp = 0.0
	knocked_out = false
	sprinting = false
	sneaking = false
	vel = Vector2.ZERO
	_set_moving_anim(false, 0.0)
	_unregister_occupant()
	queue_redraw()
	Ev.emit("character_died", {"character": self, "cause": cause})

func _emit_noise(noise_radius: float, noise_kind: String) -> void:
	Ev.emit("noise", {
		"vessel": vessel,
		"pos": interior_pos,
		"radius": noise_radius,
		"kind": noise_kind,
		"source": self,
	})

# --- weapons ----------------------------------------------------------------------------------

## Hitscan shot along `dir_local` (vessel-local direction). See the file header for the result.
func fire_weapon(dir_local: Vector2) -> Dictionary:
	if not can_act():
		return {"fired": false}
	var interior: Variant = _get_interior()
	if interior == null or vessel == null:
		return {"fired": false}
	var w: Dictionary = OnFootData.weapon(weapon)
	if w.is_empty():
		return {"fired": false}
	if Game.time + 0.00001 < _next_shot_time:
		return {"fired": false}
	var uses_ammo: bool = bool(w.get("ammo", true))
	if uses_ammo and int(ammo.get(weapon, 0)) <= 0:
		return {"fired": false}
	var dir: Vector2 = dir_local
	if dir.length_squared() < 1e-8:
		dir = Vector2.RIGHT.rotated(facing)
	else:
		dir = dir.normalized()
	facing = dir.angle()
	queue_redraw()
	var muzzle: Vector2 = eye_local()
	var dmg: float = float(w.get("dmg", 0.0))
	var wrange: float = float(w.get("range", 200.0))
	var spread_rad: float = deg_to_rad(float(w.get("spread", 0.0)))
	var pellets: int = maxi(1, int(w.get("pellets", 1)))
	var pierce_left: int = int(w.get("pierce_doors", 0))
	var col_v: Variant = w.get("color", Color(1.0, 1.0, 1.0))
	var col: Color = col_v if col_v is Color else Color(1.0, 1.0, 1.0)
	var sound: String = str(w.get("sound", "gunshot"))
	var noise_radius: float = float(w.get("noise", 100.0))
	var world_muzzle: Vector2 = vessel.to_global(muzzle)
	var world_dir: Vector2 = vessel.global_transform.basis_xform(dir).normalized()
	if uses_ammo:
		ammo[weapon] = int(ammo.get(weapon, 0)) - 1
	last_shot_time = Game.time
	_next_shot_time = Game.time + 1.0 / maxf(float(w.get("rate", 1.0)), 0.001)
	var best: Dictionary = {}
	var best_score: int = -1
	for _i in pellets:
		var ang: float = dir.angle() + _rng.randf_range(-spread_rad, spread_rad)
		var pdir: Vector2 = Vector2.RIGHT.rotated(ang)
		var shot: Dictionary = _fire_pellet(interior, muzzle, pdir, wrange, dmg, pierce_left)
		var shot_local: Vector2 = shot.get("local_pos", muzzle)
		Ev.emit("fx_tracer", {"from": world_muzzle, "to": vessel.to_global(shot_local), "color": col})
		var score: int = _hit_priority(str(shot.get("hit_kind", "none")))
		if score > best_score:
			best_score = score
			best = shot
	if best.is_empty():
		best = {"hit_kind": "none", "local_pos": muzzle + dir * wrange, "target": null, "door": null, "part_uid": 0}
	var final_local: Vector2 = best.get("local_pos", muzzle)
	var result := {
		"fired": true,
		"hit_kind": str(best.get("hit_kind", "none")),
		"pos": vessel.to_global(final_local),
		"local_pos": final_local,
		"target": best.get("target", null),
		"door": best.get("door", null),
		"part_uid": int(best.get("part_uid", 0)),
	}
	Ev.emit("fx_muzzle", {
		"pos": world_muzzle,
		"dir": world_dir,
		"color": col,
		"size": float(w.get("muzzle_size", 1.0)),
	})
	_emit_noise(noise_radius, "gunshot")
	Sfx.play_at(sound, world_muzzle)
	return result

func _hit_priority(hit_kind: String) -> int:
	match hit_kind:
		"character":
			return 4
		"prop":
			return 3
		"door":
			return 2
		"wall":
			return 1
		_:
			return 0

func _fire_pellet(interior: Variant, muzzle: Vector2, dir: Vector2, max_range: float, dmg: float, pierce_left: int) -> Dictionary:
	var end: Vector2 = muzzle + dir * max_range
	var char_hit: Dictionary = _nearest_char_on_ray(interior, muzzle, dir, max_range)
	var seg_start: Vector2 = muzzle
	var door_ref: Variant = null
	var guard: int = 0
	while guard < 4:
		guard += 1
		var ih_v: Variant = interior.raycast(seg_start, end)
		if not (ih_v is Dictionary):
			break
		var ih: Dictionary = ih_v
		if not bool(ih.get("hit", false)):
			break
		var hit_local_v: Variant = ih.get("pos", seg_start)
		var hit_local: Vector2 = hit_local_v if hit_local_v is Vector2 else seg_start
		var hit_d: float = (hit_local - muzzle).dot(dir)
		if bool(char_hit.get("found", false)) and float(char_hit.get("dist", INF)) <= hit_d + 0.0001:
			return _character_shot(char_hit, muzzle, dir, dmg, door_ref)
		var tile := Vector2i(floori(hit_local.x / float(C.ITILE)), floori(hit_local.y / float(C.ITILE)))
		var tile_v: Variant = ih.get("tile", tile)
		if tile_v is Vector2i:
			tile = tile_v
		var door_v: Variant = ih.get("door", null)
		if door_v != null and door_v is Object:
			var door: Variant = door_v
			door_ref = door
			interior.damage_door(door, dmg)
			if pierce_left > 0:
				pierce_left -= 1
				var past: Vector2 = _past_door(door, hit_local, dir)
				if (past - muzzle).dot(dir) >= max_range - 0.01:
					return {"hit_kind": "door", "local_pos": hit_local, "target": null, "door": door_ref, "part_uid": 0}
				seg_start = past
				continue
			return {"hit_kind": "door", "local_pos": hit_local, "target": null, "door": door_ref, "part_uid": 0}
		var prop: Dictionary = _prop_at_tile(interior, tile)
		if not prop.is_empty():
			var puid: int = int(prop.get("part_uid", 0))
			if puid != 0:
				vessel.damage_part(puid, dmg * 1.5, "kinetic", vessel.to_global(hit_local), Vector2.ZERO, self)
			return {"hit_kind": "prop", "local_pos": hit_local, "target": null, "door": door_ref, "part_uid": puid}
		var uid: int = int(interior.part_at_local(hit_local))
		if uid != 0:
			vessel.damage_part(uid, dmg * 0.25, "kinetic", vessel.to_global(hit_local), Vector2.ZERO, self)
		return {"hit_kind": "wall", "local_pos": hit_local, "target": null, "door": door_ref, "part_uid": uid}
	if bool(char_hit.get("found", false)):
		return _character_shot(char_hit, muzzle, dir, dmg, door_ref)
	return {"hit_kind": "none", "local_pos": end, "target": null, "door": door_ref, "part_uid": 0}

func _character_shot(char_hit: Dictionary, muzzle: Vector2, dir: Vector2, dmg: float, door_ref: Variant) -> Dictionary:
	var target_v: Variant = char_hit.get("target", null)
	if not (target_v is Character):
		return {"hit_kind": "none", "local_pos": muzzle + dir * 0.0, "target": null, "door": door_ref, "part_uid": 0}
	var target: Character = target_v
	var hit_local: Vector2 = muzzle + dir * float(char_hit.get("dist", 0.0))
	target.take_damage(dmg, "kinetic", self, interior_pos)
	return {"hit_kind": "character", "local_pos": hit_local, "target": target, "door": door_ref, "part_uid": 0}

func _nearest_char_on_ray(interior: Variant, origin: Vector2, dir: Vector2, max_dist: float) -> Dictionary:
	var best := {"found": false, "dist": max_dist, "target": null}
	var occ: Array = _occupants_of(interior)
	if occ.is_empty():
		return best
	var best_d: float = max_dist
	for o_v: Variant in occ:
		if not is_instance_valid(o_v) or o_v == self or not (o_v is Character):
			continue
		var c: Character = o_v
		if not c.alive or c.vessel != vessel:
			continue
		var oc: Vector2 = origin - c.interior_pos
		var b: float = oc.dot(dir)
		var r: float = c.radius
		var cval: float = oc.dot(oc) - r * r
		var disc: float = b * b - cval
		if disc < 0.0:
			continue
		var sq: float = sqrt(disc)
		var t: float = -b - sq
		if t < 0.0:
			if cval <= 0.0:
				t = 0.0
			else:
				t = -b + sq
				if t < 0.0:
					continue
		if t <= best_d:
			best_d = t
			best["found"] = true
			best["dist"] = t
			best["target"] = c
	return best

func _past_door(door: Variant, hit_pos: Vector2, dir: Vector2) -> Vector2:
	var tiles_v: Variant = door.tiles
	if tiles_v is Array and not (tiles_v as Array).is_empty():
		var tiles: Array = tiles_v
		var min_x: float = INF
		var min_y: float = INF
		var max_x: float = -INF
		var max_y: float = -INF
		for t_v: Variant in tiles:
			if not (t_v is Vector2i):
				continue
			var t: Vector2i = t_v
			var x0: float = float(t.x * C.ITILE)
			var y0: float = float(t.y * C.ITILE)
			min_x = minf(min_x, x0)
			min_y = minf(min_y, y0)
			max_x = maxf(max_x, x0 + float(C.ITILE))
			max_y = maxf(max_y, y0 + float(C.ITILE))
		if is_finite(min_x) and (absf(dir.x) > 0.0001 or absf(dir.y) > 0.0001):
			var exit_d: float = INF
			if absf(dir.x) > 0.0001:
				var fx: float = ((max_x - hit_pos.x) if dir.x > 0.0 else (min_x - hit_pos.x)) / dir.x
				exit_d = minf(exit_d, maxf(fx, 0.0))
			if absf(dir.y) > 0.0001:
				var fy: float = ((max_y - hit_pos.y) if dir.y > 0.0 else (min_y - hit_pos.y)) / dir.y
				exit_d = minf(exit_d, maxf(fy, 0.0))
			if is_finite(exit_d):
				return hit_pos + dir * (exit_d + 0.05)
	return hit_pos + dir * 20.0

func _prop_at_tile(interior: Variant, tile: Vector2i) -> Dictionary:
	var props_v: Variant = interior.get("props")
	if not (props_v is Array):
		return {}
	for p_v: Variant in props_v:
		if p_v is Dictionary:
			var p: Dictionary = p_v
			var pt_v: Variant = p.get("tile", null)
			if pt_v is Vector2i and pt_v == tile:
				return p
	return {}

## Melee strike in a 70 degree cone, 14 px reach: silent takedown (KO 30 s, noise 30) when the
## target cannot act or the attacker is behind it (> 100 deg), otherwise 30 damage + stun 1.5 s
## and noise 60. Returns the target Character or null.
func melee_attack() -> Character:
	if not can_act():
		return null
	var interior: Variant = _get_interior()
	if vessel == null or interior == null:
		return null
	var occ: Array = _occupants_of(interior)
	if occ.is_empty():
		return null
	var fdir: Vector2 = Vector2.RIGHT.rotated(facing)
	var half_cone: float = deg_to_rad(35.0)
	var best: Character = null
	var best_d: float = 14.0 + 0.0001
	for o_v: Variant in occ:
		if not is_instance_valid(o_v) or o_v == self or not (o_v is Character):
			continue
		var c: Character = o_v
		if not c.alive or c.vessel != vessel:
			continue
		var to_c: Vector2 = c.interior_pos - interior_pos
		var dist: float = to_c.length()
		if dist > 14.0 or dist >= best_d:
			continue
		if dist > 0.0001:
			var ang: float = absf(fdir.angle_to(to_c))
			if ang > half_cone:
				continue
		best_d = dist
		best = c
	if best == null:
		return null
	var to_self: Vector2 = interior_pos - best.interior_pos
	var behind: bool = false
	if to_self.length_squared() > 1e-8:
		var tdir: Vector2 = Vector2.RIGHT.rotated(best.facing)
		var angle_deg: float = rad_to_deg(acos(clampf(tdir.dot(to_self.normalized()), -1.0, 1.0)))
		behind = angle_deg > 100.0
	var silent: bool = behind or not best.can_act()
	if silent:
		best.knock_out(30.0)
		_emit_noise(30.0, "melee")
		Sfx.play_at("melee", world_pos(), 0.5)
	else:
		best.take_damage(30.0, "melee", self, interior_pos)
		best.stun(1.5)
		_emit_noise(60.0, "melee")
		Sfx.play_at("melee", world_pos(), 0.8)
	return best

# --- drawing ----------------------------------------------------------------------------------

func _get_tex(frame: int) -> Texture2D:
	if _tex_kind != kind:
		_tex_kind = kind
		_tex_cache.clear()
	if _tex_cache.has(frame):
		var cached: Variant = _tex_cache[frame]
		return cached if cached is Texture2D else null
	var found: Texture2D = null
	if Art.has_method("character_tex"):
		var res: Variant = Art.call("character_tex", kind, frame)
		if res is Texture2D:
			found = res
	_tex_cache[frame] = found
	return found

func _draw() -> void:
	var frame: int = 0
	if alive and not knocked_out and _moving:
		frame = _anim_frame
	var tex: Texture2D = _get_tex(frame)
	if tex == null and frame != 0:
		tex = _get_tex(0)
	var tint: Color = Color(1.0, 1.0, 1.0, 1.0)
	if not alive:
		tint = Color(0.40, 0.42, 0.46, 0.85)
	elif knocked_out:
		tint = Color(0.72, 0.76, 0.82, 0.95)
	elif sneaking:
		tint = Color(0.52, 0.56, 0.64, 0.95)
	var rot: float = facing
	if knocked_out and alive:
		rot += PI * 0.5
	# 2.5D drop shadow under every character (keeps sprites grounded on ship decks and planets).
	var shadow_on := true
	if Settings != null:
		var d25c: Variant = Settings.get_value("view_25d")
		if d25c != null:
			shadow_on = bool(d25c)
	if shadow_on and alive and not knocked_out:
		draw_set_transform(Vector2(1.6, 2.4), 0.0, Vector2(1.0, 0.62))
		draw_circle(Vector2.ZERO, radius + 1.4, Color(0.01, 0.015, 0.03, 0.42))
		draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
	if tex != null:
		# character_tex() returns the shared atlas: draw only this kind/frame's 12x12 region.
		var src := Rect2(0.0, 0.0, 12.0, 12.0)
		if Art.has_method("character_rect"):
			var rv: Variant = Art.call("character_rect", kind, frame)
			if rv is Rect2:
				src = rv as Rect2
		draw_set_transform(Vector2.ZERO, rot, Vector2.ONE)
		draw_texture_rect_region(tex, Rect2(-src.size * 0.5, src.size), src, tint)
		draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
	else:
		_draw_fallback(rot, tint)
	if knocked_out and alive:
		var font: Font = ThemeDB.fallback_font
		if font != null:
			draw_string(font, Vector2(-3.0, -6.0), "z", HORIZONTAL_ALIGNMENT_LEFT, -1, 7, Color(0.86, 0.93, 1.0, 0.9))

func _draw_fallback(rot: float, tint: Color) -> void:
	var base: Color = OnFootData.kind_color(kind)
	var col := Color(base.r * tint.r, base.g * tint.g, base.b * tint.b, base.a * tint.a)
	var wedge := Color(minf(col.r + 0.25, 1.0), minf(col.g + 0.25, 1.0), minf(col.b + 0.25, 1.0), col.a)
	draw_set_transform(Vector2.ZERO, rot, Vector2.ONE)
	draw_circle(Vector2.ZERO, radius, col)
	draw_colored_polygon(PackedVector2Array([
		Vector2(radius + 1.6, 0.0),
		Vector2(radius - 1.2, -2.6),
		Vector2(radius - 1.2, 2.6),
	]), wedge)
	draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
