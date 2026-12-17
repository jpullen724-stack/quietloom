class_name WeaponController
extends Node
## Per-vessel weapon firing (DESIGN.md 6). Reads `vessel.control.fire` (slot -> bool) every physics
## tick and fires every alive, enabled weapon part whose `key` equals that slot. Toggle parts flip
## on each press edge of their slot. Rebuilds its weapon list on the vessel's `structure_changed`.
##
## Every physics tick (also while cooling down or not firing) each weapon's current world aim
## direction is converted to a vessel-local angle and stored in the vessel meta
## "turret_aim_local" ({uid: angle}); VesselHull/VesselGlow rotate weapon sprites to match it.

const AIM_META := "turret_aim_local"
## Minimum squared distance (px^2) between a weapon mount and its cursor/gunner target before the
## aim vector is considered meaningful; closer targets keep the default hull/part facing.
const AIM_MIN_DIST_SQ := 25.0

var vessel: Vessel = null
var projectiles: Projectiles = null
var weapons: Array[Dictionary] = []
var shots_fired: int = 0
var last_fired: float = 0.0            # controller clock (seconds) of the most recent shot
var last_fired_by_uid: Dictionary = {}  # weapon part uid -> clock time of its last shot

var _slot_prev: Dictionary = {}        # slot key -> was held last tick
var _toggled: Dictionary = {}          # toggle weapon uid -> on/off
var _dirty: bool = true
var _has_toggles: bool = false
var _clock: float = 0.0
var _rng: RandomNumberGenerator = RandomNumberGenerator.new()

func _init() -> void:
	_rng.randomize()

func _ready() -> void:
	if vessel == null:
		var par: Node = get_parent()
		if par is Vessel:
			vessel = par as Vessel
	if vessel != null and not vessel.structure_changed.is_connected(_on_structure_changed):
		vessel.structure_changed.connect(_on_structure_changed)
	_dirty = true

func _on_structure_changed() -> void:
	_dirty = true

func _get_projectiles() -> Projectiles:
	if is_instance_valid(projectiles):
		return projectiles
	projectiles = null
	var gv: Variant = Game.get("projectiles")
	if is_instance_valid(gv) and gv is Projectiles:
		projectiles = gv as Projectiles
		return projectiles
	return null

func _rebuild() -> void:
	_dirty = false
	var old_cd: Dictionary = {}
	for w: Dictionary in weapons:
		old_cd[int(w["uid"])] = float(w["cooldown"])
	weapons.clear()
	_has_toggles = false
	if vessel == null or not is_instance_valid(vessel) or vessel.design == null:
		return
	for uid_v: Variant in vessel.design.parts:
		var uid: int = int(uid_v)
		var p: Dictionary = vessel.design.parts[uid_v]
		var def: Dictionary = DB.parts.get(str(p.get("def", "")), {})
		if not def.has("weapon"):
			continue
		var wid: String = str(def.get("weapon", ""))
		if wid == "" or not DB.weapons.has(wid):
			continue
		var wdef: Dictionary = DB.weapons[wid]
		var mods_v: Variant = p.get("mods", [])
		var mods: Array = mods_v if mods_v is Array else []
		var effects: Array[ProjEffect] = build_effects(wdef, mods)
		var mults: Dictionary = shot_multipliers(effects)
		var is_toggle: bool = bool(p.get("toggle", false))
		if is_toggle:
			_has_toggles = true
		weapons.append({
			"uid": uid,
			"weapon_id": wid,
			"def": wdef,
			"key": str(p.get("key", "")),
			"toggle": is_toggle,
			"channel": str(p.get("channel", "")),
			"effects": effects,
			"dmg_mult": float(mults["dmg"]),
			"heat_mult": float(mults["heat"]),
			"energy_mult": float(mults["energy"]),
			"cooldown": float(old_cd.get(uid, 0.0)),
		})
	if not _toggled.is_empty():
		var alive: Dictionary = {}
		for w: Dictionary in weapons:
			if bool(w["toggle"]):
				alive[int(w["uid"])] = true
		for uid_v2: Variant in _toggled.keys():
			if not alive.has(int(uid_v2)):
				_toggled.erase(uid_v2)

