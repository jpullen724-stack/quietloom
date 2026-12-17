extends RefCounted
## Movement tests: embedded thrust physics. Nimbatus-style default ships have real all-direction
## thrust (RCS quads around balanced hulls), forward thrust stays strongest, reverse/lateral need
## no turning around or hull flip, and power/heat stay bounded under every burn. Synthetic hulls
## prove movement is truly embedded: a forward-only design cannot reverse/strafe/brake where no
## thruster points, while a directional hull with rear/side-facing thrusters can. Disabled, frozen,
## neutral and turning behaviour stays safe, and tutorial/controls guidance explains the scheme.

var _orig_assist: Variant = true

func run(t: TestCtx) -> void:
	await t.step(1)
	_orig_assist = Settings.get_value("flight_assist")
	Settings.set_value("flight_assist", true, false)
	await _test_pathfinder_maneuvering(t)
	_test_default_silhouette_symmetry(t)
	await _test_mobile_examples(t)
	await _test_all_defaults_sustained(t)
	await _test_power_and_heat_scaling(t)
	await _test_embedded_physics(t)
	await _test_disabled_and_neutral(t)
	await _test_frozen_vessel(t)
	await _test_turning_preserved(t)
	_test_guidance_text(t)
	Settings.set_value("flight_assist", _orig_assist, false)

# --- helpers --------------------------------------------------------------------------------

func _world(t: TestCtx) -> Node2D:
	var w := Node2D.new()
	w.name = "MovementTestWorld"
	t.tree.root.add_child(w)
	return w

func _free_world(t: TestCtx, w: Node) -> void:
	if w != null and is_instance_valid(w):
		w.queue_free()
		await t.step(2)

func _spawn(world: Node, design: ShipDesign, opts: Dictionary = {}) -> Vessel:
	var v := Vessel.new()
	world.add_child(v)
	v.setup(design, opts)
	return v

func _com_world(v: Vessel) -> Vector2:
	var com_v: Variant = v.stats.get("com", Vector2.ZERO)
	var com: Vector2 = com_v if com_v is Vector2 else Vector2.ZERO
	return v.global_transform * com

func _hp_total(v: Vessel) -> float:
	var total := 0.0
	if v == null or v.design == null:
		return total
	for uid_v: Variant in v.design.parts.keys():
		total += v.part_hp(int(uid_v))
	return total

## Holds a local control thrust vector from rest for `frames` frames and reports how the ship
## moved relative to its starting facing, plus rotation and thruster activity while it ran.
func _hold_thrust(t: TestCtx, v: Vessel, input_vec: Vector2, frames: int) -> Dictionary:
	# Settle to a true rest: re-zero each frame so a stale pre-reset body velocity cannot leak a
	# tiny residual into the next measured hold.
	for _i in 3:
		v.linear_velocity = Vector2.ZERO
		v.angular_velocity = 0.0
		v.control["thrust"] = Vector2.ZERO
		v.control["turn"] = 0.0
		await t.step(1)
	var rot0: float = v.global_rotation
	var start: Vector2 = _com_world(v)
	var max_ang := 0.0
	var any_plume := false
	var any_level := false
	v.control["thrust"] = input_vec
	for i in frames:
		await t.step(1)
		max_ang = maxf(max_ang, absf(v.angular_velocity))
		any_plume = any_plume or bool(v._plumes_active)
		any_level = any_level or not v._thrust_levels.is_empty()
	v.control["thrust"] = Vector2.ZERO
	var delta: Vector2 = _com_world(v) - start
	var facing := Vector2.RIGHT.rotated(rot0)
	var right := Vector2(0.0, 1.0).rotated(rot0)
	return {
		"fwd": delta.dot(facing),
		"right": delta.dot(right),
		"v_fwd": v.linear_velocity.dot(facing),
		"v_right": v.linear_velocity.dot(right),
		"rot": absf(angle_difference(rot0, v.global_rotation)),
		"max_ang": max_ang,
		"plumes": any_plume,
		"levels": any_level,
	}

# --- tests ----------------------------------------------------------------------------------

