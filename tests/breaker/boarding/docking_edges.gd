extends RefCounted
## Breaker: docking edge cases (attack 1 of the boarding / transitions brief).
## Destroys targets/player mid-ease, undocks mid-ease, loses clamps while docked, docks rotating
## ships, builds dock chains, splits docked ships, dies inside the target, splits with the player
## in the dock tube, and claims a docked target before undocking.

const Harness := preload("res://tests/breaker/boarding/harness.gd")

var h: Harness
var docked_ev: Array = []
var undocked_ev: Array = []
var aborted_ev: Array = []
var destroyed_ev: Array = []

func _on_docked(d: Dictionary) -> void:
	docked_ev.append(d)

func _on_undocked(d: Dictionary) -> void:
	undocked_ev.append(d)

func _on_aborted(_v: Variant) -> void:
	aborted_ev.append(_v)

func _on_destroyed(d: Dictionary) -> void:
	destroyed_ev.append(d)

func run(t: TestCtx) -> void:
	h = Harness.new(t, "docking_edges")
	Ev.on("docked", _on_docked)
	Ev.on("undocked", _on_undocked)
	Ev.on("vessel_destroyed", _on_destroyed)
	await h.boot()
	var p := h.player()
	if p.boarding != null:
		p.boarding.dock_aborted.connect(_on_aborted)

	await _case_target_destroyed_mid_ease()
	await _case_player_destroyed_mid_ease()
	await _case_undock_mid_ease()
	await _case_clamp_destroyed_while_docked()
	await _case_rotating_dock()
	await _case_chain_dock()
	await _case_target_splits_while_docked()
	await _case_target_dies_player_inside()
	await _case_split_with_player_in_dock_tube()
	await _case_claim_then_undock()
	await _case_reactor_blast_destroys_docked_clamp()

	Ev.off("docked", _on_docked)
	Ev.off("undocked", _on_undocked)
	Ev.off("vessel_destroyed", _on_destroyed)
	await h.shutdown()

# --- helpers ---------------------------------------------------------------------------------

func _destroy_all(v: Vessel) -> int:
	var n := 0
	var guard := 0
	while is_instance_valid(v) and not v.is_queued_for_deletion() and v.design != null and v.design.parts.size() > 0 and guard < 200:
		guard += 1
		var uid: int = int(v.design.parts.keys()[0])
		v.destroy_part(uid, "test")
		n += 1
	return n

func _clamp_uid(v: Vessel) -> int:
	for uid_v: Variant in v.design.parts:
		var p: Dictionary = v.design.parts[uid_v]
		if str(p.get("def", "")) == "docking_clamp":
			return int(uid_v)
	return 0

func _mouth_local(v: Vessel, clamp_uid: int) -> Vector2:
	var p: Dictionary = v.design.parts[clamp_uid]
	var rot: int = posmod(int(p.get("rot", 0)), 4)
	var f: Vector2 = C.facing(rot)
	var d := Vector2i(roundi(f.x), roundi(f.y))
	for c: Vector2i in v.design.part_cells(clamp_uid):
		if v.design.part_at(c + d) == 0:
			return Vector2((float(c.x + d.x) + 0.5) * float(C.PART), (float(c.y + d.y) + 0.5) * float(C.PART))
	return Vector2.ZERO

## Canonical dock setup from the on-foot suite: player ship 50 px short of the flush pose next to
## a pirate starter ship, candidate found and ready.
func _setup_dock() -> Array:
	var p := h.player()
	var a := await h.fresh_player_ship()
	a.global_transform = Transform2D(0.0, Vector2(-198.0, -160.0))
	a.linear_velocity = Vector2.ZERO
	a.angular_velocity = 0.0
	a.reset_physics_interpolation()
	var b := await h.spawn_vessel(ExampleDesigns.starter_ship(), Transform2D(PI, Vector2(300.0, 0.0)), C.TEAM_PIRATE)
	await h.t.step(3)
	h.t.ok(p.boarding.has_candidate(), "dock setup seed=1: candidate found for the player's ship")
	h.t.eq(p.boarding.candidate_vessel, b, "dock setup: candidate is the nearby target")
	return [a, b]

