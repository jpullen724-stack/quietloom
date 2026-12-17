class_name ShipGenerator
extends RefCounted
## Procedural ship / station / wreck generator.
##
## Designs are built on a grid whose left/right mirror axis runs through row y = 0: every part
## footprint is placed together with its mirror image (or is self-symmetric when centred on the
## axis: odd-height parts at y = -(h-1)/2), and every cell of the hull outline stays occupied by
## some part, so connectivity to the core is structural. All placements go through `add_part()`
## and respect the part tier, the budget (sum of part values) and the drone part limit.
##
## Tier rules: mobile roles only use parts with tier <= tier. Stations are the exception: every
## st_* part is tier 3, so stations always use st_* regardless of `tier` (the tier is recorded in
## meta). Carriers need tier 2 parts for their hangar / drone bay; a tier-1 carrier is an escort
## carrier without a hangar.
##
## Mobile thrust coverage: every generated mobile role (all roles except station) carries real
## all-direction thrust from its parts, not from fly-by-wire vectoring. RCS quads (omni = true)
## provide thrust on all four local axes; layouts place mirrored or centreline RCS quads early so
## low-budget partial builds never lose them, and the compact fallback always places a centreline
## RCS quad plus enough power/heat hardware to stay valid. `_is_mobile_compliant()` gates the
## full layout: if a budget cannot fit a compliant full layout, generation falls back to the
## compact mobile kit instead of returning a craft that could only move forward.

const ROLES: Array[String] = ["fighter", "gunship", "drone", "hauler", "carrier", "station"]
const WRECK_MAX_PARTS := 18
const WRECK_MAX_WIDTH := 6
const MIRROR_ROT: Array[int] = [0, 3, 2, 1]
const WEAPON_SLOT := "part_1"
const WEDGE_VALUE_HINT := 16

const SYL_A: Array[String] = ["vex", "kae", "dros", "nyx", "tor", "vel", "brak", "syl", "mor", "quen", "zar", "ith", "kor", "ra", "thal", "or", "fen", "gal", "lun", "mir", "sab", "tess", "ul", "vor", "wren", "xan", "zel", "ash", "bel", "corm", "dun", "eri"]
const SYL_B: Array[String] = ["ra", "ve", "li", "no", "ta", "sa", "mi", "ko", "zu", "da", "ri", "the", "na", "lo", "shi", "gra", "ke", "va", "do", "me", "pa", "so", "tu", "ze"]
const SYL_C: Array[String] = ["k", "n", "x", "th", "s", "r", "l", "m", "v", "d", "sk", "rn", "st", "ph"]
const ROLE_NOUNS: Dictionary = {
	"fighter": ["Lancer", "Talon", "Wasp", "Shrike", "Dart", "Raptor", "Sting"],
	"gunship": ["Bulwark", "Mauler", "Reaver", "Bastion", "Marauder", "Havoc"],
	"drone": ["Gnat", "Mite", "Spark", "Wisp", "Tick", "Ember"],
	"hauler": ["Mule", "Pilgrim", "Dray", "Caravan", "Packman", "Toter"],
	"carrier": ["Cradle", "Ark", "Hive", "Matriarch", "Nest", "Brood"],
	"station": ["Waystation", "Haven", "Lantern", "Anchor", "Crossroads", "Refuge"],
}

static var _value_cache: Dictionary = {}

# --- public API -----------------------------------------------------------------------------

static func generate(role: String, budget: int, seed_value: int, tier: int = 1) -> ShipDesign:
	var rl := role.to_lower()
	if not ROLES.has(rl):
		rl = "fighter"
	var t := clampi(tier, 1, 3)
	var b := maxi(budget, 0)
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	var d: ShipDesign = null
	match rl:
		"fighter":
			d = _build_fighter(b, t, rng)
		"gunship":
			d = _build_gunship(b, t, rng)
		"drone":
			d = _build_drone(b, t, rng)
		"hauler":
			d = _build_hauler(b, t, rng)
		"carrier":
			d = _build_carrier(b, t, rng)
		"station":
			d = _build_station(b, t, rng)
		_:
			d = _build_fighter(b, t, rng)
	if d == null:
		d = _build_fighter(b, t, rng)
	if rl != "station" and d != null:
		_ensure_battery(d, b, rl)
		if not _is_mobile_compliant(d, rl, b):
			# Very small budgets (or a budget that cannot fit the full layout's power/heat/RCS
			# kit): fall back to a compact all-direction craft that still respects the budget.
			d = _build_compact(rl, b, t)
			_ensure_battery(d, b, rl)
	_finalize(d, rl, t, seed_value, b, rng)
	return d