func _test_pathfinder_maneuvering(t: TestCtx) -> void:
	var d := ExampleDesigns.pathfinder_ship()
	var st := d.compute_stats()
	t.gt(float(st.get("thrust_fwd", 0.0)), 10000.0, "Pathfinder has strong forward thrust")
	t.gt(float(st.get("thrust_back", 0.0)), 4000.0, "Pathfinder has built-in reverse RCS thrust (all-direction design)")
	t.gt(float(st.get("thrust_left", 0.0)), 4000.0, "Pathfinder has built-in left RCS thrust")
	t.gt(float(st.get("thrust_right", 0.0)), 4000.0, "Pathfinder has built-in right RCS thrust")
	t.approx(float(st.get("thrust_left", 0.0)), float(st.get("thrust_right", 0.0)), 1e-6, "Pathfinder lateral thrust is left/right symmetric")

	var w := _world(t)
	var v := _spawn(w, d, {"pos": Vector2(0, 0), "team": C.TEAM_PLAYER})
	await t.step(2)

	var fwd := await _hold_thrust(t, v, Vector2(1, 0), 90)
	t.gt(float(fwd["fwd"]), 25.0, "Pathfinder moves forward on thrust_fwd")
	t.gt(float(fwd["v_fwd"]), 20.0, "thrust_fwd builds forward velocity")
	t.lt(absf(float(fwd["right"])), 5.0, "forward thrust has no sideways drift")

	var rev := await _hold_thrust(t, v, Vector2(-1, 0), 90)
	t.lt(float(rev["fwd"]), -12.0, "Pathfinder moves opposite its facing on thrust_back without turning")
	t.lt(float(rev["v_fwd"]), -20.0, "thrust_back builds reverse velocity")
	t.lt(absf(float(rev["right"])), 5.0, "reverse thrust has no sideways drift")
	t.lt(float(rev["rot"]), 0.01, "reverse thrust does not rotate/flip the hull (rot %.5f)" % float(rev["rot"]))
	t.lt(float(rev["max_ang"]), 0.02, "reverse thrust adds no spin (max |w| %.5f)" % float(rev["max_ang"]))
	t.ok(bool(rev["plumes"]) and bool(rev["levels"]), "reverse RCS jets light plumes/activity")
	var plumes := v._plumes as VesselPlumes
	t.ok(plumes != null and plumes._rcs_only_maneuver(Vector2(-1, 0)), "Pathfinder reverse is served by omni RCS puffs, not a main engine plume")

	var right := await _hold_thrust(t, v, Vector2(0, 1), 90)
	t.gt(float(right["right"]), 12.0, "Pathfinder strafes right on strafe_right")
	t.lt(absf(float(right["fwd"])), 5.0, "strafe right does not thrust forward/back")
	t.lt(float(right["rot"]), 0.01, "strafe right does not rotate the hull (rot %.5f)" % float(right["rot"]))
	t.lt(float(right["max_ang"]), 0.02, "strafe right adds no spin (max |w| %.5f)" % float(right["max_ang"]))
	t.ok(bool(right["plumes"]) and bool(right["levels"]), "right RCS jets light plumes/activity")

	var left := await _hold_thrust(t, v, Vector2(0, -1), 90)
	t.lt(float(left["right"]), -12.0, "Pathfinder strafes left on strafe_left")
	t.lt(absf(float(left["fwd"])), 5.0, "strafe left does not thrust forward/back")
	t.lt(float(left["rot"]), 0.01, "strafe left does not rotate the hull (rot %.5f)" % float(left["rot"]))
	t.lt(float(left["max_ang"]), 0.02, "strafe left adds no spin (max |w| %.5f)" % float(left["max_ang"]))
	t.ok(bool(left["plumes"]) and bool(left["levels"]), "left RCS jets light plumes/activity")

	# Diagonal reverse/left input: no forward-facing directional engine points that way, so pure
	# omni RCS supplies both axes, the hull does not spin, and puffs (not main plumes) are drawn.
	var diag_in := Vector2(-1.0, -1.0).normalized()
	var diag := await _hold_thrust(t, v, diag_in, 60)
	t.lt(float(diag["fwd"]), -4.0, "Pathfinder diagonal reverse-left backs away without turning")
	t.lt(float(diag["right"]), -5.0, "Pathfinder diagonal reverse-left slides left without turning")
	t.lt(float(diag["rot"]), 0.01, "diagonal RCS thrust keeps heading (rot %.5f)" % float(diag["rot"]))
	t.lt(float(diag["max_ang"]), 0.02, "diagonal RCS thrust adds no spin (max |w| %.5f)" % float(diag["max_ang"]))
	t.ok(bool(diag["plumes"]) and bool(diag["levels"]), "diagonal RCS jets light plumes/activity")
	t.ok(plumes != null and plumes._rcs_only_maneuver(diag_in), "diagonal RCS-only thrust draws RCS puffs, not main plumes")

	# Forward stays clearly strongest; reverse/lateral velocities match the ship's own built-in
	# thrust_back/thrust_fwd ratio (real RCS thrust).
	t.gt(float(fwd["v_fwd"]), absf(float(rev["v_fwd"])) * 1.5 + 10.0, "forward is much faster than reverse")
	t.gt(float(fwd["v_fwd"]), absf(float(right["v_right"])) * 1.5 + 10.0, "forward is much faster than strafe")
	var builtin_ratio := float(st.get("thrust_back", 0.0)) / maxf(float(st.get("thrust_fwd", 0.001)), 0.001)
	t.gt(builtin_ratio, 0.30, "Pathfinder's built-in reverse keeps substantial authority (%.0f%% of forward)" % (builtin_ratio * 100.0))
	t.approx(absf(float(rev["v_fwd"])) / maxf(float(fwd["v_fwd"]), 0.001), builtin_ratio, 0.06, "reverse speed matches real thrust_back/thrust_fwd")
	t.approx(absf(float(right["v_right"])) / maxf(float(fwd["v_fwd"]), 0.001), builtin_ratio, 0.06, "strafe speed matches real RCS/thrust_fwd")
	t.approx(absf(float(left["v_right"])) / maxf(float(fwd["v_fwd"]), 0.001), builtin_ratio, 0.06, "left strafe matches right/reverse authority")

	# Returning to neutral clears thrust and plumes completely: after the release frame the ship
	# coasts exactly (zero acceleration) and shows no thruster activity.
	v.control["thrust"] = Vector2.ZERO
	await t.step(2)
	v.linear_velocity = Vector2.ZERO
	v.angular_velocity = 0.0
	await t.step(10)
	t.lt(v.linear_velocity.length(), 0.05, "neutral controls produce no phantom thrust")
	t.eq(v._plumes_active, false, "plumes extinguish when controls return to neutral")
	t.ok(v._thrust_levels.is_empty(), "thruster activity clears at neutral")
	await _free_world(t, w)

