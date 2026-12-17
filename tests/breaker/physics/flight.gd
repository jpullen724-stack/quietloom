extends RefCounted
## Breaker: handling laws (attack 6 of the physics brief).

const H := preload("res://tests/breaker/physics/helpers.gd")
const SEED := 61234

func _straight_ship(include_fuel: bool = false) -> ShipDesign:
	# Single row along y=0: thruster faces +X; COM y is exactly the row centre (symmetric).
	var d := ShipDesign.new()
	d.name = "StraightForwardOnly"
	d.add_part("thruster_m", Vector2i(0, 0), 0)
	d.add_part("hull", Vector2i(1, 0), 0)
	d.add_part("reactor_s", Vector2i(2, 0), 0)
	d.add_part("radiator", Vector2i(3, 0), 0)
	d.add_part("cockpit", Vector2i(4, 0), 0)
	if include_fuel:
		d.add_part("fuel_tank", Vector2i(2, 1), 0)
	return d

func _off_centre_thruster_ship() -> ShipDesign:
	# thruster_m at local y=16 (above/left of COM at y~53 when facing +X), pushing forward +X.
	var d := ShipDesign.new()
	d.name = "LeftMountedThruster"
	d.add_part("thruster_m", Vector2i(0, 0), 0)
	d.add_part("armor", Vector2i(0, 1), 0)
	d.add_part("armor", Vector2i(1, 1), 0)
	d.add_part("armor", Vector2i(2, 1), 0)
	d.add_part("reactor_s", Vector2i(1, 2), 0)
	d.add_part("radiator", Vector2i(2, 2), 0)
	d.add_part("cockpit", Vector2i(0, 2), 0)
	return d

func _no_power_ship() -> ShipDesign:
	var d := ShipDesign.new()
	d.name = "NoReactorNoBattery"
	d.add_part("thruster_m", Vector2i(0, 0), 0)
	d.add_part("hull", Vector2i(1, 0), 0)
	d.add_part("cockpit", Vector2i(2, 0), 0)
	return d

func _attack_torque_sign(t: TestCtx, w: Node) -> void:
	Settings.set_value("flight_assist", false, false)
	var d := _off_centre_thruster_ship()
	var v := H.spawn(w, d, {"pos": Vector2(0, 0), "team": C.TEAM_PLAYER})
	await t.step(1)
	var com: Vector2 = v.center_of_mass
	var uid := v.design.part_at(Vector2i(0, 0))
	var thr_local: Vector2 = v._part_local_centre(uid)
	t.gt(com.y, thr_local.y + 10.0, "left-mounted thruster ship: thruster (y=%.1f) is left of COM (y=%.1f)" % [thr_local.y, com.y])
	v.control["thrust"] = Vector2(1, 0)
	await t.step(30)
	t.gt(v.angular_velocity, 0.05, "thruster left of COM pushing forward rotates clockwise / positive angular velocity (got %.4f rad/s)" % v.angular_velocity)
	t.gt(v.rotation, 0.01, "left-mounted thruster ship rotates positive (got %.4f rad)" % v.rotation)
	v.queue_free()
	await t.step(2)

func _attack_symmetric(t: TestCtx, w: Node) -> void:
	Settings.set_value("flight_assist", true, false)
	var v := H.spawn(w, _straight_ship(), {"pos": Vector2(0, 1000), "team": C.TEAM_PLAYER})
	await t.step(1)
	v.control["thrust"] = Vector2(1, 0)
	var max_ang := 0.0
	for i in 90:
		await t.step(1)
		max_ang = maxf(max_ang, absf(v.angular_velocity))
	t.lt(max_ang, 1e-3, "symmetric ship under forward thrust does not rotate (max |angular_velocity|=%.6f)" % max_ang)
	t.lt(absf(v.rotation), 1e-3, "symmetric ship under forward thrust keeps rotation ~0 (got %.6f)" % v.rotation)
	t.gt(v.linear_velocity.x, 20.0, "symmetric ship still accelerates forward (vx=%.1f)" % v.linear_velocity.x)
	v.queue_free()
	await t.step(2)

func _attack_assist(t: TestCtx, w: Node) -> void:
	# Assist ON.
	Settings.set_value("flight_assist", true, false)
	var on_v := H.spawn(w, _straight_ship(), {"pos": Vector2(0, 2000), "team": C.TEAM_PLAYER})
	await t.step(1)
	on_v.angular_velocity = 5.0
	on_v.control["turn"] = 0.0
	await t.step(150) # 2.5 s
	var on_ang := absf(on_v.angular_velocity)
	# Assist OFF.
	Settings.set_value("flight_assist", false, false)
	var off_v := H.spawn(w, _straight_ship(), {"pos": Vector2(0, 2600), "team": C.TEAM_PLAYER})
	await t.step(1)
	off_v.angular_velocity = 5.0
	off_v.control["turn"] = 0.0
	await t.step(150)
	var off_ang := absf(off_v.angular_velocity)
	Settings.set_value("flight_assist", true, false)
	print("   [flight] assist on |w| after 2.5s=%.4f, assist off |w|=%.4f" % [on_ang, off_ang])
	t.lt(on_ang, 0.05, "flight assist on damps unwanted spin within 2.5 s (|w|=%.4f)" % on_ang)
	t.gt(off_ang, 0.1, "flight assist off does not damp spin to zero (|w|=%.4f)" % off_ang)
	t.gt(off_ang, on_ang * 5.0 + 0.05, "flight assist off leaves much more spin than assist on (off=%.4f on=%.4f)" % [off_ang, on_ang])
	on_v.queue_free()
	off_v.queue_free()
	await t.step(2)

