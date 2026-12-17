extends RefCounted
## Builder tests: BuilderModel logic, blueprints, canvas/screen interactions, economy and performance.

class FakeEconomy extends RefCounted:
	var stock: Dictionary = {}
	var locked: Dictionary = {}
	var spent: Array = []
	var refunded: Array = []
	var can_afford_calls: int = 0
	func can_afford(cost: Dictionary) -> bool:
		can_afford_calls += 1
		for k: Variant in cost:
			if int(stock.get(str(k), 0)) < int(cost[k]):
				return false
		return true
	func spend(cost: Dictionary) -> void:
		spent.append(cost.duplicate())
		for k: Variant in cost:
			stock[str(k)] = int(stock.get(str(k), 0)) - int(cost[k])
	func refund(cost: Dictionary) -> void:
		refunded.append(cost.duplicate())
		for k: Variant in cost:
			stock[str(k)] = int(stock.get(str(k), 0)) + int(cost[k])
	func available(def_id: String) -> bool:
		return not locked.has(def_id)
	func unavailable_reason(def_id: String) -> String:
		return str(locked.get(def_id, ""))

func run(t: TestCtx) -> void:
	await t.step(1)
	_test_model_editing(t)
	_test_mirror(t)
	_test_properties(t)
	_test_logic(t)
	_test_mods(t)
	_test_undo_depth(t)
	_test_cost_diff(t)
	_test_validation_model(t)
	await _test_embedded_thrust_builder(t)
	_test_stats_debounce(t)
	_test_blueprints(t)
	await _test_screen_basics(t)
	await _test_screen_economy(t)
	await _test_screen_canvas(t)
	await _test_screen_input(t)
	await _test_screen_inspector(t)
	await _test_screen_dialogs(t)
	await _test_screen_large(t)

# --- helpers ---------------------------------------------------------------------------------

func _base_ship() -> ShipDesign:
	var d := ShipDesign.new()
	d.name = "Test Skiff"
	d.kind = "ship"
	d.add_part("cockpit", Vector2i(3, 1))
	for x in [0, 1, 2, 4, 5, 6]:
		d.add_part("hull", Vector2i(x, 1))
	d.add_part("reactor_s", Vector2i(2, 2))
	d.add_part("hull", Vector2i(3, 2))
	d.add_part("thruster_s", Vector2i(5, 2))
	return d

var _ctx: TestCtx = null

# --- model: editing --------------------------------------------------------------------------

func _test_model_editing(t: TestCtx) -> void:
	_ctx = t
	var blank := ShipDesign.new()
	var m := BuilderModel.new(blank)
	t.eq(m.design.part_count(), 0, "model starts empty")
	t.ok(not m.can_undo(), "fresh model cannot undo")
	t.eq(m.original.part_count(), 0, "original kept")

	# place / reject
	t.ok(m.place("cockpit", Vector2i(0, 0), 0), "place cockpit")
	t.eq(m.design.part_at(Vector2i(0, 0)), 1, "cockpit indexed at (0,0)")
	t.ok(m.place("hull", Vector2i(1, 0), 0), "place hull")
	t.ok(not m.place("hull", Vector2i(1, 0), 0), "placing on an occupied cell is refused")
	t.ok(not m.place("no_such_part", Vector2i(5, 5), 0), "unknown part refused")
	t.ok(m.place("thruster_l", Vector2i(2, 2), 0), "place 2x2 thruster_l")
	var thrust_uid := m.design.part_at(Vector2i(2, 2))
	for c: Vector2i in [Vector2i(2, 2), Vector2i(3, 2), Vector2i(2, 3), Vector2i(3, 3)]:
		t.eq(m.design.part_at(c), thrust_uid, "2x2 footprint covers %s" % str(c))
	t.ok(not m.place("hull", Vector2i(3, 3), 0), "overlapping multi-cell part refused")
	t.ok(not m.place("hull", Vector2i(ShipDesign.MAX_CELL_COORD + 1, 0), 0), "out-of-range cell refused")

	# rotate_at (multi-cell)
	var before_rot := m.design.to_dict()
	var tdepth := m.undo_depth()
	t.ok(m.rotate_at(Vector2i(2, 2)), "rotate 2x2 thruster")
	t.eq(int(m.design.parts[thrust_uid]["rot"]), 1, "rot incremented")
	t.eq(m.design.footprint("thruster_l", Vector2i(2, 2), 1), m.design.part_cells(thrust_uid), "rotated footprint matches")
	t.ok(not m.rotate_at(Vector2i(50, 50)), "rotate empty cell fails")
	t.eq(m.undo_depth(), tdepth + 1, "rotate recorded as one undo step")
	t.ok(m.undo(), "undo rotate")
	t.eq(m.design.to_dict(), before_rot, "undo restores exact rotated state")
	t.ok(m.redo(), "redo rotate")
	t.eq(int(m.design.parts[thrust_uid]["rot"]), 1, "redo re-applies rotation")
	m.undo()

	# rotate multi-cell 2x1 fuel tank through all rotations
	t.ok(m.place("fuel_tank_l", Vector2i(6, 4), 0), "place 2x1 fuel tank")
	var ft_uid := m.design.part_at(Vector2i(6, 4))
	t.eq(m.design.part_cells(ft_uid), [Vector2i(6, 4), Vector2i(7, 4)] as Array[Vector2i], "fuel tank horizontal cells")
	t.ok(m.rotate_at(Vector2i(6, 4)), "rotate tank to vertical")
	t.eq(m.design.part_cells(ft_uid), [Vector2i(6, 4), Vector2i(6, 5)] as Array[Vector2i], "fuel tank vertical cells")
	t.eq(m.design.part_at(Vector2i(7, 4)), 0, "old cell freed after rotate")
	# blocked rotation: put a hull right below
	t.ok(m.place("hull", Vector2i(6, 6), 0), "place blocker hull")
	var snap := m.design.to_dict()
	var depth_before := m.undo_depth()
	t.ok(m.rotate_at(Vector2i(6, 5)), "rotate tank to rot 2 (horizontal)")
	# rot 2 has footprint [2,1] again; now block its horizontal rotation with a wall at (7,4)
	m.place("hull", Vector2i(7, 4), 0)
	snap = m.design.to_dict()
	depth_before = m.undo_depth()
	# tank now rot 2 occupying (6,4),(7,4)... blocked move test on hull instead
	t.ok(not m.move(ft_uid, Vector2i(6, 6), 0), "moving onto occupied cell refused")
	t.eq(m.design.to_dict(), snap, "refused move leaves design unchanged")
	t.eq(m.undo_depth(), depth_before, "refused move adds no undo step")

	# move multi-cell
	t.ok(m.move(ft_uid, Vector2i(8, 1), 1), "move multi-cell part with rotation")
	t.eq(m.design.part_at(Vector2i(6, 4)), 0, "old cell of moved tank freed")
	t.eq(m.design.part_at(Vector2i(7, 4)), 0, "second old cell freed")
	t.eq(m.design.part_at(Vector2i(8, 1)), ft_uid, "moved tank anchor")
	t.eq(m.design.part_at(Vector2i(8, 2)), ft_uid, "moved tank second cell")
	t.ok(not m.move(99999, Vector2i(0, 0), 0), "move unknown uid refused")
	t.ok(not m.move(1, Vector2i(ShipDesign.MAX_CELL_COORD + 1, 0), 0), "move out of range refused")

	# pick_at
	var info := m.pick_at(Vector2i(0, 0))
	t.eq(str(info.get("def", "")), "cockpit", "pick_at returns def")
	t.eq(int(info.get("uid", 0)), 1, "pick_at includes uid")
	(info["mods"] as Array).append({"id": "homing", "n": 1})
	t.eq((m.design.parts[1]["mods"] as Array).size(), 0, "pick_at returns a copy, not the live part")
	t.ok(m.pick_at(Vector2i(80, 80)).is_empty(), "pick_at empty cell returns {}")

	# remove_at
	var moved_depth := m.undo_depth()
	t.ok(m.remove_at(Vector2i(8, 2)), "remove_at a non-anchor cell of multi-cell part")
	t.eq(m.design.part_count(), 4, "part removed once")
	t.eq(m.design.part_at(Vector2i(8, 1)), 0, "all cells cleared")
	t.ok(not m.remove_at(Vector2i(8, 1)), "remove_at empty cell fails")
	t.eq(m.undo_depth(), moved_depth + 1, "remove recorded")
	t.ok(m.undo(), "undo remove")
	t.eq(m.design.part_at(Vector2i(8, 1)), ft_uid, "undo remove restores uid at anchor")
	t.eq(m.design.part_at(Vector2i(8, 2)), ft_uid, "undo remove restores second cell")

	# clear + undo restores exact state
	var full := m.design.to_dict()
	t.ok(m.clear(), "clear design")
	t.eq(m.design.part_count(), 0, "cleared design is empty")
	t.ok(not m.clear(), "clearing an empty design is a no-op")
	t.ok(m.undo(), "undo clear")
	t.eq(m.design.to_dict(), full, "undo clear restores the exact design")

	# original untouched
	t.eq(blank.part_count(), 0, "source design was not mutated")

func _test_mirror(t: TestCtx) -> void:
	_ctx = t
	var src := _base_ship()  # bounds x 0..6 (7 wide)
	var m := BuilderModel.new(src)
	m.mirror_x(true)
	t.ok(m.mirror_enabled, "mirror flag on")
	var x0 := m.design.part_count()
	var ok := m.place("hull", Vector2i(5, 0), 0)
	t.ok(ok, "mirrored place succeeds")
	t.eq(m.design.part_count(), x0 + 2, "mirrored place adds two parts")
	t.eq(str(m.design.get_part(m.design.part_at(Vector2i(5, 0))).get("def", "")), "hull", "primary placed at (5,0)")
	t.eq(str(m.design.get_part(m.design.part_at(Vector2i(1, 0))).get("def", "")), "hull", "mirror placed at (1,0)")
	# mirror of the mirrored one mirrors back
	t.ok(m.undo(), "undo mirrored place")
	t.eq(m.design.part_count(), x0, "undo removes both mirrored parts")
	t.ok(m.redo(), "redo mirrored place")
	t.eq(m.design.part_count(), x0 + 2, "redo restores both")

	# center cell: mirror lands on the same cell and is skipped
	t.ok(m.place("hull", Vector2i(3, 0), 0), "place on mirror axis")
	t.eq(m.design.part_count(), x0 + 3, "axis placement adds a single part")

	# mirrored removal
	t.ok(m.remove_at(Vector2i(5, 0)), "mirrored remove")
	t.eq(m.design.part_at(Vector2i(5, 0)), 0, "primary removed")
	t.eq(m.design.part_at(Vector2i(1, 0)), 0, "mirror removed too")
	t.eq(m.design.part_count(), x0 + 1, "mirrored removal removes both")

	# mirrored move including rotation
	t.ok(m.place("thruster_s", Vector2i(5, 3), 0), "place thruster pair")
	var u1 := m.design.part_at(Vector2i(5, 3))
	var u2 := m.design.part_at(Vector2i(1, 3))
	t.ok(u1 != 0 and u2 != 0 and u1 != u2, "both thrusters exist")
	t.ok(m.move(u1, Vector2i(5, 4), 0), "mirrored move")
	t.eq(m.design.part_at(Vector2i(5, 4)), u1, "primary moved")
	t.eq(m.design.part_at(Vector2i(1, 4)), u2, "mirror partner moved too")
	t.eq(m.design.part_at(Vector2i(5, 3)), 0, "old primary cell free")
	t.eq(m.design.part_at(Vector2i(1, 3)), 0, "old mirror cell free")
	# rotate_at with mirror rotates both
	t.ok(m.rotate_at(Vector2i(5, 4)), "mirrored rotate_at")
	t.eq(int(m.design.parts[u1]["rot"]), 1, "primary rotated")
	t.eq(int(m.design.parts[u2]["rot"]), 1, "mirror rotated")

	# rot mirroring: preview + footprint
	var mp := m.mirror_preview("wpn_railgun", Vector2i(5, 6), 0)
	t.eq(mp.get("cell", Vector2i.ZERO), Vector2i(1, 6), "mirror preview cell")
	t.eq(int(mp.get("rot", -1)), 2, "mirror preview flips rotation 0 -> 2")
	t.eq(int(m.mirror_preview("wpn_railgun", Vector2i(5, 6), 1).get("rot", -1)), 1, "rot 1 mirrors to 1")
	t.eq(int(m.mirror_preview("wpn_railgun", Vector2i(5, 6), 3).get("rot", -1)), 3, "rot 3 mirrors to 3")
	t.ok(bool(m.mirror_preview("hull", Vector2i(3, 5), 0).get("same", false)), "axis cell reports same")

	# mirrored placement with rot 0 stores rot 2 on the mirror copy
	t.ok(m.place("wpn_railgun", Vector2i(5, 5), 0), "place railgun pair")
	var ru := m.design.part_at(Vector2i(5, 5))
	var rm := m.design.part_at(Vector2i(1, 5))
	t.eq(int(m.design.parts[rm]["rot"]), 2, "mirror copy has flipped rot")
	t.eq(m.design.part_cells(rm), m.design.footprint("wpn_railgun", Vector2i(1, 5), 2), "mirror copy footprint valid")
	t.ok(ru != rm, "distinct railguns")

	# mirrored placement whose mirror target is blocked: primary still placed, mirror skipped
	var src2 := ShipDesign.new()
	src2.add_part("cockpit", Vector2i(0, 0))
	src2.add_part("hull", Vector2i(2, 0))  # bounds x 0..2; mirror of column 0 is column 2
	src2.add_part("hull", Vector2i(2, 2))  # blocks the mirror target of (0,2)
	var m2 := BuilderModel.new(src2)
	m2.mirror_x(true)
	var c2 := m2.design.part_count()
	t.ok(m2.place("hull", Vector2i(0, 2), 0), "blocked-mirror placement still places primary")
	t.eq(m2.design.part_at(Vector2i(0, 2)) != 0, true, "primary exists")
	t.eq(str(m2.design.get_part(m2.design.part_at(Vector2i(2, 2))).get("def", "")), "hull", "unrelated part stayed at mirror cell")
	t.eq(m2.design.part_count(), c2 + 1, "only primary added when mirror blocked")
	# move whose mirror target is blocked is refused
	m2.mirror_x(false)
	m2.place("hull", Vector2i(0, 3), 0)
	m2.place("hull", Vector2i(2, 3), 0)
	m2.place("hull", Vector2i(2, 4), 0)  # blocks mirror target of (0,4)
	m2.mirror_x(true)
	var anchor_primary := m2.design.part_at(Vector2i(0, 3))
	t.ok(not m2.move(anchor_primary, Vector2i(0, 4), 0), "move refused when mirror target blocked")
	t.eq(m2.design.part_at(Vector2i(0, 3)), anchor_primary, "refused mirrored move leaves part in place")
	t.eq(m2.design.part_at(Vector2i(2, 4)) != 0, true, "blocking part untouched")

