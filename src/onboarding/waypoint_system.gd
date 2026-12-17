class_name WaypointSystem
extends Node
## One active objective waypoint + one user/custom navigation waypoint. Resolves world, station,
## vessel, planet and interior targets defensively so freed nodes never crash the HUD.

var _objective: Dictionary = {}
var _custom: Dictionary = {}

func reset() -> void:
	_objective = {}
	_custom = {}
	Ev.emit("waypoint_changed")

func set_objective(spec: Dictionary) -> void:
	_objective = spec.duplicate()
	Ev.emit("waypoint_changed")

func clear_objective() -> void:
	if _objective.is_empty():
		return
	_objective = {}
	Ev.emit("waypoint_changed")

func has_objective() -> bool:
	return not _objective.is_empty()

func set_custom(world_pos: Vector2, label: String = "Waypoint", kind: String = "waypoint") -> void:
	if not world_pos.is_finite():
		return
	_custom = {"world_pos": world_pos, "label": label, "kind": kind, "custom": true}
	Ev.emit("waypoint_changed")
	Ev.emit("waypoint_set", _custom.duplicate())

func clear_custom() -> void:
	if _custom.is_empty():
		return
	_custom = {}
	Ev.emit("waypoint_changed")

func custom() -> Dictionary:
	return _custom

func has_custom() -> bool:
	return not _custom.is_empty()

## Objective wins while present; the custom waypoint is the fallback otherwise.
func active() -> Dictionary:
	if not _objective.is_empty():
		return _objective
	return _custom

func resolve(player: Variant = null) -> Dictionary:
	var spec: Dictionary = {}
	var is_custom := false
	if not _objective.is_empty():
		spec = _objective
	elif not _custom.is_empty():
		spec = _custom
		is_custom = true
	if spec.is_empty():
		return {"valid": false}
	var out := spec.duplicate()
	out["valid"] = false
	out["custom"] = is_custom
	out["space"] = str(spec.get("space", "world"))
	out["icon"] = str(spec.get("icon", "objective"))
	out["kind"] = str(spec.get("kind", "waypoint"))
	out["label"] = str(spec.get("label", "Objective"))
	var color_v: Variant = spec.get("color", null)
	if not (color_v is Color):
		out["color"] = Color(0.70, 0.50, 0.20, 1.0) if is_custom else Color(1.0, 0.70, 0.28, 1.0)
	var pl: Variant = player if player != null and is_instance_valid(player) else Game.player

	# Direct custom / world position.
	if spec.has("world_pos"):
		var wv: Variant = spec.get("world_pos", null)
		if wv is Vector2 and (wv as Vector2).is_finite():
			out["world_pos"] = wv
			out["valid"] = true
	# Interior-relative target (e.g. walk to the helm / a crate aboard a ship).
	if spec.has("interior_local"):
		var iv: Variant = spec.get("interior_local", null)
		if iv is Vector2:
			var host_v: Vessel = null
			var hv: Variant = spec.get("vessel", null)
			if hv is Vessel and is_instance_valid(hv):
				host_v = hv as Vessel
			elif pl != null and is_instance_valid(pl):
				var cv: Variant = pl.get("character")
				if cv is Character and is_instance_valid(cv) and (cv as Character).vessel != null and is_instance_valid((cv as Character).vessel):
					host_v = (cv as Character).vessel
			if host_v != null:
				out["world_pos"] = host_v.to_global(iv as Vector2)
				out["space"] = "interior"
				out["valid"] = true
				out["icon"] = str(spec.get("icon", "objective"))
			return _finish_resolve(out, pl)
	if not out["valid"]:
		_resolve_target(out, spec, pl)
	return _finish_resolve(out, pl)