## Layout regression: every mobile default reads as a balanced Nimbatus-style vessel rather than a
## lopsided module pile. Cell occupancy mirrors exactly across the bounds middle row, RCS quads
## come in strict top/bottom mirrored pairs, the hull is one connected piece and the centreline
## spine runs across the ship (allowing a one-cell nose docking-clearance gap).
func _test_default_silhouette_symmetry(t: TestCtx) -> void:
	var cases: Array = [
		["Starter", ExampleDesigns.starter_ship()],
		["Pathfinder", ExampleDesigns.pathfinder_ship()],
		["Gnat Drone", ExampleDesigns.starter_drone()],
		["Gunship", ExampleDesigns.gunship()],
		["Hauler", ExampleDesigns.hauler()],
		["Mothership", ExampleDesigns.mothership()],
	]
	for entry_v: Variant in cases:
		var label := str((entry_v as Array)[0])
		var d: ShipDesign = (entry_v as Array)[1]
		var b := d.bounds()
		var mid2 := b.position.y * 2 + b.size.y - 1
		var mid_y := float(b.position.y) + float(b.size.y) * 0.5
		var asym := 0
		var top_rcs := 0
		var bottom_rcs := 0
		var center_rcs := 0
		var rcs_total := 0
		var rcs_mirrored := 0
		for y in range(b.position.y, b.end.y):
			for x in range(b.position.x, b.end.x):
				var uid := d.part_at(Vector2i(x, y))
				if uid == 0:
					continue
				var my := mid2 - y
				if my < b.position.y or my >= b.end.y or d.part_at(Vector2i(x, my)) == 0:
					asym += 1
		for uid_v: Variant in d.parts:
			var pd: Dictionary = d.parts[uid_v]
			if str(pd.get("def", "")) != "rcs":
				continue
			rcs_total += 1
			var cell: Vector2i = pd.get("cell", Vector2i.ZERO)
			var cy := float(cell.y) + 0.5
			if cy < mid_y:
				top_rcs += 1
			elif cy > mid_y:
				bottom_rcs += 1
			else:
				center_rcs += 1
			var muid := d.part_at(Vector2i(cell.x, mid2 - cell.y))
			if muid != 0 and str(d.get_part(muid).get("def", "")) == "rcs":
				rcs_mirrored += 1
		t.eq(asym, 0, "%s default layout is longitudinally cell-symmetric (%d unmatched cells)" % [label, asym])
		t.gt(float(top_rcs), 0.0, "%s RCS quads sit above the centreline (%d)" % [label, top_rcs])
		t.eq(top_rcs, bottom_rcs, "%s RCS quads balance exactly top/bottom (%d/%d)" % [label, top_rcs, bottom_rcs])
		t.eq(center_rcs, 0, "%s has no stray centreline RCS quad" % label)
		t.eq(rcs_mirrored, rcs_total, "%s RCS quads are mirrored pairs (%d/%d)" % [label, rcs_mirrored, rcs_total])
		t.eq(d.connected_groups().size(), 1, "%s hull is one connected structure" % label)
		var spine_rows: Array[int] = []
		if b.size.y % 2 == 1:
			spine_rows.append(b.position.y + b.size.y / 2)
		else:
			spine_rows.append(b.position.y + b.size.y / 2 - 1)
			spine_rows.append(b.position.y + b.size.y / 2)
		for srow in spine_rows:
			var best := 0
			var run := 0
			for x in range(b.position.x, b.end.x):
				if d.part_at(Vector2i(x, srow)) != 0:
					run += 1
					best = maxi(best, run)
				else:
					run = 0
			t.ok(best >= b.size.x - 1, "%s centre spine row %d stays continuous (%d of %d)" % [label, srow, best, b.size.x])

func _test_mobile_examples(t: TestCtx) -> void:
	# Every non-Pathfinder mobile default flies in all four directions without turning around;
	# forward stays stronger than reverse/lateral and RCS jets handle reverse/strafe.
	var cases: Array = [
		["Starter", ExampleDesigns.starter_ship()],
		["Gnat Drone", ExampleDesigns.starter_drone()],
		["Gunship", ExampleDesigns.gunship()],
		["Hauler", ExampleDesigns.hauler()],
		["Mothership", ExampleDesigns.mothership()],
	]
	for entry_v: Variant in cases:
		var entry: Array = entry_v
		var label := str(entry[0])
		var d: ShipDesign = entry[1]
		var st := d.compute_stats()
		var val := d.validate()
		t.ok(val.ok, "%s default validates for flight (%s)" % [label, str(val.errors)])
		t.gt(float(st.get("thrust_fwd", 0.0)), 6000.0, "%s has strong forward thrust" % label)
		t.gt(float(st.get("thrust_back", 0.0)), 4000.0, "%s has built-in reverse thrust" % label)
		t.gt(float(st.get("thrust_left", 0.0)), 4000.0, "%s has built-in left thrust" % label)
		t.gt(float(st.get("thrust_right", 0.0)), 4000.0, "%s has built-in right thrust" % label)
		t.approx(float(st.get("thrust_left", 0.0)), float(st.get("thrust_right", 0.0)), 1e-6, "%s lateral thrust is symmetric" % label)
		var rot_limit := 0.02
		var w := _world(t)
		var v := _spawn(w, d, {"pos": Vector2(0, 0), "team": C.TEAM_PLAYER})
		await t.step(2)
		var fwd := await _hold_thrust(t, v, Vector2(1, 0), 90)
		var rev := await _hold_thrust(t, v, Vector2(-1, 0), 90)
		var right := await _hold_thrust(t, v, Vector2(0, 1), 90)
		var left := await _hold_thrust(t, v, Vector2(0, -1), 90)
		t.gt(float(fwd["fwd"]), 15.0, "%s moves forward" % label)
		t.lt(float(rev["fwd"]), -6.0, "%s backs away without turning around" % label)
		t.gt(float(right["right"]), 6.0, "%s slides right without turning" % label)
		t.lt(float(left["right"]), -6.0, "%s slides left without turning" % label)
		t.lt(absf(float(right["fwd"])), 5.0, "%s strafe right has no forward/back drift" % label)
		t.lt(absf(float(left["fwd"])), 5.0, "%s strafe left has no forward/back drift" % label)
		t.gt(float(fwd["v_fwd"]), absf(float(rev["v_fwd"])) * 1.3, "%s forward stays stronger than reverse" % label)
		t.gt(float(fwd["v_fwd"]), absf(float(right["v_right"])) * 1.3, "%s forward stays stronger than strafe" % label)
		t.lt(float(rev["rot"]), rot_limit, "%s reverse keeps its heading (rot %.4f)" % [label, float(rev["rot"])])
		t.lt(float(right["rot"]), rot_limit, "%s strafe right keeps its heading (rot %.4f)" % [label, float(right["rot"])])
		t.lt(float(left["rot"]), rot_limit, "%s strafe left keeps its heading (rot %.4f)" % [label, float(left["rot"])])
		t.ok(bool(rev["plumes"]) and bool(rev["levels"]), "%s reverse RCS jets fire" % label)
		t.ok(bool(right["plumes"]) and bool(right["levels"]), "%s strafe RCS jets fire" % label)
		await _free_world(t, w)