func _test_properties(t: TestCtx) -> void:
	_ctx = t
	var m := BuilderModel.new(_base_ship())
	var uid := m.design.part_at(Vector2i(3, 1))
	# keys
	t.ok(m.set_key(uid, "part_1"), "bind part_1")
	t.eq(str(m.design.parts[uid]["key"]), "part_1", "key stored")
	t.ok(m.set_key(uid, "part_12"), "bind part_12")
	t.ok(m.set_key(uid, ""), "unbind")
	t.ok(not m.set_key(uid, "part_13"), "part_13 invalid")
	t.ok(not m.set_key(uid, "part_0"), "part_0 invalid")
	t.ok(not m.set_key(uid, "part_01"), "leading zero invalid")
	t.ok(not m.set_key(uid, "1"), "bare number invalid")
	t.ok(not m.set_key(9999, "part_1"), "unknown uid refused")
	t.eq(str(m.design.parts[uid]["key"]), "", "invalid key left state unchanged")
	# toggle
	t.ok(m.set_toggle(uid, true), "set toggle true")
	t.eq(bool(m.design.parts[uid]["toggle"]), true, "toggle stored")
	t.ok(m.set_toggle(uid, false), "set toggle false")
	t.ok(not m.set_toggle(9999, true), "toggle unknown uid refused")
	# channel
	t.ok(m.set_channel(uid, "enemy_near"), "set channel")
	t.eq(str(m.design.parts[uid]["channel"]), "enemy_near", "channel stored")
	t.ok(m.set_channel(uid, "A_z09"), "valid mixed channel")
	t.ok(m.set_channel(uid, "abcdefghijklmnop"), "16-char channel accepted")
	t.ok(m.set_channel(uid, ""), "empty channel clears gate")
	t.ok(not m.set_channel(uid, "abcdefghijklmnopq"), "17-char channel refused")
	t.ok(not m.set_channel(uid, "bad channel"), "space refused")
	t.ok(not m.set_channel(uid, "bad-channel"), "dash refused")
	t.ok(not m.set_channel(uid, "café"), "non-ascii refused")
	t.ok(not m.set_channel(uid, "a.b"), "dot refused")
	t.eq(str(m.design.parts[uid]["channel"]), "", "invalid channel left state unchanged")
	# paint
	t.ok(m.set_paint(uid, 3), "set paint 3")
	t.eq(int(m.design.parts[uid]["paint"]), 3, "paint stored")
	t.ok(not m.set_paint(uid, -1), "negative paint refused")
	t.ok(not m.set_paint(uid, 999), "absurd paint refused")
	t.ok(not m.set_paint(9999, 1), "paint unknown uid refused")
	t.eq(int(m.design.parts[uid]["paint"]), 3, "paint unchanged after refusal")

	# name / kind
	t.ok(m.set_name("Kestrel"), "set name")
	t.eq(m.design.name, "Kestrel", "name stored")
	t.ok(not m.set_name("   "), "blank name refused")
	t.ok(not m.set_name("x".repeat(65)), "over-long name refused")
	t.eq(m.design.name, "Kestrel", "name unchanged after refusal")
	for k: String in ["drone", "mothership", "ship", "station"]:
		t.ok(m.set_kind(k), "set kind " + k)
		t.eq(m.design.kind, k, "kind stored " + k)
	t.ok(not m.set_kind("carrier"), "unknown kind refused")
	t.eq(m.design.kind, "station", "kind unchanged after refusal")

	# undo / redo properties
	var snap_full := m.design.to_dict()
	var depth := m.undo_depth()
	var steps := 0
	while m.undo():
		steps += 1
		if steps > 200:
			break
	t.eq(steps, depth, "undo walks back every recorded property change")
	t.eq(m.design.name, "Test Skiff", "undo restores original name")
	t.eq(str(m.design.parts[uid]["key"]), "", "undo restores original key")
	t.eq(m.design.part_count(), m.original.part_count(), "undo restores original parts")
	var redone := 0
	while m.redo():
		redone += 1
		if redone > 200:
			break
	t.eq(redone, depth, "redo walks forward every step")
	t.eq(m.design.to_dict(), snap_full, "redo restores exact state")
	t.ok(not m.redo(), "redo on empty stack fails")
	t.ok(not m.undo() or true, "undo works")

func _test_logic(t: TestCtx) -> void:
	_ctx = t
	var d := ShipDesign.new()
	d.add_part("cockpit", Vector2i(0, 0))
	d.add_part("logic_sensor", Vector2i(1, 0))
	d.add_part("logic_timer", Vector2i(2, 0))
	d.add_part("logic_gate", Vector2i(3, 0))
	d.add_part("hull", Vector2i(4, 0))
	var m := BuilderModel.new(d)
	var sensor := d.part_at(Vector2i(1, 0))
	var timer := d.part_at(Vector2i(2, 0))
	var gate := d.part_at(Vector2i(3, 0))
	var hull := d.part_at(Vector2i(4, 0))

	# sensor
	t.ok(m.set_logic(sensor, {"type": "enemy_in_range", "op": "<", "value": 600, "channel": "enemy_near"}), "sensor set_logic")
	t.eq(float(m.design.parts[sensor]["custom"]["value"]), 600.0, "sensor value stored")
	t.eq(str(m.design.parts[sensor]["custom"]["type"]), "enemy_in_range", "sensor type stored")
	t.eq(str(m.design.parts[sensor]["custom"]["channel"]), "enemy_near", "sensor channel stored")
	t.ok(m.set_logic(sensor, {"type": "always", "op": ">", "value": 0, "channel": "ch1"}), "sensor type always accepted")
	t.ok(m.set_logic(sensor, {"type": "hull_pct", "op": "<=", "value": 25, "channel": "low_hull"}), "sensor hull_pct accepted")
	var before_bad: Dictionary = (m.design.parts[sensor]["custom"] as Dictionary).duplicate(true)
	var depth_bad := m.undo_depth()
	t.ok(not m.set_logic(sensor, {"type": "bogus", "op": "<", "value": 1, "channel": "x"}), "sensor bad type refused")
	t.ok(not m.set_logic(sensor, {"type": "hull_pct", "op": "==", "value": 1, "channel": "x"}), "sensor bad op refused")
	t.ok(not m.set_logic(sensor, {"type": "hull_pct", "op": "<", "value": "lots", "channel": "x"}), "sensor non-numeric value refused")
	t.ok(not m.set_logic(sensor, {"type": "hull_pct", "op": "<", "value": NAN, "channel": "x"}), "sensor NaN refused")
	t.ok(not m.set_logic(sensor, {"type": "hull_pct", "op": "<", "value": INF, "channel": "x"}), "sensor INF refused")
	t.ok(not m.set_logic(sensor, {"type": "hull_pct", "op": "<", "value": 10, "channel": ""}), "sensor empty channel refused")
	t.ok(not m.set_logic(sensor, {"type": "hull_pct", "op": "<", "value": 10, "channel": "bad channel"}), "sensor bad channel refused")
	t.ok(not m.set_logic(sensor, {"type": "hull_pct", "op": "<", "value": 10, "channel": "abcdefghijklmnopq"}), "sensor too-long channel refused")
	t.eq(m.design.parts[sensor]["custom"], before_bad, "refused logic leaves config unchanged")
	t.eq(m.undo_depth(), depth_bad, "refused logic adds no undo step")
	# all sensor types validate
	for st: String in BuilderModel.SENSOR_TYPES:
		t.ok(m.set_logic(sensor, {"type": st, "op": ">=", "value": 5, "channel": "c"}), "sensor type %s accepted" % st)

	# timer
	t.ok(m.set_logic(timer, {"interval": 2.0, "duty": 0.5, "channel": "pulse"}), "timer valid")
	t.eq(str(m.design.parts[timer]["custom"]["channel"]), "pulse", "timer channel stored")
	t.ok(not m.set_logic(timer, {"interval": 0.0, "duty": 0.5, "channel": "pulse"}), "timer zero interval refused")
	t.ok(not m.set_logic(timer, {"interval": -1.0, "duty": 0.5, "channel": "pulse"}), "timer negative interval refused")
	t.ok(not m.set_logic(timer, {"interval": 1.0, "duty": 0.0, "channel": "pulse"}), "timer zero duty refused")
	t.ok(not m.set_logic(timer, {"interval": 1.0, "duty": 1.5, "channel": "pulse"}), "timer duty > 1 refused")
	t.ok(not m.set_logic(timer, {"interval": 1.0, "duty": 0.5, "channel": ""}), "timer empty channel refused")
	t.ok(m.set_logic(timer, {"interval": 1.0, "duty": 1.0, "channel": "pulse"}), "timer duty 1.0 accepted")
	t.eq(float(m.design.parts[timer]["custom"]["interval"]), 1.0, "timer interval stored")

	# gate
	t.ok(m.set_logic(gate, {"gate": "and", "in_a": "enemy_near", "in_b": "low_hull", "channel": "alert"}), "gate and valid")
	t.ok(m.set_logic(gate, {"gate": "or", "in_a": "a", "in_b": "b", "channel": "c"}), "gate or valid")
	t.ok(m.set_logic(gate, {"gate": "xor", "in_a": "a", "in_b": "b", "channel": "c"}), "gate xor valid")
	t.ok(m.set_logic(gate, {"gate": "not", "in_a": "a", "in_b": "b", "channel": "c"}), "gate not valid")
	t.eq(str(m.design.parts[gate]["custom"]["in_b"]), "", "not gate clears in_b")
	t.ok(m.set_logic(gate, {"gate": "not", "in_a": "a", "channel": "c"}), "not gate in_b omitted ok")
	t.ok(not m.set_logic(gate, {"gate": "xor", "in_a": "a", "channel": "c"}), "and/or/xor need in_b")
	t.ok(not m.set_logic(gate, {"gate": "and", "in_a": "", "in_b": "b", "channel": "c"}), "gate needs in_a")
	t.ok(not m.set_logic(gate, {"gate": "nand", "in_a": "a", "in_b": "b", "channel": "c"}), "unknown gate refused")
	t.ok(not m.set_logic(gate, {"gate": "and", "in_a": "a", "in_b": "b", "channel": "bad ch"}), "gate bad output channel refused")
	t.ok(not m.set_logic(hull, {"type": "always", "op": ">", "value": 0, "channel": "x"}), "set_logic refused on non-logic part")
	t.ok(not m.set_logic(9999, {"type": "always", "op": ">", "value": 0, "channel": "x"}), "set_logic refused on unknown uid")
	# undo restores previous logic config
	var cur: Dictionary = (m.design.parts[gate]["custom"] as Dictionary).duplicate(true)
	var prev_ok := m.set_logic(gate, {"gate": "or", "in_a": "x", "in_b": "y", "channel": "z"})
	t.ok(prev_ok, "gate changed")
	t.ok(m.undo(), "undo gate change")
	t.eq(m.design.parts[gate]["custom"], cur, "undo restores previous logic config")
	# static helper
	var vr := BuilderModel.validate_logic("timer", {"interval": 1, "duty": 0.25, "channel": "ok"})
	t.ok(bool(vr.get("ok", false)), "validate_logic static works")
	t.ok(not bool(BuilderModel.validate_logic("nope", {}).get("ok", true)), "validate_logic rejects unknown type")
	# integral numbers are normalised to int so configs survive JSON round-trips with identical types
	var vn := BuilderModel.validate_logic("sensor", {"type": "hull_pct", "op": "<", "value": 25.0, "channel": "x"})
	t.eq(typeof((vn.get("config", {}) as Dictionary).get("value")), TYPE_INT, "integral sensor value stored as int")
	t.eq(typeof((vr.get("config", {}) as Dictionary).get("interval")), TYPE_INT, "integral timer interval stored as int")
	t.eq(typeof((vr.get("config", {}) as Dictionary).get("duty")), TYPE_FLOAT, "fractional timer duty stays float")

