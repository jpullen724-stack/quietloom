extends RefCounted
## Ship exterior visual tests (ship exterior visuals fix):
##  * weapon turret aim metadata: tracks rotated hull facing / Gunner target every tick (also
##    during cooldown), matches the actual fired projectile direction, prunes destroyed parts,
##    empties when no weapons remain, keeps headless mouse-off deterministic;
##  * weapon sprite rotation math: baked rot art + delta -> world barrel direction agrees with the
##    world aim vector for normal and mirrored (left-heading) hulls across intermediate angles;
##  * left-heading mirror helpers: mirror flips when cos(global_rotation) < 0, visual top stays
##    screen-up near +/-PI and intermediate angles, physics basis is untouched;
##  * 2.5D depth pass: visible extrusion depth, bounded draw steps, world-space offsets stay fixed
##    under rotation and mirroring, view_25d toggle respected;
##  * hull/glow/plumes mirror wiring + headless draw-path smoke tests.

const AIM_META := "turret_aim_local"

class StubPlayer:
	extends Node
	var vessel: Vessel = null
	var state: int = Player.State.PILOT

func run(t: TestCtx) -> void:
	await t.step(2)
	var had_25d: bool = Settings.data.has("view_25d")
	var old_25d: Variant = Settings.get_value("view_25d")
	var had_follow: bool = Settings.data.has("pilot_turrets_follow_mouse")
	var old_follow: Variant = Settings.get_value("pilot_turrets_follow_mouse")
	var saved_player: Variant = Game.player
	await _test_pure_helpers(t)
	_test_mirror_center_pivot(t)
	_test_sprite_pipeline(t)
	_test_depth_offsets(t)
	_test_depth_toggle(t)
	await _test_turret_aim_tracking(t)
	await _test_fire_matches_visual_aim(t)
	await _test_prune_and_clear(t)
	await _test_mirror_with_vessel(t)
	await _test_player_state_gate(t)
	await _test_visual_smoke(t)
	# Restore global state so no later suite sees modified settings/player.
	Game.player = saved_player
	if had_25d:
		Settings.set_value("view_25d", old_25d, false)
	else:
		Settings.data.erase("view_25d")
	if had_follow:
		Settings.set_value("pilot_turrets_follow_mouse", old_follow, false)
	else:
		Settings.data.erase("pilot_turrets_follow_mouse")
	Sfx.stop_all()
	await t.step(4)

# --- helpers ---------------------------------------------------------------------------------

func _world(t: TestCtx, tag: String = "ShipVisuals") -> Node2D:
	var w := Node2D.new()
	w.name = "TestWorld_" + tag
	t.tree.root.add_child(w)
	Game.world = w
	return w

func _free_world(t: TestCtx, w: Node) -> void:
	Game.world = null
	if w != null and is_instance_valid(w):
		w.queue_free()
		await t.step(2)

func _add_cm(w: Node) -> CombatManager:
	var cm := CombatManager.new()
	w.add_child(cm)
	return cm

func _spawn(world: Node, design: ShipDesign, pos: Vector2, team: int = C.TEAM_PLAYER, rot: float = 0.0) -> Vessel:
	var v := Vessel.new()
	world.add_child(v)
	v.setup(design, {"pos": pos, "team": team, "rot": rot})
	return v

## Small powered gunboat: weapon at (0,0) facing +X, battery, reactor+radiator+cargo, cockpit.
func _gun_design(weapon_part: String = "wpn_pulse") -> ShipDesign:
	var d := ShipDesign.new()
	d.name = "VisualGunboat"
	var w_uid: int = d.add_part(weapon_part, Vector2i(0, 0), 0)
	d.add_part("battery", Vector2i(1, 0), 0)
	d.add_part("reactor_s", Vector2i(2, 0), 0)
	d.add_part("radiator", Vector2i(3, 0), 0)
	d.add_part("cargo_s", Vector2i(4, 0), 0)
	d.add_part("cockpit", Vector2i(1, 1), 0)
	d.parts[w_uid]["key"] = "part_1"
	return d

func _no_gun_design() -> ShipDesign:
	var d := ShipDesign.new()
	d.name = "VisualUnarmed"
	d.add_part("battery", Vector2i(0, 0), 0)
	d.add_part("reactor_s", Vector2i(1, 0), 0)
	d.add_part("radiator", Vector2i(2, 0), 0)
	d.add_part("cockpit", Vector2i(0, 1), 0)
	return d

func _set_fire(v: Vessel, on: bool, slot: String = "part_1") -> void:
	var fire: Dictionary = v.control.get("fire", {})
	if on:
		fire[slot] = true
	else:
		fire.erase(slot)
	v.control["fire"] = fire

func _make_stub_player(t: TestCtx, vessel: Vessel, state: int = Player.State.PILOT) -> StubPlayer:
	var p := StubPlayer.new()
	p.name = "VisualStubPlayer"
	p.vessel = vessel
	p.state = state
	t.tree.root.add_child(p)
	Game.player = p
	return p

func _aim_map(v: Vessel) -> Dictionary:
	if not v.has_meta(AIM_META):
		return {}
	var mv: Variant = v.get_meta(AIM_META)
	return mv if mv is Dictionary else {}

func _expected_local_angle(xf: Transform2D, mount: Vector2, target: Vector2) -> float:
	return (target - mount).rotated(-xf.get_rotation()).angle()

## Bare transform of the vessel rotated by `angle` (no translation) for pure math checks.
func _xf_rot(angle: float) -> Transform2D:
	return Transform2D(angle, Vector2.ZERO)

## Applies a model-space vector through the exterior mirror used by VesselHull/VesselGlow.
func _visual_model_vec(xf: Transform2D, model_vec: Vector2, mirrored: bool) -> Vector2:
	var v := Vector2(model_vec.x, -model_vec.y) if mirrored else model_vec
	return xf.basis_xform(v)

