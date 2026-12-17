class_name Vessel
extends RigidBody2D
## Runtime ship instance (DESIGN.md 3.3 / 3.4). Owns a copy of a ShipDesign, simulates flight,
## power, heat, shields, logic, damage and splitting.

signal part_destroyed(vessel, uid, pos)
signal vessel_split(vessel, fragment)
signal vessel_destroyed(vessel)
signal structure_changed

const DIRS4: Array[Vector2i] = [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]
const NOZZLES: Array[Vector2] = [Vector2(1, 0), Vector2(-1, 0), Vector2(0, 1), Vector2(0, -1)]
const COLLISION_MIN_SPEED := 120.0
const COLLISION_DMG_FACTOR := 0.06
const BOOST_MULT := 1.8
const BOOST_FUEL_PER_SEC := 0.8
## Fly-by-wire manoeuvring: share of main-engine rated thrust the ship can vector to fill missing
## reverse / lateral authority (so a forward-only hull can back up or slide without flipping).
const MANEUVER_REVERSE_FRACTION := 0.45
const MANEUVER_LATERAL_FRACTION := 0.40
const SHIELD_REGEN_DELAY := 2.0
const OVERHEAT_DPS := 3.0
const OVERHEAT_INTERVAL := 2.0
const LOGIC_PERIOD := 0.1
const SPREAD_CHANCE := 0.10
const MAX_CONTACTS := 8

var design: ShipDesign = null
var hp: Dictionary = {}
var team: int = C.TEAM_NEUTRAL
var kind: String = "ship"
var control: Dictionary = {"thrust": Vector2.ZERO, "turn": 0.0, "fire": {}, "boost": false, "brake": false}
var pilot: Node = null
var is_derelict: bool = false
var shield: float = 0.0
var energy: float = 0.0
var heat: float = 0.0
var fuel: float = 0.0
var power_ratio: float = 1.0
var docked_to: Vessel = null
var stats: Dictionary = {}
var brain: Node = null
var channels: Dictionary = {}
var cargo: Dictionary = {}
## True while the cut-away interior view of this vessel should be drawn (set by on-foot / vision code).
var interior_visible: bool = false
var _interior: ShipInterior = null

# --- internals ------------------------------------------------------------------------------
var _dirty: bool = false
var _needs_ready_rebuild: bool = false
var _in_integrate: bool = false
var _tick_start_usec: int = 0
var tick_usec: int = 0
var _flash: bool = false

var _shape_nodes: Array[CollisionShape2D] = []
var _hull: VesselHull = null
var _glow: VesselGlow = null
var _plumes: VesselPlumes = null
var _interior_view: InteriorView = null
var _glow_mat: CanvasItemMaterial = null

var _thrusters: Array[Dictionary] = []
# Thruster hot-path copies in packed arrays (indexed like _thrusters) so the per-tick loops do not
# do thousands of Dictionary lookups on huge builds.
var _thr_u: PackedInt32Array = PackedInt32Array()
var _thr_ch: PackedStringArray = PackedStringArray()
var _thr_x: PackedFloat32Array = PackedFloat32Array()
var _thr_y: PackedFloat32Array = PackedFloat32Array()
var _thr_dx: PackedFloat32Array = PackedFloat32Array()
var _thr_dy: PackedFloat32Array = PackedFloat32Array()
var _thr_f: PackedFloat32Array = PackedFloat32Array()
var _thr_p: PackedFloat32Array = PackedFloat32Array()
var _thr_h: PackedFloat32Array = PackedFloat32Array()
var _thr_omni: PackedByteArray = PackedByteArray()
var _thr_lvl: PackedFloat32Array = PackedFloat32Array()
# Display cache for the hull / glow draw passes: one Array entry per part
# [uid, tex, dst_rect, src_rect, emissive_tex, part_paint]; _vis_emissive lists cache indices with glow.
var _vis_cache: Array = []
var _vis_emissive: PackedInt32Array = PackedInt32Array()
# Merged ink/outline/shadow mask built from the part sprites (see ShipSilhouette).
var _sil_tex: ImageTexture = null
var _sil_rect: Rect2 = Rect2()
var _overheat_vis_acc: float = 0.0
var _gens: Array[Dictionary] = []
var _consumers: Array[Dictionary] = []
var _torque_parts: Array[Dictionary] = []
var _shields: Array[Dictionary] = []
var _diss_parts: Array[Dictionary] = []
var _logic_parts: Array[Dictionary] = []
var _clamps: Array[Dictionary] = []

var _thrust_levels: Dictionary = {}     # uid -> effective level (0..1+)
var _disabled: Dictionary = {}          # uid -> seconds remaining
var _burns: Dictionary = {}             # uid -> {dps, left, spread}
var _hurt_flash: Dictionary = {}        # uid -> seconds remaining
var _had_flash: bool = false
var _plumes_active: bool = false
var _shield_hold: float = 0.0
var _overheat_cd: float = 0.0
var _now_overheated: bool = false
var _logic_accum: float = 0.0
var _logic_time: float = 0.0
var _last_paint: int = -1
var _rng: RandomNumberGenerator = RandomNumberGenerator.new()

# docking internals (leader side keeps _docked_targets; follower side keeps _dock_*)
var _docked_targets: Array[Vessel] = []
var _dock_rel: Transform2D = Transform2D.IDENTITY
var _dock_clamp_uid: int = 0
var _dock_target_cell: Vector2i = Vector2i.ZERO
var _dock_side: int = 0
var _dock_prev_freeze: bool = false
var _dock_prev_freeze_mode: int = RigidBody2D.FREEZE_MODE_STATIC
var _dock_sig_connected: bool = false
var _collision_grace_until_ms: int = 0
# Fragments created from inside _integrate_forces are spawned deferred (physics queries are flushing).
var _pending_frags: Array[Dictionary] = []
var _pending_spawn_scheduled: bool = false

func _init() -> void:
	collision_layer = C.L_VESSEL
	collision_mask = C.L_VESSEL | C.L_STATIC
	gravity_scale = 0.0
	linear_damp_mode = RigidBody2D.DAMP_MODE_REPLACE
	linear_damp = 0.3
	angular_damp_mode = RigidBody2D.DAMP_MODE_REPLACE
	angular_damp = 1.5
	contact_monitor = true
	max_contacts_reported = MAX_CONTACTS
	can_sleep = false
	# Continuous collision detection (swept ray from the centre of mass) so fast ships and drones do
	# not tunnel through hulls or rock. Cast-ray mode is used rather than cast-shape because
	# cast-shape shoves ships apart when they rest flush (docked or spawned touching).
	continuous_cd = RigidBody2D.CCD_MODE_CAST_RAY
	center_of_mass_mode = RigidBody2D.CENTER_OF_MASS_MODE_CUSTOM
	_rng.seed = 0x51A7C0DE
	_ensure_nodes()

func _enter_tree() -> void:
	add_to_group("vessels")
	Ev.on("part_damaged", _on_ev_part_damaged)
	if _interior != null:
		_interior.view = _interior_view
		_interior.bind_events()

## The interior is built lazily; if an outside hit below 50 % hp can breach a room (25 % roll) the
## interior is built right then so the breach is not missed before the first get_interior() call.
func _on_ev_part_damaged(data: Dictionary) -> void:
	if _interior != null:
		return
	if design == null or data.get("vessel") != self:
		return
	var uid := int(data.get("uid", 0))
	if uid <= 0 or not design.parts.has(uid):
		return
	var mx := part_hp_max(uid)
	if mx <= 0.0:
		return
	if part_hp(uid) / mx >= ShipInterior.BREACH_HP_FRACTION:
		return
	if ShipInterior.breach_roll(uid) >= ShipInterior.BREACH_OUTSIDE_CHANCE:
		return
	var inter := get_interior()
	if inter != null:
		inter.handle_external_damage(data)

func _ready() -> void:
	if _needs_ready_rebuild and design != null:
		_needs_ready_rebuild = false
		_do_rebuild()
		reset_physics_interpolation()
	if not _docked_targets.is_empty():
		_connect_dock_signal()

func _exit_tree() -> void:
	_disconnect_dock_signal()
	Ev.off("part_damaged", _on_ev_part_damaged)
	if _interior != null:
		_interior.dispose()
	# Release links without touching the physics server while the tree is coming apart.
	if not _docked_targets.is_empty():
		var list: Array[Vessel] = _docked_targets.duplicate()
		_docked_targets.clear()
		for t: Vessel in list:
			if t != null and is_instance_valid(t) and t.docked_to == self:
				t.docked_to = null
				t._restore_freeze()
				Ev.emit("vessel_undocked", {"leader": null, "vessel": t, "reason": "leader_freed"})
	if docked_to != null and is_instance_valid(docked_to):
		docked_to._docked_targets.erase(self)
		Ev.emit("vessel_undocked", {"leader": null, "vessel": self, "reason": "leader_freed"})
	docked_to = null

func _ensure_nodes() -> void:
	if _hull != null:
		return
	_plumes = VesselPlumes.new()
	_plumes.name = "Plumes"
	_plumes.vessel = self
	_plumes.z_index = -1
	_glow_mat = CanvasItemMaterial.new()
	_glow_mat.blend_mode = CanvasItemMaterial.BLEND_MODE_ADD
	_plumes.material = _glow_mat
	add_child(_plumes, false, Node.INTERNAL_MODE_DISABLED)

	_hull = VesselHull.new()
	_hull.name = "Hull"
	_hull.vessel = self
	add_child(_hull, false, Node.INTERNAL_MODE_DISABLED)

	_glow = VesselGlow.new()
	_glow.name = "Glow"
	_glow.vessel = self
	_glow.material = _glow_mat
	add_child(_glow, false, Node.INTERNAL_MODE_DISABLED)

	_interior_view = InteriorView.new()
	_interior_view.name = "Interior"
	_interior_view.vessel = self
	_interior_view.z_index = 1
	add_child(_interior_view, false, Node.INTERNAL_MODE_DISABLED)

# --- setup / rebuild ------------------------------------------------------------------------

