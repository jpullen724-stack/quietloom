extends RefCounted
## ShipDesign tests: editing, geometry, validation, stats, serialisation, blueprints, examples.

func run(t: TestCtx) -> void:
	_test_editing(t)
	_test_groups(t)
	_test_validate(t)
	_test_stats(t)
	_test_roundtrip(t)
	_test_garbage(t)
	_test_blueprints(t)
	_test_examples(t)
	_test_mobile_defaults(t)
	_test_clone_extract(t)
	_test_large(t)

func _blank() -> ShipDesign:
	var d := ShipDesign.new()
	d.name = "Test"
	return d

func _test_editing(t: TestCtx) -> void:
	var d := _blank()
	t.eq(d.part_count(), 0, "new design is empty")
	t.eq(d.bounds(), Rect2i(0, 0, 0, 0), "empty bounds")
	t.eq(d.part_at(Vector2i(0, 0)), 0, "empty cell has uid 0")
	t.ok(d.get_part(99).is_empty(), "get_part unknown is empty")

	# Multi-cell part and rotation swap of footprint.
	t.eq(d.footprint("hull", Vector2i.ZERO, 0), [Vector2i(0, 0)], "1x1 footprint")
	t.eq(d.footprint("thruster_l", Vector2i(2, 3), 0), [Vector2i(2, 3), Vector2i(3, 3), Vector2i(2, 4), Vector2i(3, 4)], "2x2 footprint")
	var fuel_cells: Array[Vector2i] = d.footprint("fuel_tank_l", Vector2i(0, 0), 0) # [2,1]
	t.eq(fuel_cells, [Vector2i(0, 0), Vector2i(1, 0)], "fuel tank rot 0 is [2,1]")
	t.eq(d.footprint("fuel_tank_l", Vector2i(0, 0), 1), [Vector2i(0, 0), Vector2i(0, 1)], "fuel tank rot 1 is [1,2]")
	t.ok(d.footprint("no_such_part", Vector2i.ZERO, 0).is_empty(), "unknown def footprint empty")

	var a := d.add_part("hull", Vector2i(0, 0))
	t.gt(float(a), 0.0, "add hull returns uid")
	t.eq(d.add_part("nope", Vector2i(5, 5)), -1, "unknown def rejected")
	var f := d.add_part("fuel_tank_l", Vector2i(1, 0), 1) # covers [1,0],[1,1]
	t.gt(float(f), 0.0, "add rotated multi-cell part")
	t.eq(d.part_at(Vector2i(1, 1)), f, "rotated cell maps to part")
	t.eq(d.part_at(Vector2i(2, 1)), 0, "unoccupied cell is 0")
	t.eq(d.part_cells(f), [Vector2i(1, 0), Vector2i(1, 1)], "part_cells matches rotated footprint")
	t.eq(d.add_part("hull", Vector2i(1, 1)), -1, "overlapping add rejected")
	t.eq(d.part_count(), 2, "count after adds")
	t.eq(d.bounds(), Rect2i(0, 0, 2, 2), "bounds cover both parts")

	# move: overlap rejected, own old cells allowed, rotation changes footprint.
	t.eq(d.move_part(f, Vector2i(0, 0), 0), false, "move onto other part rejected")
	t.ok(d.move_part(f, Vector2i(1, 0), 0), "rotation onto own old cells allowed")
	t.eq(d.part_at(Vector2i(1, 1)), 0, "old cell freed after move")
	t.eq(d.part_at(Vector2i(2, 0)), f, "new footprint cell indexed")
	t.eq(d.part_cells(f), [Vector2i(1, 0), Vector2i(2, 0)], "moved part cells")
	t.ok(not d.move_part(999, Vector2i.ZERO, 0), "move unknown uid fails")

	# remove
	t.ok(d.remove_part(f), "remove part")
	t.eq(d.part_at(Vector2i(1, 0)), 0, "removed cells freed")
	t.ok(not d.remove_part(f), "double remove fails")
	t.eq(d.part_count(), 1, "count after remove")

	# core_uids
	var d2 := _blank()
	var c1 := d2.add_part("cockpit", Vector2i(0, 0))
	var c2 := d2.add_part("drone_core", Vector2i(2, 0)) # not adjacent, fine for listing
	var c3 := d2.add_part("hull", Vector2i(1, 0))
	t.eq(d2.core_uids(), [c1, c2], "core_uids lists cockpits and drone cores")

	# 6000 part cap
	var big := _blank()
	for y in 60:
		for x in 100:
			var u := big.add_part("hull", Vector2i(x, y))
			if u < 0:
				t.ok(false, "failed to add part %d,%d" % [x, y])
				return
	t.eq(big.part_count(), 6000, "6000 parts fit")
	t.eq(big.add_part("hull", Vector2i(100, 0)), -1, "6001st part rejected")

func _test_groups(t: TestCtx) -> void:
	var d := _blank()
	# Two 3-cell lobes joined by a bridge at (2,0)? Layout:
	# (0,0)(1,0)(2,0)(3,0) row 0, plus (0,1) and (4,1) attached, isolated piece at (7,7).
	var u0 := d.add_part("hull", Vector2i(0, 0))
	var u1 := d.add_part("hull", Vector2i(1, 0))
	var u2 := d.add_part("hull", Vector2i(2, 0))
	var u3 := d.add_part("hull", Vector2i(3, 0))
	var u4 := d.add_part("hull", Vector2i(0, 1))
	var u5 := d.add_part("hull", Vector2i(3, 1))
	var u6 := d.add_part("hull", Vector2i(7, 7))
	var groups := d.connected_groups()
	t.eq(groups.size(), 2, "two connected groups")
	var g_main: Array = groups[0]
	var g_iso: Array = groups[1]
	t.eq(g_main.size(), 6, "main group has 6 parts")
	t.eq(g_iso, [u6], "isolated part is its own group")
	for u: int in [u0, u1, u2, u3, u4, u5]:
		t.ok(g_main.has(u), "main group contains uid %d" % u)
	# Diagonal is not a connection.
	var d2 := _blank()
	d2.add_part("hull", Vector2i(0, 0))
	d2.add_part("hull", Vector2i(1, 1))
	t.eq(d2.connected_groups().size(), 2, "diagonal parts are not connected")
	# Multi-cell parts connect across their footprint.
	var d3 := _blank()
	var m1 := d3.add_part("thruster_l", Vector2i(0, 0))
	var m2 := d3.add_part("hull", Vector2i(2, 1))
	t.eq(d3.connected_groups().size(), 1, "multi-cell part connects via any footprint cell")
	t.eq(d3.connected_groups()[0].size(), 2, "group of two multi-cell parts")
	t.ok(m1 != m2, "distinct uids")