## World-space barrel direction produced by drawing a baked weapon sprite with the shipped
## transform helpers: draw_set_transform(pos, rot, scale) maps texture vector `t` to
## pos + R(rot) * (scale * t); `t` is the baked art's forward C.facing(part_rot).
func _sprite_world_barrel(xf: Transform2D, center: Vector2, part_rot: int, aim_local: float, mirrored: bool) -> Vector2:
	var delta: float = VesselHull.weapon_draw_delta(part_rot, aim_local, mirrored)
	var xt: Dictionary = VesselHull.sprite_draw_transform(center, delta, mirrored)
	var t: Vector2 = C.facing(part_rot)
	var sc: Vector2 = xt["scale"]
	var scaled := Vector2(t.x * sc.x, t.y * sc.y)
	var v_local: Vector2 = scaled.rotated(float(xt["rotation"]))
	return xf.basis_xform(v_local)

func _sprite_world_center(xf: Transform2D, center: Vector2, part_rot: int, aim_local: float, mirrored: bool) -> Vector2:
	var delta: float = VesselHull.weapon_draw_delta(part_rot, aim_local, mirrored)
	var xt: Dictionary = VesselHull.sprite_draw_transform(center, delta, mirrored)
	var p: Vector2 = xt["position"]
	return xf * p

# --- pure helpers ----------------------------------------------------------------------------

func _test_pure_helpers(t: TestCtx) -> void:
	# Baked base angle matches C.facing(rot) for every build rotation.
	for rot in 4:
		var base: float = VesselHull.weapon_base_angle(rot)
		var f: Vector2 = C.facing(rot)
		t.approx(angle_difference(base, f.angle()), 0.0, 0.00001, "weapon_base_angle(%d) matches C.facing" % rot)
		for aim in [-PI, -2.4, -1.0, -0.01, 0.0, 0.5, 1.5708, 2.7, PI - 0.001]:
			var d_un: float = VesselHull.weapon_draw_delta(rot, aim, false)
			t.approx(angle_difference(base + d_un, aim), 0.0, 0.00001, "unmirrored delta: base+delta == aim (rot %d, aim %.3f)" % [rot, aim])
			var d_mir: float = VesselHull.weapon_draw_delta(rot, aim, true)
			t.approx(angle_difference(base + d_mir, -aim), 0.0, 0.00001, "mirrored delta: base+delta == -aim (rot %d, aim %.3f)" % [rot, aim])

	# Mirror state follows cos(global_rotation) < 0 across all quadrants and near +/-PI/2.
	var angles := [-2.0 * PI, -PI - 0.001, -PI, -PI + 0.001, -2.4, -PI * 0.5 - 0.001, -PI * 0.5, -PI * 0.5 + 0.001, -0.3, 0.0, 0.3, PI * 0.5 - 0.001, PI * 0.5, PI * 0.5 + 0.001, 2.2, PI - 0.001, PI, PI + 0.001, 4.6, 2.0 * PI, 7.0]
	for a: float in angles:
		t.eq(VesselHull.is_mirrored_rotation(a), cos(a) < 0.0, "mirror flag matches cos(rot) < 0 at %.4f" % a)
	t.eq(VesselHull.is_mirrored_rotation(0.0), false, "facing right is not mirrored")
	t.eq(VesselHull.is_mirrored_rotation(PI), true, "facing left is mirrored")
	t.eq(VesselHull.is_mirrored_rotation(-PI), true, "-PI facing left is mirrored")
	t.eq(VesselHull.is_mirrored_rotation(PI * 0.5 - 0.001), false, "just before +90 deg not mirrored")
	t.eq(VesselHull.is_mirrored_rotation(PI * 0.5 + 0.001), true, "just past +90 deg mirrored")
	t.eq(VesselHull.is_mirrored_rotation(-PI * 0.5 - 0.001), true, "just past -90 deg mirrored")
	t.eq(VesselHull.is_mirrored_rotation(-PI * 0.5 + 0.001), false, "just before -90 deg not mirrored")

	# local_aim_angle: inverse global basis round trip and hull-facing default.
	for a: float in [-PI, -2.1, -PI * 0.5, -0.4, 0.0, 0.6, PI * 0.5, 2.9, PI]:
		var xf := _xf_rot(a)
		for dir_a: float in [-PI + 0.01, -1.3, -0.02, 0.0, 0.7, PI * 0.5, 2.8, PI - 0.01]:
			var world_dir := Vector2.RIGHT.rotated(dir_a)
			var local_a: float = WeaponController.local_aim_angle(xf, world_dir)
			var back_world: Vector2 = xf.basis_xform(Vector2.RIGHT.rotated(local_a))
			t.approx(angle_difference(back_world.angle(), world_dir.angle()), 0.0, 0.0001, "local_aim_angle round-trips world dir (hull %.2f, aim %.2f)" % [a, dir_a])
			var expected: float = dir_a - a
			t.approx(angle_difference(local_a, expected), 0.0, 0.0001, "local_aim_angle equals aim - global_rotation (hull %.2f, aim %.2f)" % [a, dir_a])
		for rot in 4:
			var base_local: float = WeaponController.local_aim_angle(xf, xf.basis_xform(C.facing(rot)))
			t.approx(angle_difference(base_local, VesselHull.weapon_base_angle(rot)), 0.0, 0.0001, "local_aim_angle of hull facing == rot*90deg (hull %.2f, rot %d)" % [a, rot])

# --- left-heading mirror pivot: reflect around hull centerline, not local origin -------------

func _test_mirror_center_pivot(t: TestCtx) -> void:
	var d := ShipDesign.new()
	d.add_part("hull", Vector2i(0, 3), 0)
	d.add_part("hull", Vector2i(0, 4), 0)
	var v := Vessel.new()
	v.design = d
	var mc: float = VesselHull.mirror_center_y(v)
	t.approx(mc, (3.0 + 2.0 * 0.5) * float(C.PART), 0.001, "mirror centerline is hull bounds middle row (not local y=0)")
	var held: Dictionary = VesselHull.sprite_draw_transform(Vector2(80.0, mc), 0.5, true, mc)
	t.approx((held["position"] as Vector2).distance_to(Vector2(80.0, mc)), 0.0, 0.001, "mirrored part on centerline stays put (no camera jump)")
	var reflected: Dictionary = VesselHull.sprite_draw_transform(Vector2(80.0, mc + 40.0), 0.0, true, mc)
	t.approx((reflected["position"] as Vector2).y, mc - 40.0, 0.001, "mirrored part reflects about centerline")
	v.free()