func _flush_error(a: Vessel, b: Vessel, cand: Dictionary) -> float:
	var cuid := int(cand.get("clamp_uid", 0))
	var cell_v: Variant = cand.get("cell", Vector2i.ZERO)
	var cell: Vector2i = cell_v if cell_v is Vector2i else Vector2i.ZERO
	if a.design == null or not a.design.parts.has(cuid):
		return INF
	var mouth_w: Vector2 = a.to_global(_mouth_local(a, cuid))
	var cell_w: Vector2 = b.to_global(b._cell_centre(cell))
	return mouth_w.distance_to(cell_w)

func _dock_fully(label: String) -> Array:
	var pair := await _setup_dock()
	var a: Vessel = pair[0]
	var b: Vessel = pair[1]
	var p := h.player()
	var cand: Dictionary = p.boarding.candidate.duplicate()
	var started: bool = p.boarding.begin_dock(b, cand)
	h.t.ok(started, "%s: begin_dock started" % label)
	await h.t.step(72)
	h.t.eq(b.docked_to, a, "%s: docked after the ease" % label)
	return [a, b, cand]

# --- cases -----------------------------------------------------------------------------------

func _case_target_destroyed_mid_ease() -> void:
	var label := "target destroyed mid-ease"
	var pair := await _setup_dock()
	var a: Vessel = pair[0]
	var b: Vessel = pair[1]
	var p := h.player()
	aborted_ev.clear()
	docked_ev.clear()
	var started: bool = p.boarding.begin_dock(b, p.boarding.candidate)
	h.t.ok(started, "%s: begin_dock started" % label)
	await h.t.step(20)
	h.t.eq(p.boarding.is_docking(), true, "%s: docking in progress at frame 20" % label)
	h.t.eq(a.freeze, true, "%s: player vessel frozen mid-ease" % label)
	# Destroy the target by damage (destroy_part chain), not queue_free.
	var n := _destroy_all(b)
	h.t.gt(float(n), 0.0, "%s: target parts destroyed" % label)
	await h.t.step(4)
	h.t.eq(p.boarding.is_docking(), false, "%s: dock aborts when the target is destroyed by damage" % label)
	h.t.eq(a.freeze, false, "%s: player vessel unfrozen after the abort" % label)
	h.t.eq(a.docked_to, null, "%s: no dangling docked_to" % label)
	h.t.ok((a.get("_docked_targets") as Array).is_empty(), "%s: no dangling docked target" % label)
	h.t.eq(a.interior_visible, false, "%s: player interior hidden after abort" % label)
	h.t.ok(aborted_ev.has(a), "%s: dock_aborted signal emitted (%d)" % [label, aborted_ev.size()])
	h.t.eq(docked_ev.size(), 0, "%s: no docked event fired" % label)
	# Can still fly after the abort.
	Input.action_press("thrust_fwd")
	await h.t.step(20)
	Input.action_release("thrust_fwd")
	h.t.gt(a.linear_velocity.length(), 1.0, "%s: vessel responds to thrust after the abort" % label)
	await h.check_invariants("%s after abort" % label)
	# Do not keep flying into the arena edge: cleanup below resets.
	await h.cleanup_extras()

