extends RefCounted
## ShipGenerator tests: 200 seeds per role and three tiers, validation, budget, symmetry, core,
## determinism, role features, all-direction mobile thrust coverage (computed from part defs, no
## fly-by-wire), power/heat health, interior reachability, call-site budgets and wreck generation.

const ROLES: Array[String] = ["fighter", "gunship", "drone", "hauler", "carrier", "station"]
const MOBILE_ROLES: Array[String] = ["fighter", "gunship", "drone", "hauler", "carrier"]
const TIERS: Array[int] = [1, 2, 3]
## Minimum budget that can physically fit core + RCS + solar + radiator (drone 126+36+38+54=254;
## other mobile cores 174+36+38+54=302). Only the 300-credit ship case falls below this.
const MIN_HEAT_BUDGET_DRONE := 254
const MIN_HEAT_BUDGET_SHIP := 302
const SEEDS := 200
const BUDGET_BASE: Dictionary = {
	"fighter": 2400,
	"gunship": 4900,
	"drone": 1400,
	"hauler": 4000,
	"carrier": 10000,
	"station": 17500,
}
const BUDGET_PER_TIER: Dictionary = {
	"fighter": 200,
	"gunship": 300,
	"drone": 200,
	"hauler": 200,
	"carrier": 500,
	"station": 500,
}

func _budget(role: String, tier: int) -> int:
	return int(BUDGET_BASE[role]) + int(BUDGET_PER_TIER[role]) * tier

func _cost(d: ShipDesign) -> int:
	var total := 0
	for uid_v: Variant in d.parts.keys():
		total += DB.part_value(str((d.parts[uid_v] as Dictionary).get("def", "")))
	return total

func _defs(d: ShipDesign) -> Array[String]:
	var out: Array[String] = []
	for uid_v: Variant in d.parts.keys():
		out.append(str((d.parts[uid_v] as Dictionary).get("def", "")))
	return out

func _has(d: ShipDesign, def_id: String) -> bool:
	for uid_v: Variant in d.parts.keys():
		if str((d.parts[uid_v] as Dictionary).get("def", "")) == def_id:
			return true
	return false

func _has_any(d: ShipDesign, ids: Array) -> bool:
	for id_v: Variant in ids:
		if _has(d, str(id_v)):
			return true
	return false

func _has_cat(d: ShipDesign, cat: String) -> bool:
	for uid_v: Variant in d.parts.keys():
		var def_id := str((d.parts[uid_v] as Dictionary).get("def", ""))
		if str(DB.parts.get(def_id, {}).get("cat", "")) == cat:
			return true
	return false

func _has_weapon(d: ShipDesign) -> bool:
	for uid_v: Variant in d.parts.keys():
		var def_id := str((d.parts[uid_v] as Dictionary).get("def", ""))
		if DB.parts.get(def_id, {}).has("weapon"):
			return true
	return false

func _symmetry_ok(d: ShipDesign) -> bool:
	var cell_def: Dictionary = {}
	for uid_v: Variant in d.parts.keys():
		var p: Dictionary = d.parts[uid_v]
		var def_id := str(p.get("def", ""))
		var cell_v: Variant = p.get("cell", Vector2i.ZERO)
		var cell: Vector2i = cell_v if cell_v is Vector2i else Vector2i.ZERO
		for c: Vector2i in d.footprint(def_id, cell, int(p.get("rot", 0))):
			cell_def[c] = def_id
	if cell_def.is_empty():
		return false
	for c_v: Variant in cell_def.keys():
		var c: Vector2i = c_v
		var m := Vector2i(c.x, -c.y)
		if not cell_def.has(m):
			return false
		if str(cell_def[m]) != str(cell_def[c]):
			return false
	var b := d.bounds()
	if b.size.y <= 0:
		return false
	if b.position.y != -(b.position.y + b.size.y - 1):
		return false
	return true