func _test_validate(t: TestCtx) -> void:
	# Valid starter-ish design with no warnings.
	var okd := _blank()
	okd.kind = "ship"
	okd.add_part("cockpit", Vector2i(0, 0))
	okd.add_part("hull", Vector2i(1, 0))
	okd.add_part("thruster_m", Vector2i(2, 0))
	okd.add_part("reactor_s", Vector2i(0, 1))
	okd.add_part("fuel_tank", Vector2i(1, 1))
	var v := okd.validate()
	t.ok(v.ok, "valid ship passes: %s" % str(v.errors))
	t.eq((v.errors as Array).size(), 0, "no errors")
	t.eq((v.warnings as Array).size(), 0, "no warnings: %s" % str(v.warnings))

	# No core: ship with only hull.
	var no_core := _blank()
	no_core.add_part("hull", Vector2i(0, 0))
	no_core.add_part("thruster_m", Vector2i(1, 0))
	no_core.add_part("reactor_s", Vector2i(2, 0))
	v = no_core.validate()
	t.ok(not v.ok, "ship without core fails")
	t.ok(_has_msg(v.errors, "core"), "error mentions missing core")
	t.ok(_has_msg(v.errors, "(0,0)"), "error names part cell")

	# Wrong core kind: drone design with pilot cockpit.
	var wrong := _blank()
	wrong.kind = "drone"
	wrong.add_part("cockpit", Vector2i(0, 0))
	wrong.add_part("hull", Vector2i(1, 0))
	wrong.add_part("thruster_s", Vector2i(2, 0))
	wrong.add_part("reactor_s", Vector2i(0, 1))
	v = wrong.validate()
	t.ok(not v.ok, "drone needs drone core, not pilot core")
	t.ok(_has_msg(v.errors, "drone"), "drone core error")
	wrong.kind = "station"
	v = wrong.validate()
	t.ok(not v.ok, "station needs station core")
	wrong.kind = "mothership"
	v = wrong.validate()
	# mothership with cockpit satisfies pilot requirement
	t.ok(v.ok, "mothership with cockpit passes core check")

	# Disconnected part.
	var disc := _blank()
	disc.add_part("cockpit", Vector2i(0, 0))
	disc.add_part("hull", Vector2i(1, 0))
	disc.add_part("thruster_m", Vector2i(2, 0))
	disc.add_part("reactor_s", Vector2i(0, 1))
	disc.add_part("hull", Vector2i(6, 6))
	v = disc.validate()
	t.ok(not v.ok, "disconnected part fails")
	t.ok(_has_msg(v.errors, "not connected"), "disconnected error")
	t.ok(_has_msg(v.errors, "(6,6)"), "disconnected error names cell")

	# Unknown def injected directly.
	var unk := _blank()
	unk.add_part("cockpit", Vector2i(0, 0))
	unk.parts[9999] = {"def": "ghost_part", "cell": Vector2i(4, 4), "rot": 0, "key": "", "toggle": false, "channel": "", "mods": [], "paint": 0, "custom": {}}
	v = unk.validate()
	t.ok(not v.ok, "unknown def fails")
	t.ok(_has_msg(v.errors, "ghost_part"), "unknown def named")
	t.ok(_has_msg(v.errors, "(4,4)"), "unknown def cell named")

	# Drone over 24 parts.
	var drone := _blank()
	drone.kind = "drone"
	drone.add_part("drone_core", Vector2i(0, 0))
	for i in 24:
		drone.add_part("hull", Vector2i(i + 1, 0))
	v = drone.validate()
	t.ok(not v.ok, "drone with 25 parts fails")
	t.ok(_has_msg(v.errors, "24"), "drone limit mentioned")
	drone.remove_part(drone.part_at(Vector2i(24, 0)))
	v = drone.validate()
	t.ok(v.ok, "drone with 24 parts passes")

	# Warnings: no thruster, no power, drive without fuel, unknown mod.
	var warn := _blank()
	warn.add_part("cockpit", Vector2i(0, 0))
	var wuid := warn.add_part("wpn_pulse", Vector2i(1, 0))
	warn.add_part("cruise_drive", Vector2i(2, 0)) # 2x2 at (2,0..1)
	warn.parts[wuid]["mods"] = [{"id": "does_not_exist", "n": 1}]
	v = warn.validate()
	t.ok(v.ok, "warnings do not fail validation")
	t.ok(_has_msg(v.warnings, "thruster"), "warns no thruster")
	t.ok(_has_msg(v.warnings, "power"), "warns no power source")
	t.ok(_has_msg(v.warnings, "fuel"), "warns drive without fuel tank")
	t.ok(_has_msg(v.warnings, "does_not_exist"), "warns unknown mod")
	t.ok(_has_msg(v.warnings, "(1,0)"), "warning names weapon cell")

	# Stations do not get the no-thruster warning.
	var st := _blank()
	st.kind = "station"
	st.add_part("st_core", Vector2i(0, 0))
	v = st.validate()
	t.ok(v.ok, "station with core passes")
	t.ok(not _has_msg(v.warnings, "thruster"), "station has no thruster warning")
	t.ok(_has_msg(v.warnings, "power") == false, "station core is a power source")

	# > 5000 parts warning.
	var many := _blank()
	many.add_part("cockpit", Vector2i(0, 0))
	for x in range(1, 5001):
		many.add_part("hull", Vector2i(x, 0))
	v = many.validate()
	t.ok(v.ok, "5001 part design still ok")
	t.ok(_has_msg(v.warnings, "5000"), "warns over 5000 parts")

func _has_msg(arr: Variant, needle: String) -> bool:
	if not (arr is Array):
		return false
	for m_v: Variant in (arr as Array):
		if str(m_v).to_lower().contains(needle.to_lower()):
			return true
	return false