func _case_player_destroyed_mid_ease() -> void:
	var label := "player ship destroyed mid-ease"
	var pair := await _setup_dock()
	var a: Vessel = pair[0]
	var b: Vessel = pair[1]
	var p := h.player()
	aborted_ev.clear()
	docked_ev.clear()
	var started: bool = p.boarding.begin_dock(b, p.boarding.candidate)
	h.t.ok(started, "%s: begin_dock started" % label)
	await h.t.step(20)
	h.t.eq(p.boarding.is_docking(), true, "%s: docking in progress" % label)
	var n := _destroy_all(a)
	h.t.gt(float(n), 0.0, "%s: player ship parts destroyed" % label)
	await h.t.step(3)
	h.t.eq(p.boarding.is_docking(), false, "%s: docking stops when the player ship dies mid-ease" % label)
	h.t.eq(p.state, Player.State.DEAD, "%s: player is DEAD after the ship is destroyed mid-dock" % label)
	h.t.eq(h.t.tree.paused, true, "%s: death screen paused the tree" % label)
	h.t.ok(p.death_screen != null and is_instance_valid(p.death_screen), "%s: death screen shown" % label)
	h.t.eq(b.docked_to, null, "%s: target is not linked to the dead ship" % label)
	await h.check_invariants("%s dead" % label)
	p.respawn()
	await h.t.step(4)
	h.t.eq(p.state, Player.State.PILOT, "%s: respawn returns to PILOT" % label)
	h.t.eq(h.t.tree.paused, false, "%s: tree unpaused after respawn" % label)
	await h.check_invariants("%s respawned" % label)
	await h.cleanup_extras()

func _case_undock_mid_ease() -> void:
	var label := "undock mid-ease"
	var pair := await _setup_dock()
	var a: Vessel = pair[0]
	var b: Vessel = pair[1]
	var p := h.player()
	var started: bool = p.boarding.begin_dock(b, p.boarding.candidate)
	h.t.ok(started, "%s: begin_dock started" % label)
	await h.t.step(25)
	var res: bool = p.boarding.undock_now(a)
	h.t.eq(res, false, "%s: undock_now reports nothing was docked" % label)
	await h.t.step(2)
	h.t.eq(p.boarding.is_docking(), false, "%s: docking cancelled by undock_now" % label)
	h.t.eq(a.freeze, false, "%s: vessel unfrozen" % label)
	h.t.eq(a.docked_to, null, "%s: no link after cancel" % label)
	h.t.eq(b.docked_to, null, "%s: target not linked" % label)
	h.t.lt(a.linear_velocity.length(), 1.0, "%s: vessel at rest after cancel" % label)
	h.t.eq(p.state, Player.State.PILOT, "%s: player still PILOT" % label)
	await h.t.step(80)
	h.t.eq(p.boarding.is_docking(), false, "%s: docking stays cancelled after the original ease time" % label)
	h.t.eq(b.docked_to, null, "%s: target never gets linked later" % label)
	await h.check_invariants(label)
	await h.cleanup_extras()

func _case_clamp_destroyed_while_docked() -> void:
	var label := "clamp destroyed while docked"
	var res3 := await _dock_fully(label)
	var a: Vessel = res3[0]
	var b: Vessel = res3[1]
	var p := h.player()
	h.t.eq(a.interior_visible, true, "%s: interior visible while docked" % label)
	h.t.eq(b.interior_visible, true, "%s: target interior visible while docked" % label)
	var ai: ShipInterior = a.get_interior()
	var bi: ShipInterior = b.get_interior()
	h.t.eq(ai.hatches_enabled, true, "%s: A hatches enabled while docked" % label)
	h.t.eq(bi.hatches_enabled, true, "%s: B hatches enabled while docked" % label)
	var cuid := _clamp_uid(a)
	h.t.gt(float(cuid), 0.0, "%s: found A's docking clamp part" % label)
	# Kill the clamp part outright (the same path a reactor blast next to it takes).
	a.destroy_part(cuid, "explosive")
	await h.t.step(4)
	h.t.eq(b.docked_to, null, "%s: target released when the clamp is destroyed" % label)
	h.t.ok((a.get("_docked_targets") as Array).is_empty(), "%s: A has no docked targets left" % label)
	h.t.eq(b.freeze, false, "%s: released target is no longer frozen" % label)
	h.t.eq(p.state, Player.State.PILOT, "%s: player still PILOT" % label)
	# Cleanup expected on any undock (see Boarding.undock_now / test_onfoot _test_undock).
	h.t.eq(b.interior_visible, false, "BUG %s: former target interior_visible stays true after the clamp is destroyed" % label)
	h.t.eq(a.interior_visible, false, "BUG %s: player interior_visible stays true after the clamp is destroyed" % label)
	h.t.eq(bi.hatches_enabled, false, "BUG %s: former target hatches_enabled stays true after the clamp is destroyed" % label)
	h.t.eq(ai.hatches_enabled, false, "BUG %s: player hatches_enabled stays true after the clamp is destroyed" % label)
	var any_open_b := false
	for dr: Door in bi.doors:
		if dr.kind == "dock" and dr.open:
			any_open_b = true
	h.t.eq(any_open_b, false, "BUG %s: former target dock doors stay open after the clamp is destroyed" % label)
	await h.check_invariants("%s after clamp loss" % label)
	await h.cleanup_extras()

