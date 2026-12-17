extends RefCounted
## Breaker: on-foot transitions inside ships (attack 2 of the boarding / transitions brief).
## Leave cockpit -> walk -> sit in every example ship kind, walk through the dock tube both ways,
## undock from the helm of a claimed ship, leave the cockpit of a helmless ship, enter on foot while
## the ship spins at 5 rad/s, and stay on foot while the ship explodes/splits.

const Harness := preload("res://tests/breaker/boarding/harness.gd")

var h: Harness

func run(t: TestCtx) -> void:
	h = Harness.new(t, "onfoot_ships")
	await h.boot()
	await _case_every_ship_kind()
	await _case_dock_tube_round_trip()
	await _case_undock_from_claimed_helm()
	await _case_helmless_ship()
	await _case_spin_enter_on_foot()
	await _case_explode_while_on_foot()
	await _case_split_while_on_foot_in_detached_room()
	await _check_m4_hooks()
	await h.shutdown()

# --- helpers ---------------------------------------------------------------------------------

func _walk(ch: Character, dir: Vector2, speed: float, frames: int) -> void:
	for i in frames:
		ch.move_local(dir, speed, Harness.DT)

func _find_walk_dir(inter: ShipInterior, from: Vector2) -> Vector2:
	var tile := Vector2i(floori(from.x / float(C.ITILE)), floori(from.y / float(C.ITILE)))
	for d: Vector2i in [Vector2i(1, 0), Vector2i(0, 1), Vector2i(-1, 0), Vector2i(0, -1)]:
		if inter.is_walkable(tile + d):
			return Vector2(d)
	return Vector2.RIGHT

func _spawn_point() -> Vector2:
	var arena := Game.world
	if arena != null and arena.get("spawn_point") is Vector2:
		return arena.get("spawn_point")
	return Vector2.ZERO

# --- 1. every ship kind ----------------------------------------------------------------------

