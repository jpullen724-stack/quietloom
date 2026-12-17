class_name BuilderModel
extends RefCounted
## UI-free editing logic for the ship builder: working copy, undo/redo, mirror mode,
## validation, debounced stats and cost diffing against the original design.

signal changed

const MAX_UNDO := 256
const MAX_CHANNEL_LEN := 16
const MAX_NAME_LEN := 64
const MAX_PAINT := 15
## Stats are recomputed at most once per 0.1 s of simulated time (6 physics frames at 60 Hz).
const STATS_DEBOUNCE_FRAMES := 6

const SENSOR_TYPES: Array[String] = [
	"enemy_in_range", "hull_pct", "shield_pct", "heat_pct", "cargo_pct", "fuel_pct", "distance", "always",
]
const SENSOR_OPS: Array[String] = ["<", ">", "<=", ">="]
const GATE_TYPES: Array[String] = ["and", "or", "xor", "not"]
const CHANNEL_SUGGESTIONS: Array[String] = ["ch1", "ch2", "ch3", "ch4", "ch5", "ch6", "ch7", "ch8"]

var original: ShipDesign = null
var design: ShipDesign = null
var mirror_enabled: bool = false

var _undo_stack: Array[Dictionary] = []
var _redo_stack: Array[Dictionary] = []
var _group_depth: int = 0
var _group_actions: Array = []
var _group_prev_uid: int = -1     # design.next_uid before the first action of the open group
var _group_next_uid: int = -1     # design.next_uid after the last action of the open group

## Strict boolean coercion for untrusted arguments and economy callbacks: only a real `true`
## counts as true; null, numbers, strings, arrays and dictionaries are false.
static func as_bool(v: Variant) -> bool:
	return v is bool and bool(v)

var _stats_cache: Dictionary = {}
var _stats_dirty: bool = true
var _stats_frame: int = 0

func _init(source: ShipDesign = null) -> void:
	if source == null:
		source = ShipDesign.new()
	original = source.clone()
	design = source.clone()

func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		pass

# --- helpers ---------------------------------------------------------------------------------

static func is_valid_channel(ch: String) -> bool:
	if ch.is_empty() or ch.length() > MAX_CHANNEL_LEN:
		return false
	for i in ch.length():
		var c := ch.unicode_at(i)
		var ok := (c >= 48 and c <= 57) or (c >= 65 and c <= 90) or (c >= 97 and c <= 122) or c == 95
		if not ok:
			return false
	return true

static func is_valid_channel_or_empty(ch: String) -> bool:
	return ch.is_empty() or is_valid_channel(ch)

## Validates a logic node configuration. Returns {ok, config, error}; config is normalized.
static func validate_logic(logic_type: String, cfg: Dictionary) -> Dictionary:
	match logic_type:
		"sensor":
			var st := str(cfg.get("type", ""))
			if not SENSOR_TYPES.has(st):
				return {"ok": false, "error": "Unknown sensor type '%s'" % st, "config": {}}
			var op := str(cfg.get("op", ">")) if st != "always" else str(cfg.get("op", ">"))
			if st == "always" and not (cfg.has("op")):
				op = ">"
			if not SENSOR_OPS.has(op):
				return {"ok": false, "error": "Sensor operator must be one of <, >, <=, >=", "config": {}}
			var vraw: Variant = cfg.get("value", 0.0)
			if not (vraw is int or vraw is float) or (vraw is bool):
				return {"ok": false, "error": "Sensor value must be a number", "config": {}}
			var val := float(vraw)
			if not is_finite(val):
				return {"ok": false, "error": "Sensor value must be finite", "config": {}}
			var ch := str(cfg.get("channel", "")) if (cfg.get("channel", "") is String or cfg.get("channel", "") is StringName) else ""
			if not is_valid_channel(ch):
				return {"ok": false, "error": "Channel must be 1-%d characters of A-Z, a-z, 0-9 or _" % MAX_CHANNEL_LEN, "config": {}}
			return {"ok": true, "error": "", "config": {"type": st, "op": op, "value": _norm_num(val), "channel": ch}}
		"timer":
			var iv: Variant = cfg.get("interval", 1.0)
			var dv: Variant = cfg.get("duty", 0.5)
			if not (iv is int or iv is float) or iv is bool:
				return {"ok": false, "error": "Interval must be a number", "config": {}}
			if not (dv is int or dv is float) or dv is bool:
				return {"ok": false, "error": "Duty must be a number", "config": {}}
			var interval := float(iv)
			var duty := float(dv)
			if not is_finite(interval) or interval <= 0.0:
				return {"ok": false, "error": "Interval must be greater than 0 seconds", "config": {}}
			if not is_finite(duty) or duty <= 0.0 or duty > 1.0:
				return {"ok": false, "error": "Duty must be between 0 (exclusive) and 1", "config": {}}
			var tch := str(cfg.get("channel", "")) if (cfg.get("channel", "") is String or cfg.get("channel", "") is StringName) else ""
			if not is_valid_channel(tch):
				return {"ok": false, "error": "Channel must be 1-%d characters of A-Z, a-z, 0-9 or _" % MAX_CHANNEL_LEN, "config": {}}
			return {"ok": true, "error": "", "config": {"interval": _norm_num(interval), "duty": _norm_num(duty), "channel": tch}}
		"gate":
			var gate := str(cfg.get("gate", "and"))
			if not GATE_TYPES.has(gate):
				return {"ok": false, "error": "Gate must be and, or, xor or not", "config": {}}
			var in_a_v: Variant = cfg.get("in_a", "")
			var in_b_v: Variant = cfg.get("in_b", "")
			if not (in_a_v is String or in_a_v is StringName) or not (in_b_v is String or in_b_v is StringName):
				return {"ok": false, "error": "Gate inputs must be channel names", "config": {}}
			var in_a := str(in_a_v)
			var in_b := str(in_b_v)
			if not is_valid_channel(in_a):
				return {"ok": false, "error": "Input A must be a valid channel (1-%d chars: A-Z a-z 0-9 _)" % MAX_CHANNEL_LEN, "config": {}}
			if gate == "not":
				if in_b != "" and not is_valid_channel(in_b):
					return {"ok": false, "error": "Input B must be a valid channel", "config": {}}
				in_b = ""
			elif not is_valid_channel(in_b):
				return {"ok": false, "error": "Input B must be a valid channel (1-%d chars: A-Z a-z 0-9 _)" % MAX_CHANNEL_LEN, "config": {}}
			var gch_v: Variant = cfg.get("channel", "")
			var gch := str(gch_v) if (gch_v is String or gch_v is StringName) else ""
			if not is_valid_channel(gch):
				return {"ok": false, "error": "Output channel must be 1-%d characters of A-Z, a-z, 0-9 or _" % MAX_CHANNEL_LEN, "config": {}}
			return {"ok": true, "error": "", "config": {"gate": gate, "in_a": in_a, "in_b": in_b, "channel": gch}}
		_:
			return {"ok": false, "error": "Not a logic part", "config": {}}