func _test_stats(t: TestCtx) -> void:
	var d := _blank()
	d.name = "Hand Computed"
	d.add_part("cockpit", Vector2i(0, 0))
	d.add_part("hull", Vector2i(1, 0))
	d.add_part("hull", Vector2i(2, 0))
	d.add_part("thruster_m", Vector2i(3, 0), 0)
	d.add_part("thruster_m", Vector2i(3, 1), 2)
	d.add_part("rcs", Vector2i(2, 1), 0)
	d.add_part("reactor_s", Vector2i(0, 1))
	d.add_part("battery", Vector2i(1, 1))
	var s := d.compute_stats()
	var want_keys := ["mass", "com", "inertia", "thrust_fwd", "thrust_back", "thrust_left", "thrust_right",
		"torque", "power_gen", "power_draw", "battery", "fuel_cap", "heat_cap", "heat_diss",
		"shield_cap", "shield_regen", "cargo_cap", "sensor_range", "hp_total", "part_count", "cost",
		"weapons", "dps", "accel_fwd", "turn_accel"]
	t.eq(s.size(), want_keys.size(), "stats has exactly the contract keys (count)")
	for k: String in want_keys:
		t.ok(s.has(k), "stats has key " + k)
	# Hand-computed values (see masses/centres in the test notes above).
	var exp_mass := 45.0
	var exp_com := Vector2(2928.0 / 45.0, 1456.0 / 45.0)
	var exp_inertia := 322048.0 - 45.0 * exp_com.length_squared() + 45.0 * (2.0 * 1024.0 / 12.0)
	t.approx(float(s["mass"]), exp_mass, 1e-6, "mass")
	t.approx((s["com"] as Vector2).x, exp_com.x, 1e-4, "com.x")
	t.approx((s["com"] as Vector2).y, exp_com.y, 1e-4, "com.y")
	t.approx(float(s["inertia"]), exp_inertia, 1e-2, "inertia")
	t.approx(float(s["inertia"]), 92103.111, 1.0, "inertia hard-coded value")
	t.approx(float(s["thrust_fwd"]), 10200.0, 1e-6, "thrust_fwd includes omni")
	t.approx(float(s["thrust_back"]), 8000.0 + 2200.0, 1e-6, "thrust_back includes omni")
	t.approx(float(s["thrust_left"]), 2200.0, 1e-6, "thrust_left is omni only")
	t.approx(float(s["thrust_right"]), 2200.0, 1e-6, "thrust_right is omni only")
	t.approx(float(s["torque"]), 2500000.0, 1e-6, "torque sum")
	t.approx(float(s["power_gen"]), 40.0, 1e-6, "power_gen")
	t.approx(float(s["power_draw"]), 45.0, 1e-6, "power_draw")
	t.approx(float(s["battery"]), 200.0, 1e-6, "battery")
	t.approx(float(s["fuel_cap"]), 0.0, 1e-6, "fuel_cap zero present")
	t.approx(float(s["heat_cap"]), 0.0, 1e-6, "heat_cap zero present")
	t.approx(float(s["heat_diss"]), 0.0, 1e-6, "heat_diss zero present")
	t.approx(float(s["shield_cap"]), 0.0, 1e-6, "shield_cap zero present")
	t.approx(float(s["shield_regen"]), 0.0, 1e-6, "shield_regen zero present")
	t.approx(float(s["cargo_cap"]), 0.0, 1e-6, "cargo_cap zero present")
	t.approx(float(s["sensor_range"]), 0.0, 1e-6, "sensor_range zero present")
	t.approx(float(s["hp_total"]), 490.0, 1e-6, "hp_total")
	t.eq(int(s["part_count"]), 8, "part_count")
	var cost: Dictionary = s["cost"]
	t.eq(int(cost.get("ferrite_plate", 0)), 35, "cost ferrite_plate")
	t.eq(int(cost.get("glass", 0)), 4, "cost glass")
	t.eq(int(cost.get("circuits", 0)), 7, "cost circuits")
	t.eq(int(cost.get("copper_wire", 0)), 20, "cost copper_wire")
	t.eq((s["weapons"] as Array).size(), 0, "no weapons")
	t.approx(float(s["dps"]), 0.0, 1e-6, "dps zero")
	t.approx(float(s["accel_fwd"]), 10200.0 / 45.0, 1e-4, "accel_fwd")
	t.approx(float(s["turn_accel"]), 2500000.0 * ShipDesign.torque_scale_for(45.0) / exp_inertia, 1e-4, "turn_accel")

	# Weapons, shield, sensor max, cargo, fuel, heat, rotation-aware footprint centre.
	var d2 := _blank()
	d2.add_part("cockpit", Vector2i(0, 0))
	var w1 := d2.add_part("wpn_pulse", Vector2i(1, 0), 0)
	var w2 := d2.add_part("wpn_scatter", Vector2i(2, 0), 0)
	d2.add_part("sensor", Vector2i(3, 0), 0)
	d2.add_part("sensor_l", Vector2i(4, 0), 0) # 2x1 at rot0 -> covers (4,0),(5,0)
	d2.add_part("shield_s", Vector2i(0, 1), 0)
	d2.add_part("cargo_s", Vector2i(1, 1), 0)
	d2.add_part("fuel_tank_l", Vector2i(2, 1), 1) # rotated -> 1x2 at (2,1),(2,2)
	d2.add_part("radiator", Vector2i(0, 2), 0)
	var s2 := d2.compute_stats()
	t.eq(s2["weapons"], [w1, w2], "weapons lists uids in order")
	t.approx(float(s2["dps"]), 9.0 * 5.0 * 1.0 + 8.0 * 1.3 * 7.0, 1e-5, "dps estimate")
	t.approx(float(s2["sensor_range"]), 3500.0, 1e-6, "sensor_range is max")
	t.approx(float(s2["shield_cap"]), 150.0, 1e-6, "shield_cap")
	t.approx(float(s2["shield_regen"]), 10.0, 1e-6, "shield_regen")
	t.approx(float(s2["cargo_cap"]), 24.0, 1e-6, "cargo_cap")
	t.approx(float(s2["fuel_cap"]), 450.0, 1e-6, "fuel_cap")
	t.approx(float(s2["heat_cap"]), 40.0, 1e-6, "heat_cap")
	t.approx(float(s2["heat_diss"]), 12.0, 1e-6, "heat_diss")
	t.approx(float(s2["power_gen"]), 0.0, 1e-6, "power_gen zero when no source")
	# Check the rotated fuel tank's mass contributes at the right centre:
	# compute expected com independently using footprint centres.
	var mass := 0.0
	var mx := 0.0
	var my := 0.0
	for uid_v: Variant in d2.parts:
		var p: Dictionary = d2.parts[uid_v]
		var def: Dictionary = DB.part(p["def"])
		var sz: Vector2i = DB.part_size(p["def"], int(p["rot"]))
		var c: Vector2i = p["cell"]
		var m := float(def["mass"])
		mass += m
		mx += m * (float(c.x) + float(sz.x) * 0.5) * 32.0
		my += m * (float(c.y) + float(sz.y) * 0.5) * 32.0
	var exp_com2 := Vector2(mx / mass, my / mass)
	t.approx((s2["com"] as Vector2).x, exp_com2.x, 1e-3, "rotated com.x")
	t.approx((s2["com"] as Vector2).y, exp_com2.y, 1e-3, "rotated com.y")

	# Empty design: all keys present, zero numbers, no nulls.
	var empty := _blank()
	var se := empty.compute_stats()
	for k: String in want_keys:
		t.ok(se.has(k), "empty stats has " + k)
		t.ok(se[k] != null, "empty stats " + k + " not null")
	t.approx(float(se["mass"]), 0.0, 1e-6, "empty mass")
	t.eq(se["com"], Vector2.ZERO, "empty com")
	t.approx(float(se["accel_fwd"]), 0.0, 1e-6, "empty accel_fwd")
	t.approx(float(se["turn_accel"]), 0.0, 1e-6, "empty turn_accel")

	# Stats cache stays in sync after edits.
	var u := d.add_part("hull", Vector2i(5, 5))
	t.eq(int(d.compute_stats()["part_count"]), 9, "stats update after add")
	d.remove_part(u)
	t.eq(int(d.compute_stats()["part_count"]), 8, "stats update after remove")

func _test_roundtrip(t: TestCtx) -> void:
	var d := _blank()
	d.name = "Round Trip"
	d.kind = "ship"
	d.paint = 5
	d.meta = {"author": "tester", "n": 7, "tags": ["a", "b"]}
	var c := d.add_part("cockpit", Vector2i(0, 0), 0)
	d.parts[c]["key"] = "part_3"
	d.parts[c]["toggle"] = true
	d.parts[c]["channel"] = "go"
	d.parts[c]["custom"] = {"type": "always", "channel": "go"}
	var h := d.add_part("hull", Vector2i(1, 0), 0)
	d.parts[h]["paint"] = 2
	var w := d.add_part("wpn_pulse", Vector2i(2, 0), 0)
	d.parts[w]["mods"] = [{"id": "overcharge", "n": 2}, {"id": "homing", "n": 1}]
	d.add_part("thruster_l", Vector2i(3, 0), 1) # rotated 2x2 -> covers (3..4,0..1)

	var dict := d.to_dict()
	t.eq(Save.check(dict), "", "to_dict is JSON-safe")
	var text := JSON.stringify(dict)
	var parsed: Variant = JSON.parse_string(text)
	t.ok(parsed is Dictionary, "to_dict JSON parses")
	var back := ShipDesign.from_dict(parsed)
	t.eq(back.name, d.name, "name round-trip")
	t.eq(back.kind, d.kind, "kind round-trip")
	t.eq(back.paint, 5, "paint round-trip")
	t.eq(int(back.meta.get("n", 0)), 7, "meta round-trip")
	t.eq(back.part_count(), d.part_count(), "part count round-trip")
	t.eq(back.part_at(Vector2i(0, 0)), c, "uid preserved on cell")
	t.eq(back.get_part(c).get("key", ""), "part_3", "key round-trip")
	t.eq(back.get_part(c).get("toggle", false), true, "toggle round-trip")
	t.eq(back.get_part(c).get("channel", ""), "go", "channel round-trip")
	t.eq(back.get_part(c).get("custom", {}).get("type", ""), "always", "custom round-trip")
	t.eq(back.get_part(h).get("paint", -1), 2, "part paint round-trip")
	t.eq(back.get_part(w).get("mods", []), [{"id": "overcharge", "n": 2}, {"id": "homing", "n": 1}], "mods round-trip")
	t.eq(back.part_cells(back.part_at(Vector2i(4, 1))).size(), 4, "rotated multi-cell footprint restored")
	t.gt(float(back.next_uid), float(back.part_count()), "next_uid remains above existing uids")
	# Added part after load does not collide with loaded uids.
	var new_uid := back.add_part("hull", Vector2i(10, 10))
	t.ok(new_uid >= d.next_uid, "new uid after load is fresh")

	# Blueprint round trip.
	var bp := d.to_blueprint()
	t.ok(bp.begins_with("QL1:"), "blueprint prefix")
	var parts_split := bp.split("-")
	t.eq(parts_split.size(), 2, "blueprint has one '-' separator")
	t.eq(str(parts_split[1]).length(), 4, "checksum is 4 hex digits")
	var b := ShipDesign.from_blueprint(bp)
	t.ok(b != null, "blueprint decodes")
	if b != null:
		t.eq(b.to_dict(), d.to_dict(), "blueprint round-trip dict equality")
		t.eq(b.to_blueprint(), bp, "blueprint is deterministic")