## Builds the ordered effect list of a weapon: base effects from the weapon definition first
## (pierce, homing, splash, emp, proximity), then the part's mod stack in order.
static func build_effects(wdef: Dictionary, mod_entries: Array) -> Array[ProjEffect]:
	var effects: Array[ProjEffect] = []
	if wdef.is_empty():
		return effects
	var pierce_n: int = int(wdef.get("pierce", 0))
	if pierce_n > 0:
		var e_p: ProjEffect = ProjEffect.create_typed("pierce", 1, {"count": pierce_n, "falloff": 0.85})
		if e_p != null:
			effects.append(e_p)
	var homing_v: Variant = wdef.get("homing", 0.0)
	var homing_rate: float = float(homing_v) if (homing_v is int or homing_v is float) else 0.0
	if homing_rate > 0.0:
		var e_h: ProjEffect = ProjEffect.create_typed("homing", 1, {"turn": homing_rate, "range": 800.0})
		if e_h != null:
			effects.append(e_h)
	var splash_v: Variant = wdef.get("splash", 0.0)
	var splash_r: float = float(splash_v) if (splash_v is int or splash_v is float) else 0.0
	if splash_r > 0.0:
		var e_x: ProjEffect = ProjEffect.create_typed("explosive", 1, {"radius": splash_r, "frac": 0.45})
		if e_x != null:
			effects.append(e_x)
	var emp_v: Variant = wdef.get("emp", 0.0)
	var emp_dur: float = float(emp_v) if (emp_v is int or emp_v is float) else 0.0
	if emp_dur > 0.0:
		var e_e: ProjEffect = ProjEffect.create_typed("emp", 1, {"dur": emp_dur, "radius": 0.0})
		if e_e != null:
			effects.append(e_e)
	var prox_v: Variant = wdef.get("proximity", 0.0)
	var prox_r: float = float(prox_v) if (prox_v is int or prox_v is float) else 0.0
	if prox_r > 0.0:
		var e_pr: ProjEffect = ProjEffect.create_typed("proximity", 1, {"radius": prox_r})
		if e_pr != null:
			effects.append(e_pr)
	for m_v: Variant in mod_entries:
		if not (m_v is Dictionary):
			continue
		var md: Dictionary = m_v
		var mid: String = str(md.get("id", ""))
		var n: int = int(md.get("n", 1))
		if mid == "" or n <= 0 or not DB.mods.has(mid):
			continue
		# Stacks are clamped to the mod's maximum here too (not only when loading designs), so
		# raw effect lists can never produce INF multipliers or enormous blast radii.
		var nmax: int = maxi(1, int((DB.mods[mid] as Dictionary).get("max", 1)))
		n = clampi(n, 1, nmax)
		var me: ProjEffect = ProjEffect.create(mid, n)
		if me != null:
			effects.append(me)
	return effects

## Combined overcharge multipliers of an effect list: {dmg, heat, energy}.
static func shot_multipliers(effects: Array) -> Dictionary:
	var dm: float = 1.0
	var hm: float = 1.0
	var em: float = 1.0
	for e_v: Variant in effects:
		if not (e_v is ProjEffect):
			continue
		var e: ProjEffect = e_v
		if e.type != "overcharge":
			continue
		var n: float = clampf(float(e.stacks), 1.0, 64.0)
		var p_dm: float = float(e.params.get("dmg_mult", 1.35))
		var p_hm: float = float(e.params.get("heat_mult", 1.5))
		var p_em: float = float(e.params.get("energy_mult", 1.3))
		if not is_finite(p_dm) or p_dm <= 0.0:
			p_dm = 1.0
		if not is_finite(p_hm) or p_hm <= 0.0:
			p_hm = 1.0
		if not is_finite(p_em) or p_em <= 0.0:
			p_em = 1.0
		dm *= pow(p_dm, n)
		hm *= pow(p_hm, n)
		em *= pow(p_em, n)
	return {"dmg": dm if is_finite(dm) else 1.0, "heat": hm if is_finite(hm) else 1.0, "energy": em if is_finite(em) else 1.0}

func weapon_count() -> int:
	return weapons.size()