static func _copy_value(v: Variant) -> Variant:
	if v is Dictionary:
		return (v as Dictionary).duplicate(true)
	if v is Array:
		return (v as Array).duplicate(true)
	return v

static func _copy_mods(mods_v: Variant) -> Array:
	var out: Array = []
	if mods_v is Array:
		for m_v: Variant in (mods_v as Array):
			if m_v is Dictionary:
				var md: Dictionary = m_v
				out.append({"id": str(md.get("id", "")), "n": int(md.get("n", 1))})
	return out

static func _copy_part(p: Dictionary) -> Dictionary:
	var cv: Variant = p.get("custom", {})
	return {
		"def": str(p.get("def", "")),
		"cell": p.get("cell", Vector2i.ZERO),
		"rot": int(p.get("rot", 0)),
		"key": str(p.get("key", "")),
		"toggle": bool(p.get("toggle", false)),
		"channel": str(p.get("channel", "")),
		"mods": _copy_mods(p.get("mods", [])),
		"paint": int(p.get("paint", 0)),
		"custom": (cv as Dictionary).duplicate(true) if cv is Dictionary else {},
	}

static func _new_part(def_id: String, cell: Vector2i, rot: int, paint: int) -> Dictionary:
	return {
		"def": def_id,
		"cell": cell,
		"rot": rot,
		"key": "",
		"toggle": false,
		"channel": "",
		"mods": [],
		"paint": paint,
		"custom": {},
	}

static func _frames_now() -> int:
	return int(Engine.get_physics_frames())

## Integral floats are stored as ints so a logic config survives JSON save/load with the same
## value types (ShipDesign.from_dict() sanitises integral floats to ints on load).
static func _norm_num(v: float) -> Variant:
	if is_finite(v) and v == floor(v) and absf(v) < 1.0e15:
		return int(v)
	return v

# --- mirror geometry -------------------------------------------------------------------------

func _mirror_bounds() -> Rect2i:
	if design.parts.is_empty():
		return Rect2i(0, 0, 1, 1)
	var b := design.bounds()
	if b.size.x <= 0:
		return Rect2i(0, 0, 1, 1)
	return b

## Mirrors a footprint-anchor across the vertical axis through the centre of bounds.
## Returns {cell: Vector2i, rot: int}.
func _mirror_anchor(cell: Vector2i, source_size: Vector2i, rot: int, bounds: Rect2i) -> Dictionary:
	return {
		"cell": Vector2i(bounds.position.x + bounds.end.x - cell.x - source_size.x, cell.y),
		"rot": posmod(2 - rot, 4),
	}

## World-x (in cell units, may be fractional) of the mirror axis.
func mirror_axis_x() -> float:
	var b := _mirror_bounds()
	return float(b.position.x) + float(b.size.x) * 0.5