func _test_garbage(t: TestCtx) -> void:
	# Garbage dictionaries load sanitised, never crash.
	var g: Dictionary = {
		"name": 123,
		"kind": "deathstar",
		"paint": "blue",
		"next_uid": -4,
		"meta": [1, 2],
		"parts": [
			null, 5, "x",
			{"uid": 0, "def": "hull", "cell": [0, 0]},
			{"uid": 1, "def": "ghost", "cell": [1, 0]},
			{"uid": 2, "def": "hull", "cell": [0, 0], "rot": 9, "key": "bogus", "mods": "x"},
			{"uid": 3, "def": "hull", "cell": [0, 0], "rot": 0}, # overlaps uid 2 -> dropped
			{"uid": 4, "def": "wpn_pulse", "cell": [1, 0], "rot": -7, "key": "part_12",
				"mods": [{"id": "overcharge", "n": 99}, {"id": "nope", "n": 2}, {"id": "homing", "n": 0}, 5],
				"custom": {"a": 1}},
			{"uid": 5, "def": "hull", "cell": "bad"},
			{"uid": 6, "def": "hull", "cell": [1e9, 0]},
			{"uid": 7, "def": "hull", "cell": [2, 0], "key": "part_0"},
			{"uid": 8, "def": "hull", "cell": [3, 0], "key": "part_13"},
			{"uid": 2, "def": "hull", "cell": [9, 9]}, # duplicate uid -> dropped
		],
	}
	var d := ShipDesign.from_dict(g)
	t.eq(d.kind, "ship", "invalid kind falls back to ship without crashing")
	t.eq(d.paint, 0, "bad paint sanitised")
	t.gt(float(d.next_uid), 8.0, "next_uid repaired")
	t.eq(d.meta, {}, "bad meta becomes empty")
	t.eq(d.part_count(), 4, "only valid non-overlapping parts kept")
	t.eq(d.part_at(Vector2i(0, 0)), 2, "first part kept on overlap, later dropped")
	t.eq(d.get_part(2).get("rot", -1), 3, "rot clamped to 0..3")
	t.eq(d.get_part(2).get("key", "x"), "", "invalid key becomes empty")
	t.eq(d.get_part(2).get("mods", [1]), [], "bad mods array becomes empty")
	t.eq(d.get_part(4).get("rot", -1), 0, "negative rot clamped to 0")
	t.eq(d.get_part(4).get("key", ""), "part_12", "valid binding slot kept")
	t.eq(d.get_part(4).get("mods", []), [{"id": "overcharge", "n": 3}, {"id": "homing", "n": 1}], "mods filtered and clamped")
	t.eq(d.get_part(4).get("custom", {}), {"a": 1}, "custom kept")
	t.eq(d.part_at(Vector2i(2, 0)), 7, "part with part_0 key loads with empty key")
	t.eq(d.get_part(7).get("key", "x"), "", "part_0 key cleaned")
	t.eq(d.get_part(8).get("key", "x"), "", "part_13 key cleaned")
	t.eq(d.part_at(Vector2i(1, 0)), 4, "weapon part present")

	# Completely bogus shapes.
	var empty := ShipDesign.from_dict({})
	t.eq(empty.part_count(), 0, "empty dict loads as empty design")
	t.eq(empty.kind, "ship", "default kind")
	t.eq(empty.add_part("hull", Vector2i.ZERO), 1, "sanitised empty design is usable")
	var weird := ShipDesign.from_dict({"parts": {"5": {"def": "hull", "cell": {"x": 0}}}})
	t.eq(weird.part_count(), 0, "non-array cell dictionary entry dropped")
	var weird2 := ShipDesign.from_dict({"parts": "not an array"})
	t.eq(weird2.part_count(), 0, "string parts field ignored")
	var map_form := ShipDesign.from_dict({"parts": {"4": {"def": "hull", "cell": [2, 2]}}})
	t.eq(map_form.part_at(Vector2i(2, 2)), 4, "uid->part dictionary form supported")
	# Design that loses parts still loads and can be used.
	t.ok(d.add_part("thruster_m", Vector2i(10, 0)) > 0, "sanitised design accepts new parts")
	var v := d.validate()
	t.ok(v.has("ok") and v.has("errors") and v.has("warnings"), "sanitised design validates")

	# Bad JSON-ish dict types in every field.
	var bad_fields := ShipDesign.from_dict({"name": ["x"], "kind": 9, "paint": null, "next_uid": "abc", "meta": 3, "parts": [{"uid": "x"}]})
	t.eq(bad_fields.part_count(), 0, "bad field types ignored")

func _test_blueprints(t: TestCtx) -> void:
	# Garbage blueprints always return null.
	var bad: Array[String] = [
		"",
		"QL1:",
		"QL0:AAAA-0000",
		"hello",
		"QL1:!!!!-0000",
		"QL1:AAAA",
		"QL1:AAAA-00",
		"QL1:AAAA-zzzz",
		"QL1:AAA=-0000",
		"QL1:AAAA-0000",
		"QL1:-0000",
	]
	for s: String in bad:
		var r := ShipDesign.from_blueprint(s)
		if r != null:
			t.ok(false, "garbage blueprint should be null: " + s)
		else:
			t.ok(true, "garbage blueprint rejected: " + (s if s.length() < 20 else s.substr(0, 12)))

	var d := _blank()
	d.add_part("hull", Vector2i(0, 0))
	var bp := d.to_blueprint()
	# Tampered checksum.
	var tampered := bp.substr(0, bp.length() - 1) + ("0" if bp.substr(bp.length() - 1, 1) != "0" else "1")
	t.ok(ShipDesign.from_blueprint(tampered) == null, "bad checksum rejected")
	# Tampered payload with original checksum.
	var mid := bp.substr(0, 4)
	var rest := bp.substr(4)
	var flipped := mid + ("A" if mid.substr(0, 1) != "A" else "B") + rest.substr(1)
	t.ok(ShipDesign.from_blueprint(flipped) == null, "bad payload checksum rejected")

	# Valid checksum but invalid JSON inside deflate.
	var json_bad := _wrap_blueprint("not json at all".to_utf8_buffer())
	t.ok(ShipDesign.from_blueprint(json_bad) == null, "invalid JSON payload rejected")
	var arr_json := _wrap_blueprint("[1,2,3]".to_utf8_buffer())
	t.ok(ShipDesign.from_blueprint(arr_json) == null, "non-object JSON payload rejected")
	# Valid JSON but unknown defs -> sanitised design, not null.
	var unknown_def := _wrap_blueprint("{\"kind\":\"ship\",\"parts\":[{\"uid\":1,\"def\":\"nope\",\"cell\":[0,0]}]}".to_utf8_buffer())
	var ud := ShipDesign.from_blueprint(unknown_def)
	t.ok(ud != null, "payload with unknown defs still loads sanitised")
	if ud != null:
		t.eq(ud.part_count(), 0, "unknown def dropped from blueprint")
	# Corrupt deflate with valid checksum.
	var raw_bad := "not deflate data".to_utf8_buffer()
	var bad_deflate := _wrap_raw(raw_bad)
	var bd := ShipDesign.from_blueprint(bad_deflate)
	t.ok(bd == null, "corrupt deflate rejected")
	# Bad base64 with valid checksum.
	var bad_b64 := "!!!!"
	var bad_b64_bp := "QL1:" + bad_b64 + "-%04x" % ShipDesign._checksum16(bad_b64)
	t.ok(ShipDesign.from_blueprint(bad_b64_bp) == null, "invalid base64 rejected")
	# Oversized payload (> 400 KB compressed) rejected.
	var big := PackedByteArray()
	big.resize(420 * 1024)
	for i in big.size():
		big[i] = 1 # highly compressible but raw payload itself is > 400 KB after compression? use random-ish
	# raw_compress of 420KB of 1s would be tiny; instead build a base64 string whose decoded size > 400 KB.
	var long_b64 := Marshalls.raw_to_base64(big) # decodes to 430080 bytes > 409600
	t.ok(long_b64.length() > 546136, "oversize payload test string is long enough")
	var oversized := "QL1:" + long_b64 + "-0000"
	t.ok(ShipDesign.from_blueprint(oversized) == null, "oversized blueprint rejected")
	# A QL2 prefix or lowercase prefix rejected.
	t.ok(ShipDesign.from_blueprint("ql1:" + bp.substr(4)) == null, "lowercase prefix rejected")