func _core_ok(role: String, d: ShipDesign) -> bool:
	var want_kind := "ship"
	var want_core := "pilot"
	if role == "drone":
		want_kind = "drone"
		want_core = "drone"
	elif role == "carrier":
		want_kind = "mothership"
	elif role == "station":
		want_kind = "station"
		want_core = "station"
	if d.kind != want_kind:
		return false
	var cores := d.core_uids()
	if cores.is_empty():
		return false
	for uid: int in cores:
		var def_id := str((d.parts[uid] as Dictionary).get("def", ""))
		if str(DB.parts.get(def_id, {}).get("core", "")) == want_core:
			return true
	return false

func _features_ok(role: String, tier: int, d: ShipDesign) -> bool:
	match role:
		"fighter":
			return _has(d, "cockpit") and _has_cat(d, "propulsion") and _has_cat(d, "weapons") and _has(d, "reactor_s") and _has(d, "sensor") and _has(d, "fuel_tank") and _has(d, "armor")
		"gunship":
			return _has(d, "cockpit") and _has_cat(d, "propulsion") and _has_any(d, ["wpn_pulse", "wpn_plasma"]) and _has(d, "wpn_missile") and _has(d, "reactor_s") and _has(d, "shield_s") and _has(d, "armor")
		"drone":
			return _has(d, "drone_core") and _has_cat(d, "propulsion") and _has_cat(d, "weapons") and _has(d, "reactor_s") and d.part_count() <= 24
		"hauler":
			return _has(d, "cockpit") and _has_cat(d, "cargo") and _has_weapon(d) and _has(d, "sensor") and _has(d, "armor")
		"carrier":
			if not (_has(d, "cockpit") and _has_weapon(d) and _has_any(d, ["sensor", "sensor_l"])):
				return false
			if tier >= 2:
				return _has(d, "hangar") and _has(d, "drone_bay") and _has(d, "sensor_l")
			return true
		"station":
			return _has(d, "st_core") and _has(d, "st_dock") and _has(d, "st_market") and _has(d, "st_missions") and _has_any(d, ["st_shipyard", "st_hangar"]) and _has(d, "st_crew") and _has(d, "st_bar") and _has_any(d, ["st_solar", "st_reactor"]) and _has_any(d, ["sensor", "sensor_l"]) and _has_weapon(d)
	return false

func run(t: TestCtx) -> void:
	await t.step(1)
	_test_roles(t)
	_test_low_budgets(t)
	_test_callsite_budgets(t)
	_test_station_and_wreck_roles(t)
	_test_wrecks(t)

# --- mobile thrust coverage helpers ----------------------------------------------------------

## Thrust on all four local axes computed directly from part defs (no fly-by-wire, no trusting
## ShipDesign.compute_stats blindly):
##   omni parts (RCS quads) push all four directions;
##   directional thrusters push rot 0 = forward, 1 = right, 2 = back, 3 = left.
func _thrust_from_parts(d: ShipDesign) -> Dictionary:
	var fwd := 0.0
	var back := 0.0
	var left := 0.0
	var right := 0.0
	for uid_v: Variant in d.parts.keys():
		var p: Dictionary = d.parts[uid_v]
		var def: Dictionary = DB.parts.get(str(p.get("def", "")), {})
		var thrust := float(def.get("thrust", 0.0))
		if thrust <= 0.0:
			continue
		if bool(def.get("omni", false)):
			fwd += thrust
			back += thrust
			left += thrust
			right += thrust
		else:
			match posmod(int(p.get("rot", 0)), 4):
				0:
					fwd += thrust
				1:
					right += thrust
				2:
					back += thrust
				3:
					left += thrust
	return {"fwd": fwd, "back": back, "left": left, "right": right}

## Counts omni/RCS quads in the top (cell.y < 0), bottom (cell.y > 0) and centreline (y == 0)
## rows. Mirrored placement must keep top == bottom (a lone top RCS fails).
func _omni_counts(d: ShipDesign) -> Vector3i:
	var top := 0
	var bottom := 0
	var mid := 0
	for uid_v: Variant in d.parts.keys():
		var p: Dictionary = d.parts[uid_v]
		var def: Dictionary = DB.parts.get(str(p.get("def", "")), {})
		if not bool(def.get("omni", false)):
			continue
		var cell_v: Variant = p.get("cell", Vector2i.ZERO)
		var cell: Vector2i = cell_v if cell_v is Vector2i else Vector2i.ZERO
		if cell.y < 0:
			top += 1
		elif cell.y > 0:
			bottom += 1
		else:
			mid += 1
	return Vector3i(top, bottom, mid)