func _case_every_ship_kind() -> void:
	var p := h.player()
	var designs: Array = [
		["starter", ExampleDesigns.starter_ship()],
		["gunship", ExampleDesigns.gunship()],
		["mothership", ExampleDesigns.mothership()],
		["station", ExampleDesigns.station()],
	]
	for entry_v: Variant in designs:
		var entry: Array = entry_v
		var nm := str(entry[0])
		var d: ShipDesign = entry[1]
		var label := "ship kind %s" % nm
		var a := await h.fresh_player_ship(d, Transform2D(0.0, _spawn_point()))
		await h.t.step(3)
		var inter: ShipInterior = a.get_interior()
		var helm := OnFootPlayer.find_helm_prop(inter)
		print("   [%s] parts=%d rooms=%d doors=%d props=%d helm=%s can_leave=%s prompt='%s'" % [nm, a.design.part_count(), inter.rooms.size(), inter.doors.size(), inter.props.size(), str(not helm.is_empty()), str(p.can_leave_cockpit()), p.prompt_text()])
		h.t.eq(p.state, Player.State.PILOT, "%s: starts in PILOT" % label)
		h.t.gt(float(inter.rooms.size()), 0.0, "%s: has interior rooms" % label)
		var prompt_before: String = p.prompt_text()
		if not p.can_leave_cockpit():
			h.t.eq(prompt_before, "", "%s: undocked prompt is empty without a helm prop (got '%s')" % [label, prompt_before])
		# Real input path: tap F in PILOT.
		await h.tap("interact")
		if p.can_leave_cockpit():
			h.t.eq(p.state, Player.State.ON_FOOT, "%s: tapping F leaves the cockpit" % label)
			h.t.eq(p.prompt_text().find("Sit at helm") >= 0, true, "%s: prompt at the helm offers Sit at helm (got '%s')" % [label, p.prompt_text()])
			var ch: Character = p.character
			h.t.ok(ch != null and is_instance_valid(ch) and ch.vessel == a, "%s: character is inside the piloted ship" % label)
			if ch != null and is_instance_valid(ch):
				h.check_char_walkable(label + " at helm", ch, inter)
				h.t.ok(h.cam().get_target() == ch, "%s: camera follows the character" % label)
				# Walk a couple of tiles in a walkable direction and back.
				var dir := _find_walk_dir(inter, ch.interior_pos)
				var start_pos: Vector2 = ch.interior_pos
				_walk(ch, dir, OnFootData.WALK_SPEED, 14)
				var mid_pos: Vector2 = ch.interior_pos
				h.t.gt(mid_pos.distance_to(start_pos), 2.0, "%s: character walks inside the ship (moved %.2f px)" % [label, mid_pos.distance_to(start_pos)])
				h.check_char_walkable(label + " after walking", ch, inter)
				_walk(ch, -dir, OnFootData.WALK_SPEED, 30)
				h.check_char_walkable(label + " after walking back", ch, inter)
				# Back to the helm spot and sit with F.
				await h.place(ch, a, OnFootPlayer.helm_stand_spot(inter))
				await h.t.step(2)
				h.t.ok(p.prompt_text().find("Sit at helm") >= 0, "%s: at the helm the prompt offers Sit at helm (got '%s')" % [label, p.prompt_text()])
				await h.tap("interact")
				h.t.eq(p.state, Player.State.PILOT, "%s: tapping F at the helm sits back down" % label)
				h.t.eq(p.vessel, a, "%s: still piloting the same ship" % label)
				h.t.eq(a.pilot, p.character, "%s: seated character is vessel.pilot" % label)
				h.t.eq(h.t.tree.paused, false, "%s: tree unpaused after the round trip" % label)
				await h.check_invariants(label + " seated")
		else:
			# No helm prop: tapping F must leave the player in the pilot seat (there would be no
			# helm prop to sit back down at, which used to soft-lock the game on foot).
			h.t.eq(p.state, Player.State.PILOT, "%s: tapping F in PILOT does not leave a helmless cockpit (state=%d, helm_prop=%s)" % [label, p.state, str(not helm.is_empty())])
			h.t.eq(p.enter_on_foot(), false, "%s: enter_on_foot() refuses a ship without a helm prop" % label)
			await h.tap("interact")
			h.t.eq(p.state, Player.State.PILOT, "%s: another F tap keeps the player in PILOT" % label)
			h.t.eq(p.prompt_text(), "", "%s: no leave-cockpit prompt without a helm prop (got '%s')" % [label, p.prompt_text()])
			h.t.eq(h.t.tree.paused, false, "%s: tree unpaused" % label)
			h.t.ok(not p.sit_at_helm(), "%s: sit_at_helm() is inert while still in PILOT" % label)
		await h.check_invariants(label + " after case")
		await h.cleanup_extras()

# --- 2. dock tube round trip -----------------------------------------------------------------

func _dock_a_b() -> Array:
	var p := h.player()
	var a := await h.fresh_player_ship()
	a.global_transform = Transform2D(0.0, Vector2(-198.0, -160.0))
	a.linear_velocity = Vector2.ZERO
	a.angular_velocity = 0.0
	a.reset_physics_interpolation()
	var b := await h.spawn_vessel(ExampleDesigns.starter_ship(), Transform2D(PI, Vector2(300.0, 0.0)), C.TEAM_PIRATE)
	await h.t.step(3)
	h.t.ok(p.boarding.has_candidate(), "dock setup: candidate found")
	p.boarding.begin_dock(b, p.boarding.candidate)
	await h.t.step(72)
	h.t.eq(b.docked_to, a, "dock setup: docked after the ease")
	return [a, b]

