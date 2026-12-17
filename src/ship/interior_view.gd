class_name InteriorView
extends Node2D
## Cut-away interior renderer: child of a Vessel, visible only while `vessel.interior_visible`.
## Draws the interior over the hull in chunks of 32x32 tiles, each chunk a separate CanvasItem with
## its own _draw() so Godot culls off-screen chunks and only changed chunks redraw. Each 8-world-unit
## tile (C.ITILE) maps a 16x16 source rect from Art.interior_rect() (Art.interior_tex() is a
## normal-mapped CanvasTexture) with nearest sampling so the extra source detail stays crisp.

const CHUNK_TILES := 32
const DOOR_ANIM_TIME := 0.15
const FOG_BRIGHTNESS := 0.45
const ANIM_TICK := 0.066
const MACHINE_FALLBACK: Array[Color] = [
	Color(0.42, 0.46, 0.52), Color(0.48, 0.36, 0.34), Color(0.36, 0.48, 0.46), Color(0.4, 0.4, 0.42),
]
const PROP_FALLBACK: Dictionary = {
	"prop_helm": Color(0.25, 0.75, 0.9),
	"prop_terminal": Color(0.2, 0.8, 0.65),
	"prop_core": Color(0.85, 0.35, 0.75),
	"prop_bunk": Color(0.72, 0.64, 0.52),
	"prop_crate": Color(0.58, 0.46, 0.3),
	"prop_medbed": Color(0.85, 0.9, 0.92),
	"prop_bench": Color(0.35, 0.7, 0.5),
	"prop_counter": Color(0.8, 0.55, 0.3),
	"prop_turret": Color(0.85, 0.3, 0.25),
}
const DOOR_LOCKED_FALLBACK := Color(0.85, 0.3, 0.22)
## Human-readable room labels painted at each seen room's centre (helps read the cut-away at zoom).
const ROOM_LABELS: Dictionary = {
	"corridor": "CORRIDOR", "cockpit": "COCKPIT", "engine": "ENGINE", "reactor": "REACTOR",
	"cargo": "CARGO", "quarters": "QUARTERS", "medbay": "MEDBAY", "hangar": "HANGAR",
	"airlock": "AIRLOCK", "lab": "LAB", "factory": "FACTORY", "dronebay": "DRONE BAY",
	"brig": "BRIG", "market": "MARKET", "bar": "BAR", "missions": "MISSIONS",
	"shipyard": "SHIPYARD", "crew_office": "CREW", "station_core": "CORE",
}

class Chunk extends Node2D:
	var view: InteriorView = null
	var cx: int = 0
	var cy: int = 0
	var tx0: int = 0                  # absolute tile-space origin of this chunk
	var ty0: int = 0
	var tiles_w: int = 0
	var tiles_h: int = 0

	func _init() -> void:
		texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST

	func _draw() -> void:
		if view != null and is_instance_valid(view):
			view.draw_chunk(self)

var vessel: Vessel = null
var interior: ShipInterior = null

var _chunks: Dictionary = {}          # Vector2i(cx, cy) -> Chunk
var _bound_revision: int = -1
var _bound_origin: Vector2i = Vector2i.ZERO
var _bound_size: Vector2i = Vector2i.ZERO
var _door_anim: Dictionary = {}       # door id -> 0..1 open fraction
var _room_vis: Dictionary = {}        # room id -> was in visible_rooms
var _time: float = 0.0
var _anim_accum: float = 0.0
var _art_ok: bool = false
var _art_checked: bool = false
var _art_tex: Texture2D = null
var _fb_cache: Dictionary = {}

func _init() -> void:
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	visible = false

func _ready() -> void:
	visible = false

# --- dirty notifications (called by ShipInterior / Vessel) ------------------------------------

func mark_dirty() -> void:
	for ch_v: Variant in _chunks.values():
		if ch_v is Chunk:
			(ch_v as Chunk).queue_redraw()

func mark_room_dirty(room_id: int) -> void:
	if interior == null or not interior.rooms.has(room_id):
		return
	var room: Dictionary = interior.rooms[room_id]
	var b: Rect2i = room["bounds"]
	var c0 := _chunk_coord(Vector2i(b.position.x, b.position.y))
	var c1 := _chunk_coord(Vector2i(b.position.x + b.size.x - 1, b.position.y + b.size.y - 1))
	for cy in range(c0.y, c1.y + 1):
		for cx in range(c0.x, c1.x + 1):
			var ch_v: Variant = _chunks.get(Vector2i(cx, cy), null)
			if ch_v is Chunk:
				(ch_v as Chunk).queue_redraw()