func _worst_heat(d: ShipDesign) -> float:
	var worst := 0.0
	for uid_v: Variant in d.parts.keys():
		var p: Dictionary = d.parts[uid_v]
		var def: Dictionary = DB.parts.get(str(p.get("def", "")), {})
		if float(def.get("power", 0.0)) > 0.0:
			worst += float(def.get("heat", 0.0))
		if float(def.get("thrust", 0.0)) > 0.0:
			worst += float(def.get("heat", 0.0)) * (2.0 if bool(def.get("omni", false)) else 1.0)
	return worst

func _reachable_rooms(inter: ShipInterior, start_room: int) -> Dictionary:
	var reached: Dictionary = {}
	if inter == null or start_room < 0 or not inter.rooms.has(start_room):
		return reached
	var queue: Array[int] = [start_room]
	reached[start_room] = true
	var head := 0
	var adj: Dictionary = {}
	for dr_v: Variant in inter.doors:
		var dr: Door = dr_v as Door
		if dr.room_a < 0 or dr.room_b < 0:
			continue
		if not adj.has(dr.room_a):
			adj[dr.room_a] = []
		if not adj.has(dr.room_b):
			adj[dr.room_b] = []
		(adj[dr.room_a] as Array).append(dr.room_b)
		(adj[dr.room_b] as Array).append(dr.room_a)
	while head < queue.size():
		var cur: int = queue[head]
		head += 1
		for nb_v: Variant in (adj.get(cur, []) as Array):
			var nb: int = int(nb_v)
			if not reached.has(nb):
				reached[nb] = true
				queue.append(nb)
	return reached

## Empty string when the design's interior has walkable rooms, a walkable core room for ships
## (pilots) and every doored room reachable from it. Drones have a solid drone_core part in data,
## so they only need a walkable room (hull/cargo corridor).
func _interior_problem(role: String, d: ShipDesign) -> String:
	var v := Vessel.new()
	v.setup(d, {})
	var inter: ShipInterior = v.get_interior()
	if inter == null:
		v.free()
		return "no interior"
	if inter.rooms.size() <= 0:
		v.free()
		return "no walkable rooms"
	var core_uid := -1
	for uid_v: Variant in d.parts.keys():
		var p: Dictionary = d.parts[uid_v]
		var def: Dictionary = DB.parts.get(str(p.get("def", "")), {})
		var ck := str(def.get("core", ""))
		if (role == "drone" and ck == "drone") or (role != "drone" and ck == "pilot"):
			core_uid = int(uid_v)
			break
	if core_uid < 0:
		v.free()
		return "no core uid"
	var start_room := int(inter.part_room.get(core_uid, -1))
	if role != "drone":
		if start_room < 0 or not inter.rooms.has(start_room):
			v.free()
			return "core has no walkable room"
		var cr_v: Variant = inter.rooms.get(start_room, {})
		var cr: Dictionary = cr_v if cr_v is Dictionary else {}
		if not (cr.get("parts", []) as Array).has(core_uid):
			v.free()
			return "core room missing core part"
	else:
		if start_room < 0 or not inter.rooms.has(start_room):
			start_room = -1
			# Drone core is solid (not a room); prefer the walkable room touching a cell adjacent
			# to the core, otherwise any walkable room (compact cargo corridor).
			var core_p: Dictionary = d.parts.get(core_uid, {})
			var core_cell_v: Variant = core_p.get("cell", Vector2i.ZERO)
			var core_cell: Vector2i = core_cell_v if core_cell_v is Vector2i else Vector2i.ZERO
			for dv: Vector2i in [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]:
				var nb_uid := d.part_at(core_cell + dv)
				if nb_uid == 0:
					continue
				var nb_room := int(inter.part_room.get(nb_uid, -1))
				if nb_room >= 0 and inter.rooms.has(nb_room):
					start_room = nb_room
					break
			if start_room < 0:
				for rid_v: Variant in inter.rooms.keys():
					start_room = int(rid_v)
					break
	if start_room < 0:
		v.free()
		return "no start room"
	var reached := _reachable_rooms(inter, start_room)
	for rid_v2: Variant in inter.rooms.keys():
		var rid := int(rid_v2)
		if reached.has(rid):
			continue
		var has_door := false
		for dr_v2: Variant in inter.doors:
			var dr2: Door = dr_v2 as Door
			if (dr2.room_a == rid or dr2.room_b == rid) and dr2.room_a >= 0 and dr2.room_b >= 0:
				has_door = true
				break
		if has_door:
			v.free()
			return "doored room %d unreachable from room %d" % [rid, start_room]
	v.free()
	return ""