func _case_dock_tube_round_trip() -> void:
	var label := "dock tube round trip"
	var r := await _dock_a_b()
	var a: Vessel = r[0]
	var b: Vessel = r[1]
	var p := h.player()
	var ch := await h.enter()
	h.t.ok(ch != null and ch.vessel == a, "%s: on foot in A" % label)
	await h.place(ch, a, Vector2(204.0, 76.0))
	ch.face_local(0.0)
	await h.t.step(2)
	var ai: ShipInterior = a.get_interior()
	var bi: ShipInterior = b.get_interior()
	h.t.eq(ai.room_at(ch.interior_pos) >= 0, true, "%s: character starts in A's airlock" % label)
	# Walk right (world +x) through the tube into B.
	var switched := false
	var max_world_jump := 0.0
	for i in 120:
		if ch.vessel != a:
			switched = true
			break
		var prev_world: Vector2 = ch.world_pos()
		ch.move_local(Vector2(1, 0), OnFootData.WALK_SPEED, Harness.DT)
		max_world_jump = maxf(max_world_jump, ch.world_pos().distance_to(prev_world))
		await h.t.step(1)
	h.t.eq(switched, true, "%s: walking right crosses from A into the enemy ship B" % label)
	h.t.eq(ch.vessel, b, "%s: character now belongs to B" % label)
	h.t.eq(ch.get_parent(), b, "%s: character reparented under B" % label)
	h.t.ok(h.cam().get_target() == ch, "%s: camera keeps following the character after the transfer" % label)
	h.t.lt(max_world_jump, 1.6, "%s: world position continuous across the transfer (max step %.2f px)" % [label, max_world_jump])
	await h.t.step(3)
	h.check_char_walkable(label + " inside B", ch, bi)
	h.t.ok(Boarding.is_docked(b), "%s: B still docked" % label)
	# Walk back: world -x, which is B-local +x because B is rotated PI.
	var before_world: Vector2 = ch.world_pos()
	var back := false
	max_world_jump = 0.0
	for i in 200:
		if ch.vessel == a:
			back = true
			break
		var prev_w: Vector2 = ch.world_pos()
		var dir_local: Vector2 = Vector2(-1, 0).rotated(-b.global_rotation)
		ch.move_local(dir_local, OnFootData.WALK_SPEED, Harness.DT)
		max_world_jump = maxf(max_world_jump, ch.world_pos().distance_to(prev_w))
		await h.t.step(1)
	h.t.eq(back, true, "%s: walking back left crosses from B into A again (pos in B %s, world moved %.1f px)" % [label, str(ch.interior_pos), ch.world_pos().distance_to(before_world)])
	h.t.eq(ch.vessel, a, "%s: character back in A" % label)
	h.t.eq(ch.get_parent(), a, "%s: character reparented under A" % label)
	h.t.lt(max_world_jump, 1.6, "%s: world position continuous on the way back (max step %.2f px)" % [label, max_world_jump])
	await h.t.step(3)
	h.check_char_walkable(label + " back in A", ch, ai)
	h.t.ok(h.cam().get_target() == ch, "%s: camera still follows the character" % label)
	h.t.eq(h.t.tree.paused, false, "%s: tree unpaused" % label)
	await h.check_invariants(label + " done")
	await h.cleanup_extras()

# --- 3. undock from the claimed helm ---------------------------------------------------------