func setup(d: ShipDesign, opts: Dictionary = {}) -> void:
	_ensure_nodes()
	if not _docked_targets.is_empty() or docked_to != null:
		undock()
	if d == null:
		design = ShipDesign.new()
	else:
		design = d.clone()
	team = int(opts.get("team", C.TEAM_NEUTRAL))
	kind = design.kind
	control = {"thrust": Vector2.ZERO, "turn": 0.0, "fire": {}, "boost": false, "brake": false}
	pilot = null
	brain = null
	cargo = {}
	channels = {}
	heat = 0.0
	energy = 0.0
	shield = 0.0
	fuel = 0.0
	power_ratio = 1.0
	hp.clear()
	_thrust_levels.clear()
	_disabled.clear()
	_burns.clear()
	_hurt_flash.clear()
	_had_flash = false
	_plumes_active = false
	_shield_hold = 0.0
	_overheat_cd = 0.0
	_now_overheated = false
	_logic_accum = 0.0
	_logic_time = 0.0
	_last_paint = -1
	_dirty = false
	_docked_targets.clear()
	docked_to = null
	interior_visible = false
	if _interior != null:
		_interior.on_new_setup()

	_do_rebuild()

	var com_v: Variant = stats.get("com", Vector2.ZERO)
	var com: Vector2 = com_v if com_v is Vector2 else Vector2.ZERO
	var xf_v: Variant = opts.get("xform", null)
	if xf_v is Transform2D:
		global_transform = xf_v
	else:
		var pos_v: Variant = opts.get("pos", Vector2.ZERO)
		var pos: Vector2 = pos_v if pos_v is Vector2 else Vector2.ZERO
		var rot := float(opts.get("rot", 0.0))
		rotation = rot
		global_position = pos - com.rotated(rot)
	var vel_v: Variant = opts.get("vel", Vector2.ZERO)
	linear_velocity = vel_v if vel_v is Vector2 else Vector2.ZERO
	angular_velocity = float(opts.get("ang_vel", 0.0))

	var given_v: Variant = opts.get("hp", null)
	if given_v is Dictionary and not (given_v as Dictionary).is_empty():
		var given: Dictionary = given_v
		for uid_v: Variant in design.parts:
			var uid: int = int(uid_v)
			if given.has(uid):
				hp[uid] = clampf(float(given[uid]), 0.0, part_hp_max(uid))
			elif given.has(str(uid)):
				hp[uid] = clampf(float(given[str(uid)]), 0.0, part_hp_max(uid))

	var derelict_opt: bool = bool(opts.get("derelict", false))
	is_derelict = derelict_opt or not _has_core()

	# Pools start full on a fresh vessel.
	energy = float(stats.get("battery", 0.0))
	fuel = float(stats.get("fuel_cap", 0.0))
	shield = float(stats.get("shield_cap", 0.0))
	heat = 0.0
	power_ratio = 1.0
	_refresh_systems()
	_queue_visuals()
	if is_inside_tree():
		reset_physics_interpolation()
		_needs_ready_rebuild = false
	else:
		_needs_ready_rebuild = true
	Ev.emit("vessel_spawned", {"vessel": self})

## Heat added from outside (weapons, fires). Clamped to the heat capacity by the simulation.
## Non-finite or negative amounts are ignored so malformed weapon data cannot poison `heat`.
func add_heat(amount: float) -> void:
	if amount > 0.0 and is_finite(amount):
		heat = minf(heat + amount, 1.0e6)

## External power multiplier (cryo, ion storms). 1 = normal. Multiplies power_ratio every tick.
var power_mult: float = 1.0
var _chill: float = 0.0
var _chill_left: float = 0.0
var _shred: Dictionary = {}            # uid -> {amount, left}

## Chills the whole vessel: power_ratio is multiplied by (1 - slow) for `seconds`.
func apply_chill(slow: float, seconds: float) -> void:
	if slow <= 0.0 or seconds <= 0.0:
		return
	_chill = maxf(_chill, clampf(slow, 0.0, 0.95))
	_chill_left = maxf(_chill_left, seconds)

## Strips armor from one part for a while, so it takes more damage.
func apply_shred(uid: int, amount: float, seconds: float) -> void:
	if design == null or not design.parts.has(uid) or amount <= 0.0 or seconds <= 0.0:
		return
	var cur: Dictionary = _shred.get(uid, {"amount": 0.0, "left": 0.0})
	cur["amount"] = maxf(float(cur["amount"]), clampf(amount, 0.0, 0.9))
	cur["left"] = maxf(float(cur["left"]), seconds)
	_shred[uid] = cur

## Recompute shapes, mass, centre of mass, inertia, stats and redraw. Immediate unless called
## from inside the physics integration step, where it is batched to the next tick.
func rebuild() -> void:
	if _in_integrate:
		_dirty = true
	else:
		_do_rebuild()

func _mark_dirty() -> void:
	_dirty = true
	if not is_inside_tree():
		_do_rebuild()

func _do_rebuild() -> void:
	_dirty = false
	if design == null:
		return
	stats = design.compute_stats()
	kind = design.kind
	_sync_hp()
	_rebuild_shapes()

	var mass_v := float(stats.get("mass", 0.0))
	mass = maxf(mass_v, 0.001)
	center_of_mass_mode = RigidBody2D.CENTER_OF_MASS_MODE_CUSTOM
	var com_v: Variant = stats.get("com", Vector2.ZERO)
	center_of_mass = com_v if com_v is Vector2 else Vector2.ZERO
	inertia = maxf(float(stats.get("inertia", 0.0)), 1.0)

	energy = clampf(energy, 0.0, float(stats.get("battery", 0.0)))
	fuel = clampf(fuel, 0.0, float(stats.get("fuel_cap", 0.0)))
	shield = clampf(shield, 0.0, float(stats.get("shield_cap", 0.0)))
	_trim_cargo()

	_refresh_systems()
	if not _has_core():
		is_derelict = true
	_queue_visuals()
	if _interior != null:
		_interior.on_structure_changed()
	structure_changed.emit()

func _sync_hp() -> void:
	for uid_v: Variant in hp.keys():
		var uid: int = int(uid_v)
		if not design.parts.has(uid):
			hp.erase(uid)
	for uid_v: Variant in design.parts:
		var uid: int = int(uid_v)
		var mx := part_hp_max(uid)
		if not hp.has(uid):
			hp[uid] = mx
		else:
			var cur := float(hp[uid])
			if cur > mx:
				hp[uid] = mx
			elif cur < 0.0:
				hp[uid] = 0.0

func _trim_cargo() -> void:
	if cargo.is_empty():
		return
	var cap := cargo_cap()
	var total := 0
	for k_v: Variant in cargo:
		total += int(cargo[k_v])
	if total <= cap:
		return
	var over := total - cap
	var keys: Array = cargo.keys()
	for i in range(keys.size() - 1, -1, -1):
		if over <= 0:
			break
		var k: Variant = keys[i]
		var q := int(cargo[k])
		if q <= over:
			over -= q
			cargo.erase(k)
		else:
			cargo[k] = q - over
			over = 0

## Number of collision shapes currently used by this vessel.
func shape_count() -> int:
	return _shape_nodes.size()

func _rebuild_shapes() -> void:
	# CollisionShape2D only registers with a CollisionObject2D when it is a direct child of it
	# (Godot requires this), so the merged rectangles live directly on the Vessel body.
	for cs: CollisionShape2D in _shape_nodes:
		if cs != null and is_instance_valid(cs):
			if cs.get_parent() == self:
				remove_child(cs)
			cs.queue_free()
	_shape_nodes.clear()
	if design == null:
		return
	var rects := _greedy_rects()
	for r: Rect2i in rects:
		var cs := CollisionShape2D.new()
		var shape := RectangleShape2D.new()
		shape.size = Vector2(float(r.size.x * C.PART), float(r.size.y * C.PART))
		cs.shape = shape
		cs.position = Vector2((float(r.position.x) + float(r.size.x) * 0.5) * float(C.PART), (float(r.position.y) + float(r.size.y) * 0.5) * float(C.PART))
		add_child(cs, false, Node.INTERNAL_MODE_DISABLED)
		_shape_nodes.append(cs)

## Greedy-meshes the occupied cells into as few rectangles as possible.
func _greedy_rects() -> Array[Rect2i]:
	var out: Array[Rect2i] = []
	if design == null or design.parts.is_empty():
		return out
	var rows: Dictionary = {}     # y -> {x: true}
	var row_xs: Dictionary = {}   # y -> sorted Array[int]
	for uid_v: Variant in design.parts:
		var p: Dictionary = design.parts[uid_v]
		var def_id := str(p.get("def", ""))
		if not DB.parts.has(def_id):
			continue
		var cell: Vector2i = p.get("cell", Vector2i.ZERO)
		var size: Vector2i = DB.part_size(def_id, int(p.get("rot", 0)))
		for dy in size.y:
			var y := cell.y + dy
			var row: Dictionary = rows.get(y, {})
			if not rows.has(y):
				rows[y] = row
			for dx in size.x:
				row[cell.x + dx] = true
	var ys: Array = rows.keys()
	ys.sort()
	for y_v: Variant in ys:
		var y: int = int(y_v)
		var row: Dictionary = rows[y]
		var xs: Array = row.keys()
		xs.sort()
		row_xs[y] = xs
	var used_rows: Dictionary = {} # y -> {x: true}
	for y_v: Variant in ys:
		var y: int = int(y_v)
		var xs: Array = row_xs[y]
		var used_row: Dictionary = used_rows.get(y, {})
		if not used_rows.has(y):
			used_rows[y] = used_row
		var i := 0
		while i < xs.size():
			var x: int = int(xs[i])
			if used_row.has(x):
				i += 1
				continue
			# extend width
			var w := 1
			while i + w < xs.size() and int(xs[i + w]) == x + w and not used_row.has(x + w):
				w += 1
			# extend height
			var h := 1
			while true:
				var ny := y + h
				if not rows.has(ny):
					break
				var nrow: Dictionary = rows[ny]
				var nused: Dictionary = used_rows.get(ny, {})
				var ok := true
				for xx in range(x, x + w):
					if not nrow.has(xx) or nused.has(xx):
						ok = false
						break
				if not ok:
					break
				h += 1
			# mark used
			for yy in range(y, y + h):
				var urow: Dictionary = used_rows.get(yy, {})
				if not used_rows.has(yy):
					used_rows[yy] = urow
					used_rows[yy] = urow
				for xx in range(x, x + w):
					urow[xx] = true
			out.append(Rect2i(x, y, w, h))
			i += w
	return out

