class_name ShipInterior
extends RefCounted
## Ship interior model (DESIGN.md Â§7): generated deterministically from a vessel's ShipDesign,
## with rooms, doors, props, atmosphere, breaches, fire, smoke, pathfinding and collision queries.
## Tile grid: 8 px tiles, 4x4 tiles per part cell, vessel-local px coordinates.

const DIRS: Array[Vector2i] = [Vector2i(1, 0), Vector2i(0, 1), Vector2i(-1, 0), Vector2i(0, -1)]

# Internal ids for the four solid-part "machine" tiles (not part of data/tiles.json).
const MACHINE_ID_BASE := 24
const MACHINE_IDS: Array[int] = [24, 25, 26, 27]
const MACHINE_KEYS: Array[String] = ["machine_0", "machine_1", "machine_2", "machine_3"]

# Room type -> floor tile key (anything else -> floor_station).
const FLOOR_KEYS: Dictionary = {
	"corridor": "floor_metal",
	"cockpit": "floor_cockpit",
	"engine": "floor_engine",
	"reactor": "floor_reactor",
	"cargo": "floor_cargo",
	"quarters": "floor_quarters",
	"medbay": "floor_medbay",
	"hangar": "floor_hangar",
	"airlock": "floor_airlock",
	"lab": "floor_lab",
	"factory": "floor_factory",
	"dronebay": "floor_dronebay",
	"brig": "floor_brig",
	"market": "floor_market",
}
const FLOOR_DEFAULT_KEY := "floor_station"

const AUTO_OPEN_RADIUS := 16.0
const AUTO_CLOSE_DELAY := 0.8
const DOOR_NOISE_RADIUS := 40.0
const DOOR_BREAK_NOISE_RADIUS := 220.0
const DOOR_HP := 100.0
const BREACH_DRAIN_RATE := 0.25
const SEAL_TIME := 3.0
const BREACH_OUTSIDE_CHANCE := 0.25
const BREACH_HP_FRACTION := 0.5
const FIRE_DURATION := 8.0
const FIRE_SPREAD_PER_SEC := 0.12
const FIRE_MAX_TILES := 40
const FIRE_PRESSURE_DROP := 0.02
const FIRE_MIN_PRESSURE := 0.2
const SMOKE_SIGHT := 24.0

# Max props of each kind per room (keeps huge stress-test interiors fast to generate).
const PROP_CAPS: Dictionary = {
	"prop_helm": 1,
	"prop_core": 1,
	"prop_bunk": 8,
	"prop_crate": 8,
	"prop_medbed": 4,
	"prop_bench": 4,
	"prop_counter": 3,
	"prop_terminal": 8,
	"prop_turret": 8,
}
const PROP_KIND_INDEX: Dictionary = {
	"prop_helm": 0,
	"prop_core": 1,
	"prop_bunk": 2,
	"prop_crate": 3,
	"prop_medbed": 4,
	"prop_bench": 5,
	"prop_counter": 6,
	"prop_terminal": 7,
	"prop_turret": 8,
}

# --- public API -----------------------------------------------------------------------------
var vessel: Vessel = null
var origin: Vector2i = Vector2i.ZERO       # tile-space top-left of the dense grid
var size: Vector2i = Vector2i.ZERO         # tile-space extents
var rooms: Dictionary = {}                 # id -> room Dictionary (see rebuild)
var doors: Array[Door] = []
var props: Array = []                      # [{tile, kind, part_uid, service, room}]
var part_room: Dictionary = {}             # part uid -> room id (-1 for solid parts)
var occupants: Array = []                  # objects with an `interior_pos: Vector2` property
var hatches_enabled: bool = false          # true when the vessel is landed or docked
var visible_rooms: Dictionary = {}         # room id -> true (set by vision / player code)

# --- extra state (used by Vessel / InteriorView and internal bookkeeping) --------------------
var view: InteriorView = null
var revision: int = 0

var _tiles: PackedByteArray = PackedByteArray()
var _tile_uid: PackedInt32Array = PackedInt32Array()
var _tile_room: PackedInt32Array = PackedInt32Array()
var _tile_door: PackedInt32Array = PackedInt32Array()
var _tile_flags: PackedInt32Array = PackedInt32Array()
var _ids_ready: bool = false
var _id_floor: Dictionary = {}
var _id_floor_default: int = 0
var _id_wall: int = 0
var _id_door: int = 0
var _id_hatch: int = 0
var _id_dock: int = 0
var _id_console: int = 0
var _id_crate: int = 0

var _next_door_id: int = 1
var _door_by_id: Dictionary = {}           # door id -> Door
var _props_by_tile: Dictionary = {}        # Vector2i -> prop Dictionary
var _uid_tile_rect: Dictionary = {}        # part uid -> Rect2i (tile space)
var _prop_counts: Dictionary = {}          # room_id * 32 + kind index -> placed count
var _visit_stamp: PackedInt32Array = PackedInt32Array()
var _visit_gen: int = 0

var _structure_dirty: bool = false
var _discard_states: bool = false
var _events_bound: bool = false

# Door/atmosphere timers and flags.
var _auto_timers: Dictionary = {}          # door id -> seconds until auto close
var _open_auto_count: int = 0              # open, unbroken interior auto doors
var _open_gated_count: int = 0             # open, unbroken hatch/builtin dock doors
var _sealing: Dictionary = {}              # room id -> pressure units per second
var _room_effects_active: bool = false
var _breach_decided: Dictionary = {}       # part uid -> true once rolled
var _rng: RandomNumberGenerator = RandomNumberGenerator.new()

# Dynamic dock doors cut at runtime.
var _dynamic_docks: Dictionary = {}        # Vector3i(cell.x, cell.y, side) -> Door
var _dynamic_cut: Dictionary = {}          # same key -> true when cut into a wall by us

# Pathfinding grids (built lazily, rebuilt on tile changes, patched on door lock/break).
var _grids_ready: bool = false
var _player_grid: AStarGrid2D = null
var _crew_grid: AStarGrid2D = null

var _cand_target: Vector2 = Vector2.ZERO

func _init() -> void:
	_rng.seed = 0x1A7E21A1

# =============================================================================================
# IDs and small helpers
# =============================================================================================

func _resolve_ids() -> void:
	if _ids_ready:
		return
	_ids_ready = true
	_id_floor.clear()
	for k: Variant in FLOOR_KEYS:
		_id_floor[str(k)] = DB.tile_id(str(FLOOR_KEYS[k]))
	_id_floor_default = DB.tile_id(FLOOR_DEFAULT_KEY)
	_id_wall = DB.tile_id("wall_metal")
	_id_door = DB.tile_id("door")
	_id_hatch = DB.tile_id("hatch")
	_id_dock = DB.tile_id("dock_tube")
	_id_console = DB.tile_id("console")
	_id_crate = DB.tile_id("crate")
	_tile_flags.resize(256)
	for i in 256:
		_tile_flags[i] = DB.tile_flags(i)
	for mid: int in MACHINE_IDS:
		_tile_flags[mid] = C.T_SOLID

func _floor_id_for(room_type: String) -> int:
	var fid := int(_id_floor.get(room_type, _id_floor_default))
	if fid == 0:
		fid = _id_floor_default
	return fid

func _machine_id_for(def: Dictionary) -> int:
	var cat := str(def.get("cat", ""))
	match cat:
		"propulsion", "power":
			return MACHINE_IDS[0]
		"defense", "weapons":
			return MACHINE_IDS[1]
		"control", "utility", "logic", "station":
			return MACHINE_IDS[2]
		_:
			return MACHINE_IDS[3]

func _idx(t: Vector2i) -> int:
	var lx := t.x - origin.x
	var ly := t.y - origin.y
	if lx < 0 or ly < 0 or lx >= size.x or ly >= size.y:
		return -1
	return ly * size.x + lx

func _in_grid(t: Vector2i) -> bool:
	return t.x >= origin.x and t.y >= origin.y and t.x < origin.x + size.x and t.y < origin.y + size.y

func _tile_of(local_pos: Vector2) -> Vector2i:
	return Vector2i(floori(local_pos.x / float(C.ITILE)), floori(local_pos.y / float(C.ITILE)))

func _tile_centre(t: Vector2i) -> Vector2:
	return Vector2((float(t.x) + 0.5) * float(C.ITILE), (float(t.y) + 0.5) * float(C.ITILE))

func _centre_of_tiles(tiles: Array[Vector2i]) -> Vector2:
	var min_x := 1 << 30
	var min_y := 1 << 30
	var max_x := -(1 << 30)
	var max_y := -(1 << 30)
	for t: Vector2i in tiles:
		min_x = mini(min_x, t.x)
		min_y = mini(min_y, t.y)
		max_x = maxi(max_x, t.x)
		max_y = maxi(max_y, t.y)
	return Vector2((float(min_x) + float(max_x) + 1.0) * 0.5 * float(C.ITILE), (float(min_y) + float(max_y) + 1.0) * 0.5 * float(C.ITILE))

func _side_middle_tiles(cell: Vector2i, side: int) -> Array[Vector2i]:
	var tx0 := cell.x * C.IPART
	var ty0 := cell.y * C.IPART
	var x1 := tx0 + C.IPART - 1
	var y1 := ty0 + C.IPART - 1
	var out: Array[Vector2i] = []
	match side & 3:
		0:
			out.append(Vector2i(x1, ty0 + 1))
			out.append(Vector2i(x1, ty0 + 2))
		1:
			out.append(Vector2i(tx0 + 1, y1))
			out.append(Vector2i(tx0 + 2, y1))
		2:
			out.append(Vector2i(tx0, ty0 + 1))
			out.append(Vector2i(tx0, ty0 + 2))
		_:
			out.append(Vector2i(tx0 + 1, ty0))
			out.append(Vector2i(tx0 + 2, ty0))
	return out

func _inner_edge_tiles(cell: Vector2i, side: int) -> Array[Vector2i]:
	var tx0 := cell.x * C.IPART
	var ty0 := cell.y * C.IPART
	var x1 := tx0 + C.IPART - 1
	var y1 := ty0 + C.IPART - 1
	var out: Array[Vector2i] = []
	match side & 3:
		0:
			out.append(Vector2i(x1 - 1, ty0 + 1))
			out.append(Vector2i(x1 - 1, ty0 + 2))
		1:
			out.append(Vector2i(tx0 + 1, y1 - 1))
			out.append(Vector2i(tx0 + 2, y1 - 1))
		2:
			out.append(Vector2i(tx0 + 1, ty0 + 1))
			out.append(Vector2i(tx0 + 1, ty0 + 2))
		_:
			out.append(Vector2i(tx0 + 1, ty0 + 1))
			out.append(Vector2i(tx0 + 2, ty0 + 1))
	return out

func tile_key(tile: int) -> String:
	if tile >= MACHINE_ID_BASE and tile < MACHINE_ID_BASE + MACHINE_KEYS.size():
		return MACHINE_KEYS[tile - MACHINE_ID_BASE]
	if tile <= 0:
		return ""
	return str(DB.tile(tile).get("key", ""))

func _ensure_fresh() -> void:
	if _structure_dirty:
		rebuild()

# =============================================================================================
# Generation
# =============================================================================================

func on_structure_changed() -> void:
	_structure_dirty = true

func is_structure_dirty() -> bool:
	return _structure_dirty

func on_new_setup() -> void:
	_structure_dirty = true
	_discard_states = true
	_breach_decided.clear()
	_sealing.clear()
	_auto_timers.clear()
	_dynamic_docks.clear()
	_dynamic_cut.clear()
	_open_auto_count = 0
	_open_gated_count = 0

func bind_events() -> void:
	if _events_bound:
		return
	_events_bound = true
	Ev.on("part_damaged", _on_part_damaged)
	Ev.on("part_destroyed", _on_part_destroyed)

func dispose() -> void:
	if _events_bound:
		Ev.off("part_damaged", _on_part_damaged)
		Ev.off("part_destroyed", _on_part_destroyed)
		_events_bound = false
	view = null

func _snapshot_old() -> Dictionary:
	return {
		"origin": origin,
		"size": size,
		"rooms": rooms,
		"tile_room": _tile_room,
		"doors": doors.duplicate(),
		"visible": visible_rooms.duplicate(),
		"dyn": _dynamic_docks.duplicate(),
		"dyn_cut": _dynamic_cut.duplicate(),
	}