func _case_rotating_dock() -> void:
	var label := "dock rotating ships"
	var pair := await _setup_dock()
	var a: Vessel = pair[0]
	var b: Vessel = pair[1]
	var p := h.player()
	var cand: Dictionary = p.boarding.candidate.duplicate()
	# Both ships start rotating fast right before the dock begins.
	a.angular_velocity = 3.0
	b.angular_velocity = 5.0
	var started: bool = p.boarding.begin_dock(b, cand)
	h.t.ok(started, "%s: begin_dock started" % label)
	await h.t.step(72)
	h.t.eq(p.boarding.is_docking(), false, "%s: ease finished" % label)
	h.t.eq(b.docked_to, a, "%s: target linked" % label)
	var err_start := _flush_error(a, b, cand)
	h.t.lt(err_start, 0.6, "BUG %s: hulls are not flush after docking a rotating target (clamp mouth is %.2f px from the target cell; target cell moved during the 1 s ease)" % [label, err_start])
	# And the same for the player's own ship having spun while frozen? A is frozen so only B spins.
	# Record the relative transform for the report.
	print("   [%s] seed=1 flush_error=%.3f px (A_rot=%.3f B_rot=%.3f)" % [label, err_start, a.global_rotation, b.global_rotation])
	# After undock both must be flyable again.
	p.boarding.undock_now(a)
	await h.t.step(3)
	h.t.eq(a.freeze, false, "%s: A unfrozen after undock" % label)
	h.t.eq(b.freeze, false, "%s: B unfrozen after undock" % label)
	await h.check_invariants("%s after undock" % label)
	await h.cleanup_extras()