func _refresh_systems() -> void:
	_thrusters.clear()
	_thr_u.resize(0)
	_thr_ch.resize(0)
	_thr_x.resize(0)
	_thr_y.resize(0)
	_thr_dx.resize(0)
	_thr_dy.resize(0)
	_thr_f.resize(0)
	_thr_p.resize(0)
	_thr_h.resize(0)
	_thr_omni.resize(0)
	_thr_lvl.resize(0)
	_gens.clear()
	_consumers.clear()
	_torque_parts.clear()
	_shields.clear()
	_diss_parts.clear()
	_logic_parts.clear()
	_clamps.clear()
	_thrust_levels.clear()
	if design == null:
		_vis_cache.clear()
		_vis_emissive.resize(0)
		return
	for uid_v: Variant in design.parts:
		var uid: int = int(uid_v)
		var p: Dictionary = design.parts[uid_v]
		var def_id := str(p.get("def", ""))
		var def: Dictionary = DB.parts.get(def_id, {})
		if def.is_empty():
			continue
		var rot := posmod(int(p.get("rot", 0)), 4)
		var cell: Vector2i = p.get("cell", Vector2i.ZERO)
		var size: Vector2i = DB.part_size(def_id, rot)
		var centre := Vector2((float(cell.x) + float(size.x) * 0.5) * float(C.PART), (float(cell.y) + float(size.y) * 0.5) * float(C.PART))
		var ch_v: Variant = p.get("channel", "")
		var ch: String = str(ch_v) if (ch_v is String or ch_v is StringName) else ""
		var power := float(def.get("power", 0.0))
		var is_thruster := false
		if def.has("thrust"):
			var thrust_v := float(def.get("thrust", 0.0))
			if thrust_v > 0.0:
				is_thruster = true
				var fdir: Vector2 = C.facing(rot)
				_thrusters.append({
					"uid": uid,
					"ch": ch,
					"pos": centre,
					"dir": fdir,
					"thrust": thrust_v,
					"omni": bool(def.get("omni", false)),
					"power": maxf(0.0, -power),
					"heat": float(def.get("heat", 0.0)),
					"rot": rot,
				})
				_thr_u.append(uid)
				_thr_ch.append(ch)
				_thr_x.append(centre.x)
				_thr_y.append(centre.y)
				_thr_dx.append(fdir.x)
				_thr_dy.append(fdir.y)
				_thr_f.append(thrust_v)
				_thr_p.append(maxf(0.0, -power))
				_thr_h.append(float(def.get("heat", 0.0)))
				_thr_omni.append(1 if bool(def.get("omni", false)) else 0)
				_thr_lvl.append(0.0)
		if power > 0.0:
			_gens.append({"uid": uid, "ch": ch, "power": power, "heat": float(def.get("heat", 0.0))})
		elif power < 0.0 and not is_thruster:
			_consumers.append({"uid": uid, "ch": ch, "draw": -power})
		var tq := float(def.get("torque", 0.0))
		if tq > 0.0:
			_torque_parts.append({"uid": uid, "ch": ch, "torque": tq})
		var sh := float(def.get("shield", 0.0))
		if sh > 0.0:
			_shields.append({"uid": uid, "ch": ch, "cap": sh, "regen": float(def.get("shield_regen", 0.0))})
		var hd := float(def.get("heat_diss", 0.0))
		if hd > 0.0:
			_diss_parts.append({"uid": uid, "ch": ch, "diss": hd})
		var lg_v: Variant = def.get("logic", "")
		if lg_v is String and str(lg_v) != "":
			_logic_parts.append({"uid": uid, "ch": ch, "kind": str(lg_v)})
		if bool(def.get("dock", false)):
			_clamps.append({"uid": uid, "ch": ch, "cell": cell, "rot": rot})
	_rebuild_vis_cache()

## Builds the static display list used by VesselHull / VesselGlow (textures, rects, paint).
func _rebuild_vis_cache() -> void:
	_vis_cache.clear()
	_vis_emissive.resize(0)
	_sil_tex = null
	_sil_rect = Rect2()
	if design == null:
		return
	var part_px := float(C.PART)
	for uid_v: Variant in design.parts:
		var uid: int = int(uid_v)
		var p: Dictionary = design.parts[uid_v]
		var def_id := str(p.get("def", ""))
		var rot := posmod(int(p.get("rot", 0)), 4)
		var cell: Vector2i = p.get("cell", Vector2i.ZERO)
		var size: Vector2i = DB.part_size(def_id, rot)
		var tex: Texture2D = Art.part_tex(def_id, rot)
		var src: Rect2 = Art.part_rect(def_id, rot)
		var dst := Rect2(float(cell.x) * part_px, float(cell.y) * part_px, float(size.x) * part_px, float(size.y) * part_px)
		var etex: Texture2D = Art.part_emissive(def_id, rot)
		_vis_cache.append([uid, tex, dst, src, etex, int(p.get("paint", 0))])
		if etex != null:
			_vis_emissive.append(_vis_cache.size() - 1)
	_rebuild_silhouette()

## Builds the cached merged-hull silhouette used by VesselHull for the ink outline and 2.5D
## shadow/extrusion passes.
func _rebuild_silhouette() -> void:
	_sil_tex = null
	_sil_rect = Rect2()
	if design == null or design.parts.is_empty():
		return
	var built: Dictionary = ShipSilhouette.build(design)
	if built.is_empty():
		return
	var tex_v: Variant = built.get("tex", null)
	if tex_v is ImageTexture:
		_sil_tex = tex_v as ImageTexture
	var rect_v: Variant = built.get("rect", Rect2())
	if rect_v is Rect2:
		_sil_rect = rect_v as Rect2

# --- frame updates --------------------------------------------------------------------------

func _physics_process(delta: float) -> void:
	_tick_start_usec = Time.get_ticks_usec()
	if _dirty:
		_do_rebuild()
	if design == null:
		return
	if _interior != null:
		_interior.update(delta)
	# Release links whose leader vanished.
	if docked_to != null and (not is_instance_valid(docked_to)):
		docked_to = null
		_restore_freeze()
		Ev.emit("vessel_undocked", {"leader": null, "vessel": self, "reason": "leader_destroyed"})
	# Release followers whose clamp stopped working (destroyed, EMP-disabled or gated off by a
	# channel) or whose side of the link no longer exists (docked hull cell destroyed or split off).
	if not _docked_targets.is_empty():
		for t_v: Vessel in _docked_targets.duplicate():
			if t_v == null or not is_instance_valid(t_v):
				_docked_targets.erase(t_v)
				Ev.emit("vessel_undocked", {"leader": self, "vessel": null, "reason": "follower_destroyed"})
				continue
			if t_v.docked_to != self:
				_docked_targets.erase(t_v)
				continue
			if not _clamp_working(t_v._dock_clamp_uid) or not _dock_follower_valid(t_v):
				t_v._detach_from_leader()
	_update_flashes(delta)
	_update_disabled(delta)
	_update_burns(delta)
	_update_status(delta)
	if design == null:
		return
	_update_overheat(delta)
	if design == null:
		return
	_logic_time += delta
	_logic_accum += delta
	if _logic_accum >= LOGIC_PERIOD - 0.00001:
		_logic_accum -= LOGIC_PERIOD
		if _logic_accum < 0.0:
			_logic_accum = 0.0
		_evaluate_logic()
	# Repaint if the design's paint index changed without a rebuild.
	if design.paint != _last_paint:
		_queue_visuals()
	if freeze:
		tick_usec = Time.get_ticks_usec() - _tick_start_usec