func rebuild() -> void:
	_resolve_ids()
	_structure_dirty = false
	revision += 1
	var discard := _discard_states
	_discard_states = false
	var old: Dictionary = {} if discard else _snapshot_old()

	# Reset derived data (keep API containers in place).
	var fresh_rooms: Dictionary = {}
	var fresh_doors: Array[Door] = []
	var fresh_props: Array = []
	var fresh_part_room: Dictionary = {}
	rooms = fresh_rooms
	doors = fresh_doors
	props = fresh_props
	part_room = fresh_part_room
	_door_by_id = {}
	_props_by_tile = {}
	_prop_counts = {}
	_uid_tile_rect = {}
	_visit_stamp = PackedInt32Array()
	_visit_gen = 0
	_next_door_id = 1
	_auto_timers = {}
	_sealing = {}
	_open_auto_count = 0
	_open_gated_count = 0
	_room_effects_active = false
	_grids_ready = false
	_player_grid = null
	_crew_grid = null

	var d: ShipDesign = null
	if vessel != null and is_instance_valid(vessel):
		d = vessel.design
	if d == null or d.parts.is_empty():
		origin = Vector2i.ZERO
		size = Vector2i.ZERO
		_tiles = PackedByteArray()
		_tile_uid = PackedInt32Array()
		_tile_room = PackedInt32Array()
		_tile_door = PackedInt32Array()
		visible_rooms = {}
		_dynamic_docks = {}
		_dynamic_cut = {}
		_notify_full_dirty()
		return

	var b: Rect2i = d.bounds()
	if b.size.x <= 0 or b.size.y <= 0:
		origin = Vector2i.ZERO
		size = Vector2i.ZERO
		_tiles = PackedByteArray()
		_tile_uid = PackedInt32Array()
		_tile_room = PackedInt32Array()
		_tile_door = PackedInt32Array()
		visible_rooms = {}
		_notify_full_dirty()
		return

	origin = b.position * C.IPART
	size = b.size * C.IPART
	var w := size.x
	var h := size.y
	var n := w * h
	_tiles = PackedByteArray()
	_tiles.resize(n)
	_tiles.fill(0)
	_tile_uid = PackedInt32Array()
	_tile_uid.resize(n)
	_tile_uid.fill(0)
	_tile_room = PackedInt32Array()
	_tile_room.resize(n)
	_tile_room.fill(-1)
	_tile_door = PackedInt32Array()
	_tile_door.resize(n)
	_tile_door.fill(0)
	_visit_stamp.resize(n)
	_visit_stamp.fill(0)
	_visit_gen = 0

	var uids: Array = d.parts.keys()
	uids.sort()
	var part_types: Dictionary = {}       # uid -> interior room type
	var walkable_uids: Array[int] = []

	# --- Pass A: fill each part's cells with floors (walkable) or machines (solid) ------------
	for u_v: Variant in uids:
		var uid: int = int(u_v)
		var p: Dictionary = d.parts[u_v]
		var def_id := str(p.get("def", ""))
		var def: Dictionary = DB.parts.get(def_id, {})
		var rtype := "solid"
		if not def.is_empty():
			rtype = str(def.get("interior", "solid"))
			if rtype == "":
				rtype = "solid"
		part_types[uid] = rtype
		var rot := posmod(int(p.get("rot", 0)), 4)
		var cell: Vector2i = p.get("cell", Vector2i.ZERO)
		var sz: Vector2i = Vector2i.ONE
		if not def.is_empty():
			sz = DB.part_size(def_id, rot)
		_uid_tile_rect[uid] = Rect2i(cell.x * C.IPART, cell.y * C.IPART, sz.x * C.IPART, sz.y * C.IPART)
		if rtype == "solid":
			part_room[uid] = -1
			var mid := _machine_id_for(def)
			for dy in sz.y:
				var ty0 := (cell.y + dy) * C.IPART
				for dx in sz.x:
					var tx0 := (cell.x + dx) * C.IPART
					for ly in C.IPART:
						var row := (ty0 + ly - origin.y) * w + (tx0 - origin.x)
						for lx in C.IPART:
							_tiles[row + lx] = mid
							_tile_uid[row + lx] = uid
		else:
			part_room[uid] = -2
			walkable_uids.append(uid)
			var floor_id := _floor_id_for(rtype)
			for dy in sz.y:
				var ty02 := (cell.y + dy) * C.IPART
				for dx in sz.x:
					var tx02 := (cell.x + dx) * C.IPART
					for ly in C.IPART:
						var row2 := (ty02 + ly - origin.y) * w + (tx02 - origin.x)
						for lx2 in C.IPART:
							_tiles[row2 + lx2] = floor_id
							_tile_uid[row2 + lx2] = uid

	# --- Pass B: rings, doors, exterior hatches/docks -------------------------------------------
	for uid: int in walkable_uids:
		var p: Dictionary = d.parts[uid]
		var def_id := str(p.get("def", ""))
		var def: Dictionary = DB.parts.get(def_id, {})
		var rtype: String = str(part_types[uid])
		var rot := posmod(int(p.get("rot", 0)), 4)
		var ext_kind := ""
		if bool(def.get("dock", false)):
			ext_kind = "dock"
		elif bool(def.get("airlock", false)):
			ext_kind = "hatch"
		var cells: Array[Vector2i] = d.part_cells(uid)
		for cell: Vector2i in cells:
			var states: Array[int] = [1, 1, 1, 1]
			for s in 4:
				var nb_cell: Vector2i = cell + DIRS[s]
				var nb: int = d.part_at(nb_cell)
				var st := 1
				if nb == 0:
					st = 1
					if s == rot and ext_kind != "":
						st = 3
				else:
					var ntype: String = str(part_types.get(nb, "solid"))
					if ntype == "solid":
						st = 1
					elif ntype == rtype:
						st = 0
					else:
						st = 2
				states[s] = st
			for s in 4:
				var st2: int = states[s]
				if st2 == 0:
					continue
				var mids: Array[Vector2i] = _side_middle_tiles(cell, s)
				if st2 == 1:
					for mt: Vector2i in mids:
						var mi := _idx(mt)
						if mi >= 0:
							_tiles[mi] = _id_wall
							_tile_uid[mi] = uid
				elif st2 == 2:
					for mt: Vector2i in mids:
						var mi2 := _idx(mt)
						if mi2 >= 0:
							_tiles[mi2] = _id_door
							_tile_uid[mi2] = uid
					if s == 0 or s == 1:
						var nb_cell2: Vector2i = cell + DIRS[s]
						var other_mids: Array[Vector2i] = _side_middle_tiles(nb_cell2, (s + 2) & 3)
						var dt: Array[Vector2i] = [mids[0], mids[1], other_mids[0], other_mids[1]]
						_make_door("door", dt, s == 1)
				else:
					var ext_id := _id_dock if ext_kind == "dock" else _id_hatch
					for mt: Vector2i in mids:
						var mi3 := _idx(mt)
						if mi3 >= 0:
							_tiles[mi3] = ext_id
							_tile_uid[mi3] = uid
					var dt2: Array[Vector2i] = [mids[0], mids[1]]
					_make_door(ext_kind, dt2, s == 1 or s == 3)
			# Corners: wall unless both adjacent sides are open floor.
			var tx0 := cell.x * C.IPART
			var ty0 := cell.y * C.IPART
			var x1 := tx0 + C.IPART - 1
			var y1 := ty0 + C.IPART - 1
			if not (states[3] == 0 and states[2] == 0):
				_set_ring_wall(tx0, ty0, uid)
			if not (states[0] == 0 and states[3] == 0):
				_set_ring_wall(x1, ty0, uid)
			if not (states[0] == 0 and states[1] == 0):
				_set_ring_wall(x1, y1, uid)
			if not (states[2] == 0 and states[1] == 0):
				_set_ring_wall(tx0, y1, uid)

	# --- Pass C: rooms = connected components of floor tiles, door tiles excluded --------------
	var rid := 0
	var stack: Array[Vector2i] = []
	for ly in h:
		var row_base := ly * w
		for lx in w:
			var i := row_base + lx
			if _tile_room[i] != -1:
				continue
			var tile_id := int(_tiles[i])
			if tile_id == 0 or _tile_door[i] != 0:
				continue
			if (_tile_flags[tile_id] & C.T_FLOOR) == 0:
				continue
			var start := Vector2i(origin.x + lx, origin.y + ly)
			var room_tiles: Array[Vector2i] = []
			var uid_set: Dictionary = {}
			var min_x := start.x
			var min_y := start.y
			var max_x := start.x
			var max_y := start.y
			var first_uid := int(_tile_uid[i])
			_tile_room[i] = rid
			stack.clear()
			stack.append(start)
			while not stack.is_empty():
				var cur: Vector2i = stack.pop_back()
				room_tiles.append(cur)
				var ci := (cur.y - origin.y) * w + (cur.x - origin.x)
				var owner_uid := int(_tile_uid[ci])
				if owner_uid != 0:
					uid_set[owner_uid] = true
				if cur.x < min_x:
					min_x = cur.x
				if cur.x > max_x:
					max_x = cur.x
				if cur.y < min_y:
					min_y = cur.y
				if cur.y > max_y:
					max_y = cur.y
				for dv: Vector2i in DIRS:
					var nb: Vector2i = cur + dv
					var nlx := nb.x - origin.x
					var nly := nb.y - origin.y
					if nlx < 0 or nly < 0 or nlx >= w or nly >= h:
						continue
					var ni := nly * w + nlx
					if _tile_room[ni] != -1:
						continue
					if _tile_door[ni] != 0:
						continue
					var nt := int(_tiles[ni])
					if nt == 0 or (_tile_flags[nt] & C.T_FLOOR) == 0:
						continue
					_tile_room[ni] = rid
					stack.append(nb)
			var rparts: Array[int] = []
			for pk: Variant in uid_set:
				var pu: int = int(pk)
				rparts.append(pu)
				if int(part_room.get(pu, -1)) == -2:
					part_room[pu] = rid
			rparts.sort()
			var rb := Rect2i(min_x, min_y, max_x - min_x + 1, max_y - min_y + 1)
			var rcenter := Vector2((float(min_x) + float(max_x) + 1.0) * 0.5 * float(C.ITILE), (float(min_y) + float(max_y) + 1.0) * 0.5 * float(C.ITILE))
			var rtype2: String = str(part_types.get(first_uid, "corridor"))
			rooms[rid] = {
				"id": rid,
				"type": rtype2,
				"tiles": room_tiles,
				"parts": rparts,
				"pressure": 1.0,
				"breached": false,
				"breach_pos": Vector2.ZERO,
				"fire": {},
				"smoke": 0.0,
				"lit": true,
				"seen": false,
				"center": rcenter,
				"bounds": rb,
			}
			rid += 1
	for pk2: Variant in part_room.keys():
		if int(part_room[pk2]) == -2:
			part_room[pk2] = -1

	# --- Door rooms -----------------------------------------------------------------------------
	for dr: Door in doors:
		_assign_door_rooms(dr)

	# --- Restore state from the previous generation (matched by tile overlap + type) ------------
	visible_rooms = {}
	if not old.is_empty():
		_restore_doors(old)
		_restore_rooms(old)
		_restore_dynamic_docks(old)
	_recount_doors()
	_sync_room_effects_flag()

	# --- Props ----------------------------------------------------------------------------------
	_place_props(d, uids, part_types)

	# --- Grids are built lazily by path(); a structural change invalidates them already --------
	_notify_full_dirty()
	# --- Bodies standing where the hull no longer is get moved back inside (or are lost) ------
	_reconcile_occupants()

## After the hull changed (destroyed part, split, rebuild): any occupant whose position is no
## longer on a walkable tile is moved to the nearest walkable tile centre of the new interior; if
## the hull has nothing walkable left the occupant dies with the section.
func _reconcile_occupants() -> void:
	if occupants.is_empty():
		return
	_prune_occupants()
	for o_v: Variant in occupants.duplicate():
		if not is_instance_valid(o_v):
			continue
		var obj: Object = o_v as Object
		if obj == null:
			continue
		var p := _occupant_pos(obj)
		if is_walkable(_tile_of(p)):
			continue
		var dest := _nearest_walkable_centre(p)
		if dest != Vector2.INF:
			obj.set("interior_pos", dest)
			if obj is Node2D:
				(obj as Node2D).position = dest
			obj.set("vel", Vector2.ZERO)
			if obj.has_method("queue_redraw"):
				obj.call("queue_redraw")
		elif obj.has_method("die"):
			obj.call("die", "crushed")