func _attack_forward_only(t: TestCtx, w: Node) -> void:
	Settings.set_value("flight_assist", true, false)
	# Embedded thrust only: a forward-only ship brakes/reverses/strafes only when an actual
	# thruster points that way. Forward drift needs rear-facing thrust, which this hull lacks.
	var brake_v := H.spawn(w, _straight_ship(), {"pos": Vector2(0, 3000), "team": C.TEAM_PLAYER})
	var coast_v := H.spawn(w, _straight_ship(), {"pos": Vector2(0, 3400), "team": C.TEAM_PLAYER})
	await t.step(1)
	brake_v.linear_velocity = Vector2(100, 0)
	coast_v.linear_velocity = Vector2(100, 0)
	brake_v.control["brake"] = true
	await t.step(120)
	t.approx(brake_v.linear_velocity.x, coast_v.linear_velocity.x, 0.5, "forward-only ship brake cannot cancel forward drift without a rear-facing thruster (brake v=%.2f coast v=%.2f)" % [brake_v.linear_velocity.x, coast_v.linear_velocity.x])
	t.gt(brake_v.linear_velocity.x, 25.0, "forward-only ship keeps drifting forward while brake is held (v=%.2f)" % brake_v.linear_velocity.x)
	t.lt(absf(brake_v.angular_velocity), 0.05, "forward-only ship brake does not spin the hull (|w|=%.4f)" % absf(brake_v.angular_velocity))
	t.ok(brake_v._thrust_levels.is_empty(), "forward-only brake fires no thruster against forward drift")
	# Reverse and lateral inputs find no pointing thruster: no motion, no spin.
	var rot_s := brake_v.rotation
	brake_v.control["brake"] = false
	brake_v.linear_velocity = Vector2.ZERO
	brake_v.angular_velocity = 0.0
	brake_v.control["thrust"] = Vector2(0, 1)
	await t.step(60)
	t.lt(brake_v.linear_velocity.length(), 0.1, "forward-only ship cannot strafe right without an RCS quad or right-facing thruster (v=%.2f)" % brake_v.linear_velocity.length())
	brake_v.linear_velocity = Vector2.ZERO
	brake_v.control["thrust"] = Vector2(0, -1)
	await t.step(60)
	t.lt(brake_v.linear_velocity.length(), 0.1, "forward-only ship cannot strafe left without an RCS quad or left-facing thruster (v=%.2f)" % brake_v.linear_velocity.length())
	brake_v.linear_velocity = Vector2.ZERO
	brake_v.control["thrust"] = Vector2(-1, 0)
	await t.step(60)
	t.lt(brake_v.linear_velocity.length(), 0.1, "forward-only ship cannot reverse without an RCS quad or rear-facing thruster (v=%.2f)" % brake_v.linear_velocity.length())
	t.approx(brake_v.rotation, rot_s, 0.02, "forward-only ship holds heading while unpowered reverse/strafe inputs are ignored")
	brake_v.queue_free()
	coast_v.queue_free()
	await t.step(2)

func _attack_no_power(t: TestCtx, w: Node) -> void:
	Settings.set_value("flight_assist", true, false)
	var d := _no_power_ship()
	t.approx(float(d.compute_stats()["power_gen"]), 0.0, 1e-6, "no-power design generates no power")
	t.approx(float(d.compute_stats()["battery"]), 0.0, 1e-6, "no-power design has no battery")
	var v := H.spawn(w, d, {"pos": Vector2(0, 4000), "team": C.TEAM_PLAYER})
	await t.step(1)
	v.control["thrust"] = Vector2(1, 0)
	var max_ratio := 0.0
	for i in 60:
		await t.step(1)
		max_ratio = maxf(max_ratio, v.power_ratio)
	t.approx(v.power_ratio, 0.0, 1e-6, "no reactor + no battery: power_ratio is 0 (got %.6f)" % v.power_ratio)
	t.approx(max_ratio, 0.0, 1e-6, "no reactor + no battery: power_ratio stays 0 (max %.6f)" % max_ratio)
	t.lt(v.linear_velocity.length(), 0.1, "no reactor + no battery: thrust does not move the ship (v=%.4f)" % v.linear_velocity.length())
	t.approx(v.energy, 0.0, 1e-6, "no reactor + no battery: energy stays 0")
	v.queue_free()
	await t.step(2)

func run(t: TestCtx) -> void:
	await t.step(1)
	var orig_assist: Variant = Settings.get_value("flight_assist")
	Game.mode = C.GAME_NORMAL
	var w := await H.make_world(t, "FlightWorld")
	await _attack_torque_sign(t, w)
	await _attack_symmetric(t, w)
	await _attack_assist(t, w)
	await _attack_forward_only(t, w)
	await _attack_no_power(t, w)
	Settings.set_value("flight_assist", orig_assist, false)
	await H.free_world(t, w)