func _integrate_forces(state: PhysicsDirectBodyState2D) -> void:
	if design == null:
		return
	# Frozen bodies (stations, docked followers, landed ships) are inert: never run reactor heat /
	# overheat damage on them. A station becoming a kinematic dock follower must not cook itself
	# with its own (unradiated) reactor heat while a player is docked.
	if freeze:
		_now_overheated = false
		return
	_in_integrate = true
	var dt: float = state.step
	if dt <= 0.0:
		dt = 1.0 / 60.0
	var xf: Transform2D = state.transform

	# --- control input ---
	var thrust_in := Vector2.ZERO
	var turn_in := 0.0
	var brake_in := false
	var boost_req := false
	if not is_derelict:
		var tv: Variant = control.get("thrust", Vector2.ZERO)
		if tv is Vector2:
			thrust_in = tv
		turn_in = clampf(float(control.get("turn", 0.0)), -1.0, 1.0)
		brake_in = bool(control.get("brake", false))
		boost_req = bool(control.get("boost", false))

	# --- brake: fire available thrusters against local velocity ---
	if brake_in:
		var lv: Vector2 = state.linear_velocity.rotated(-xf.get_rotation())
		var sp := lv.length()
		if sp > 0.5:
			var mag := clampf(sp / 20.0, 0.0, 1.0)
			thrust_in = (-lv / sp) * mag
		else:
			thrust_in = Vector2.ZERO

	# --- boost ---
	var boosting := false
	if boost_req and fuel > 0.0 and not is_derelict:
		boosting = true
		if not (Game.is_creative() and team == C.TEAM_PLAYER):
			fuel = maxf(0.0, fuel - BOOST_FUEL_PER_SEC * dt)

	# --- first pass: thruster activity, power demand and fly-by-wire manoeuvring (packed arrays) ---
	var thruster_raw_power := 0.0
	var count := _thr_u.size()
	var ti_x := thrust_in.x
	var ti_y := thrust_in.y
	var hp_map: Dictionary = hp
	var dis_map: Dictionary = _disabled
	var ch_map: Dictionary = channels
	# Aggregates of the healthy, enabled directional engines and the reverse/lateral authority
	# that the ship's real directional + omni parts already provide.
	var main_thrust_total := 0.0
	var main_power_total := 0.0
	var main_heat_total := 0.0
	var natural_back := 0.0
	var natural_right := 0.0
	var natural_left := 0.0
	for i in count:
		var tuid: int = _thr_u[i]
		if float(hp_map.get(tuid, 0.0)) <= 0.0 or dis_map.has(tuid):
			continue
		var tch: String = _thr_ch[i]
		if tch != "" and not bool(ch_map.get(tch, false)):
			continue
		if _thr_omni[i] != 0:
			var units := clampf(ti_x, 0.0, 1.0) + clampf(-ti_x, 0.0, 1.0) + clampf(ti_y, 0.0, 1.0) + clampf(-ti_y, 0.0, 1.0)
			thruster_raw_power += _thr_p[i] * units
			# An omni RCS part can push along every local axis on its own.
			natural_back += _thr_f[i]
			natural_right += _thr_f[i]
			natural_left += _thr_f[i]
		else:
			var raw := ti_x * _thr_dx[i] + ti_y * _thr_dy[i]
			if raw > 0.0:
				thruster_raw_power += _thr_p[i] * (raw if raw < 1.0 else 1.0)
			main_thrust_total += _thr_f[i]
			main_power_total += _thr_p[i]
			main_heat_total += _thr_h[i]
			if _thr_dx[i] < -0.5:
				natural_back += _thr_f[i]
			elif _thr_dy[i] > 0.5:
				natural_right += _thr_f[i]
			elif _thr_dy[i] < -0.5:
				natural_left += _thr_f[i]

	# Fly-by-wire manoeuvring: if the pilot requests reverse or lateral motion the ship's
	# directional/omni thrusters cannot supply (e.g. forward-only engines), the main engines
	# vector a moderate share of their rated thrust to fill the deficit. Forward thrust is not
	# vectored and stays strongest; the vectored component is applied through the centre of mass so
	# backing up or sliding sideways never spins the hull, and it draws proportional power/heat.
	var vec_rev := clampf(-ti_x, 0.0, 1.0)
	var vec_right := clampf(ti_y, 0.0, 1.0)
	var vec_left := clampf(-ti_y, 0.0, 1.0)
	var vec_x := 0.0
	var vec_y := 0.0
	var vec_mag := 0.0
	var vec_frac := 0.0
	if main_thrust_total > 0.0001:
		if vec_rev > 0.0:
			var rev := maxf(0.0, main_thrust_total * MANEUVER_REVERSE_FRACTION - natural_back) * vec_rev
			vec_x -= rev
			vec_mag += rev
		if vec_right > 0.0:
			var rgt := maxf(0.0, main_thrust_total * MANEUVER_LATERAL_FRACTION - natural_right) * vec_right
			vec_y += rgt
			vec_mag += rgt
		elif vec_left > 0.0:
			var lft := maxf(0.0, main_thrust_total * MANEUVER_LATERAL_FRACTION - natural_left) * vec_left
			vec_y -= lft
			vec_mag += lft
		if vec_mag > 0.0:
			vec_frac = clampf(vec_mag / main_thrust_total, 0.0, 1.0)
			thruster_raw_power += main_power_total * vec_frac

	# --- power generation, passive draw, reaction torque ---
	var gen := 0.0
	for i in _gens.size():
		var g: Dictionary = _gens[i]
		if _entry_active(int(g["uid"]), str(g["ch"])):
			gen += float(g["power"])
	var passive := 0.0
	for i in _consumers.size():
		var c: Dictionary = _consumers[i]
		if _entry_active(int(c["uid"]), str(c["ch"])):
			passive += float(c["draw"])
	var torque_cap := 0.0
	for i in _torque_parts.size():
		var t: Dictionary = _torque_parts[i]
		if _entry_active(int(t["uid"]), str(t["ch"])):
			torque_cap += float(t["torque"])
	torque_cap *= ShipDesign.torque_scale_for(float(stats.get("mass", 0.0)))

	var demand_raw := passive + thruster_raw_power
	var battery_cap := maxf(float(stats.get("battery", 0.0)), 0.0)
	var heat_cap := float(stats.get("heat_cap", 0.0))
	var over := heat > heat_cap
	var ratio := 1.0
	if demand_raw > 0.0001:
		var need := demand_raw * dt
		var avail := energy + gen * dt
		if avail >= need:
			ratio = 1.0
		else:
			ratio = clampf(avail / need, 0.0, 1.0)
	if over:
		ratio *= 0.5
	if _chill > 0.0:
		ratio *= (1.0 - _chill)
	ratio = clampf(ratio * power_mult, 0.0, 1.0)
	power_ratio = ratio
	var draw_actual := passive + thruster_raw_power * ratio
	energy = clampf(energy + (gen - draw_actual) * dt, 0.0, battery_cap)

	# --- thrusters: forces at their own positions, heat, plume levels ---
	# All thruster forces are summed and applied once per tick (net force at the centre of mass +
	# net torque about it), so a 2000-thruster ship costs the same physics calls as a 2-thruster one.
	var boost_mult := BOOST_MULT if boosting else 1.0
	var heat_factor := 3.0 if boosting else 1.0
	var heat_gen := 0.0
	var any_fired := false
	var total_force := Vector2.ZERO
	var total_torque := 0.0
	# Main engines also show plume activity while vectored for manoeuvring (scaled by power).
	var vec_plume_level := vec_frac * ratio
	var com_local_v: Variant = stats.get("com", Vector2.ZERO)
	var com_world: Vector2 = xf.basis_xform(com_local_v if com_local_v is Vector2 else Vector2.ZERO)
	var bx_x := xf.x.x
	var bx_y := xf.x.y
	var by_x := xf.y.x
	var by_y := xf.y.y
	for i in count:
		var tuid2: int = _thr_u[i]
		var level_eff := 0.0
		if float(hp_map.get(tuid2, 0.0)) > 0.0 and not dis_map.has(tuid2):
			var tch2: String = _thr_ch[i]
			if tch2 == "" or bool(ch_map.get(tch2, false)):
				var thrust_force: float = _thr_f[i]
				# Lever arm from the centre of mass to the thruster, in world orientation.
				var lx: float = bx_x * _thr_x[i] + by_x * _thr_y[i] - com_world.x
				var ly: float = bx_y * _thr_x[i] + by_y * _thr_y[i] - com_world.y
				if _thr_omni[i] != 0:
					# Omni RCS jets are balanced manoeuvring thrusters: their net translation goes
					# through the centre of mass (no stray spin when sliding or backing up). Real
					# directional engines below still apply their off-centre reaction torque.
					for nz: Vector2 in NOZZLES:
						var lraw := (ti_x * nz.x + ti_y * nz.y)
						if lraw <= 0.0:
							continue
						if lraw > 1.0:
							lraw = 1.0
						var leff := lraw * ratio
						var mag := thrust_force * leff * boost_mult
						var fwx: float = (bx_x * nz.x + by_x * nz.y) * mag
						var fwy: float = (bx_y * nz.x + by_y * nz.y) * mag
						total_force.x += fwx
						total_force.y += fwy
						heat_gen += _thr_h[i] * leff * heat_factor
						if leff > level_eff:
							level_eff = leff
				else:
					var lraw2 := ti_x * _thr_dx[i] + ti_y * _thr_dy[i]
					if lraw2 > 0.0:
						if lraw2 > 1.0:
							lraw2 = 1.0
						var leff2 := lraw2 * ratio
						var mag2 := thrust_force * leff2 * boost_mult
						var fwx2: float = (bx_x * _thr_dx[i] + by_x * _thr_dy[i]) * mag2
						var fwy2: float = (bx_y * _thr_dx[i] + by_y * _thr_dy[i]) * mag2
						total_force.x += fwx2
						total_force.y += fwy2
						total_torque += lx * fwy2 - ly * fwx2
						heat_gen += _thr_h[i] * leff2 * heat_factor
						level_eff = leff2
					if vec_plume_level > level_eff:
						level_eff = vec_plume_level
		# Plume levels are kept in a uid dictionary for the plumes layer; only touch it on change.
		if _thr_lvl[i] != level_eff:
			_thr_lvl[i] = level_eff
			if level_eff > 0.0:
				_thrust_levels[tuid2] = level_eff
			else:
				_thrust_levels.erase(tuid2)
		if level_eff > 0.002:
			any_fired = true
	# Fly-by-wire vectored force acts at the centre of mass so reverse/lateral input adds no spin.
	if vec_mag > 0.0:
		var vec_scale := ratio * boost_mult
		total_force.x += (bx_x * vec_x + by_x * vec_y) * vec_scale
		total_force.y += (bx_y * vec_x + by_y * vec_y) * vec_scale
		heat_gen += main_heat_total * vec_frac * ratio * heat_factor
	# Net force applied at the centre of mass (so it adds no torque of its own) + net torque.
	if total_force != Vector2.ZERO:
		state.apply_force(total_force, com_world)
	if total_torque != 0.0:
		state.apply_torque(total_torque)
	if any_fired or _plumes_active:
		_plumes_active = any_fired
		if _plumes != null:
			_plumes.queue_redraw()

	# --- heat ---
	for i in _gens.size():
		var g: Dictionary = _gens[i]
		if _entry_active(int(g["uid"]), str(g["ch"])):
			heat_gen += float(g["heat"])
	var heat_diss_now := 0.0
	for i in _diss_parts.size():
		var d: Dictionary = _diss_parts[i]
		if _entry_active(int(d["uid"]), str(d["ch"])):
			heat_diss_now += float(d["diss"])
	heat = maxf(0.0, heat + (heat_gen - heat_diss_now) * dt)
	_now_overheated = heat > heat_cap

	# --- turning and flight assist ---
	if not is_derelict:
		var assist_on: bool = bool(Settings.get_value("flight_assist"))
		if assist_on and absf(turn_in) < 0.05:
			var limit := torque_cap * power_ratio
			var assist := -state.angular_velocity * float(stats.get("inertia", 0.0)) * 6.0
			state.apply_torque(clampf(assist, -limit, limit))
		elif absf(turn_in) > 0.0:
			state.apply_torque(turn_in * torque_cap * power_ratio)

	# --- shields ---
	var sh_cap := 0.0
	var sh_regen := 0.0
	for i in _shields.size():
		var s: Dictionary = _shields[i]
		if _entry_active(int(s["uid"]), str(s["ch"])):
			sh_cap += float(s["cap"])
			sh_regen += float(s["regen"])
	if shield > sh_cap:
		shield = sh_cap
	if _shield_hold > 0.0:
		_shield_hold = maxf(0.0, _shield_hold - dt)
	elif shield < sh_cap:
		shield = minf(sh_cap, shield + sh_regen * power_ratio * dt)

	# --- collision damage ---
	_handle_collisions(state)

	# Dock followers are snapped to the leader's post-step transform in the same tick, so the link
	# is rigid from the outside (no one-tick lag).
	if not _docked_targets.is_empty():
		_sync_docked_targets(state.transform)

	_in_integrate = false
	tick_usec = Time.get_ticks_usec() - _tick_start_usec

func _entry_active(uid: int, ch: String) -> bool:
	if float(hp.get(uid, 0.0)) <= 0.0:
		return false
	if _disabled.has(uid):
		return false
	if ch != "" and not bool(channels.get(ch, false)):
		return false
	return true

# --- collision damage -----------------------------------------------------------------------

## Brief grace after docking / undocking: flush hulls are shoved apart by physics, which must not
## chip parts off the ship (including the tutorial loaner's only Warp Drive).
func grant_collision_grace(ms: int = 1600) -> void:
	_collision_grace_until_ms = maxi(_collision_grace_until_ms, Time.get_ticks_msec() + maxi(ms, 0))