## Closest walkable tile centre to `p`, searching outward in square rings up to 64 tiles.
func _nearest_walkable_centre(p: Vector2) -> Vector2:
	var start := _tile_of(p)
	for r in range(0, 65):
		for dy in range(-r, r + 1):
			for dx in range(-r, r + 1):
				if maxi(absi(dx), absi(dy)) != r:
					continue
				var t := start + Vector2i(dx, dy)
				if is_walkable(t):
					return _tile_centre(t)
	return Vector2.INF

func _set_ring_wall(tx: int, ty: int, uid: int) -> void:
	var idx := (ty - origin.y) * size.x + (tx - origin.x)
	if idx >= 0 and idx < _tiles.size():
		_tiles[idx] = _id_wall
		_tile_uid[idx] = uid

func _make_door(kind: String, tiles: Array[Vector2i], horizontal: bool) -> Door:
	var dr := Door.new()
	dr.id = _next_door_id
	_next_door_id += 1
	dr.kind = kind
	dr.tiles = tiles
	dr.horizontal = horizontal
	dr.hp = DOOR_HP
	dr.pos = _centre_of_tiles(tiles)
	doors.append(dr)
	_door_by_id[dr.id] = dr
	for t: Vector2i in tiles:
		var idx := _idx(t)
		if idx >= 0:
			_tile_door[idx] = dr.id
	return dr

func _assign_door_rooms(dr: Door) -> void:
	if dr.tiles.is_empty():
		return
	var min_x := 1 << 30
	var min_y := 1 << 30
	for t: Vector2i in dr.tiles:
		min_x = mini(min_x, t.x)
		min_y = mini(min_y, t.y)
	var first := -1
	var second := -1
	if dr.horizontal:
		first = _room_of_tile(Vector2i(min_x, min_y - 1))
		second = _room_of_tile(Vector2i(min_x, min_y + 2))
	else:
		first = _room_of_tile(Vector2i(min_x - 1, min_y))
		second = _room_of_tile(Vector2i(min_x + 2, min_y))
	if first >= 0:
		dr.room_a = first
		dr.room_b = second
	else:
		dr.room_a = second
		dr.room_b = first

func _room_of_tile(t: Vector2i) -> int:
	var idx := _idx(t)
	if idx < 0:
		return -1
	return int(_tile_room[idx])

func _door_sig(dr: Door) -> String:
	var parts: Array[String] = []
	for t: Vector2i in dr.tiles:
		parts.append("%d,%d" % [t.x, t.y])
	parts.sort()
	return dr.kind + "|" + ";".join(parts)

func _restore_doors(old: Dictionary) -> void:
	var old_doors: Array = old.get("doors", [])
	if old_doors.is_empty():
		return
	var old_map: Dictionary = {}
	for od_v: Variant in old_doors:
		if od_v is Door:
			var od: Door = od_v
			old_map[_door_sig(od)] = od
	for dr: Door in doors:
		var match_v: Variant = old_map.get(_door_sig(dr), null)
		if match_v is Door:
			var md: Door = match_v
			dr.open = md.open
			dr.locked = md.locked
			dr.broken = md.broken
			dr.hp = md.hp

func _old_room_at(old: Dictionary, t: Vector2i) -> int:
	var o_origin: Vector2i = old.get("origin", Vector2i.ZERO)
	var o_size: Vector2i = old.get("size", Vector2i.ZERO)
	var lx := t.x - o_origin.x
	var ly := t.y - o_origin.y
	if lx < 0 or ly < 0 or lx >= o_size.x or ly >= o_size.y:
		return -1
	var arr: PackedInt32Array = old.get("tile_room", PackedInt32Array())
	var i := ly * o_size.x + lx
	if i < 0 or i >= arr.size():
		return -1
	return int(arr[i])

func _restore_rooms(old: Dictionary) -> void:
	var old_rooms: Dictionary = old.get("rooms", {})
	if old_rooms.is_empty():
		return
	var old_visible: Dictionary = old.get("visible", {})
	var match_map: Dictionary = {}
	for nid_v: Variant in rooms:
		var nid: int = int(nid_v)
		var nr: Dictionary = rooms[nid_v]
		var counts: Dictionary = {}
		var ntiles: Array = nr["tiles"]
		var ntype: String = str(nr["type"])
		for t_v: Variant in ntiles:
			var t: Vector2i = t_v
			var oid := _old_room_at(old, t)
			if oid < 0:
				continue
			if not old_rooms.has(oid):
				continue
			var oroom: Dictionary = old_rooms[oid]
			if str(oroom.get("type", "")) != ntype:
				continue
			counts[oid] = int(counts.get(oid, 0)) + 1
		var best := -1
		var best_n := 0
		for oid_v: Variant in counts:
			var c := int(counts[oid_v])
			if c > best_n:
				best_n = c
				best = int(oid_v)
		if best < 0:
			continue
		match_map[nid] = best
		var src: Dictionary = old_rooms[best]
		nr["pressure"] = float(src.get("pressure", 1.0))
		nr["breached"] = bool(src.get("breached", false))
		nr["breach_pos"] = src.get("breach_pos", Vector2.ZERO)
		nr["smoke"] = float(src.get("smoke", 0.0))
		nr["lit"] = bool(src.get("lit", true))
		nr["seen"] = bool(src.get("seen", false))
		var old_fire: Dictionary = src.get("fire", {})
		var new_fire: Dictionary = {}
		for ft_v: Variant in old_fire:
			var ft: Vector2i = ft_v
			var fi := _idx(ft)
			if fi >= 0 and _tile_room[fi] == nid and _tile_door[fi] == 0:
				new_fire[ft] = float(old_fire[ft_v])
		nr["fire"] = new_fire
		if bool(old_visible.get(best, false)):
			visible_rooms[nid] = true
		# A room that was recovering pressure keeps recovering after a rebuild.
		if not bool(nr["breached"]) and float(nr["pressure"]) < 1.0:
			_sealing[nid] = (1.0 - float(nr["pressure"])) / SEAL_TIME

func _restore_dynamic_docks(old: Dictionary) -> void:
	var old_dyn: Dictionary = old.get("dyn", {})
	var old_cut: Dictionary = old.get("dyn_cut", {})
	_dynamic_docks = {}
	_dynamic_cut = {}
	if old_dyn.is_empty():
		return
	for key_v: Variant in old_dyn:
		var key: Vector3i = key_v
		var od_v: Variant = old_dyn[key_v]
		if not (od_v is Door):
			continue
		var od: Door = od_v
		var cell := Vector2i(key.x, key.y)
		var side := key.z
		var cut := bool(old_cut.get(key, false))
		if cut:
			var dr := _create_dock_door(cell, side, false, od)
			if dr != null:
				_dynamic_docks[key] = dr
				_dynamic_cut[key] = true
		else:
			_reuse_existing_exterior_door(cell, side, key, od)

# =============================================================================================
# Props
# =============================================================================================

func _design_seed(d: ShipDesign) -> int:
	var h: int = 0x2545F4914F6CDD1D
	var uids: Array = d.parts.keys()
	uids.sort()
	for u_v: Variant in uids:
		var uid: int = int(u_v)
		var p: Dictionary = d.parts[u_v]
		var cell: Vector2i = p.get("cell", Vector2i.ZERO)
		var def_id := str(p.get("def", ""))
		h = ((h ^ uid) * 0x100000001B3) & 0x7FFFFFFFFFFFFFFF
		h = ((h ^ cell.x) * 0x100000001B3) & 0x7FFFFFFFFFFFFFFF
		h = ((h ^ cell.y) * 0x100000001B3) & 0x7FFFFFFFFFFFFFFF
		h = ((h ^ int(p.get("rot", 0))) * 0x100000001B3) & 0x7FFFFFFFFFFFFFFF
		for i in def_id.length():
			h = ((h ^ def_id.unicode_at(i)) * 0x100000001B3) & 0x7FFFFFFFFFFFFFFF
	if h == 0:
		h = 1
	return h

func _part_tile_centroid(cells: Array[Vector2i]) -> Vector2:
	if cells.is_empty():
		return Vector2.ZERO
	var sum := Vector2.ZERO
	for c: Vector2i in cells:
		sum += Vector2((float(c.x) + 0.5) * float(C.PART), (float(c.y) + 0.5) * float(C.PART))
	return sum / float(cells.size())

func _free_room_tile(t: Vector2i, room_id: int) -> bool:
	var idx := _idx(t)
	if idx < 0:
		return false
	if _tile_room[idx] != room_id:
		return false
	if _tile_door[idx] != 0:
		return false
	if _props_by_tile.has(t):
		return false
	if rooms.has(room_id) and ((rooms[room_id] as Dictionary)["fire"] as Dictionary).has(t):
		return false
	var tile_id := int(_tiles[idx])
	if tile_id == 0:
		return false
	if (_tile_flags[tile_id] & C.T_SOLID) != 0:
		return false
	if (_tile_flags[tile_id] & C.T_FLOOR) == 0:
		return false
	return true

func _touches_door(t: Vector2i) -> bool:
	for dv: Vector2i in DIRS:
		var nb := t + dv
		var idx := _idx(nb)
		if idx >= 0 and _tile_door[idx] != 0:
			return true
	return false

func _has_wall_neighbor(t: Vector2i) -> bool:
	for dv: Vector2i in DIRS:
		var nb := t + dv
		var idx := _idx(nb)
		if idx < 0:
			continue
		if _tile_door[idx] != 0:
			continue
		if _props_by_tile.has(nb):
			continue
		var nt := int(_tiles[idx])
		if nt == 0:
			continue
		if (_tile_flags[nt] & C.T_SOLID) != 0:
			return true
	return false

func _room_tile_free_for_walk(idx: int, room_id: int) -> bool:
	if idx < 0 or idx >= _tiles.size():
		return false
	if _tile_room[idx] != room_id:
		return false
	var tile_id := int(_tiles[idx])
	if tile_id == 0:
		return false
	return (_tile_flags[tile_id] & C.T_SOLID) == 0

## True when the current props keep all non-solid room tiles connected.
func _room_stays_connected(room_id: int) -> bool:
	var room: Dictionary = rooms[room_id]
	var tiles: Array = room["tiles"]
	var w := size.x
	var h := size.y
	var n := _tiles.size()
	if _visit_stamp.size() != n:
		_visit_stamp.resize(n)
		_visit_stamp.fill(0)
		_visit_gen = 0
	_visit_gen += 1
	if _visit_gen >= 2000000000:
		_visit_stamp.fill(0)
		_visit_gen = 1
	var gen := _visit_gen
	var total := 0
	var start_idx := -1
	for t_v: Variant in tiles:
		var t: Vector2i = t_v
		var idx := (t.y - origin.y) * w + (t.x - origin.x)
		if _room_tile_free_for_walk(idx, room_id):
			total += 1
			if start_idx < 0:
				start_idx = idx
	if total <= 1 or start_idx < 0:
		return true
	var stack: Array[int] = [start_idx]
	_visit_stamp[start_idx] = gen
	var seen_n := 1
	while not stack.is_empty():
		var cur: int = stack.pop_back()
		var lx := cur % w
		var ly := cur / w
		if lx > 0:
			var ni := cur - 1
			if _visit_stamp[ni] != gen and _room_tile_free_for_walk(ni, room_id):
				_visit_stamp[ni] = gen
				seen_n += 1
				if seen_n >= total:
					return true
				stack.append(ni)
		if lx < w - 1:
			var ni2 := cur + 1
			if _visit_stamp[ni2] != gen and _room_tile_free_for_walk(ni2, room_id):
				_visit_stamp[ni2] = gen
				seen_n += 1
				if seen_n >= total:
					return true
				stack.append(ni2)
		if ly > 0:
			var ni3 := cur - w
			if _visit_stamp[ni3] != gen and _room_tile_free_for_walk(ni3, room_id):
				_visit_stamp[ni3] = gen
				seen_n += 1
				if seen_n >= total:
					return true
				stack.append(ni3)
		if ly < h - 1:
			var ni4 := cur + w
			if _visit_stamp[ni4] != gen and _room_tile_free_for_walk(ni4, room_id):
				_visit_stamp[ni4] = gen
				seen_n += 1
				if seen_n >= total:
					return true
				stack.append(ni4)
	return seen_n >= total