func _test_all_defaults_sustained(t: TestCtx) -> void:
	# Sustained reverse and strafe on every mobile default: real RCS burn stays powered, cools
	# or holds heat below cap, and never damages the hull.
	var cases: Array = [
		["Starter", ExampleDesigns.starter_ship()],
		["Pathfinder", ExampleDesigns.pathfinder_ship()],
		["Gnat Drone", ExampleDesigns.starter_drone()],
		["Gunship", ExampleDesigns.gunship()],
		["Hauler", ExampleDesigns.hauler()],
		["Mothership", ExampleDesigns.mothership()],
	]
	for entry_v: Variant in cases:
		var label := str(entry_v[0])
		var d: ShipDesign = entry_v[1]
		var w := _world(t)
		var v := _spawn(w, d, {"pos": Vector2(0, 0), "team": C.TEAM_PLAYER})
		await t.step(2)
		var hp0 := _hp_total(v)
		var cap := float(v.stats.get("heat_cap", 0.0))
		var bat := float(v.stats.get("battery", 0.0))
		var facing := Vector2.RIGHT.rotated(v.global_rotation)
		var right_axis := Vector2(0.0, 1.0).rotated(v.global_rotation)
		var start := _com_world(v)
		v.control["thrust"] = Vector2(-1, 0)
		await t.step(120)
		v.control["thrust"] = Vector2.ZERO
		t.lt((_com_world(v) - start).dot(facing), -8.0, "%s sustains reverse for 2 s" % label)
		t.gt(v.power_ratio, 0.85, "%s reverse burn stays powered (ratio %.3f)" % [label, v.power_ratio])
		t.ok(v.heat <= cap, "%s reverse burn does not overheat (%.2f/%.2f)" % [label, v.heat, cap])
		t.ok(is_finite(v.energy) and v.energy >= 0.0 and v.energy <= bat + 0.01, "%s energy stays in battery bounds" % label)
		await t.step(2)
		v.linear_velocity = Vector2.ZERO
		v.angular_velocity = 0.0
		start = _com_world(v)
		v.control["thrust"] = Vector2(0, 1)
		await t.step(120)
		v.control["thrust"] = Vector2.ZERO
		t.gt((_com_world(v) - start).dot(right_axis), 8.0, "%s sustains right strafe for 2 s" % label)
		t.gt(v.power_ratio, 0.85, "%s strafe burn stays powered (ratio %.3f)" % [label, v.power_ratio])
		t.ok(v.heat <= cap, "%s strafe burn does not overheat (%.2f/%.2f)" % [label, v.heat, cap])
		t.ok(is_finite(v.energy) and v.energy >= 0.0 and v.energy <= bat + 0.01, "%s strafe energy stays in battery bounds" % label)
		t.approx(_hp_total(v), hp0, 0.01, "%s sustained RCS burns cause no heat/hull damage" % label)
		await _free_world(t, w)

func _brownout_forward_only() -> ShipDesign:
	var d := ShipDesign.new()
	d.name = "BrownoutForwardOnly"
	d.add_part("thruster_l", Vector2i(0, 1), 0)
	d.add_part("hull", Vector2i(2, 1), 0)
	d.add_part("reactor_s", Vector2i(3, 1), 0)
	d.add_part("radiator", Vector2i(4, 1), 0)
	d.add_part("cockpit", Vector2i(5, 1), 0)
	return d

## Synthetic forward-only hull (adequate power, single row): only a forward-facing main engine.
func _forward_only_test_ship() -> ShipDesign:
	var d := ShipDesign.new()
	d.name = "ForwardOnlyTest"
	d.add_part("thruster_m", Vector2i(0, 0), 0)
	d.add_part("hull", Vector2i(1, 0), 0)
	d.add_part("reactor_s", Vector2i(2, 0), 0)
	d.add_part("radiator", Vector2i(3, 0), 0)
	d.add_part("cockpit", Vector2i(4, 0), 0)
	return d

## Synthetic hull with real directional thrusters facing all four axes. Parts are 180-degree
## symmetric around the centre cockpit cell (3,3), so COM sits at its centre and each axis's
## thrust line passes through COM (no torque): forward/reverse thrusters share the COM row,
## left/right thrusters share the COM column.
func _directional_test_ship() -> ShipDesign:
	var d := ShipDesign.new()
	d.name = "DirectionalAllAxes"
	d.add_part("cockpit", Vector2i(3, 3), 0)
	d.add_part("reactor_s", Vector2i(3, 2), 0)
	d.add_part("reactor_s", Vector2i(3, 4), 0)
	d.add_part("radiator", Vector2i(2, 3), 0)
	d.add_part("radiator", Vector2i(4, 3), 0)
	d.add_part("thruster_m", Vector2i(1, 3), 0)  # forward (+X), on COM row
	d.add_part("thruster_m", Vector2i(5, 3), 2)  # rear-facing (-X), on COM row
	d.add_part("thruster_s", Vector2i(3, 1), 1)  # right-facing (+Y), on COM column
	d.add_part("thruster_s", Vector2i(3, 5), 3)  # left-facing (-Y), on COM column
	return d

## Ten RCS quads + reactor/cockpit/radiator: gen 40, passive 5, RCS draw 4 each. Axis input
## draws 40 (ratio 40/45); diagonal input fires two nozzles per quad, drawing 80 (ratio 40/85).
func _rcs_draw_ship() -> ShipDesign:
	var d := ShipDesign.new()
	d.name = "RcsDrawScaling"
	d.add_part("cockpit", Vector2i(0, 0), 0)
	d.add_part("reactor_s", Vector2i(1, 0), 0)
	d.add_part("radiator", Vector2i(2, 0), 0)
	for i in 10:
		d.add_part("rcs", Vector2i(3 + i, 0), 0)
	return d