## Guarantees at least one energy-storage part (battery) on generated mobile ships so energy
## weapons have power to draw from at spawn. Candidates are 1x1 parts replaced in place, either
## on the centreline or as a left/right mirrored pair, so the design stays symmetric, every cell
## stays occupied and connectivity is unchanged. Role-required parts (armor/sensor/fuel on a
## fighter, etc.) and cargo bays are never replaced, and a replacement is only made when its
## cost delta fits in the remaining budget (cheaper parts like armor can fund a battery).
static func _ensure_battery(d: ShipDesign, budget: int, role: String = "") -> void:
	if d == null or d.parts.is_empty():
		return
	for uid_v: Variant in d.parts:
		var p: Dictionary = d.parts[uid_v]
		var def: Dictionary = DB.parts.get(str(p.get("def", "")), {})
		if float(def.get("energy_cap", 0.0)) > 0.0:
			return
	var slack: int = budget - _design_cost(d)
	var protected: Array[String] = ["cargo_s", "cargo_l"]
	match role:
		"fighter":
			protected.append_array(["sensor", "sensor_l", "fuel_tank", "fuel_tank_l", "armor"])
		"hauler":
			protected.append_array(["sensor", "sensor_l", "armor"])
		"gunship":
			protected.append_array(["armor", "shield_s"])
	# Never gut thrust coverage or cooling for a battery: hull/armor/gyro/quarters/fuel/sensor only.
	var order: Array[String] = ["hull", "armor", "gyro", "quarters", "fuel_tank", "sensor"]
	# Pass 1: single 1x1 part on the centreline (self-symmetric cell).
	for want: String in order:
		if protected.has(want):
			continue
		for uid_v2: Variant in d.parts:
			var uid: int = int(uid_v2)
			var p2: Dictionary = d.parts[uid]
			var def_id: String = str(p2.get("def", ""))
			if def_id != want:
				continue
			var sz: Vector2i = DB.part_size(def_id, int(p2.get("rot", 0)))
			if sz.x != 1 or sz.y != 1:
				continue
			var cell: Vector2i = p2.get("cell", Vector2i.ZERO)
			if cell.y != 0:
				continue
			if _value("battery") - _value(def_id) > slack:
				continue
			d.remove_part(uid)
			if d.add_part("battery", cell, 0) < 0:
				d.add_part(def_id, cell, int(p2.get("rot", 0)))
			return
	# Pass 2: mirrored pair of identical 1x1 parts.
	for want2: String in order:
		if protected.has(want2):
			continue
		for uid_v3: Variant in d.parts:
			var uid2: int = int(uid_v3)
			var p3: Dictionary = d.parts[uid2]
			var def_id2: String = str(p3.get("def", ""))
			if def_id2 != want2:
				continue
			var sz2: Vector2i = DB.part_size(def_id2, int(p3.get("rot", 0)))
			if sz2.x != 1 or sz2.y != 1:
				continue
			var cell2: Vector2i = p3.get("cell", Vector2i.ZERO)
			if cell2.y <= 0:
				continue
			var mirror := Vector2i(cell2.x, -cell2.y)
			var muid: int = d.part_at(mirror)
			if muid == 0 or muid == uid2:
				continue
			var mp: Dictionary = d.parts[muid]
			if str(mp.get("def", "")) != def_id2:
				continue
			var msz: Vector2i = DB.part_size(def_id2, int(mp.get("rot", 0)))
			if msz.x != 1 or msz.y != 1:
				continue
			if 2 * (_value("battery") - _value(def_id2)) > slack:
				continue
			var rot_a: int = int(p3.get("rot", 0))
			var rot_b: int = int(mp.get("rot", 0))
			d.remove_part(uid2)
			d.remove_part(muid)
			var ok_a: bool = d.add_part("battery", cell2, 0) >= 0
			var ok_b: bool = ok_a and d.add_part("battery", mirror, 0) >= 0
			if not ok_b:
				# Roll back whatever was placed.
				if ok_a:
					var au: int = d.part_at(cell2)
					if au != 0:
						d.remove_part(au)
				d.add_part(def_id2, cell2, rot_a)
				d.add_part(def_id2, mirror, rot_b)
			return

static func _design_cost(d: ShipDesign) -> int:
	var total := 0
	for uid_v: Variant in d.parts.keys():
		total += _value(str((d.parts[uid_v] as Dictionary).get("def", "")))
	return total

static func generate_wreck(seed_value: int, tier: int = 1) -> ShipDesign:
	var t := clampi(tier, 1, 3)
	var rng := RandomNumberGenerator.new()
	rng.seed = (seed_value ^ 0x45D9F3B) & 0x7FFFFFFF
	var roles: Array[String] = ["hauler", "gunship"]
	var role: String = roles[rng.randi_range(0, roles.size() - 1)]
	var budget := 4000 + t * 250
	if role == "gunship":
		budget = 5200 + t * 300
	var base := generate(role, budget, (seed_value ^ 0x5A5A) & 0x7FFFFFFF, t)
	var result: ShipDesign = null
	for attempt in 4:
		var frac := rng.randf_range(0.24, 0.42) * (1.0 - 0.35 * float(attempt))
		result = _wreck_attempt(base, frac, rng, t, seed_value)
		if result != null:
			break
	if result == null:
		result = base.clone()
		for uid: int in result.core_uids():
			result.remove_part(uid)
	result.name = "Derelict " + base.name
	result.paint = 0
	result.meta = {"role": "wreck", "base_role": role, "tier": t, "seed": seed_value, "derelict": true}
	return result

# --- naming / finalize ----------------------------------------------------------------------

static func _cap(s: String) -> String:
	if s.is_empty():
		return s
	return s.substr(0, 1).to_upper() + s.substr(1)

static func _generate_name(role: String, rng: RandomNumberGenerator) -> String:
	var a: String = SYL_A[rng.randi_range(0, SYL_A.size() - 1)]
	var b: String = SYL_B[rng.randi_range(0, SYL_B.size() - 1)]
	var c: String = SYL_C[rng.randi_range(0, SYL_C.size() - 1)]
	var nouns: Array = ROLE_NOUNS.get(role, ROLE_NOUNS["fighter"])
	var noun: String = str(nouns[rng.randi_range(0, nouns.size() - 1)])
	return "%s%s-%s %s" % [_cap(a + b), c, noun, role.capitalize()]

static func _finalize(d: ShipDesign, role: String, tier: int, seed_value: int, budget: int, rng: RandomNumberGenerator) -> void:
	# Bind every weapon to a firing slot so weapon controllers can fire them from control.fire.
	for uid_v: Variant in d.parts.keys():
		var uid: int = int(uid_v)
		var p: Dictionary = d.parts[uid]
		var pdef: Dictionary = DB.parts.get(str(p.get("def", "")), {})
		if pdef.has("weapon"):
			p["key"] = WEAPON_SLOT
	d.name = _generate_name(role, rng)
	var paint := C.TEAM_PIRATE
	if role == "hauler":
		paint = C.TEAM_NEUTRAL
	elif role == "station":
		paint = C.TEAM_MERIDIAN
	d.paint = paint
	d.meta = {"role": role, "tier": tier, "seed": seed_value, "budget": budget}

# --- placement engine -----------------------------------------------------------------------