## True when making `tile` solid would leave a door adjacent to `room_id` with no free room tile
## in front of any of its door tiles.
func _prop_would_block_door(tile: Vector2i, room_id: int) -> bool:
	for dv: Vector2i in DIRS:
		var dt: Vector2i = tile + dv
		var dr := _door_at_raw(dt)
		if dr == null:
			continue
		if dr.room_a != room_id and dr.room_b != room_id:
			continue
		var accessible := false
		for ot: Vector2i in dr.tiles:
			for dv2: Vector2i in DIRS:
				var nb: Vector2i = ot + dv2
				if nb == tile:
					continue
				var idx := _idx(nb)
				if idx < 0:
					continue
				if _tile_room[idx] != room_id:
					continue
				if _tile_door[idx] != 0:
					continue
				var nt := int(_tiles[idx])
				if nt == 0:
					continue
				if (_tile_flags[nt] & C.T_SOLID) != 0:
					continue
				if _props_by_tile.has(nb):
					continue
				accessible = true
				break
			if accessible:
				break
		if not accessible:
			return true
	return false

func _add_prop(t: Vector2i, kind: String, part_uid: int, service: String, room_id: int, avoid_door_adjacent: bool = true) -> bool:
	if not _free_room_tile(t, room_id):
		return false
	if avoid_door_adjacent and _touches_door(t):
		return false
	if _prop_count(room_id, kind) >= _prop_cap(kind, room_id):
		return false
	if _prop_would_block_door(t, room_id):
		return false
	var idx := _idx(t)
	var prev_tile := int(_tiles[idx])
	var new_tile := _id_crate if kind == "prop_crate" else _id_console
	_tiles[idx] = new_tile
	var prop := {"tile": t, "kind": kind, "part_uid": part_uid, "service": service, "room": room_id}
	props.append(prop)
	_props_by_tile[t] = prop
	var count_key := room_id * 32 + int(PROP_KIND_INDEX.get(kind, 0))
	if not _room_stays_connected(room_id):
		props.pop_back()
		_props_by_tile.erase(t)
		_tiles[idx] = prev_tile
		return false
	_prop_counts[count_key] = int(_prop_counts.get(count_key, 0)) + 1
	# Note: door accessibility was checked before placement via _prop_would_block_door().
	return true

func _prop_count(room_id: int, kind: String) -> int:
	var count_key := room_id * 32 + int(PROP_KIND_INDEX.get(kind, 0))
	return int(_prop_counts.get(count_key, 0))

func _prop_cap(kind: String, room_id: int) -> int:
	var cap := int(PROP_CAPS.get(kind, 4))
	var room_v: Variant = rooms.get(room_id, null)
	if room_v != null:
		var room: Dictionary = room_v
		var area: int = (room["tiles"] as Array).size()
		if area > 2048:
			cap = maxi(1, cap / 2)
	return cap

## Nearest unused candidate to `_cand_target` (deterministic tie-break by y then x), or (-1,-1).
func _nearest_unused_candidate(cands: Array[Vector2i], used: Dictionary) -> Vector2i:
	var best := Vector2i(-1, -1)
	var best_d := INF
	for t: Vector2i in cands:
		if used.has(t):
			continue
		var d := _tile_centre(t).distance_squared_to(_cand_target)
		if d < best_d - 0.0001:
			best_d = d
			best = t
		elif absf(d - best_d) <= 0.0001:
			if best.x < 0 or t.y < best.y or (t.y == best.y and t.x < best.x):
				best = t
	return best

func _wall_candidates(room_id: int, allow_door_adjacent: bool) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	var room_v: Variant = rooms.get(room_id, null)
	if room_v == null:
		return out
	var room: Dictionary = room_v
	for t_v: Variant in (room["tiles"] as Array):
		var t: Vector2i = t_v
		if not _free_room_tile(t, room_id):
			continue
		if not _has_wall_neighbor(t):
			continue
		if not allow_door_adjacent and _touches_door(t):
			continue
		out.append(t)
	return out

func _place_from_candidates(room_id: int, cands: Array[Vector2i], kind: String, part_uid: int, service: String, want: int, placed: int, avoid_door_adjacent: bool, used: Dictionary) -> int:
	while placed < want:
		var t := _nearest_unused_candidate(cands, used)
		if t.x < 0:
			break
		used[t] = true
		if _add_prop(t, kind, part_uid, service, room_id, avoid_door_adjacent):
			placed += 1
	return placed

func _place_wall_props_near_part(room_id: int, cells: Array[Vector2i], kind: String, part_uid: int, service: String, want: int) -> int:
	var placed := 0
	if want <= 0:
		return 0
	_cand_target = _part_tile_centroid(cells)
	var used: Dictionary = {}
	placed = _place_from_candidates(room_id, _wall_candidates(room_id, false), kind, part_uid, service, want, placed, true, used)
	if placed < want:
		placed = _place_from_candidates(room_id, _wall_candidates(room_id, true), kind, part_uid, service, want, placed, false, used)
	if placed < want:
		# Tiny rooms whose only floor tiles touch doors still get their prop.
		var room_v: Variant = rooms.get(room_id, null)
		if room_v != null:
			var room: Dictionary = room_v
			var all_free: Array[Vector2i] = []
			for t_v: Variant in (room["tiles"] as Array):
				var t2: Vector2i = t_v
				if _free_room_tile(t2, room_id):
					all_free.append(t2)
			placed = _place_from_candidates(room_id, all_free, kind, part_uid, service, want, placed, false, used)
	return placed

func _place_props(d: ShipDesign, uids: Array, part_types: Dictionary) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = _design_seed(d)
	var room_ids: Array = rooms.keys()
	room_ids.sort()
	for rid_v: Variant in room_ids:
		var rid: int = int(rid_v)
		var room: Dictionary = rooms[rid]
		var rtype: String = str(room["type"])
		var rparts: Array = room["parts"]
		var placed_any := false
		match rtype:
			"cockpit":
				placed_any = _place_cockpit_props(d, rid, rparts, part_types)
			"reactor":
				placed_any = _place_reactor_props(d, rid, rparts, part_types)
			"quarters":
				placed_any = _place_per_part_wall_prop(d, rid, rparts, part_types, "prop_bunk", "quarters")
			"medbay":
				placed_any = _place_per_part_wall_prop(d, rid, rparts, part_types, "prop_medbed", "medbay")
			"lab":
				placed_any = _place_per_part_wall_prop(d, rid, rparts, part_types, "prop_bench", "lab")
			"bar":
				placed_any = _place_per_part_wall_prop(d, rid, rparts, part_types, "prop_counter", "bar")
			"cargo":
				placed_any = _place_cargo_props(d, rid, rparts, part_types, rng)
			_:
				pass
		# Service terminals (any room that contains a part with a `service` id).
		for uid_v: Variant in rparts:
			var uid: int = int(uid_v)
			var p: Dictionary = d.parts[uid]
			var def: Dictionary = DB.parts.get(str(p.get("def", "")), {})
			var service := str(def.get("service", ""))
			if service == "":
				continue
			var rot := posmod(int(p.get("rot", 0)), 4)
			var sz: Vector2i = DB.part_size(str(p.get("def", "")), rot)
			var want := clampi(sz.x + sz.y - 2, 1, 3)
			var cells: Array[Vector2i] = d.part_cells(uid)
			if _place_wall_props_near_part(rid, cells, "prop_terminal", uid, service, want) > 0:
				placed_any = true
		if placed_any:
			pass
	# Internal turrets (solid parts adjacent to a room).
	for uid_v2: Variant in uids:
		var tuid: int = int(uid_v2)
		var tp: Dictionary = d.parts[uid_v2]
		var tdef: Dictionary = DB.parts.get(str(tp.get("def", "")), {})
		if float(tdef.get("interior_turret", 0.0)) <= 0.0:
			continue
		var tcell: Vector2i = tp.get("cell", Vector2i.ZERO)
		for s in 4:
			var ncell: Vector2i = tcell + DIRS[s]
			var nuid: int = d.part_at(ncell)
			if nuid == 0:
				continue
			if str(part_types.get(nuid, "solid")) == "solid":
				continue
			var nrid: int = int(part_room.get(nuid, -1))
			if nrid < 0 or not rooms.has(nrid):
				continue
			if _prop_count(nrid, "prop_turret") >= _prop_cap("prop_turret", nrid):
				break
			var cands: Array[Vector2i] = _inner_edge_tiles(ncell, (s + 2) & 3)
			var done := false
			for ct: Vector2i in cands:
				if _add_prop(ct, "prop_turret", tuid, "", nrid, false):
					done = true
					break
			if done:
				break

func _place_cockpit_props(d: ShipDesign, rid: int, rparts: Array, part_types: Dictionary) -> bool:
	for uid_v: Variant in rparts:
		var uid: int = int(uid_v)
		if str(part_types.get(uid, "")) != "cockpit":
			continue
		if _prop_count(rid, "prop_helm") >= _prop_cap("prop_helm", rid):
			break
		var p: Dictionary = d.parts[uid]
		var rot := posmod(int(p.get("rot", 0)), 4)
		var cells: Array[Vector2i] = d.part_cells(uid)
		for cell: Vector2i in cells:
			# Front-most cells: those with no own-part cell in front.
			if d.part_at(cell + DIRS[rot]) == uid:
				continue
			var cands: Array[Vector2i] = _inner_edge_tiles(cell, rot)
			for ct: Vector2i in cands:
				if _add_prop(ct, "prop_helm", uid, "", rid, false):
					return true
		return true
	return false

func _place_reactor_props(d: ShipDesign, rid: int, rparts: Array, part_types: Dictionary) -> bool:
	for uid_v: Variant in rparts:
		var uid: int = int(uid_v)
		if str(part_types.get(uid, "")) != "reactor":
			continue
		if _prop_count(rid, "prop_core") >= _prop_cap("prop_core", rid):
			break
		var cells: Array[Vector2i] = d.part_cells(uid)
		_cand_target = _part_tile_centroid(cells)
		var room: Dictionary = rooms[rid]
		var all_cands: Array[Vector2i] = []
		for t_v: Variant in (room["tiles"] as Array):
			var t: Vector2i = t_v
			if _free_room_tile(t, rid) and not _touches_door(t):
				all_cands.append(t)
		if all_cands.is_empty():
			for t_v2: Variant in (room["tiles"] as Array):
				var t2: Vector2i = t_v2
				if _free_room_tile(t2, rid):
					all_cands.append(t2)
		var used: Dictionary = {}
		while true:
			var ct := _nearest_unused_candidate(all_cands, used)
			if ct.x < 0:
				break
			used[ct] = true
			if _add_prop(ct, "prop_core", uid, "", rid, false):
				return true
		return false
	return false

func _place_per_part_wall_prop(d: ShipDesign, rid: int, rparts: Array, part_types: Dictionary, kind: String, want_type: String) -> bool:
	var placed := false
	for uid_v: Variant in rparts:
		var uid: int = int(uid_v)
		if str(part_types.get(uid, "")) != want_type:
			continue
		if _prop_count(rid, kind) >= _prop_cap(kind, rid):
			break
		var cells: Array[Vector2i] = d.part_cells(uid)
		if _place_wall_props_near_part(rid, cells, kind, uid, "", 1) > 0:
			placed = true
		elif _prop_count(rid, kind) >= _prop_cap(kind, rid):
			break
	return placed

func _place_cargo_props(d: ShipDesign, rid: int, rparts: Array, part_types: Dictionary, rng: RandomNumberGenerator) -> bool:
	var cargo_cells := 0
	for uid_v: Variant in rparts:
		var uid: int = int(uid_v)
		if str(part_types.get(uid, "")) != "cargo":
			continue
		cargo_cells += d.part_cells(uid).size()
	if cargo_cells <= 0:
		return false
	var want := clampi(1 + cargo_cells / 2, 1, _prop_cap("prop_crate", rid))
	var cands: Array[Vector2i] = []
	var any_cands: Array[Vector2i] = []
	var room: Dictionary = rooms[rid]
	for t_v: Variant in (room["tiles"] as Array):
		var t: Vector2i = t_v
		if not _free_room_tile(t, rid):
			continue
		any_cands.append(t)
		if _touches_door(t):
			continue
		cands.append(t)
	if cands.is_empty():
		cands = any_cands
	if cands.is_empty():
		return false
	var placed := 0
	var attempts := 0
	var max_attempts := want * 8 + 8
	var used: Dictionary = {}
	while placed < want and attempts < max_attempts and used.size() < cands.size():
		attempts += 1
		var pick := rng.randi_range(0, cands.size() - 1)
		if used.has(pick):
			continue
		var t2: Vector2i = cands[pick]
		used[pick] = true
		var owner_uid := int(_tile_uid[_idx(t2)])
		if _add_prop(t2, "prop_crate", owner_uid, "", rid, false):
			placed += 1
	return placed > 0

# =============================================================================================
# Public queries
# =============================================================================================