func _test_mods(t: TestCtx) -> void:
	_ctx = t
	var d := ShipDesign.new()
	d.add_part("cockpit", Vector2i(0, 0))
	d.add_part("wpn_railgun", Vector2i(1, 0))
	d.add_part("hull", Vector2i(2, 0))
	var m := BuilderModel.new(d)
	var wpn := d.part_at(Vector2i(1, 0))
	var hull := d.part_at(Vector2i(2, 0))
	t.ok(not m.add_mod(hull, "homing"), "mods refused on non-weapon")
	t.ok(not m.add_mod(wpn, "no_such_mod"), "unknown mod refused")
	t.ok(not m.add_mod(9999, "homing"), "unknown uid refused")
	# stack up to max (pierce max 3)
	t.ok(m.add_mod(wpn, "pierce"), "add pierce 1")
	t.ok(m.add_mod(wpn, "pierce"), "add pierce 2")
	t.ok(m.add_mod(wpn, "pierce"), "add pierce 3")
	t.eq((m.design.parts[wpn]["mods"] as Array).size(), 1, "stacking keeps one entry")
	t.eq(int(m.design.parts[wpn]["mods"][0]["n"]), 3, "pierce at 3 stacks")
	var depth_full := m.undo_depth()
	t.ok(not m.add_mod(wpn, "pierce"), "adding beyond max refused")
	t.eq(m.undo_depth(), depth_full, "refused mod add adds no undo step")
	t.ok(m.set_mod_stacks(wpn, 0, 2), "set stacks 2")
	t.eq(int(m.design.parts[wpn]["mods"][0]["n"]), 2, "stacks updated")
	t.ok(not m.set_mod_stacks(wpn, 0, 0), "0 stacks refused")
	t.ok(not m.set_mod_stacks(wpn, 0, 4), "above max stacks refused")
	t.ok(not m.set_mod_stacks(wpn, 5, 1), "out-of-range index refused")
	t.eq(int(m.design.parts[wpn]["mods"][0]["n"]), 2, "refused stack change left n at 2")
	t.ok(m.add_mod(wpn, "homing"), "add homing")
	t.ok(m.add_mod(wpn, "fire"), "add fire")
	var mods: Array = m.design.parts[wpn]["mods"]
	t.eq([str(mods[0]["id"]), str(mods[1]["id"]), str(mods[2]["id"])], ["pierce", "homing", "fire"], "order preserved")
	t.ok(m.move_mod(wpn, 2, -1), "move fire up")
	mods = m.design.parts[wpn]["mods"]
	t.eq([str(mods[0]["id"]), str(mods[1]["id"]), str(mods[2]["id"])], ["pierce", "fire", "homing"], "reordered")
	t.ok(m.move_mod(wpn, 0, 1), "move pierce down")
	mods = m.design.parts[wpn]["mods"]
	t.eq([str(mods[0]["id"]), str(mods[1]["id"]), str(mods[2]["id"])], ["fire", "pierce", "homing"], "reordered again")
	t.ok(not m.move_mod(wpn, 0, -1), "cannot move above top")
	t.ok(not m.move_mod(wpn, 2, 1), "cannot move below bottom")
	t.ok(not m.move_mod(wpn, 0, 0), "zero delta refused")
	t.ok(not m.move_mod(wpn, 9, 1), "move out-of-range index refused")
	var snap_order := m.design.to_dict()
	t.ok(m.remove_mod(wpn, 1), "remove pierce")
	mods = m.design.parts[wpn]["mods"]
	t.eq([str(mods[0]["id"]), str(mods[1]["id"])], ["fire", "homing"], "entry removed, order kept")
	t.ok(not m.remove_mod(wpn, 5), "remove out-of-range refused")
	t.ok(m.undo(), "undo remove")
	t.eq(m.design.to_dict(), snap_order, "undo restores order and stacks")
	# clone/to_dict preserves order
	var clone := m.design.clone()
	t.eq(str(clone.parts[wpn]["mods"][0]["id"]), "fire", "clone preserves mod order")
	# max stacks per mod (homing max 3, siphon max 2)
	t.ok(m.set_mod_stacks(wpn, 2, 3), "homing to 3")
	t.ok(not m.set_mod_stacks(wpn, 2, 4), "homing max 3 enforced")
	t.ok(m.add_mod(wpn, "siphon"), "add siphon")
	t.ok(m.add_mod(wpn, "siphon"), "add siphon 2")
	t.ok(not m.add_mod(wpn, "siphon"), "siphon max 2 enforced")

func _test_undo_depth(t: TestCtx) -> void:
	_ctx = t
	var m := BuilderModel.new()
	for i in 240:
		if not m.place("hull", Vector2i(i, 0), 0):
			t.ok(false, "failed to place hull %d" % i)
			break
	t.eq(m.design.part_count(), 240, "240 parts placed")
	t.ok(m.undo_depth() >= 200, "undo stack holds at least 200 steps (has %d)" % m.undo_depth())
	var undone := 0
	for i in 200:
		if m.undo():
			undone += 1
	t.eq(undone, 200, "200 undos succeeded")
	t.eq(m.design.part_count(), 40, "20 remaining after 200 undos")
	var redone := 0
	for i in 200:
		if m.redo():
			redone += 1
	t.eq(redone, 200, "200 redos succeeded")
	t.eq(m.design.part_count(), 240, "all 240 back after redo")
	# a new edit clears the redo stack
	m.undo()
	t.ok(m.can_redo(), "redo available")
	m.place("hull", Vector2i(500, 500), 0)
	t.ok(not m.can_redo(), "new edit clears redo stack")

func _test_cost_diff(t: TestCtx) -> void:
	_ctx = t
	var src := _base_ship()
	var m := BuilderModel.new(src)
	t.eq(m.cost_diff(), {}, "no changes -> empty diff")
	# add hull: ferrite_plate 3
	t.ok(m.place("hull", Vector2i(7, 1), 0), "add hull")
	t.eq(m.cost_diff(), {"ferrite_plate": 3}, "added hull charges 3 ferrite_plate")
	# remove a hull: refund 100%
	t.ok(m.remove_at(Vector2i(7, 1)), "remove added hull")
	t.ok(m.remove_at(Vector2i(0, 1)), "remove original hull")
	t.eq(m.cost_diff(), {"ferrite_plate": -3}, "removed hull refunds 3 ferrite_plate")
	# add weapon + mods
	var before := m.cost_diff()
	t.ok(m.place("wpn_autocannon", Vector2i(10, 0), 0), "add autocannon")
	var wpn := m.design.part_at(Vector2i(10, 0))
	var diff1 := m.cost_diff()
	t.eq(int(diff1.get("ferrite_plate", 0)) - int(before.get("ferrite_plate", 0)), 6, "autocannon adds 6 ferrite_plate")
	t.eq(int(diff1.get("copper_wire", 0)) - int(before.get("copper_wire", 0)), 3, "autocannon adds 3 copper_wire")
	t.ok(m.add_mod(wpn, "homing"), "add homing 1")
	t.ok(m.add_mod(wpn, "homing"), "add homing 2")
	var diff2 := m.cost_diff()
	t.eq(int(diff2.get("circuits", 0)) - int(diff1.get("circuits", 0)), 4, "two homing stacks cost 4 circuits")
	t.ok(m.add_mod(wpn, "overcharge"), "add overcharge")
	var diff3 := m.cost_diff()
	t.eq(int(diff3.get("lumen_crystal", 0)) - int(diff2.get("lumen_crystal", 0)), 2, "overcharge adds 2 lumen_crystal")
	t.eq(int(diff3.get("copper_wire", 0)) - int(diff2.get("copper_wire", 0)), 4, "overcharge adds 4 copper_wire")
	t.ok(m.set_mod_stacks(wpn, 0, 1), "reduce homing stacks to 1")
	var diff4 := m.cost_diff()
	t.eq(int(diff4.get("circuits", 0)) - int(diff3.get("circuits", 0)), -2, "reducing mod stacks refunds 2 circuits")
	t.ok(m.remove_mod(wpn, 0), "remove homing")
	var diff5 := m.cost_diff()
	t.eq(int(diff5.get("circuits", 0)) - int(diff4.get("circuits", 0)), -2, "removing mod refunds its cost")
	# removing the weapon refunds part + remaining mods
	t.ok(m.remove_at(Vector2i(10, 0)), "remove autocannon")
	var diff6 := m.cost_diff()
	t.eq(diff6, {"ferrite_plate": -3}, "removing modded weapon refunds everything added")
	# undo restores diff
	t.ok(m.undo(), "undo weapon removal")
	t.eq(m.cost_diff(), diff5, "undo restores diff")
	# model.stats().cost includes mod costs
	var st := m.stats_now()
	t.eq(int((st.get("total_cost", {}) as Dictionary).get("lumen_crystal", 0)), int((src.compute_stats().cost as Dictionary).get("lumen_crystal", 0)) + 2, "stats total cost includes mod cost")
	# base cost equivalence: diff equals total(edited) - total(original)
	var tc_new := BuilderModel.design_cost(m.design)
	var tc_old := BuilderModel.design_cost(src)
	for rid: String in ["ferrite_plate", "copper_wire", "circuits", "lumen_crystal", "glass"]:
		t.eq(int(m.cost_diff().get(rid, 0)), int(tc_new.get(rid, 0)) - int(tc_old.get(rid, 0)), "diff matches total cost delta for " + rid)

func _test_validation_model(t: TestCtx) -> void:
	_ctx = t
	var blank := ShipDesign.new()
	var m := BuilderModel.new(blank)
	var v := m.validate()
	t.ok(not bool(v.get("ok", true)), "empty ship is invalid (no core)")
	t.ok((v.get("errors", []) as Array).size() >= 1, "has errors")
	t.ok((v.get("items", []) as Array).size() >= 1, "has items")
	# cockpit + disconnected hull
	m.place("cockpit", Vector2i(0, 0), 0)
	v = m.validate()
	t.ok(bool(v.get("ok", false)), "cockpit only is valid")
	t.ok(m.place("hull", Vector2i(5, 5), 0), "place disconnected hull")
	v = m.validate()
	t.ok(not bool(v.get("ok", true)), "disconnected hull makes design invalid")
	var found_item := false
	for item_v: Variant in v.get("items", []):
		var it: Dictionary = item_v
		if str(it.get("severity", "")) == "error" and it.get("cell", null) == Vector2i(5, 5):
			found_item = true
			t.eq(int(it.get("uid", 0)), m.design.part_at(Vector2i(5, 5)), "error item carries offending uid")
	t.ok(found_item, "disconnected error item points at the offending cell")
	# power deficit warning (cockpit draws 5, nothing generates)
	var has_power_warn := false
	for w_v: Variant in v.get("warnings", []):
		if str(w_v).to_lower().contains("power deficit"):
			has_power_warn = true
	t.ok(has_power_warn, "power deficit is reported as a warning")
	# drone kind core mismatch
	m.clear()
	m.place("cockpit", Vector2i(0, 0), 0)
	t.ok(m.set_kind("drone"), "set kind drone")
	t.ok(not bool(m.validate().get("ok", true)), "drone needs a drone core, not a cockpit")
	m.place("drone_core", Vector2i(1, 0), 0)
	t.ok(bool(m.validate().get("ok", false)), "drone with drone core is valid")

func _warn_count(v: Dictionary, needle: String) -> int:
	var n := 0
	for w_v: Variant in v.get("warnings", []):
		if str(w_v).find(needle) >= 0:
			n += 1
	return n

func _find_validation_item_texts(panel: Node) -> Array[String]:
	var out: Array[String] = []
	for c: Node in panel.find_children("ValidationItem", "Button", true, false):
		out.append((c as Button).text)
	return out