func _case_undock_from_claimed_helm() -> void:
	var label := "undock from helm while on the enemy ship"
	var r := await _dock_a_b()
	var a: Vessel = r[0]
	var b: Vessel = r[1]
	var p := h.player()
	var ch := await h.enter()
	var bi: ShipInterior = b.get_interior()
	await h.place(ch, b, OnFootPlayer.helm_stand_spot(bi))
	await h.t.step(3)
	# Claim the enemy ship (no crew aboard, test cleared it).
	Input.action_press("interact")
	await h.t.step(int(2.25 * 60.0))
	Input.action_release("interact")
	await h.t.step(2)
	h.t.eq(b.team, C.TEAM_PLAYER, "%s: enemy ship claimed" % label)
	h.t.eq(ch.vessel, b, "%s: character is standing in the enemy ship when claiming" % label)
	await h.tap("interact")
	h.t.eq(p.state, Player.State.PILOT, "%s: seated at the claimed helm" % label)
	h.t.eq(p.vessel, b, "%s: player pilots the claimed ship" % label)
	h.t.ok(ch.get_parent() == b, "%s: seated character is still a child of the claimed ship" % label)
	# Hold U: undock the claimed ship from the old one while the character is seated in it.
	Input.action_press("undock")
	await h.t.step(36)
	Input.action_release("undock")
	await h.t.step(4)
	h.t.eq(Boarding.is_docked(b), false, "%s: claimed ship undocked while the character sits at its helm" % label)
	h.t.eq(Boarding.is_docked(a), false, "%s: old ship is free" % label)
	h.t.eq(b.pilot, ch, "%s: character is still the pilot of the claimed ship" % label)
	h.t.eq(ch.vessel, b, "%s: seated character still belongs to the claimed ship" % label)
	# Right after undocking at the flush pose the old ship is still in dock reach, so F would dock
	# again instead of leaving the cockpit. Fly clear first.
	h.t.ok(p.boarding.has_candidate(), "%s: (info) old ship is still a dock candidate at the flush pose" % label)
	b.global_transform = Transform2D(b.global_transform.get_rotation(), b.global_transform.origin + Vector2(320.0, 0.0))
	b.reset_physics_interpolation()
	await h.t.step(4)
	h.t.eq(p.boarding.has_candidate(), false, "%s: no dock candidate after flying clear" % label)
	h.t.eq(p.prompt_text(), "F: Leave cockpit", "%s: prompt offers Leave cockpit after flying clear (got '%s')" % [label, p.prompt_text()])
	# Stand up again in the now-undocked ship.
	await h.tap("interact")
	h.t.eq(p.state, Player.State.ON_FOOT, "%s: can stand up on foot after undocking" % label)
	if p.state == Player.State.ON_FOOT and p.character != null and is_instance_valid(p.character):
		var c2: Character = p.character
		h.t.eq(c2.vessel, b, "%s: standing character is in the claimed ship" % label)
		h.check_char_walkable(label + " standing after undock", c2, b.get_interior())
		h.t.ok(h.cam().get_target() == c2, "%s: camera follows the character" % label)
	await h.t.step(3)
	await h.check_invariants(label + " done")
	await h.cleanup_extras()

# --- 4. helmless ship ------------------------------------------------------------------------

func _helmless_design() -> ShipDesign:
	var d := ShipDesign.new()
	d.name = "Helmless Tug"
	d.kind = "ship"
	d.add_part("thruster_m", Vector2i(0, 0), 0)
	d.add_part("hull", Vector2i(1, 0), 0)
	d.add_part("hull", Vector2i(2, 0), 0)
	d.add_part("reactor_s", Vector2i(1, 1), 0)
	d.add_part("docking_clamp", Vector2i(3, 0), 0)
	return d