func _wrap_blueprint(json_bytes: PackedByteArray) -> String:
	return _wrap_raw(json_bytes.compress(FileAccess.COMPRESSION_DEFLATE))

func _wrap_raw(payload: PackedByteArray) -> String:
	var b64 := Marshalls.raw_to_base64(payload)
	return "QL1:" + b64 + "-%04x" % ShipDesign._checksum16(b64)

func _test_examples(t: TestCtx) -> void:
	var designs: Dictionary = {
		"starter_ship": ExampleDesigns.starter_ship(),
		"starter_drone": ExampleDesigns.starter_drone(),
		"gunship": ExampleDesigns.gunship(),
		"hauler": ExampleDesigns.hauler(),
		"mothership": ExampleDesigns.mothership(),
		"station": ExampleDesigns.station(),
	}
	for nm: String in designs:
		var d: ShipDesign = designs[nm]
		t.gt(float(d.part_count()), 0.0, nm + " has parts")
		var v := d.validate()
		t.ok(v.ok, "%s validates (%s)" % [nm, str(v.errors)])
		t.ok((v.warnings as Array).is_empty(), "%s has no warnings (%s)" % [nm, str(v.warnings)])
		t.ok(d.to_blueprint().length() < 200 * 1024, nm + " blueprint is compact")
		var b := ShipDesign.from_blueprint(d.to_blueprint())
		t.ok(b != null, nm + " blueprint decodes")
		if b != null:
			t.eq(b.part_count(), d.part_count(), nm + " blueprint keeps all parts")
			t.eq(b.validate().ok, true, nm + " blueprint validates")
	# Content checks.
	var ship := designs["starter_ship"] as ShipDesign
	t.eq(ship.kind, "ship", "starter_ship kind")
	var ss := ship.compute_stats()
	t.gt(float(ss["thrust_fwd"]), 0.0, "starter ship has forward thrust")
	t.gt(float(ss["power_gen"]), 0.0, "starter ship generates power")
	t.gt(float(ss["fuel_cap"]), 0.0, "starter ship has fuel")
	t.gt(float(ss["shield_cap"]), 0.0, "starter ship has a shield")
	var dr := designs["starter_drone"] as ShipDesign
	t.eq(dr.kind, "drone", "starter_drone kind")
	t.eq(dr.core_uids().size(), 1, "drone has one core")
	t.ok(dr.part_count() <= 24, "drone within part limit")
	var ms := designs["mothership"] as ShipDesign
	t.eq(ms.kind, "mothership", "mothership kind")
	var services: Dictionary = {}
	for uid_v: Variant in ms.parts:
		var def: Dictionary = DB.part(ms.parts[uid_v]["def"])
		if def.has("hangar"):
			services["hangar"] = true
		if def.has("drones"):
			services["drones"] = true
		if def.has("factory"):
			services["factory"] = true
		if def.has("weapon"):
			services["weapon"] = true
		if def.get("interior", "") == "quarters":
			services["quarters"] = true
		if def.get("interior", "") == "medbay":
			services["medbay"] = true
	for k: String in ["hangar", "drones", "factory", "weapon", "quarters", "medbay"]:
		t.ok(services.has(k), "mothership has " + k)
	var st := designs["station"] as ShipDesign
	t.eq(st.kind, "station", "station kind")
	var st_services: Dictionary = {}
	var st_docks := 0
	var st_turrets := 0
	for uid_v: Variant in st.parts:
		var def: Dictionary = DB.part(st.parts[uid_v]["def"])
		if def.has("service"):
			st_services[str(def["service"])] = true
		if def.get("dock", false):
			st_docks += 1
		if def.has("weapon"):
			st_turrets += 1
		if str(def.get("core", "")) == "station":
			st_services["core"] = true
	for k: String in ["market", "missions", "shipyard", "hangar", "crew", "bar", "core"]:
		t.ok(st_services.has(k), "station has service " + k)
	t.ok(st_docks >= 2, "station has docking ports")
	t.ok(st_turrets >= 2, "station has turrets")
	t.gt(float(st.compute_stats()["sensor_range"]), 0.0, "station has sensors")
	# Wreck is intentionally broken.
	var wreck := ExampleDesigns.wreck()
	t.ok(not wreck.validate().ok, "wreck is intentionally invalid")
	t.eq(wreck.core_uids().size(), 0, "wreck has no working core")
	t.gt(float(wreck.part_count()), 0.0, "wreck still has hull pieces")
	var wr := wreck.bounds()
	var holes := 0
	for y in range(wr.position.y, wr.end.y):
		for x in range(wr.position.x, wr.end.x):
			if wreck.part_at(Vector2i(x, y)) == 0:
				holes += 1
	t.gt(float(holes), 0.0, "wreck has holes in its bounding box")
	var allfx := ExampleDesigns.all()
	t.eq(allfx.size(), 8, "ExampleDesigns.all has 8 designs (including the roomy Pathfinder)")

# --- Nimbatus-style all-direction defaults regression ----------------------------------------

func _part_def_count(d: ShipDesign) -> Dictionary:
	var out: Dictionary = {}
	for uid_v: Variant in d.parts:
		var def_id := str((d.parts[uid_v] as Dictionary).get("def", ""))
		out[def_id] = int(out.get(def_id, 0)) + 1
	return out

## True when two mirrored cell parts read as the same visual role: exact same part (handled by the
## caller), same part category (structure/power/crew/weapons), or at least one is a signature
## single-instance functional part (core, drive, dock, airlock, sensor, weapon) that pairs with a
## mirrored structural/role filler (e.g. the Pathfinder's fixed ventral airlock cap).
func _same_visual_role(a: String, b: String) -> bool:
	var da: Dictionary = DB.part(a)
	var db: Dictionary = DB.part(b)
	var ca := str(da.get("cat", ""))
	var cb := str(db.get("cat", ""))
	if ca == cb or ca == "structure" or cb == "structure":
		return true
	return _is_signature_part(a, da) or _is_signature_part(b, db)

func _is_signature_part(def_id: String, def: Dictionary) -> bool:
	var walkable := str(def.get("interior", "solid")) != "solid"
	return (def.has("core") or def.has("weapon") or bool(def.get("dock", false))
		or bool(def.get("airlock", false)) or float(def.get("sensor", 0.0)) > 0.0
		or def.has("warp_range") or def_id == "cruise_drive" or walkable)

## Longest contiguous horizontal run of occupied cells on row y.
func _longest_row_run(d: ShipDesign, y: int) -> int:
	var b := d.bounds()
	var best := 0
	var run := 0
	for x in range(b.position.x, b.end.x):
		if d.part_at(Vector2i(x, y)) != 0:
			run += 1
			best = maxi(best, run)
		else:
			run = 0
	return best

func _core_room_reachable(inter: ShipInterior, core_room: int) -> Array:
	var reached: Dictionary = {}
	if core_room < 0 or not inter.rooms.has(core_room):
		return []
	var queue: Array[int] = [core_room]
	reached[core_room] = true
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
			var nb := int(nb_v)
			if not reached.has(nb):
				reached[nb] = true
				queue.append(nb)
	return queue