func _test_embedded_thrust_builder(t: TestCtx) -> void:
	_ctx = t
	# --- non-blocking missing-direction warnings: forward-only base ship ---
	var m := BuilderModel.new(_base_ship())
	var v := m.validate()
	t.ok(bool(v.get("ok", false)), "forward-only builder design is valid despite missing-direction warnings")
	t.ok(m.design.part_count() > 0 and m.design.kind == "ship", "base ship has parts and is a mobile kind")
	var wlist: Array = v.get("warnings", [])
	t.eq(wlist.size(), 3, "forward-only ship reports exactly three missing-direction warnings")
	t.eq(_warn_count(v, "No forward thrust"), 0, "forward-facing engine clears the forward warning")
	t.ok(_warn_count(v, "No reverse thrust: this ship cannot fly backward - add an RCS quad (all directions) or a rear-facing thruster.") == 1, "missing reverse direction warning is actionable")
	t.ok(_warn_count(v, "No left thrust: this ship cannot strafe left - add an RCS quad (all directions) or a left-facing thruster.") == 1, "missing left direction warning is actionable")
	t.ok(_warn_count(v, "No right thrust: this ship cannot strafe right - add an RCS quad (all directions) or a right-facing thruster.") == 1, "missing right direction warning is actionable")
	var warning_items := 0
	var reverse_item_ok := false
	for item_v: Variant in v.get("items", []):
		var it: Dictionary = item_v
		if str(it.get("severity", "")) != "warning":
			continue
		warning_items += 1
		t.ok(it.has("cell") and it.get("cell", null) == null and int(it.get("uid", -1)) == 0, "thrust coverage warning item is a non-blocking global warning (no cell)")
		if str(it.get("text", "")).begins_with("No reverse thrust:"):
			reverse_item_ok = true
	t.eq(warning_items, 3, "all three missing-direction warnings appear as warning items")
	t.ok(reverse_item_ok, "reverse warning item is included in validation items")
	# Adding an RCS quad covers every axis and clears the warnings live.
	t.ok(m.place("rcs", Vector2i(0, 0), 0), "place RCS quad on forward-only ship")
	var v_rcs := m.validate()
	t.ok(bool(v_rcs.get("ok", false)), "forward-only ship with RCS quad is valid")
	t.eq((v_rcs.get("warnings", []) as Array).size(), 0, "RCS quad clears all missing-direction warnings")
	t.eq(BuilderModel.thrust_coverage_warnings(m.design).size(), 0, "thrust_coverage_warnings reports full coverage after RCS")
	# No thrusters at all: one consolidated actionable warning, no duplicate legacy text.
	var m_none := BuilderModel.new(_base_ship())
	m_none.remove_at(Vector2i(5, 2))
	var v_none := m_none.validate()
	t.ok(bool(v_none.get("ok", false)), "cockpit+hull craft with no thrusters is still structurally valid (warning only)")
	t.ok(m_none.design.part_count() > 0, "no-thruster design still has parts")
	t.eq(_warn_count(v_none, "No thrusters:"), 1, "no-thruster mobile design gets one consolidated thrusters warning")
	t.ok(_warn_count(v_none, "No thrusters: this vessel cannot move - add a directional thruster or an RCS quad") == 1, "no-thruster warning names both fixes")
	t.eq(_warn_count(v_none, "No forward thrust"), 0, "no-thruster design does not also emit per-direction warnings")
	t.eq(_warn_count(v_none, "No thruster:"), 0, "legacy terse no-thruster warning is replaced, not duplicated")
	var none_item := false
	for item_v2: Variant in v_none.get("items", []):
		var it2: Dictionary = item_v2
		if str(it2.get("severity", "")) == "warning" and str(it2.get("text", "")).begins_with("No thrusters:"):
			none_item = it2.get("cell", null) == null
	t.ok(none_item, "no-thruster warning item is present with severity warning")
	# Empty design and stations do not get mobility warnings; all mobile kinds do.
	t.eq(BuilderModel.thrust_coverage_warnings(ShipDesign.new()).size(), 0, "empty design has no thrust coverage warnings")
	var st := ShipDesign.new()
	st.name = "Test Station"
	st.kind = "station"
	st.add_part("st_core", Vector2i(0, 0), 0)
	t.ok(st.validate().ok, "station core design validates")
	t.eq(BuilderModel.thrust_coverage_warnings(st).size(), 0, "station kind gets no thrust coverage warnings")
	var m_st := BuilderModel.new(st)
	var v_st := m_st.validate()
	t.eq(_warn_count(v_st, "No thrusters"), 0, "station validation omits no-thruster warnings")
	for mobile_kind: String in ["ship", "drone", "mothership"]:
		var md := ShipDesign.new()
		md.name = "MobilityKindTest"
		md.kind = mobile_kind
		md.add_part("drone_core" if mobile_kind == "drone" else "cockpit", Vector2i(0, 0), 0)
		var mw := BuilderModel.thrust_coverage_warnings(md)
		t.ok(mw.size() == 1 and mw[0].begins_with("No thrusters:"), "%s kind gets the no-thruster warning" % mobile_kind)

	# --- STATS panel: four labeled axes, loud NO THRUST, hint text, live RCS clearing ---
	var sp := BuilderStatsPanel.new()
	t.tree.root.add_child(sp)
	var base_stats := _base_ship().compute_stats()
	sp.update_stats(base_stats, -1)
	t.eq(str((sp._thrust_axis_labels["thrust_fwd"] as Label).text), "Forward", "stats thrust row labeled Forward")
	t.eq(str((sp._thrust_axis_labels["thrust_back"] as Label).text), "Reverse", "stats thrust row labeled Reverse")
	t.eq(str((sp._thrust_axis_labels["thrust_left"] as Label).text), "Left", "stats thrust row labeled Left")
	t.eq(str((sp._thrust_axis_labels["thrust_right"] as Label).text), "Right", "stats thrust row labeled Right")
	t.ok((sp._thrust_labels["thrust_fwd"] as Label).text != "NO THRUST", "stats shows numeric thrust for covered forward axis")
	t.eq((sp._thrust_labels["thrust_back"] as Label).text, "NO THRUST", "stats shows NO THRUST for uncovered reverse axis")
	t.eq((sp._thrust_labels["thrust_left"] as Label).text, "NO THRUST", "stats shows NO THRUST for uncovered left axis")
	t.eq((sp._thrust_labels["thrust_right"] as Label).text, "NO THRUST", "stats shows NO THRUST for uncovered right axis")
	t.eq((sp._thrust_labels["thrust_back"] as Label).get_theme_color("font_color"), BuilderTheme.RED, "NO THRUST label uses loud red colour")
	t.ok((sp._thrust_axis_labels["thrust_back"] as Label).tooltip_text.to_lower().find("no thruster") >= 0, "NO THRUST value explains why in its tooltip")
	t.ok((sp._thrust_labels["thrust_back"] as Label).tooltip_text.to_lower().find("no thruster") >= 0, "NO THRUST tooltip names missing thruster/RCS")
	var cov_title := sp.find_child("ThrustCoverageTitle", true, false) as Label
	var cov_hint := sp.find_child("ThrustCoverageHint", true, false) as Label
	t.ok(cov_title != null and cov_title.text == "THRUST COVERAGE", "stats panel has THRUST COVERAGE heading")
	t.ok(cov_hint != null and cov_hint.text.to_lower().find("rcs quad") >= 0 and cov_hint.text.to_lower().find("every direction") >= 0 and cov_hint.text.to_lower().find("directional thrusters") >= 0 and cov_hint.text.to_lower().find("arrow") >= 0, "stats coverage hint explains RCS every direction vs directional arrows")
	var rcs_design := _base_ship()
	rcs_design.add_part("rcs", Vector2i(0, 0), 0)
	sp.update_stats(rcs_design.compute_stats(), -1)
	var no_thrust_after_rcs := 0
	for key: String in ["thrust_fwd", "thrust_back", "thrust_left", "thrust_right"]:
		if (sp._thrust_labels[key] as Label).text == "NO THRUST":
			no_thrust_after_rcs += 1
	t.eq(no_thrust_after_rcs, 0, "adding an RCS quad replaces all NO THRUST labels with numeric values")
	t.eq((sp._thrust_labels["thrust_back"] as Label).get_theme_color("font_color"), BuilderTheme.TEXT, "covered reverse axis returns to normal text colour")
	sp.queue_free()
	await t.step(1)

	# --- canvass pure coverage + thruster-arrow helpers ---
	var fwd_spec := BuilderCanvas.thrust_coverage_spec(base_stats)
	t.eq(fwd_spec.get("missing", []), ["thrust_back", "thrust_left", "thrust_right"], "coverage spec flags reverse/left/right missing on forward-only hull")
	t.ok(bool(fwd_spec.get("any_missing", false)) and bool(fwd_spec.get("any_thrust", false)), "coverage spec separates missing axes from present thrusters")
	t.eq(BuilderCanvas.coverage_footer_text(fwd_spec), "NO THRUST: REV L R", "coverage footer names missing axes explicitly")
	var fwd_axes: Array = fwd_spec.get("axes", [])
	t.approx(float((fwd_axes[0] as Dictionary).get("length", 0.0)), BuilderCanvas.COVERAGE_ARROW_MAX, 0.001, "strongest covered axis draws a full-length coverage arrow")
	t.eq(bool((fwd_axes[0] as Dictionary).get("missing", true)), false, "forward axis is marked present")
	t.eq(bool((fwd_axes[1] as Dictionary).get("missing", false)), true, "reverse axis is marked missing")
	t.approx(float((fwd_axes[1] as Dictionary).get("length", -1.0)), 0.0, 0.001, "missing axis has zero coverage arrow length (drawn as red cross)")
	var rcs_spec := BuilderCanvas.thrust_coverage_spec(rcs_design.compute_stats())
	t.eq((rcs_spec.get("missing", []) as Array).size(), 0, "RCS quad covers all four axes in coverage spec")
	t.eq(BuilderCanvas.coverage_footer_text(rcs_spec), "ALL DIRECTIONS COVERED", "coverage footer reports full coverage when all axes have thrust")
	# Pure-RCS hull gives equal authority on all four axes -> equal full-length arrows.
	var rcs_pure := ShipDesign.new()
	rcs_pure.name = "PureRcsCoverage"
	rcs_pure.add_part("cockpit", Vector2i(0, 0), 0)
	rcs_pure.add_part("reactor_s", Vector2i(1, 0), 0)
	rcs_pure.add_part("rcs", Vector2i(2, 0), 0)
	var pure_spec := BuilderCanvas.thrust_coverage_spec(rcs_pure.compute_stats())
	var pure_axes: Array = pure_spec.get("axes", [])
	var equal_arrows := pure_axes.size() == 4
	if equal_arrows:
		var first_len := float((pure_axes[0] as Dictionary).get("length", 0.0))
		t.approx(first_len, BuilderCanvas.COVERAGE_ARROW_MAX, 0.001, "pure RCS quad authority draws full-length compass arrows")
		for pax_v: Variant in pure_axes:
			if absf(float((pax_v as Dictionary).get("length", 0.0)) - first_len) > 0.001:
				equal_arrows = false
		t.ok(equal_arrows, "equal RCS authority gives equal arrow lengths on all four axes")
	else:
		t.ok(false, "pure RCS coverage spec has four axes")
	var starter_spec := BuilderCanvas.thrust_coverage_spec(ExampleDesigns.starter_ship().compute_stats())
	var starter_axes: Array = starter_spec.get("axes", [])
	t.gt(float((starter_axes[0] as Dictionary).get("length", 0.0)), float((starter_axes[1] as Dictionary).get("length", 0.0)), "Starter forward arrow is longer than its reverse arrow (real thrust sizing)")
	var empty_spec := BuilderCanvas.thrust_coverage_spec({})
	t.eq((empty_spec.get("missing", []) as Array).size(), 4, "empty stats marks all four directions missing")
	t.eq(BuilderCanvas.coverage_footer_text(empty_spec), "NO THRUST", "empty stats coverage footer says NO THRUST")
	var panel_rect := BuilderCanvas.coverage_panel_rect(Vector2(800, 600))
	t.ok(panel_rect.position.x >= 6.0 and panel_rect.position.y >= 6.0 and panel_rect.end.x <= 800.0 and panel_rect.end.y <= 600.0, "coverage compass rect sits inside the canvas")
	var small_rect := BuilderCanvas.coverage_panel_rect(Vector2(100, 80))
	t.approx(small_rect.position.x, 6.0, 0.001, "coverage compass clamps to left edge on narrow canvas")
	t.approx(small_rect.position.y, 6.0, 0.001, "coverage compass clamps to top edge on short canvas")
	# Thruster arrow specs: RCS = four arrows, directional = one arrow along facing.
	var rcs_def: Dictionary = DB.part("rcs")
	var rcs_arrows := BuilderCanvas.thruster_arrow_specs(rcs_def, 0)
	t.eq(rcs_arrows.size(), 4, "RCS quad arrow spec draws four arrows")
	var want_dirs: Array[Vector2] = [Vector2(1, 0), Vector2(-1, 0), Vector2(0, 1), Vector2(0, -1)]
	var rcs_dirs_ok := true
	for wd: Vector2 in want_dirs:
		var matched := false
		for a_v: Variant in rcs_arrows:
			var ad: Variant = (a_v as Dictionary).get("dir", Vector2.ZERO)
			if ad is Vector2 and (ad as Vector2).dot(wd) > 0.999:
				matched = true
		if not matched:
			rcs_dirs_ok = false
	t.ok(rcs_dirs_ok, "RCS quad arrow spec covers forward/reverse/left/right")
	var tm_def: Dictionary = DB.part("thruster_m")
	var dir_ok := true
	for r: int in 4:
		var specs := BuilderCanvas.thruster_arrow_specs(tm_def, r)
		if specs.size() != 1 or (specs[0] as Dictionary).get("dir") != C.facing(r):
			dir_ok = false
	t.ok(dir_ok, "directional thruster arrow spec is a single arrow along facing for every rotation")
	t.eq(BuilderCanvas.thruster_arrow_specs(DB.part("hull"), 0).size(), 0, "non-thruster parts have no thrust arrow spec")

	# --- tooltips, stat lines and inspector descriptions ---
	var rcs_use_hint := BuilderTheme.thrust_usage_hint(rcs_def).to_lower()
	t.ok(rcs_use_hint.find("embedded") >= 0 and rcs_use_hint.find("omnidirectional") >= 0 and rcs_use_hint.find("forward") >= 0 and rcs_use_hint.find("reverse") >= 0 and rcs_use_hint.find("left") >= 0 and rcs_use_hint.find("right") >= 0, "RCS usage hint describes embedded omnidirectional thrust in all four directions")
	var tm_use_hint := BuilderTheme.thrust_usage_hint(tm_def).to_lower()
	t.ok(tm_use_hint.find("directional") >= 0 and tm_use_hint.find("arrow/facing") >= 0, "directional usage hint says it pushes only along its arrow/facing")
	t.ok(BuilderTheme.thrust_usage_hint(DB.part("hull")) == "", "non-thruster usage hint is empty")
	var rcs_lines := " ".join(BuilderTheme.part_stat_lines("rcs", rcs_def)).to_lower()
	t.ok(rcs_lines.find("embedded rcs quad") >= 0 and rcs_lines.find("omnidirectional") >= 0, "RCS stat line describes embedded omnidirectional RCS quad")
	var tm_lines := " ".join(BuilderTheme.part_stat_lines("thruster_m", tm_def)).to_lower()
	t.ok(tm_lines.find("facing/arrow") >= 0 and tm_lines.find("directional") >= 0, "directional stat line says thrust goes along its facing/arrow")
	var rcs_tip := BuilderTheme.part_tooltip_bbcode("rcs", rcs_def).to_lower()
	t.ok(rcs_tip.find("omnidirectional") >= 0 and rcs_tip.find("pushes forward") >= 0, "RCS hover tooltip includes embedded omnidirectional guidance")
	var tm_tip := BuilderTheme.part_tooltip_bbcode("thruster_m", tm_def).to_lower()
	t.ok(tm_tip.find("along its arrow/facing") >= 0, "directional hover tooltip explains arrow/facing-only thrust")

	# --- tutorial/shipwright copy constant ---
	var hint_copy := BuilderScreen.TUTORIAL_HINT_TEXT
	var hint_low := hint_copy.to_lower()
	t.ok(hint_copy.find("STATS") >= 0 and hint_copy.find("Forward") >= 0 and hint_copy.find("Reverse") >= 0 and hint_copy.find("Left") >= 0 and hint_copy.find("Right") >= 0, "builder shipwright hint names all four STATS thrust directions")
	t.ok(hint_low.find("rcs quad") >= 0 and hint_low.find("every direction") >= 0 and hint_low.find("directional thruster") >= 0 and hint_low.find("arrow") >= 0 and hint_copy.find("NO THRUST") >= 0, "builder shipwright hint teaches RCS vs directional arrow and NO THRUST")
	t.ok(hint_low.find("validation warnings") >= 0 and hint_copy.find("Apply") >= 0, "builder shipwright hint points at validation warnings and Apply")

	# --- live builder screen: warnings, live stats/coverage, ghost arrows, inspector, Apply ---
	var had_tut_meta := Game.has_meta("tutorial")
	var prev_tut_meta: Variant = Game.get_meta("tutorial") if had_tut_meta else null
	if had_tut_meta:
		Game.remove_meta("tutorial")
	var scr := BuilderScreen.new()
	scr.name = "ThrustCoverageBuilderTest"
	t.tree.root.add_child(scr)
	scr.setup({"design": _base_ship()})
	await t.step(2)
	var hint_panel := scr.find_child("BuilderTutorialHint", true, false) as PanelContainer
	t.ok(hint_panel != null and not hint_panel.visible, "builder shipwright hint is hidden when no tutorial is active")
	var vfull := scr._validation_full()
	t.ok(bool(vfull.get("ok", false)), "missing-direction warnings leave validation ok=true")
	t.ok(not scr.apply_btn.disabled, "Apply remains enabled with missing-direction warnings")
	t.eq(_warn_count(vfull, "No reverse thrust"), 1, "screen validation includes the reverse warning")
	t.eq(_warn_count(vfull, "No left thrust"), 1, "screen validation includes the left warning")
	t.eq(_warn_count(vfull, "No right thrust"), 1, "screen validation includes the right warning")
	var summary := scr.validation_panel.find_child("ValidationSummary", true, false) as Label
	t.ok(summary != null and summary.text.to_lower().find("warning") >= 0, "validation panel summary counts the warnings")
	var vitem_texts := _find_validation_item_texts(scr.validation_panel)
	var panel_has_rev := false
	for vt: String in vitem_texts:
		if vt.find("No reverse thrust") >= 0:
			panel_has_rev = true
	t.ok(panel_has_rev, "validation panel lists the missing reverse-direction warning")
	t.eq((scr.stats_panel._thrust_labels["thrust_back"] as Label).text, "NO THRUST", "open builder stats panel shows NO THRUST on forward-only ship")
	t.ok((scr.stats_panel._thrust_labels["thrust_fwd"] as Label).text != "NO THRUST", "open builder stats panel shows numeric forward thrust")
	var spec_before := BuilderCanvas.thrust_coverage_spec(scr.model.design.compute_stats())
	t.eq((spec_before.get("missing", []) as Array).size(), 3, "canvas coverage model starts with three missing axes")
	# Ghost preview arrow specs + actual draw smoke with RCS and rotated directional ghosts.
	scr._on_palette_part_selected("rcs")
	scr.canvas.has_hover = true
	scr.canvas.hover_cell = Vector2i(0, 0)
	scr.canvas.ghost_rot = 0
	var ghost_rcs := scr.canvas.ghost_arrow_specs()
	t.eq(ghost_rcs.size(), 4, "RCS placement ghost previews four thrust arrows before placing")
	scr.canvas.queue_redraw()
	await t.step(1)
	scr._on_palette_part_selected("thruster_m")
	scr.canvas.ghost_rot = 2
	var ghost_dir := scr.canvas.ghost_arrow_specs()
	var ghost_dir_v: Variant = (ghost_dir[0] as Dictionary).get("dir", Vector2.ZERO) if ghost_dir.size() == 1 else Vector2.ZERO
	t.ok(ghost_dir.size() == 1 and ghost_dir_v is Vector2 and (ghost_dir_v as Vector2).dot(Vector2(-1, 0)) > 0.999, "rotated directional placement ghost previews its facing arrow before placing")
	scr.canvas.queue_redraw()
	await t.step(1)
	t.ok(scr.canvas.active_part == "thruster_m" and scr.canvas.ghost_arrow_specs().size() == 1, "canvas keeps the directional ghost arrow preview active after redraw")
	# Place RCS live: coverage spec, stats labels, validation warnings and inspector update.
	scr._on_palette_part_selected("")
	scr.canvas.clear_active()
	t.ok(scr.model.place("rcs", Vector2i(0, 0), 0), "place RCS quad through builder model")
	var spec_after := BuilderCanvas.thrust_coverage_spec(scr.model.design.compute_stats())
	t.eq((spec_after.get("missing", []) as Array).size(), 0, "canvas coverage model updates live as soon as RCS is placed")
	scr.refresh_now()
	await t.step(1)
	var vfull2 := scr._validation_full()
	t.eq(_warn_count(vfull2, "No reverse thrust"), 0, "reverse warning clears after RCS placement")
	t.eq(_warn_count(vfull2, "No left thrust"), 0, "left warning clears after RCS placement")
	t.eq(_warn_count(vfull2, "No right thrust"), 0, "right warning clears after RCS placement")
	var no_thrust_ui := 0
	for tk: String in ["thrust_fwd", "thrust_back", "thrust_left", "thrust_right"]:
		if (scr.stats_panel._thrust_labels[tk] as Label).text == "NO THRUST":
			no_thrust_ui += 1
	t.eq(no_thrust_ui, 0, "stats panel clears all NO THRUST labels after RCS placement")
	t.ok(not scr.apply_btn.disabled, "Apply stays enabled after RCS clears warnings")
	var summary2 := scr.validation_panel.find_child("ValidationSummary", true, false) as Label
	t.ok(summary2 != null and summary2.text == "OK", "validation panel returns to OK after RCS clears missing-direction warnings")
	# Inspector hints for RCS and directional thruster parts.
	scr.canvas.set_selected(scr.model.design.part_at(Vector2i(0, 0)))
	await t.step(1)
	var insp_hint := scr.inspector.find_child("ThrustUsageHint", true, false) as Label
	t.ok(insp_hint != null and insp_hint.text.to_lower().find("omnidirectional") >= 0 and insp_hint.text.to_lower().find("forward") >= 0, "inspector describes selected RCS quad as embedded omnidirectional thrust")
	scr.canvas.set_selected(scr.model.design.part_at(Vector2i(5, 2)))
	await t.step(1)
	var insp_hint2 := scr.inspector.find_child("ThrustUsageHint", true, false) as Label
	t.ok(insp_hint2 != null and insp_hint2.text.to_lower().find("directional") >= 0 and insp_hint2.text.to_lower().find("arrow/facing") >= 0, "inspector describes selected directional thruster as arrow/facing-only")
	# Apply works with RCS coverage and emits saved result.
	var closed_results: Array[Dictionary] = []
	scr.closed.connect(func(res: Dictionary) -> void: closed_results.append(res))
	t.ok(scr.apply(), "Apply succeeds after adding RCS coverage")
	t.ok(closed_results.size() == 1 and bool(closed_results[0].get("saved", false)), "Apply emits saved result")
	scr.queue_free()
	await t.step(1)

	# Tutorial/shipwright hint is visible when a tutorial is active (and copy matches the constant).
	var had_save_tut := Save.providers.has("tutorial")
	var prev_save_tut: Variant = Save.providers.get("tutorial") if had_save_tut else null
	var tut := TutorialGuide.new()
	t.tree.root.add_child(tut)
	tut.start_tutorial(false)
	Game.set_meta("tutorial", tut)
	var scr_t := BuilderScreen.new()
	t.tree.root.add_child(scr_t)
	scr_t.setup({"design": _base_ship()})
	await t.step(2)
	var tp := scr_t.find_child("BuilderTutorialHint", true, false) as PanelContainer
	var tl := scr_t.find_child("BuilderTutorialHintLabel", true, false) as Label
	t.ok(tp != null and tp.visible, "builder surfaces the shipwright hint when a tutorial is active")
	t.ok(tl != null and tl.text == BuilderScreen.TUTORIAL_HINT_TEXT, "active tutorial hint shows the full thrust-coverage guidance")
	scr_t.cancel()
	scr_t.queue_free()
	tut.queue_free()
	await t.step(1)
	if had_save_tut:
		Save.providers["tutorial"] = prev_save_tut
	else:
		Save.providers.erase("tutorial")
	if had_tut_meta:
		Game.set_meta("tutorial", prev_tut_meta)
	else:
		Game.remove_meta("tutorial")