func _case_helmless_ship() -> void:
	var label := "helmless ship"
	var p := h.player()
	var a := await h.fresh_player_ship(_helmless_design(), Transform2D(PI, _spawn_point()))
	await h.t.step(3)
	var inter: ShipInterior = a.get_interior()
	h.t.ok(inter.rooms.size() > 0, "%s: helmless ship has interior rooms (%d)" % [label, inter.rooms.size()])
	h.t.eq(OnFootPlayer.find_helm_prop(inter).is_empty(), true, "%s: helmless ship has no prop_helm" % label)
	h.t.eq(p.can_leave_cockpit(), false, "%s: can_leave_cockpit is false without a helm prop" % label)
	h.t.eq(p.prompt_text(), "", "%s: undocked prompt is empty without a helm prop (got '%s')" % [label, p.prompt_text()])
	# Undocked: no prompt is shown, but tapping F still calls enter_on_foot() (it only checks that the
	# interior has rooms). Once on foot there is no helm prop to sit at -> no way back to PILOT.
	Input.action_press("interact")
	await h.t.step(2)
	Input.action_release("interact")
	await h.t.step(2)
	var left_undocked: bool = p.state == Player.State.ON_FOOT
	h.t.eq(left_undocked, false, "BUG %s: undocked, tapping F with an empty prompt still leaves the cockpit on foot (state=%d, can_leave_cockpit=%s)" % [label, p.state, str(p.can_leave_cockpit())])
	if left_undocked:
		h.t.ok(p.character != null and is_instance_valid(p.character), "%s: character exists on foot" % label)
		h.t.ok(p.prompt_text().find("Sit") < 0, "%s: no Sit prompt anywhere (got '%s')" % [label, p.prompt_text()])
		# sit_at_helm() (public API, no distance check) succeeds in mid-air, but no input path does.
		print("   [%s] sit_at_helm() api call in a helmless ship returns %s (no helm prop)" % [label, str(p.sit_at_helm())])
		p.set_vessel(a)
		await h.t.step(3)
		h.t.eq(p.state, Player.State.PILOT, "%s: recovered PILOT through set_vessel()" % label)
	# Now dock to a target: B is a starter ship. Our clamp is at (3,0) facing +x in A-local; with A
	# rotated PI that faces world -x.
	var b := await h.spawn_vessel(ExampleDesigns.starter_ship(), Transform2D(0.0, Vector2(3000.0, 3000.0)), C.TEAM_PIRATE)
	var a_clamp := 0
	for uid_v: Variant in a.design.parts:
		if str((a.design.parts[uid_v] as Dictionary).get("def", "")) == "docking_clamp":
			a_clamp = int(uid_v)
			break
	# A's local +x is world -x (A rotated PI). The mouth lands on B's right-side cell (5,1) face 0.
	var target_cell := Vector2i(5, 1)
	var side := 0
	var pose: Transform2D = a.dock_transform(b, a_clamp, target_cell, side)
	a.global_transform = pose
	a.linear_velocity = Vector2.ZERO
	a.angular_velocity = 0.0
	a.reset_physics_interpolation()
	await h.t.step(4)
	var can: Dictionary = a.can_dock(b)
	var cand_ok: bool = p.boarding.has_candidate()
	print("   [%s] can_dock=%s has_candidate=%s prompt='%s'" % [label, str(can), str(cand_ok), p.prompt_text()])
	if not cand_ok:
		# Nudge A back a little along its clamp axis until the loose search sees B.
		var back_dir: Vector2 = a.global_transform.basis_xform(Vector2(1, 0)).normalized()
		for k in 8:
			a.global_transform = Transform2D(a.global_transform.get_rotation(), a.global_transform.origin - back_dir * 8.0)
			a.reset_physics_interpolation()
			await h.t.step(2)
			if p.boarding.has_candidate():
				break
	h.t.eq(p.boarding.has_candidate(), true, "%s: dock candidate found while flying the helmless ship" % label)
	if p.boarding.has_candidate():
		p.boarding.begin_dock(b, p.boarding.candidate)
		await h.t.step(72)
		h.t.eq(b.docked_to, a, "%s: helmless ship docked to the target" % label)
		h.t.eq(p.prompt_text(), "", "%s: docked helmless ship offers no leave-cockpit prompt (got '%s')" % [label, p.prompt_text()])
		await h.tap("interact")
		h.t.eq(p.state, Player.State.PILOT, "%s: tapping F while docked does not leave a helmless ship on foot" % label)
		if p.state == Player.State.ON_FOOT:
			var ch: Character = p.character
			h.t.ok(ch != null and is_instance_valid(ch), "%s: character created on foot" % label)
			# Try every interaction the player has: F at the spot, at every walkable tile of the
			# own ship. There is no helm prop, so nothing ever offers "Sit at helm".
			var sit_offered := false
			var spot: Vector2 = OnFootPlayer.helm_stand_spot(inter)
			h.t.ok(p.prompt_text().find("Sit") < 0, "%s: no Sit prompt at the spawn spot (got '%s')" % [label, p.prompt_text()])
			await h.tap("interact")
			h.t.eq(p.state, Player.State.ON_FOOT, "%s: tapping F at the helm spot does not return to PILOT" % label)
			for rid_v: Variant in inter.rooms:
				var tile := h.first_walkable_tile_in_room(inter, int(rid_v))
				if tile.x == 2147483647:
					continue
				await h.place(ch, a, h.room_tile_center(inter, tile))
				await h.t.step(1)
				if p.prompt_text().find("Sit") >= 0:
					sit_offered = true
			h.t.eq(sit_offered, false, "%s: no walkable tile in the helmless ship offers Sit at helm" % label)
			# Every tile was visited and F was pressed at the spawn spot: still ON_FOOT. The public
			# sit_at_helm() API would succeed anywhere, but the player has no input path back.
			h.t.eq(p.state, Player.State.PILOT, "BUG %s: player is soft-locked ON_FOOT in the docked helmless ship with no way back to PILOT (no helm prop, no Sit prompt, F does nothing)" % label)
			p.set_vessel(a)
			await h.t.step(3)
			h.t.eq(p.state, Player.State.PILOT, "%s: recovered PILOT through set_vessel()" % label)
	await h.check_invariants(label + " done")
	await h.cleanup_extras()