func get_tile(t: Vector2i) -> int:
	_ensure_fresh()
	var idx := _idx(t)
	if idx < 0:
		return 0
	return int(_tiles[idx])

func tile_room_id(t: Vector2i) -> int:
	var idx := _idx(t)
	if idx < 0:
		return -1
	return int(_tile_room[idx])

## Raw tile id without a freshness rebuild (for the renderer after binding a revision).
func tile_id_raw(t: Vector2i) -> int:
	var idx := _idx(t)
	if idx < 0:
		return 0
	return int(_tiles[idx])

## Raw owning part uid without a freshness rebuild.
func tile_owner_raw(t: Vector2i) -> int:
	var idx := _idx(t)
	if idx < 0:
		return 0
	return int(_tile_uid[idx])

func prop_kind_at(t: Vector2i) -> String:
	if _props_by_tile.has(t):
		var p: Dictionary = _props_by_tile[t]
		return str(p["kind"])
	return ""

func _is_solid_raw(t: Vector2i) -> bool:
	var idx := _idx(t)
	if idx < 0:
		return false
	var tile_id := int(_tiles[idx])
	if tile_id == 0:
		return false
	var did := _tile_door[idx]
	if did != 0:
		var dr_v: Variant = _door_by_id.get(did, null)
		if dr_v is Door:
			var dr: Door = dr_v
			return not (dr.open or dr.broken)
		return true
	return (_tile_flags[tile_id] & C.T_SOLID) != 0

func is_solid(t: Vector2i) -> bool:
	_ensure_fresh()
	return _is_solid_raw(t)

func _blocks_sight_raw(t: Vector2i) -> bool:
	var idx := _idx(t)
	if idx < 0:
		return false
	var tile_id := int(_tiles[idx])
	if tile_id == 0:
		return false
	var did := _tile_door[idx]
	if did != 0:
		var dr_v: Variant = _door_by_id.get(did, null)
		if dr_v is Door:
			var dr: Door = dr_v
			return not (dr.open or dr.broken)
		return true
	var flags := _tile_flags[tile_id]
	if (flags & C.T_GLASS) != 0:
		return false
	return (flags & (C.T_SOLID | C.T_VISION | C.T_DOOR)) != 0

func blocks_sight(t: Vector2i) -> bool:
	_ensure_fresh()
	return _blocks_sight_raw(t)

func _is_walkable_raw(t: Vector2i) -> bool:
	var idx := _idx(t)
	if idx < 0:
		return false
	var tile_id := int(_tiles[idx])
	if tile_id == 0:
		return false
	if _is_solid_raw(t):
		return false
	return (_tile_flags[tile_id] & C.T_FLOOR) != 0

func is_walkable(t: Vector2i) -> bool:
	_ensure_fresh()
	return _is_walkable_raw(t)

func room_at(local_pos: Vector2) -> int:
	_ensure_fresh()
	var t := _tile_of(local_pos)
	var idx := _idx(t)
	if idx < 0:
		return -1
	if _tile_door[idx] != 0:
		return -1
	if int(_tiles[idx]) == 0:
		return -1
	return int(_tile_room[idx])

func part_at_local(local_pos: Vector2) -> int:
	_ensure_fresh()
	var idx := _idx(_tile_of(local_pos))
	if idx < 0:
		return 0
	return int(_tile_uid[idx])

func _door_at_raw(t: Vector2i) -> Door:
	var idx := _idx(t)
	if idx < 0:
		return null
	var did := _tile_door[idx]
	if did == 0:
		return null
	var dr_v: Variant = _door_by_id.get(did, null)
	if dr_v is Door:
		return dr_v as Door
	return null

func door_at_tile(t: Vector2i) -> Door:
	_ensure_fresh()
	return _door_at_raw(t)

func _dist_point_to_rect(p: Vector2, r: Rect2) -> float:
	var cx := clampf(p.x, r.position.x, r.position.x + r.size.x)
	var cy := clampf(p.y, r.position.y, r.position.y + r.size.y)
	return Vector2(cx, cy).distance_to(p)

func door_near(local_pos: Vector2, radius: float) -> Door:
	_ensure_fresh()
	var best: Door = null
	var best_d := INF
	for dr: Door in doors:
		var d := _dist_point_to_rect(local_pos, _door_rect(dr))
		if d <= radius and d < best_d:
			best_d = d
			best = dr
	return best

func _door_rect(dr: Door) -> Rect2:
	if dr.tiles.is_empty():
		return Rect2(dr.pos, Vector2.ZERO)
	var min_x := 1 << 30
	var min_y := 1 << 30
	var max_x := -(1 << 30)
	var max_y := -(1 << 30)
	for t: Vector2i in dr.tiles:
		min_x = mini(min_x, t.x)
		min_y = mini(min_y, t.y)
		max_x = maxi(max_x, t.x)
		max_y = maxi(max_y, t.y)
	return Rect2(float(min_x) * float(C.ITILE), float(min_y) * float(C.ITILE), float(max_x - min_x + 1) * float(C.ITILE), float(max_y - min_y + 1) * float(C.ITILE))

func prop_near(local_pos: Vector2, radius: float) -> Dictionary:
	_ensure_fresh()
	var best: Dictionary = {}
	var best_d := INF
	for p_v: Variant in props:
		var p: Dictionary = p_v
		var t: Vector2i = p["tile"]
		var r := Rect2(float(t.x) * float(C.ITILE), float(t.y) * float(C.ITILE), float(C.ITILE), float(C.ITILE))
		var d := _dist_point_to_rect(local_pos, r)
		if d <= radius and d < best_d:
			best_d = d
			best = p
	return best

func pressure_at(local_pos: Vector2) -> float:
	_ensure_fresh()
	var t := _tile_of(local_pos)
	var idx := _idx(t)
	if idx < 0:
		return 0.0
	if int(_tiles[idx]) == 0:
		return 0.0
	var rid := int(_tile_room[idx])
	if rid >= 0 and rooms.has(rid):
		return float((rooms[rid] as Dictionary)["pressure"])
	var dr := _door_at_raw(t)
	if dr != null:
		if dr.room_a >= 0 and rooms.has(dr.room_a):
			return float((rooms[dr.room_a] as Dictionary)["pressure"])
		if dr.room_b >= 0 and rooms.has(dr.room_b):
			return float((rooms[dr.room_b] as Dictionary)["pressure"])
	return 0.0

func random_point_in_room(room_id: int, rng: RandomNumberGenerator) -> Vector2:
	_ensure_fresh()
	if not rooms.has(room_id):
		return Vector2.ZERO
	var room: Dictionary = rooms[room_id]
	var tiles: Array = room["tiles"]
	var count := tiles.size()
	if count <= 0:
		return room["center"]
	for attempt in 32:
		var t: Vector2i = tiles[rng.randi_range(0, count - 1)]
		if not _is_solid_raw(t) and _door_at_raw(t) == null:
			return _tile_centre(t)
	for t_v: Variant in tiles:
		var t2: Vector2i = t_v
		if not _is_solid_raw(t2) and _door_at_raw(t2) == null:
			return _tile_centre(t2)
	return room["center"]

# =============================================================================================
# Doors
# =============================================================================================

func _is_vessel_docked() -> bool:
	if vessel == null or not is_instance_valid(vessel):
		return false
	if vessel.docked_to != null:
		return true
	if not vessel._docked_targets.is_empty():
		return true
	return false

## True when `dr` is a built-in exterior dock door opened for an active clamp link (tracked in
## `_dynamic_docks` by `open_dock_door`). Dynamic cut dock doors are handled separately.
func _is_linked_dock_door(dr: Door) -> bool:
	for key_v: Variant in _dynamic_docks.keys():
		if bool(_dynamic_cut.get(key_v, false)):
			continue
		var dv: Variant = _dynamic_docks.get(key_v, null)
		if dv == dr:
			return true
	return false

func _recount_doors() -> void:
	_open_auto_count = 0
	_open_gated_count = 0
	for dr: Door in doors:
		if dr.open and not dr.broken:
			if dr.kind == "door":
				_open_auto_count += 1
			elif not dr.dynamic:
				_open_gated_count += 1

func _emit_door_noise(dr: Door, radius: float, kind: String) -> void:
	var v: Vessel = vessel if (vessel != null and is_instance_valid(vessel)) else null
	Ev.emit("noise", {"vessel": v, "pos": dr.pos, "radius": radius, "kind": kind, "source": null})

func _set_open_state(dr: Door, open: bool, silent: bool = false) -> void:
	if dr.open == open:
		return
	dr.open = open
	if not dr.broken:
		if dr.kind == "door":
			_open_auto_count = maxi(0, _open_auto_count + (1 if open else -1))
		elif not dr.dynamic:
			_open_gated_count = maxi(0, _open_gated_count + (1 if open else -1))
	if not silent:
		_emit_door_noise(dr, DOOR_NOISE_RADIUS, "door")
	_update_grid_tiles_for_door(dr)
	_notify_door_dirty(dr)

func _force_open_door(dr: Door, silent: bool = false) -> void:
	if dr.open:
		return
	dr.open = true
	if dr.broken:
		pass
	elif dr.kind == "door":
		_open_auto_count += 1
	elif not dr.dynamic:
		_open_gated_count += 1
	if not silent:
		_emit_door_noise(dr, DOOR_NOISE_RADIUS, "door")
	_update_grid_tiles_for_door(dr)
	_notify_door_dirty(dr)

func _force_close_door(dr: Door, silent: bool = false) -> void:
	if not dr.open:
		return
	if dr.broken:
		return
	dr.open = false
	if dr.kind == "door":
		_open_auto_count = maxi(0, _open_auto_count - 1)
	elif not dr.dynamic:
		_open_gated_count = maxi(0, _open_gated_count - 1)
	if not silent:
		_emit_door_noise(dr, DOOR_NOISE_RADIUS, "door")
	_update_grid_tiles_for_door(dr)
	_notify_door_dirty(dr)

func set_door_open(d: Door, open: bool) -> void:
	_ensure_fresh()
	if d == null or not doors.has(d):
		return
	if d.broken:
		if not d.open:
			_force_open_door(d, true)
		return
	if open:
		if d.locked:
			return
		if d.kind == "hatch" and not hatches_enabled:
			return
		if d.kind == "dock" and not d.dynamic and not _is_vessel_docked():
			return
		_force_open_door(d)
		if d.kind == "door" or d.kind == "hatch":
			_auto_timers[d.id] = AUTO_CLOSE_DELAY
	else:
		_auto_timers.erase(d.id)
		_force_close_door(d)

func set_door_locked(d: Door, locked: bool) -> void:
	_ensure_fresh()
	if d == null or not doors.has(d):
		return
	if d.locked == locked:
		return
	d.locked = locked
	if locked:
		_auto_timers.erase(d.id)
		if d.open and not d.broken:
			_force_close_door(d)
	_update_grid_tiles_for_door(d)
	_notify_door_dirty(d)

func damage_door(d: Door, amount: float) -> bool:
	_ensure_fresh()
	if d == null or not doors.has(d) or d.broken:
		return false
	if amount <= 0.0:
		return false
	d.hp = maxf(0.0, d.hp - amount)
	if d.hp > 0.0:
		_notify_door_dirty(d)
		return false
	d.broken = true
	d.locked = false
	_auto_timers.erase(d.id)
	if not d.open:
		d.open = true
	else:
		d.open = true
	_recount_doors()
	_update_grid_tiles_for_door(d)
	_notify_door_dirty(d)
	_emit_door_noise(d, DOOR_BREAK_NOISE_RADIUS, "door_break")
	return true

func _find_exterior_door_at(cell: Vector2i, side: int) -> Door:
	var mids := _side_middle_tiles(cell, side)
	var dr := _door_at_raw(mids[0])
	if dr == null:
		dr = _door_at_raw(mids[1])
	if dr == null:
		return null
	if dr.room_b >= 0 and dr.room_a >= 0:
		return null
	if dr.kind != "hatch" and dr.kind != "dock":
		return null
	# Both middle tiles must belong to this doorway.
	var has0 := false
	var has1 := false
	for t: Vector2i in dr.tiles:
		if t == mids[0]:
			has0 = true
		elif t == mids[1]:
			has1 = true
	return dr if (has0 and has1) else null

func _dock_key(cell: Vector2i, side: int) -> Vector3i:
	return Vector3i(cell.x, cell.y, side)

