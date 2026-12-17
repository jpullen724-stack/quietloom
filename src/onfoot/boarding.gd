class_name Boarding
extends Node
## Guided docking and undocking for the player's vessel.
##
## PILOT loop: every physics tick the nearest other vessel within reach of one of our docking
## clamps is looked up (`find_candidate`: Vessel.dock_candidate(target, 120 px, 35 deg) first,
## then a loose search over the same public dock_transform()/can_dock() rules for approaches that
## are still short of the flush pose). When docking is requested the vessel is frozen kinematic
## and its transform eased to the candidate pose over EASE_TIME seconds, then `dock_to()` links
## the pair, both sides' dock doors open, the interiors stay visible and "dock" plays. A target
## that is destroyed or a player vessel that dies mid-dock aborts cleanly (vessel unfrozen,
## nothing left linked).
##
## Undocking closes the dock doors on the whole linked component, clears the flags and calls
## `Vessel.undock()`; plays "undock".

signal docked(vessel, target)
signal undocked(vessel)
signal dock_aborted(vessel)

const DockVisualScript := preload("res://src/ship/dock_visual.gd")
const REACH_PX := 120.0
const TOL_DEG := 35.0
## Assisted docking fallback: a clamp already close to the target hull (any orientation) can be
## eased into the nearest valid dock pose. Makes the first docking lesson forgiving for new pilots.
const ASSIST_REACH_PX := 300.0
const EASE_TIME := 1.0
const DIRS4: Array[Vector2i] = [Vector2i(1, 0), Vector2i(0, 1), Vector2i(-1, 0), Vector2i(0, -1)]

var player: Player = null

var docking: bool = false
var dock_elapsed: float = 0.0
var target_vessel: Vessel = null
var dock_cand: Dictionary = {}

var candidate_vessel: Vessel = null
var candidate: Dictionary = {}

## Procedural world-space collar/gangway between every active dock pair (null until needed).
var dock_visual: DockVisualScript = null

var _vessel: Vessel = null
var _from_xf: Transform2D = Transform2D.IDENTITY
var _to_xf: Transform2D = Transform2D.IDENTITY
var _to_rel: Transform2D = Transform2D.IDENTITY   # dock pose in the target's own frame
var _exc_a: Vessel = null                          # pair kept collision-free during the ease
var _exc_b: Vessel = null
var _prev_freeze: bool = false
var _prev_freeze_mode: int = RigidBody2D.FREEZE_MODE_STATIC
var _frozen_by_us: bool = false

# --- queries -----------------------------------------------------------------------------------

## True while the candidate fields hold a valid docking opportunity.
func has_candidate() -> bool:
	return bool(candidate.get("ok", false)) and candidate_vessel != null and is_instance_valid(candidate_vessel)

func dock_progress() -> float:
	if not docking:
		return 0.0
	return clampf(dock_elapsed / EASE_TIME, 0.0, 1.0)

func is_docking() -> bool:
	return docking

## True when `pv` is part of a dock link (leader or follower).
static func is_docked(pv: Vessel) -> bool:
	if pv == null or not is_instance_valid(pv):
		return false
	if pv.docked_to != null:
		return true
	var targets_v: Variant = pv.get("_docked_targets")
	return targets_v is Array and not (targets_v as Array).is_empty()

## All vessels rigidly linked to `v` (the whole docked component), including `v` itself unless
## include_self is false.
static func linked_vessels(v: Vessel, include_self: bool = true) -> Array[Vessel]:
	var out: Array[Vessel] = []
	if v == null or not is_instance_valid(v):
		return out
	var stack: Array[Vessel] = [v]
	var seen: Dictionary = {}
	while not stack.is_empty():
		var cur: Vessel = stack.pop_back()
		if cur == null or not is_instance_valid(cur) or cur.is_queued_for_deletion():
			continue
		var id: int = cur.get_instance_id()
		if seen.has(id):
			continue
		seen[id] = true
		if include_self or cur != v:
			out.append(cur)
		var lead: Vessel = cur.docked_to
		if lead != null and is_instance_valid(lead):
			stack.append(lead)
		var tv: Variant = cur.get("_docked_targets")
		if tv is Array:
			for t_v: Variant in (tv as Array):
				if is_instance_valid(t_v) and t_v is Vessel:
					stack.append(t_v as Vessel)
	return out