func _handle_collisions(state: PhysicsDirectBodyState2D) -> void:
	if Time.get_ticks_msec() < _collision_grace_until_ms:
		return
	var n := state.get_contact_count()
	if n <= 0:
		return
	var inv: Transform2D = state.transform.affine_inverse()
	for i in n:
		var lv: Vector2 = state.get_contact_local_velocity_at_position(i)
		var cv: Vector2 = state.get_contact_collider_velocity_at_position(i)
		var speed := (lv - cv).length()
		if speed <= COLLISION_MIN_SPEED:
			continue
		var dmg := (speed - COLLISION_MIN_SPEED) * COLLISION_DMG_FACTOR
		var pos: Vector2 = state.get_contact_local_position(i)
		var local: Vector2 = inv * pos
		var uid := _part_near_local(local)
		if uid != 0:
			damage_part(uid, dmg, "collision", pos, Vector2.ZERO, null)

func _part_near_local(local: Vector2) -> int:
	if design == null:
		return 0
	var cell := Vector2i(floori(local.x / float(C.PART)), floori(local.y / float(C.PART)))
	var uid := design.part_at(cell)
	if uid != 0 and float(hp.get(uid, 0.0)) > 0.0:
		return uid
	var best := 0
	var best_d := INF
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			if dx == 0 and dy == 0:
				continue
			var nu := design.part_at(cell + Vector2i(dx, dy))
			if nu == 0 or float(hp.get(nu, 0.0)) <= 0.0:
				continue
			var c := _part_local_centre(nu)
			var d := c.distance_squared_to(local)
			if d < best_d:
				best_d = d
				best = nu
	return best

func _part_local_centre(uid: int) -> Vector2:
	if design == null or not design.parts.has(uid):
		return Vector2.ZERO
	var p: Dictionary = design.parts[uid]
	var def_id := str(p.get("def", ""))
	var rot := posmod(int(p.get("rot", 0)), 4)
	var size: Vector2i = DB.part_size(def_id, rot)
	var cell: Vector2i = p.get("cell", Vector2i.ZERO)
	return Vector2((float(cell.x) + float(size.x) * 0.5) * float(C.PART), (float(cell.y) + float(size.y) * 0.5) * float(C.PART))

# --- timed effects --------------------------------------------------------------------------

func _update_flashes(delta: float) -> void:
	if _hurt_flash.is_empty() and not _had_flash:
		return
	if _hurt_flash.is_empty():
		_had_flash = false
		_queue_visuals()
		return
	_had_flash = true
	var removed := false
	for uid_v: Variant in _hurt_flash.keys():
		var uid: int = int(uid_v)
		var t := float(_hurt_flash[uid]) - delta
		if t <= 0.0:
			_hurt_flash.erase(uid)
			removed = true
		else:
			_hurt_flash[uid] = t
	if removed:
		_queue_visuals()

func _update_disabled(delta: float) -> void:
	if _disabled.is_empty():
		return
	for uid_v: Variant in _disabled.keys():
		var uid: int = int(uid_v)
		if design == null or not design.parts.has(uid):
			_disabled.erase(uid)
			continue
		var t := float(_disabled[uid]) - delta
		if t <= 0.0:
			_disabled.erase(uid)
		else:
			_disabled[uid] = t

func _update_status(delta: float) -> void:
	if _chill_left > 0.0:
		_chill_left -= delta
		if _chill_left <= 0.0:
			_chill_left = 0.0
			_chill = 0.0
	for uid_v: Variant in _shred.keys():
		var e: Dictionary = _shred[uid_v]
		e["left"] = float(e["left"]) - delta
		if float(e["left"]) <= 0.0:
			_shred.erase(uid_v)

func _update_burns(delta: float) -> void:
	if _burns.is_empty():
		return
	var keys: Array = _burns.keys()
	for uid_v: Variant in keys:
		if design == null or _burns.is_empty():
			return
		var uid: int = int(uid_v)
		if not _burns.has(uid):
			continue
		if not design.parts.has(uid) or float(hp.get(uid, 0.0)) <= 0.0:
			_burns.erase(uid)
			continue
		var b: Dictionary = _burns[uid]
		var dps := float(b.get("dps", 0.0))
		var left := float(b.get("left", 0.0)) - delta
		var spread_t := float(b.get("spread", 0.0)) + delta
		if spread_t >= 1.0:
			spread_t -= 1.0
			if _rng.randf() < SPREAD_CHANCE:
				var adj := _adjacent_uids(uid)
				if not adj.is_empty():
					var nuid: int = adj[_rng.randi_range(0, adj.size() - 1)]
					if not _burns.has(nuid) and design != null and design.parts.has(nuid) and float(hp.get(nuid, 0.0)) > 0.0:
						_burns[nuid] = {"dps": maxf(1.0, dps * 0.75), "left": 2.0, "spread": 0.0}
		if left <= 0.0:
			_burns.erase(uid)
			continue
		b["left"] = left
		b["spread"] = spread_t
		hp[uid] = float(hp.get(uid, 0.0)) - dps * delta
		_hurt_flash[uid] = 0.1
		if float(hp[uid]) <= 0.0:
			_burns.erase(uid)
			_destroy_uid_anywhere(uid, "burn")
			if design == null:
				return
		else:
			_queue_visuals()

func _update_overheat(delta: float) -> void:
	if _overheat_cd > 0.0:
		_overheat_cd = maxf(0.0, _overheat_cd - delta)
	if not _now_overheated or design == null:
		return
	if _overheat_cd <= 0.0:
		Ev.emit("overheat", {})
		_overheat_cd = OVERHEAT_INTERVAL
	var dmg := OVERHEAT_DPS * delta
	var dead: Array[int] = []
	for uid_v: Variant in design.parts.keys():
		var uid: int = int(uid_v)
		var cur := float(hp.get(uid, 0.0))
		if cur <= 0.0:
			continue
		cur -= dmg
		hp[uid] = cur
		if cur <= 0.0:
			dead.append(uid)
	if not dead.is_empty():
		_overheat_vis_acc = 0.0
		for uid: int in dead:
			_destroy_uid_anywhere(uid, "overheat")
			if design == null:
				return
	else:
		# Damage tints only need refreshing a few times a second while cooking (redrawing every
		# tick is what makes 2000-part ships crawl).
		_overheat_vis_acc += delta
		if _overheat_vis_acc >= 0.15:
			_overheat_vis_acc = 0.0
			_queue_visuals()

## Destroys a part that may no longer belong to this vessel: an earlier split this tick can have
## carried it into a fragment. Looks in sibling vessels of the same world when needed.
func _destroy_uid_anywhere(uid: int, cause: String) -> void:
	if design != null and design.parts.has(uid):
		destroy_part(uid, cause)
		return
	if not is_inside_tree():
		return
	var parent := get_parent()
	if parent == null:
		return
	for n: Node in parent.get_children():
		if n is Vessel and n != self and not n.is_queued_for_deletion():
			var fv := n as Vessel
			if fv.design != null and fv.design.parts.has(uid):
				fv.destroy_part(uid, cause)
				return

# --- logic channels -------------------------------------------------------------------------

func _evaluate_logic() -> void:
	var prev: Dictionary = channels.duplicate()
	channels.clear()
	for i in _logic_parts.size():
		var e: Dictionary = _logic_parts[i]
		var uid: int = int(e["uid"])
		if not _entry_active(uid, str(e["ch"])):
			continue
		var k := str(e["kind"])
		if k == "sensor":
			_eval_sensor(uid)
		elif k == "timer":
			_eval_timer(uid)
	for i in _logic_parts.size():
		var e2: Dictionary = _logic_parts[i]
		var uid2: int = int(e2["uid"])
		if str(e2["kind"]) != "gate":
			continue
		if not _entry_active(uid2, str(e2["ch"])):
			continue
		_eval_gate(uid2, prev)

func _part_custom(uid: int) -> Dictionary:
	if design == null or not design.parts.has(uid):
		return {}
	var p: Dictionary = design.parts[uid]
	var cv: Variant = p.get("custom", {})
	if cv is Dictionary:
		return cv
	return {}

func _cfg_str(v: Variant) -> String:
	if v is String or v is StringName:
		return str(v)
	return ""

func _cfg_float(v: Variant) -> float:
	if v is float:
		return v if is_finite(v) else 0.0
	if v is int:
		return float(v)
	if v is bool:
		return 1.0 if v else 0.0
	return 0.0

func _eval_sensor(uid: int) -> void:
	var cfg := _part_custom(uid)
	var out_ch := _cfg_str(cfg.get("channel", ""))
	if out_ch == "":
		return
	var stype := _cfg_str(cfg.get("type", ""))
	var cond := false
	if stype == "always":
		cond = true
	else:
		var metric := 0.0
		var known := true
		match stype:
			"enemy_in_range":
				metric = _nearest_enemy_distance()
			"distance":
				var pv: Variant = cfg.get("point", null)
				if pv is Array and (pv as Array).size() >= 2:
					var arr: Array = pv
					var px := _cfg_float(arr[0])
					var py := _cfg_float(arr[1])
					metric = global_position.distance_to(Vector2(px, py))
				else:
					metric = _nearest_enemy_distance()
			"hull_pct":
				metric = _hull_fraction() * 100.0
			"shield_pct":
				var scap := float(stats.get("shield_cap", 0.0))
				metric = (shield / scap * 100.0) if scap > 0.0 else 0.0
			"heat_pct":
				var hcap := float(stats.get("heat_cap", 0.0))
				if hcap > 0.0:
					metric = heat / hcap * 100.0
				else:
					metric = 100.0 if heat > 0.0 else 0.0
			"cargo_pct":
				var ccap := float(cargo_cap())
				if ccap > 0.0:
					metric = float(cargo_used()) / ccap * 100.0
				else:
					metric = 100.0 if not cargo.is_empty() else 0.0
			"fuel_pct":
				var fcap := float(stats.get("fuel_cap", 0.0))
				metric = (fuel / fcap * 100.0) if fcap > 0.0 else 0.0
			_:
				known = false
		if not known:
			return
		var op := _cfg_str(cfg.get("op", ""))
		var value := _cfg_float(cfg.get("value", 0.0))
		match op:
			"<":
				cond = metric < value
			">":
				cond = metric > value
			"<=":
				cond = metric <= value
			">=":
				cond = metric >= value
			_:
				return
	channels[out_ch] = cond

func _eval_timer(uid: int) -> void:
	var cfg := _part_custom(uid)
	var out_ch := _cfg_str(cfg.get("channel", ""))
	if out_ch == "":
		return
	var interval := _cfg_float(cfg.get("interval", 0.0))
	if interval <= 0.0 or not is_finite(interval):
		return
	var duty := clampf(_cfg_float(cfg.get("duty", 0.5)), 0.0, 1.0)
	var phase := fmod(_logic_time, interval)
	if phase < 0.0:
		phase += interval
	channels[out_ch] = phase < interval * duty