func _case_chain_dock() -> void:
	var label := "dock chain (another ship docks to you)"
	var r3 := await _dock_fully(label)
	var a: Vessel = r3[0]
	var b: Vessel = r3[1]
	var p := h.player()
	# Spawn C and dock it to A (which is already leading B) with the vessel API.
	var c := await h.spawn_vessel(ExampleDesigns.starter_ship(), Transform2D(0.0, Vector2(5000.0, 5000.0)), C.TEAM_NEUTRAL)
	var c_clamp := _clamp_uid(c)
	# Dock C on A's left side (A's cell (0,2), outward -x) so C's hull clears both A and the
	# already docked B on A's right.
	var target_cell := Vector2i(0, 2)
	var side := 2
	var pose: Transform2D = c.dock_transform(a, c_clamp, target_cell, side)
	c.global_transform = pose
	c.linear_velocity = Vector2.ZERO
	c.angular_velocity = 0.0
	c.reset_physics_interpolation()
	await h.t.step(2)
	var can: Dictionary = c.can_dock(a)
	h.t.eq(bool(can.get("ok", false)), true, "%s: C can dock to A at its pose (reason %s)" % [label, str(can.get("reason", ""))])
	# Vessel.dock_to(): the caller is the leader, the target becomes its follower. So C holds A
	# (A.docked_to = C) while A still holds B -> a dock chain C <- A <- B with the player's ship
	# sandwiched in the middle.
	c.dock_to(a, c_clamp, target_cell, side)
	await h.t.step(3)
	h.t.eq(a.docked_to, c, "%s: C docked to A (A is C's follower)" % label)
	h.t.eq(b.docked_to, a, "%s: B still docked to A" % label)
	h.t.ok((c.get("_docked_targets") as Array).has(a), "%s: C lists A as its docked target" % label)
	var comp: Array[Vessel] = Boarding.linked_vessels(a, true)
	h.t.eq(comp.size(), 3, "%s: linked component has A, B, C" % label)
	# Boarding undock of the middle ship must release the whole component.
	var ok: bool = p.boarding.undock_now(a)
	h.t.eq(ok, true, "%s: undock_now(A) reports success" % label)
	await h.t.step(4)
	h.t.eq(Boarding.is_docked(a), false, "%s: A is undocked" % label)
	h.t.eq(Boarding.is_docked(b), false, "%s: B is undocked" % label)
	h.t.eq(Boarding.is_docked(c), false, "BUG %s: C (docked to A) is left docked after A undocks (C.docked_to=%s)" % [label, str(c.docked_to != null)])
	h.t.eq(c.freeze, false, "BUG %s: C stays frozen after A undocks (freeze=%s)" % [label, str(c.freeze)])
	h.t.eq(a.interior_visible, false, "%s: A interior hidden" % label)
	h.t.eq(b.interior_visible, false, "%s: B interior hidden" % label)
	h.t.eq(c.interior_visible, false, "BUG %s: C interior_visible stays true after undock" % [label])
	await h.check_invariants("%s after chain undock" % label)
	await h.cleanup_extras()

func _case_target_splits_while_docked() -> void:
	# (a) follower (target B) splits so its docked clamp cell becomes a fragment.
	var label_a := "target splits while docked (follower)"
	var ra := await _dock_fully(label_a)
	var a: Vessel = ra[0]
	var b: Vessel = ra[1]
	var p := h.player()
	var hull_uid: int = b.design.part_at(Vector2i(5, 2))
	h.t.gt(float(hull_uid), 0.0, "%s: found B's hull (5,2) linking the clamp" % label_a)
	var before_uid: int = b.design.part_at(Vector2i(6, 2))
	b.destroy_part(hull_uid, "test")
	await h.t.step(6)
	var b_has_docked_cell: bool = b.design != null and b.design.part_at(Vector2i(6, 2)) != 0
	h.t.eq(b_has_docked_cell, false, "%s: the docked clamp cell left B in a fragment" % label_a)
	h.t.eq(b.docked_to, null, "%s: B is released when its docked hull cell splits off" % label_a)
	var linked_without_hull: bool = b.docked_to == a
	h.t.eq(linked_without_hull, false, "BUG %s: B stays docked to A even though B no longer has the docked cell (A._docked_targets=%d, B.freeze=%s)" % [label_a, (a.get("_docked_targets") as Array).size(), str(b.freeze)])
	# whatever the link state, undock must not crash and must leave everything clean.
	p.boarding.undock_now(a)
	await h.t.step(3)
	h.t.eq(Boarding.is_docked(a), false, "%s: A undocked after split" % label_a)
	h.t.eq(Boarding.is_docked(b), false, "%s: B undocked after split" % label_a)
	h.t.eq(b.freeze, false, "%s: B unfrozen after undock" % label_a)
	await h.check_invariants("%s after undock" % label_a)
	await h.cleanup_extras()

	# (b) leader (player A) splits so its clamp goes to a fragment.
	var label_b := "player splits while docked (leader)"
	var rb := await _dock_fully(label_b)
	var a2: Vessel = rb[0]
	var b2: Vessel = rb[1]
	var hull2: int = a2.design.part_at(Vector2i(5, 2))
	a2.destroy_part(hull2, "test")
	await h.t.step(8)
	var released: bool = b2.docked_to == null
	h.t.ok(released, "%s: B is released when A's clamp leaves in the fragment" % label_b)
	h.t.eq(b2.freeze, false, "%s: B unfrozen after release" % label_b)
	h.t.eq(b2.interior_visible, false, "BUG %s: B interior_visible stays true after clamp-loss release (hatches=%s)" % [label_b, str(b2.get_interior().hatches_enabled)])
	h.t.eq(b2.get_interior().hatches_enabled, false, "BUG %s: B hatches_enabled stays true after clamp-loss release" % label_b)
	var open_b := false
	for dr: Door in b2.get_interior().doors:
		if dr.kind == "dock" and dr.open:
			open_b = true
	h.t.eq(open_b, false, "BUG %s: B's dock door stays open after clamp-loss release" % label_b)
	await h.check_invariants("%s after split" % label_b)
	await h.cleanup_extras()