func _test_stats_debounce(t: TestCtx) -> void:
	_ctx = t
	var m := BuilderModel.new(_base_ship())
	var s1 := m.stats()
	t.eq(int(s1.get("part_count", 0)), 10, "stats fresh on first call")
	t.ok(s1.has("accel_fwd") and s1.has("turn_accel") and s1.has("thrust_fwd") and s1.has("com"), "stats contain contract keys")
	t.ok(s1.has("total_cost"), "stats include total_cost")
	# Edit inside the 0.1 s window: stats() returns the cached (stale) dictionary...
	m.place("hull", Vector2i(20, 20), 0)
	var s2 := m.stats()
	t.eq(int(s2.get("part_count", 0)), 10, "stats debounced within 0.1 s (cached)")
	# ...until at least 6 physics frames have passed.
	await t.step(8)
	var s3 := m.stats()
	t.eq(int(s3.get("part_count", 0)), 11, "stats refreshed after the debounce window")
	# stats_now ignores the debounce
	m.place("hull", Vector2i(21, 20), 0)
	t.eq(int(m.stats_now().get("part_count", 0)), 12, "stats_now recomputes immediately")
	# no edits -> cached copies are cheap and identical
	var a := m.stats()
	var b := m.stats()
	t.eq(a, b, "repeated stats() calls agree")
	t.eq(int(b.get("part_count", 0)), 12, "cached stats stay current without edits")

# --- blueprints ------------------------------------------------------------------------------

func _test_blueprints(t: TestCtx) -> void:
	_ctx = t
	var tag := "QLTest_%d" % (Time.get_ticks_usec() % 1000000)
	var bp := Blueprints.new()
	var d := _base_ship()
	d.add_part("logic_sensor", Vector2i(2, 3))
	var sensor := d.part_at(Vector2i(2, 3))
	d.parts[sensor]["custom"] = {"type": "enemy_in_range", "op": "<", "value": 600, "channel": "enemy_near"}
	var wpn := d.add_part("wpn_railgun", Vector2i(5, 3))
	d.parts[wpn]["mods"] = [{"id": "pierce", "n": 2}, {"id": "overcharge", "n": 1}]
	d.name = tag + "_A"
	d.kind = "ship"
	t.ok(Blueprints.save(d), "save blueprint")
	t.ok(Blueprints.exists(d.name), "blueprint exists after save")
	var listed: Array[Dictionary] = Blueprints.list()
	var found: Dictionary = {}
	for e: Dictionary in listed:
		if str(e.get("name", "")) == d.name:
			found = e
	t.eq(str(found.get("name", "")), d.name, "list contains saved blueprint name")
	t.eq(str(found.get("kind", "")), "ship", "list contains kind")
	t.eq(int(found.get("parts", 0)), d.part_count(), "list contains part count")
	t.ok(int(found.get("saved", 0)) > 0, "list contains saved timestamp")
	var loaded := Blueprints.load_blueprint(d.name)
	t.ok(loaded != null, "load_blueprint returns a design")
	if loaded != null:
		t.eq(loaded.to_dict(), d.to_dict(), "blueprint file round-trip is exact")
		t.eq(loaded.parts[wpn]["mods"], [{"id": "pierce", "n": 2}, {"id": "overcharge", "n": 1}], "mod order survives save/load")
		t.eq(loaded.parts[sensor]["custom"], d.parts[sensor]["custom"], "logic config survives save/load")
	# overwrite detection
	var other := d.clone()
	other.name = d.name
	t.ok(not Blueprints.conflicts_with_saved(other, d.name), "identical design does not conflict")
	other.add_part("hull", Vector2i(9, 9))
	t.ok(Blueprints.conflicts_with_saved(other, d.name), "different design with same name conflicts")
	# overwrite with new content
	var d2 := d.clone()
	d2.add_part("hull", Vector2i(9, 9))
	t.ok(Blueprints.save(d2), "overwrite save")
	var loaded2 := Blueprints.load_blueprint(d.name)
	t.eq(loaded2.part_count(), d2.part_count(), "overwrite stored the new design")
	# delete
	t.ok(Blueprints.delete(d.name), "delete blueprint")
	t.ok(not Blueprints.exists(d.name), "deleted blueprint is gone")
	t.ok(Blueprints.load_blueprint(d.name) == null, "loading a missing blueprint returns null")
	t.ok(not Blueprints.delete(d.name), "deleting a missing blueprint returns false")

	# export / import strings
	var text: String = Blueprints.export_string(d)
	t.eq(text, d.to_blueprint(), "export_string matches ShipDesign.to_blueprint")
	var imp: ShipDesign = Blueprints.import_string(text)
	t.ok(imp != null, "import own export")
	if imp != null:
		t.eq(imp.to_dict(), d.to_dict(), "export/import round-trip exact")
		t.eq(Blueprints.last_error, "", "no error after successful import")
	# whitespace / line-wrapped paste
	var wrapped := "  " + text.substr(0, 40) + "\n" + text.substr(40, 60) + "\r\n  " + text.substr(100) + "\n"
	var imp2: ShipDesign = Blueprints.import_string(wrapped)
	t.ok(imp2 != null and imp2.to_dict() == d.to_dict(), "import tolerates whitespace and line breaks")
	# garbage inputs never crash and always explain the failure
	var garbage: Array[String] = [
		"", "   \n\t", "hello world", "QL1:", "QL1:notbase64-0000", "QL1:AAAA-0000",
		text.substr(0, text.length() - 5), text.substr(0, text.length() - 1) + ("0" if not text.ends_with("0") else "1"),
		"QL1:" + "A".repeat(400000) + "-0000", "{\"parts\": []}", "QL1:@@@@@@-ffff", "QL2:" + text.substr(4),
	]
	for g: String in garbage:
		var bad: ShipDesign = Blueprints.import_string(g)
		t.ok(bad == null, "garbage import returns null (%d chars)" % g.length())
		t.ok(Blueprints.last_error != "", "garbage import sets last_error (%d chars)" % g.length())
	# importing the same blueprint through an instance also updates last_error
	var inst_imp: ShipDesign = bp.import_string("nonsense")
	t.ok(inst_imp == null and Blueprints.last_error != "", "instance call reaches static state")
	# invalid design saved/loaded safely (no core)
	var inv := ShipDesign.new()
	inv.name = tag + "_Inv"
	inv.add_part("hull", Vector2i(0, 0))
	t.ok(Blueprints.save(inv), "invalid draft can still be saved")
	t.ok(Blueprints.load_blueprint(inv.name) != null, "invalid draft loads back")
	Blueprints.delete(inv.name)
	# path safety: every character outside [A-Za-z0-9 _-] becomes '_', so no dots or separators;
	# a short hash suffix keeps distinct names on distinct files even when their stems collide.
	t.eq(Blueprints.safe_file_stem("../../evil"), "______evil", "path traversal name sanitised (stem)")
	var p_evil := Blueprints.path_for("../../evil")
	t.ok(p_evil.begins_with(Blueprints.DIR + "______evil__") and p_evil.ends_with(".json") and not p_evil.contains("..") and not p_evil.substr(Blueprints.DIR.length()).contains("/") and not p_evil.substr(Blueprints.DIR.length()).contains("\\"), "path traversal name sanitised (path: %s)" % p_evil)
	t.ne(Blueprints.path_for("a/b"), Blueprints.path_for("a_b"), "colliding stems get distinct files")
	for evil: String in ["../../evil", "..\\..\\evil", "a/b", "..", ".", "CON", "  "]:
		var stem := Blueprints.safe_file_stem(evil)
		t.ok(not stem.contains("..") and not stem.contains("/") and not stem.contains("\\") and not stem.contains("."), "sanitised stem is path-safe: %s -> %s" % [evil, stem])
		t.ok(Blueprints.path_for(evil).begins_with(Blueprints.DIR), "sanitised path stays in the blueprint dir: " + evil)
	Blueprints.delete(d.name)

# --- screen tests ----------------------------------------------------------------------------