## Bounds used for framing/mirroring (an empty design still has a 1x1 cell at the origin).
func view_bounds() -> Rect2i:
	return _mirror_bounds()

## Where the mirror copy of a placement would land: {cell, rot, same}.
func mirror_preview(def_id: String, cell: Vector2i, rot: int) -> Dictionary:
	if not DB.parts.has(def_id):
		return {"cell": cell, "rot": posmod(rot, 4), "same": true}
	var r := posmod(rot, 4)
	var m := _mirror_anchor(cell, DB.part_size(def_id, r), r, _mirror_bounds())
	var mc: Vector2i = m["cell"]
	return {"cell": mc, "rot": int(m["rot"]), "same": mc == cell}

# --- history ---------------------------------------------------------------------------------

func _alloc_uid() -> int:
	var uid := maxi(design.next_uid, 1)
	while design.parts.has(uid):
		uid += 1
	return uid

func _restore_part(uid: int, part: Dictionary, pos: int = -1) -> void:
	if pos < 0 or pos >= design.parts.size():
		design.parts[uid] = _copy_part(part)
	else:
		# Reinsert at the original position so undo restores the exact design dictionary
		# (including its insertion order, which to_dict() serialises).
		var nd: Dictionary = {}
		var i := 0
		var inserted := false
		for k_v: Variant in design.parts:
			if i == pos and not inserted:
				nd[uid] = _copy_part(part)
				inserted = true
			nd[int(k_v)] = design.parts[k_v]
			i += 1
		if not inserted:
			nd[uid] = _copy_part(part)
		design.parts = nd
	if uid >= design.next_uid:
		design.next_uid = uid + 1

func _order_index(uid: int) -> int:
	var i := 0
	for k_v: Variant in design.parts:
		if int(k_v) == uid:
			return i
		i += 1
	return i

func _apply_one(a: Dictionary, forward: bool, state: Dictionary) -> void:
	match str(a.get("op", "")):
		"add":
			var uid_a := int(a.get("uid", 0))
			if forward:
				_restore_part(uid_a, a.get("part", {}))
			else:
				design.parts.erase(uid_a)
			state["index_dirty"] = true
		"remove":
			var uid_r := int(a.get("uid", 0))
			if forward:
				design.parts.erase(uid_r)
			else:
				_restore_part(uid_r, a.get("part", {}), int(a.get("pos", -1)))
			state["index_dirty"] = true
		"clear":
			if forward:
				design.parts.clear()
			else:
				design.parts = {}
				var items_v: Variant = a.get("items", [])
				if items_v is Array:
					for item_v: Variant in (items_v as Array):
						if item_v is Array and (item_v as Array).size() >= 2:
							var item: Array = item_v
							var uid_c := int(item[0])
							design.parts[uid_c] = _copy_part(item[1] if item[1] is Dictionary else {})
							if uid_c >= design.next_uid:
								design.next_uid = uid_c + 1
			state["index_dirty"] = true
		"move":
			var uid_m := int(a.get("uid", 0))
			var tcell: Vector2i = a.get("new_cell", Vector2i.ZERO) if forward else a.get("old_cell", Vector2i.ZERO)
			var trot := int(a.get("new_rot", 0)) if forward else int(a.get("old_rot", 0))
			design.move_part(uid_m, tcell, trot)
			state["props_changed"] = true
		"prop":
			var uid_p := int(a.get("uid", 0))
			if not design.parts.has(uid_p):
				return
			var prop := str(a.get("prop", ""))
			var value: Variant = a.get("new") if forward else a.get("old")
			var pd: Dictionary = design.parts[uid_p]
			pd[prop] = _copy_value(value)
			state["props_changed"] = true
		"design":
			var dprop := str(a.get("prop", ""))
			var dval: Variant = a.get("new") if forward else a.get("old")
			if dprop == "name":
				design.name = str(dval)
			elif dprop == "kind":
				design.kind = str(dval)
			state["props_changed"] = true
		"replace":
			var dd: Dictionary = a.get("new", {}) if forward else a.get("old", {})
			_replace_internal(dd)
			state["props_changed"] = true

func _apply_actions(actions: Array, forward: bool) -> void:
	var state := {"index_dirty": false, "props_changed": false}
	if forward:
		for a_v: Variant in actions:
			_apply_one(a_v as Dictionary, true, state)
	else:
		for i in range(actions.size() - 1, -1, -1):
			_apply_one(actions[i] as Dictionary, false, state)
	if state["index_dirty"]:
		design._rebuild_index()
	elif state["props_changed"]:
		design._invalidate()

func _replace_internal(d: Dictionary) -> void:
	design = ShipDesign.from_dict(d)
	_stats_cache = {}
	_stats_dirty = true
	_stats_frame = 0