func _test_power_and_heat_scaling(t: TestCtx) -> void:
	# Sustained reverse RCS burn on the real Pathfinder must not cook or drain it.
	var w := _world(t)
	var v := _spawn(w, ExampleDesigns.pathfinder_ship(), {"pos": Vector2(0, 0), "team": C.TEAM_PLAYER})
	await t.step(2)
	var hp0 := _hp_total(v)
	var cap := float(v.stats.get("heat_cap", 0.0))
	var bat := float(v.stats.get("battery", 0.0))
	var facing := Vector2.RIGHT.rotated(v.global_rotation)
	var start := _com_world(v)
	v.control["thrust"] = Vector2(-1, 0)
	await t.step(180)
	var moved := (_com_world(v) - start).dot(facing)
	v.control["thrust"] = Vector2.ZERO
	t.lt(moved, -30.0, "sustained reverse keeps backing up for 3 s")
	t.gt(v.power_ratio, 0.85, "Pathfinder reverse RCS burn stays well powered (ratio %.3f)" % v.power_ratio)
	t.ok(v.heat <= cap, "reverse RCS burn does not overheat the Pathfinder (heat %.2f / cap %.2f)" % [v.heat, cap])
	t.approx(_hp_total(v), hp0, 0.01, "sustained reverse causes no heat/hull damage")
	t.ok(is_finite(v.energy) and v.energy >= 0.0 and v.energy <= bat + 0.01, "energy stays within battery bounds")
	t.ok(v.energy > 0.0, "reverse RCS burn leaves usable battery power")
	await _free_world(t, w)

	# Embedded thrust: a forward-only design that browns out under forward throttle has no reverse
	# thruster to fill in. Reverse input fires nothing, draws no thruster power (passive-only demand
	# keeps power_ratio at 1), adds no thruster heat, shows no plume and never moves backward.
	var w2 := _world(t)
	var low_design := _brownout_forward_only()
	t.ok(low_design.validate().ok, "brownout forward-only design is valid")
	var vf := _spawn(w2, low_design, {"pos": Vector2(0, 0), "team": C.TEAM_PLAYER})
	var vr := _spawn(w2, low_design, {"pos": Vector2(0, 600), "team": C.TEAM_PLAYER})
	await t.step(2)
	vf.control["thrust"] = Vector2(1, 0)
	vr.control["thrust"] = Vector2(-1, 0)
	await t.step(30)
	t.approx(vf.power_ratio, 40.0 / 65.0, 0.03, "forward brownout power ratio is unchanged (gen/demand)")
	t.approx(vr.power_ratio, 1.0, 0.02, "no reverse thruster: reverse input draws no thruster power, ratio stays 1 for passive-only demand")
	t.gt(vf.heat, vr.heat, "forward burn makes thruster heat; reverse input on forward-only hull stays cooler")
	t.gt(vf.linear_velocity.x, 1.0, "brownout ship still accelerates forward")
	t.lt(absf(vr.linear_velocity.x), 0.1, "brownout forward-only hull produces no reverse force without a rear-facing thruster")
	t.ok(vr._thrust_levels.is_empty(), "forward-only reverse input activates no thrusters")
	vf.control["thrust"] = Vector2.ZERO
	vr.control["thrust"] = Vector2.ZERO
	await _free_world(t, w2)

	# Omni RCS draw scales with the commanded axes (axis = one nozzle/quad, diagonal = two).
	var w3 := _world(t)
	var draw_design := _rcs_draw_ship()
	t.ok(draw_design.validate().ok, "RCS draw scaling design is valid")
	var axis_v := _spawn(w3, draw_design, {"pos": Vector2(0, 0), "team": C.TEAM_PLAYER})
	var diag_v := _spawn(w3, draw_design, {"pos": Vector2(0, 600), "team": C.TEAM_PLAYER})
	await t.step(2)
	axis_v.control["thrust"] = Vector2(1, 0)
	diag_v.control["thrust"] = Vector2(1, 1)
	await t.step(30)
	t.approx(axis_v.power_ratio, 40.0 / 45.0, 0.02, "single-axis RCS burn draws one nozzle per quad (power ratio 40/45)")
	t.approx(diag_v.power_ratio, 40.0 / 85.0, 0.02, "diagonal RCS burn draws two nozzles per quad (power ratio 40/85)")
	t.ok(axis_v.heat <= float(draw_design.compute_stats().get("heat_cap", 0.0)), "axis RCS burn stays below heat cap")
	t.ok(diag_v.heat <= float(draw_design.compute_stats().get("heat_cap", 0.0)), "diagonal RCS burn stays below heat cap")
	axis_v.control["thrust"] = Vector2.ZERO
	diag_v.control["thrust"] = Vector2.ZERO
	await _free_world(t, w3)