## True when the player is actually sitting at the helm of `vessel` (PILOT state). Lightweight
## player stubs without a state property fall back to the vessel link so tests stay simple.
static func _player_pilots(vessel: Vessel) -> bool:
	if vessel == null or Game.player == null or not is_instance_valid(Game.player):
		return false
	if Game.player.get("vessel") != vessel:
		return false
	var st_v: Variant = Game.player.get("state")
	if st_v != null and int(st_v) != Player.State.PILOT:
		return false
	return true

## Converts a world-space aim direction into a vessel-local angle via the inverse global basis.
static func local_aim_angle(xf: Transform2D, aim_world_dir: Vector2) -> float:
	var local_dir: Vector2 = xf.affine_inverse().basis_xform(aim_world_dir)
	if local_dir.length_squared() < 0.0000001:
		return 0.0
	return local_dir.angle()

## Current world-space aim direction for one weapon part. Used both for firing and for the visual
## turret aim metadata so the sprites always match the shots:
##   * default: the hull/part facing (C.facing(part.rot) in vessel space);
##   * Gunner crew target: vessel meta "gunner_aim_pos" takes priority for the player's vessel;
##   * player-piloted mouse aim: Settings "pilot_turrets_follow_mouse" (on when unset), only in a
##     real window (headless/tests stay deterministic hull-facing) and never for `no_track` parts.
## Targets closer than 5 px (squared distance <= 25) are ignored, keeping the default hull/part
## facing (or the mouse fallback when a Gunner target is too close).
func aim_dir_for(part: Dictionary, mount_pos: Vector2, xf: Transform2D) -> Vector2:
	var part_rot: int = posmod(int(part.get("rot", 0)), 4)
	var local_dir: Vector2 = C.facing(part_rot)
	var aim_dir: Vector2 = xf.basis_xform(local_dir)
	if aim_dir.length_squared() < 0.000001:
		aim_dir = Vector2.RIGHT
	aim_dir = aim_dir.normalized()
	var follow_v: Variant = Settings.get_value("pilot_turrets_follow_mouse") if Settings != null else null
	var follow_mouse: bool = true if follow_v == null else bool(follow_v)
	# Crew gunner aiming: while the Gunner crew member is firing, shots track their target.
	if vessel != null and vessel.has_meta("gunner_aim_pos") and Game.player != null and is_instance_valid(Game.player):
		var gv: Variant = vessel.get_meta("gunner_aim_pos")
		if gv is Vector2 and Game.player.get("vessel") == vessel:
			var to_gun: Vector2 = (gv as Vector2) - mount_pos
			if to_gun.length_squared() > AIM_MIN_DIST_SQ:
				aim_dir = to_gun.normalized()
				follow_mouse = false
	# Player-piloted weapons track the mouse cursor like turrets (Settings: "Turrets follow
	# cursor", on by default in play; headless/tests keep deterministic hull-facing fire).
	if follow_mouse and DisplayServer.get_name() != "headless" and _player_pilots(vessel):
		if not bool(part.get("no_track", false)):
			var to_mouse: Vector2 = Game.world_mouse() - mount_pos
			if to_mouse.length_squared() > AIM_MIN_DIST_SQ:
				aim_dir = to_mouse.normalized()
	return aim_dir

## Recomputes every weapon's vessel-local aim angle for this tick and publishes it as vessel meta
## "turret_aim_local" ({uid: angle}). Runs every physics tick, not only when a shot fires, and
## prunes uids for destroyed/removed parts (the rebuilt weapon list is the source of truth).
func _update_turret_aim() -> void:
	if vessel == null or not is_instance_valid(vessel):
		return
	var aim_local: Dictionary = {}
	var design: ShipDesign = vessel.design
	if design != null and not weapons.is_empty():
		var xf: Transform2D = vessel.global_transform
		for w: Dictionary in weapons:
			var uid: int = int(w["uid"])
			if not design.parts.has(uid):
				continue
			var part: Dictionary = design.parts[uid]
			var mount_pos: Vector2 = vessel.part_world_pos(uid)
			var aim_dir: Vector2 = aim_dir_for(part, mount_pos, xf)
			aim_local[uid] = local_aim_angle(xf, aim_dir)
	var old_v: Variant = vessel.get_meta(AIM_META) if vessel.has_meta(AIM_META) else null
	var old: Dictionary = old_v if old_v is Dictionary else {}
	var changed: bool = old.size() != aim_local.size()
	if not changed:
		for k_v: Variant in aim_local:
			if not old.has(k_v):
				changed = true
				break
			if absf(angle_difference(float(old[k_v]), float(aim_local[k_v]))) > 0.0002:
				changed = true
				break
	vessel.set_meta(AIM_META, aim_local)
	if changed and vessel.has_method("refresh_visuals"):
		vessel.call("refresh_visuals")