# --- 5. spinning ship ------------------------------------------------------------------------

func _case_spin_enter_on_foot() -> void:
	var label := "enter on foot while spinning at 5 rad/s"
	var p := h.player()
	var a := await h.fresh_player_ship(ExampleDesigns.starter_ship(), Transform2D(0.0, _spawn_point()))
	await h.t.step(2)
	a.angular_velocity = 5.0
	await h.t.step(1)
	h.t.gt(a.angular_velocity, 4.0, "%s: ship is spinning at ~5 rad/s (%.2f)" % [label, a.angular_velocity])
	a.angular_velocity = 5.0
	var entered: bool = p.enter_on_foot()
	await h.t.step(1)
	h.t.eq(entered, true, "%s: enter_on_foot works while spinning" % label)
	h.t.eq(p.state, Player.State.ON_FOOT, "%s: state ON_FOOT while spinning" % label)
	var ch: Character = p.character
	if ch == null or not is_instance_valid(ch):
		return
	var inter: ShipInterior = a.get_interior()
	var local_start: Vector2 = ch.interior_pos
	h.check_char_walkable(label + " at entry", ch, inter)
	h.t.ok(h.cam().get_target() == ch, "%s: camera follows the character" % label)
	# 30 frames of spinning at 5 rad/s: the character rides with the ship (local position unchanged).
	for i in 30:
		a.angular_velocity = 5.0
		await h.t.step(1)
	h.t.lt(ch.interior_pos.distance_to(local_start), 0.75, "%s: character rides along with the spinning hull (local drift %.3f px)" % [label, ch.interior_pos.distance_to(local_start)])
	h.t.ok(ch.get_parent() == a, "%s: character stays parented to the spinning ship" % label)
	await h.check_invariants(label + " riding")
	# Walking in world +x while the ship spins: input is rotated into vessel-local space.
	var w0: Vector2 = ch.world_pos()
	Input.action_press("move_right")
	await h.t.step(25)
	Input.action_release("move_right")
	await h.t.step(2)
	var w1: Vector2 = ch.world_pos()
	var delta: Vector2 = w1 - w0
	print("   [%s] spin walk world delta=%s (angle %.1f deg after %.1f s spin)" % [label, str(delta), rad_to_deg(a.global_rotation), 31.0 / 60.0])
	h.t.gt(delta.x, 1.0, "%s: holding move_right moves the character world +x while the ship spins (delta %s)" % [label, str(delta)])
	h.t.lt(absf(delta.y), absf(delta.x) * 0.8 + 4.0, "%s: world movement follows the input direction, not ship-local axes (delta %s)" % [label, str(delta)])
	await h.check_invariants(label + " walked")
	# Stop the spin, go to the helm and sit back down.
	a.angular_velocity = 0.0
	await h.place(ch, a, OnFootPlayer.helm_stand_spot(inter))
	await h.t.step(2)
	await h.tap("interact")
	h.t.eq(p.state, Player.State.PILOT, "%s: sitting at the helm returns to PILOT" % label)
	h.t.eq(p.vessel, a, "%s: same vessel after sitting" % label)
	h.t.ok(h.cam().get_target() == a, "%s: camera follows the vessel in PILOT again" % label)
	h.t.eq(h.t.tree.paused, false, "%s: tree unpaused" % label)
	await h.check_invariants(label + " seated")
	await h.cleanup_extras()