func _resolve_target(out: Dictionary, spec: Dictionary, pl: Variant) -> void:
	var target := str(spec.get("target", ""))
	var sys: StarSystem = null
	if Game.system is StarSystem and is_instance_valid(Game.system):
		sys = Game.system as StarSystem
	match target:
		"station":
			var st: Vessel = null
			if sys != null and not sys.station_list.is_empty():
				st = sys.station_list[0] as Vessel
			if st != null and is_instance_valid(st):
				out["world_pos"] = Targeting.center(st)
				out["valid"] = true
				out["icon"] = str(spec.get("icon", "station"))
		"planet", "home_planet":
			if sys != null:
				var p: Node2D = null
				var want_idx := 0
				var hw := int(sys.details.get("homeworld_index", -1))
				if (target == "home_planet" or sys.sid == Galaxy.HOME_ID) and hw >= 0:
					want_idx = hw
				if want_idx < sys.planet_nodes.size():
					p = sys.planet_nodes[want_idx] as Node2D
				if p == null and not sys.planet_nodes.is_empty():
					p = sys.planet_nodes[0] as Node2D
				if p == null:
					for b_v: Variant in sys.body_entries:
						if b_v is Dictionary and (b_v as Dictionary).get("planet", null) is Node2D:
							p = (b_v as Dictionary)["planet"] as Node2D
							break
				if p != null and is_instance_valid(p):
					var pv: Variant = p.get("global_position")
					if pv is Vector2:
						out["world_pos"] = pv
						var rv: Variant = p.get("radius")
						if rv is float or rv is int:
							out["surface_radius"] = float(rv)
						out["valid"] = true
						out["icon"] = str(spec.get("icon", "planet"))
						out["space"] = "surface"
		"vessel":
			var v_v: Variant = spec.get("vessel", null)
			if v_v is Vessel and is_instance_valid(v_v) and not (v_v as Node).is_queued_for_deletion():
				out["world_pos"] = Targeting.center(v_v as Vessel)
				out["valid"] = true
				out["icon"] = str(spec.get("icon", "vessel"))
		"derelict":
			var key := str(spec.get("key", "tutorial_derelict"))
			var dv: Vessel = _find_vessel_meta(key)
			if dv == null and sys != null and not sys.wrecks.is_empty():
				dv = sys.wrecks[0] as Vessel
			if dv != null and is_instance_valid(dv):
				out["world_pos"] = Targeting.center(dv)
				out["valid"] = true
				out["icon"] = str(spec.get("icon", "wreck"))
		"player":
			if pl != null and is_instance_valid(pl):
				var pv2: Variant = pl.get("vessel")
				if pv2 is Vessel and is_instance_valid(pv2):
					out["world_pos"] = Targeting.center(pv2 as Vessel)
					out["valid"] = true
		"player_ship":
			if pl != null and is_instance_valid(pl):
				var pv3: Variant = pl.get("vessel")
				if pv3 is Vessel and is_instance_valid(pv3):
					out["world_pos"] = Targeting.center(pv3 as Vessel)
					out["valid"] = true
					out["icon"] = str(spec.get("icon", "ship"))
	# Fallback: spec may carry a vessel/planet object directly.
	if not bool(out.get("valid", false)):
		var vv: Variant = spec.get("vessel", null)
		if vv is Vessel and is_instance_valid(vv):
			out["world_pos"] = Targeting.center(vv as Vessel)
			out["valid"] = true

func _find_vessel_meta(key: String) -> Vessel:
	var tree := get_tree()
	if tree == null:
		return null
	for n_v: Node in tree.get_nodes_in_group("vessels"):
		if n_v is Vessel and is_instance_valid(n_v) and not n_v.is_queued_for_deletion():
			var kv: Vessel = n_v as Vessel
			if bool(kv.get_meta(key, false)):
				return kv
	return null

func _finish_resolve(out: Dictionary, pl: Variant) -> Dictionary:
	if not bool(out.get("valid", false)):
		return out
	var wv: Variant = out.get("world_pos", null)
	if not (wv is Vector2):
		out["valid"] = false
		return out
	# Distance from the player's actual position (character on foot, else ship).
	var from := Vector2.ZERO
	var have_from := false
	if pl != null and is_instance_valid(pl):
		var cv: Variant = pl.get("character")
		var state_v: Variant = pl.get("state")
		var on_foot: bool = is_instance_valid(cv) and cv is Character and state_v is int and int(state_v) == 3
		if on_foot:
			from = (cv as Character).world_pos()
			have_from = true
		else:
			var pvv: Variant = pl.get("vessel")
			if is_instance_valid(pvv) and pvv is Vessel:
				from = Targeting.center(pvv as Vessel)
				have_from = true
	if have_from:
		out["distance"] = from.distance_to(wv as Vector2)
	return out