# --- sprite rotation pipeline (normal + mirrored) --------------------------------------------

func _test_sprite_pipeline(t: TestCtx) -> void:
	var pipeline_angles := [-PI - 0.35, -PI - 0.001, -PI, -PI + 0.001, -2.5, -1.4, -PI * 0.5, 0.0, 0.35, 1.1, PI * 0.5, PI * 0.5 + 0.001, 2.3, PI - 0.001, PI, PI + 0.001, PI + 0.4, 4.5, 5.9]
	var aim_locals := [-PI + 0.001, -2.6, -1.9, -PI * 0.5, -0.2, 0.0, 0.4, 1.1, PI * 0.5, 2.7, PI - 0.001]
	var center := Vector2(16.0, -48.0)
	var failures := 0
	for a: float in pipeline_angles:
		var xf := _xf_rot(a)
		var mirrored: bool = VesselHull.is_mirrored_rotation(a)
		for rot in 4:
			for aim: float in aim_locals:
				var world_aim: Vector2 = xf.basis_xform(Vector2.RIGHT.rotated(aim))
				var barrel: Vector2 = _sprite_world_barrel(xf, center, rot, aim, mirrored)
				if barrel.length() < 0.999 or world_aim.length() < 0.999:
					failures += 1
					continue
				var dot: float = barrel.normalized().dot(world_aim.normalized())
				if dot < 0.9999:
					failures += 1
				# Anchor stays at the rendered centre of the part (mirrored when hull is mirrored).
				var expected_c: Vector2 = xf * (Vector2(center.x, -center.y) if mirrored else center)
				if _sprite_world_center(xf, center, rot, aim, mirrored).distance_to(expected_c) > 0.001:
					failures += 1
	t.eq(failures, 0, "weapon sprite barrel matches world aim dir + anchor for all hull angles (incl. mirrored/near +/-PI), rots and aim angles")

	# Explicit left-heading sanity spot check: hull at PI (facing left, mirrored), weapon at (0,0)
	# aiming at a target straight up on screen must point the barrel straight up after mirroring.
	var xf_pi := _xf_rot(PI)
	var up_world := Vector2(0, -1)
	var aim_local_pi: float = WeaponController.local_aim_angle(xf_pi, up_world)
	t.ok(VesselHull.is_mirrored_rotation(PI), "hull at PI is mirrored")
	t.approx(angle_difference(aim_local_pi, PI * 0.5), 0.0, 0.0001, "hull at PI: world-up target is local +90deg in physics space")
	var barrel_pi: Vector2 = _sprite_world_barrel(xf_pi, Vector2.ZERO, 0, aim_local_pi, true)
	t.approx(angle_difference(barrel_pi.angle(), up_world.angle()), 0.0, 0.0001, "hull at PI: mirrored weapon sprite points at the real world target (up)")
	# And if the mirror adjustment were missing the barrel would point down: guard against regression.
	var wrong_delta: float = angle_difference(VesselHull.weapon_base_angle(0), aim_local_pi)
	# Without the mirror adjustment the sprite is drawn with delta=+PI/2 under rotate(-delta) and
	# scale (1,-1), which lands pointing world-down instead of up.
	var wrong_vis_local: Vector2 = Vector2(1, 0).rotated(-wrong_delta)
	var wrong_world: Vector2 = wrong_vis_local.rotated(PI)
	t.gt(wrong_world.y, 0.5, "sanity: unmirrored aim delta would visually point down at PI (mirror adjustment is required)")

	# Rotation by zero delta reproduces the static hull-facing barrel for every rotation.
	for rot in 4:
		for a: float in [-PI, -1.0, 0.0, 1.2, PI]:
			var xf := _xf_rot(a)
			var mirrored: bool = VesselHull.is_mirrored_rotation(a)
			var base_local: float = VesselHull.weapon_base_angle(rot)
			var barrel: Vector2 = _sprite_world_barrel(xf, center, rot, base_local, mirrored)
			var expected: Vector2 = _visual_model_vec(xf, Vector2.RIGHT, mirrored).rotated(base_local)
			t.approx(angle_difference(barrel.angle(), expected.angle()), 0.0, 0.0001, "zero-aim barrel equals unrotated baked hull-facing part (rot %d, hull %.2f)" % [rot, a])

# --- 2.5D depth pass -------------------------------------------------------------------------