func mark_door_dirty(dr: Door) -> void:
	if dr == null:
		return
	mark_tiles_dirty(dr.tiles)

func mark_tiles_dirty(tiles: Array[Vector2i]) -> void:
	if _chunks.is_empty():
		return
	for t: Vector2i in tiles:
		var cc := _chunk_coord(t)
		var ch_v: Variant = _chunks.get(cc, null)
		if ch_v is Chunk:
			(ch_v as Chunk).queue_redraw()

func _chunk_coord(tile: Vector2i) -> Vector2i:
	return Vector2i(floori(float(tile.x - interior.origin.x) / float(CHUNK_TILES)), floori(float(tile.y - interior.origin.y) / float(CHUNK_TILES)))

# --- frame update -----------------------------------------------------------------------------

func _process(delta: float) -> void:
	if vessel == null or not is_instance_valid(vessel):
		return
	if not vessel.interior_visible or vessel.design == null:
		if visible:
			visible = false
		return
	var inter: ShipInterior = vessel.get_interior()
	if inter == null or inter.size.x <= 0 or inter.size.y <= 0:
		if visible:
			visible = false
		return
	if inter != interior or inter.revision != _bound_revision or inter.origin != _bound_origin or inter.size != _bound_size:
		_bind(inter)
	if interior == null:
		return
	if not visible:
		visible = true
	_time += delta
	_anim_accum += delta
	interior.sync_seen()
	# Visibility changes of rooms (fog of war).
	for rid_v: Variant in interior.rooms:
		var rid: int = int(rid_v)
		var now_vis := bool(interior.visible_rooms.get(rid, false))
		var was_vis := bool(_room_vis.get(rid, false))
		if now_vis != was_vis:
			_room_vis[rid] = now_vis
			mark_room_dirty(rid)
	# Door open/close animation (0.15 s).
	var live_ids: Dictionary = {}
	for dr: Door in interior.doors:
		live_ids[dr.id] = true
		var target := 1.0 if (dr.open or dr.broken) else 0.0
		var cur: float = float(_door_anim.get(dr.id, target))
		if absf(cur - target) > 0.0001:
			var step := delta / DOOR_ANIM_TIME
			if cur < target:
				cur = minf(target, cur + step)
			else:
				cur = maxf(target, cur - step)
			_door_anim[dr.id] = cur
			mark_tiles_dirty(dr.tiles)
		elif not _door_anim.has(dr.id):
			_door_anim[dr.id] = target
	for did_v: Variant in _door_anim.keys():
		if not live_ids.has(did_v):
			_door_anim.erase(did_v)
	# Periodic redraw for breach pulse and fire flicker.
	if _anim_accum >= ANIM_TICK:
		_anim_accum = 0.0
		for rid_v2: Variant in interior.rooms:
			var rid2: int = int(rid_v2)
			var room: Dictionary = interior.rooms[rid_v2]
			if bool(room["breached"]) or not (room["fire"] as Dictionary).is_empty():
				mark_room_dirty(rid2)

func _bind(inter: ShipInterior) -> void:
	interior = inter
	interior.view = self
	_bound_revision = inter.revision
	_bound_origin = inter.origin
	_bound_size = inter.size
	_room_vis = {}
	for rid_v: Variant in interior.rooms:
		var rid: int = int(rid_v)
		_room_vis[rid] = bool(interior.visible_rooms.get(rid, false))
	if not _art_checked:
		_art_checked = true
		_art_ok = false
		_art_tex = null
		if Art.has_method("interior_tex") and Art.has_method("interior_rect"):
			var tv: Variant = Art.call("interior_tex")
			if tv is Texture2D and tv != null:
				_art_tex = tv as Texture2D
				_art_ok = true
	_door_anim = {}
	for dr: Door in interior.doors:
		_door_anim[dr.id] = 1.0 if (dr.open or dr.broken) else 0.0
	_rebuild_chunks()

func _clear_chunks() -> void:
	for ch_v: Variant in _chunks.values():
		if ch_v is Chunk and is_instance_valid(ch_v):
			var ch: Chunk = ch_v
			if ch.get_parent() == self:
				remove_child(ch)
			ch.queue_free()
	_chunks.clear()