static func _value(def_id: String) -> int:
	if _value_cache.has(def_id):
		return int(_value_cache[def_id])
	var v := DB.part_value(def_id)
	_value_cache[def_id] = v
	return v

static func _outline(profile: Array) -> Dictionary:
	var cells: Dictionary = {}
	for x in profile.size():
		var h := int(profile[x])
		for y in range(-h, h + 1):
			cells[Vector2i(x, y)] = true
	return cells

static func _begin(profile: Array, kind: String, budget: int, tier: int) -> Dictionary:
	var cells := _outline(profile)
	var d := ShipDesign.new()
	d.kind = kind
	for c_v: Variant in cells.keys():
		d.add_part("hull", c_v as Vector2i, 0)
	var hv := _value("hull")
	var st := {
		"budget": budget,
		"tier": tier,
		"hull_value": hv,
		"spent": cells.size() * hv,
		"hull_cells": cells.duplicate(),
		"ignore_tier": false,
	}
	return {"d": d, "st": st}

## Places `def_id` at `cell` together with its left/right mirror image (unless the footprint is
## self-symmetric about row 0). Only hull cells can be replaced. Returns the first uid or -1.
static func _place(d: ShipDesign, st: Dictionary, def_id: String, cell: Vector2i, rot: int = 0, force: bool = false) -> int:
	if not DB.parts.has(def_id):
		return -1
	var pdef: Dictionary = DB.parts[def_id]
	if not force:
		if not bool(st.get("ignore_tier", false)) and int(pdef.get("tier", 1)) > int(st["tier"]):
			return -1
	var r := posmod(rot, 4)
	var size: Vector2i = DB.part_size(def_id, r)
	var hull_cells: Dictionary = st["hull_cells"]
	var fp1: Array[Vector2i] = []
	for dy in size.y:
		for dx in size.x:
			var c := cell + Vector2i(dx, dy)
			if not hull_cells.has(c):
				return -1
			fp1.append(c)
	var mirror_cell := Vector2i(cell.x, -cell.y - (size.y - 1))
	var self_sym := mirror_cell == cell
	var r2 := r
	var fp2: Array[Vector2i] = []
	if not self_sym:
		r2 = MIRROR_ROT[r]
		for dy in size.y:
			for dx in size.x:
				var c2 := mirror_cell + Vector2i(dx, dy)
				if not hull_cells.has(c2) or fp1.has(c2):
					return -1
				fp2.append(c2)
	var val := _value(def_id)
	var hv := int(st["hull_value"])
	var delta := val - fp1.size() * hv
	if not self_sym:
		delta *= 2
	var new_spent := int(st["spent"]) + delta
	if not force and new_spent > int(st["budget"]):
		return -1
	for c: Vector2i in fp1:
		var hu := d.part_at(c)
		if hu != 0:
			d.remove_part(hu)
	if not self_sym:
		for c: Vector2i in fp2:
			var hu2 := d.part_at(c)
			if hu2 != 0:
				d.remove_part(hu2)
	var uid1 := d.add_part(def_id, cell, r)
	if uid1 < 0:
		return -1
	if not self_sym:
		var uid2 := d.add_part(def_id, mirror_cell, r2)
		if uid2 < 0:
			d.remove_part(uid1)
			return -1
	for c: Vector2i in fp1:
		hull_cells.erase(c)
	for c: Vector2i in fp2:
		hull_cells.erase(c)
	st["spent"] = new_spent
	return uid1

## Convenience wrapper: place at (x, y) with the mirror handled by `_place`.
static func _put(d: ShipDesign, st: Dictionary, def_id: String, x: int, y: int, rot: int = 0, force: bool = false) -> int:
	return _place(d, st, def_id, Vector2i(x, y), rot, force)

# --- mobile compliance / stats helpers -------------------------------------------------------

static func _worst_heat(d: ShipDesign) -> float:
	var worst := 0.0
	for uid_v: Variant in d.parts:
		var p: Dictionary = d.parts[uid_v]
		var def: Dictionary = DB.parts.get(str(p.get("def", "")), {})
		if float(def.get("power", 0.0)) > 0.0:
			worst += float(def.get("heat", 0.0))
		if float(def.get("thrust", 0.0)) > 0.0:
			worst += float(def.get("heat", 0.0)) * (2.0 if bool(def.get("omni", false)) else 1.0)
	return worst

## Minimum budget that can physically carry core + RCS + solar + radiator (verified in tests):
## drone 126+36+38+54 = 254, other mobile cores 174+36+38+54 = 302. Below this an all-direction
## craft can still be built and stays valid, but has no room for a radiator.
static func _min_heat_budget(role: String) -> int:
	return 254 if role == "drone" else 302

## True when a mobile design is genuinely flyable without fly-by-wire vectoring: valid with no
## warnings, within budget, real thrust on all four local axes (RCS omni or directional engines),
## positive resting power margin, and (when the budget can afford thermal hardware) radiators
## that cover worst-case generator/thruster heat.
static func _is_mobile_compliant(d: ShipDesign, role: String, budget: int) -> bool:
	if d == null or d.parts.is_empty():
		return false
	var v := d.validate()
	if not bool(v.get("ok", false)):
		return false
	if not (v.get("warnings", []) as Array).is_empty():
		return false
	if _design_cost(d) > budget:
		return false
	var st := d.compute_stats()
	var fwd := float(st.get("thrust_fwd", 0.0))
	var back := float(st.get("thrust_back", 0.0))
	var left := float(st.get("thrust_left", 0.0))
	var right := float(st.get("thrust_right", 0.0))
	if fwd <= 0.0 or back <= 0.0 or left <= 0.0 or right <= 0.0:
		return false
	# At least one full RCS quad's worth on every control axis, and useful lateral/reverse
	# authority relative to the main engine.
	var weakest := minf(minf(back, left), right)
	if weakest < 2000.0:
		return false
	if weakest < fwd * 0.08:
		return false
	if float(st.get("power_gen", 0.0)) <= float(st.get("power_draw", 0.0)):
		return false
	if budget >= _min_heat_budget(role):
		if float(st.get("heat_cap", 0.0)) <= 0.0 or float(st.get("heat_diss", 0.0)) <= 0.0:
			return false
		if float(st.get("heat_diss", 0.0)) + 0.001 < _worst_heat(d):
			return false
	return true