func _test_mobile_defaults(t: TestCtx) -> void:
	var mobile: Dictionary = {
		"starter_ship": ExampleDesigns.starter_ship(),
		"pathfinder_ship": ExampleDesigns.pathfinder_ship(),
		"starter_drone": ExampleDesigns.starter_drone(),
		"gunship": ExampleDesigns.gunship(),
		"hauler": ExampleDesigns.hauler(),
		"mothership": ExampleDesigns.mothership(),
	}
	var min_rcs: Dictionary = {
		"starter_ship": 2,
		"pathfinder_ship": 6,
		"starter_drone": 2,
		"gunship": 8,
		"hauler": 4,
		"mothership": 8,
	}
	var min_rooms: Dictionary = {
		"starter_ship": 5,
		"pathfinder_ship": 7,
	}
	for nm_v: Variant in mobile:
		var nm := str(nm_v)
		var d: ShipDesign = mobile[nm_v]
		var val := d.validate()
		t.ok(val.ok, "%s default validates (%s)" % [nm, str(val.errors)])
		t.ok((val.warnings as Array).is_empty(), "%s default validates with no warnings (%s)" % [nm, str(val.warnings)])
		var s := d.compute_stats()
		var fwd := float(s["thrust_fwd"])
		var back := float(s["thrust_back"])
		var left := float(s["thrust_left"])
		var right := float(s["thrust_right"])
		# True thrust coverage in all four directions, balanced left/right, forward meaningful.
		t.gt(fwd, 6000.0, "%s has strong forward thrust (%.0f)" % [nm, fwd])
		t.gt(back, 4000.0, "%s has real reverse thrust (%.0f)" % [nm, back])
		t.gt(left, 4000.0, "%s has real left thrust (%.0f)" % [nm, left])
		t.gt(right, 4000.0, "%s has real right thrust (%.0f)" % [nm, right])
		t.approx(left, right, 0.001, "%s left/right thrust is symmetric (%.0f/%.0f)" % [nm, left, right])
		t.approx(back, left, 0.001, "%s reverse/lateral thrust is balanced (%.0f/%.0f)" % [nm, back, left])
		t.gt(fwd, back * 1.5, "%s forward stays clearly strongest (%.0f vs %.0f)" % [nm, fwd, back])
		t.gt(back / fwd, 0.28, "%s reverse/lateral keeps meaningful authority (%.0f%% of forward)" % [nm, back / fwd * 100.0])

		# Design parts: RCS quads plus real directional engine(s).
		var counts := _part_def_count(d)
		var rcs_n := int(counts.get("rcs", 0))
		t.ok(rcs_n >= int(min_rcs[nm]), "%s carries enough RCS quads (%d >= %d)" % [nm, rcs_n, int(min_rcs[nm])])
		var dir_n := int(counts.get("thruster_s", 0)) + int(counts.get("thruster_m", 0)) + int(counts.get("thruster_l", 0))
		t.gt(float(dir_n), 0.0, "%s carries directional engine(s)" % nm)

		# No fly-by-wire reliance: the ship's own omni/directional parts cover the full
		# reverse/lateral authority the vessel would otherwise vector from the main engines.
		var main_total := 0.0
		var natural_back := 0.0
		var natural_left := 0.0
		var natural_right := 0.0
		for uid_v: Variant in d.parts:
			var pd: Dictionary = d.parts[uid_v]
			var def: Dictionary = DB.part(str(pd.get("def", "")))
			var th := float(def.get("thrust", 0.0))
			if th <= 0.0:
				continue
			if bool(def.get("omni", false)):
				natural_back += th
				natural_left += th
				natural_right += th
			else:
				main_total += th
				match posmod(int(pd.get("rot", 0)), 4):
					1:
						natural_right += th
					2:
						natural_back += th
					3:
						natural_left += th
		t.gt(main_total, 0.0, "%s has directional main thrust" % nm)
		t.ok(natural_back >= Vessel.MANEUVER_REVERSE_FRACTION * main_total - 0.001,
			"%s reverse is real part thrust, not fly-by-wire fill (%0.f >= %.0f)" % [nm, natural_back, Vessel.MANEUVER_REVERSE_FRACTION * main_total])
		t.ok(natural_left >= Vessel.MANEUVER_LATERAL_FRACTION * main_total - 0.001,
			"%s left strafe is real part thrust (%0.f >= %.0f)" % [nm, natural_left, Vessel.MANEUVER_LATERAL_FRACTION * main_total])
		t.ok(natural_right >= Vessel.MANEUVER_LATERAL_FRACTION * main_total - 0.001,
			"%s right strafe is real part thrust (%0.f >= %.0f)" % [nm, natural_right, Vessel.MANEUVER_LATERAL_FRACTION * main_total])

		# RCS quads sit balanced above/below the hull centreline: strict top == bottom count and
		# every quad has a mirrored RCS partner across the bounds middle row.
		var bounds := d.bounds()
		var mid2 := bounds.position.y * 2 + bounds.size.y - 1
		var mid_y := float(bounds.position.y) + float(bounds.size.y) * 0.5
		var top_n := 0
		var bottom_n := 0
		var center_n := 0
		var rcs_mirrored := 0
		for uid_v2: Variant in d.parts:
			var pd2: Dictionary = d.parts[uid_v2]
			if str(pd2.get("def", "")) != "rcs":
				continue
			var rcell: Vector2i = pd2.get("cell", Vector2i.ZERO)
			var cy := float(rcell.y) + 0.5
			if cy < mid_y:
				top_n += 1
			elif cy > mid_y:
				bottom_n += 1
			else:
				center_n += 1
			var mirror_uid := d.part_at(Vector2i(rcell.x, mid2 - rcell.y))
			if mirror_uid != 0 and str(d.get_part(mirror_uid).get("def", "")) == "rcs":
				rcs_mirrored += 1
		t.eq(top_n, bottom_n, "%s RCS quads are balanced top/bottom exactly (%d/%d)" % [nm, top_n, bottom_n])
		t.eq(center_n, 0, "%s RCS quads all sit above or below the centreline" % nm)
		t.eq(top_n + bottom_n, rcs_n, "%s RCS top/bottom count covers every quad (%d of %d)" % [nm, top_n + bottom_n, rcs_n])
		t.eq(rcs_mirrored, rcs_n, "%s every RCS quad has a mirrored RCS partner (%d/%d)" % [nm, rcs_mirrored, rcs_n])

		# Longitudinal silhouette symmetry: every occupied cell's mirror across the bounds middle
		# row is occupied. Mirror of row y is (2 * min_y + height - 1 - y).
		var asym: Array[String] = []
		var lone: Array[String] = []
		var role_bad: Array[String] = []
		for y in range(bounds.position.y, bounds.end.y):
			for x in range(bounds.position.x, bounds.end.x):
				var cell := Vector2i(x, y)
				if d.part_at(cell) == 0:
					continue
				if (d.part_at(Vector2i(x + 1, y)) == 0 and d.part_at(Vector2i(x - 1, y)) == 0
						and d.part_at(Vector2i(x, y + 1)) == 0 and d.part_at(Vector2i(x, y - 1)) == 0):
					lone.append("(%d,%d)" % [x, y])
				var my := mid2 - y
				var muid := d.part_at(Vector2i(x, my))
				if muid == 0:
					asym.append("(%d,%d)" % [x, y])
		t.eq(asym.size(), 0, "%s hull silhouette is longitudinally symmetric (%s)" % [nm, str(asym.slice(0, 8))])
		t.eq(lone.size(), 0, "%s has no isolated single-cell protrusions (%s)" % [nm, str(lone.slice(0, 8))])
		for y in range(bounds.position.y, bounds.end.y):
			var my2 := mid2 - y
			if my2 <= y:
				continue
			for x in range(bounds.position.x, bounds.end.x):
				var auid := d.part_at(Vector2i(x, y))
				var buid := d.part_at(Vector2i(x, my2))
				if auid == 0 or buid == 0:
					continue
				var adef := str(d.get_part(auid).get("def", ""))
				var bdef := str(d.get_part(buid).get("def", ""))
				if adef == bdef or _same_visual_role(adef, bdef):
					continue
				role_bad.append("(%d,%d):%s/%s" % [x, y, adef, bdef])
		t.eq(role_bad.size(), 0, "%s mirrored cells are matched by part or role family (%s)" % [nm, str(role_bad.slice(0, 8))])

		# Spine quality: one connected hull piece and a continuous centreline spine run across the
		# middle row (odd height) or the two middle rows (even height), allowing one nose gap for
		# docking clearance.
		t.eq(d.connected_groups().size(), 1, "%s hull is a single connected structure" % nm)
		var spine_rows: Array[int] = []
		if bounds.size.y % 2 == 1:
			spine_rows.append(bounds.position.y + bounds.size.y / 2)
		else:
			spine_rows.append(bounds.position.y + bounds.size.y / 2 - 1)
			spine_rows.append(bounds.position.y + bounds.size.y / 2)
		for srow in spine_rows:
			var run := _longest_row_run(d, srow)
			t.ok(run >= bounds.size.x - 1, "%s centre spine row %d runs continuously across the hull (%d of %d)" % [nm, srow, run, bounds.size.x])

		# Power: every mobile default is self-powered; only the tiny legacy battery-backed
		# starter may draw slightly above generation, and it carries a battery for it.
		var gen := float(s["power_gen"])
		var draw := float(s["power_draw"])
		var bat := float(s["battery"])
		t.gt(gen, 0.0, "%s generates power" % nm)
		t.ok(draw <= gen * 1.25, "%s power demand is healthy vs generation (%.0f/%.0f)" % [nm, draw, gen])
		if nm != "starter_ship":
			t.ok(draw <= gen, "%s power_draw <= power_gen (%.0f/%.0f)" % [nm, draw, gen])
		if draw > gen:
			t.gt(bat, 0.0, "%s over-demand is battery-backed" % nm)

		# Heat: radiators cover idle reactors + a full diagonal burn of every thruster
		# (directional thrusters push on the requested axis; omni RCS fires two axes on diagonal).
		var worst_heat := 0.0
		for uid_v3: Variant in d.parts:
			var pd3: Dictionary = d.parts[uid_v3]
			var def3: Dictionary = DB.part(str(pd3.get("def", "")))
			if float(def3.get("power", 0.0)) > 0.0:
				worst_heat += float(def3.get("heat", 0.0))
			if float(def3.get("thrust", 0.0)) > 0.0:
				var th_h := float(def3.get("heat", 0.0))
				worst_heat += th_h * (2.0 if bool(def3.get("omni", false)) else 1.0)
		var diss := float(s["heat_diss"])
		t.gt(diss, 0.0, "%s has radiators" % nm)
		t.ok(diss >= worst_heat, "%s heat dissipation covers worst-case diagonal burn (%.1f >= %.1f)" % [nm, diss, worst_heat])
		t.gt(float(s["heat_cap"]), 0.0, "%s has thermal buffer" % nm)

		# Interiors: valid walkable core room reachable, every doored room connected to it.
		var v := Vessel.new()
		v.setup(d, {})
		var inter := v.get_interior()
		t.ok(inter != null and inter.rooms.size() >= int(min_rooms.get(nm, 1)),
			"%s interior has walkable rooms (%d)" % [nm, inter.rooms.size() if inter != null else 0])
		if inter != null:
			var core_room := -1
			for uid_v4: Variant in d.parts:
				var def4: Dictionary = DB.part(str((d.parts[uid_v4] as Dictionary).get("def", "")))
				if str(def4.get("core", "")) == "pilot":
					core_room = int(inter.part_room.get(int(uid_v4), -1))
					break
			if core_room >= 0:
				var reached := _core_room_reachable(inter, core_room)
				var bad_rooms: Array[int] = []
				for rid_v: Variant in inter.rooms:
					var rid := int(rid_v)
					if reached.has(rid):
						continue
					var has_door := false
					for dr_v: Variant in inter.doors:
						var dr: Door = dr_v as Door
						if (dr.room_a == rid or dr.room_b == rid) and dr.room_a >= 0 and dr.room_b >= 0:
							has_door = true
							break
					if has_door:
						bad_rooms.append(rid)
				t.eq(bad_rooms.size(), 0, "%s every doored room is reachable from the core room (%s)" % [nm, str(bad_rooms)])
			else:
				t.gt(float(inter.rooms.size()), 0.0, "%s has walkable interior rooms" % nm)
		v.free()

	# Structural cells and roles relied on by docking/EVA/tutorial/UI tests.
	var pf := ExampleDesigns.pathfinder_ship()
	t.eq(pf.bounds(), Rect2i(0, 0, 14, 9), "Pathfinder keeps its 14x9 bounds")
	t.eq(str(pf.get_part(pf.part_at(Vector2i(3, 6))).get("def", "")), "airlock", "Pathfinder airlock stays at (3,6)")
	t.eq(int(pf.get_part(pf.part_at(Vector2i(3, 6))).get("rot", -1)), 1, "Pathfinder airlock keeps rot 1")
	t.eq(str(pf.get_part(pf.part_at(Vector2i(8, 6))).get("def", "")), "docking_clamp", "Pathfinder docking clamp stays at (8,6)")
	t.eq(int(pf.get_part(pf.part_at(Vector2i(8, 6))).get("rot", -1)), 1, "Pathfinder docking clamp keeps rot 1")
	t.eq(str(pf.get_part(pf.part_at(Vector2i(1, 4))).get("def", "")), "warp_drive", "Pathfinder keeps its loaner warp drive at (1,4)")
	t.eq(str(pf.get_part(pf.part_at(Vector2i(10, 4))).get("def", "")), "cockpit", "Pathfinder keeps cockpit at (10,4)")
	t.eq(str(pf.get_part(pf.part_at(Vector2i(12, 4))).get("def", "")), "sensor", "Pathfinder keeps sensor at (12,4)")
	var pf_gun := pf.part_at(Vector2i(13, 4))
	t.eq(str(pf.get_part(pf_gun).get("def", "")), "wpn_pulse", "Pathfinder keeps pulse laser at (13,4)")
	t.eq(str(pf.get_part(pf_gun).get("key", "")), "part_1", "Pathfinder pulse laser stays bound to part_1")
	# Symmetric silhouette around the fixed ventral airlock/clamp: matched top-row caps at y=2 and
	# clear docking/hatch approach cells above/below them.
	t.ne(pf.part_at(Vector2i(3, 2)), 0, "Pathfinder top-row cap at (3,2) mirrors the airlock row")
	t.ne(pf.part_at(Vector2i(8, 2)), 0, "Pathfinder top-row cap at (8,2) mirrors the clamp row")
	t.eq(pf.part_at(Vector2i(3, 1)), 0, "Pathfinder keeps (3,1) clear above the airlock cap")
	t.eq(pf.part_at(Vector2i(8, 1)), 0, "Pathfinder keeps (8,1) clear above the clamp cap")
	t.eq(pf.part_at(Vector2i(3, 7)), 0, "Pathfinder keeps (3,7) clear in front of the airlock hatch")
	t.eq(pf.part_at(Vector2i(8, 7)), 0, "Pathfinder keeps (8,7) clear in front of the docking clamp")

	var st_ship := ExampleDesigns.starter_ship()
	t.eq(st_ship.bounds(), Rect2i(0, 0, 7, 3), "starter keeps its 7x3 bounds (camera radius)")
	t.eq(str(st_ship.get_part(st_ship.part_at(Vector2i(6, 2))).get("def", "")), "docking_clamp", "starter docking clamp stays at (6,2)")
	t.eq(int(st_ship.get_part(st_ship.part_at(Vector2i(6, 2))).get("rot", -1)), 0, "starter clamp keeps rot 0")
	t.eq(str(st_ship.get_part(st_ship.part_at(Vector2i(5, 0))).get("def", "")), "wpn_pulse", "starter pulse laser stays at (5,0)")
	t.eq(str(st_ship.get_part(st_ship.part_at(Vector2i(5, 0))).get("key", "")), "part_1", "starter pulse laser stays bound to part_1")
	t.eq(str(st_ship.get_part(st_ship.part_at(Vector2i(6, 0))).get("def", "")), "sensor", "starter sensor stays at (6,0)")
	t.eq(str(st_ship.get_part(st_ship.part_at(Vector2i(3, 1))).get("def", "")), "cockpit", "starter cockpit stays at (3,1)")
	t.eq(str(st_ship.get_part(st_ship.part_at(Vector2i(2, 0))).get("def", "")), "battery", "starter keeps its battery at (2,0)")
	# Starter mirrored pods: rear radiators/RCS, hull and cargo pairs around the centre row.
	t.eq(str(st_ship.get_part(st_ship.part_at(Vector2i(0, 0))).get("def", "")), str(st_ship.get_part(st_ship.part_at(Vector2i(0, 2))).get("def", "")), "starter radiator pair matches")
	t.eq(str(st_ship.get_part(st_ship.part_at(Vector2i(1, 0))).get("def", "")), "rcs", "starter RCS pair at (1,0)")
	t.eq(str(st_ship.get_part(st_ship.part_at(Vector2i(1, 2))).get("def", "")), "rcs", "starter RCS pair at (1,2)")
	t.eq(str(st_ship.get_part(st_ship.part_at(Vector2i(2, 0))).get("def", "")), "battery", "starter battery pair top")
	t.eq(str(st_ship.get_part(st_ship.part_at(Vector2i(2, 2))).get("def", "")), "battery", "starter battery pair bottom")
	t.eq(str(st_ship.get_part(st_ship.part_at(Vector2i(3, 0))).get("def", "")), "hull", "starter keeps the corridor hull at (3,0)")
	t.eq(str(st_ship.get_part(st_ship.part_at(Vector2i(4, 0))).get("def", "")), "solar", "starter keeps the wall solar at (4,0)")
	t.eq(str(st_ship.get_part(st_ship.part_at(Vector2i(4, 2))).get("def", "")), "cargo_s", "starter keeps its cargo hold at (4,2)")

	# Station stays an immobile orbital hub with its south-rim docking ports; wreck stays broken.
	var station_d := ExampleDesigns.station()
	var st_stats := station_d.compute_stats()
	t.eq(station_d.kind, "station", "station kind preserved")
	t.approx(float(st_stats["thrust_fwd"]), 0.0, 1e-6, "station cannot thrust")
	t.approx(float(st_stats["thrust_back"]), 0.0, 1e-6, "station has no reverse thrust")
	t.approx(float(st_stats["thrust_left"]), 0.0, 1e-6, "station has no lateral thrust")
	t.eq(int(_part_def_count(station_d).get("st_dock", 0)), 3, "station keeps all 3 docking ports")
	for dc: Vector2i in [Vector2i(3, 9), Vector2i(6, 9), Vector2i(9, 9)]:
		var duid := station_d.part_at(dc)
		t.eq(str(station_d.get_part(duid).get("def", "")), "st_dock", "station st_dock stays at %s" % str(dc))
		t.eq(int(station_d.get_part(duid).get("rot", -1)), 1, "station st_dock at %s keeps rot 1" % str(dc))
	t.eq(str(station_d.get_part(station_d.part_at(Vector2i(7, 4))).get("def", "")), "st_core", "station core stays at (7,4)")
	var wreck_d := ExampleDesigns.wreck()
	t.ok(not wreck_d.validate().ok, "wreck stays intentionally invalid")
	t.eq(wreck_d.core_uids().size(), 0, "wreck stays core-less")