func find_candidate(pv: Vessel) -> Dictionary:
	if pv == null or not is_instance_valid(pv) or pv.is_queued_for_deletion() or pv.design == null:
		return {}
	if pv.docked_to != null:
		return {}
	if not is_inside_tree():
		return {}
	var best: Dictionary = {}
	var best_d := INF
	for n_v: Node in get_tree().get_nodes_in_group("vessels"):
		if not (n_v is Vessel):
			continue
		var t: Vessel = n_v as Vessel
		if t == pv or not is_instance_valid(t) or t.is_queued_for_deletion() or t.design == null:
			continue
		# Lesson targets / signal echoes are never docking partners (pressing F must not latch on).
		if bool(t.get_meta("tutorial_training", false)) or bool(t.get_meta("tutorial_pirate", false)) or bool(t.get_meta("tutorial_signal", false)):
			continue
		var cand_v: Variant = pv.dock_candidate(t, REACH_PX, TOL_DEG)
		if not (cand_v is Dictionary):
			continue
		var cand: Dictionary = cand_v
		# Never latch onto a solid machine cell (sensor mast, turret, solar wing, armor...): no walkable
		# interior or dock door could open there, stranding the player outside. Fall back to the loose
		# search over walkable exterior cells instead.
		if bool(cand.get("ok", false)) and not _candidate_target_walkable(t, cand):
			cand = {}
		if not bool(cand.get("ok", false)):
			# Vessel.dock_candidate() only accepts mouths that are already at (or slightly past)
			# the flush pose, so approaches from further out are matched here with the same
			# public helpers it uses: dock_transform() gives the exact pose and can_dock() is
			# guaranteed to agree with it once the vessel has eased there.
			cand = _loose_candidate(pv, t)
		if not bool(cand.get("ok", false)) and _assist_dock_target(t):
			# Forgiving fallback: near a friendly/neutral hull or derelict, ignore clamp
			# orientation and ease into the nearest valid dock pose instead of leaving a new
			# pilot stuck against the hull. Hostile warships are never auto-docked.
			var assisted := _loose_candidate(pv, t, ASSIST_REACH_PX, 180.0)
			if bool(assisted.get("ok", false)):
				assisted["assisted"] = true
				cand = assisted
		if not bool(cand.get("ok", false)):
			continue
		var d := float(cand.get("dist", INF))
		if d < best_d:
			best_d = d
			best = {"ok": true, "vessel": t, "cand": cand, "dist": d}
	return best

func _assist_dock_target(t: Vessel) -> bool:
	if t == null or not is_instance_valid(t):
		return false
	if t.is_derelict or t.has_meta("wreck"):
		return true
	return t.team == C.TEAM_PLAYER or t.team == C.TEAM_NEUTRAL or t.team == C.TEAM_MERIDIAN

## True when part definition `def_id` has a walkable interior (not a solid machine).
func _def_interior_walkable(def_id: String) -> bool:
	var def: Dictionary = DB.parts.get(def_id, {})
	if def.is_empty():
		return false
	var it := str(def.get("interior", "solid"))
	return it != "" and it != "solid"

func _cell_interior_walkable(v: Vessel, cell: Vector2i) -> bool:
	if v == null or not is_instance_valid(v) or v.design == null:
		return false
	var uid: int = v.design.part_at(cell)
	if uid == 0:
		return false
	var p: Dictionary = v.design.parts.get(uid, {})
	return _def_interior_walkable(str(p.get("def", "")))

func _candidate_target_walkable(t: Vessel, cand: Dictionary) -> bool:
	var cell_v: Variant = cand.get("cell", null)
	if not (cell_v is Vector2i):
		return false
	return _cell_interior_walkable(t, cell_v as Vector2i)