# --- compact fallback for very small budgets -------------------------------------------------

## Adds a small group of 1x1 parts to a compact design if the group is connected to the existing
## craft, fits the budget, keeps resting power non-negative, and keeps heat within radiators.
## Essential base parts are inserted directly before this is used.
static func _compact_add_group(d: ShipDesign, budget: int, items: Array, force: bool = false) -> bool:
	var cost := _design_cost(d)
	var cells: Dictionary = {}
	for it_v: Variant in items:
		var it: Array = it_v
		var def_id := str(it[0])
		if not DB.parts.has(def_id):
			return false
		var cell: Vector2i = it[1]
		if d.part_at(cell) != 0 or cells.has(cell):
			return false
		cells[cell] = true
		cost += _value(def_id)
	if not force and cost > budget:
		return false
	var touches_existing := false
	for c_v: Variant in cells.keys():
		var c: Vector2i = c_v
		var linked := false
		for dv: Vector2i in [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]:
			var nb: Vector2i = c + dv
			if d.part_at(nb) != 0:
				linked = true
				touches_existing = true
			elif cells.has(nb):
				linked = true
		if not linked:
			return false
	if not touches_existing and d.part_count() > 0:
		return false
	var added: Array[int] = []
	for it_v2: Variant in items:
		var it2: Array = it_v2
		var uid := d.add_part(str(it2[0]), it2[1] as Vector2i, 0)
		if uid < 0:
			for u: int in added:
				d.remove_part(u)
			return false
		added.append(uid)
	if force:
		return true
	var st := d.compute_stats()
	if float(st.get("power_gen", 0.0)) <= float(st.get("power_draw", 0.0)):
		for u2: int in added:
			d.remove_part(u2)
		return false
	if float(st.get("heat_cap", 0.0)) > 0.0:
		if _worst_heat(d) > float(st.get("heat_diss", 0.0)) + 0.001:
			for u3: int in added:
				d.remove_part(u3)
			return false
	else:
		for it_v3: Variant in items:
			var idef: Dictionary = DB.parts.get(str((it_v3 as Array)[0]), {})
			if float(idef.get("heat", 0.0)) > 0.0:
				for u4: int in added:
					d.remove_part(u4)
				return false
	return true

static func _compact_try_single(d: ShipDesign, budget: int, def_id: String) -> bool:
	for x: int in [5, 6, 7, 0, 8, 9, 10, 11, 12]:
		if _compact_add_group(d, budget, [[def_id, Vector2i(x, 0)]]):
			return true
	return false

static func _compact_try_pair(d: ShipDesign, budget: int, def_id: String) -> bool:
	for y: int in [1, 2, 3]:
		for x: int in [2, 1, 4, 3, 5, 0, 6, 7, 8, 9]:
			if _compact_add_group(d, budget, [[def_id, Vector2i(x, y)], [def_id, Vector2i(x, -y)]]):
				return true
	return false

static func _compact_try_both(d: ShipDesign, budget: int, def_id: String) -> bool:
	if _compact_try_single(d, budget, def_id):
		return true
	return _compact_try_pair(d, budget, def_id)

## Compact mobile fallback built directly on a small grid around the core:
##   (0,0) engine, (1,0) RCS, (2,0) core, (3,0) solar, (4,0) radiator, then flank pairs / nose.
## The core + centreline RCS + solar trio is always placed (the minimum valid all-direction kit),
## then radiator, engine + solar pair, thermal/power hardware and role parts are added only when
## they fit, stay connected and keep power/heat healthy.
static func _build_compact(role: String, budget: int, tier: int) -> ShipDesign:
	var kind := "ship"
	var core_def := "cockpit"
	if role == "drone":
		kind = "drone"
		core_def = "drone_core"
	elif role == "carrier":
		kind = "mothership"
	var d := ShipDesign.new()
	d.kind = kind
	# Essential all-direction kit: core, one centreline RCS quad (self-symmetric, omni thrust on
	# every local axis) and one solar panel (12 power vs 5 core + 4 RCS = +3 resting margin).
	d.add_part(core_def, Vector2i(2, 0), 0)
	d.add_part("rcs", Vector2i(1, 0), 0)
	d.add_part("solar", Vector2i(3, 0), 0)
	# Thermal buffer first when affordable (ships need budget >= 302, drones >= 254).
	_compact_add_group(d, budget, [["radiator", Vector2i(4, 0)]])
	# Main engine + solar pair (cheap forward boost, keeps power positive); skipped if it would
	# make heat exceed the radiator or overrun the budget.
	_compact_add_group(d, budget, [["thruster_s", Vector2i(0, 0)], ["solar", Vector2i(3, -1)], ["solar", Vector2i(3, 1)]])
	# Walkable interior: ships get a protected cargo room pair flanking the cockpit so the core
	# room opens into a reachable room; drones have a solid core part, so they get a single
	# protected walkable cargo room instead (cargo_s is never replaced by _ensure_battery).
	if role == "drone":
		var cargo_cell := Vector2i(5, 0) if d.part_at(Vector2i(4, 0)) != 0 else Vector2i(0, 0)
		_compact_add_group(d, budget, [["cargo_s", cargo_cell]])
	else:
		_compact_add_group(d, budget, [["cargo_s", Vector2i(2, -1)], ["cargo_s", Vector2i(2, 1)]])
	# Role parts and extras in usefulness order.
	if role == "hauler":
		_compact_try_single(d, budget, "cargo_s")
		if not _compact_try_single(d, budget, "wpn_autocannon"):
			_compact_try_single(d, budget, "wpn_pulse")
	else:
		if not _compact_try_single(d, budget, "wpn_pulse"):
			_compact_try_single(d, budget, "wpn_autocannon")
	_compact_try_single(d, budget, "sensor")
	if role != "hauler":
		_compact_try_single(d, budget, "fuel_tank")
	_compact_try_single(d, budget, "armor")
	# Balanced extra RCS pair, then extra thermal headroom, then power generation for heavier kits.
	if _design_cost(d) + 2 * _value("rcs") <= budget:
		_compact_try_pair(d, budget, "rcs")
	if _design_cost(d) + 2 * _value("radiator") <= budget:
		_compact_try_pair(d, budget, "radiator")
	# Reactor pair sits behind the flank cargo rooms so reactor/cargo doors stay connected to the
	# core room (walkable path core -> cargo -> reactor).
	if role != "drone":
		_compact_add_group(d, budget, [["reactor_s", Vector2i(2, -2)], ["reactor_s", Vector2i(2, 2)]])
	_compact_try_both(d, budget, "gyro")
	_compact_try_both(d, budget, "shield_s")
	_compact_try_both(d, budget, "battery")
	for i in 4:
		if not _compact_try_both(d, budget, "cargo_s"):
			break
	return d