func _push_history(actions: Array, prev_uid: int = -1, next_uid: int = -1) -> void:
	var entry := {"actions": actions}
	if prev_uid >= 0:
		entry["prev_uid"] = prev_uid
	if next_uid >= 0:
		entry["next_uid"] = next_uid
	_undo_stack.append(entry)
	while _undo_stack.size() > MAX_UNDO:
		_undo_stack.pop_front()
	_redo_stack.clear()

func _commit(actions: Array) -> bool:
	if actions.is_empty():
		return false
	var prev_uid := design.next_uid
	_apply_actions(actions, true)
	if _group_depth > 0:
		if _group_actions.is_empty():
			_group_prev_uid = prev_uid
		_group_actions.append_array(actions)
		_group_next_uid = design.next_uid
	else:
		_push_history(actions, prev_uid, design.next_uid)
	_stats_dirty = true
	changed.emit()
	return true

func _mark_changed() -> void:
	_stats_dirty = true
	changed.emit()

## Groups several edits (e.g. one drag-paint stroke) into a single undo step.
func begin_group() -> void:
	if _group_depth == 0:
		_group_actions = []
	_group_depth += 1

func end_group() -> void:
	if _group_depth <= 0:
		return
	_group_depth -= 1
	if _group_depth == 0 and not _group_actions.is_empty():
		_push_history(_group_actions, _group_prev_uid, _group_next_uid)
		_group_actions = []

func is_grouping() -> bool:
	return _group_depth > 0

func can_undo() -> bool:
	return _group_depth == 0 and not _undo_stack.is_empty()

func can_redo() -> bool:
	return _group_depth == 0 and not _redo_stack.is_empty()

func undo_depth() -> int:
	return _undo_stack.size()

func redo_depth() -> int:
	return _redo_stack.size()

func undo() -> bool:
	if _group_depth > 0 or _undo_stack.is_empty():
		return false
	var entry: Dictionary = _undo_stack.pop_back()
	_apply_actions(entry.get("actions", []), false)
	# Undoing an add (or redoing a remove) must also restore the uid counter it consumed.
	if entry.has("prev_uid"):
		design.next_uid = maxi(1, int(entry["prev_uid"]))
	_redo_stack.append(entry)
	_stats_dirty = true
	changed.emit()
	return true

func redo() -> bool:
	if _group_depth > 0 or _redo_stack.is_empty():
		return false
	var entry: Dictionary = _redo_stack.pop_back()
	_apply_actions(entry.get("actions", []), true)
	if entry.has("next_uid"):
		design.next_uid = maxi(1, int(entry["next_uid"]))
	_undo_stack.append(entry)
	_stats_dirty = true
	changed.emit()
	return true

func clear_history() -> void:
	_undo_stack.clear()
	_redo_stack.clear()
	_group_depth = 0
	_group_actions = []

# --- placing & structural edits --------------------------------------------------------------

## True when def_id could be placed at cell/rot right now (ignoring mirror copies).
func can_place(def_id: String, cell: Vector2i, rot: int = 0) -> bool:
	if not DB.parts.has(def_id):
		return false
	if design.parts.size() >= ShipDesign.MAX_PARTS:
		return false
	if absi(cell.x) > ShipDesign.MAX_CELL_COORD or absi(cell.y) > ShipDesign.MAX_CELL_COORD:
		return false
	var r := posmod(rot, 4)
	var cells: Array[Vector2i] = design.footprint(def_id, cell, r)
	if cells.is_empty():
		return false
	for c: Vector2i in cells:
		if design.part_at(c) != 0:
			return false
	return true

func place(def_id: String, cell: Vector2i, rot: int = 0, paint: int = 0) -> bool:
	if not can_place(def_id, cell, rot):
		return false
	var r := posmod(rot, 4)
	var paint_i := clampi(paint, 0, MAX_PAINT)
	var cells: Array[Vector2i] = design.footprint(def_id, cell, r)
	var bounds := _mirror_bounds()
	var actions: Array = []
	var uid := _alloc_uid()
	actions.append({"op": "add", "uid": uid, "part": _new_part(def_id, cell, r, paint_i)})
	var next_uid := uid + 1
	if mirror_enabled and design.parts.size() + 2 <= ShipDesign.MAX_PARTS:
		var m := _mirror_anchor(cell, DB.part_size(def_id, r), r, bounds)
		var mcell: Vector2i = m["cell"]
		var mrot: int = int(m["rot"])
		if mcell != cell and absi(mcell.x) <= ShipDesign.MAX_CELL_COORD and absi(mcell.y) <= ShipDesign.MAX_CELL_COORD:
			var mcells: Array[Vector2i] = design.footprint(def_id, mcell, mrot)
			var free := not mcells.is_empty()
			if free:
				for c: Vector2i in mcells:
					if design.part_at(c) != 0 or cells.has(c):
						free = false
						break
			if free:
				actions.append({"op": "add", "uid": next_uid, "part": _new_part(def_id, mcell, mrot, paint_i)})
				next_uid += 1
	return _commit(actions)