## Fallback guided-dock search: a clamp whose mouth is within REACH_PX of a target hull cell
## centre and which faces that cell's open exterior face within TOL_DEG degrees. Returns the same
## dictionary shape as Vessel.dock_candidate() (ok / clamp_uid / cell / side / dist / angle / pose).
func _loose_candidate(pv: Vessel, target: Vessel, reach_px: float = REACH_PX, tol_deg: float = TOL_DEG) -> Dictionary:
	var res := {"ok": false, "clamp_uid": 0, "cell": Vector2i.ZERO, "side": 0, "dist": INF, "angle": INF, "pose": Transform2D.IDENTITY, "reason": "", "assisted": false}
	if pv == null or target == null or not is_instance_valid(pv) or not is_instance_valid(target):
		return res
	if pv.design == null or target.design == null or pv.docked_to != null or target.docked_to != null:
		return res
	var xf_a: Transform2D = pv.global_transform
	var xf_b: Transform2D = target.global_transform
	var inv_b: Transform2D = xf_b.affine_inverse()
	var part_px := float(C.PART)
	var cos_tol: float = cos(deg_to_rad(tol_deg))
	var best := INF
	var target_cells: Array = []
	for t_uid_v: Variant in target.design.parts.keys():
		var t_uid: int = int(t_uid_v)
		var t_part: Dictionary = target.design.parts[t_uid_v]
		if not _def_interior_walkable(str(t_part.get("def", ""))):
			continue
		for c: Vector2i in target.design.part_cells(t_uid):
			target_cells.append(c)
	if target_cells.is_empty():
		return res
	var clamps_v: Variant = pv.get("_clamps")
	if not (clamps_v is Array):
		return res
	for ce_v: Variant in (clamps_v as Array):
		if not (ce_v is Dictionary):
			continue
		var ce: Dictionary = ce_v
		var cuid: int = int(ce.get("uid", 0))
		if cuid == 0 or not pv.design.parts.has(cuid):
			continue
		if pv.has_method("_clamp_working") and not bool(pv.call("_clamp_working", cuid)):
			continue
		var cd: Dictionary = pv.design.parts[cuid]
		var cdef: Dictionary = DB.parts.get(str(cd.get("def", "")), {})
		if not bool(cdef.get("dock", false)):
			continue
		var crot: int = posmod(int(cd.get("rot", 0)), 4)
		var cdir_v: Vector2 = C.facing(crot)
		var d := Vector2i(roundi(cdir_v.x), roundi(cdir_v.y))
		var ccells: Array[Vector2i] = pv.design.part_cells(cuid)
		var own: Dictionary = {}
		for c2: Vector2i in ccells:
			own[c2] = true
		for c3: Vector2i in ccells:
			if own.has(c3 + d):
				continue
			var mouth_w: Vector2 = xf_a * _cell_centre(c3 + d)
			var d_world: Vector2 = xf_a.basis_xform(cdir_v).normalized()
			for cell_v: Variant in target_cells:
				var cell: Vector2i = cell_v
				var cell_w: Vector2 = xf_b * _cell_centre(cell)
				var disp: float = cell_w.distance_to(mouth_w)
				if disp > reach_px or disp >= best:
					continue
				for side in 4:
					var sdir_v: Vector2 = C.facing(side)
					var sdir := Vector2i(roundi(sdir_v.x), roundi(sdir_v.y))
					if target.design.part_at(cell + sdir) != 0:
						continue
					# The clamp must face the target cell's open face (opposite to its outward normal).
					var outward_w: Vector2 = (xf_b.basis_xform(sdir_v)).normalized()
					var facing_dot: float = d_world.dot(-outward_w)
					if facing_dot < cos_tol:
						continue
					var pose: Transform2D = pv.dock_transform(target, cuid, cell, side)
					var pose_disp: float = pose.origin.distance_to(xf_a.origin)
					var pose_ang: float = absf(angle_difference(pose.get_rotation(), xf_a.get_rotation()))
					if pose_disp > reach_px or rad_to_deg(pose_ang) > tol_deg:
						continue
					# Where does our clamp cell end up on the target? It must be an empty cell.
					var clamp_pose_w: Vector2 = pose * _cell_centre(c3)
					var clamp_pl: Vector2 = inv_b * clamp_pose_w
					var clamp_tc := Vector2i(floori(clamp_pl.x / part_px), floori(clamp_pl.y / part_px))
					if target.design.part_at(clamp_tc) != 0:
						continue
					# And the clamp's mouth must land exactly on the target cell.
					var mouth_pose_w: Vector2 = pose * _cell_centre(c3 + d)
					if mouth_pose_w.distance_to(cell_w) > 0.5:
						continue
					best = disp
					res["ok"] = true
					res["clamp_uid"] = cuid
					res["cell"] = cell
					res["side"] = side
					res["dist"] = disp
					res["angle"] = rad_to_deg(acos(clampf(facing_dot, -1.0, 1.0)))
					res["pose"] = pose
					res["reason"] = ""
	return res