func _test_depth_offsets(t: TestCtx) -> void:
	# Extrusion must be clearly visible (the old 3.6/4.8 px wall was practically invisible).
	t.ok(VesselHull.EXTRUDE_WORLD.x > 0.0 and VesselHull.EXTRUDE_WORLD.y > 0.0, "extrusion points toward bottom-right")
	t.ok(VesselHull.EXTRUDE_WORLD.length() >= 11.0, "extrusion depth is clearly visible (>= 11 px world length)")
	t.ok(VesselHull.WALL_STEPS.size() >= 5 and VesselHull.WALL_STEPS.size() <= 8, "bounded number of side-wall slices (got %d)" % VesselHull.WALL_STEPS.size())
	t.ok(VesselHull.SHADOW_STEPS.size() >= 3 and VesselHull.SHADOW_STEPS.size() <= 6, "bounded number of shadow steps (got %d)" % VesselHull.SHADOW_STEPS.size())
	var prev_frac := 2.0
	var prev_lum := 100.0
	for i in VesselHull.WALL_STEPS.size():
		var step: Array = VesselHull.WALL_STEPS[i]
		var frac: float = step[0]
		var col: Color = step[1]
		t.ok(frac > 0.0 and frac < 1.0, "wall slice fraction inside (0,1)")
		t.ok(frac < prev_frac - 0.05, "wall slices ordered far-to-near (%.2f < %.2f)" % [frac, prev_frac])
		var lum: float = col.get_luminance()
		if i > 0:
			t.ok(lum > prev_lum, "wall gets lighter toward the bevel lip (%.3f > %.3f)" % [lum, prev_lum])
		prev_frac = frac
		prev_lum = lum
	# The last-drawn slice is the lighter top lip; first is the darkest lower wall.
	var first_col: Color = VesselHull.WALL_STEPS[0][1]
	var lip_col: Color = VesselHull.WALL_STEPS[VesselHull.WALL_STEPS.size() - 1][1]
	t.ok(lip_col.get_luminance() > first_col.get_luminance() * 2.0, "bevel lip is distinctly lighter than the lower wall")
	t.ok(float(VesselHull.WALL_STEPS[VesselHull.WALL_STEPS.size() - 1][0]) <= 0.35, "bevel lip sits near the hull contour")
	var prev_shadow_len := 999.0
	var shadow_alpha_sum := 0.0
	for s: Array in VesselHull.SHADOW_STEPS:
		var off: Vector2 = s[0]
		var alpha: float = s[1]
		t.ok(off.x > 0.0 and off.y > 0.0, "shadow falls toward bottom-right")
		t.ok(off.length() < prev_shadow_len - 0.5, "shadow steps ordered far-to-near")
		t.ok(alpha > 0.0 and alpha < 0.4, "shadow alpha stays soft")
		t.ok(off.length() > VesselHull.EXTRUDE_WORLD.length(), "shadow reaches beyond the extruded wall")
		prev_shadow_len = off.length()
		shadow_alpha_sum += alpha
	t.ok(shadow_alpha_sum >= 0.45, "stacked soft shadow is clearly visible on planets")
	t.ok(ShadowOffsets_Count(t) <= 14, "2.5D silhouette pass uses a bounded number of draws (shadow+wall+contour)")
	t.ok(first_col.get_luminance() > 0.08, "outer wall slice is light enough to read on dark space")

	# World-space offsets remain fixed under hull rotation/mirroring: the model-space offset,
	# passed through the same mirror + rotation as the hull geometry, lands on the fixed world vec.
	for a: float in [-PI - 1.0, -PI, -2.4, -PI * 0.5, -PI * 0.5 + 0.001, 0.0, 0.4, PI * 0.5, PI * 0.5 + 0.001, 2.0, PI - 0.001, PI, PI + 0.001, 4.9, 6.2]:
		var mirrored: bool = VesselHull.is_mirrored_rotation(a)
		for off: Vector2 in [VesselHull.EXTRUDE_WORLD, Vector2(26.0, 32.0), Vector2(3.0, -7.0)]:
			var m: Vector2 = VesselHull.model_offset_for_world(off, a, mirrored)
			var world: Vector2 = _visual_model_vec(_xf_rot(a), m, mirrored)
			t.approx(world.x, off.x, 0.0001, "2.5D offset world X fixed under rotation/mirror (hull %.3f, mir %s)" % [a, str(mirrored)])
			t.approx(world.y, off.y, 0.0001, "2.5D offset world Y fixed under rotation/mirror (hull %.3f, mir %s)" % [a, str(mirrored)])

func ShadowOffsets_Count(_t: TestCtx) -> int:
	return VesselHull.WALL_STEPS.size() + VesselHull.SHADOW_STEPS.size() + 2

func _test_depth_toggle(t: TestCtx) -> void:
	Settings.set_value("view_25d", true, false)
	t.eq(VesselHull.depth_enabled(), true, "view_25d true -> depth pass on")
	Settings.set_value("view_25d", false, false)
	t.eq(VesselHull.depth_enabled(), false, "view_25d false -> depth pass off")
	Settings.set_value("view_25d", true, false)
	t.eq(VesselHull.depth_enabled(), true, "view_25d restored on")

# --- turret aim metadata ---------------------------------------------------------------------