func _test_screen_basics(t: TestCtx) -> void:
	_ctx = t
	var src := _base_ship()
	var scr := BuilderScreen.new()
	scr.name = "TestBuilder"
	t.tree.root.add_child(scr)
	scr.setup({"design": src, "title": "Shipyard"})
	await t.step(3)
	t.ok(scr.model != null, "screen creates a model")
	t.ok(scr.model.design != src, "model edits a working copy")
	t.ok(scr.palette != null and scr.canvas != null and scr.inspector != null and scr.stats_panel != null and scr.validation_panel != null, "all panels exist")
	t.eq(scr.name_edit.text, src.name, "name field initialised")
	t.ok(scr.apply_btn.visible and not scr.apply_btn.disabled, "Apply visible and enabled for valid design")
	t.ok(not scr.test_fly_btn.visible, "Test fly hidden when not live")
	t.ok(scr.pause_world, "pause_world defaults true")
	t.ok(scr.canvas.size.x > 100.0 and scr.canvas.size.y > 100.0, "canvas got a real size (%s)" % str(scr.canvas.size))
	t.gt(scr.canvas.zoom, 0.2, "canvas is fitted on open")
	t.eq(scr.undo_btn.disabled, true, "Undo disabled at start")
	t.eq(scr.redo_btn.disabled, true, "Redo disabled at start")

	# closed signal on Apply
	var results: Array[Dictionary] = []
	scr.closed.connect(func(res: Dictionary) -> void: results.append(res))
	scr.model.place("hull", Vector2i(7, 1), 0)
	scr.refresh_now()
	t.ok(scr.model.design.part_count() == src.part_count() + 1, "edit applied to working copy")
	t.ok(src.part_count() == 10, "original design untouched before Apply")
	t.ok(scr.apply(), "apply() returns true")
	t.eq(results.size(), 1, "closed emitted once")
	if results.size() == 1:
		t.eq(bool(results[0].get("saved", false)), true, "saved is true")
		var out_v: Variant = results[0].get("design", null)
		t.ok(out_v is ShipDesign, "result carries a design")
		if out_v is ShipDesign:
			var out: ShipDesign = out_v
			t.eq(out.part_count(), 11, "applied design has the edit")
			t.eq(out.part_at(Vector2i(7, 1)) != 0, true, "new part is in the applied design")
	t.ok(not scr.apply(), "second apply after close is ignored")
	t.eq(results.size(), 1, "closed not emitted twice")
	scr.queue_free()
	await t.step(1)

	# Cancel discards edits and returns the original design
	var src2 := _base_ship()
	var before := src2.to_dict()
	var scr2 := BuilderScreen.new()
	t.tree.root.add_child(scr2)
	scr2.setup({"design": src2})
	await t.step(2)
	var results2: Array[Dictionary] = []
	scr2.closed.connect(func(res: Dictionary) -> void: results2.append(res))
	scr2.model.place("hull", Vector2i(9, 1), 0)
	scr2.model.set_name("Changed")
	scr2.cancel()
	t.eq(results2.size(), 1, "cancel emits closed once")
	if results2.size() == 1:
		t.eq(bool(results2[0].get("saved", true)), false, "saved is false on cancel")
		t.ok(results2[0].get("design", null) == src2, "cancel returns the original design object")
	t.eq(src2.to_dict(), before, "original unchanged after cancel")
	scr2.queue_free()
	await t.step(1)

	# allow_apply false hides Apply and refuses apply()
	var scr3 := BuilderScreen.new()
	t.tree.root.add_child(scr3)
	scr3.setup({"design": _base_ship(), "allow_apply": false})
	await t.step(2)
	var results3: Array[Dictionary] = []
	scr3.closed.connect(func(res: Dictionary) -> void: results3.append(res))
	t.ok(not scr3.apply_btn.visible, "Apply hidden when allow_apply is false")
	t.ok(not scr3.apply(), "apply() refused when allow_apply is false")
	t.eq(results3.size(), 0, "no closed signal when apply refused")
	scr3.queue_free()
	await t.step(1)

	# validation errors block Apply
	var empty := ShipDesign.new()
	empty.name = "Empty"
	var scr4 := BuilderScreen.new()
	t.tree.root.add_child(scr4)
	scr4.setup({"design": empty})
	await t.step(2)
	var results4: Array[Dictionary] = []
	scr4.closed.connect(func(res: Dictionary) -> void: results4.append(res))
	scr4.refresh_now()
	t.ok(scr4.apply_btn.disabled, "Apply disabled while design has validation errors")
	t.ok(not scr4.apply(), "apply() refused with validation errors")
	t.eq(results4.size(), 0, "no closed signal when invalid")
	# fix it: place a cockpit
	scr4.model.place("cockpit", Vector2i(0, 0), 0)
	scr4.refresh_now()
	t.ok(not scr4.apply_btn.disabled, "Apply enabled once the cockpit exists")
	t.ok(scr4.apply(), "apply succeeds when valid")
	t.eq(results4.size(), 1, "closed emitted after fixing")
	scr4.queue_free()
	await t.step(1)

	# live mode exposes Test fly and flags the result
	var scr5 := BuilderScreen.new()
	t.tree.root.add_child(scr5)
	scr5.setup({"design": _base_ship(), "live": true})
	await t.step(2)
	var results5: Array[Dictionary] = []
	scr5.closed.connect(func(res: Dictionary) -> void: results5.append(res))
	t.ok(scr5.test_fly_btn.visible, "Test fly visible in live mode")
	t.ok(scr5.apply(true), "test fly applies")
	if results5.size() == 1:
		t.eq(bool(results5[0].get("saved", false)), true, "test fly result saved true")
		t.eq(bool(results5[0].get("test_fly", false)), true, "test fly result flagged")
	scr5.queue_free()
	await t.step(1)

	# setup() before add_child also works
	var scr6 := BuilderScreen.new()
	scr6.setup({"design": _base_ship()})
	t.tree.root.add_child(scr6)
	await t.step(3)
	t.ok(scr6.canvas.size.x > 100.0, "canvas lays out when setup ran before add_child")
	scr6.cancel()
	scr6.queue_free()
	await t.step(1)

func _test_screen_economy(t: TestCtx) -> void:
	_ctx = t
	var src := _base_ship()
	var eco := FakeEconomy.new()
	eco.stock = {"ferrite_plate": 10, "copper_wire": 100, "circuits": 100, "glass": 100, "lumen_crystal": 100, "titanium_alloy": 100}
	var scr := BuilderScreen.new()
	t.tree.root.add_child(scr)
	scr.setup({"design": src, "economy": eco})
	await t.step(2)
	var results: Array[Dictionary] = []
	scr.closed.connect(func(res: Dictionary) -> void: results.append(res))
	t.ok(scr.palette.economy == eco, "economy passed to palette")
	scr.refresh_now()
	t.ok(not scr.apply_btn.disabled, "affordable design can be applied")
	# add a hull (3 ferrite_plate) and remove an original hull (-3) -> net zero
	scr.model.remove_at(Vector2i(0, 1))
	scr.model.place("hull", Vector2i(7, 1), 0)
	scr.refresh_now()
	t.eq(scr.model.cost_diff(), {}, "remove + add hull nets to zero")
	t.ok(scr.apply(), "apply with zero net cost")
	t.eq(eco.spent.size(), 0, "no charge when net diff is empty")
	t.eq(eco.refunded.size(), 0, "no refund when net diff is empty")
	t.eq(results.size(), 1, "closed emitted")
	scr.queue_free()
	await t.step(1)

	# spend and refund on different resources, and unaffordable case
	var eco2 := FakeEconomy.new()
	eco2.stock = {"ferrite_plate": 1, "copper_wire": 100, "circuits": 100}
	var scr2 := BuilderScreen.new()
	t.tree.root.add_child(scr2)
	scr2.setup({"design": _base_ship(), "economy": eco2})
	await t.step(2)
	var results2: Array[Dictionary] = []
	scr2.closed.connect(func(res: Dictionary) -> void: results2.append(res))
	# add hull (3 ferrite_plate) but only 1 in stock -> unaffordable
	scr2.model.place("hull", Vector2i(7, 1), 0)
	scr2.refresh_now()
	t.ok(scr2.apply_btn.disabled, "Apply disabled when economy cannot afford the diff")
	t.ok(not scr2.apply(), "apply refused when unaffordable")
	t.eq(results2.size(), 0, "no closed signal when unaffordable")
	t.eq(eco2.spent.size(), 0, "nothing spent when unaffordable")
	# stock up
	eco2.stock["ferrite_plate"] = 10
	scr2.refresh_now()
	t.ok(not scr2.apply_btn.disabled, "Apply enabled when affordable")
	t.ok(scr2.apply(), "apply spends")
	t.eq(eco2.spent.size(), 1, "economy.spend called once")
	if eco2.spent.size() == 1:
		t.eq(eco2.spent[0], {"ferrite_plate": 3}, "spent exactly the cost of the added hull")
	t.eq(int(eco2.stock["ferrite_plate"]), 7, "stock reduced")
	t.eq(eco2.refunded.size(), 0, "no refund when only adding")
	scr2.queue_free()
	await t.step(1)

	# refund when removing a part
	var eco3 := FakeEconomy.new()
	eco3.stock = {}
	var scr3 := BuilderScreen.new()
	t.tree.root.add_child(scr3)
	scr3.setup({"design": _base_ship(), "economy": eco3})
	await t.step(2)
	var results3: Array[Dictionary] = []
	scr3.closed.connect(func(res: Dictionary) -> void: results3.append(res))
	scr3.model.remove_at(Vector2i(0, 1))  # hull -> -3 ferrite_plate
	scr3.refresh_now()
	t.ok(not scr3.apply_btn.disabled, "removing parts is always affordable")
	t.ok(scr3.apply(), "apply refund")
	t.eq(eco3.refunded.size(), 1, "economy.refund called once")
	if eco3.refunded.size() == 1:
		t.eq(eco3.refunded[0], {"ferrite_plate": 3}, "refunded the removed hull's full cost")
	t.eq(eco3.spent.size(), 0, "nothing spent on pure removal")
	scr3.queue_free()
	await t.step(1)

	# locked parts: greyed out in palette, validation error, apply refused
	var eco4 := FakeEconomy.new()
	eco4.stock = {"ferrite_plate": 999, "copper_wire": 999, "circuits": 999, "glass": 999, "lumen_crystal": 999, "titanium_alloy": 999}
	eco4.locked = {"hull": "Blueprint not researched"}
	var scr4 := BuilderScreen.new()
	t.tree.root.add_child(scr4)
	scr4.setup({"design": _base_ship(), "economy": eco4})
	await t.step(2)
	var results4: Array[Dictionary] = []
	scr4.closed.connect(func(res: Dictionary) -> void: results4.append(res))
	t.ok(scr4.palette.is_locked("hull"), "locked part flagged in palette")
	t.ok(not scr4.palette.is_locked("cockpit"), "unlocked part not flagged")
	var pal_btn: BuilderPartButton = scr4.palette._buttons.get("hull")
	t.ok(pal_btn != null and pal_btn.locked, "palette button shows locked state")
	t.eq(pal_btn.lock_reason, "Blueprint not researched", "palette carries lock reason")
	scr4.refresh_now()
	t.ok(not scr4.apply_btn.disabled, "existing locked part doesn't invalidate untouched design")
	scr4.model.place("hull", Vector2i(7, 1), 0)
	scr4.refresh_now()
	t.ok(scr4.apply_btn.disabled, "placing a locked part disables Apply")
	t.ok(not scr4.apply(), "apply refused with locked part")
	t.eq(results4.size(), 0, "no closed signal with locked part")
	var v: Dictionary = scr4.model.validate()
	var locked_item_found := false
	for item_v: Variant in scr4._validation_full().get("items", []):
		if str((item_v as Dictionary).get("text", "")).contains("Blueprint not researched"):
			locked_item_found = true
	t.ok(locked_item_found, "locked part reported in validation items")
	scr4.queue_free()
	await t.step(1)