# --- fighter --------------------------------------------------------------------------------

static func _build_fighter(budget: int, tier: int, _rng: RandomNumberGenerator) -> ShipDesign:
	var profile: Array[int] = [1, 1, 2, 2, 2, 2, 1, 1]
	var b := _begin(profile, "ship", budget, tier)
	var d: ShipDesign = b["d"]
	var st: Dictionary = b["st"]
	_put(d, st, "hull_wedge", 7, 0)
	_put(d, st, "cockpit", 6, 0, 0, true)
	if _put(d, st, "thruster_m", 0, 0) < 0:
		_put(d, st, "thruster_s", 0, 0, 0, true)
	_put(d, st, "reactor_s", 1, 0)
	_put(d, st, "reactor_s", 2, 0)
	# RCS pair straddling the centreline, placed early so every budget that fits the layout has
	# real reverse/lateral thrust. Three radiators (a mirrored pair + a centreline unit) cover the
	# worst-case generator + thruster heat (36 >= 26).
	_put(d, st, "rcs", 3, -2)
	_put(d, st, "radiator", 2, -1)
	_put(d, st, "radiator", 4, 0)
	# Solar pair on the rear flanks gives 104 generation vs 89 draw at tier 1 (+15 margin).
	_put(d, st, "solar", 1, -1)
	_put(d, st, "fuel_tank", 3, 0)
	_put(d, st, "sensor", 5, 0)
	# Weapons on the flanks, facing forward. Upgrades only trigger when the budget can also carry
	# the thermal/power kit above (avoids partial layouts missing radiators/RCS).
	var primary := "wpn_pulse"
	if tier >= 2 and budget >= 3200:
		primary = "wpn_plasma"
	if _put(d, st, primary, 4, -2) < 0:
		_put(d, st, "wpn_pulse", 4, -2)
	var secondary := "wpn_autocannon"
	if tier >= 2 and budget >= 4000:
		secondary = "wpn_railgun"
	if _put(d, st, secondary, 5, -2) < 0:
		_put(d, st, "wpn_autocannon", 5, -2)
	_put(d, st, "armor", 6, -1)
	# Optional extras (balanced mirrored pairs).
	_put(d, st, "thruster_s", 0, -1)
	_put(d, st, "shield_s", 4, -1)
	return d

# --- gunship --------------------------------------------------------------------------------

static func _build_gunship(budget: int, tier: int, _rng: RandomNumberGenerator) -> ShipDesign:
	var profile: Array[int] = [2, 2, 2, 3, 3, 3, 3, 3, 2, 2, 1]
	var b := _begin(profile, "ship", budget, tier)
	var d: ShipDesign = b["d"]
	var st: Dictionary = b["st"]
	_put(d, st, "hull_wedge", 10, 0)
	_put(d, st, "cockpit", 9, 0, 0, true)
	# Engines.
	_put(d, st, "thruster_m", 0, -1, 0, true)
	_put(d, st, "thruster_m", 1, -1, 0, true)
	# Power: five small reactors.
	_put(d, st, "reactor_s", 2, 0, 0, true)
	_put(d, st, "reactor_s", 2, -1, 0, true)
	_put(d, st, "reactor_s", 3, -1)
	# Fuel.
	if tier >= 2 and budget >= 6000:
		_put(d, st, "fuel_tank_l", 3, 0)
	else:
		_put(d, st, "fuel_tank", 4, 0)
	# Systems.
	_put(d, st, "gyro", 7, 0)
	# (8,0) stays a hull corridor cell and the flank cells (8,±1) become protected cargo rooms
	# with the sensor pair moved to the rear flanks: core cockpit (9,0) -> hull (8,0) -> cargo
	# (8,±1) -> hull corridor (7,±1) gives every doored room a walkable path to the core.
	_put(d, st, "sensor", 3, -2)
	_put(d, st, "cargo_s", 7, -2)
	_put(d, st, "cargo_s", 8, -1)
	_put(d, st, "rcs", 3, -3)
	_put(d, st, "radiator", 0, -2)
	_put(d, st, "radiator", 1, -2)
	# Centreline radiator on an unused rear hull cell adds 12 dissipation (total 60 >= 54
	# worst-case heat) without changing bounds or blocking the cockpit corridor.
	_put(d, st, "radiator", 1, 0)
	# Armor on the front faces.
	_put(d, st, "armor", 9, -1)
	_put(d, st, "armor", 9, -2)
	# Weapons on the flanks, facing forward.
	var primary := "wpn_pulse"
	if tier >= 2 and budget >= 5600:
		primary = "wpn_plasma"
	if _put(d, st, primary, 4, -3) < 0:
		_put(d, st, "wpn_pulse", 4, -3)
	var secondary := "wpn_autocannon"
	if tier >= 2 and budget >= 6200:
		secondary = "wpn_railgun"
	if _put(d, st, secondary, 5, -3) < 0:
		_put(d, st, "wpn_autocannon", 5, -3)
	_put(d, st, "wpn_missile", 6, -3)
	# Shields.
	_put(d, st, "shield_s", 8, -2)
	# Optional upgrade / flavour.
	if tier >= 2 and budget >= 6800:
		_put(d, st, "sensor_l", 5, 0)
	if tier >= 2 and budget >= 6400:
		_put(d, st, "thruster_m", 0, -2)
		_put(d, st, "thruster_m", 1, -2)
	return d