func _cell_centre(cell: Vector2i) -> Vector2:
	return Vector2((float(cell.x) + 0.5) * float(C.PART), (float(cell.y) + 0.5) * float(C.PART))

# --- per-tick candidate refresh / docking ease -------------------------------------------------

func _ready() -> void:
	# Links can also break at vessel level (clamp or docked hull cell destroyed, split, leader
	# freed). Those releases bypass undock_now, so clean up their dock doors and flags here.
	Ev.on("vessel_undocked", _on_vessel_link_broken)

func _exit_tree() -> void:
	Ev.off("vessel_undocked", _on_vessel_link_broken)
	if dock_visual != null and is_instance_valid(dock_visual):
		dock_visual.queue_free()
	dock_visual = null

func _on_vessel_link_broken(d: Dictionary) -> void:
	for key: String in ["leader", "vessel"]:
		var vv: Variant = d.get(key, null)
		if vv != null and is_instance_valid(vv) and vv is Vessel:
			_cleanup_if_unlinked(vv as Vessel)
	_sync_dock_visual()

func _cleanup_if_unlinked(v: Vessel) -> void:
	if v == null or not is_instance_valid(v) or v.is_queued_for_deletion():
		return
	if is_docked(v):
		return
	var inter: ShipInterior = v.get_interior()
	if inter != null:
		inter.close_dock_doors()
		inter.hatches_enabled = false
	v.interior_visible = false

# --- dock connection visual ---------------------------------------------------------------------

func _ensure_dock_visual() -> DockVisualScript:
	if dock_visual != null and is_instance_valid(dock_visual) and dock_visual.get_parent() == Game.world:
		return dock_visual
	if dock_visual != null and is_instance_valid(dock_visual):
		dock_visual.queue_free()
	dock_visual = null
	if Game.world == null or not is_instance_valid(Game.world):
		return null
	dock_visual = DockVisualScript.new()
	dock_visual.name = "DockVisual"
	dock_visual.z_index = 4
	Game.world.add_child(dock_visual)
	return dock_visual

## Reconciles the world-space dock collars with the live dock links. Cheap when nothing changed.
func _sync_dock_visual() -> void:
	var entries: Array = []
	if player != null and is_instance_valid(player):
		var pv: Vessel = player.vessel
		if pv != null and is_instance_valid(pv) and not pv.is_queued_for_deletion() and is_docked(pv):
			for lv: Vessel in linked_vessels(pv, true):
				if lv == null or not is_instance_valid(lv) or lv.docked_to != null:
					continue
				for t_v: Vessel in lv._docked_targets:
					if t_v == null or not is_instance_valid(t_v) or t_v == lv or t_v.docked_to != lv:
						continue
					if t_v.is_queued_for_deletion() or t_v.design == null or lv.design == null:
						continue
					var cell: Vector2i = t_v._dock_target_cell
					var side: int = t_v._dock_side & 3
					var side_dir: Vector2 = C.facing(side)
					var cell_centre := Vector2((float(cell.x) + 0.5) * float(C.PART), (float(cell.y) + 0.5) * float(C.PART))
					var seam_pos: Vector2 = t_v.to_global(cell_centre + side_dir * (float(C.PART) * 0.5))
					var outward: Vector2 = t_v.global_transform.basis_xform(side_dir).normalized()
					var key := "%d:%d:%d:%d:%d:%d" % [lv.get_instance_id(), t_v.get_instance_id(), int(t_v._dock_clamp_uid), cell.x, cell.y, side]
					entries.append({
						"key": key,
						"pos": seam_pos,
						"rot": (-outward).angle(),
						"station": Inventory.is_station(t_v),
					})
	if dock_visual != null and not is_instance_valid(dock_visual):
		dock_visual = null
	if entries.is_empty():
		if dock_visual != null:
			dock_visual.sync([])
			dock_visual.queue_free()
			dock_visual = null
		return
	if dock_visual != null and dock_visual.get_parent() != Game.world:
		dock_visual.queue_free()
		dock_visual = null
	var dv := _ensure_dock_visual()
	if dv != null:
		dv.sync(entries)