func _test_turret_aim_tracking(t: TestCtx) -> void:
	var w := _world(t, "AimTrack")
	var cm := _add_cm(w)
	await t.step(1)
	var proj: Projectiles = cm.projectiles
	var v := _spawn(w, _gun_design(), Vector2(120.0, -40.0), C.TEAM_PLAYER, 0.7)
	await t.step(1)
	var wc: WeaponController = cm.controller_for(v)
	var uid: int = v.design.part_at(Vector2i(0, 0))
	t.ok(wc != null and wc.weapon_count() == 1, "turret vessel has one weapon controller")
	# Headless & no player: default hull/part facing is stored as a local angle.
	var amap := _aim_map(v)
	t.ok(amap.has(uid), "aim metadata exists for the weapon uid while idle")
	t.approx(angle_difference(float(amap.get(uid, 99.0)), VesselHull.weapon_base_angle(0)), 0.0, 0.001, "idle aim equals part facing (+X at rot 0)")
	t.ok(absf(v.global_transform.get_rotation() - 0.7) < 0.01, "spawned hull keeps its rotated world rotation")
	t.approx(angle_difference(float(amap.get(uid, 99.0)), 0.0), 0.0, 0.001, "idle local aim is the base local facing even on a rotated hull")

	# Rotate the weapon part to rot 2 (points -X) and verify default facing follows the part.
	var d2 := _gun_design()
	d2.parts[d2.part_at(Vector2i(0, 0))]["rot"] = 2
	v.setup(d2, {"pos": Vector2(120.0, -40.0), "team": C.TEAM_PLAYER, "rot": 0.0})
	await t.step(2)
	uid = v.design.part_at(Vector2i(0, 0))
	# The 1x1 weapon at (0,0) rotated doesn't change size, but rot is preserved in design.parts.
	amap = _aim_map(v)
	t.ok(amap.has(uid), "aim metadata present after rebuild with rotated weapon")
	t.approx(angle_difference(float(amap.get(uid, 99.0)), PI), 0.0, 0.001, "rot 2 weapon defaults to local PI (hull facing)")

	# Gunner target tracking with rotated hull: update every tick while NOT firing (and while cooldown).
	v.setup(_gun_design(), {"pos": Vector2(120.0, -40.0), "team": C.TEAM_PLAYER, "rot": 0.9})
	await t.step(1)
	uid = v.design.part_at(Vector2i(0, 0))
	wc = cm.controller_for(v)
	var stub := _make_stub_player(t, v)
	Settings.set_value("pilot_turrets_follow_mouse", true, false)
	var target_angles := [-2.5, -1.2, -0.1, 0.8, 1.9, PI, 2.7, -2.9]
	var ok_track := true
	for ta: float in target_angles:
		var mount: Vector2 = v.part_world_pos(uid)
		var tgt: Vector2 = mount + Vector2(160.0, 0.0).rotated(ta)
		v.set_meta("gunner_aim_pos", tgt)
		await t.step(1)
		var cur_map := _aim_map(v)
		var got: float = float(cur_map.get(uid, 99.0))
		var want: float = _expected_local_angle(v.global_transform, v.part_world_pos(uid), tgt)
		if absf(angle_difference(got, want)) > 0.002:
			ok_track = false
	t.ok(ok_track, "gunner target updates turret local aim metadata every tick without firing")
	t.eq(wc.shots_fired, 0, "no shots fired while tracking without trigger")

	# Tracking continues during weapon cooldown (after a shot) and ignores targets closer than 5 px.
	v.set_meta("gunner_aim_pos", v.part_world_pos(uid) + Vector2(160.0, 0.0))
	_set_fire(v, true)
	await t.step(1)
	_set_fire(v, false)
	var fired_once: int = wc.shots_fired
	t.ok(fired_once >= 1, "pulse fired once trigger held")
	await t.step(1)
	var tgt_cd: Vector2 = v.part_world_pos(uid) + Vector2(0.0, 150.0)
	v.set_meta("gunner_aim_pos", tgt_cd)
	await t.step(1)
	var map_cd := _aim_map(v)
	var want_cd: float = _expected_local_angle(v.global_transform, v.part_world_pos(uid), tgt_cd)
	t.approx(angle_difference(float(map_cd.get(uid, 99.0)), want_cd), 0.0, 0.002, "aim metadata keeps tracking during cooldown")
	t.eq(wc.shots_fired, fired_once, "no extra shot while cooling down")
	# Guard threshold: a target 3 px away is ignored (aim stays at the default hull/part facing).
	# Turn mouse-follow off for this check so it is independent of whether a real cursor exists.
	Settings.set_value("pilot_turrets_follow_mouse", false, false)
	var mount_now: Vector2 = v.part_world_pos(uid)
	v.set_meta("gunner_aim_pos", mount_now + Vector2(3.0, 0.0))
	await t.step(1)
	t.approx(angle_difference(float(_aim_map(v).get(uid, 99.0)), VesselHull.weapon_base_angle(0)), 0.0, 0.002, "target closer than 5 px is ignored (hull facing kept)")
	# A target just outside the threshold does snap.
	var far_dir_world := Vector2(6.2, 0.0)
	v.set_meta("gunner_aim_pos", v.part_world_pos(uid) + far_dir_world)
	await t.step(1)
	var want_guard: float = _expected_local_angle(v.global_transform, v.part_world_pos(uid), v.part_world_pos(uid) + far_dir_world)
	t.approx(angle_difference(float(_aim_map(v).get(uid, 99.0)), want_guard), 0.0, 0.005, "target beyond 5 px is tracked")

	# Mouse-follow behavior: headless stays deterministic hull facing; in a real display window the
	# player-piloted weapon follows the world mouse position (unless the cursor is within 5 px).
	Settings.set_value("pilot_turrets_follow_mouse", true, false)
	v.remove_meta("gunner_aim_pos")
	await t.step(1)
	var idle_aim: float = float(_aim_map(v).get(uid, 99.0))
	if DisplayServer.get_name() == "headless":
		t.approx(angle_difference(idle_aim, VesselHull.weapon_base_angle(0)), 0.0, 0.001, "headless mouse-follow stays deterministic hull facing")
	else:
		var m_pos: Vector2 = Game.world_mouse()
		var mount_m: Vector2 = v.part_world_pos(uid)
		if (m_pos - mount_m).length_squared() > WeaponController.AIM_MIN_DIST_SQ:
			var want_mouse: float = _expected_local_angle(v.global_transform, mount_m, m_pos)
			t.approx(angle_difference(idle_aim, want_mouse), 0.0, 0.01, "windowed mouse-follow aims the turret at the world cursor")
		else:
			t.approx(angle_difference(idle_aim, VesselHull.weapon_base_angle(0)), 0.0, 0.002, "cursor within 5 px keeps hull facing")

	proj.clear()
	_set_fire(v, false)
	stub.queue_free()
	Game.player = null
	await _free_world(t, w)

# --- fired direction matches visual aim ------------------------------------------------------