# --- 6. explode while on foot -----------------------------------------------------------------

func _case_explode_while_on_foot() -> void:
	var label := "ship explodes while on foot"
	var p := h.player()
	var a := await h.fresh_player_ship(ExampleDesigns.starter_ship(), Transform2D(0.0, Vector2(-600.0, 400.0)))
	await h.t.step(2)
	var ch := await h.enter()
	h.t.ok(ch != null and ch.vessel == a, "%s: on foot in the ship" % label)
	# Blow the reactor: volatile damage chains through the starter ship while the player is on foot.
	var reactor_uid: int = a.design.part_at(Vector2i(2, 1))
	h.t.gt(float(reactor_uid), 0.0, "%s: found the reactor at (2,1)" % label)
	a.damage_part(reactor_uid, 99999.0, "explosive", a.part_world_pos(reactor_uid))
	await h.t.step(4)
	var st: int = p.state
	print("   [%s] after reactor blast: state=%d alive_vessel=%s char_valid=%s paused=%s cause='%s'" % [label, st, str(is_instance_valid(a)), str(is_instance_valid(ch)), str(h.t.tree.paused), p.death_cause()])
	if st == Player.State.DEAD:
		h.t.ok(p.death_screen != null and is_instance_valid(p.death_screen), "%s: death screen shown" % label)
		h.t.eq(h.t.tree.paused, true, "%s: tree paused by the death screen" % label)
		h.t.eq(p.death_cause(), "ship destroyed", "%s: death cause is 'ship destroyed' (got '%s')" % [label, p.death_cause()])
		await h.check_invariants(label + " dead")
		p.respawn()
		await h.t.step(5)
		h.t.eq(p.state, Player.State.PILOT, "%s: respawn returns to PILOT" % label)
		h.t.eq(h.t.tree.paused, false, "%s: tree unpaused after respawn" % label)
		await h.check_invariants(label + " respawned")
	else:
		# If the blast did not kill the ship outright it may have split; the character must stay valid
		# and on a walkable tile of a live vessel.
		h.t.eq(st, Player.State.ON_FOOT, "%s: still ON_FOOT when the ship survived the blast" % label)
		if st == Player.State.ON_FOOT and ch != null and is_instance_valid(ch) and ch.vessel != null and is_instance_valid(ch.vessel):
			var iv: ShipInterior = ch.vessel.get_interior()
			var lt := Vector2i(floori(ch.interior_pos.x / float(C.ITILE)), floori(ch.interior_pos.y / float(C.ITILE)))
			print("   [%s] interior size=%s pos=%s tile=%s walkable=%s solid=%s room=%d" % [label, str(iv.size), str(ch.interior_pos), str(lt), str(iv.is_walkable(lt)), str(iv.is_solid(lt)), iv.room_at(ch.interior_pos)])
			var ltile := Vector2i(floori(ch.interior_pos.x / float(C.ITILE)), floori(ch.interior_pos.y / float(C.ITILE)))
			h.t.eq(iv.is_walkable(ltile), true, "BUG %s: character is left on a non-walkable/void tile after the blast splits/rebuilds the interior (pos=%s tile=%s tileid=%d size=%s)" % [label, str(ch.interior_pos), str(ltile), iv.get_tile(ltile), str(iv.size)])
			h.t.ok(h.cam().get_target() == ch, "%s: camera still follows the character after the blast" % label)
			h.t.eq(ch.get_parent(), ch.vessel, "%s: character parent matches its vessel" % label)
			await h.check_invariants(label + " survived blast")
			h.t.eq(h.t.tree.paused, false, "%s: tree unpaused" % label)
	await h.cleanup_extras()