## Full mobile-design contract. Returns "" when the design is valid, within budget/tier/part
## limits, symmetric with balanced RCS, has real thrust on all four axes (with useful reverse/
## lateral authority), positive resting power, thermal hardware when the budget can afford it,
## centred mass and (optionally) a reachable interior.
func _mobile_problem(role: String, d: ShipDesign, budget: int, tier: int, check_interior: bool) -> String:
	if d == null or d.parts.is_empty():
		return "null/empty design"
	if _cost(d) > budget:
		return "cost %d > budget %d" % [_cost(d), budget]
	var val := d.validate()
	if not bool(val.get("ok", false)):
		return "validate errors %s" % str(val.get("errors", []))
	var warns: Array = val.get("warnings", [])
	if not warns.is_empty():
		return "validate warnings %s" % str(warns)
	if not _core_ok(role, d):
		return "core/kind wrong"
	if not _symmetry_ok(d):
		return "symmetry broken"
	for def_id: String in _defs(d):
		if int(DB.parts.get(def_id, {}).get("tier", 1)) > tier:
			return "tier leak %s" % def_id
	var th := _thrust_from_parts(d)
	var fwd := float(th["fwd"])
	var back := float(th["back"])
	var left := float(th["left"])
	var right := float(th["right"])
	if fwd <= 0.0 or back <= 0.0 or left <= 0.0 or right <= 0.0:
		return "missing direction thrust f/b/l/r=%.0f/%.0f/%.0f/%.0f" % [fwd, back, left, right]
	var weakest := minf(minf(back, left), right)
	if weakest < 2000.0:
		return "weak reverse/lateral thrust %.0f" % weakest
	if weakest < fwd * 0.08:
		return "reverse/lateral ratio too low (%.0f vs fwd %.0f)" % [weakest, fwd]
	var st := d.compute_stats()
	if absf(float(st.get("thrust_fwd", 0.0)) - fwd) > 0.01 \
			or absf(float(st.get("thrust_back", 0.0)) - back) > 0.01 \
			or absf(float(st.get("thrust_left", 0.0)) - left) > 0.01 \
			or absf(float(st.get("thrust_right", 0.0)) - right) > 0.01:
		return "compute_stats thrust disagrees with part defs"
	var omni := _omni_counts(d)
	if omni.x + omni.y + omni.z < 1:
		return "no RCS/omni all-direction part"
	if omni.x != omni.y:
		return "RCS top/bottom unbalanced top=%d bottom=%d" % [omni.x, omni.y]
	if d.kind == "drone" and d.part_count() > 24:
		return "drone has %d parts (>24)" % d.part_count()
	if role == "drone" and d.core_uids().size() != 1:
		return "drone must have exactly one core (has %d)" % d.core_uids().size()
	if role != "drone" and d.core_uids().size() != 1:
		return "ship must have one core (has %d)" % d.core_uids().size()
	var gen := float(st.get("power_gen", 0.0))
	var draw := float(st.get("power_draw", 0.0))
	if gen <= 0.0:
		return "no power generation"
	if gen <= draw:
		return "resting power deficit gen=%.1f draw=%.1f" % [gen, draw]
	var mass := float(st.get("mass", 0.0))
	if not is_finite(mass) or mass <= 0.0:
		return "bad mass %.2f" % mass
	var min_heat := MIN_HEAT_BUDGET_DRONE if role == "drone" else MIN_HEAT_BUDGET_SHIP
	if budget >= min_heat:
		var hc := float(st.get("heat_cap", 0.0))
		var hd := float(st.get("heat_diss", 0.0))
		if hc <= 0.0 or hd <= 0.0:
			return "missing thermal hardware (cap=%.0f diss=%.0f)" % [hc, hd]
		var worst := _worst_heat(d)
		if hd + 0.001 < worst:
			return "heat dissipation %.1f < worst-case heat %.1f" % [hd, worst]
	var com_v: Variant = st.get("com", Vector2.ZERO)
	var com: Vector2 = com_v if com_v is Vector2 else Vector2.ZERO
	if absf(com.y - C.PART * 0.5) > 0.51:
		return "off-centre COM y=%.2f" % com.y
	if check_interior:
		var issue := _interior_problem(role, d)
		if issue != "":
			return issue
	return ""