func _test_fire_matches_visual_aim(t: TestCtx) -> void:
	var w := _world(t, "FireAim")
	var cm := _add_cm(w)
	await t.step(1)
	var proj: Projectiles = cm.projectiles
	# Left-heading hull (mirrored) at an intermediate angle -> catches mirror sign mistakes.
	var v := _spawn(w, _gun_design(), Vector2.ZERO, C.TEAM_PLAYER, PI + 0.22)
	await t.step(1)
	var wc: WeaponController = cm.controller_for(v)
	var uid: int = v.design.part_at(Vector2i(0, 0))
	var stub := _make_stub_player(t, v)
	var seen: Dictionary = {}
	var target_angle := -2.4
	v.set_meta("gunner_aim_pos", v.part_world_pos(uid) + Vector2(180.0, 0.0).rotated(target_angle))
	_set_fire(v, true)
	var shots_checked := 0
	var aim_matches := true
	var visual_matches := true
	var meta_matches_target := true
	for tick in 45:
		target_angle += 0.31
		var mount_before: Vector2 = v.part_world_pos(uid)
		var tgt: Vector2 = mount_before + Vector2(180.0, 0.0).rotated(target_angle)
		v.set_meta("gunner_aim_pos", tgt)
		await t.step(1)
		var cur_map := _aim_map(v)
		if not cur_map.has(uid):
			meta_matches_target = false
			continue
		var aim_local: float = float(cur_map[uid])
		var want_local: float = _expected_local_angle(v.global_transform, v.part_world_pos(uid), tgt)
		if absf(angle_difference(aim_local, want_local)) > 0.01:
			meta_matches_target = false
		for id: int in proj.active_ids():
			if seen.has(id):
				continue
			seen[id] = true
			shots_checked += 1
			var pvel: Vector2 = proj.projectile_vel(id)
			var svel: Vector2 = v.linear_velocity
			var fired_dir: Vector2 = (pvel - svel).normalized()
			# World direction the turret metadata says the weapon is aiming along.
			var meta_world: Vector2 = v.global_transform.basis_xform(Vector2.RIGHT.rotated(aim_local)).normalized()
			# Independent target direction from the actual mount position.
			var tgt_dir: Vector2 = (tgt - v.part_world_pos(uid)).normalized()
			if fired_dir.dot(tgt_dir) < 0.995:
				aim_matches = false
			# Visual barrel produced by the shipped sprite transform helpers must match the shot.
			var xf: Transform2D = v.global_transform
			var xf_basis := Transform2D(xf.get_rotation(), Vector2.ZERO)
			var mirrored: bool = VesselHull.is_mirrored_rotation(xf.get_rotation())
			var barrel: Vector2 = _sprite_world_barrel(xf_basis, Vector2.ZERO, 0, aim_local, mirrored).normalized()
			if barrel.dot(fired_dir) < 0.995:
				visual_matches = false
		if shots_checked >= 3 and tick >= 32:
			break
	_set_fire(v, false)
	t.ok(shots_checked >= 3, "tracked weapon fired >= 3 shots while target swept around (got %d)" % shots_checked)
	t.ok(meta_matches_target, "turret aim metadata tracked the moving gunner target every tick between shots")
	t.ok(aim_matches, "fired projectile direction matches the gunner target direction")
	t.ok(visual_matches, "visual weapon barrel direction (mirrored hull helpers) matches fired projectile direction")
	proj.clear()
	stub.queue_free()
	Game.player = null
	await _free_world(t, w)

# --- prune / clear ---------------------------------------------------------------------------

func _test_prune_and_clear(t: TestCtx) -> void:
	var w := _world(t, "Prune")
	var cm := _add_cm(w)
	await t.step(1)
	var proj: Projectiles = cm.projectiles
	var d := _gun_design()
	var uid2: int = d.add_part("wpn_pulse", Vector2i(0, 1), 0)
	d.parts[uid2]["key"] = "part_1"
	var v := _spawn(w, d, Vector2.ZERO, C.TEAM_PLAYER, 0.0)
	await t.step(2)
	var wc: WeaponController = cm.controller_for(v)
	var uid1: int = v.design.part_at(Vector2i(0, 0))
	t.eq(wc.weapon_count(), 2, "two weapon controllers tracked on the two-gun design")
	var stub := _make_stub_player(t, v)
	v.set_meta("gunner_aim_pos", Vector2(100.0, 30.0))
	await t.step(1)
	var amap := _aim_map(v)
	t.ok(amap.has(uid1) and amap.has(uid2), "aim metadata contains both weapon uids")
	# Destroy the first weapon: its uid must be pruned while the remaining weapon stays tracked.
	v.destroy_part(uid1, "test")
	await t.step(2)
	amap = _aim_map(v)
	t.eq(wc.weapon_count(), 1, "weapon list rebuilt to one weapon after destroy")
	t.ok(not amap.has(uid1), "destroyed weapon uid pruned from aim metadata")
	t.ok(amap.has(uid2), "surviving weapon uid remains in aim metadata")
	t.eq(amap.size(), 1, "aim metadata holds only live weapon uids")
	# Destroy the last weapon: metadata is cleared to an empty dictionary.
	v.destroy_part(uid2, "test")
	await t.step(2)
	amap = _aim_map(v)
	t.ok(v.has_meta(AIM_META), "aim metadata key remains present when no weapons remain")
	t.eq(amap.size(), 0, "aim metadata empty after all weapons removed")
	proj.clear()
	stub.queue_free()
	Game.player = null
	await _free_world(t, w)

	# A fresh vessel with no weapons at all also publishes an empty aim map.
	var w2 := _world(t, "NoGuns")
	var cm2 := _add_cm(w2)
	await t.step(1)
	var v2 := _spawn(w2, _no_gun_design(), Vector2.ZERO, C.TEAM_PLAYER, 0.0)
	await t.step(2)
	t.eq(_aim_map(v2).size(), 0, "unarmed vessel has empty aim metadata")

	# Removing the last weapon via design + rebuild() also empties the aim map.
	var v3 := _spawn(w2, _gun_design(), Vector2(0.0, 300.0), C.TEAM_PLAYER, 0.0)
	await t.step(2)
	var uid3: int = v3.design.part_at(Vector2i(0, 0))
	t.ok(_aim_map(v3).has(uid3), "new vessel tracks its weapon uid")
	var d_removed := v3.design.clone()
	d_removed.remove_part(uid3)
	v3.setup(d_removed, {"pos": Vector2(0.0, 300.0), "team": C.TEAM_PLAYER, "rot": 0.0})
	await t.step(2)
	t.eq(_aim_map(v3).size(), 0, "rebuilding without weapon parts clears aim metadata")
	await _free_world(t, w2)

# --- mirror integration with a live vessel ---------------------------------------------------