func _case_target_dies_player_inside() -> void:
	var label := "target dies with the player inside"
	var r3 := await _dock_fully(label)
	var a: Vessel = r3[0]
	var b: Vessel = r3[1]
	var p := h.player()
	var ch := await h.enter()
	h.t.ok(ch != null and ch.vessel == a, "%s: character on foot in own ship" % label)
	# Put the character inside the enemy ship (walking through the tube is covered in onfoot_ships).
	var bi: ShipInterior = b.get_interior()
	h.t.ok(not bi.rooms.is_empty(), "%s: target has an interior" % label)
	await h.place(ch, b, OnFootPlayer.helm_stand_spot(bi))
	h.t.eq(ch.vessel, b, "%s: character is inside the target" % label)
	await h.t.step(2)
	await h.check_invariants("%s before death" % label)
	_destroy_all(b)
	await h.t.step(4)
	h.t.eq(p.state, Player.State.DEAD, "%s: player dies when the ship they stand in is destroyed" % label)
	h.t.ok(p.death_screen != null and is_instance_valid(p.death_screen), "%s: death screen shown" % label)
	h.t.eq(h.t.tree.paused, true, "%s: tree paused by death screen" % label)
	await h.check_invariants("%s dead" % label)
	p.respawn()
	await h.t.step(5)
	h.t.eq(p.state, Player.State.PILOT, "%s: respawn returns to PILOT" % label)
	h.t.eq(h.t.tree.paused, false, "%s: tree unpaused after respawn" % label)
	var old_a_freed: bool = not is_instance_valid(a) or a.is_queued_for_deletion()
	h.t.eq(old_a_freed, true, "%s: old own ship is freed on respawn" % label)
	await h.check_invariants("%s respawned" % label)
	await h.cleanup_extras()