## Physical embedded-thrust semantics on synthetic hulls:
## - forward-only: forward works; reverse/strafe/forward-drift braking have no pointing thruster,
##   so zero motion, no thruster activity/plumes and no phantom power/heat.
## - directional all-axes: actual rear/side-facing directional thrusters move the ship backward and
##   sideways, brake drift, and use normal directional plumes (not RCS puffs).
func _test_embedded_physics(t: TestCtx) -> void:
	var w := _world(t)
	var fwd_d := _forward_only_test_ship()
	var fwd_s := fwd_d.compute_stats()
	t.gt(float(fwd_s.get("thrust_fwd", 0.0)), 0.0, "forward-only synthetic hull has forward thrust")
	t.approx(float(fwd_s.get("thrust_back", 0.0)), 0.0, 1e-6, "forward-only synthetic hull has zero reverse thrust")
	t.approx(float(fwd_s.get("thrust_left", 0.0)), 0.0, 1e-6, "forward-only synthetic hull has zero left thrust")
	t.approx(float(fwd_s.get("thrust_right", 0.0)), 0.0, 1e-6, "forward-only synthetic hull has zero right thrust")
	t.ok(fwd_d.validate().ok, "forward-only synthetic hull is a valid design")
	var fv := _spawn(w, fwd_d, {"pos": Vector2(0, 0), "team": C.TEAM_PLAYER})
	await t.step(2)
	var ffwd := await _hold_thrust(t, fv, Vector2(1, 0), 90)
	t.gt(float(ffwd["fwd"]), 15.0, "forward-only hull still flies forward")
	t.gt(float(ffwd["v_fwd"]), 15.0, "forward-only forward burn builds velocity")
	t.lt(float(ffwd["rot"]), 0.01, "forward-only forward burn does not spin")
	var frev := await _hold_thrust(t, fv, Vector2(-1, 0), 60)
	t.lt(absf(float(frev["fwd"])), 0.2, "forward-only hull cannot reverse: no rear-facing thruster")
	t.lt(absf(float(frev["v_fwd"])), 0.2, "forward-only reverse input builds zero reverse velocity")
	t.eq(bool(frev["plumes"]), false, "forward-only reverse input shows no plume")
	t.eq(bool(frev["levels"]), false, "forward-only reverse input activates no thruster")
	t.lt(float(frev["rot"]), 0.005, "forward-only ignored reverse input adds no spin")
	var fright := await _hold_thrust(t, fv, Vector2(0, 1), 60)
	t.lt(absf(float(fright["right"])), 0.2, "forward-only hull cannot strafe right: no lateral/RCS thruster")
	t.lt(absf(float(fright["v_right"])), 0.2, "forward-only right input builds zero lateral velocity")
	t.eq(bool(fright["plumes"]), false, "forward-only right input shows no plume")
	t.eq(bool(fright["levels"]), false, "forward-only right input activates no thruster")
	var fleft := await _hold_thrust(t, fv, Vector2(0, -1), 60)
	t.lt(absf(float(fleft["right"])), 0.2, "forward-only hull cannot strafe left: no lateral/RCS thruster")
	t.eq(bool(fleft["plumes"]), false, "forward-only left input shows no plume")
	t.eq(bool(fleft["levels"]), false, "forward-only left input activates no thruster")

	# Brake on the forward-only hull: uses only pointing thrusters. Forward drift cannot be braked
	# (needs rear-facing thrust), sideways drift cannot be braked, but backward drift IS braked by
	# the forward-facing engine (it points opposite the drift).
	var brake_v := _spawn(w, fwd_d, {"pos": Vector2(0, 1500), "team": C.TEAM_PLAYER})
	var coast_v := _spawn(w, fwd_d, {"pos": Vector2(0, 1900), "team": C.TEAM_PLAYER})
	await t.step(2)
	brake_v.linear_velocity = Vector2(100, 0)
	coast_v.linear_velocity = Vector2(100, 0)
	brake_v.control["brake"] = true
	await t.step(120)
	t.approx(brake_v.linear_velocity.x, coast_v.linear_velocity.x, 0.5, "forward-only brake cannot slow forward drift without a rear-facing thruster")
	t.gt(brake_v.linear_velocity.x, 25.0, "forward-only hull keeps drifting forward while brake is held")
	t.lt(absf(brake_v.angular_velocity), 0.05, "forward-only brake against forward drift adds no spin")
	t.ok(brake_v._thrust_levels.is_empty(), "forward-only brake against forward drift fires no thruster")
	brake_v.control["brake"] = false
	await t.step(1)
	brake_v.linear_velocity = Vector2(0, 100)
	coast_v.linear_velocity = Vector2(0, 100)
	brake_v.control["brake"] = true
	await t.step(60)
	t.approx(brake_v.linear_velocity.y, coast_v.linear_velocity.y, 0.5, "forward-only brake cannot slow sideways drift without a lateral/RCS thruster")
	t.gt(brake_v.linear_velocity.y, 25.0, "forward-only hull keeps drifting sideways while brake is held")
	brake_v.linear_velocity = Vector2(-100, 0)
	coast_v.linear_velocity = Vector2(-100, 0)
	brake_v.angular_velocity = 0.0
	coast_v.angular_velocity = 0.0
	await t.step(30)
	t.gt(brake_v.linear_velocity.x, coast_v.linear_velocity.x + 50.0, "forward-only brake DOES fire its forward engine against backward drift")
	t.lt(coast_v.linear_velocity.x, -40.0, "unbraked control still drifts backward")
	brake_v.control["brake"] = false
	brake_v.control["thrust"] = Vector2.ZERO
	coast_v.control["thrust"] = Vector2.ZERO

	# Directional hull with actual rear-facing and left/right-facing directional thrusters.
	var dir_d := _directional_test_ship()
	var dir_s := dir_d.compute_stats()
	t.gt(float(dir_s.get("thrust_fwd", 0.0)), 0.0, "directional hull has forward thrust")
	t.gt(float(dir_s.get("thrust_back", 0.0)), 0.0, "directional hull has real rear-facing thruster thrust")
	t.gt(float(dir_s.get("thrust_left", 0.0)), 0.0, "directional hull has real left-facing thruster thrust")
	t.gt(float(dir_s.get("thrust_right", 0.0)), 0.0, "directional hull has real right-facing thruster thrust")
	t.ok(dir_d.validate().ok, "directional hull is a valid design")
	var dv := _spawn(w, dir_d, {"pos": Vector2(0, 3000), "team": C.TEAM_PLAYER})
	await t.step(2)
	var dfwd := await _hold_thrust(t, dv, Vector2(1, 0), 90)
	t.gt(float(dfwd["fwd"]), 15.0, "directional hull flies forward on its forward thruster")
	t.gt(float(dfwd["v_fwd"]), 15.0, "directional forward thruster builds forward velocity")
	var dplumes := dv._plumes as VesselPlumes
	t.ok(bool(dfwd["plumes"]) and bool(dfwd["levels"]), "directional forward burn lights plume/activity")
	t.ok(dplumes != null and not dplumes._rcs_only_maneuver(Vector2(1, 0)), "directional forward burn uses a normal engine plume, not RCS puffs")
	var drev := await _hold_thrust(t, dv, Vector2(-1, 0), 90)
	t.lt(float(drev["fwd"]), -15.0, "directional hull backs up on its actual rear-facing thruster")
	t.lt(float(drev["v_fwd"]), -15.0, "rear-facing directional thruster builds reverse velocity")
	t.lt(absf(float(drev["right"])), 3.0, "directional reverse thrust has no sideways drift")
	t.lt(float(drev["rot"]), 0.01, "rear-facing thruster on centreline adds no spin")
	t.ok(bool(drev["plumes"]) and bool(drev["levels"]), "directional reverse burn lights plume/activity")
	t.ok(dplumes != null and not dplumes._rcs_only_maneuver(Vector2(-1, 0)), "rear-facing directional burn uses a normal engine plume")
	var dright := await _hold_thrust(t, dv, Vector2(0, 1), 90)
	t.gt(float(dright["right"]), 10.0, "directional hull strafes right on its actual right-facing thruster")
	t.gt(float(dright["v_right"]), 10.0, "right-facing directional thruster builds rightward velocity")
	t.lt(absf(float(dright["fwd"])), 3.0, "right-facing directional thrust has no forward/back drift")
	t.lt(float(dright["rot"]), 0.01, "right-facing thruster adds no spin")
	t.ok(bool(dright["plumes"]) and bool(dright["levels"]), "directional right burn lights plume/activity")
	var dleft := await _hold_thrust(t, dv, Vector2(0, -1), 90)
	t.lt(float(dleft["right"]), -10.0, "directional hull strafes left on its actual left-facing thruster")
	t.lt(float(dleft["v_right"]), -10.0, "left-facing directional thruster builds leftward velocity")
	t.lt(absf(float(dleft["fwd"])), 3.0, "left-facing directional thrust has no forward/back drift")
	t.lt(float(dleft["rot"]), 0.01, "left-facing thruster adds no spin")
	t.ok(bool(dleft["plumes"]) and bool(dleft["levels"]), "directional left burn lights plume/activity")
	# Side-facing directional thruster can brake sideways drift to rest.
	dv.control["thrust"] = Vector2.ZERO
	dv.linear_velocity = Vector2(0, 100)
	dv.angular_velocity = 0.0
	await t.step(1)
	dv.control["brake"] = true
	await t.step(120)
	dv.control["brake"] = false
	t.lt(absf(dv.linear_velocity.y), 12.0, "right-facing directional thruster brakes sideways drift")
	dv.control["thrust"] = Vector2.ZERO
	await _free_world(t, w)