func _eval_gate(uid: int, prev: Dictionary) -> void:
	var cfg := _part_custom(uid)
	var out_ch := _cfg_str(cfg.get("channel", ""))
	if out_ch == "":
		return
	var gate := _cfg_str(cfg.get("gate", ""))
	var in_a := _cfg_str(cfg.get("in_a", ""))
	var in_b := _cfg_str(cfg.get("in_b", ""))
	var a := _read_channel(in_a, prev)
	var b := _read_channel(in_b, prev)
	var res := false
	match gate:
		"and":
			res = a and b
		"or":
			res = a or b
		"xor":
			res = a != b
		"not":
			res = not a
		_:
			return
	channels[out_ch] = res

func _read_channel(nm: String, prev: Dictionary) -> bool:
	if nm == "":
		return false
	if channels.has(nm):
		return bool(channels[nm])
	return bool(prev.get(nm, false))

func _nearest_enemy_distance() -> float:
	if not is_inside_tree():
		return 1e9
	var best := 1e9
	var here := global_position
	for n_v: Node in get_tree().get_nodes_in_group("vessels"):
		if n_v == self or not (n_v is Vessel):
			continue
		var other: Vessel = n_v
		if other.design == null or other.is_derelict:
			continue
		if not C.hostile(team, other.team):
			continue
		var d := here.distance_to(other.global_position)
		if d < best:
			best = d
	return best

func _hull_fraction() -> float:
	if design == null:
		return 0.0
	var cur := 0.0
	var mx := 0.0
	for uid_v: Variant in design.parts:
		var uid: int = int(uid_v)
		mx += part_hp_max(uid)
		cur += maxf(float(hp.get(uid, 0.0)), 0.0)
	if mx <= 0.0:
		return 0.0
	return clampf(cur / mx, 0.0, 1.0)

# --- queries --------------------------------------------------------------------------------

func part_hp_max(uid: int) -> float:
	if design == null or not design.parts.has(uid):
		return 1.0
	var p: Dictionary = design.parts[uid]
	var def: Dictionary = DB.parts.get(str(p.get("def", "")), {})
	return maxf(float(def.get("hp", 1.0)), 0.001)

func part_hp(uid: int) -> float:
	if design == null or not design.parts.has(uid):
		return 0.0
	return float(hp.get(uid, 0.0))

func is_part_flashing(uid: int) -> bool:
	return _hurt_flash.has(uid)

func is_part_disabled(uid: int) -> bool:
	return _disabled.has(uid)

func _world_xform() -> Transform2D:
	return global_transform

## Lazily built interior (rooms, doors, props, atmosphere); rebuilt after structural changes.
func get_interior() -> ShipInterior:
	if _interior == null:
		_interior = ShipInterior.new()
		_interior.vessel = self
		_interior.view = _interior_view
		_interior.rebuild()
		_interior.bind_events()
	elif _interior.is_structure_dirty():
		_interior.rebuild()
	return _interior

func _has_core() -> bool:
	if design == null:
		return false
	for uid_v: Variant in design.parts:
		var p: Dictionary = design.parts[uid_v]
		var def: Dictionary = DB.parts.get(str(p.get("def", "")), {})
		if not str(def.get("core", "")).is_empty():
			return true
	return false

func _part_core_kind_in(d: ShipDesign, uid: int) -> String:
	if d == null or not d.parts.has(uid):
		return ""
	var p: Dictionary = d.parts[uid]
	var def: Dictionary = DB.parts.get(str(p.get("def", "")), {})
	return str(def.get("core", ""))

func _core_kind_of(uid: int) -> String:
	if design == null or not design.parts.has(uid):
		return ""
	var p: Dictionary = design.parts[uid]
	var def: Dictionary = DB.parts.get(str(p.get("def", "")), {})
	return str(def.get("core", ""))

func part_world_pos(uid: int) -> Vector2:
	if design == null or not design.parts.has(uid):
		return _world_xform().origin
	return _world_xform() * _part_local_centre(uid)

func part_at_world(p: Vector2) -> int:
	if design == null:
		return 0
	var local := _world_xform().affine_inverse() * p
	var cell := Vector2i(floori(local.x / float(C.PART)), floori(local.y / float(C.PART)))
	return design.part_at(cell)

func living_parts() -> Array[int]:
	var out: Array[int] = []
	if design == null:
		return out
	for uid_v: Variant in design.parts:
		var uid: int = int(uid_v)
		if float(hp.get(uid, 0.0)) > 0.0:
			out.append(uid)
	return out

func cargo_used() -> int:
	var total := 0
	for k_v: Variant in cargo:
		total += int(cargo[k_v])
	return total

# --- cargo ----------------------------------------------------------------------------------

## Effective cargo capacity for the player's ship: the design's cargo_cap stat plus the shared
## Inventory cargo_cap gear bonus when an Inventory is registered active (otherwise the stat).
func cargo_cap() -> int:
	var cap := int(stats.get("cargo_cap", 0.0))
	if team == C.TEAM_PLAYER:
		cap += Inventory.player_cargo_bonus()
	return maxi(cap, 0)

func add_cargo(id: String, n: int) -> int:
	if id == "" or n <= 0:
		return 0
	var cap := cargo_cap()
	var space := cap - cargo_used()
	if space <= 0:
		return 0
	var take := mini(n, space)
	cargo[id] = int(cargo.get(id, 0)) + take
	return take

func take_cargo(id: String, n: int) -> int:
	if n <= 0:
		return 0
	var have := int(cargo.get(id, 0))
	if have <= 0:
		return 0
	var got := mini(n, have)
	if got >= have:
		cargo.erase(id)
	else:
		cargo[id] = have - got
	return got

# --- damage ---------------------------------------------------------------------------------

func draw_power(amount: float) -> float:
	if not is_finite(amount) or amount <= 0.0:
		return 1.0 if (is_finite(amount) and amount <= 0.0) else 0.0
	if energy >= amount:
		energy -= amount
		return 1.0
	var got := energy
	energy = 0.0
	return clampf(got / amount, 0.0, 1.0)

func damage_part(uid: int, amount: float, dmg_type: String, hit_pos: Vector2, impulse: Vector2 = Vector2.ZERO, source: Node = null) -> Dictionary:
	var res := {"shield": false, "destroyed": false, "dealt": 0.0}
	if design == null or not design.parts.has(uid):
		return res
	if float(hp.get(uid, 0.0)) <= 0.0:
		return res
	if Game.is_creative() and team == C.TEAM_PLAYER:
		return res
	if dmg_type == "emp":
		if amount > 0.0:
			set_disabled(uid, amount)
		return res
	if amount <= 0.0:
		return res
	var p: Dictionary = design.parts[uid]
	var def: Dictionary = DB.parts.get(str(p.get("def", "")), {})
	var remaining := amount
	var absorbed := 0.0
	var hit_shield := false
	if shield > 0.0:
		absorbed = minf(shield, remaining)
		shield -= absorbed
		remaining -= absorbed
		hit_shield = true
		_shield_hold = SHIELD_REGEN_DELAY
	var hp_dmg := 0.0
	if remaining > 0.0:
		var armor := clampf(float(def.get("armor", 0.0)), 0.0, 0.95)
		if _shred.has(uid):
			armor = clampf(armor - float((_shred[uid] as Dictionary)["amount"]), -1.0, 0.95)
		hp_dmg = remaining * (1.0 - armor)
	var dealt := absorbed + hp_dmg
	if hp_dmg > 0.0:
		hp[uid] = maxf(0.0, float(hp.get(uid, 0.0)) - hp_dmg)
		_hurt_flash[uid] = 0.1
		_had_flash = true
		_queue_visuals()
	if hit_shield or hp_dmg > 0.0:
		Ev.emit("part_damaged", {"vessel": self, "uid": uid, "pos": hit_pos, "amount": dealt, "type": dmg_type, "shield": hit_shield})
		if impulse != Vector2.ZERO and is_inside_tree():
			apply_impulse(impulse, hit_pos - global_position)
	res["shield"] = hit_shield
	res["dealt"] = dealt
	if float(hp.get(uid, 0.0)) <= 0.0:
		res["destroyed"] = true
		destroy_part(uid, dmg_type)
	return res

func set_disabled(uid: int, seconds: float) -> void:
	if design == null or not design.parts.has(uid):
		return
	if seconds <= 0.0:
		return
	var cur := float(_disabled.get(uid, 0.0))
	_disabled[uid] = maxf(cur, seconds)

func apply_burn(uid: int, dps: float, seconds: float) -> void:
	if design == null or not design.parts.has(uid):
		return
	if dps <= 0.0 or seconds <= 0.0:
		return
	if float(hp.get(uid, 0.0)) <= 0.0:
		return
	if _burns.has(uid):
		var b: Dictionary = _burns[uid]
		b["dps"] = maxf(float(b.get("dps", 0.0)), dps)
		b["left"] = maxf(float(b.get("left", 0.0)), seconds)
	else:
		_burns[uid] = {"dps": dps, "left": seconds, "spread": 0.0}

func repair_part(uid: int, amount: float) -> void:
	if design == null or not design.parts.has(uid):
		return
	if amount <= 0.0:
		return
	var cur := float(hp.get(uid, 0.0))
	if cur <= 0.0:
		return
	var mx := part_hp_max(uid)
	var nxt := minf(mx, cur + amount)
	if nxt > cur:
		hp[uid] = nxt
		_queue_visuals()

func _adjacent_uids(uid: int) -> Array[int]:
	var out: Array[int] = []
	if design == null or not design.parts.has(uid):
		return out
	var seen: Dictionary = {}
	var cells: Array[Vector2i] = design.part_cells(uid)
	for c: Vector2i in cells:
		for d: Vector2i in DIRS4:
			var n := design.part_at(c + d)
			if n != 0 and n != uid and not seen.has(n):
				seen[n] = true
				out.append(n)
	return out