func remove_at(cell: Vector2i) -> bool:
	var uid := design.part_at(cell)
	if uid == 0:
		return false
	var actions: Array = []
	var bounds := _mirror_bounds()
	if mirror_enabled:
		var p: Dictionary = design.parts[uid]
		var def_id := str(p.get("def", ""))
		var rot := posmod(int(p.get("rot", 0)), 4)
		if DB.parts.has(def_id):
			var m := _mirror_anchor(p.get("cell", Vector2i.ZERO), DB.part_size(def_id, rot), rot, bounds)
			var mcell: Vector2i = m["cell"]
			var muid := design.part_at(mcell)
			if muid != 0 and muid != uid:
				var muid_pos := _order_index(muid)
				actions.append({"op": "remove", "uid": muid, "part": _copy_part(design.parts[muid]), "pos": muid_pos})
				# uid's position after muid is gone.
				var uid_after := _order_index(uid)
				if muid_pos < uid_after:
					uid_after -= 1
				actions.append({"op": "remove", "uid": uid, "part": _copy_part(design.parts[uid]), "pos": uid_after})
				return _commit(actions)
	actions.append({"op": "remove", "uid": uid, "part": _copy_part(design.parts[uid]), "pos": _order_index(uid)})
	return _commit(actions)

## Builds the move action list for uid to (cell, rot). Returns false when illegal.
func _plan_move(uid: int, cell: Vector2i, rot: int, actions_out: Array) -> bool:
	actions_out.clear()
	if not design.parts.has(uid):
		return false
	if absi(cell.x) > ShipDesign.MAX_CELL_COORD or absi(cell.y) > ShipDesign.MAX_CELL_COORD:
		return false
	var p: Dictionary = design.parts[uid]
	var def_id := str(p.get("def", ""))
	if not DB.parts.has(def_id):
		return false
	var r := posmod(rot, 4)
	var new_cells: Array[Vector2i] = design.footprint(def_id, cell, r)
	if new_cells.is_empty():
		return false
	var old_cell: Vector2i = p.get("cell", Vector2i.ZERO)
	var old_rot := posmod(int(p.get("rot", 0)), 4)
	for c: Vector2i in new_cells:
		var occ := design.part_at(c)
		if occ != 0 and occ != uid:
			return false
	var bounds := _mirror_bounds()
	if mirror_enabled:
		var m0 := _mirror_anchor(old_cell, DB.part_size(def_id, old_rot), old_rot, bounds)
		var m0cell: Vector2i = m0["cell"]
		if m0cell != old_cell:
			var partner := design.part_at(m0cell)
			if partner == uid:
				partner = 0
			if partner != 0:
				var pp: Dictionary = design.parts[partner]
				var pdef := str(pp.get("def", ""))
				if not DB.parts.has(pdef):
					return false
				var prot := posmod(int(pp.get("rot", 0)), 4)
				var m := _mirror_anchor(cell, DB.part_size(def_id, r), r, bounds)
				var mcell: Vector2i = m["cell"]
				var mrot: int = int(m["rot"])
				if absi(mcell.x) > ShipDesign.MAX_CELL_COORD or absi(mcell.y) > ShipDesign.MAX_CELL_COORD:
					return false
				var pcells: Array[Vector2i] = design.footprint(pdef, mcell, mrot)
				if pcells.is_empty():
					return false
				for c: Vector2i in pcells:
					if new_cells.has(c):
						return false
					var occ := design.part_at(c)
					if occ != 0 and occ != partner and occ != uid:
						return false
				actions_out.append({"op": "move", "uid": uid, "old_cell": old_cell, "old_rot": old_rot, "new_cell": cell, "new_rot": r})
				actions_out.append({"op": "move", "uid": partner, "old_cell": pp.get("cell", Vector2i.ZERO), "old_rot": prot, "new_cell": mcell, "new_rot": mrot})
				return true
	actions_out.append({"op": "move", "uid": uid, "old_cell": old_cell, "old_rot": old_rot, "new_cell": cell, "new_rot": r})
	return true

func can_move(uid: int, cell: Vector2i, rot: int) -> bool:
	var acts: Array = []
	return _plan_move(uid, cell, rot, acts)

func move(part_uid: int, cell: Vector2i, rot: int) -> bool:
	var acts: Array = []
	if not _plan_move(part_uid, cell, rot, acts):
		return false
	# Drop actions that would not move anything, so a no-op (even a mirrored one) never
	# records an empty undo step.
	var effective: Array = []
	for a_v: Variant in acts:
		var a: Dictionary = a_v
		if a.get("old_cell") == a.get("new_cell") and int(a.get("old_rot", 0)) == int(a.get("new_rot", 0)):
			continue
		effective.append(a)
	if effective.is_empty():
		return true
	return _commit(effective)

func rotate_at(cell: Vector2i) -> bool:
	var uid := design.part_at(cell)
	if uid == 0:
		return false
	var p: Dictionary = design.parts[uid]
	var rot := posmod(int(p.get("rot", 0)), 4)
	return move(uid, p.get("cell", Vector2i.ZERO), (rot + 1) & 3)