func _rebuild_chunks() -> void:
	_clear_chunks()
	if interior == null or interior.size.x <= 0 or interior.size.y <= 0:
		return
	var cols := int(ceil(float(interior.size.x) / float(CHUNK_TILES)))
	var rows := int(ceil(float(interior.size.y) / float(CHUNK_TILES)))
	for cy in rows:
		for cx in cols:
			var ch := Chunk.new()
			ch.view = self
			ch.cx = cx
			ch.cy = cy
			ch.tx0 = interior.origin.x + cx * CHUNK_TILES
			ch.ty0 = interior.origin.y + cy * CHUNK_TILES
			ch.tiles_w = mini(CHUNK_TILES, interior.origin.x + interior.size.x - ch.tx0)
			ch.tiles_h = mini(CHUNK_TILES, interior.origin.y + interior.size.y - ch.ty0)
			ch.name = "Chunk_%d_%d" % [cx, cy]
			ch.position = Vector2(float(ch.tx0) * float(C.ITILE), float(ch.ty0) * float(C.ITILE))
			add_child(ch)
			_chunks[Vector2i(cx, cy)] = ch
			ch.queue_redraw()

# --- drawing ----------------------------------------------------------------------------------

func _room_tint(room: Dictionary, rid: int, is_visible: bool) -> Color:
	var tint := Color(1.0, 1.0, 1.0, 1.0)
	var breached := bool(room["breached"])
	var fire: Dictionary = room["fire"]
	if breached:
		# Bluish 0.6 with a slow red pulse.
		var pulse := 0.5 + 0.5 * sin(_time * 2.4 + float(rid) * 0.6)
		tint = Color(0.46 + 0.30 * pulse, 0.54 - 0.14 * pulse, 0.95 - 0.32 * pulse, 1.0) * 0.6
		tint.a = 1.0
	elif bool(room["lit"]):
		tint = Color(1.0, 1.0, 1.0, 1.0)
	else:
		tint = Color(0.45, 0.47, 0.52, 1.0)
	if not fire.is_empty():
		var flick := 0.5 + 0.5 * sin(_time * 18.0 + float(rid) * 1.7) * sin(_time * 7.1 + float(rid) * 0.9)
		var orange := Color(1.0, 0.56 + 0.18 * flick, 0.28 + 0.14 * flick, 1.0)
		tint = tint.lerp(orange, 0.78)
	if float(room["smoke"]) > 0.0:
		tint = tint.lerp(Color(0.56, 0.56, 0.58, 1.0), 0.22)
	if not is_visible:
		tint = Color(tint.r * FOG_BRIGHTNESS, tint.g * FOG_BRIGHTNESS, tint.b * FOG_BRIGHTNESS, 1.0)
	return tint

func _door_key(dr: Door) -> String:
	var frac: float = float(_door_anim.get(dr.id, 1.0 if (dr.open or dr.broken) else 0.0))
	match dr.kind:
		"hatch":
			return "hatch_open" if frac >= 0.5 else "hatch_closed"
		"dock":
			return "dock_open" if frac >= 0.5 else "dock_closed"
		_:
			if dr.locked and not dr.broken:
				return "door_locked"
			return "door_open" if frac >= 0.5 else "door_closed"

func _fallback_color(tile: int, key: String) -> Color:
	if _fb_cache.has(key):
		return _fb_cache[key]
	var col := Color(0.5, 0.52, 0.58, 1.0)
	if key.begins_with("machine_"):
		var mi := clampi(tile - ShipInterior.MACHINE_ID_BASE, 0, MACHINE_FALLBACK.size() - 1)
		col = MACHINE_FALLBACK[mi]
	elif PROP_FALLBACK.has(key):
		col = PROP_FALLBACK[key]
	elif key == "door_locked":
		col = DOOR_LOCKED_FALLBACK
	else:
		var tv: Variant = DB.tile(tile)
		if tv is Dictionary:
			var td: Dictionary = tv
			var cv: Variant = td.get("color", null)
			if cv is Array and (cv as Array).size() >= 3:
				var arr: Array = cv
				col = Color(float(arr[0]), float(arr[1]), float(arr[2]), 1.0)
	_fb_cache[key] = col
	return col

func _draw_one(ch: Chunk, dst: Rect2, tile: int, key: String, tint: Color) -> void:
	if _art_ok and _art_tex != null:
		var src_v: Variant = Art.call("interior_rect", key)
		if src_v is Rect2:
			var src: Rect2 = src_v
			if src.size.x > 0.0 and src.size.y > 0.0:
				ch.draw_texture_rect_region(_art_tex, dst, src, tint)
				return
	ch.draw_rect(dst, _fallback_color(tile, key) * tint)