func _case_split_with_player_in_dock_tube() -> void:
	var label := "split with player in the dock tube"
	var r3 := await _dock_fully(label)
	var a: Vessel = r3[0]
	var b: Vessel = r3[1]
	var p := h.player()
	var ch := await h.enter()
	h.t.ok(ch != null, "%s: on foot" % label)
	# Airlock floor tile next to the dock door in A's clamp cell (6,2): tile (25,9) as in test_onfoot.
	await h.place(ch, a, Vector2(204.0, 76.0))
	await h.t.step(2)
	var ai: ShipInterior = a.get_interior()
	h.t.eq(ai.room_at(ch.interior_pos) >= 0, true, "%s: character starts inside A's airlock" % label)
	# Break the hull cell between the clamp and the rest of the ship -> the clamp leaves as a fragment.
	var hull_uid: int = a.design.part_at(Vector2i(5, 2))
	a.destroy_part(hull_uid, "test")
	await h.t.step(6)
	h.t.ok(is_instance_valid(ch), "%s: character still alive" % label)
	var ai2: ShipInterior = a.get_interior()
	var tile := Vector2i(floori(ch.interior_pos.x / float(C.ITILE)), floori(ch.interior_pos.y / float(C.ITILE)))
	var walkable: bool = ai2.is_walkable(tile)
	h.t.eq(walkable, true, "BUG %s: character is left outside the walkable area after the ship splits (interior size=%s, pos=%s, tile_walkable=%s, tile_solid=%s)" % [label, str(ai2.size), str(ch.interior_pos), str(walkable), str(ai2.is_solid(tile))])
	# Try to move: the character should be able to walk somewhere.
	var before: Vector2 = ch.interior_pos
	for dir: Vector2 in [Vector2(1, 0), Vector2(-1, 0), Vector2(0, 1), Vector2(0, -1)]:
		for i in 10:
			ch.move_local(dir, OnFootData.WALK_SPEED, Harness.DT)
	print("   [%s] pos before=%s after=%s interior size=%s origin=%s" % [label, str(before), str(ch.interior_pos), str(ai2.size), str(ai2.origin)])
	await h.t.step(3)
	# The camera must still follow the character and the player must still be able to act.
	h.t.eq(p.state, Player.State.ON_FOOT, "%s: player still ON_FOOT after the split" % label)
	await h.check_invariants("%s after split" % label)
	await h.cleanup_extras()

func _case_claim_then_undock() -> void:
	var label := "claim target while docked then undock"
	var r3 := await _dock_fully(label)
	var a: Vessel = r3[0]
	var b: Vessel = r3[1]
	var p := h.player()
	var ch := await h.enter()
	h.t.ok(ch != null, "%s: on foot" % label)
	var bi: ShipInterior = b.get_interior()
	var spot := OnFootPlayer.helm_stand_spot(bi)
	await h.place(ch, b, spot)
	await h.t.step(3)
	h.t.eq(ch.vessel, b, "%s: character placed at B's helm" % label)
	h.t.ok(p.prompt_text().find("Claim vessel") >= 0, "%s: helm offers Claim vessel (got '%s')" % [label, p.prompt_text()])
	Input.action_press("interact")
	await h.t.step(int(2.25 * 60.0))
	Input.action_release("interact")
	await h.t.step(2)
	h.t.eq(b.team, C.TEAM_PLAYER, "%s: target is claimed (player team)" % label)
	h.t.gt(float(b.energy), 0.0, "%s: claimed ship still has power" % label)
	# Sit at the claimed helm -> player now pilots B.
	await h.tap("interact")
	h.t.eq(p.state, Player.State.PILOT, "%s: sitting at the claimed helm returns to PILOT" % label)
	h.t.eq(p.vessel, b, "%s: player now pilots the claimed vessel" % label)
	h.t.ok(b.pilot == p.character, "%s: seated character is B.pilot" % label)
	h.t.eq(a.pilot, null, "%s: old ship has no pilot" % label)
	await h.check_invariants("%s seated in claimed ship" % label)
	# Hold U to undock B from A (F is Station Services / interact).
	Input.action_press("undock")
	await h.t.step(36)
	Input.action_release("undock")
	await h.t.step(3)
	h.t.eq(Boarding.is_docked(b), false, "%s: claimed vessel undocked from the old ship" % label)
	h.t.eq(b.freeze, false, "%s: claimed vessel free to fly" % label)
	h.t.eq(Boarding.is_docked(a), false, "%s: old ship free" % label)
	h.t.eq(a.interior_visible, false, "%s: old ship interior hidden" % label)
	h.t.eq(b.interior_visible, false, "%s: claimed ship interior hidden in PILOT" % label)
	h.t.eq(h.player().prompt_secondary_text(), "", "%s: no undock prompt after undocking" % label)
	# Fly the claimed ship briefly.
	Input.action_press("thrust_fwd")
	await h.t.step(15)
	Input.action_release("thrust_fwd")
	h.t.gt(b.linear_velocity.length(), 1.0, "%s: claimed vessel responds to thrust" % label)
	await h.check_invariants("%s flying claimed ship" % label)
	await h.cleanup_extras()