func pick_at(cell: Vector2i) -> Dictionary:
	var uid := design.part_at(cell)
	if uid == 0:
		return {}
	var p := _copy_part(design.parts[uid])
	p["uid"] = uid
	return p

func clear() -> bool:
	if design.parts.is_empty():
		return false
	# One history action keeps the whole ordered part list, so undoing a clear of thousands of
	# parts is a single linear rebuild.
	var items: Array = []
	for uid_v: Variant in design.parts:
		items.append([int(uid_v), _copy_part(design.parts[uid_v])])
	return _commit([{"op": "clear", "items": items}])

## Replaces the whole working design (e.g. loading a blueprint); undoable as one step.
func replace_design(new_design: ShipDesign) -> bool:
	if new_design == null:
		return false
	var new_dict := new_design.to_dict()
	var old_dict := design.to_dict()
	if new_dict == old_dict:
		return false
	var action := {"op": "replace", "old": old_dict, "new": new_dict}
	var actions: Array = [action]
	var prev_uid := design.next_uid
	_apply_actions(actions, true)
	if _group_depth > 0:
		if _group_actions.is_empty():
			_group_prev_uid = prev_uid
		_group_actions.append_array(actions)
		_group_next_uid = design.next_uid
	else:
		_push_history(actions, prev_uid, design.next_uid)
	_stats_dirty = true
	changed.emit()
	return true

# --- part properties -------------------------------------------------------------------------

func _set_prop(uid: int, prop: String, value: Variant) -> bool:
	if not design.parts.has(uid):
		return false
	var p: Dictionary = design.parts[uid]
	var old_v: Variant = p.get(prop)
	if old_v == value and typeof(old_v) == typeof(value):
		return true
	if old_v == value:
		return true
	p[prop] = _copy_value(value)
	_stats_dirty = true
	if _group_depth > 0:
		_group_actions.append({"op": "prop", "uid": uid, "prop": prop, "old": _copy_value(old_v), "new": _copy_value(value)})
	else:
		_push_history([{"op": "prop", "uid": uid, "prop": prop, "old": _copy_value(old_v), "new": _copy_value(value)}])
	changed.emit()
	return true

func _set_design_prop(prop: String, value: Variant) -> bool:
	var old_v: Variant = design.get(prop)
	if old_v == value:
		return true
	if prop == "name":
		design.name = str(value)
	elif prop == "kind":
		design.kind = str(value)
	_stats_dirty = true
	var action := {"op": "design", "prop": prop, "old": old_v, "new": value}
	if _group_depth > 0:
		_group_actions.append(action)
	else:
		_push_history([action])
	changed.emit()
	return true

func set_key(uid: int, slot: String) -> bool:
	if not design.parts.has(uid):
		return false
	if not ShipDesign.is_valid_key(slot):
		return false
	return _set_prop(uid, "key", slot)

func set_toggle(uid: int, on: bool) -> bool:
	if not design.parts.has(uid):
		return false
	return _set_prop(uid, "toggle", on)

func set_channel(uid: int, channel: String) -> bool:
	if not design.parts.has(uid):
		return false
	if not is_valid_channel_or_empty(channel):
		return false
	return _set_prop(uid, "channel", channel)

func set_paint(uid: int, paint: int) -> bool:
	if not design.parts.has(uid):
		return false
	if paint < 0 or paint > MAX_PAINT:
		return false
	return _set_prop(uid, "paint", paint)

func set_name(new_name: String) -> bool:
	if new_name.strip_edges().is_empty() or new_name.length() > MAX_NAME_LEN:
		return false
	if design.name == new_name:
		return true
	return _set_design_prop("name", new_name)

func set_kind(kind: String) -> bool:
	if not ShipDesign.KINDS.has(kind):
		return false
	if design.kind == kind:
		return true
	return _set_design_prop("kind", kind)

func set_logic(uid: int, config: Dictionary) -> bool:
	if not design.parts.has(uid):
		return false
	var p: Dictionary = design.parts[uid]
	var def: Dictionary = DB.parts.get(str(p.get("def", "")), {})
	var logic_type := str(def.get("logic", ""))
	if logic_type == "":
		return false
	var res := validate_logic(logic_type, config)
	if not bool(res.get("ok", false)):
		return false
	return _set_prop(uid, "custom", res["config"])

# --- weapon mods -----------------------------------------------------------------------------

func _is_weapon(uid: int) -> bool:
	if not design.parts.has(uid):
		return false
	var p: Dictionary = design.parts[uid]
	var def: Dictionary = DB.parts.get(str(p.get("def", "")), {})
	return def.has("weapon") and str(def.get("weapon", "")) != ""