func destroy_part(uid: int, cause: String = "") -> void:
	if design == null or not design.parts.has(uid):
		return
	var p: Dictionary = design.parts[uid]
	var def_id := str(p.get("def", ""))
	var def: Dictionary = DB.parts.get(def_id, {})
	var pos: Vector2 = part_world_pos(uid)
	var volatile_amount := float(def.get("volatile", 0.0))
	var adj: Array[int] = _adjacent_uids(uid)
	var sz: Vector2i = DB.part_size(def_id, int(p.get("rot", 0)))
	var fx_size := float(maxi(sz.x, sz.y) * C.PART)
	design.remove_part(uid)
	hp.erase(uid)
	_disabled.erase(uid)
	_burns.erase(uid)
	_thrust_levels.erase(uid)
	_hurt_flash.erase(uid)

	# A destroyed docking clamp releases whatever it was holding.
	if not _docked_targets.is_empty() and bool(def.get("dock", false)):
		for t_v: Vessel in _docked_targets.duplicate():
			if t_v != null and is_instance_valid(t_v) and t_v.docked_to == self and t_v._dock_clamp_uid == uid:
				t_v._detach_from_leader()

	part_destroyed.emit(self, uid, pos)
	Ev.emit("part_destroyed", {"vessel": self, "uid": uid, "pos": pos})
	Ev.emit("fx_explosion", {"pos": pos, "size": fx_size})
	Ev.emit("salvage_drop", {"pos": pos, "part_def": def_id, "team": team})

	if design.part_count() == 0:
		_release_all_docking()
		_mark_dirty()
		vessel_destroyed.emit(self)
		Ev.emit("vessel_destroyed", {"vessel": self})
		queue_free()
		return

	var frags: Array[Vessel] = _split_after_loss(cause)
	if volatile_amount > 0.0:
		for nuid: int in adj:
			if design != null and design.parts.has(nuid):
				if float(hp.get(nuid, 0.0)) > 0.0:
					damage_part(nuid, volatile_amount, "explosive", part_world_pos(nuid), Vector2.ZERO, null)
			else:
				for f: Vessel in frags:
					if f != null and is_instance_valid(f) and f.design != null and f.design.parts.has(nuid):
						if float(f.hp.get(nuid, 0.0)) > 0.0:
							f.damage_part(nuid, volatile_amount, "explosive", f.part_world_pos(nuid), Vector2.ZERO, null)
						break
	_mark_dirty()

func _split_after_loss(_cause: String) -> Array[Vessel]:
	var frags: Array[Vessel] = []
	if design == null or design.part_count() == 0:
		return frags
	var groups: Array = design.connected_groups()
	if groups.size() <= 1:
		if not _has_core():
			is_derelict = true
		return frags
	var keeper_idx := -1
	# 1. pilot's core when there is a pilot
	if pilot != null and is_instance_valid(pilot):
		for i in groups.size():
			var grp: Array = groups[i]
			for u_v: Variant in grp:
				if _core_kind_of(int(u_v)) == "pilot":
					keeper_idx = i
					break
			if keeper_idx >= 0:
				break
	# 2. largest group containing any core
	if keeper_idx < 0:
		var best_size := -1
		for i in groups.size():
			var grp2: Array = groups[i]
			var has_core := false
			for u_v: Variant in grp2:
				if not _core_kind_of(int(u_v)).is_empty():
					has_core = true
					break
			if has_core and grp2.size() > best_size:
				best_size = grp2.size()
				keeper_idx = i
	# 3. largest group
	if keeper_idx < 0:
		var best2 := -1
		for i in groups.size():
			var grp3: Array = groups[i]
			if grp3.size() > best2:
				best2 = grp3.size()
				keeper_idx = i
	if keeper_idx < 0:
		keeper_idx = 0

	var base_xf: Transform2D = _world_xform()
	var keeper_world := Vector2.ZERO
	var keeper_n := 0
	for u_v: Variant in groups[keeper_idx]:
		keeper_world += base_xf * _part_local_centre(int(u_v))
		keeper_n += 1
	if keeper_n > 0:
		keeper_world /= float(keeper_n)

	var parent_node: Node = get_parent()
	for i in groups.size():
		if i == keeper_idx:
			continue
		var grp: Array = groups[i]
		var fdesign: ShipDesign = design.extract(grp)
		var fhp: Dictionary = {}
		var has_drone := false
		for u_v: Variant in grp:
			var uu: int = int(u_v)
			if hp.has(uu):
				fhp[uu] = hp[uu]
				hp.erase(uu)
			if _part_core_kind_in(fdesign, uu) == "drone":
				has_drone = true
		var fstats: Dictionary = fdesign.compute_stats()
		var fcom_v: Variant = fstats.get("com", Vector2.ZERO)
		var fcom_local: Vector2 = fcom_v if fcom_v is Vector2 else Vector2.ZERO
		var fcom_world: Vector2 = base_xf * fcom_local
		var dir := fcom_world - keeper_world
		if dir.length_squared() < 0.0001:
			dir = Vector2.RIGHT.rotated(base_xf.get_rotation())
		else:
			dir = dir.normalized()

		var pdata := {
			"design": fdesign,
			"hp": fhp,
			"team": team,
			"xform": base_xf,
			"vel": linear_velocity + dir * 25.0,
			"ang_vel": angular_velocity,
			"has_drone": has_drone,
			"parent": parent_node,
		}
		if _in_integrate:
			_pending_frags.append(pdata)
			if not _pending_spawn_scheduled:
				_pending_spawn_scheduled = true
				call_deferred("_spawn_pending_fragments")
		else:
			var frag := _spawn_fragment(pdata)
			frags.append(frag)

	if not _has_core():
		is_derelict = true
	return frags

func _spawn_fragment(pdata: Dictionary) -> Vessel:
	var frag := Vessel.new()
	frag.set_meta("fragment", true)
	var parent_node: Node = pdata.get("parent", null)
	if parent_node != null and is_instance_valid(parent_node):
		parent_node.add_child(frag)
	var has_drone: bool = bool(pdata.get("has_drone", false))
	var opts := {
		"team": int(pdata.get("team", C.TEAM_NEUTRAL)),
		"xform": pdata.get("xform", Transform2D.IDENTITY),
		"hp": pdata.get("hp", {}),
		"derelict": not has_drone,
		"vel": pdata.get("vel", Vector2.ZERO),
	}
	frag.setup(pdata.get("design", ShipDesign.new()), opts)
	frag.angular_velocity = float(pdata.get("ang_vel", 0.0))
	frag.is_derelict = not has_drone
	vessel_split.emit(self, frag)
	return frag

func _spawn_pending_fragments() -> void:
	_pending_spawn_scheduled = false
	if _pending_frags.is_empty():
		return
	var list: Array[Dictionary] = _pending_frags.duplicate()
	_pending_frags.clear()
	for pdata: Dictionary in list:
		_spawn_fragment(pdata)

# --- docking --------------------------------------------------------------------------------

func _cell_centre(cell: Vector2i) -> Vector2:
	return Vector2((float(cell.x) + 0.5) * float(C.PART), (float(cell.y) + 0.5) * float(C.PART))

func _dir_of_rot(rot: int) -> Vector2i:
	var f := C.facing(rot)
	return Vector2i(roundi(f.x), roundi(f.y))

func can_dock(target: Vessel) -> Dictionary:
	var res := {"ok": false, "cell": Vector2i.ZERO, "side": 0, "reason": "", "clamp_uid": 0}
	if target == null or not is_instance_valid(target) or target == self:
		res["reason"] = "invalid target"
		return res
	if target.design == null or design == null:
		res["reason"] = "invalid target"
		return res
	if target.docked_to != null:
		res["reason"] = "target already docked"
		return res
	var xf_a: Transform2D = _world_xform()
	var xf_b: Transform2D = target._world_xform()
	var inv_b: Transform2D = xf_b.affine_inverse()
	var found_clamp := false
	for i in _clamps.size():
		var ce: Dictionary = _clamps[i]
		var cuid: int = int(ce["uid"])
		if not _entry_active(cuid, str(ce["ch"])):
			continue
		if not found_clamp:
			found_clamp = true
			res["clamp_uid"] = cuid
		var ccell: Vector2i = ce["cell"]
		var crot: int = int(ce["rot"]) & 3
		var d := _dir_of_rot(crot)
		# Front-edge cells of the clamp footprint (cells with no clamp cell in front).
		var ccells: Array[Vector2i] = design.part_cells(cuid)
		var own: Dictionary = {}
		for c: Vector2i in ccells:
			own[c] = true
		for c: Vector2i in ccells:
			var cf: Vector2i = c + d
			if own.has(cf):
				continue
			var w: Vector2 = xf_a * _cell_centre(cf)
			var pl: Vector2 = inv_b * w
			var tcx := floori(pl.x / float(C.PART))
			var tcy := floori(pl.y / float(C.PART))
			var tcentre := _cell_centre(Vector2i(tcx, tcy))
			if absf(pl.x - tcentre.x) > 4.0 or absf(pl.y - tcentre.y) > 4.0:
				res["reason"] = "not aligned"
				continue
			var tc := Vector2i(tcx, tcy)
			if target.design.part_at(tc) == 0:
				res["reason"] = "no hull in front of clamp"
				continue
			# Direction from the target cell toward the clamp in target-local space.
			var d_world: Vector2 = (xf_a.basis_xform(Vector2(d))).normalized()
			var toward: Vector2 = (-d_world).rotated(-xf_b.get_rotation())
			var side := -1
			for s in 4:
				if C.facing(s).dot(toward) > 0.99:
					side = s
					break
			if side < 0:
				res["reason"] = "not aligned"
				continue
			var sdir := _dir_of_rot(side)
			if target.design.part_at(tc + sdir) != 0:
				res["reason"] = "not an exterior edge"
				continue
			# The cell under this clamp must be empty on the target.
			var clamp_world: Vector2 = xf_a * _cell_centre(ccell)
			var clamp_pl: Vector2 = inv_b * clamp_world
			var clamp_tc := Vector2i(floori(clamp_pl.x / float(C.PART)), floori(clamp_pl.y / float(C.PART)))
			if target.design.part_at(clamp_tc) != 0:
				res["reason"] = "clamp overlaps target hull"
				continue
			res["ok"] = true
			res["cell"] = tc
			res["side"] = side
			res["reason"] = ""
			res["clamp_uid"] = cuid
			return res
	if not found_clamp:
		res["reason"] = "no docking clamp"
	elif str(res["reason"]) == "":
		res["reason"] = "no exterior edge in front of clamp"
	return res

## True while `clamp_uid` is an alive, powered, enabled docking clamp that holds its link.
func _clamp_working(clamp_uid: int) -> bool:
	if design == null or not design.parts.has(clamp_uid):
		return false
	var cp: Dictionary = design.parts[clamp_uid]
	var cdef: Dictionary = DB.parts.get(str(cp.get("def", "")), {})
	if not bool(cdef.get("dock", false)):
		return false
	var ch_v: Variant = cp.get("channel", "")
	var ch: String = str(ch_v) if (ch_v is String or ch_v is StringName) else ""
	return _entry_active(clamp_uid, ch)