func _test_disabled_and_neutral(t: TestCtx) -> void:
	var w := _world(t)
	var v := _spawn(w, ExampleDesigns.hauler(), {"pos": Vector2(0, 0), "team": C.TEAM_PLAYER})
	await t.step(2)
	await t.step(30)
	t.lt(v.linear_velocity.length(), 0.05, "neutral controls keep the ship still")
	t.ok(v._thrust_levels.is_empty(), "neutral controls fire no thrusters")
	# EMP-disable every engine/RCS quad: no embedded thruster can fire.
	var any_disabled := false
	for uid_v: Variant in v.design.parts.keys():
		var uid := int(uid_v)
		var p: Dictionary = v.design.parts[uid_v]
		var def: Dictionary = DB.parts.get(str(p.get("def", "")), {})
		if float(def.get("thrust", 0.0)) > 0.0:
			v.set_disabled(uid, 5.0)
			any_disabled = true
	t.ok(any_disabled, "found hauler engines to disable")
	v.control["thrust"] = Vector2(-1, 0)
	await t.step(30)
	t.lt(v.linear_velocity.length(), 0.5, "disabled engines/RCS cannot produce reverse thrust")
	v.linear_velocity = Vector2.ZERO
	v.angular_velocity = 0.0
	v.control["thrust"] = Vector2(0, 1)
	await t.step(30)
	t.lt(v.linear_velocity.length(), 0.5, "disabled engines/RCS cannot produce strafe thrust")
	v.control["thrust"] = Vector2.ZERO
	await _free_world(t, w)

func _test_frozen_vessel(t: TestCtx) -> void:
	var w := _world(t)
	var v := _spawn(w, ExampleDesigns.pathfinder_ship(), {"pos": Vector2(0, 0), "team": C.TEAM_PLAYER})
	await t.step(2)
	v.freeze = true
	await t.step(1)
	var pos0 := v.global_position
	var rot0 := v.global_rotation
	var energy0 := v.energy
	var heat0 := v.heat
	v.control["thrust"] = Vector2(-1, 1)
	v.control["turn"] = 1.0
	await t.step(30)
	t.ok(v.global_position.distance_to(pos0) < 0.001, "frozen vessel ignores reverse/strafe input")
	t.approx(angle_difference(rot0, v.global_rotation), 0.0, 0.0001, "frozen vessel does not rotate")
	t.ok(v._thrust_levels.is_empty(), "frozen vessel fires no thrusters")
	t.approx(v.energy, energy0, 0.001, "frozen vessel does not drain power")
	t.approx(v.heat, heat0, 0.001, "frozen vessel stays thermally inert")
	await _free_world(t, w)

func _test_turning_preserved(t: TestCtx) -> void:
	var w := _world(t)
	var v := _spawn(w, ExampleDesigns.pathfinder_ship(), {"pos": Vector2(0, 0), "team": C.TEAM_PLAYER})
	await t.step(2)
	v.linear_velocity = Vector2.ZERO
	v.angular_velocity = 0.0
	var rot0 := v.global_rotation
	v.control["turn"] = 1.0
	await t.step(30)
	v.control["turn"] = 0.0
	t.gt(angle_difference(rot0, v.global_rotation), 0.05, "turn input still rotates the Pathfinder clockwise")
	# Reverse while turned: the ship backs away along its new heading, still without spinning.
	var facing := Vector2.RIGHT.rotated(v.global_rotation)
	var rot1 := v.global_rotation
	v.linear_velocity = Vector2.ZERO
	v.angular_velocity = 0.0
	var start := _com_world(v)
	v.control["thrust"] = Vector2(-1, 0)
	await t.step(60)
	v.control["thrust"] = Vector2.ZERO
	var delta := _com_world(v) - start
	t.lt(delta.dot(facing), -10.0, "reverse after turning moves opposite the new facing")
	t.lt(absf(angle_difference(rot1, v.global_rotation)), 0.02, "reverse after turning adds no spin")
	var rot2 := v.global_rotation
	v.linear_velocity = Vector2.ZERO
	v.angular_velocity = 0.0
	v.control["turn"] = -1.0
	await t.step(30)
	v.control["turn"] = 0.0
	t.lt(angle_difference(rot2, v.global_rotation), -0.05, "turn_left still rotates the Pathfinder counter-clockwise")
	await _free_world(t, w)