# --- drone ----------------------------------------------------------------------------------

static func _build_drone(budget: int, tier: int, _rng: RandomNumberGenerator) -> ShipDesign:
	var profile: Array[int] = [1, 1, 2, 1, 1]
	var b := _begin(profile, "drone", budget, tier)
	var d: ShipDesign = b["d"]
	var st: Dictionary = b["st"]
	_put(d, st, "hull_wedge", 4, 0)
	_put(d, st, "drone_core", 3, 0, 0, true)
	_put(d, st, "thruster_s", 0, 0, 0, true)
	_put(d, st, "reactor_s", 1, 0)
	# RCS quad pair (omni thrust on every axis) and a mirrored radiator pair; placed before
	# weapons/armor so low drone budgets still carry real all-direction thrust and cooling.
	_put(d, st, "rcs", 1, -1)
	_put(d, st, "radiator", 0, -1)
	var primary := "wpn_pulse"
	# Plasma pair only when the budget comfortably fits it (fleet/AI medium budgets keep pulse).
	if tier >= 2 and budget >= 1800:
		primary = "wpn_plasma"
	if _put(d, st, primary, 2, -2) < 0:
		_put(d, st, "wpn_pulse", 2, -2)
	_put(d, st, "sensor", 3, -1)
	_put(d, st, "armor", 2, -1)
	# (2,0) and (4,-1)/(4,1) stay hull cells: open corridors for the drone interior, and the
	# mirrored pair remains walkable even after _ensure_battery swaps a centreline hull cell.
	# Power: reactor 40 draws 31 (core 5 + thruster 6 + RCS pair 8 + sensor pair 12) -> +9.
	return d

# --- hauler ---------------------------------------------------------------------------------

static func _build_hauler(budget: int, tier: int, _rng: RandomNumberGenerator) -> ShipDesign:
	var profile: Array[int] = [2, 3, 3, 3, 3, 3, 3, 3, 2, 2, 1]
	var b := _begin(profile, "ship", budget, tier)
	var d: ShipDesign = b["d"]
	var st: Dictionary = b["st"]
	_put(d, st, "hull_wedge", 10, 0)
	# Cockpit sits between the reactor and sensor/cargo so its room opens into the cargo holds and
	# the reactor room (walkable core room reachable from the rest of the interior).
	_put(d, st, "cockpit", 7, 0, 0, true)
	# Engine and power along the centre row.
	if _put(d, st, "thruster_m", 0, 0) < 0:
		_put(d, st, "thruster_s", 0, 0, 0, true)
	_put(d, st, "reactor_s", 1, 0)
	_put(d, st, "reactor_s", 2, 0)
	if tier >= 2 and budget >= 4600:
		_put(d, st, "fuel_tank_l", 3, 0)
	else:
		_put(d, st, "fuel_tank", 3, 0)
	_put(d, st, "shield_s", 4, 0)
	_put(d, st, "sensor", 8, 0)
	_put(d, st, "gyro", 9, 0)
	# Cooling and strafing jets.
	_put(d, st, "radiator", 1, -1)
	_put(d, st, "rcs", 0, -1)
	_put(d, st, "rcs", 8, -1)
	# Front armor.
	_put(d, st, "armor", 9, -1)
	_put(d, st, "armor", 9, -2)
	# Light defensive guns on the front flanks.
	_put(d, st, "wpn_autocannon", 7, -3)
	# Cargo: big holds at tier 2+, small bays everywhere, flanking and in the outer rows.
	if tier >= 2:
		_put(d, st, "cargo_l", 2, -2)
		_put(d, st, "cargo_l", 5, -2)
		_put(d, st, "cargo_s", 2, -3)
		_put(d, st, "cargo_s", 3, -3)
		_put(d, st, "cargo_s", 5, -3)
		_put(d, st, "cargo_s", 6, -3)
	else:
		_put(d, st, "cargo_s", 2, -1)
		_put(d, st, "cargo_s", 3, -1)
		_put(d, st, "cargo_s", 4, -1)
		_put(d, st, "cargo_s", 5, -1)
		_put(d, st, "cargo_s", 6, -1)
		_put(d, st, "cargo_s", 7, -1)
		_put(d, st, "cargo_s", 2, -2)
		_put(d, st, "cargo_s", 3, -2)
		_put(d, st, "cargo_s", 5, -2)
		_put(d, st, "cargo_s", 6, -2)
		_put(d, st, "cargo_s", 2, -3)
		_put(d, st, "cargo_s", 3, -3)
		_put(d, st, "cargo_s", 5, -3)
		_put(d, st, "cargo_s", 6, -3)
	_put(d, st, "cargo_s", 7, -1)
	# Third reactor on the centreline keeps resting generation ahead of draw at every tier
	# (120 gen vs 57-77 draw) instead of the old tier-2/3 deficit.
	_put(d, st, "reactor_s", 6, 0)
	# Optional extras.
	_put(d, st, "radiator", 5, 0)
	_put(d, st, "thruster_s", 0, -2)
	return d

# --- carrier --------------------------------------------------------------------------------