func _test_mirror_with_vessel(t: TestCtx) -> void:
	var w := _world(t, "Mirror")
	var cm := _add_cm(w)
	await t.step(1)
	var proj: Projectiles = cm.projectiles
	var v := _spawn(w, _gun_design(), Vector2(50.0, 20.0), C.TEAM_PLAYER, 0.0)
	await t.step(1)
	var wc: WeaponController = cm.controller_for(v)
	var uid: int = v.design.part_at(Vector2i(0, 0))
	var stub := _make_stub_player(t, v)
	var hull: VesselHull = v.get("_hull") as VesselHull
	var glow: VesselGlow = v.get("_glow") as VesselGlow
	var plumes: VesselPlumes = v.get("_plumes") as VesselPlumes
	t.ok(hull != null and glow != null and plumes != null, "vessel has hull, glow and plume draw nodes")

	var angles := [-PI - 0.6, -PI - 0.002, -PI, -PI + 0.002, -2.3, -PI * 0.5 - 0.3, -PI * 0.5, -PI * 0.5 + 0.3, -0.5, 0.0, 0.5, PI * 0.5 - 0.3, PI * 0.5, PI * 0.5 + 0.3, 2.1, PI - 0.002, PI, PI + 0.002, PI + 0.6, 4.4, 2.0 * PI + 0.4]
	var upright_ok := true
	var visual_aim_ok := true
	var offset_ok := true
	var redraw_ok := true
	var expected_mirror_ok := true
	for a: float in angles:
		v.global_rotation = a
		v.angular_velocity = 0.0
		# Put a gunner target to the upper-left of the ship (changes across iterations).
		var tgt: Vector2 = v.part_world_pos(uid) + Vector2(180.0, 0.0).rotated(-2.2 + a * 0.35)
		v.set_meta("gunner_aim_pos", tgt)
		await t.step(2)
		var actual_rot: float = v.global_transform.get_rotation()
		var mirrored: bool = VesselHull.is_mirrored_rotation(actual_rot)
		if mirrored != (cos(actual_rot) < 0.0):
			expected_mirror_ok = false
		if absf(cos(actual_rot)) > 1e-6 and mirrored != (v.global_transform.x.x < 0.0):
			expected_mirror_ok = false
		if absf(angle_difference(actual_rot, a)) > 0.05:
			expected_mirror_ok = false
		var amap := _aim_map(v)
		if not amap.has(uid):
			visual_aim_ok = false
			continue
		var aim_local: float = float(amap[uid])
		var want_local: float = _expected_local_angle(v.global_transform, v.part_world_pos(uid), tgt)
		if absf(angle_difference(aim_local, want_local)) > 0.01:
			visual_aim_ok = false
		# Check the full visual pipeline for this live hull state.
		var xf_basis := Transform2D(v.global_transform.get_rotation(), Vector2.ZERO)
		var aim_world: Vector2 = xf_basis.basis_xform(Vector2.RIGHT.rotated(aim_local)).normalized()
		var barrel: Vector2 = _sprite_world_barrel(xf_basis, Vector2.ZERO, 0, aim_local, mirrored).normalized()
		var real_target_dir: Vector2 = (tgt - v.part_world_pos(uid)).normalized()
		if barrel.dot(aim_world) < 0.9995 or barrel.dot(real_target_dir) < 0.995:
			visual_aim_ok = false
		# Visual top vector must stay screen-up in both orientations (no upside-down reads).
		var visual_top: Vector2 = _visual_model_vec(xf_basis, Vector2(0, -1), mirrored).normalized()
		if visual_top.y > 0.02:
			upright_ok = false
		# Visual forward vector must still point where the physics hull faces.
		var visual_fwd: Vector2 = _visual_model_vec(xf_basis, Vector2(1, 0), mirrored).normalized()
		if visual_fwd.dot(xf_basis.basis_xform(Vector2(1, 0)).normalized()) < 0.9995:
			upright_ok = false
		# World-space 2.5D offset remains fixed despite rotation and mirroring.
		var m_off: Vector2 = VesselHull.model_offset_for_world(VesselHull.EXTRUDE_WORLD, v.global_transform.get_rotation(), mirrored)
		var w_off: Vector2 = _visual_model_vec(xf_basis, m_off, mirrored)
		if w_off.distance_to(VesselHull.EXTRUDE_WORLD) > 0.01:
			offset_ok = false
		# Hull/glow receive transform-change notifications for rotation/mirror redraws.
		if hull != null:
			var drawn_rot_v: Variant = hull.get("_drawn_grot")
			if drawn_rot_v != null and absf(angle_difference(float(drawn_rot_v), v.global_transform.get_rotation())) > 0.02:
				redraw_ok = false
	t.ok(expected_mirror_ok, "mirror state matches cos(global_rotation) < 0 on live vessel (incl. near +/-PI and +/-PI/2)")
	t.ok(visual_aim_ok, "live vessel turret aim metadata + mirrored sprite pipeline point at the gunner target at all tested angles")
	t.ok(upright_ok, "rendered hull top stays screen-up and heading matches physics facing across all angles")
	t.ok(offset_ok, "2.5D extrusion offset stays fixed in world space on live rotated+mirrored vessel")
	t.ok(redraw_ok, "hull redraw state follows vessel rotation changes (transform notification)")

	# Physics/collision transform is untouched by the visual mirror: basis stays a pure rotation.
	v.global_rotation = PI + 0.2
	v.angular_velocity = 0.0
	await t.step(2)
	var xf: Transform2D = v.global_transform
	t.approx(xf.x.length(), 1.0, 0.001, "physics basis x scale unchanged (no mirror in physics transform)")
	t.approx(xf.y.length(), 1.0, 0.001, "physics basis y scale unchanged (no mirror in physics transform)")
	t.approx(xf.x.dot(xf.y), 0.0, 0.001, "physics basis stays orthogonal (pure rotation)")
	t.ok(VesselHull.is_mirrored_rotation(xf.get_rotation()), "heading-left vessel is visually mirrored while physics basis is unmirrored")

	# Glow metadata helper agrees with the vessel's aim map (VesselGlow uses it for emissive parts).
	t.ok(VesselHull.turret_aim_map(v).has(uid), "VesselHull.turret_aim_map exposes live weapon aim to glow pass")
	t.eq(VesselHull.part_rot_for(v, uid), 0, "part_rot_for reads placed part rotation")
	proj.clear()
	stub.queue_free()
	Game.player = null
	await _free_world(t, w)

# --- player state gate -----------------------------------------------------------------------