## Number of active dock connection collars (0 when undocked).
func dock_visual_count() -> int:
	if dock_visual == null or not is_instance_valid(dock_visual):
		return 0
	return dock_visual.link_count()

## World positions of the active dock seam collars (for tests / camera framing helpers).
func dock_visual_positions() -> Array[Vector2]:
	if dock_visual == null or not is_instance_valid(dock_visual):
		return []
	return dock_visual.link_positions()

## True while the dock collar layer node exists in the current world (false before docking).
func has_dock_visual_node() -> bool:
	return dock_visual != null and is_instance_valid(dock_visual)

func _physics_process(delta: float) -> void:
	_sync_dock_visual()
	if docking:
		_tick_dock(delta)
		return
	if player == null or not is_instance_valid(player):
		return
	if player.state == Player.State.PILOT:
		var pv: Vessel = player.vessel
		if pv != null and is_instance_valid(pv) and not pv.is_queued_for_deletion() and pv.design != null:
			var found := find_candidate(pv)
			if not found.is_empty():
				candidate_vessel = found.get("vessel", null) as Vessel
				candidate = found.get("cand", {}) as Dictionary
			else:
				_clear_candidate()
		else:
			_clear_candidate()
	else:
		_clear_candidate()

func _clear_candidate() -> void:
	candidate_vessel = null
	candidate = {}

func begin_dock(target: Vessel, cand: Dictionary) -> bool:
	if docking:
		return false
	if player == null or not is_instance_valid(player):
		return false
	var pv: Vessel = player.vessel
	if pv == null or not is_instance_valid(pv) or pv.is_queued_for_deletion() or pv.design == null:
		return false
	if target == null or not is_instance_valid(target) or target.is_queued_for_deletion() or target == pv or target.design == null:
		return false
	if not bool(cand.get("ok", false)):
		return false
	var pose_v: Variant = cand.get("pose", null)
	if not (pose_v is Transform2D):
		return false
	if player.state != Player.State.PILOT:
		return false
	_vessel = pv
	target_vessel = target
	dock_cand = cand.duplicate()
	_from_xf = pv.global_transform
	# The dock pose is stored in the target's own frame and re-evaluated every tick, so a
	# rotating or drifting target is still met flush at the end of the ease.
	_to_xf = pose_v as Transform2D
	_to_rel = target.global_transform.affine_inverse() * _to_xf
	_prev_freeze = pv.freeze
	_prev_freeze_mode = pv.freeze_mode
	_frozen_by_us = true
	# The two hulls sweep past each other during the guided ease (especially a rotating target):
	# keep the pair collision-free until the dock links or the attempt is abandoned.
	if pv.is_inside_tree() and target.is_inside_tree():
		pv.add_collision_exception_with(target)
		target.add_collision_exception_with(pv)
		_exc_a = pv
		_exc_b = target
	pv.linear_velocity = Vector2.ZERO
	pv.angular_velocity = 0.0
	pv.freeze_mode = RigidBody2D.FREEZE_MODE_KINEMATIC
	pv.freeze = true
	_player_neutral(pv)
	docking = true
	dock_elapsed = 0.0
	_clear_candidate()
	return true