## Called from each Chunk's _draw().
func draw_chunk(ch: Chunk) -> void:
	if interior == null:
		return
	var inter: ShipInterior = interior
	var cs := float(C.ITILE)
	var rooms_dict: Dictionary = inter.rooms
	var visible_rooms: Dictionary = inter.visible_rooms
	var part_room: Dictionary = inter.part_room
	for ly in ch.tiles_h:
		var ty := ch.ty0 + ly
		for lx in ch.tiles_w:
			var t := Vector2i(ch.tx0 + lx, ty)
			var tile := inter.tile_id_raw(t)
			if tile == 0:
				continue
			var dst := Rect2(float(lx) * cs, float(ly) * cs, cs, cs)
			var key := ""
			var tint := Color(1.0, 1.0, 1.0, 1.0)
			var door: Door = inter._door_at_raw(t)
			if door != null:
				var ra := door.room_a
				var rb := door.room_b
				var any_seen := false
				var tint_room := -1
				var visible_room := -1
				if ra >= 0 and rooms_dict.has(ra):
					var rva: Dictionary = rooms_dict[ra]
					if bool(rva["seen"]):
						any_seen = true
						tint_room = ra
					if bool(visible_rooms.get(ra, false)):
						visible_room = ra
				if rb >= 0 and rooms_dict.has(rb):
					var rvb: Dictionary = rooms_dict[rb]
					if bool(rvb["seen"]):
						any_seen = true
						if tint_room < 0 or visible_room < 0:
							tint_room = rb
					if bool(visible_rooms.get(rb, false)):
						visible_room = rb
				if not any_seen:
					continue
				if visible_room >= 0:
					tint = _room_tint(rooms_dict[visible_room], visible_room, true)
				elif tint_room >= 0:
					tint = _room_tint(rooms_dict[tint_room], tint_room, false)
				key = _door_key(door)
			else:
				var rid := inter.tile_room_id(t)
				if rid < 0:
					var uid := inter.tile_owner_raw(t)
					if uid != 0:
						rid = int(part_room.get(uid, -1))
				if rid >= 0 and rooms_dict.has(rid):
					var room: Dictionary = rooms_dict[rid]
					if not bool(room["seen"]):
						continue
					var is_vis := bool(visible_rooms.get(rid, false))
					tint = _room_tint(room, rid, is_vis)
				else:
					# Solid-part machine tile (not tied to any room): always drawn.
					if tile >= ShipInterior.MACHINE_ID_BASE:
						tint = Color(0.84, 0.86, 0.92, 1.0)
					else:
						tint = Color(1.0, 1.0, 1.0, 1.0)
				key = inter.tile_key(tile)
				var pk := inter.prop_kind_at(t)
				if pk != "":
					key = pk
			_draw_one(ch, dst, tile, key, tint)

	# Room name tags at each seen room centre (drawn only by the chunk that owns the centre tile).
	var rfont: Font = ThemeDB.fallback_font
	if rfont != null:
		var fsize := 5
		for rid_v: Variant in rooms_dict:
			var room: Dictionary = rooms_dict[rid_v]
			if not bool(room.get("seen", false)):
				continue
			var c_v: Variant = room.get("center", null)
			if not (c_v is Vector2):
				continue
			var center: Vector2 = c_v
			var ccx := floori((floorf(center.x / cs) - float(inter.origin.x)) / float(CHUNK_TILES))
			var ccy := floori((floorf(center.y / cs) - float(inter.origin.y)) / float(CHUNK_TILES))
			if ccx != ch.cx or ccy != ch.cy:
				continue
			var rtype := str(room.get("type", ""))
			var label := str(ROOM_LABELS.get(rtype, rtype.capitalize()))
			if label == "":
				continue
			var w: float = rfont.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, fsize).x
			# Only tag rooms wide enough to hold their name: tiny rooms would overlap neighbours.
			var rb_v: Variant = room.get("bounds", null)
			if rb_v is Rect2i and w + 4.0 > float((rb_v as Rect2i).size.x) * cs:
				continue
			var llocal: Vector2 = center - Vector2(float(ch.tx0) * cs, float(ch.ty0) * cs)
			var is_vis := bool(visible_rooms.get(int(rid_v), false))
			var alpha := 0.6 if is_vis else 0.28
			ch.draw_rect(Rect2(llocal.x - w * 0.5 - 1.5, llocal.y - fsize * 0.5 - 1.0, w + 3.0, float(fsize) + 2.0), Color(0.055, 0.046, 0.036, 0.55 * alpha))
			ch.draw_string(rfont, Vector2(llocal.x - w * 0.5, llocal.y + float(fsize) * 0.36), label, HORIZONTAL_ALIGNMENT_LEFT, -1, fsize, Color(1.0, 0.80, 0.52, alpha))