func _test_player_state_gate(t: TestCtx) -> void:
	var w := _world(t, "StateGate")
	var cm := _add_cm(w)
	await t.step(1)
	var v := _spawn(w, _gun_design(), Vector2.ZERO, C.TEAM_PLAYER, 0.0)
	await t.step(1)
	var proj: Projectiles = cm.projectiles
	var wc: WeaponController = cm.controller_for(v)
	t.ok(wc != null, "controller exists for state gate test")
	Game.player = null
	t.eq(WeaponController._player_pilots(v), false, "no player -> not piloting")
	var stub := _make_stub_player(t, v, Player.State.PILOT)
	t.eq(WeaponController._player_pilots(v), true, "player at helm in PILOT state counts as piloting")
	stub.state = Player.State.ON_FOOT
	t.eq(WeaponController._player_pilots(v), false, "player on foot is not piloting (no cursor turret tracking inside)")
	stub.state = Player.State.MENU
	t.eq(WeaponController._player_pilots(v), false, "menu/pause state is not piloting")
	stub.state = Player.State.BUILDER
	t.eq(WeaponController._player_pilots(v), false, "builder state is not piloting")
	stub.state = Player.State.PILOT
	var other := _spawn(w, _no_gun_design(), Vector2(0.0, 400.0), C.TEAM_PLAYER, 0.0)
	stub.vessel = other
	t.eq(WeaponController._player_pilots(v), false, "player linked to another vessel is not piloting this vessel")
	stub.vessel = v
	# aim_dir_for defaults to hull facing when follow-mouse is off; with it on, only a real display
	# window aims at the cursor and headless stays deterministic hull-facing.
	Settings.set_value("pilot_turrets_follow_mouse", false, false)
	var part: Dictionary = v.design.parts[v.design.part_at(Vector2i(0, 0))]
	var xf: Transform2D = v.global_transform
	var w_uid: int = v.design.part_at(Vector2i(0, 0))
	var dir: Vector2 = wc.aim_dir_for(part, v.part_world_pos(w_uid), xf)
	t.approx(dir.dot(xf.basis_xform(C.facing(0)).normalized()), 1.0, 0.0001, "aim_dir_for with follow-mouse off uses hull facing")
	Settings.set_value("pilot_turrets_follow_mouse", true, false)
	dir = wc.aim_dir_for(part, v.part_world_pos(w_uid), xf)
	if DisplayServer.get_name() == "headless":
		t.approx(dir.dot(xf.basis_xform(C.facing(0)).normalized()), 1.0, 0.0001, "headless aim_dir_for ignores the cursor and uses hull facing")
	else:
		var m_pos: Vector2 = Game.world_mouse()
		var to_m: Vector2 = m_pos - v.part_world_pos(w_uid)
		if to_m.length_squared() > WeaponController.AIM_MIN_DIST_SQ:
			t.approx(dir.dot(to_m.normalized()), 1.0, 0.001, "windowed aim_dir_for points at the world cursor")
		else:
			t.approx(dir.dot(xf.basis_xform(C.facing(0)).normalized()), 1.0, 0.0001, "cursor within 5 px keeps hull facing")
	# Handle path survives a vessel without a design/weapons.
	v.setup(_no_gun_design(), {"pos": Vector2.ZERO, "team": C.TEAM_PLAYER, "rot": 0.0})
	await t.step(2)
	t.eq(_aim_map(v).size(), 0, "aim metadata is cleared when weapon list becomes empty")
	proj.clear()
	stub.queue_free()
	Game.player = null
	await _free_world(t, w)

# --- headless draw-path smoke test -----------------------------------------------------------

func _test_visual_smoke(t: TestCtx) -> void:
	var w := _world(t, "Smoke")
	var cm := _add_cm(w)
	await t.step(1)
	# Plasma caster has an emissive map; thruster_m gives plumes; hull keeps the silhouette.
	var d := ShipDesign.new()
	d.name = "VisualSmoke"
	d.add_part("wpn_plasma", Vector2i(0, 0), 0)
	d.add_part("thruster_m", Vector2i(1, 0), 0)
	d.add_part("battery", Vector2i(2, 0), 0)
	d.add_part("reactor_s", Vector2i(3, 0), 0)
	d.add_part("radiator", Vector2i(4, 0), 0)
	d.add_part("cockpit", Vector2i(1, 1), 0)
	var w_uid: int = d.part_at(Vector2i(0, 0))
	d.parts[w_uid]["key"] = "part_1"
	var v := _spawn(w, d, Vector2.ZERO, C.TEAM_PLAYER, 0.0)
	await t.step(2)
	var hull: VesselHull = v.get("_hull") as VesselHull
	var glow: VesselGlow = v.get("_glow") as VesselGlow
	var plumes: VesselPlumes = v.get("_plumes") as VesselPlumes
	t.ok(hull != null and glow != null and plumes != null, "smoke vessel has hull/glow/plume nodes")
	t.ok(v.get_meta(AIM_META) is Dictionary and (v.get_meta(AIM_META) as Dictionary).has(w_uid), "smoke vessel publishes weapon aim metadata")
	t.ok(v._vis_emissive.size() >= 1, "smoke vessel has an emissive part for the glow pass")
	t.ok(v._sil_tex != null and v._sil_rect.size.x > 0.0, "smoke vessel built its merged silhouette mask")
	# Force redraws across normal/mirrored orientations and active thrust/fire: must not error.
	Settings.set_value("view_25d", true, false)
	var stub := _make_stub_player(t, v)
	for a: float in [0.0, 0.8, PI * 0.5, PI, PI + 0.5, 2.0 * PI]:
		v.global_rotation = a
		v.angular_velocity = 0.0
		v.control["thrust"] = Vector2(1.0, 0.0)
		v.control["fire"] = {"part_1": true}
		if hull != null:
			hull.queue_redraw()
		if glow != null:
			glow.queue_redraw()
		if plumes != null:
			plumes.queue_redraw()
		await t.step(2)
	v.control["thrust"] = Vector2.ZERO
	v.control["fire"] = {}
	await t.step(2)
	cm.projectiles.clear()
	t.ok(hull != null and is_instance_valid(hull) and glow != null and is_instance_valid(glow), "hull/glow nodes survive redraw smoke pass")
	stub.queue_free()
	Game.player = null
	await _free_world(t, w)