func _test_clone_extract(t: TestCtx) -> void:
	var d := _blank()
	d.name = "Orig"
	d.paint = 4
	d.meta = {"k": [1, 2]}
	var c := d.add_part("cockpit", Vector2i(0, 0))
	var h1 := d.add_part("hull", Vector2i(1, 0))
	var h2 := d.add_part("hull", Vector2i(2, 0))
	d.parts[h1]["custom"] = {"x": 1}
	d.parts[h1]["mods"] = [{"id": "fire", "n": 2}]
	var cl := d.clone()
	t.eq(cl.to_dict(), d.to_dict(), "clone equals original")
	# Deep copy: mutate clone's nested data, original unaffected.
	cl.parts[h1]["custom"]["x"] = 99
	(cl.parts[h1]["mods"] as Array)[0]["n"] = 1
	cl.meta["k"].append(3)
	cl.remove_part(h2)
	t.eq(int(d.parts[h1]["custom"]["x"]), 1, "clone custom is deep")
	t.eq(int((d.parts[h1]["mods"] as Array)[0]["n"]), 2, "clone mods are deep")
	t.eq((d.meta["k"] as Array).size(), 2, "clone meta is deep")
	t.eq(d.part_count(), 3, "removing from clone leaves original")
	t.eq(d.part_at(Vector2i(2, 0)), h2, "original cell index intact")
	t.eq(cl.part_at(Vector2i(2, 0)), 0, "clone cell index updated")

	# extract removes parts and keeps the same cells/uids/hp mapping.
	var ex: ShipDesign = d.extract([h1, h2])
	t.eq(d.part_count(), 1, "extract removed parts from original")
	t.eq(d.part_at(Vector2i(1, 0)), 0, "original cell index cleared by extract")
	t.eq(ex.part_count(), 2, "extracted design has the parts")
	t.eq(ex.part_at(Vector2i(1, 0)), h1, "extracted keeps uid and cell")
	t.eq(ex.part_cells(h2), [Vector2i(2, 0)], "extracted keeps cell coordinates")
	t.eq(int(ex.parts[h1]["custom"]["x"]), 1, "extracted parts keep custom data")
	t.eq(ex.name, "Orig", "extracted copies name")
	t.eq(ex.paint, 4, "extracted copies paint")
	var new_original_uid := d.add_part("hull", Vector2i(5, 5))
	t.ok(new_original_uid != h1 and new_original_uid != h2, "new uid does not collide after extract")
	var new_extract_uid := ex.add_part("hull", Vector2i(5, 5))
	t.ok(new_extract_uid != h1 and new_extract_uid != h2, "extracted design continues uids")