func _reuse_existing_exterior_door(cell: Vector2i, side: int, key: Vector3i, old_door: Door) -> Door:
	var dr := _find_exterior_door_at(cell, side)
	if dr == null:
		return null
	if old_door != null:
		dr.open = old_door.open
		dr.locked = old_door.locked
		dr.broken = old_door.broken
		dr.hp = old_door.hp
	_dynamic_docks[key] = dr
	_dynamic_cut[key] = false
	_recount_doors()
	return dr

## Cut a dock tube door into the exterior wall of `cell` on `side`. When `old_door` is given the door
## is being re-applied after a rebuild and inherits its previous state; otherwise `open_now` decides.
func _create_dock_door(cell: Vector2i, side: int, open_now: bool, old_door: Door) -> Door:
	if side < 0 or side > 3:
		return null
	if _cell_walkable_index(cell) < 0:
		return null
	if not _dock_side_is_exterior(cell, side):
		return null
	var mids := _side_middle_tiles(cell, side)
	var dt: Array[Vector2i] = [mids[0], mids[1]]
	for t: Vector2i in dt:
		var idx := _idx(t)
		if idx >= 0:
			_tiles[idx] = _id_dock
	var dr := _make_door("dock", dt, side == 1 or side == 3)
	dr.dynamic = true
	# Door rooms: the interior room is the cell's room.
	var inward_room := -1
	var tx0 := cell.x * C.IPART
	var ty0 := cell.y * C.IPART
	match side:
		0:
			inward_room = _room_of_tile(Vector2i(tx0 + 2, ty0 + 1))
		1:
			inward_room = _room_of_tile(Vector2i(tx0 + 1, ty0 + 2))
		2:
			inward_room = _room_of_tile(Vector2i(tx0 + 1, ty0 + 1))
		_:
			inward_room = _room_of_tile(Vector2i(tx0 + 1, ty0 + 1))
	dr.room_a = inward_room
	dr.room_b = -1
	dr.open = false
	dr.locked = false
	dr.broken = false
	dr.hp = DOOR_HP
	if old_door != null:
		dr.open = old_door.open
		dr.locked = old_door.locked
		dr.broken = old_door.broken
		dr.hp = old_door.hp
	else:
		dr.open = open_now
	_recount_doors()
	_notify_door_dirty(dr)
	if old_door == null and open_now:
		_emit_door_noise(dr, DOOR_NOISE_RADIUS, "door")
	return dr

func _cell_walkable_index(cell: Vector2i) -> int:
	if vessel == null or not is_instance_valid(vessel) or vessel.design == null:
		return -1
	var uid: int = vessel.design.part_at(cell)
	if uid == 0:
		return -1
	var pr := int(part_room.get(uid, -1))
	return 1 if pr >= 0 else -1

func _dock_side_is_exterior(cell: Vector2i, side: int) -> bool:
	if vessel == null or not is_instance_valid(vessel) or vessel.design == null:
		return false
	var nb: Vector2i = cell + DIRS[side]
	return vessel.design.part_at(nb) == 0

## Cut (or reuse) a dock door in the exterior wall of part cell `cell` on `side` (0..3) and open it.
func open_dock_door(cell: Vector2i, side: int) -> Door:
	_ensure_fresh()
	if side < 0 or side > 3:
		return null
	if _cell_walkable_index(cell) < 0:
		return null
	if not _dock_side_is_exterior(cell, side):
		return null
	var key := _dock_key(cell, side)
	if _dynamic_docks.has(key):
		var existing_v: Variant = _dynamic_docks[key]
		if existing_v is Door:
			var existing: Door = existing_v
			if doors.has(existing):
				_force_open_door(existing)
				return existing
	var builtin := _find_exterior_door_at(cell, side)
	if builtin != null:
		_dynamic_docks[key] = builtin
		_dynamic_cut[key] = false
		_force_open_door(builtin)
		return builtin
	var dr := _create_dock_door(cell, side, true, null)
	if dr != null:
		_dynamic_docks[key] = dr
		_dynamic_cut[key] = true
		_notify_tiles_dirty(dr.tiles)
	return dr

func close_dock_doors() -> void:
	_ensure_fresh()
	var keys: Array = _dynamic_docks.keys()
	for key_v: Variant in keys:
		var dr_v: Variant = _dynamic_docks.get(key_v, null)
		if not (dr_v is Door):
			continue
		var dr: Door = dr_v
		var cut := bool(_dynamic_cut.get(key_v, false))
		if cut:
			if not doors.has(dr):
				continue
			for t: Vector2i in dr.tiles:
				var idx := _idx(t)
				if idx >= 0:
					_tiles[idx] = _id_wall
					_tile_door[idx] = 0
			_door_by_id.erase(dr.id)
			doors.erase(dr)
			_auto_timers.erase(dr.id)
			_recount_doors()
			_notify_tiles_dirty(dr.tiles)
		else:
			if doors.has(dr):
				_force_close_door(dr)
	_dynamic_docks.clear()
	_dynamic_cut.clear()
	_recount_doors()
	_notify_full_dirty()

func _occupant_pos(obj: Object) -> Vector2:
	var v: Variant = obj.get("interior_pos")
	if v is Vector2:
		return v as Vector2
	return Vector2.ZERO

func _prune_occupants() -> void:
	var i := occupants.size() - 1
	while i >= 0:
		var o: Variant = occupants[i]
		if not is_instance_valid(o):
			occupants.remove_at(i)
		i -= 1

func _occupant_near_door(dr: Door, radius: float) -> bool:
	var r2 := radius * radius
	for o_v: Variant in occupants:
		if not is_instance_valid(o_v):
			continue
		var obj: Object = o_v as Object
		if obj == null:
			continue
		var p := _occupant_pos(obj)
		if dr.pos.distance_squared_to(p) <= r2:
			return true
	return false

func _update_doors(delta: float) -> void:
	for dr: Door in doors:
		if dr.broken:
			if not dr.open:
				_force_open_door(dr, true)
			continue
		if dr.kind == "door":
			if dr.locked:
				_auto_timers.erase(dr.id)
				continue
			var near := _occupant_near_door(dr, AUTO_OPEN_RADIUS)
			if near:
				_auto_timers[dr.id] = AUTO_CLOSE_DELAY
				if not dr.open:
					_force_open_door(dr)
			elif _auto_timers.has(dr.id):
				var t := float(_auto_timers[dr.id]) - delta
				if t <= 0.0001:
					_auto_timers.erase(dr.id)
					if dr.open:
						_force_close_door(dr)
				else:
					_auto_timers[dr.id] = t
			elif dr.open:
				# Opened without a timer (e.g. restored state): schedule a close.
				_auto_timers[dr.id] = AUTO_CLOSE_DELAY
		elif dr.kind == "hatch":
			if not hatches_enabled:
				_auto_timers.erase(dr.id)
				if dr.open:
					_force_close_door(dr)
				continue
			if dr.locked:
				_auto_timers.erase(dr.id)
				continue
			var near2 := _occupant_near_door(dr, AUTO_OPEN_RADIUS)
			if near2:
				_auto_timers[dr.id] = AUTO_CLOSE_DELAY
				if not dr.open:
					_force_open_door(dr)
			elif _auto_timers.has(dr.id):
				var t2 := float(_auto_timers[dr.id]) - delta
				if t2 <= 0.0001:
					_auto_timers.erase(dr.id)
					if dr.open:
						_force_close_door(dr)
				else:
					_auto_timers[dr.id] = t2
			elif dr.open:
				_auto_timers[dr.id] = AUTO_CLOSE_DELAY
		else:
			# Built-in dock door from a clamp/airlock facing; only open while docked.
			if dr.dynamic:
				continue
			if not _is_vessel_docked():
				_auto_timers.erase(dr.id)
				if dr.open:
					_force_close_door(dr)
				continue
			# A dock door that belongs to an active clamp link stays open for as long as the pair
			# is docked: the player (or crew) may be on the other side of the tube, so it must
			# never auto-close and strand them outside the door they just walked through.
			if _is_linked_dock_door(dr):
				_auto_timers.erase(dr.id)
				if not dr.open:
					_force_open_door(dr, true)
				continue
			if dr.locked:
				continue
			var near3 := _occupant_near_door(dr, AUTO_OPEN_RADIUS)
			if near3:
				_auto_timers[dr.id] = AUTO_CLOSE_DELAY
				if not dr.open:
					_force_open_door(dr)
			elif _auto_timers.has(dr.id):
				var t3 := float(_auto_timers[dr.id]) - delta
				if t3 <= 0.0001:
					_auto_timers.erase(dr.id)
					if dr.open:
						_force_close_door(dr)
				else:
					_auto_timers[dr.id] = t3
			elif dr.open:
				_auto_timers[dr.id] = AUTO_CLOSE_DELAY

# =============================================================================================
# Atmosphere: breaches, pressure, fire, smoke
# =============================================================================================

func _sync_room_effects_flag() -> void:
	var active := false
	for rid_v: Variant in rooms:
		var room: Dictionary = rooms[rid_v]
		if bool(room["breached"]) or not (room["fire"] as Dictionary).is_empty() or float(room["smoke"]) > 0.0 or float(room["pressure"]) < 0.9999 or _sealing.has(rid_v):
			active = true
			break
	_room_effects_active = active

func _evacuate_door(dr: Door, room_id: int) -> bool:
	## Moves living occupants standing inside this door's tiles to the nearest walkable tile of
	## `room_id`, so the door can close without sealing anyone inside a solid tile. Returns false
	## when someone could not be moved (the caller then leaves the door open).
	if occupants.is_empty():
		return true
	_prune_occupants()
	var door_tiles: Dictionary = {}
	for t: Vector2i in dr.tiles:
		door_tiles[t] = true
	var room_tiles: Array = rooms[room_id]["tiles"] if rooms.has(room_id) else []
	var clear := true
	for o_v: Variant in occupants:
		if not is_instance_valid(o_v):
			continue
		var obj: Object = o_v as Object
		if obj == null:
			continue
		var p := _occupant_pos(obj)
		if not door_tiles.has(_tile_of(p)):
			continue
		var best := Vector2.INF
		var best_d := INF
		for tv: Variant in room_tiles:
			var ct: Vector2i = tv
			if door_tiles.has(ct) or _props_by_tile.has(ct) or not is_walkable(ct):
				continue
			var c := _tile_centre(ct)
			var d := c.distance_squared_to(p)
			if d < best_d:
				best_d = d
				best = c
		if best == Vector2.INF:
			clear = false
			continue
		obj.set("interior_pos", best)
		if obj is Node2D:
			(obj as Node2D).position = best
		obj.set("vel", Vector2.ZERO)
		if obj.has_method("queue_redraw"):
			obj.call("queue_redraw")
	return clear

func breach_room(room_id: int, local_pos: Vector2) -> void:
	_ensure_fresh()
	if not rooms.has(room_id):
		return
	var room: Dictionary = rooms[room_id]
	room["breached"] = true
	room["breach_pos"] = local_pos
	_sealing.erase(room_id)
	for dr: Door in doors:
		if dr.room_a != room_id and dr.room_b != room_id:
			continue
		if dr.broken:
			continue
		_auto_timers.erase(dr.id)
		# Never slam a blast door on somebody standing in the doorway: move them into the room
		# first, and if that is impossible (no room floor at all) leave the door open.
		if not _evacuate_door(dr, room_id):
			continue
		if dr.open:
			_force_close_door(dr)
		# Only doors the breach itself locks are remembered as breach locks; a door that was
		# already locked before the breach stays locked when the breach is sealed.
		if not dr.locked:
			dr.locked = true
			dr.breach_locked = true
			_update_grid_tiles_for_door(dr)
		_notify_door_dirty(dr)
	_room_effects_active = true
	_notify_room_dirty(room_id)

func seal_breach(room_id: int) -> void:
	_ensure_fresh()
	if not rooms.has(room_id):
		return
	var room: Dictionary = rooms[room_id]
	room["breached"] = false
	for dr: Door in doors:
		if dr.room_a != room_id and dr.room_b != room_id:
			continue
		if dr.locked and not dr.broken and dr.breach_locked:
			dr.locked = false
			dr.breach_locked = false
			_update_grid_tiles_for_door(dr)
			_notify_door_dirty(dr)
	var p := float(room["pressure"])
	if p < 1.0:
		_sealing[room_id] = (1.0 - p) / SEAL_TIME
		_room_effects_active = true
	else:
		_sealing.erase(room_id)
	_notify_room_dirty(room_id)