func _test_low_budgets(t: TestCtx) -> void:
	for role: String in MOBILE_ROLES:
		for budget: int in [300, 500, 800, 1200, 1600]:
			for tier: int in TIERS:
				var d := ShipGenerator.generate(role, budget, 77 + tier, tier)
				var tag := "%s b%d t%d" % [role, budget, tier]
				t.ok(bool(d.validate().get("ok", false)), tag + " low budget validates")
				t.ok(_cost(d) <= budget, tag + " low budget respected (%d <= %d)" % [_cost(d), budget])
				t.ok(_symmetry_ok(d), tag + " low budget symmetric")
				t.ok(_core_ok(role, d), tag + " low budget right core/kind")
				var prob := _mobile_problem(role, d, budget, tier, true)
				t.eq(prob, "", tag + " low budget all-direction mobile + interior " + prob)

func _test_roles(t: TestCtx) -> void:
	for role: String in ROLES:
		for tier: int in TIERS:
			var budget := _budget(role, tier)
			var ok_validate := 0
			var ok_budget := 0
			var ok_sym := 0
			var ok_core := 0
			var ok_tier := 0
			var ok_feat := 0
			var ok_det := 0
			var ok_mobile := 0
			var bad_example := ""
			var bad_mobile := ""
			for s in SEEDS:
				var seed_value := s * 7919 + 13
				var d := ShipGenerator.generate(role, budget, seed_value, tier)
				var v := d.validate()
				if bool(v.get("ok", false)):
					ok_validate += 1
				elif bad_example == "":
					bad_example = "validate %s" % str(v.get("errors", []))
				if _cost(d) <= budget:
					ok_budget += 1
				elif bad_example == "":
					bad_example = "budget %d > %d" % [_cost(d), budget]
				if _symmetry_ok(d):
					ok_sym += 1
				elif bad_example == "":
					bad_example = "symmetry"
				if _core_ok(role, d):
					ok_core += 1
				elif bad_example == "":
					bad_example = "core kind=%s cores=%s" % [d.kind, str(d.core_uids())]
				var tier_ok := true
				for def_id: String in _defs(d):
					var part_tier := int(DB.parts.get(def_id, {}).get("tier", 1))
					if role == "station":
						# Every st_* part is tier 3 by data design, so stations always use tier-3
						# station parts regardless of the requested tier (meta records the tier).
						if part_tier > 3:
							tier_ok = false
							break
						continue
					if part_tier > tier:
						tier_ok = false
						break
				if tier_ok:
					ok_tier += 1
				elif bad_example == "":
					bad_example = "tier"
				if _features_ok(role, tier, d):
					ok_feat += 1
				elif bad_example == "":
					bad_example = "features"
				if role != "station":
					var mprob := _mobile_problem(role, d, budget, tier, false)
					if mprob == "":
						ok_mobile += 1
					elif bad_mobile == "":
						bad_mobile = mprob
				# Determinism: the same arguments must give the exact same ship.
				if s < 40 or s == SEEDS - 1:
					var d2 := ShipGenerator.generate(role, budget, seed_value, tier)
					if d2.to_blueprint() == d.to_blueprint():
						ok_det += 1
					elif bad_example == "":
						bad_example = "determinism"
			var tag := "%s t%d b%d" % [role, tier, budget]
			t.eq(ok_validate, SEEDS, tag + " validates " + bad_example)
			t.eq(ok_budget, SEEDS, tag + " within budget")
			t.eq(ok_sym, SEEDS, tag + " symmetric left/right")
			t.eq(ok_core, SEEDS, tag + " right core and kind")
			t.eq(ok_tier, SEEDS, tag + " respects part tiers")
			t.eq(ok_feat, SEEDS, tag + " role features " + bad_example)
			if role != "station":
				t.eq(ok_mobile, SEEDS, tag + " all-direction mobile coverage " + bad_mobile)
			t.eq(ok_det, 41, tag + " deterministic")
			t.eq(d_dummy_kind(role), ShipGenerator.generate(role, budget, 4242, tier).kind, tag + " kind stable")
			# Names and paint.
			var sample := ShipGenerator.generate(role, budget, 4242, tier)
			t.ok(sample.name != "" and sample.name.length() >= 3, tag + " gets a name")
			t.ok(sample.paint >= 0 and sample.paint <= 6, tag + " paint is a team colour index")
			t.eq(str(sample.meta.get("role", "")), role, tag + " meta role")
			if role != "station":
				var sample_prob := _mobile_problem(role, sample, budget, tier, true)
				t.eq(sample_prob, "", tag + " sample interior + mobile " + sample_prob)