func _tick_dock(delta: float) -> void:
	var pv: Vessel = _vessel
	if pv == null or not is_instance_valid(pv) or pv.is_queued_for_deletion() or pv.design == null:
		_vessel = null
		_abort_internal()
		return
	if target_vessel == null or not is_instance_valid(target_vessel) or target_vessel.is_queued_for_deletion() or target_vessel.design == null:
		abort_dock()
		return
	if player == null or not is_instance_valid(player) or player.state == Player.State.DEAD:
		abort_dock()
		return
	dock_elapsed += delta
	var t: float = clampf(dock_elapsed / EASE_TIME, 0.0, 1.0)
	var e: float = t * t * (3.0 - 2.0 * t)
	_to_xf = target_vessel.global_transform * _to_rel
	var xf: Transform2D = _from_xf.interpolate_with(_to_xf, e)
	pv.global_transform = xf
	if pv.is_inside_tree():
		PhysicsServer2D.body_set_state(pv.get_rid(), PhysicsServer2D.BODY_STATE_TRANSFORM, xf)
	if t >= 0.9999:
		_complete_dock(pv, target_vessel)

func _drop_pair_exception() -> void:
	if _exc_a != null and is_instance_valid(_exc_a) and _exc_b != null and is_instance_valid(_exc_b):
		if _exc_a.is_inside_tree() and _exc_b.is_inside_tree():
			_exc_a.remove_collision_exception_with(_exc_b)
			_exc_b.remove_collision_exception_with(_exc_a)
	_exc_a = null
	_exc_b = null

func _complete_dock(pv: Vessel, target: Vessel) -> void:
	docking = false
	dock_elapsed = 0.0
	_drop_pair_exception()
	# Final pose from the target's live transform (it may still be moving/rotating).
	if target != null and is_instance_valid(target):
		_to_xf = target.global_transform * _to_rel
	pv.global_transform = _to_xf
	if pv.is_inside_tree():
		PhysicsServer2D.body_set_state(pv.get_rid(), PhysicsServer2D.BODY_STATE_TRANSFORM, _to_xf)
	_restore_own_freeze(pv, true)
	# Release the docked leader at rest with neutral controls: any velocity or held input left
	# over from the approach must not shove/twist the vessel (and its docked station) afterwards.
	pv.linear_velocity = Vector2.ZERO
	pv.angular_velocity = 0.0
	_player_neutral(pv)
	var cand: Dictionary = dock_cand
	var clamp_uid := int(cand.get("clamp_uid", 0))
	var cell_v: Variant = cand.get("cell", Vector2i.ZERO)
	var cell: Vector2i = cell_v if cell_v is Vector2i else Vector2i.ZERO
	var side := int(cand.get("side", 0))
	var target_ok: bool = target != null and is_instance_valid(target) and not target.is_queued_for_deletion() and target.design != null
	if target_ok and pv.design != null and pv.design.parts.has(clamp_uid):
		pv.dock_to(target, clamp_uid, cell, side)
	if not target_ok or target.docked_to != pv:
		# Target vanished or the clamp stopped working in the same tick: nothing is linked.
		dock_cand = {}
		target_vessel = null
		_vessel = null
		_clear_candidate()
		dock_aborted.emit(pv)
		return
	# Open the dock doors of the clamp's own cell(s) on our side and the target's dock face.
	_open_own_dock_door(pv, clamp_uid)
	var ti: ShipInterior = target.get_interior()
	if ti != null:
		ti.open_dock_door(cell, side)
	var pi: ShipInterior = pv.get_interior()
	if pi != null:
		pi.hatches_enabled = true
	if ti != null:
		ti.hatches_enabled = true
	pv.interior_visible = true
	target.interior_visible = true
	if is_instance_valid(pv):
		pv.grant_collision_grace(1800)
	if target != null and is_instance_valid(target):
		target.grant_collision_grace(1800)
	dock_cand = {}
	target_vessel = null
	_vessel = null
	_clear_candidate()
	_sync_dock_visual()
	Sfx.play_at("dock", pv.global_position)
	Ev.emit("docked", {"vessel": pv, "target": target})
	docked.emit(pv, target)