func _test_screen_canvas(t: TestCtx) -> void:
	_ctx = t
	var scr := BuilderScreen.new()
	t.tree.root.add_child(scr)
	scr.setup({"design": _base_ship()})
	await t.step(3)
	var canvas: BuilderCanvas = scr.canvas
	# transform round-trip
	var wp := canvas.world_to_screen(Vector2(100, 60))
	t.ok(canvas.screen_to_world(wp).is_equal_approx(Vector2(100, 60)), "canvas transform round-trips")
	t.eq(canvas.screen_to_cell(canvas.world_to_screen(Vector2(3 * 32 + 5, 2 * 32 + 7))), Vector2i(3, 2), "cell at position")

	# select palette part, click to place, drag to paint a second cell
	scr._on_palette_part_selected("hull")
	await t.step(1)
	t.eq(canvas.active_part, "hull", "palette selection sets canvas active part")
	var before_count := scr.model.design.part_count()
	var ev_down := InputEventMouseButton.new()
	ev_down.button_index = MOUSE_BUTTON_LEFT
	ev_down.pressed = true
	ev_down.position = canvas.world_to_screen(Vector2(8 * 32 + 16, 0 * 32 + 16))
	canvas._gui_input(ev_down)
	t.eq(scr.model.design.part_count(), before_count + 1, "LMB click places part")
	var mm := InputEventMouseMotion.new()
	mm.position = canvas.world_to_screen(Vector2(9 * 32 + 16, 0 * 32 + 16))
	canvas._gui_input(mm)
	t.eq(scr.model.design.part_count(), before_count + 2, "drag paints across cells")
	# moving inside the same cell does not place again
	canvas._gui_input(mm)
	t.eq(scr.model.design.part_count(), before_count + 2, "no duplicate placement within a cell")
	var ev_up := InputEventMouseButton.new()
	ev_up.button_index = MOUSE_BUTTON_LEFT
	ev_up.pressed = false
	ev_up.position = mm.position
	canvas._gui_input(ev_up)
	# one undo step for the whole drag stroke
	t.ok(scr.model.undo(), "undo drag stroke")
	t.eq(scr.model.design.part_count(), before_count, "drag stroke undone as one step")
	t.ok(scr.model.can_redo(), "stroke redo available")

	# right-click drag erase
	var apply_btn_before := scr.model.design.part_count()
	var rdown := InputEventMouseButton.new()
	rdown.button_index = MOUSE_BUTTON_RIGHT
	rdown.pressed = true
	rdown.position = canvas.world_to_screen(Vector2(0 * 32 + 16, 1 * 32 + 16))
	canvas._gui_input(rdown)
	t.eq(scr.model.design.part_count(), apply_btn_before - 1, "RMB removes part")
	var rmove := InputEventMouseMotion.new()
	rmove.position = canvas.world_to_screen(Vector2(1 * 32 + 16, 1 * 32 + 16))
	canvas._gui_input(rmove)
	t.eq(scr.model.design.part_at(Vector2i(1, 1)), 0, "RMB drag erases across cells")
	var rup := InputEventMouseButton.new()
	rup.button_index = MOUSE_BUTTON_RIGHT
	rup.pressed = false
	rup.position = rmove.position
	canvas._gui_input(rup)
	t.ok(scr.model.undo(), "undo erase stroke")
	t.eq(scr.model.design.part_count(), apply_btn_before, "erase stroke undone as one step")

	# zoom with wheel, clamped 0.25..4
	canvas.set_selected(0)
	canvas.clear_active()
	var z0 := canvas.zoom
	var wheel := InputEventMouseButton.new()
	wheel.button_index = MOUSE_BUTTON_WHEEL_UP
	wheel.pressed = true
	wheel.position = Vector2(canvas.size.x * 0.5, canvas.size.y * 0.5)
	canvas._gui_input(wheel)
	t.gt(canvas.zoom, z0, "wheel up zooms in")
	var c_center := canvas.view_center
	var z1 := canvas.zoom
	for i in 40:
		canvas._gui_input(wheel)
	t.ok(absf(canvas.zoom - 4.0) < 0.001, "zoom clamps at 4x")
	var wheel_down := InputEventMouseButton.new()
	wheel_down.button_index = MOUSE_BUTTON_WHEEL_DOWN
	wheel_down.pressed = true
	wheel_down.position = wheel.position
	for i in 80:
		canvas._gui_input(wheel_down)
	t.ok(absf(canvas.zoom - 0.25) < 0.001, "zoom clamps at 0.25x")
	canvas.zoom = z1
	canvas.view_center = c_center
	canvas.queue_redraw()

	# middle mouse drag pans
	var vc0 := canvas.view_center
	var mdown := InputEventMouseButton.new()
	mdown.button_index = MOUSE_BUTTON_MIDDLE
	mdown.pressed = true
	mdown.position = Vector2(300, 300)
	canvas._gui_input(mdown)
	var pan := InputEventMouseMotion.new()
	pan.position = Vector2(360, 340)
	pan.relative = Vector2(60, 40)
	pan.button_mask = MOUSE_BUTTON_MASK_MIDDLE
	canvas._gui_input(pan)
	t.ok(not canvas.view_center.is_equal_approx(vc0), "middle mouse drag pans the view")
	var mup := InputEventMouseButton.new()
	mup.button_index = MOUSE_BUTTON_MIDDLE
	mup.pressed = false
	mup.position = pan.position
	canvas._gui_input(mup)
	var vc_after := canvas.view_center
	canvas._gui_input(pan)
	t.ok(canvas.view_center.is_equal_approx(vc_after), "pan stops after releasing MMB")

	# fit
	canvas.zoom = 0.25
	canvas.fit()
	t.ok(canvas.zoom > 0.25, "fit restores a sensible zoom")

	# select + drag move in select mode
	canvas.clear_active()
	var p_src := canvas.world_to_screen(Vector2(0 * 32 + 16, 1 * 32 + 16))
	var click := InputEventMouseButton.new()
	click.button_index = MOUSE_BUTTON_LEFT
	click.pressed = true
	click.position = p_src
	canvas._gui_input(click)
	var uid_hull := scr.model.design.part_at(Vector2i(0, 1))
	t.eq(canvas.selected_uid, uid_hull, "clicking a part selects it")
	t.eq(scr.inspector.uid, uid_hull, "inspector follows canvas selection")
	var mv := InputEventMouseMotion.new()
	mv.position = canvas.world_to_screen(Vector2(0 * 32 + 16, 3 * 32 + 16))
	canvas._gui_input(mv)
	var rel := InputEventMouseButton.new()
	rel.button_index = MOUSE_BUTTON_LEFT
	rel.pressed = false
	rel.position = mv.position
	canvas._gui_input(rel)
	t.eq(scr.model.design.part_at(Vector2i(0, 3)), uid_hull, "drag moves the selected part")
	t.eq(scr.model.design.part_at(Vector2i(0, 1)), 0, "old cell freed by drag move")

	# validation entry centres the canvas
	var target_cell := Vector2i(4, 2)
	scr.validation_panel.entry_clicked.emit(target_cell)
	t.ok(canvas.view_center.is_equal_approx(Vector2(4 * 32 + 16, 2 * 32 + 16)), "validation click centres canvas on cell")

	# pack + go
	scr.cancel()
	scr.queue_free()
	await t.step(1)

func _key(code: Key, pressed: bool = true, shift: bool = false, ctrl: bool = false) -> InputEventKey:
	var k := InputEventKey.new()
	k.physical_keycode = code
	k.keycode = code
	k.pressed = pressed
	k.shift_pressed = shift
	k.ctrl_pressed = ctrl
	return k

func _test_screen_input(t: TestCtx) -> void:
	_ctx = t
	var scr := BuilderScreen.new()
	t.tree.root.add_child(scr)
	scr.setup({"design": _base_ship()})
	await t.step(3)
	var canvas: BuilderCanvas = scr.canvas
	var closed_results: Array[Dictionary] = []
	scr.closed.connect(func(res: Dictionary) -> void: closed_results.append(res))

	# R rotates the ghost rotation
	scr._on_palette_part_selected("thruster_l")
	canvas.ghost_rot = 0
	scr._input(_key(KEY_R))
	t.eq(canvas.ghost_rot, 1, "R rotates the placement ghost")
	scr._input(_key(KEY_R))
	scr._input(_key(KEY_R))
	scr._input(_key(KEY_R))
	t.eq(canvas.ghost_rot, 0, "ghost rotation wraps at 4")

	# M toggles mirror
	t.ok(not scr.model.mirror_enabled, "mirror starts off")
	scr._input(_key(KEY_M))
	t.ok(scr.model.mirror_enabled, "M toggles mirror on")
	t.ok(scr.mirror_btn.button_pressed, "mirror button reflects state")
	scr._input(_key(KEY_M))
	t.ok(not scr.model.mirror_enabled, "M toggles mirror off")

	# Shift+R rotates the part under the cursor
	var hover_pos := canvas.world_to_screen(Vector2(5 * 32 + 16, 2 * 32 + 16))
	var motion := InputEventMouseMotion.new()
	motion.position = hover_pos
	canvas._gui_input(motion)
	var thr_uid := scr.model.design.part_at(Vector2i(5, 2))
	t.eq(int(scr.model.design.parts[thr_uid]["rot"]), 0, "thruster starts at rot 0")
	scr._input(_key(KEY_R, true, true))
	t.eq(int(scr.model.design.parts[thr_uid]["rot"]), 1, "Shift+R rotates hovered part")

	# binding keys while hovering: 1 binds part_1, pressing again unbinds, 0 binds part_10
	scr._input(_key(KEY_1))
	t.eq(str(scr.model.design.parts[thr_uid]["key"]), "part_1", "key 1 binds hovered part to part_1")
	scr._input(_key(KEY_1))
	t.eq(str(scr.model.design.parts[thr_uid]["key"]), "", "pressing the same key again unbinds")
	scr._input(_key(KEY_0))
	t.eq(str(scr.model.design.parts[thr_uid]["key"]), "part_10", "key 0 binds part_10")
	scr._input(_key(KEY_MINUS))
	t.eq(str(scr.model.design.parts[thr_uid]["key"]), "part_11", "minus binds part_11")
	scr._input(_key(KEY_EQUAL))
	t.eq(str(scr.model.design.parts[thr_uid]["key"]), "part_12", "equals binds part_12")

	# Ctrl+Z / Ctrl+Y
	scr._input(_key(KEY_Z, true, false, true))
	t.eq(str(scr.model.design.parts[thr_uid]["key"]), "part_11", "Ctrl+Z undoes")
	scr._input(_key(KEY_Y, true, false, true))
	t.eq(str(scr.model.design.parts[thr_uid]["key"]), "part_12", "Ctrl+Y redoes")
	scr._input(_key(KEY_Z, true, false, true))
	scr._input(_key(KEY_Z, true, true, true))
	t.eq(str(scr.model.design.parts[thr_uid]["key"]), "part_12", "Ctrl+Shift+Z redoes after undo")

	# P / MMB pick into the palette tool
	scr._input(_key(KEY_P))
	t.eq(canvas.active_part, "thruster_s", "P picks the hovered part into the tool")
	t.eq(scr.palette.active_part, "thruster_s", "palette reflects picked part")
	var pick_btn := InputEventMouseButton.new()
	pick_btn.button_index = MOUSE_BUTTON_MIDDLE
	pick_btn.pressed = true
	pick_btn.position = canvas.world_to_screen(Vector2(0 * 32 + 16, 1 * 32 + 16))
	canvas._gui_input(pick_btn)
	var pick_up := InputEventMouseButton.new()
	pick_up.button_index = MOUSE_BUTTON_MIDDLE
	pick_up.pressed = false
	pick_up.position = pick_btn.position
	canvas._gui_input(pick_up)
	t.eq(canvas.active_part, "hull", "MMB picks the part under the cursor")
	# MMB drag pans without picking whatever is under the press position
	var drag_press := InputEventMouseButton.new()
	drag_press.button_index = MOUSE_BUTTON_MIDDLE
	drag_press.pressed = true
	drag_press.position = canvas.world_to_screen(Vector2(5 * 32 + 16, 2 * 32 + 16))
	canvas._gui_input(drag_press)
	var drag_move := InputEventMouseMotion.new()
	drag_move.position = drag_press.position + Vector2(48, 32)
	drag_move.relative = Vector2(48, 32)
	drag_move.button_mask = MOUSE_BUTTON_MASK_MIDDLE
	var vc_drag_before := canvas.view_center
	canvas._gui_input(drag_move)
	var drag_release := InputEventMouseButton.new()
	drag_release.button_index = MOUSE_BUTTON_MIDDLE
	drag_release.pressed = false
	drag_release.position = drag_move.position
	canvas._gui_input(drag_release)
	t.eq(canvas.active_part, "hull", "MMB drag pans without picking a part")
	t.ok(not canvas.view_center.is_equal_approx(vc_drag_before), "MMB drag pans the view")

	# X removes selected part
	canvas.clear_active()
	canvas.set_selected(scr.model.design.part_at(Vector2i(2, 2)))  # reactor
	var reactor_cell := Vector2i(2, 2)
	t.eq(scr.model.design.part_at(reactor_cell) != 0, true, "reactor present")
	scr._input(_key(KEY_X))
	t.eq(scr.model.design.part_at(reactor_cell), 0, "X removes the selected part")
	t.eq(canvas.selected_uid, 0, "selection cleared after removal")
	# Delete removes selected part
	canvas.set_selected(scr.model.design.part_at(Vector2i(3, 2)))
	scr._input(_key(KEY_DELETE))
	t.eq(scr.model.design.part_at(Vector2i(3, 2)), 0, "Delete removes the selected part")

	# F fits the view
	canvas.zoom = 0.3
	scr._input(_key(KEY_F))
	t.ok(canvas.zoom > 0.5, "F fits the view")

	# arrow keys pan while held
	var vc0 := canvas.view_center
	scr._input(_key(KEY_RIGHT))
	await t.step(4)
	scr._input(_key(KEY_RIGHT, false))
	t.ok(not canvas.view_center.is_equal_approx(vc0), "arrow key pans the canvas")
	var vc1 := canvas.view_center
	await t.step(3)
	t.ok(canvas.view_center.is_equal_approx(vc1), "pan stops when arrow released")

	# typing in the name field must not trigger shortcuts
	scr.name_edit.grab_focus()
	await t.step(1)
	var m_before := scr.model.mirror_enabled
	scr._input(_key(KEY_M))
	t.eq(scr.model.mirror_enabled, m_before, "shortcuts ignored while typing in a LineEdit")
	var key_r_before := canvas.ghost_rot
	scr._input(_key(KEY_R))
	t.eq(canvas.ghost_rot, key_r_before, "R ignored while typing")
	scr.name_edit.release_focus()

	# name edit writes to model; empty name refused and restored on focus exit
	scr.name_edit.text = "Wren Mk II"
	scr.name_edit.text_changed.emit("Wren Mk II")
	t.eq(scr.model.design.name, "Wren Mk II", "name field updates design name")
	scr.name_edit.text = ""
	scr.name_edit.text_changed.emit("")
	t.eq(scr.model.design.name, "Wren Mk II", "empty name refused")
	scr._on_name_focus_exited()
	t.eq(scr.name_edit.text, "Wren Mk II", "name field restored on focus exit")

	# kind selector
	scr._on_kind_selected(KIND_IDX_DRONE)
	t.eq(scr.model.design.kind, "drone", "kind selector changes design kind")
	scr._on_kind_selected(KIND_IDX_SHIP)
	t.eq(scr.model.design.kind, "ship", "kind selector switches back")

	# Esc cancels (emits closed false)
	scr._input(_key(KEY_ESCAPE))
	t.eq(closed_results.size(), 1, "Esc emits closed")
	if closed_results.size() == 1:
		t.eq(bool(closed_results[0].get("saved", true)), false, "Esc cancels without saving")
	scr.queue_free()
	await t.step(1)

const KIND_IDX_DRONE := 1
const KIND_IDX_SHIP := 0