## Exact budgets generated by FleetDirector (data/fleet.json), AIDirector waves, MissionManager
## and the default suite budgets, across all mobile roles/tiers and several seeds.
func _test_callsite_budgets(t: TestCtx) -> void:
	var cases: Array = []
	for role: String in MOBILE_ROLES:
		for tier: int in TIERS:
			cases.append([role, _budget(role, tier), tier])
	# FleetDirector / fleet.json: carriers are tier >= 2, escorts + launched drones per tier.
	cases.append_array([
		["carrier", 14500, 2], ["carrier", 17500, 2], ["carrier", 21000, 3],
		["fighter", 2800, 1], ["fighter", 3400, 2], ["fighter", 4200, 3],
		["gunship", 4600, 1], ["gunship", 5800, 2], ["gunship", 7200, 3],
		["drone", 1200, 1], ["drone", 1450, 2], ["drone", 1800, 3],
	])
	# AIDirector spawn_wave: min/mid/max budgets per strength tier.
	cases.append_array([
		["fighter", 2720, 1], ["fighter", 3200, 1], ["fighter", 3520, 2], ["fighter", 3880, 2], ["fighter", 4200, 3], ["fighter", 4680, 3],
		["gunship", 5650, 1], ["gunship", 5950, 1], ["gunship", 6400, 2], ["gunship", 6850, 2], ["gunship", 7300, 3], ["gunship", 7900, 3],
		["drone", 1360, 1], ["drone", 1600, 1], ["drone", 1760, 2], ["drone", 1940, 2], ["drone", 2100, 3], ["drone", 2340, 3],
		# AIDirector neutral hauler traffic (4000 + rng 0..900, tier 1).
		["hauler", 4000, 1], ["hauler", 4450, 1], ["hauler", 4900, 1],
	])
	# MissionManager: bounty fighters (900 + level*250, tier clamp level 1..3) and escort haulers
	# (1400 + level*300, tier 1).
	cases.append_array([
		["fighter", 1150, 1], ["fighter", 1400, 2], ["fighter", 1650, 3],
		["hauler", 1700, 1], ["hauler", 2000, 1], ["hauler", 2300, 1],
	])
	for c_v: Variant in cases:
		var c: Array = c_v
		var role := str(c[0])
		var budget := int(c[1])
		var tier := int(c[2])
		var tag := "caller %s t%d b%d" % [role, tier, budget]
		var ok_count := 0
		var first_prob := ""
		for s in 3:
			var seed_value := 1000 + s * 7919
			var d := ShipGenerator.generate(role, budget, seed_value, tier)
			var prob := _mobile_problem(role, d, budget, tier, true)
			if prob == "":
				ok_count += 1
			elif first_prob == "":
				first_prob = prob
		t.eq(ok_count, 3, tag + " mobile + interior " + first_prob)