func _open_own_dock_door(pv: Vessel, clamp_uid: int) -> void:
	if pv.design == null or not pv.design.parts.has(clamp_uid):
		return
	var inter: ShipInterior = pv.get_interior()
	if inter == null:
		return
	var p: Dictionary = pv.design.parts[clamp_uid]
	var rot: int = posmod(int(p.get("rot", 0)), 4)
	var f: Vector2 = C.facing(rot)
	var d := Vector2i(roundi(f.x), roundi(f.y))
	var cells: Array[Vector2i] = pv.design.part_cells(clamp_uid)
	for c: Vector2i in cells:
		if pv.design.part_at(c + d) == 0:
			inter.open_dock_door(c, rot)

func _player_neutral(pv: Vessel) -> void:
	if pv == null or not is_instance_valid(pv):
		return
	var c: Dictionary = pv.control
	c["thrust"] = Vector2.ZERO
	c["turn"] = 0.0
	c["boost"] = false
	c["brake"] = false
	c["fire"] = {}

func _restore_own_freeze(pv: Vessel, reset_interp: bool) -> void:
	if not _frozen_by_us:
		return
	_frozen_by_us = false
	if pv == null or not is_instance_valid(pv):
		return
	pv.freeze_mode = _prev_freeze_mode
	pv.freeze = _prev_freeze
	pv.linear_velocity = Vector2.ZERO
	pv.angular_velocity = 0.0
	if reset_interp and pv.is_inside_tree():
		pv.reset_physics_interpolation()

## Cancels an in-progress dock (target destroyed, player died, ...). The player's vessel is
## restored to its normal physics state and nothing stays linked.
func abort_dock() -> void:
	var pv: Vessel = _vessel
	if pv != null and is_instance_valid(pv) and _frozen_by_us:
		_restore_own_freeze(pv, true)
	_abort_internal()
	if pv != null and is_instance_valid(pv):
		dock_aborted.emit(pv)

func _abort_internal() -> void:
	_drop_pair_exception()
	docking = false
	dock_elapsed = 0.0
	dock_cand = {}
	target_vessel = null
	_vessel = null
	_frozen_by_us = false

# --- undocking ---------------------------------------------------------------------------------

## Undocks the player's vessel from whatever it is attached to: closes every dock door in the
## linked component, clears hatches/interior visibility flags, calls Vessel.undock(), plays
## "undock". Returns true when something was undocked.
func undock_now(pv: Vessel) -> bool:
	if pv == null or not is_instance_valid(pv):
		return false
	if docking:
		abort_dock()
	if not is_docked(pv):
		return false
	var component: Array[Vessel] = linked_vessels(pv, true)
	for v: Vessel in component:
		if v == null or not is_instance_valid(v):
			continue
		v.grant_collision_grace(1800)
		var inter: ShipInterior = v.get_interior()
		if inter != null:
			inter.close_dock_doors()
			inter.hatches_enabled = false
		v.interior_visible = false
	pv.undock()
	_clear_candidate()
	_restore_freeze_safe(pv)
	_sync_dock_visual()
	Sfx.play_at("undock", pv.global_position)
	Ev.emit("undocked", {"vessel": pv})
	undocked.emit(pv)
	return true

func _restore_freeze_safe(pv: Vessel) -> void:
	if pv == null or not is_instance_valid(pv):
		return
	# Vessel.undock() already restored the freeze state; make sure velocities are at rest.
	if not pv.freeze:
		pv.linear_velocity = Vector2.ZERO
		pv.angular_velocity = 0.0

## Removes every trace of `pv` from the docking links (used when the player's old ship is freed on
## respawn): detaches it, closes its dock doors and clears its interior flags.
func detach_and_cleanup(pv: Vessel) -> void:
	if pv == null or not is_instance_valid(pv):
		return
	if docking and _vessel == pv:
		abort_dock()
	if is_docked(pv):
		var component: Array[Vessel] = linked_vessels(pv, true)
		for v: Vessel in component:
			if v == null or not is_instance_valid(v):
				continue
			var inter: ShipInterior = v.get_interior()
			if inter != null:
				inter.close_dock_doors()
				inter.hatches_enabled = false
			v.interior_visible = false
		pv.undock()
	if candidate_vessel == pv:
		_clear_candidate()
	_sync_dock_visual()