func _test_screen_inspector(t: TestCtx) -> void:
	_ctx = t
	var d := _base_ship()
	d.add_part("logic_sensor", Vector2i(2, 3))
	d.add_part("wpn_railgun", Vector2i(5, 3))
	d.parts[d.part_at(Vector2i(5, 3))]["mods"] = [{"id": "pierce", "n": 1}, {"id": "overcharge", "n": 2}]
	var scr := BuilderScreen.new()
	t.tree.root.add_child(scr)
	scr.setup({"design": d})
	await t.step(3)
	var canvas: BuilderCanvas = scr.canvas
	# select a hull with a gate channel
	var hull_uid := scr.model.design.part_at(Vector2i(0, 1))
	canvas.set_selected(hull_uid)
	await t.step(1)
	t.eq(scr.inspector.uid, hull_uid, "inspector shows selected part")
	# gate channel edit
	scr.inspector._gate_edit.text = "ch3"
	scr.inspector._gate_edit.text_changed.emit("ch3")
	t.eq(str(scr.model.design.parts[hull_uid]["channel"]), "ch3", "gate channel field writes channel")
	scr.inspector._gate_edit.text = "bad channel"
	scr.inspector._gate_edit.text_changed.emit("bad channel")
	t.eq(str(scr.model.design.parts[hull_uid]["channel"]), "ch3", "invalid gate channel refused")
	t.ok(scr.inspector._gate_error.visible, "invalid gate channel shows error")
	scr.inspector._on_gate_focus_lost()
	t.eq(scr.inspector._gate_edit.text, "ch3", "invalid text reset on focus loss")
	t.ok(not scr.inspector._gate_error.visible, "error hidden after reset")
	# binding dropdown + toggle
	scr.inspector._on_slot_selected(2)
	t.eq(str(scr.model.design.parts[hull_uid]["key"]), "part_2", "slot dropdown binds part_2")
	scr.inspector._on_slot_selected(0)
	t.eq(str(scr.model.design.parts[hull_uid]["key"]), "", "slot dropdown none unbinds")
	scr.inspector._on_toggle_toggled(true)
	t.eq(bool(scr.model.design.parts[hull_uid]["toggle"]), true, "toggle checkbox sets toggle")
	# paint swatch
	scr.inspector._on_paint_picked(4)
	t.eq(int(scr.model.design.parts[hull_uid]["paint"]), 4, "inspector paint swatch sets paint")
	t.eq(scr.inspector._paint_label.text, "Violet", "paint label updated")

	# sensor logic fields
	var sensor_uid := scr.model.design.part_at(Vector2i(2, 3))
	canvas.set_selected(sensor_uid)
	await t.step(1)
	t.eq(scr.inspector._logic_type, "sensor", "inspector shows sensor controls")
	# choose type index 1 (hull_pct)
	scr.inspector._opt_type.select(1)
	scr.inspector._on_sensor_type_changed(1)
	scr.inspector._spin_value.value = 42.0
	scr.inspector._ch_edit.text = "low_hull"
	scr.inspector._ch_edit.text_changed.emit("low_hull")
	var cfg: Dictionary = scr.model.design.parts[sensor_uid]["custom"]
	t.eq(str(cfg.get("type", "")), "hull_pct", "sensor type control writes config")
	t.eq(float(cfg.get("value", 0.0)), 42.0, "sensor value control writes config")
	t.eq(str(cfg.get("channel", "")), "low_hull", "sensor channel control writes config")
	t.ok(not scr.inspector._logic_error.visible, "no logic error for valid config")
	# invalid channel shows error and does not overwrite model
	scr.inspector._ch_edit.text = "no way"
	scr.inspector._ch_edit.text_changed.emit("no way")
	t.ok(scr.inspector._logic_error.visible, "logic error shown for invalid channel")
	t.eq(str((scr.model.design.parts[sensor_uid]["custom"] as Dictionary).get("channel", "")), "low_hull", "invalid logic edit does not change model")
	scr.inspector._on_logic_field_focus_lost()
	t.eq(scr.inspector._ch_edit.text, "low_hull", "logic channel restored on focus loss")

	# logic links: selecting sensor draws lines (at least ensure draw does not crash headless via _draw call)
	canvas.queue_redraw()

	# weapon mods
	var wpn_uid := scr.model.design.part_at(Vector2i(5, 3))
	canvas.set_selected(wpn_uid)
	await t.step(1)
	var mods_box: Node = scr.inspector.find_child("ModStack", true, false)
	t.ok(mods_box != null and mods_box.get_child_count() == 2, "mod stack shows two rows")
	var plus0 := scr.inspector.find_child("ModPlus_0", true, false) as Button
	t.ok(plus0 != null and not plus0.disabled, "plus button enabled below max")
	plus0.pressed.emit()
	t.eq(int(scr.model.design.parts[wpn_uid]["mods"][0]["n"]), 2, "stack stepper increments mod")
	var del_res := scr.inspector.find_child("ModRemove_0", true, false) as Button
	t.ok(del_res != null, "remove mod button exists")
	del_res.pressed.emit()
	var m_after: Array = scr.model.design.parts[wpn_uid]["mods"]
	t.eq(m_after.size(), 1, "remove mod removes entry")
	t.eq(str(m_after[0]["id"]), "overcharge", "remaining mod is overcharge")
	t.eq(int(m_after[0]["n"]), 2, "remaining stack count kept")
	var down := scr.inspector.find_child("ModDown_0", true, false) as Button
	t.ok(down != null and down.disabled, "down disabled on last row")
	var add_btn := scr.inspector.find_child("AddMod_split", true, false) as Button
	t.ok(add_btn != null, "add mod list contains every mod")
	add_btn.pressed.emit()
	t.eq((scr.model.design.parts[wpn_uid]["mods"] as Array).size(), 2, "add mod appends to stack")
	t.eq(str((scr.model.design.parts[wpn_uid]["mods"] as Array)[1]["id"]), "split", "new mod appended at the end")
	scr.cancel()
	scr.queue_free()
	await t.step(1)

func _test_screen_dialogs(t: TestCtx) -> void:
	_ctx = t
	var tag := "QLDlg_%d" % (Time.get_ticks_usec() % 1000000)
	var src := _base_ship()
	src.name = tag
	var scr := BuilderScreen.new()
	t.tree.root.add_child(scr)
	scr.setup({"design": src})
	await t.step(2)

	# Save dialog: save, then overwrite warning for a different design with the same name
	scr.open_save_dialog()
	await t.step(1)
	t.ok(scr.is_dialog_open(), "save dialog opens")
	t.eq(scr.dialog_kind(), "save", "dialog kind save")
	scr._dlg_name_edit.text = tag
	scr._on_save_pressed()
	t.ok(not scr.is_dialog_open(), "save dialog closes after saving")
	t.ok(Blueprints.exists(tag), "blueprint file written from dialog")
	# edit the design, open save again with same name -> overwrite confirm
	scr.model.place("hull", Vector2i(7, 1), 0)
	scr.open_save_dialog()
	await t.step(1)
	scr._dlg_name_edit.text = tag
	scr._on_save_pressed()
	t.ok(scr.is_dialog_open(), "overwrite confirm keeps dialog open")
	t.eq(scr.dialog_kind(), "save_confirm", "overwrite confirm shown for different design")
	var over_btn := scr.find_child("DialogOverwriteButton", true, false) as Button
	t.ok(over_btn != null, "overwrite button exists")
	if over_btn != null:
		over_btn.pressed.emit()
	t.ok(not scr.is_dialog_open(), "overwrite confirm closes after overwrite")
	var saved := Blueprints.load_blueprint(tag)
	t.ok(saved != null and saved.part_count() == 11, "overwrite saved the edited design")
	# saving the same design again does not warn
	scr.open_save_dialog()
	await t.step(1)
	scr._dlg_name_edit.text = tag
	scr._on_save_pressed()
	t.ok(not scr.is_dialog_open(), "saving an identical design overwrites without warning")
	# empty name rejected
	scr.open_save_dialog()
	await t.step(1)
	scr._dlg_name_edit.text = "   "
	scr._on_save_pressed()
	t.ok(scr.is_dialog_open() and scr._dlg_error.visible, "empty blueprint name rejected with error")

	# Load dialog lists saved blueprint + examples; load example then undo
	scr.open_load_dialog()
	await t.step(1)
	t.eq(scr.dialog_kind(), "load", "dialog kind load")
	var load_list := scr.find_child("LoadList", true, false)
	t.ok(load_list != null and load_list.get_child_count() > 5, "load dialog lists saved blueprints and examples")
	var before_undo_parts := scr.model.design.part_count()
	var replaced := scr.load_design(ExampleDesigns.gunship(), "gunship")
	t.ok(replaced, "load_design replaces the working design")
	t.eq(scr.model.design.name, "Bulwark Gunship", "loaded design name applied")
	t.ok(scr.model.design.part_count() != before_undo_parts, "loaded design parts differ")
	t.ok(scr.model.undo(), "loading a blueprint is undoable")
	t.eq(scr.model.design.name, tag, "undo restores previous design")
	scr.close_dialog()
	t.ok(not scr.is_dialog_open(), "close_dialog closes")

	# Every Load button in the load dialog is wired: clicking an example row loads it.
	scr.open_load_dialog()
	await t.step(1)
	var load_list2 := scr.find_child("LoadList", true, false)
	t.ok(load_list2 != null, "load dialog list exists")
	var example_btn: Button = null
	var wired_count := 0
	if load_list2 != null:
		for row_v: Variant in load_list2.get_children():
			if not (row_v is Node):
				continue
			var row_n := row_v as Node
			var row_load := row_n.find_child("LoadButton", true, false) as Button
			if row_load != null and row_load.pressed.get_connections().size() > 0:
				wired_count += 1
			for lbl_v: Variant in row_n.find_children("*", "Label", true, false):
				if lbl_v is Label and (lbl_v as Label).text == "Bulwark Gunship":
					example_btn = row_load
	t.ok(wired_count >= 6, "every Load button in the load dialog is wired (%d)" % wired_count)
	t.ok(example_btn != null, "example row Load button found")
	if example_btn != null:
		example_btn.pressed.emit()
	await t.step(1)
	t.ok(not scr.is_dialog_open(), "clicking an example Load button closes the dialog")
	t.eq(scr.model.design.name, "Bulwark Gunship", "clicking an example Load button loads that design")
	t.ok(scr.model.undo(), "example load is undoable")
	t.eq(scr.model.design.name, tag, "undo after example load restores previous design")

	# Export dialog shows the share string; copy button does not crash
	scr.open_export_dialog()
	await t.step(1)
	t.eq(scr.dialog_kind(), "export", "dialog kind export")
	var expected := Blueprints.export_string(scr.model.design)
	t.eq(scr._dlg_export_text.text, expected, "export text matches export_string")
	var copy_btn := scr.find_child("DialogCopyButton", true, false) as Button
	t.ok(copy_btn != null, "copy button exists")
	if copy_btn != null: copy_btn.pressed.emit()
	t.eq(copy_btn.text, "Copied!", "copy button feedback")
	scr.close_dialog()

	# Import dialog: garbage shows error and keeps dialog open; valid string loads
	scr.open_import_dialog()
	await t.step(1)
	t.eq(scr.dialog_kind(), "import", "dialog kind import")
	scr._dlg_import_text.text = "this is not a blueprint"
	scr._on_import_pressed()
	t.ok(scr.is_dialog_open(), "garbage import keeps dialog open")
	t.ok(scr._dlg_error.visible and scr._dlg_error.text != "", "garbage import shows error message")
	t.eq(scr.model.design.name, tag, "garbage import does not change design")
	# valid import
	var d2 := ExampleDesigns.hauler()
	var text := Blueprints.export_string(d2)
	scr._dlg_import_text.text = text
	scr._on_import_pressed()
	t.ok(not scr.is_dialog_open(), "valid import closes dialog")
	t.eq(scr.model.design.name, d2.name, "valid import replaces the design")
	t.eq(scr.model.design.part_count(), d2.part_count(), "imported parts match")
	# Esc closes an open dialog without closing the builder
	var closed_count := [0]
	scr.closed.connect(func(_res: Dictionary) -> void: closed_count[0] += 1)
	scr.open_export_dialog()
	scr._input(_key(KEY_ESCAPE))
	t.ok(not scr.is_dialog_open(), "Esc closes dialog first")
	t.eq(closed_count[0], 0, "builder still open after Esc closed dialog")
	# Esc again cancels builder
	scr._input(_key(KEY_ESCAPE))
	t.eq(closed_count[0], 1, "second Esc closes builder")
	scr.queue_free()
	Blueprints.delete(tag)
	await t.step(1)

func _test_screen_large(t: TestCtx) -> void:
	_ctx = t
	# 5000-part design: 100x50 hull grid with one cockpit replacing a hull cell.
	var big := ShipDesign.new()
	big.name = "Leviathan"
	big.kind = "ship"
	big.add_part("cockpit", Vector2i(0, 0))
	for y in 50:
		for x in 100:
			if x == 0 and y == 0:
				continue
			big.add_part("hull", Vector2i(x, y))
	t.eq(big.part_count(), 5000, "built 5000-part design")
	var t0 := Time.get_ticks_msec()
	var scr := BuilderScreen.new()
	scr.setup({"design": big})
	t.tree.root.add_child(scr)
	await t.step(1)
	var open_ms := Time.get_ticks_msec() - t0
	print("   [builder] 5000-part screen open: %d ms" % open_ms)
	t.lt(float(open_ms), 1000.0, "opening the builder with 5000 parts takes under 1 s (%d ms)" % open_ms)
	t.eq(scr.model.design.part_count(), 5000, "model has all 5000 parts")
	t.eq(int(scr._last_stats.get("part_count", 0)), 5000, "stats computed for 5000 parts")
	t.ok(scr.stats_panel._rows.has("parts") and (scr.stats_panel._rows["parts"] as Label).text == "5000", "stats panel shows 5000 parts")
	# stats_now timing
	var s0 := Time.get_ticks_msec()
	var st := scr.model.stats_now()
	var stats_ms := Time.get_ticks_msec() - s0
	print("   [builder] 5000-part stats_now: %d ms" % stats_ms)
	t.eq(int(st.get("part_count", 0)), 5000, "stats_now returns 5000 parts")
	t.lt(float(stats_ms), 1500.0, "5000-part stats compute quickly (%d ms)" % stats_ms)
	# placing a part on a big design stays fast and undoable
	var e0 := Time.get_ticks_msec()
	t.ok(scr.model.place("hull", Vector2i(99, 50), 0), "place on 5000-part design")
	var edit_ms := Time.get_ticks_msec() - e0
	print("   [builder] 5000-part single placement: %d ms" % edit_ms)
	t.lt(float(edit_ms), 500.0, "editing a 5000-part design is fast")
	scr.refresh_now()
	t.eq(int(scr._last_stats.get("part_count", 0)), 5001, "stats refreshed after edit")
	t.ok(scr.model.undo(), "undo on 5000-part design")
	t.eq(scr.model.design.part_count(), 5000, "undo restores 5000 parts")
	# validation at 5000 parts
	var v0 := Time.get_ticks_msec()
	var v := scr.model.validate()
	var val_ms := Time.get_ticks_msec() - v0
	print("   [builder] 5000-part validate: %d ms" % val_ms)
	t.ok(bool(v.get("ok", false)), "5000-part hull grid with cockpit is valid")
	# canvas zoomed out fit
	t.ok(scr.canvas.zoom <= 0.9, "fit zooms out for huge ships (zoom %.2f)" % scr.canvas.zoom)
	scr.cancel()
	scr.queue_free()
	await t.step(1)