func _test_station_and_wreck_roles(t: TestCtx) -> void:
	# Station role is exempt from the mobile thrust requirement: it is a stationary structure.
	for tier: int in TIERS:
		var budget := _budget("station", tier)
		var st := ShipGenerator.generate("station", budget, 4242, tier)
		var val := st.validate()
		t.ok(bool(val.get("ok", false)) and (val.get("warnings", []) as Array).is_empty(), "station t%d validates without warnings" % tier)
		t.ok(_cost(st) <= budget, "station t%d within budget" % tier)
		var stats := st.compute_stats()
		t.ok(float(stats.get("thrust_fwd", 0.0)) <= 0.0 and float(stats.get("thrust_back", 0.0)) <= 0.0
			and float(stats.get("thrust_left", 0.0)) <= 0.0 and float(stats.get("thrust_right", 0.0)) <= 0.0,
			"station t%d is stationary (no thrust required)" % tier)
		t.ok(not _has_any(st, ["rcs", "thruster_s", "thruster_m", "thruster_l"]), "station t%d carries no mobile thrusters" % tier)
	# A generated wreck is intentionally dead: invalid and core-less.
	var wreck := ShipGenerator.generate_wreck(7, 1)
	t.ok(not bool(wreck.validate().get("ok", false)), "wreck validates as invalid")
	t.ok(wreck.core_uids().is_empty(), "wreck has no core")
	t.eq(wreck.meta.get("role", ""), "wreck", "wreck meta role")

func d_dummy_kind(role: String) -> String:
	match role:
		"drone":
			return "drone"
		"carrier":
			return "mothership"
		"station":
			return "station"
	return "ship"

func _test_wrecks(t: TestCtx) -> void:
	for tier: int in TIERS:
		var ok_core := 0
		var ok_cargo := 0
		var ok_weapon := 0
		var ok_connected := 0
		var ok_det := 0
		var ok_derelict := 0
		var ok_size := 0
		var total := 0
		for s in 12:
			var seed_value := s * 101 + 7
			var d := ShipGenerator.generate_wreck(seed_value, tier)
			total += 1
			if d.core_uids().is_empty():
				ok_core += 1
			if _has_cat(d, "cargo"):
				ok_cargo += 1
			if _has_weapon(d):
				ok_weapon += 1
			if d.connected_groups().size() == 1:
				ok_connected += 1
			if d.part_count() >= 4 and d.part_count() < 80:
				ok_size += 1
			var d2 := ShipGenerator.generate_wreck(seed_value, tier)
			if d2.to_blueprint() == d.to_blueprint():
				ok_det += 1
			# A wreck is a derelict when spawned as a vessel.
			var v := Vessel.new()
			v.setup(d, {"team": C.TEAM_PIRATE, "derelict": true})
			if v.is_derelict and v.design != null and v.design.core_uids().is_empty():
				ok_derelict += 1
			v.free()
		t.eq(ok_core, total, "wreck t%d has no core" % tier)
		t.eq(ok_cargo, total, "wreck t%d keeps cargo bays" % tier)
		t.eq(ok_weapon, total, "wreck t%d keeps weapons" % tier)
		t.eq(ok_connected, total, "wreck t%d is one connected piece" % tier)
		t.eq(ok_size, total, "wreck t%d is a sensible size" % tier)
		t.eq(ok_det, total, "wreck t%d deterministic" % tier)
		t.eq(ok_derelict, total, "wreck t%d spawns derelict" % tier)
	# Unknown role falls back to a valid ship.
	var fallback := ShipGenerator.generate("not_a_role", 2600, 9, 1)
	t.ok(bool(fallback.validate().get("ok", false)) and fallback.kind == "ship", "unknown role falls back to a valid ship")