func add_mod(uid: int, mod_id: String) -> bool:
	if not _is_weapon(uid):
		return false
	if not DB.mods.has(mod_id):
		return false
	var mdef: Dictionary = DB.mods[mod_id]
	var maxn := maxi(1, int(mdef.get("max", 1)))
	var mods := _copy_mods((design.parts[uid] as Dictionary).get("mods", []))
	for m_v: Variant in mods:
		var m: Dictionary = m_v
		if str(m.get("id", "")) == mod_id:
			if int(m.get("n", 1)) >= maxn:
				return false
			m["n"] = int(m.get("n", 1)) + 1
			return _set_prop(uid, "mods", mods)
	mods.append({"id": mod_id, "n": 1})
	return _set_prop(uid, "mods", mods)

func set_mod_stacks(uid: int, index: int, n: int) -> bool:
	if not _is_weapon(uid):
		return false
	var mods := _copy_mods((design.parts[uid] as Dictionary).get("mods", []))
	if index < 0 or index >= mods.size():
		return false
	var mid := str((mods[index] as Dictionary).get("id", ""))
	if not DB.mods.has(mid):
		return false
	var maxn := maxi(1, int(DB.mods[mid].get("max", 1)))
	if n < 1 or n > maxn:
		return false
	(mods[index] as Dictionary)["n"] = n
	return _set_prop(uid, "mods", mods)

func remove_mod(uid: int, index: int) -> bool:
	if not _is_weapon(uid):
		return false
	var mods := _copy_mods((design.parts[uid] as Dictionary).get("mods", []))
	if index < 0 or index >= mods.size():
		return false
	mods.remove_at(index)
	return _set_prop(uid, "mods", mods)

func move_mod(uid: int, index: int, delta: int) -> bool:
	if not _is_weapon(uid):
		return false
	var mods := _copy_mods((design.parts[uid] as Dictionary).get("mods", []))
	if index < 0 or index >= mods.size():
		return false
	var ni := index + delta
	if ni < 0 or ni >= mods.size() or ni == index:
		return false
	var item: Dictionary = mods[index]
	mods.remove_at(index)
	mods.insert(ni, item)
	return _set_prop(uid, "mods", mods)

# --- mirror ----------------------------------------------------------------------------------

func mirror_x(on: bool) -> void:
	var v := on
	if mirror_enabled == v:
		return
	mirror_enabled = v
	changed.emit()

# --- cost ------------------------------------------------------------------------------------

## Total resource cost of a design: part costs plus all equipped mod stacks.
static func design_cost(d: ShipDesign) -> Dictionary:
	var out: Dictionary = {}
	if d == null:
		return out
	for uid_v: Variant in d.parts:
		var p: Dictionary = d.parts[uid_v]
		var def_id := str(p.get("def", ""))
		var def: Dictionary = DB.parts.get(def_id, {})
		if not def.is_empty():
			var c: Variant = def.get("cost", {})
			if c is Dictionary:
				for r_v: Variant in (c as Dictionary):
					var rid := str(r_v)
					out[rid] = int(out.get(rid, 0)) + int((c as Dictionary)[r_v])
		var mods_v: Variant = p.get("mods", [])
		if mods_v is Array:
			for m_v: Variant in (mods_v as Array):
				if not (m_v is Dictionary):
					continue
				var md: Dictionary = m_v
				var mid := str(md.get("id", ""))
				var n := int(md.get("n", 1))
				var mdef: Dictionary = DB.mods.get(mid, {})
				if mdef.is_empty():
					continue
				var mc: Variant = mdef.get("cost", {})
				if mc is Dictionary:
					for r_v: Variant in (mc as Dictionary):
						var rid2 := str(r_v)
						out[rid2] = int(out.get(rid2, 0)) + int((mc as Dictionary)[r_v]) * n
	return out

func total_cost() -> Dictionary:
	return design_cost(design)

## Resource delta from the original design to the working copy:
## positive = the player must pay, negative = the player gets a refund.
func cost_diff() -> Dictionary:
	var a := design_cost(original)
	var b := design_cost(design)
	var out: Dictionary = {}
	var keys: Dictionary = {}
	for k: Variant in a:
		keys[k] = true
	for k: Variant in b:
		keys[k] = true
	for k: Variant in keys:
		var rid := str(k)
		var d := int(b.get(rid, 0)) - int(a.get(rid, 0))
		if d != 0:
			out[rid] = d
	return out

# --- stats -----------------------------------------------------------------------------------

func invalidate_stats() -> void:
	_stats_dirty = true

func _recompute_stats() -> void:
	var s: Dictionary = design.compute_stats()
	var cost := total_cost()
	s["cost"] = cost
	s["total_cost"] = cost.duplicate(true)
	s["name"] = design.name
	s["kind"] = design.kind
	_stats_cache = s
	_stats_dirty = false
	_stats_frame = _frames_now()