func _valid_fire_tile(room_id: int, local_pos: Vector2) -> Vector2i:
	var t := _tile_of(local_pos)
	if _is_fire_floor_tile(room_id, t):
		return t
	# Nearest free floor tile of the room (deterministic tie-break by y then x).
	var best := Vector2i(2147483647, 2147483647)
	var best_d := INF
	var room: Dictionary = rooms.get(room_id, {})
	if room.is_empty():
		return best
	for t_v: Variant in (room["tiles"] as Array):
		var ct: Vector2i = t_v
		if not _is_fire_floor_tile(room_id, ct):
			continue
		var d := _tile_centre(ct).distance_squared_to(local_pos)
		if d < best_d - 0.0001 or (absf(d - best_d) <= 0.0001 and (ct.y < best.y or (ct.y == best.y and ct.x < best.x))):
			best_d = d
			best = ct
	return best

func _is_fire_floor_tile(room_id: int, t: Vector2i) -> bool:
	var idx := _idx(t)
	if idx < 0 or _tile_room[idx] != room_id:
		return false
	if _tile_door[idx] != 0:
		return false
	var tile_id := int(_tiles[idx])
	if tile_id == 0:
		return false
	if (_tile_flags[tile_id] & C.T_FLOOR) == 0:
		return false
	if (_tile_flags[tile_id] & C.T_SOLID) != 0:
		return false
	return true

func ignite(room_id: int, local_pos: Vector2) -> void:
	_ensure_fresh()
	if not rooms.has(room_id):
		return
	var t := _valid_fire_tile(room_id, local_pos)
	if t.x == 2147483647:
		return
	var room: Dictionary = rooms[room_id]
	var fire: Dictionary = room["fire"]
	if not fire.has(t) and fire.size() >= FIRE_MAX_TILES:
		return
	fire[t] = maxf(float(fire.get(t, 0.0)), FIRE_DURATION)
	_room_effects_active = true
	_notify_room_dirty(room_id)

func add_smoke(room_id: int, seconds: float) -> void:
	_ensure_fresh()
	if not rooms.has(room_id) or seconds <= 0.0:
		return
	var room: Dictionary = rooms[room_id]
	room["smoke"] = maxf(float(room["smoke"]), seconds)
	_room_effects_active = true
	_notify_room_dirty(room_id)

func set_room_lit(room_id: int, lit: bool) -> void:
	_ensure_fresh()
	if not rooms.has(room_id):
		return
	var room: Dictionary = rooms[room_id]
	if bool(room["lit"]) == lit:
		return
	room["lit"] = lit
	_notify_room_dirty(room_id)

func sync_seen() -> void:
	if visible_rooms.is_empty():
		return
	for rid_v: Variant in visible_rooms:
		if not bool(visible_rooms[rid_v]):
			continue
		var rid: int = int(rid_v)
		if not rooms.has(rid):
			continue
		var room: Dictionary = rooms[rid]
		if not bool(room["seen"]):
			room["seen"] = true
			_notify_room_dirty(rid)

func _update_rooms(delta: float) -> void:
	var any_left := false
	for rid_v: Variant in rooms:
		var rid: int = int(rid_v)
		var room: Dictionary = rooms[rid]
		var pressure := float(room["pressure"])
		var breached := bool(room["breached"])
		var changed := false
		if breached:
			if pressure > 0.0:
				pressure = maxf(0.0, pressure - BREACH_DRAIN_RATE * delta)
				room["pressure"] = pressure
			_sealing.erase(rid)
		elif _sealing.has(rid):
			pressure = minf(1.0, pressure + float(_sealing[rid]) * delta)
			room["pressure"] = pressure
			if pressure >= 1.0:
				_sealing.erase(rid)
		# Fire.
		var fire: Dictionary = room["fire"]
		if not fire.is_empty():
			if pressure < FIRE_MIN_PRESSURE:
				fire.clear()
				changed = true
			else:
				var count := fire.size()
				pressure = maxf(0.0, pressure - FIRE_PRESSURE_DROP * float(count) * delta)
				room["pressure"] = pressure
				var burning: Array[Vector2i] = []
				for tile_v: Variant in fire.keys():
					var ft: Vector2i = tile_v
					burning.append(ft)
				for bt: Vector2i in burning:
					if not fire.has(bt):
						continue
					var left := float(fire[bt]) - delta
					if left <= 0.0001:
						fire.erase(bt)
						changed = true
					else:
						fire[bt] = left
				if pressure < FIRE_MIN_PRESSURE:
					if not fire.is_empty():
						fire.clear()
						changed = true
				elif fire.size() < FIRE_MAX_TILES and not fire.is_empty():
					# Spread: each burning tile tries once per tick with probability FIRE_SPREAD_PER_SEC * delta.
					var spread_tiles: Array[Vector2i] = []
					for tile_v2: Variant in fire.keys():
						var stile: Vector2i = tile_v2
						spread_tiles.append(stile)
					for st: Vector2i in spread_tiles:
						if fire.size() >= FIRE_MAX_TILES:
							break
						if _rng.randf() < FIRE_SPREAD_PER_SEC * delta:
							var nbrs: Array[Vector2i] = []
							for dv: Vector2i in DIRS:
								var nt: Vector2i = st + dv
								if _is_fire_floor_tile(rid, nt) and not fire.has(nt):
									nbrs.append(nt)
							if not nbrs.is_empty():
								var pick: Vector2i = nbrs[_rng.randi_range(0, nbrs.size() - 1)]
								fire[pick] = FIRE_DURATION
								changed = true
				if fire.is_empty():
					changed = true
		# Smoke.
		var smoke := float(room["smoke"])
		if smoke > 0.0:
			smoke = smoke - delta
			if smoke <= 0.0001:
				smoke = 0.0
				changed = true
			room["smoke"] = smoke
		if changed:
			_notify_room_dirty(rid)
		if breached or not fire.is_empty() or smoke > 0.0 or _sealing.has(rid) or float(room["pressure"]) < 0.9999:
			any_left = true
	if not any_left:
		_room_effects_active = false

func update(delta: float) -> void:
	_ensure_fresh()
	sync_seen()
	if _tiles.is_empty():
		return
	if not occupants.is_empty():
		_prune_occupants()
	var has_occ := not occupants.is_empty()
	var need_doors := has_occ or not _auto_timers.is_empty() or _open_auto_count > 0 or _open_gated_count > 0
	if need_doors:
		_update_doors(delta)
	if _room_effects_active:
		_update_rooms(delta)

# =============================================================================================
# Events: outside damage -> breaches, part destruction -> holes + occupant_lost
# =============================================================================================

## Deterministic 0..1 roll for the 25 % outside-breach chance, seeded only by the part uid.
static func breach_roll(uid: int) -> float:
	var r := RandomNumberGenerator.new()
	r.seed = (uid * 2654435761 + 97531) & 0x7FFFFFFFFFFFFFFF
	return r.randf()

func _on_part_damaged(data: Dictionary) -> void:
	handle_external_damage(data)

## Handles one "part_damaged" event (also called by Vessel when it lazily builds the interior on the
## first hit that could breach a room).
func handle_external_damage(data: Dictionary) -> void:
	if vessel == null or not is_instance_valid(vessel):
		return
	if data.get("vessel") != vessel:
		return
	_ensure_fresh()
	var uid := int(data.get("uid", 0))
	if uid <= 0 or not part_room.has(uid):
		return
	if _breach_decided.has(uid):
		return
	var mx := vessel.part_hp_max(uid)
	var cur := vessel.part_hp(uid)
	if mx <= 0.0:
		return
	if cur / mx >= BREACH_HP_FRACTION:
		return
	_breach_decided[uid] = true
	if breach_roll(uid) >= BREACH_OUTSIDE_CHANCE:
		return
	var rid := int(part_room.get(uid, -1))
	if rid < 0 or not rooms.has(rid):
		return
	var room: Dictionary = rooms[rid]
	if bool(room["breached"]):
		return
	var local_pos: Vector2 = room["center"]
	var pos_v: Variant = data.get("pos", null)
	if pos_v is Vector2:
		local_pos = vessel.global_transform.affine_inverse() * (pos_v as Vector2)
	breach_room(rid, local_pos)

func _on_part_destroyed(data: Dictionary) -> void:
	if vessel == null or not is_instance_valid(vessel):
		return
	if data.get("vessel") != vessel:
		return
	var uid := int(data.get("uid", 0))
	if uid <= 0:
		return
	if _tiles.is_empty():
		_structure_dirty = true
		return
	var owned: Array[Vector2i] = []
	var rect_v: Variant = _uid_tile_rect.get(uid, null)
	if rect_v is Rect2i:
		var rect: Rect2i = rect_v
		for ty in range(rect.position.y, rect.position.y + rect.size.y):
			for tx in range(rect.position.x, rect.position.x + rect.size.x):
				var idx := _idx(Vector2i(tx, ty))
				if idx >= 0 and int(_tile_uid[idx]) == uid:
					owned.append(Vector2i(tx, ty))
	if owned.is_empty():
		_structure_dirty = true
		return
	var owned_set: Dictionary = {}
	for t: Vector2i in owned:
		owned_set[t] = true
	var lost: Array = []
	for o_v: Variant in occupants:
		if not is_instance_valid(o_v):
			continue
		var obj: Object = o_v as Object
		if obj == null:
			continue
		var pos := _occupant_pos(obj)
		var ot := _tile_of(pos)
		if owned_set.has(ot):
			lost.append([obj, pos])
	for t2: Vector2i in owned:
		var idx2 := _idx(t2)
		if idx2 >= 0:
			_tiles[idx2] = 0
			_tile_uid[idx2] = 0
			_tile_room[idx2] = -1
			_tile_door[idx2] = 0
	_uid_tile_rect.erase(uid)
	part_room.erase(uid)
	_structure_dirty = true
	_grids_ready = false
	_notify_full_dirty()
	for entry_v: Variant in lost:
		var entry: Array = entry_v
		Ev.emit("occupant_lost", {"vessel": vessel, "pos": entry[1], "occupant": entry[0]})

# =============================================================================================
# Raycast, collision, sight
# =============================================================================================

func raycast(from_local: Vector2, to_local: Vector2, for_sight: bool = false) -> Dictionary:
	_ensure_fresh()
	var res: Dictionary = {"hit": false, "pos": to_local, "normal": Vector2.ZERO, "tile": Vector2i.ZERO, "door": null}
	var delta := to_local - from_local
	var length := delta.length()
	var start_tile := _tile_of(from_local)
	var start_blocked := _blocks_sight_raw(start_tile) if for_sight else _is_solid_raw(start_tile)
	if length < 0.0001:
		if start_blocked:
			res["hit"] = true
			res["pos"] = from_local
			res["normal"] = Vector2.ZERO
			res["tile"] = start_tile
			res["door"] = _door_at_raw(start_tile)
		return res
	var dir := delta / length
	if start_blocked:
		res["hit"] = true
		res["pos"] = from_local
		res["normal"] = -dir
		res["tile"] = start_tile
		res["door"] = _door_at_raw(start_tile)
		return res
	var tx := floori(from_local.x / float(C.ITILE))
	var ty := floori(from_local.y / float(C.ITILE))
	var step_x := 0
	var step_y := 0
	var t_max_x := INF
	var t_max_y := INF
	var t_delta_x := INF
	var t_delta_y := INF
	if dir.x > 1e-9:
		step_x = 1
		t_max_x = (float((tx + 1) * C.ITILE) - from_local.x) / dir.x
		t_delta_x = float(C.ITILE) / dir.x
	elif dir.x < -1e-9:
		step_x = -1
		t_max_x = (from_local.x - float(tx * C.ITILE)) / -dir.x
		t_delta_x = float(C.ITILE) / -dir.x
	if dir.y > 1e-9:
		step_y = 1
		t_max_y = (float((ty + 1) * C.ITILE) - from_local.y) / dir.y
		t_delta_y = float(C.ITILE) / dir.y
	elif dir.y < -1e-9:
		step_y = -1
		t_max_y = (from_local.y - float(ty * C.ITILE)) / -dir.y
		t_delta_y = float(C.ITILE) / -dir.y
	var t := 0.0
	var normal := Vector2.ZERO
	var guard := 0
	var max_steps := int(length / float(C.ITILE)) * 2 + 64
	while guard < max_steps:
		guard += 1
		if t_max_x < t_max_y:
			t = t_max_x
			if t > length:
				break
			tx += step_x
			t_max_x += t_delta_x
			normal = Vector2(-float(step_x), 0.0)
		else:
			t = t_max_y
			if t > length:
				break
			ty += step_y
			t_max_y += t_delta_y
			normal = Vector2(0.0, -float(step_y))
		var ct := Vector2i(tx, ty)
		var blocked := _blocks_sight_raw(ct) if for_sight else _is_solid_raw(ct)
		if blocked:
			res["hit"] = true
			res["pos"] = from_local + dir * t
			res["normal"] = normal
			res["tile"] = ct
			res["door"] = _door_at_raw(ct)
			return res
	return res