## Exact world transform this vessel must have so that `clamp_uid` sits flush against `target_cell`
## on the target's `side` (0..3, the face of the target cell that points at the clamp).
## The clamp's mouth cell (the cell in front of the clamp) is centred on the target cell, and the
## clamp's own cell sits in the empty cell outside that face.
func dock_transform(target: Vessel, clamp_uid: int, target_cell: Vector2i, side: int) -> Transform2D:
	if target == null or not is_instance_valid(target) or design == null or not design.parts.has(clamp_uid):
		return global_transform
	var cp: Dictionary = design.parts[clamp_uid]
	var d := _dir_of_rot(int(cp.get("rot", 0)) & 3)
	var own: Dictionary = {}
	var ccells: Array[Vector2i] = design.part_cells(clamp_uid)
	for c: Vector2i in ccells:
		own[c] = true
	var mouth := Vector2i.ZERO
	var found := false
	for c: Vector2i in ccells:
		if not own.has(c + d):
			mouth = c + d
			found = true
			break
	if not found:
		return global_transform
	var xf_b: Transform2D = target._world_xform()
	# World direction of the target's `side` face (pointing away from the target cell, toward us).
	var outward: Vector2 = xf_b.basis_xform(Vector2(_dir_of_rot(side))).normalized()
	# Our clamp faces the target: its facing is the opposite of that outward direction.
	var rot := (outward.angle() + PI) - Vector2(d).angle()
	var origin: Vector2 = xf_b * target._cell_centre(target_cell) - Transform2D(rot, Vector2.ZERO).basis_xform(_cell_centre(mouth))
	return Transform2D(rot, origin)

## Loose check for the HUD prompt and guided docking: finds the clamp / target-edge pair closest to a
## valid dock pose (the clamp's mouth within tol_px of a target cell centre, and the clamp sitting
## within tol_deg of that cell's outward face). Returns
## {ok, clamp_uid, cell, side, dist, angle, pose: Transform2D, reason}. Move this vessel to `pose`
## and call dock_to(); can_dock() then agrees.
func dock_candidate(target: Vessel, tol_px: float = 64.0, tol_deg: float = 35.0) -> Dictionary:
	var res := {"ok": false, "clamp_uid": 0, "cell": Vector2i.ZERO, "side": 0, "dist": INF, "angle": INF, "pose": Transform2D.IDENTITY, "reason": ""}
	if target == null or not is_instance_valid(target) or target == self or target.design == null or design == null:
		res["reason"] = "invalid target"
		return res
	if target.docked_to != null:
		res["reason"] = "target already docked"
		return res
	if docked_to != null:
		res["reason"] = "already docked to a leader"
		return res
	if _clamps.is_empty():
		res["reason"] = "no docking clamp"
		return res
	var xf_a: Transform2D = _world_xform()
	var xf_b: Transform2D = target._world_xform()
	var inv_b: Transform2D = xf_b.affine_inverse()
	var part_px := float(C.PART)
	var best := INF
	for ce: Dictionary in _clamps:
		var cuid: int = int(ce["uid"])
		if not _clamp_working(cuid):
			continue
		var d := _dir_of_rot(int(ce["rot"]) & 3)
		var own: Dictionary = {}
		var ccells: Array[Vector2i] = design.part_cells(cuid)
		for c: Vector2i in ccells:
			own[c] = true
		for c: Vector2i in ccells:
			var cf := c + d
			if own.has(cf):
				continue
			var pl: Vector2 = inv_b * (xf_a * _cell_centre(cf))
			var pc: Vector2 = inv_b * (xf_a * _cell_centre(c))
			var near_tc := Vector2i(floori(pl.x / part_px), floori(pl.y / part_px))
			for oy in range(-1, 2):
				for ox in range(-1, 2):
					var cell := near_tc + Vector2i(ox, oy)
					if target.design.part_at(cell) == 0:
						continue
					var to_mouth: Vector2 = pl - target._cell_centre(cell)
					var dist := to_mouth.length()
					if dist > tol_px or dist >= best:
						continue
					# The clamp's own cell must be on one of the target cell's open faces.
					var rel: Vector2 = pc - pl
					if rel.length_squared() < 0.01:
						continue
					var rel_n := rel.normalized()
					var best_s := -1
					var best_dot := -2.0
					for s in 4:
						var sd := _dir_of_rot(s)
						if target.design.part_at(cell + sd) != 0:
							continue
						var dt := Vector2(sd).dot(rel_n)
						if dt > best_dot:
							best_dot = dt
							best_s = s
					if best_s < 0:
						continue
					var ang := rad_to_deg(acos(clampf(best_dot, -1.0, 1.0)))
					if ang > tol_deg:
						continue
					var clamp_pl: Vector2 = inv_b * (xf_a * _cell_centre(c))
					if target.design.part_at(Vector2i(floori(clamp_pl.x / part_px), floori(clamp_pl.y / part_px))) != 0:
						continue
					best = dist
					res["ok"] = true
					res["clamp_uid"] = cuid
					res["cell"] = cell
					res["side"] = best_s
					res["dist"] = dist
					res["angle"] = ang
					res["pose"] = dock_transform(target, cuid, cell, best_s)
	if not bool(res["ok"]):
		res["reason"] = "no hull edge within reach of a clamp"
	return res

func dock_to(target: Vessel, clamp_uid: int, target_cell: Vector2i, side: int) -> void:
	if target == null or not is_instance_valid(target) or target == self:
		return
	if design == null or not design.parts.has(clamp_uid):
		return
	if not _clamp_working(clamp_uid):
		return
	# A follower cannot take on targets of its own, and nothing may form a cycle.
	if docked_to != null:
		return
	var anc: Vessel = target
	var hops := 0
	while anc != null and hops < 64:
		if anc == self:
			return
		anc = anc.docked_to if is_instance_valid(anc) else null
		hops += 1
	if target.docked_to != null:
		target.undock()
	target._dock_prev_freeze = target.freeze
	target._dock_prev_freeze_mode = target.freeze_mode
	target._dock_rel = global_transform.affine_inverse() * target.global_transform
	target._dock_clamp_uid = clamp_uid
	target._dock_target_cell = target_cell
	target._dock_side = side
	target.docked_to = self
	target.freeze_mode = RigidBody2D.FREEZE_MODE_KINEMATIC
	target.freeze = true
	target.linear_velocity = Vector2.ZERO
	target.angular_velocity = 0.0
	target.reset_physics_interpolation()
	if not _docked_targets.has(target):
		_docked_targets.append(target)
	if is_inside_tree() and target.is_inside_tree():
		add_collision_exception_with(target)
		target.add_collision_exception_with(self)
	_connect_dock_signal()

func undock() -> void:
	var list: Array[Vessel] = _docked_targets.duplicate()
	_docked_targets.clear()
	_disconnect_dock_signal()
	for t: Vessel in list:
		if t != null and is_instance_valid(t) and t.docked_to == self:
			t._detach_from_leader()
	if docked_to != null:
		_detach_from_leader()

func _detach_from_leader() -> void:
	var leader: Vessel = docked_to
	docked_to = null
	if leader != null and is_instance_valid(leader):
		leader._docked_targets.erase(self)
		if leader._docked_targets.is_empty():
			leader._disconnect_dock_signal()
		if is_inside_tree() and leader.is_inside_tree():
			remove_collision_exception_with(leader)
			leader.remove_collision_exception_with(self)
	_restore_freeze()
	# A frozen kinematic body accumulates velocity from the transform updates; drop it so the
	# released vessel does not shoot away.
	linear_velocity = Vector2.ZERO
	angular_velocity = 0.0
	reset_physics_interpolation()
	# Lets boarding clean up dock doors and hatch flags for links broken at vessel level (clamp
	# or hull cell destroyed, ship split, leader freed) instead of a player-driven undock.
	Ev.emit("vessel_undocked", {
		"leader": leader if (leader != null and is_instance_valid(leader)) else null,
		"vessel": self,
		"reason": "detached",
	})

## True while the follower's own side of a dock link still exists: the target cell still holds an
## alive hull part and its facing side is still an open exterior edge.
func _dock_follower_valid(t: Vessel) -> bool:
	if t == null or not is_instance_valid(t) or t.design == null:
		return false
	var tc: Vector2i = t._dock_target_cell
	var tuid: int = t.design.part_at(tc)
	if tuid == 0 or float(t.hp.get(tuid, 0.0)) <= 0.0:
		return false
	var sd := _dir_of_rot(t._dock_side & 3)
	if t.design.part_at(tc + sd) != 0:
		return false
	return true

func _restore_freeze() -> void:
	if _dock_prev_freeze:
		freeze_mode = _dock_prev_freeze_mode
		freeze = true
	else:
		freeze = false
		freeze_mode = _dock_prev_freeze_mode

func _release_all_docking() -> void:
	undock()

func _connect_dock_signal() -> void:
	if _dock_sig_connected or not is_inside_tree():
		return
	var tree := get_tree()
	if tree == null:
		return
	if not tree.physics_frame.is_connected(_on_physics_frame):
		tree.physics_frame.connect(_on_physics_frame)
	_dock_sig_connected = true

func _disconnect_dock_signal() -> void:
	if not _dock_sig_connected:
		return
	_dock_sig_connected = false
	if not is_inside_tree():
		return
	var tree := get_tree()
	if tree != null and tree.physics_frame.is_connected(_on_physics_frame):
		tree.physics_frame.disconnect(_on_physics_frame)

## Runs right after each physics step, once leader transforms are up to date.
func _on_physics_frame() -> void:
	if _docked_targets.is_empty():
		_disconnect_dock_signal()
		return
	_sync_docked_targets(global_transform)

func _sync_docked_targets(xf: Transform2D, depth: int = 0) -> void:
	if _docked_targets.is_empty() or depth > 32:
		return
	for i in range(_docked_targets.size() - 1, -1, -1):
		var t: Vessel = _docked_targets[i]
		if t == null or not is_instance_valid(t) or t.docked_to != self:
			_docked_targets.remove_at(i)
			continue
		var want: Transform2D = xf * t._dock_rel
		# Node and physics server copy both follow the leader. (The frozen follower's own state
		# callback can still present last tick's pose for one flush; see BUGS.md Bphysics-04.)
		t.global_transform = want
		PhysicsServer2D.body_set_state(t.get_rid(), PhysicsServer2D.BODY_STATE_TRANSFORM, want)
		if not t._docked_targets.is_empty():
			t._sync_docked_targets(want, depth + 1)

# --- visuals --------------------------------------------------------------------------------

func _queue_visuals() -> void:
	if design != null:
		_last_paint = design.paint
	if _hull != null:
		_hull.queue_redraw()
	if _glow != null:
		_glow.queue_redraw()

## Public hook for the builder after changing paint or visuals without a structural rebuild.
func refresh_visuals() -> void:
	_queue_visuals()