# --- reactor blast on the docked clamp of the target -----------------------------------------

func _case_reactor_blast_destroys_docked_clamp() -> void:
	var label := "reactor blast destroys the docked target's clamp"
	var p := h.player()
	var a := await h.fresh_player_ship()
	a.global_transform = Transform2D(0.0, Vector2(-198.0, -160.0))
	a.linear_velocity = Vector2.ZERO
	a.angular_velocity = 0.0
	a.reset_physics_interpolation()
	# Target: starter ship with the reactor moved next to the hull cell (5,2) that holds the
	# docking clamp tail (6,2). Destroying the reactor's volatile blast kills (5,2) and splits the
	# clamp off as a fragment.
	var td := ExampleDesigns.starter_ship()
	var old_reactor: int = td.part_at(Vector2i(2, 1))
	var old_shield: int = td.part_at(Vector2i(5, 1))
	if old_reactor != 0:
		td.remove_part(old_reactor)
	if old_shield != 0:
		td.remove_part(old_shield)
	var new_reactor: int = td.add_part("reactor_s", Vector2i(5, 1), 0)
	h.t.gt(float(new_reactor), 0.0, "%s: built target with a reactor next to the clamp hull cell" % label)
	var b := await h.spawn_vessel(td, Transform2D(PI, Vector2(300.0, 0.0)), C.TEAM_PIRATE)
	await h.t.step(3)
	h.t.ok(p.boarding.has_candidate(), "%s: candidate found" % label)
	p.boarding.begin_dock(b, p.boarding.candidate)
	await h.t.step(72)
	h.t.eq(b.docked_to, a, "%s: docked before the blast" % label)
	h.t.gt(float(b.design.part_count()), 0.0, "%s: target intact before the blast" % label)
	# Blow the reactor: volatile 90 kills the adjacent hull (5,2) and the clamp cell (6,2) leaves in
	# a fragment (the reactor's blast also kills the reactor itself).
	var r_uid: int = b.design.part_at(Vector2i(5, 1))
	var before_parts: int = b.design.part_count()
	b.damage_part(r_uid, 99999.0, "explosive", b.part_world_pos(r_uid))
	await h.t.step(6)
	var after_has_clamp: bool = b.design != null and b.design.part_at(Vector2i(6, 2)) != 0
	print("   [%s] target parts %d -> %d, has clamp cell (6,2)=%s, B.docked_to set=%s, B.freeze=%s, fragments in world=%d" % [
		label, before_parts, (b.design.part_count() if b.design != null else -1), str(after_has_clamp),
		str(b.docked_to != null), str(b.freeze), _count_vessels()])
	h.t.eq(after_has_clamp, false, "%s: reactor blast split the target's clamp cell off into a fragment" % label)
	h.t.eq(b.docked_to == null, true, "BUG %s: target keeps docked_to=%s and stays linked+%sfrozen after the blast removed its clamp cell (A._docked_targets=%d)" % [label, str(b.docked_to != null), "" if b.freeze else "un", (a.get("_docked_targets") as Array).size()])
	# Whatever the state, boarding undock must cleanly release and not crash.
	p.boarding.undock_now(a)
	await h.t.step(4)
	h.t.eq(Boarding.is_docked(a), false, "%s: A undocked after the blast" % label)
	await h.check_invariants("%s after blast" % label)
	await h.cleanup_extras()

func _count_vessels() -> int:
	var n := 0
	for v: Node in h.t.tree.get_nodes_in_group("vessels"):
		if v is Vessel and is_instance_valid(v) and not v.is_queued_for_deletion():
			n += 1
	return n