func _test_large(t: TestCtx) -> void:
	var d := _blank()
	d.name = "Leviathan"
	var w := 100
	var h := 50
	for y in h:
		for x in w:
			var def_id := "hull"
			if x == 0 and y == 0:
				def_id = "cockpit"
			elif x == 1 and y == 0:
				def_id = "thruster_m"
			elif x == 2 and y == 0:
				def_id = "reactor_s"
			elif x == 3 and y == 0:
				def_id = "radiator"
			elif x == 4 and y == 0:
				def_id = "fuel_tank"
			var u := d.add_part(def_id, Vector2i(x, y), 0)
			if u < 0:
				t.ok(false, "failed to add 5000-part cell %d,%d" % [x, y])
				return
	t.eq(d.part_count(), 5000, "5000 parts built")
	t.eq(d.bounds(), Rect2i(0, 0, w, h), "5000-part bounds")
	var t0 := Time.get_ticks_usec()
	var bp := d.to_blueprint()
	var t_bp := Time.get_ticks_usec() - t0
	var bp_bytes := bp.length()
	t.lt(float(bp_bytes), 200.0 * 1024.0, "5000-part blueprint under 200 KB (got %d bytes)" % bp_bytes)
	t0 = Time.get_ticks_usec()
	var back := ShipDesign.from_blueprint(bp)
	var t_dec := Time.get_ticks_usec() - t0
	t.ok(back != null, "5000-part blueprint decodes")
	if back != null:
		t.eq(back.part_count(), 5000, "5000 parts round-trip")
		t.eq(back.bounds(), Rect2i(0, 0, w, h), "bounds round-trip")
		t.eq(back.part_at(Vector2i(99, 49)), d.part_at(Vector2i(99, 49)), "sample uid round-trip")
		t.eq(back.part_at(Vector2i(2, 0)), d.part_at(Vector2i(2, 0)), "reactor uid round-trip")
		t.eq(back.kind, "ship", "kind round-trip")
	print("   [ship_design] 5000-part blueprint: %d bytes, encode %.1f ms, decode %.1f ms" % [bp_bytes, float(t_bp) / 1000.0, float(t_dec) / 1000.0])
	# A 5000-part solid ship's connected group is one group of 5000.
	var groups := d.connected_groups()
	t.eq(groups.size(), 1, "5000-part solid ship is one connected group")
	if groups.size() == 1:
		t.eq((groups[0] as Array).size(), 5000, "single group holds every part")