## Debounced stats: recomputed only after an edit and at most every 0.1 s of simulated time.
func stats() -> Dictionary:
	if not _stats_dirty and not _stats_cache.is_empty():
		return _stats_cache.duplicate(true)
	if _stats_cache.is_empty() or _frames_now() - _stats_frame >= STATS_DEBOUNCE_FRAMES:
		_recompute_stats()
	return _stats_cache.duplicate(true)

## Ignores the debounce window and recomputes right now.
func stats_now() -> Dictionary:
	_recompute_stats()
	return _stats_cache.duplicate(true)

# --- validation ------------------------------------------------------------------------------

static func _item_from_text(text: String, severity: String) -> Dictionary:
	var item := {"text": text, "severity": severity, "cell": null, "uid": 0}
	var rx := RegEx.new()
	rx.compile("\\((-?\\d+),(-?\\d+)\\)")
	var matches := rx.search_all(text)
	if not matches.is_empty():
		var m := matches[matches.size() - 1]
		item["cell"] = Vector2i(int(m.get_string(1)), int(m.get_string(2)))
	return item

## Actionable, non-blocking warnings for missing 4-way thrust coverage. Returns one warning when
## the vessel has no thrusters at all, or one per missing direction when some thrusters exist.
## Stations and empty designs have no mobility expectation and return an empty list.
static func thrust_coverage_warnings(d: ShipDesign) -> Array[String]:
	var out: Array[String] = []
	if d == null or d.parts.is_empty() or not ShipDesign.MOBILE_KINDS.has(d.kind):
		return out
	var s: Dictionary = d.compute_stats()
	var tf := float(s.get("thrust_fwd", 0.0))
	var tb := float(s.get("thrust_back", 0.0))
	var tl := float(s.get("thrust_left", 0.0))
	var tr := float(s.get("thrust_right", 0.0))
	if maxf(maxf(tf, tb), maxf(tl, tr)) <= 0.0001:
		out.append("No thrusters: this vessel cannot move - add a directional thruster or an RCS quad")
		return out
	var kn := d.kind
	if tf <= 0.0001:
		out.append("No forward thrust: this %s cannot fly forward - add an RCS quad (all directions) or a forward-facing thruster." % kn)
	if tb <= 0.0001:
		out.append("No reverse thrust: this %s cannot fly backward - add an RCS quad (all directions) or a rear-facing thruster." % kn)
	if tl <= 0.0001:
		out.append("No left thrust: this %s cannot strafe left - add an RCS quad (all directions) or a left-facing thruster." % kn)
	if tr <= 0.0001:
		out.append("No right thrust: this %s cannot strafe right - add an RCS quad (all directions) or a right-facing thruster." % kn)
	return out

func validate() -> Dictionary:
	var v: Dictionary = design.validate()
	var errors: Array = []
	for e_v: Variant in v.get("errors", []):
		errors.append(str(e_v))
	var warnings: Array = []
	var has_parts := not design.parts.is_empty()
	var mobile := ShipDesign.MOBILE_KINDS.has(design.kind)
	var legacy_no_thruster := "No thruster: this %s cannot move" % design.kind
	for w_v: Variant in v.get("warnings", []):
		var ws := str(w_v)
		# Replace ShipDesign's terse no-thruster warning with the builder's actionable version.
		if mobile and has_parts and ws == legacy_no_thruster:
			continue
		warnings.append(ws)
	var items: Array[Dictionary] = []
	for e_v: Variant in errors:
		var it := _item_from_text(str(e_v), "error")
		var c: Variant = it.get("cell")
		if c != null:
			it["uid"] = design.part_at(c)
		items.append(it)
	for w_v: Variant in warnings:
		var itw := _item_from_text(str(w_v), "warning")
		var cw: Variant = itw.get("cell")
		if cw != null:
			itw["uid"] = design.part_at(cw)
		items.append(itw)
	# Builder-level warnings never block Apply: missing thrust coverage and power deficit.
	if has_parts:
		var s: Dictionary = design.compute_stats()
		for tw: String in thrust_coverage_warnings(design):
			warnings.append(tw)
			items.append({"text": tw, "severity": "warning", "cell": null, "uid": 0})
		var gen := float(s.get("power_gen", 0.0))
		var draw := float(s.get("power_draw", 0.0))
		if draw > gen + 0.0001:
			var first_uid := 0
			var first_cell := Vector2i.ZERO
			for uid_v: Variant in design.parts:
				var p: Dictionary = design.parts[uid_v]
				var def: Dictionary = DB.parts.get(str(p.get("def", "")), {})
				if float(def.get("power", 0.0)) < 0.0:
					first_uid = int(uid_v)
					first_cell = p.get("cell", Vector2i.ZERO)
					break
			var txt := "Power deficit: drawing %s but generating only %s (battery drains)" % [
				BuilderTheme.fmt_num(draw), BuilderTheme.fmt_num(gen)]
			warnings.append(txt)
			items.append({"text": txt, "severity": "warning", "cell": first_cell, "uid": first_uid})
	return {"ok": errors.is_empty(), "errors": errors, "warnings": warnings, "items": items}