func _blocks_circle(t: Vector2i) -> bool:
	var idx := _idx(t)
	if idx < 0:
		return true
	var tile_id := int(_tiles[idx])
	if tile_id == 0:
		return true
	var did := _tile_door[idx]
	if did != 0:
		var dr_v: Variant = _door_by_id.get(did, null)
		if dr_v is Door:
			var dr: Door = dr_v
			return not (dr.open or dr.broken)
		return true
	return (_tile_flags[tile_id] & C.T_SOLID) != 0

## Pushes a circle out of solid tiles. `open_rects` (own-local Rect2s, optional) make out-of-bounds
## tiles whose centre lies inside one of them passable: used when crossing a dock doorway between
## two docked vessels, where the doorway region lies outside both hull tile maps.
func resolve_circle(local_pos: Vector2, radius: float, open_rects: Array = []) -> Vector2:
	_ensure_fresh()
	if _tiles.is_empty() or radius <= 0.0:
		return local_pos
	var pos := local_pos
	var r := radius
	var ts := float(C.ITILE)
	var has_open := not open_rects.is_empty()
	for _pass in 4:
		var moved := false
		var min_tx := floori((pos.x - r) / ts)
		var max_tx := floori((pos.x + r) / ts)
		var min_ty := floori((pos.y - r) / ts)
		var max_ty := floori((pos.y + r) / ts)
		for ty in range(min_ty, max_ty + 1):
			for tx in range(min_tx, max_tx + 1):
				var t := Vector2i(tx, ty)
				var idx_t := _idx(t)
				var blocked := _blocks_circle(t)
				# Open dock-door regions may also cover empty cells inside our own bounding grid
				# (e.g. the clamp mouth cell when another part extends the hull bounds beside it):
				# such tiles have no part (tile_id 0) and must stay passable while crossing.
				if blocked and has_open and (idx_t < 0 or int(_tiles[idx_t]) == 0):
					var tc := Vector2((float(tx) + 0.5) * ts, (float(ty) + 0.5) * ts)
					for or_v: Variant in open_rects:
						if (or_v as Rect2).has_point(tc):
							blocked = false
							break
				if not blocked:
					continue
				var min_x := float(tx) * ts
				var max_x := min_x + ts
				var min_y := float(ty) * ts
				var max_y := min_y + ts
				var cx := clampf(pos.x, min_x, max_x)
				var cy := clampf(pos.y, min_y, max_y)
				var dx := pos.x - cx
				var dy := pos.y - cy
				var d2 := dx * dx + dy * dy
				if d2 < r * r:
					if d2 > 1e-9:
						var d := sqrt(d2)
						pos = Vector2(cx + dx / d * r, cy + dy / d * r)
					elif pos.x > min_x + 1e-6 and pos.x < max_x - 1e-6 and pos.y > min_y + 1e-6 and pos.y < max_y - 1e-6:
							# Centre inside a solid tile: only push towards a face whose neighbour tile is
							# not solid, so a circle inside a multi-tile wall/doorway exits the block.
							var can_l := not _blocks_circle(Vector2i(tx - 1, ty))
							var can_r := not _blocks_circle(Vector2i(tx + 1, ty))
							var can_u := not _blocks_circle(Vector2i(tx, ty - 1))
							var can_d := not _blocks_circle(Vector2i(tx, ty + 1))
							if can_l or can_r or can_u or can_d:
								var dl := (pos.x - min_x) if can_l else INF
								var dr2 := (max_x - pos.x) if can_r else INF
								var dt := (pos.y - min_y) if can_u else INF
								var db := (max_y - pos.y) if can_d else INF
								var m := minf(minf(dl, dr2), minf(dt, db))
								if m == dl:
									pos.x = min_x - r
								elif m == dr2:
									pos.x = max_x + r
								elif m == dt:
									pos.y = min_y - r
								else:
									pos.y = max_y + r
							else:
								var dl2 := pos.x - min_x
								var dr3 := max_x - pos.x
								var dt2 := pos.y - min_y
								var db2 := max_y - pos.y
								var m2 := minf(minf(dl2, dr3), minf(dt2, db2))
								if m2 == dl2:
									pos.x = min_x - r
								elif m2 == dr3:
									pos.x = max_x + r
								elif m2 == dt2:
									pos.y = min_y - r
								else:
									pos.y = max_y + r
					else:
						# Centre exactly on a tile edge or corner (e.g. sliding along a tile boundary next to
						# a prop or wall tile): push out along the dominant direction from the tile centre.
						var tc := Vector2((float(tx) + 0.5) * ts, (float(ty) + 0.5) * ts)
						var away := pos - tc
						if absf(away.x) >= absf(away.y):
							pos.x = (max_x + r) if away.x > 0.0 else (min_x - r)
						else:
							pos.y = (max_y + r) if away.y > 0.0 else (min_y - r)
					moved = true
		if not moved:
			break
	return pos

func line_of_sight(a_local: Vector2, b_local: Vector2) -> bool:
	_ensure_fresh()
	var dist := a_local.distance_to(b_local)
	if dist < 0.0001:
		return true
	var ray := raycast(a_local, b_local, true)
	if bool(ray.get("hit", false)):
		return false
	# Smoke: sight inside (or through) a smoky room fails beyond SMOKE_SIGHT px.
	var dir := (b_local - a_local) / dist
	var steps := int(ceil(dist / 4.0))
	if steps < 1:
		steps = 1
	for i in range(steps + 1):
		var travelled := dist * float(i) / float(steps)
		if travelled > SMOKE_SIGHT:
			var p := a_local + dir * travelled
			var idx := _idx(_tile_of(p))
			if idx >= 0:
				var rid := int(_tile_room[idx])
				if rid >= 0 and rooms.has(rid):
					if float((rooms[rid] as Dictionary)["smoke"]) > 0.0:
						return false
	return true

# =============================================================================================
# Pathfinding
# =============================================================================================

func _setup_grid(g: AStarGrid2D, region: Rect2i) -> void:
	g.region = region
	g.cell_size = Vector2(1, 1)
	g.diagonal_mode = AStarGrid2D.DIAGONAL_MODE_ONLY_IF_NO_OBSTACLES
	g.jumping_enabled = false
	g.default_compute_heuristic = AStarGrid2D.HEURISTIC_OCTILE
	g.default_estimate_heuristic = AStarGrid2D.HEURISTIC_OCTILE
	g.update()

func _ensure_grids() -> void:
	if _grids_ready:
		return
	_grids_ready = true
	_player_grid = null
	_crew_grid = null
	if size.x <= 0 or size.y <= 0:
		return
	var region := Rect2i(origin, size)
	var pg := AStarGrid2D.new()
	var cg := AStarGrid2D.new()
	_setup_grid(pg, region)
	_setup_grid(cg, region)
	var w := size.x
	var h := size.y
	var ox := origin.x
	var oy := origin.y
	var n := _tiles.size()
	for ly in h:
		var row := ly * w
		var ty := oy + ly
		for lx in w:
			var i := row + lx
			var tile_id := int(_tiles[i])
			if tile_id == 0:
				var pt := Vector2i(ox + lx, ty)
				pg.set_point_solid(pt, true)
				cg.set_point_solid(pt, true)
				continue
			var did := _tile_door[i]
			if did != 0:
				var dr_v: Variant = _door_by_id.get(did, null)
				if not (dr_v is Door):
					var pt2 := Vector2i(ox + lx, ty)
					pg.set_point_solid(pt2, true)
					cg.set_point_solid(pt2, true)
					continue
				var dr: Door = dr_v
				if dr.room_b < 0 or dr.room_a < 0:
					var pt3 := Vector2i(ox + lx, ty)
					pg.set_point_solid(pt3, true)
					cg.set_point_solid(pt3, true)
				elif dr.locked and not dr.broken:
					pg.set_point_solid(Vector2i(ox + lx, ty), true)
				continue
			var flags := _tile_flags[tile_id]
			if (flags & C.T_SOLID) != 0 or (flags & C.T_FLOOR) == 0:
				var pt4 := Vector2i(ox + lx, ty)
				pg.set_point_solid(pt4, true)
				cg.set_point_solid(pt4, true)
	if _tiles.size() != n:
		return
	_player_grid = pg
	_crew_grid = cg

func _update_grid_tiles_for_door(dr: Door) -> void:
	if not _grids_ready or _player_grid == null or _crew_grid == null:
		return
	for t: Vector2i in dr.tiles:
		if dr.room_b < 0 or dr.room_a < 0:
			_player_grid.set_point_solid(t, true)
			_crew_grid.set_point_solid(t, true)
		else:
			_player_grid.set_point_solid(t, dr.locked and not dr.broken)
			_crew_grid.set_point_solid(t, false)

func _passable_point(p: Vector2, grid: AStarGrid2D) -> bool:
	var t := _tile_of(p)
	if not grid.is_in_boundsv(t):
		return false
	return not grid.is_point_solid(t)

func _segment_clear(a: Vector2, b: Vector2, grid: AStarGrid2D) -> bool:
	var d := b - a
	var length := d.length()
	if length < 0.001:
		return true
	var steps := int(ceil(length / 3.0))
	if steps < 1:
		steps = 1
	var dir := d / length
	var perp := Vector2(-dir.y, dir.x) * 2.5
	for i in range(steps + 1):
		var p := a + dir * (length * float(i) / float(steps))
		if not _passable_point(p, grid):
			return false
		if not _passable_point(p + perp, grid):
			return false
		if not _passable_point(p - perp, grid):
			return false
	return true

## Returns smoothed local-px waypoints from `from_local` to `to_local`; empty when unreachable.
## crew = true treats locked interior doors as passable; crew = false treats them as solid.
func path(from_local: Vector2, to_local: Vector2, crew: bool = false) -> PackedVector2Array:
	_ensure_fresh()
	var out := PackedVector2Array()
	if size.x <= 0 or size.y <= 0:
		return out
	_ensure_grids()
	var grid: AStarGrid2D = _crew_grid if crew else _player_grid
	if grid == null:
		return out
	var start_tile := _tile_of(from_local)
	var goal_tile := _tile_of(to_local)
	if not grid.is_in_boundsv(start_tile) or not grid.is_in_boundsv(goal_tile):
		return out
	if grid.is_point_solid(start_tile) or grid.is_point_solid(goal_tile):
		return out
	if start_tile == goal_tile:
		if from_local.distance_squared_to(to_local) < 0.0001:
			out.append(to_local)
		else:
			out.append(from_local)
			out.append(to_local)
		return out
	var ids: Array[Vector2i] = grid.get_id_path(start_tile, goal_tile, false)
	if ids.is_empty():
		return out
	if ids.size() == 1:
		out.append(from_local)
		out.append(to_local)
		return out
	var pts := PackedVector2Array()
	pts.append(from_local)
	for i in range(1, ids.size() - 1):
		pts.append(_tile_centre(ids[i]))
	pts.append(to_local)
	# String-pull: from each anchor jump to the farthest point with a clear corridor.
	out.append(pts[0])
	var anchor := 0
	var n := pts.size()
	while anchor < n - 1:
		var far := anchor + 1
		var j := n - 1
		while j > anchor + 1:
			if _segment_clear(pts[anchor], pts[j], grid):
				far = j
				break
			j -= 1
		out.append(pts[far])
		anchor = far
	# Drop consecutive duplicates.
	var cleaned := PackedVector2Array()
	for p: Vector2 in out:
		if cleaned.is_empty() or cleaned[cleaned.size() - 1].distance_squared_to(p) > 0.0001:
			cleaned.append(p)
	if cleaned.is_empty():
		cleaned.append(to_local)
	return cleaned

# =============================================================================================
# View notifications
# =============================================================================================

func mark_dirty() -> void:
	_notify_full_dirty()

func _notify_full_dirty() -> void:
	if view != null and is_instance_valid(view):
		view.mark_dirty()

func _notify_room_dirty(room_id: int) -> void:
	if view != null and is_instance_valid(view):
		view.mark_room_dirty(room_id)

func _notify_door_dirty(dr: Door) -> void:
	if view != null and is_instance_valid(view):
		view.mark_door_dirty(dr)

func _notify_tiles_dirty(tiles: Array[Vector2i]) -> void:
	if view != null and is_instance_valid(view):
		view.mark_tiles_dirty(tiles)