# --- 7. split while on foot in a section that leaves -------------------------------------------

func _case_split_while_on_foot_in_detached_room() -> void:
	var label := "ship splits while on foot in the clamp section"
	var p := h.player()
	var a := await h.fresh_player_ship(ExampleDesigns.starter_ship(), Transform2D(0.0, Vector2(-600.0, 300.0)))
	await h.t.step(2)
	var ch := await h.enter()
	h.t.ok(ch != null and ch.vessel == a, "%s: on foot in the ship" % label)
	# Put the character in the airlock (clamp cell (6,2)) and destroy the hull cell (5,2) so the clamp
	# section separates from the rest of the ship (the keeper is the part with the cockpit core).
	await h.place(ch, a, Vector2(204.0, 76.0))
	await h.t.step(2)
	var inter: ShipInterior = a.get_interior()
	h.t.eq(inter.room_at(ch.interior_pos) >= 0, true, "%s: character starts in the airlock room" % label)
	var hull_uid: int = a.design.part_at(Vector2i(5, 2))
	a.destroy_part(hull_uid, "test")
	await h.t.step(5)
	var still_valid: bool = is_instance_valid(ch) and ch.alive
	var on_keeper: bool = still_valid and ch.vessel == a
	var inter2: ShipInterior = a.get_interior()
	var tile := Vector2i(floori(ch.interior_pos.x / float(C.ITILE)), floori(ch.interior_pos.y / float(C.ITILE))) if still_valid else Vector2i.ZERO
	var walkable: bool = still_valid and on_keeper and inter2.is_walkable(tile)
	print("   [%s] ch_valid=%s on_keeper=%s pos=%s tile=%s walkable=%s keeper_size=%s state=%d" % [label, str(still_valid), str(on_keeper), str(ch.interior_pos if still_valid else Vector2.ZERO), str(tile), str(walkable), str(inter2.size), p.state])
	h.t.eq(still_valid, true, "%s: character still alive after the split" % label)
	h.t.eq(on_keeper, true, "%s: character stayed with the keeper ship" % label)
	h.t.eq(walkable, true, "BUG %s: character stands on a tile that is no longer walkable in the rebuilt interior (pos=%s tile=%s size=%s)" % [label, str(ch.interior_pos), str(tile), str(inter2.size)])
	await h.check_invariants(label + " after split")
	await h.cleanup_extras()

# --- M4 hooks --------------------------------------------------------------------------------

func _check_m4_hooks() -> void:
	# Milestone 4 (planets / landing / warp) does not exist in this build: no landing or warp API on
	# Player, Vessel, Arena, Game or the HUD. Record the skip instead of failing.
	var p := h.player()
	var found: Array[String] = []
	for obj: Object in [p, Game, Game.world, h.cam(), Game.hud, Game.crew]:
		if obj == null or not is_instance_valid(obj):
			continue
		for m_v: Variant in obj.get_method_list():
			var nm := str((m_v as Dictionary).get("name", "")).to_lower()
			if nm.begins_with("_"):
				continue
			if nm == "warp_mouse":
				continue
			if nm.contains("land") or nm.contains("warp") or nm.contains("planet"):
				found.append("%s.%s" % [obj.get_class(), nm])
	if found.is_empty():
		print("   [M4 hooks] skipped: no public landing/planet or warp API exists in this build (Milestone 4 not implemented)")
		h.t.ok(true, "M4 landing/warp hooks skipped: no public landing/warp API exists yet")
	else:
		print("   [M4 hooks] public landing/warp-like methods: %s" % str(found))
		h.t.ok(found.size() > 0, "M4 hooks present (%s); landing/warp-on-foot hook checks remain for M4" % str(found))