func _physics_process(delta: float) -> void:
	if vessel == null or not is_instance_valid(vessel):
		return
	_clock += delta
	if _dirty:
		_rebuild()
	# Visual aim is refreshed every tick (including cooldown / idle / empty weapon list so removed
	# uids are pruned) and uses the exact same direction helper as firing below.
	_update_turret_aim()
	if vessel.design == null or vessel.is_derelict or weapons.is_empty():
		# Still track slot edges so toggles do not fire spuriously after a rebuild.
		_update_slot_prev(vessel.control.get("fire", {}))
		return
	var fire_v: Variant = vessel.control.get("fire", {})
	var fire: Dictionary = fire_v if fire_v is Dictionary else {}

	# Toggle parts flip on each press edge of their slot.
	if _has_toggles:
		for w: Dictionary in weapons:
			if not bool(w["toggle"]):
				continue
			var key_t: String = str(w["key"])
			if key_t == "":
				continue
			var cur: bool = bool(fire.get(key_t, false))
			var prev: bool = bool(_slot_prev.get(key_t, false))
			if cur and not prev:
				var tuid: int = int(w["uid"])
				_toggled[tuid] = not bool(_toggled.get(tuid, false))
	_update_slot_prev(fire)

	var proj: Projectiles = _get_projectiles()
	if proj == null:
		return
	var design: ShipDesign = vessel.design
	for w2: Dictionary in weapons:
		var cd: float = float(w2["cooldown"]) - delta
		if cd > 0.0:
			w2["cooldown"] = cd
			continue
		w2["cooldown"] = 0.0
		var uid: int = int(w2["uid"])
		var key: String = str(w2["key"])
		if key == "":
			continue
		var want: bool = false
		if bool(w2["toggle"]):
			want = bool(_toggled.get(uid, false))
		else:
			want = bool(fire.get(key, false))
		if not want:
			continue
		if design == null or not design.parts.has(uid):
			continue
		var part: Dictionary = design.parts[uid]
		if vessel.is_part_disabled(uid) or bool(vessel.is_derelict):
			continue
		var ch: String = str(part.get("channel", ""))
		if ch != "" and not bool(vessel.channels.get(ch, false)):
			continue
		if float(vessel.hp.get(uid, 0.0)) <= 0.0:
			continue
		var pr: float = vessel.power_ratio
		if pr <= 0.0001:
			continue
		var wdef: Dictionary = w2["def"]
		var rate: float = float(wdef.get("rate", 1.0))
		if not is_finite(rate):
			rate = 1.0
		if rate <= 0.0:
			continue

		# Ammo (from cargo): no ammo, no shot.
		var ammo_v: Variant = wdef.get("ammo", null)
		var ammo_id: String = str(ammo_v) if (ammo_v is String or ammo_v is StringName) else ""
		var ammo_cost: int = int(wdef.get("ammo_per_shot", 0))
		var ammo_taken: int = 0
		if ammo_id != "" and ammo_cost > 0:
			ammo_taken = vessel.take_cargo(ammo_id, ammo_cost)
			if ammo_taken < ammo_cost:
				if ammo_taken > 0:
					vessel.add_cargo(ammo_id, ammo_taken)
				continue

		# Power: if less than half is granted, skip the shot (and refund the ammo).
		var e_cost: float = float(wdef.get("energy_per_shot", 0.0)) * float(w2["energy_mult"])
		if not is_finite(e_cost) or e_cost < 0.0:
			e_cost = 0.0
		if e_cost > 0.0:
			var granted: float = vessel.draw_power(e_cost)
			if granted < 0.5:
				if ammo_taken > 0:
					vessel.add_cargo(ammo_id, ammo_taken)
				continue

		# Heat.
		var h_amount: float = float(wdef.get("heat_per_shot", 0.0)) * float(w2["heat_mult"])
		if not is_finite(h_amount) or h_amount < 0.0:
			h_amount = 0.0
		if h_amount > 0.0:
			vessel.add_heat(h_amount)

		# Muzzle, facing, inherit, spec.
		var part_rot: int = posmod(int(part.get("rot", 0)), 4)
		var xf: Transform2D = vessel.global_transform
		var mount_pos: Vector2 = vessel.part_world_pos(uid)
		var aim_dir: Vector2 = aim_dir_for(part, mount_pos, xf)
		var muzzle: Vector2 = mount_pos
		var def_id: String = str(part.get("def", ""))
		var psize: Vector2i = DB.part_size(def_id, part_rot)
		var extent: float = float(psize.x) if (part_rot & 1) == 0 else float(psize.y)
		var half_len: float = extent * float(C.PART) * 0.5
		muzzle += aim_dir * half_len
		var col: Color = Color(1.0, 0.85, 0.5, 1.0)
		var col_v: Variant = wdef.get("color", null)
		if col_v is Array and (col_v as Array).size() >= 3:
			col = Color(float((col_v as Array)[0]), float((col_v as Array)[1]), float((col_v as Array)[2]), 1.0)
		var spec: Dictionary = {
			"dmg": float(wdef.get("dmg", 0.0)) * float(w2["dmg_mult"]),
			"type": str(wdef.get("type", "kinetic")),
			"speed": float(wdef.get("speed", 600.0)),
			"life": float(wdef.get("life", 1.0)),
			"size": float(wdef.get("size", 3.0)),
			"color": col,
			"effects": w2["effects"],
			"weapon": str(w2["weapon_id"]),
		}
		if wdef.has("mining"):
			spec["mining"] = wdef["mining"]
		if wdef.has("gravity_pull"):
			spec["gravity_pull"] = float(wdef["gravity_pull"])
		# A weapon may list many pellets, but the projectile pool is the hard cap; stop at the
		# first refused spawn so a huge pellet count cannot spin without allocating.
		var pellets: int = clampi(int(wdef.get("pellets", 1)), 1, Projectiles.CAPACITY)
		var spread_deg: float = float(wdef.get("spread", 0.0))
		if not is_finite(spread_deg):
			spread_deg = 0.0
		var spread_rad: float = deg_to_rad(clampf(spread_deg, 0.0, 180.0))
		var inherit: Vector2 = vessel.linear_velocity
		for pi in pellets:
			var ang: float = 0.0
			if spread_rad > 0.0:
				ang = _rng.randf_range(-0.5, 0.5) * spread_rad
			var d: Vector2 = aim_dir.rotated(ang)
			if proj.fire(spec, muzzle, d, vessel, vessel.team, inherit) < 0:
				break

		w2["cooldown"] = 1.0 / (rate * pr)
		var recoil: float = float(wdef.get("recoil", 0.0))
		if not is_finite(recoil) or recoil < 0.0:
			recoil = 0.0
		if recoil > 0.0 and vessel.is_inside_tree():
			vessel.apply_impulse(-aim_dir * recoil, muzzle - vessel.global_position)
		shots_fired += 1
		last_fired = _clock
		last_fired_by_uid[uid] = _clock
		Ev.emit("fx_muzzle", {"pos": muzzle, "dir": aim_dir, "color": col, "size": float(wdef.get("size", 3.0))})
		var sfx_name: String = str(wdef.get("sfx", ""))
		if sfx_name != "":
			Sfx.play_at(sfx_name, muzzle, 1.0, 1.0)

func _update_slot_prev(fire_v: Variant) -> void:
	if not (fire_v is Dictionary):
		if not _slot_prev.is_empty():
			_slot_prev.clear()
		return
	var fire: Dictionary = fire_v
	if _slot_prev.is_empty():
		for key_v: Variant in fire:
			_slot_prev[str(key_v)] = bool(fire[key_v])
		return
	if fire.is_empty():
		_slot_prev.clear()
		return
	for key_v2: Variant in _slot_prev.keys():
		var ks: String = str(key_v2)
		if not fire.has(ks):
			_slot_prev[ks] = false
	for key_v3: Variant in fire:
		_slot_prev[str(key_v3)] = bool(fire[key_v3])