static func _build_carrier(budget: int, tier: int, _rng: RandomNumberGenerator) -> ShipDesign:
	var profile: Array[int] = [2, 2, 3, 3, 3, 4, 4, 4, 4, 4, 3, 3, 3, 2, 2]
	var b := _begin(profile, "mothership", budget, tier)
	var d: ShipDesign = b["d"]
	var st: Dictionary = b["st"]
	_put(d, st, "hull_wedge", 14, 0)
	# Cockpit moved forward of the quarters (9-10,0) so its walkable room shares a door with the
	# quarters/hangar/corridor network instead of being sealed in by armour and the nose wedge.
	_put(d, st, "cockpit", 11, 0, 0, true)
	# Engines and reactors.
	if tier >= 2:
		_put(d, st, "thruster_l", 0, -2, 0, true)
		_put(d, st, "thruster_m", 0, 0)
		_put(d, st, "thruster_m", 1, 0)
		_put(d, st, "reactor_l", 2, -2, 0, true)
		_put(d, st, "reactor_s", 2, 0)
		_put(d, st, "reactor_s", 3, 0)
	else:
		_put(d, st, "thruster_m", 0, 0, 0, true)
		_put(d, st, "thruster_m", 1, 0, 0, true)
		_put(d, st, "thruster_m", 0, -2)
		_put(d, st, "thruster_m", 1, -2)
		_put(d, st, "reactor_s", 2, 0)
		_put(d, st, "reactor_s", 3, 0)
		_put(d, st, "reactor_s", 2, -1)
		_put(d, st, "reactor_s", 3, -1)
	# Mothership facilities.
	if tier >= 2:
		_put(d, st, "hangar", 6, -1, 0, true)
		_put(d, st, "drone_bay", 5, -3, 0, true)
	_put(d, st, "quarters", 9, 0)
	if tier >= 2:
		_put(d, st, "sensor_l", 12, 0)
	else:
		_put(d, st, "sensor", 12, 0)
		_put(d, st, "sensor", 13, 0)
	if tier >= 2 and budget >= 10600:
		_put(d, st, "drone_factory", 8, -3)
	# Cooling and manoeuvring.
	_put(d, st, "gyro", 4, 0)
	_put(d, st, "radiator", 4, -3)
	_put(d, st, "radiator", 4, -1)
	_put(d, st, "radiator", 5, -4)
	# Extra radiator pairs cover worst-case generator + thruster + RCS heat (120 >= 118).
	_put(d, st, "radiator", 8, -4)
	_put(d, st, "radiator", 9, -4)
	# RCS coverage: centre pair plus three extra mirrored pairs (8 quads total) so lateral and
	# reverse thrust stay meaningful against the 84k main engines (17.6k = 21% of forward).
	_put(d, st, "rcs", 2, -3)
	_put(d, st, "rcs", 5, -1)
	_put(d, st, "rcs", 7, -3)
	_put(d, st, "rcs", 14, -1)
	_put(d, st, "cargo_s", 5, 0)
	_put(d, st, "cargo_s", 7, -4)
	_put(d, st, "fuel_tank", 12, -1)
	# Front armor.
	_put(d, st, "armor", 13, -1)
	_put(d, st, "armor", 13, -2)
	_put(d, st, "armor", 12, -2)
	# Flank guns facing forward.
	var primary := "wpn_pulse"
	if tier >= 2 and budget >= 11500:
		primary = "wpn_plasma"
	_put(d, st, primary, 10, -3)
	var secondary := "wpn_autocannon"
	if tier >= 2 and budget >= 12200:
		secondary = "wpn_railgun"
	if _put(d, st, secondary, 11, -3) < 0:
		_put(d, st, "wpn_autocannon", 11, -3)
	_put(d, st, "shield_s", 11, -1)
	# Optional: extra hold and armor.
	_put(d, st, "cargo_l", 9, -2)
	_put(d, st, "armor", 12, -3)
	return d

# --- station --------------------------------------------------------------------------------

static func _build_station(budget: int, tier: int, _rng: RandomNumberGenerator) -> ShipDesign:
	# Stations use st_* parts, which are all tier 3; the requested tier is recorded in meta.
	var full_profile: Array[int] = [2, 2, 3, 3, 3, 3, 3, 3, 3, 3, 1]
	var full_base := _outline(full_profile).size() * _value("hull")
	# Two st_core parts (the 2x2 core needs a mirrored pair) plus the outline hull.
	var core_delta := 2 * (_value("st_core") - 4 * _value("hull"))
	var use_full := budget >= full_base + core_delta
	var profile: Array[int] = full_profile
	if not use_full:
		profile = []
		profile.append(2)
		profile.append(2)
	var b := _begin(profile, "station", budget, tier)
	var d: ShipDesign = b["d"]
	var st: Dictionary = b["st"]
	st["ignore_tier"] = true
	# Core (a pair, flanking the centreline).
	_put(d, st, "st_core", 0, -2, 0, true)
	# Sensors along the centreline at the rear.
	_put(d, st, "sensor_l", 0, 0)
	if not use_full:
		return d
	# Services.
	_put(d, st, "st_hangar", 2, -1)
	_put(d, st, "st_market", 5, -1)
	_put(d, st, "st_missions", 2, -3)
	_put(d, st, "st_crew", 4, -3)
	_put(d, st, "st_bar", 8, -2)
	# Power.
	_put(d, st, "st_solar", 8, 0)
	_put(d, st, "st_reactor", 6, -3)
	# Docks and defensive turrets.
	_put(d, st, "st_dock", 10, -1)
	_put(d, st, "wpn_pulse", 10, 0)
	_put(d, st, "wpn_pulse", 8, -3)
	_put(d, st, "wpn_pulse", 9, -3)
	return d

# --- helpers --------------------------------------------------------------------------------

static func _has_def(d: ShipDesign, def_id: String) -> bool:
	for uid_v: Variant in d.parts:
		if str((d.parts[uid_v] as Dictionary).get("def", "")) == def_id:
			return true
	return false

# --- wreck ----------------------------------------------------------------------------------