func _test_guidance_text(t: TestCtx) -> void:
	var dock_step: Dictionary = TutorialGuide.STEPS[0]
	t.eq(str(dock_step.get("id", "")), "dock", "first tutorial step is Dock at Meridian Station")
	var hint := str(dock_step.get("hint", ""))
	var hint_low := hint.to_lower()
	t.ok(hint.find("W/S") >= 0 and hint.find("Q/E") >= 0 and hint.find("A/D") >= 0, "dock hint names W/S, Q/E and A/D")
	t.ok(hint_low.find("reverse") >= 0 and hint_low.find("strafe") >= 0, "dock hint explains reverse and strafe")
	t.ok(hint_low.find("no flip") >= 0 or hint_low.find("without flipping") >= 0, "dock hint says reverse does not flip the hull")
	var text := str(dock_step.get("text", ""))
	var text_low := text.to_lower()
	t.ok(text_low.find("without flipping") >= 0 and text_low.find("sideways") >= 0, "dock lesson text explains reverse/strafe without flipping")
	var keys_v: Variant = dock_step.get("keys", [])
	var keys: Array = keys_v if keys_v is Array else []
	t.ok(keys.has("W") and keys.has("S") and keys.has("Q") and keys.has("E") and keys.has("A") and keys.has("D"), "dock key chips include W/S/Q/E/A/D")

	var guide := GuideUI.new()
	var rows := guide._controls_rows(null)
	guide.free()
	var ws_reverse := false
	var ws_no_flip := false
	var qe_strafe := false
	var ad_turn := false
	for r_v: Variant in rows:
		if not (r_v is Array):
			continue
		var r: Array = r_v
		if r.size() < 3:
			continue
		var key := str(r[1])
		var label := str(r[2]).to_lower()
		if key == "W / S":
			ws_reverse = label.find("forward") >= 0 and label.find("reverse") >= 0
			ws_no_flip = label.find("no flip") >= 0
		elif key == "Q / E":
			qe_strafe = label.find("strafe") >= 0
		elif key == "A / D":
			ad_turn = label.find("turn") >= 0 or label.find("rotate") >= 0
	t.ok(ws_reverse and ws_no_flip, "controls overlay says W/S flies forward/reverse without flipping")
	t.ok(qe_strafe, "controls overlay says Q/E strafes sideways")
	t.ok(ad_turn, "controls overlay says A/D rotates/turns the hull only")
	t.ok(text_low.find("rcs") >= 0 and text_low.find("thruster") >= 0 and text_low.find("custom hulls") >= 0, "dock lesson text explains reverse/strafe need pointing thrusters or RCS (custom hulls may lack them)")
	var footer_low := (GuideUI.CONTROLS_FOOTER_1 + " " + GuideUI.CONTROLS_FOOTER_2).to_lower()
	t.ok(footer_low.find("reverse") >= 0 and footer_low.find("strafe") >= 0 and footer_low.find("thrusters") >= 0 and footer_low.find("rcs quad") >= 0, "controls overlay footer says reverse/strafe need thrusters or an RCS quad pointing that way")
	t.ok(footer_low.find("default ships") >= 0 and footer_low.find("custom hulls") >= 0, "controls overlay footer notes defaults have RCS but custom hulls may not")

	# Builder/refit chapter teaches embedded construction through STATS, arrows and NO THRUST.
	var open_b: Dictionary = _tutorial_step("open_builder")
	var open_text := str(open_b.get("text", ""))
	var open_low := open_text.to_lower()
	t.ok(open_text.find("B") >= 0 and open_text.find("STATS") >= 0, "open_builder lesson names B and the STATS panel")
	t.ok(open_text.find("Forward") >= 0 and open_text.find("Reverse") >= 0 and open_text.find("Left") >= 0 and open_text.find("Right") >= 0, "open_builder lesson lists Forward/Reverse/Left/Right thrust axes")
	t.ok(open_low.find("rcs quad") >= 0 and open_low.find("every direction") >= 0, "open_builder lesson says RCS quads push every direction")
	t.ok(open_low.find("directional thruster") >= 0 and open_low.find("arrow") >= 0, "open_builder lesson says directional thrusters push along their arrow/facing")
	t.ok(open_text.find("NO THRUST") >= 0 and open_low.find("cannot move that way") >= 0, "open_builder lesson explains NO THRUST means no movement in that direction")
	t.ok(open_low.find("validation warnings") >= 0, "open_builder lesson tells the player to check validation warnings")
	var refit: Dictionary = _tutorial_step("apply_refit")
	var refit_text := str(refit.get("text", ""))
	var refit_low := refit_text.to_lower()
	t.ok(refit_text.find("Apply") >= 0 and refit_low.find("thrust") >= 0 and refit_low.find("rcs quad") >= 0 and refit_low.find("arrow") >= 0, "apply_refit lesson reinforces 4-way thrust coverage before Apply")
	t.ok(refit_low.find("validation warnings") >= 0, "apply_refit lesson reminds the player to clear validation warnings")
	var orin_v: Variant = TutorialGuide.CHAPTER_CALLS.get(2, [])
	var orin_lines: Array = []
	if orin_v is Array and (orin_v as Array).size() >= 2 and (orin_v as Array)[1] is Array:
		orin_lines = (orin_v as Array)[1]
	var orin_parts: Array[String] = []
	for ol_v: Variant in orin_lines:
		orin_parts.append(str(ol_v))
	var orin_all := " ".join(orin_parts)
	var orin_low := orin_all.to_lower()
	t.ok(orin_low.find("stats") >= 0 and orin_low.find("rcs quads") >= 0 and orin_low.find("arrow") >= 0, "Orin's chapter-2 call explains STATS, RCS and directional arrows")
	t.ok(orin_all.find("NO THRUST") >= 0 and orin_low.find("cover all four directions") >= 0 and orin_low.find("warnings") >= 0 and orin_low.find("apply") >= 0, "Orin's chapter-2 call covers NO THRUST, all four directions, warnings and Apply")

func _tutorial_step(step_id: String) -> Dictionary:
	for st_v: Variant in TutorialGuide.STEPS:
		if st_v is Dictionary and str((st_v as Dictionary).get("id", "")) == step_id:
			return st_v as Dictionary
	return {}