static func _wreck_attempt(base: ShipDesign, frac: float, rng: RandomNumberGenerator, tier: int, seed_value: int) -> ShipDesign:
	var d := base.clone()
	for uid: int in d.core_uids():
		d.remove_part(uid)
	var cargo_uids: Array[int] = []
	var weapon_uids: Array[int] = []
	var others: Array[int] = []
	for uid_v: Variant in d.parts.keys():
		var uid: int = int(uid_v)
		var def_id := str((d.parts[uid] as Dictionary).get("def", ""))
		var pdef: Dictionary = DB.parts.get(def_id, {})
		if pdef.has("cargo"):
			cargo_uids.append(uid)
		elif pdef.has("weapon"):
			weapon_uids.append(uid)
		else:
			others.append(uid)
	if cargo_uids.is_empty() or weapon_uids.is_empty():
		return null
	var protected: Dictionary = {}
	var anchor_cargo: int = cargo_uids[rng.randi_range(0, cargo_uids.size() - 1)]
	protected[anchor_cargo] = true
	var wcount := mini(weapon_uids.size(), rng.randi_range(1, 2))
	for i in wcount:
		protected[weapon_uids[rng.randi_range(0, weapon_uids.size() - 1)]] = true
	var candidates: Array[int] = []
	for uid_v2: Variant in d.parts.keys():
		var uid2: int = int(uid_v2)
		if not protected.has(uid2):
			candidates.append(uid2)
	# Fisher-Yates shuffle with the seeded rng.
	for i in range(candidates.size() - 1, 0, -1):
		var j := rng.randi_range(0, i)
		var tmp := candidates[i]
		candidates[i] = candidates[j]
		candidates[j] = tmp
	var remove_n := clampi(int(round(float(candidates.size()) * frac)), 1, maxi(1, candidates.size() - 2))
	for i in remove_n:
		d.remove_part(candidates[i])
	# Keep the largest connected group that still holds cargo and a weapon; drop the rest.
	var groups: Array = d.connected_groups()
	var best: Array = []
	var best_score := -1
	for g_v: Variant in groups:
		var g: Array = g_v
		var has_cargo := false
		var has_weapon := false
		for u_v: Variant in g:
			var u: int = int(u_v)
			var def_id2 := str((d.parts[u] as Dictionary).get("def", ""))
			var pd: Dictionary = DB.parts.get(def_id2, {})
			if pd.has("cargo"):
				has_cargo = true
			if pd.has("weapon"):
				has_weapon = true
		var score := g.size() + (1000 if (has_cargo and has_weapon) else (100 if (has_cargo or has_weapon) else 0))
		if score > best_score:
			best_score = score
			best = g
	if best.is_empty():
		return null
	var keep: Dictionary = {}
	for u_v2: Variant in best:
		keep[int(u_v2)] = true
	for uid_v3: Variant in d.parts.keys():
		if not keep.has(int(uid_v3)):
			d.remove_part(int(uid_v3))
	# Verify the survivors still look like a wreck worth salvaging.
	var cargo_left := false
	var weapon_left := false
	for uid_v4: Variant in d.parts.keys():
		var def_id3 := str((d.parts[uid_v4] as Dictionary).get("def", ""))
		var pd2: Dictionary = DB.parts.get(def_id3, {})
		if pd2.has("cargo"):
			cargo_left = true
		if pd2.has("weapon"):
			weapon_left = true
	if not cargo_left or not weapon_left or d.part_count() < 4:
		return null
	if not d.core_uids().is_empty():
		return null
	# Trim the surviving chunk into a compact wreck around the protected cargo anchor: remove the
	# farthest non-protected parts one at a time while keeping one connected piece with cargo,
	# a weapon and >= 4 parts. Keeps wrecks from remaining nearly whole ships (and bounds their
	# footprint so a wreck spawned beside a station/player is a compact derelict).
	while (d.part_count() > WRECK_MAX_PARTS or d.bounds().size.x > WRECK_MAX_WIDTH) and d.parts.has(anchor_cargo):
		var ap: Dictionary = d.parts[anchor_cargo]
		var ac_v: Variant = ap.get("cell", Vector2i.ZERO)
		var ac: Vector2i = ac_v if ac_v is Vector2i else Vector2i.ZERO
		var anchor := Vector2(float(ac.x) + 0.5, float(ac.y) + 0.5)
		var order: Array[int] = []
		for uid_v5: Variant in d.parts.keys():
			var uid5: int = int(uid_v5)
			if not protected.has(uid5):
				order.append(uid5)
		order.sort_custom(func(a: int, b: int) -> bool:
			var pa: Dictionary = d.parts[a]
			var pb: Dictionary = d.parts[b]
			var ca_v: Variant = pa.get("cell", Vector2i.ZERO)
			var cb_v: Variant = pb.get("cell", Vector2i.ZERO)
			var ca: Vector2i = ca_v if ca_v is Vector2i else Vector2i.ZERO
			var cb: Vector2i = cb_v if cb_v is Vector2i else Vector2i.ZERO
			var da := anchor.distance_squared_to(Vector2(float(ca.x) + 0.5, float(ca.y) + 0.5))
			var db := anchor.distance_squared_to(Vector2(float(cb.x) + 0.5, float(cb.y) + 0.5))
			if absf(da - db) > 0.0001:
				return da > db
			return a < b)
		var trimmed := false
		for cand_uid: int in order:
			var trial := d.clone()
			trial.remove_part(cand_uid)
			if trial.part_count() < 4 or trial.connected_groups().size() != 1:
				continue
			var t_cargo := false
			var t_weapon := false
			for tu_v: Variant in trial.parts.keys():
				var tpd: Dictionary = DB.parts.get(str((trial.parts[int(tu_v)] as Dictionary).get("def", "")), {})
				if tpd.has("cargo"):
					t_cargo = true
				if tpd.has("weapon"):
					t_weapon = true
			if not t_cargo or not t_weapon:
				continue
			if not trial.core_uids().is_empty():
				continue
			d = trial
			trimmed = true
			break
		if not trimmed:
			break
	d.meta = {"role": "wreck", "tier": tier, "seed": seed_value}
	return d
