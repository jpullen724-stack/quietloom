class_name Flora
extends Node2D
## Deterministic procedural flora around the camera on a planet surface. Plants are spawned
## per 256 px cell from hashes of (planet seed, tile), checked to be on walkable ground tiles,
## drawn procedurally in _draw with a light sway, and can be harvested by proximity.

const CELL_PX := 256.0
const CELL_TILES := 16
const MARGIN_ADD := 128.0
const MARGIN_KEEP := 440.0
const HARVEST_RANGE := 42.0
const RESPAWN_TIME := 60.0
const MAX_LIGHTS := 6
const SPAWN_BASE := 0.032
const SIZE_SCALE := 1.3
const _SHADOW_COL := Color(0.0, 0.0, 0.0, 0.2)
const _SHADOW_OVAL_X := [1.0, 0.7071, 0.0, -0.7071, -1.0, -0.7071, 0.0, 0.7071]
const _SHADOW_OVAL_Y := [0.0, 0.2970, 0.42, 0.2970, 0.0, -0.2970, -0.42, -0.2970]

var planet: Planet = null
var active: bool = false

var _cells: Dictionary = {}             # Vector2i -> Array[Dictionary]
var _active: Array[Dictionary] = []
var _defs: Dictionary = {}
var _flora_ids: PackedStringArray = PackedStringArray()
var _sway_time: float = 0.0
var _redraw_acc: float = 0.0
var _last_center: Vector2 = Vector2(1e12, 1e12)
var _last_view: Vector2 = Vector2.ZERO
var _quality: float = 1.0
var _lights: Array[PointLight2D] = []
var _tri_pts: PackedVector2Array = PackedVector2Array()
var _tri_cols: PackedColorArray = PackedColorArray()
var _tri_idx: PackedInt32Array = PackedInt32Array()

func setup(p_planet: Planet) -> void:
	planet = p_planet
	var t: Variant = DB.table("flora")
	_defs = t if t is Dictionary else {}
	var arr: Variant = planet.biome.get("flora", [])
	_flora_ids = PackedStringArray()
	if arr is Array:
		for v: Variant in arr:
			var k := str(v)
			if _defs.has(k):
				_flora_ids.append(k)
	_ensure_lights()
	set_active(false)

func _ensure_lights() -> void:
	if not _lights.is_empty():
		return
	var tex: Texture2D = null
	if Art.has_method("fx"):
		tex = Art.fx("light_radial")
	for i in MAX_LIGHTS:
		var l := PointLight2D.new()
		l.name = "FloraLight%d" % i
		l.texture = tex
		l.texture_scale = 0.75
		l.energy = 0.0
		l.enabled = false
		l.visible = false
		l.blend_mode = Light2D.BLEND_MODE_ADD
		add_child(l)
		_lights.append(l)

func set_active(on: bool) -> void:
	active = on
	visible = on
	if not on:
		for l in _lights:
			l.visible = false
			l.enabled = false
	else:
		_last_center = Vector2(1e12, 1e12)

func clear_cells() -> void:
	_cells.clear()
	_active.clear()
	_hide_lights()
	queue_redraw()

func _hide_lights() -> void:
	for l in _lights:
		l.visible = false
		l.enabled = false

func cell_count() -> int:
	return _cells.size()

## Plants currently spawned around the camera, sorted by id (deterministic order).
func get_plants() -> Array:
	var a: Array = _active.duplicate()
	a.sort_custom(func(x: Dictionary, y: Dictionary) -> bool: return int(x["id"]) < int(y["id"]))
	return a

func plant_count() -> int:
	return _active.size()

func update_around(center: Vector2, view_size: Vector2) -> void:
	if not active or planet == null or planet.gen == null:
		return
	if view_size == _last_view and center.distance_squared_to(_last_center) < 48.0 * 48.0:
		return
	_last_center = center
	_last_view = view_size
	_quality = clampf(float(Settings.get_value("particles")), 0.2, 1.0)
	if _flora_ids.is_empty():
		if not _active.is_empty():
			clear_cells()
		return
	var half := view_size * 0.5 + Vector2(MARGIN_ADD, MARGIN_ADD)
	# cells are aligned to the planet's tile-grid origin so the same seed spawns the same
	# flora regardless of where the planet sits in the system
	var origin := planet.gen.origin
	var rel := center - origin
	var min_cx := floori((rel.x - half.x) / CELL_PX)
	var max_cx := floori((rel.x + half.x) / CELL_PX)
	var min_cy := floori((rel.y - half.y) / CELL_PX)
	var max_cy := floori((rel.y + half.y) / CELL_PX)
	var keep := view_size * 0.5 + Vector2(MARGIN_KEEP, MARGIN_KEEP)
	var kmin_cx := floori((rel.x - keep.x) / CELL_PX)
	var kmax_cx := floori((rel.x + keep.x) / CELL_PX)
	var kmin_cy := floori((rel.y - keep.y) / CELL_PX)
	var kmax_cy := floori((rel.y + keep.y) / CELL_PX)
	var changed := false
	for cc_v: Variant in _cells.keys():
		var cc: Vector2i = cc_v
		if cc.x < kmin_cx or cc.x > kmax_cx or cc.y < kmin_cy or cc.y > kmax_cy:
			_cells.erase(cc)
			changed = true
	for cy in range(min_cy, max_cy + 1):
		for cx in range(min_cx, max_cx + 1):
			var cc2 := Vector2i(cx, cy)
			if _cells.has(cc2):
				continue
			var list: Array = _spawn_cell(cc2)
			_cells[cc2] = list
			changed = true
	if changed:
		_active.clear()
		for cc_v: Variant in _cells:
			var list2: Array = _cells[cc_v]
			for p_v: Variant in list2:
				_active.append(p_v)
		queue_redraw()
	_update_lights()
	# drop plants that are far outside the kept cells (already removed via cells) and refresh lights

func _spawn_cell(cell: Vector2i) -> Array:
	var out: Array = []
	var density := clampf(float(planet.biome.get("flora_density", 0.5)), 0.0, 1.5)
	var p := SPAWN_BASE * density * _quality
	if p <= 0.0 or _flora_ids.is_empty():
		return out
	var origin := planet.gen.origin
	var tx0 := cell.x * CELL_TILES
	var ty0 := cell.y * CELL_TILES
	for ly in CELL_TILES:
		var ty := ty0 + ly
		for lx in CELL_TILES:
			var tx := tx0 + lx
			var h := TerrainGen.hash_int(planet.seed_value, tx, ty * 7919 + 101)
			if float(h & 0xFFFF) / 65536.0 >= p:
				continue
			var tile := planet.tile_at_tile(tx, ty)
			if tile <= 0:
				continue
			var f := TileWorld.flags_of(tile)
			if (f & C.T_FLOOR) == 0 or (f & C.T_LIQUID) != 0 or (f & C.T_SOLID) != 0 or (f & C.T_HAZARD) != 0:
				continue
			var h2 := TerrainGen.hash_int(planet.seed_value, tx * 31 + 7, ty + 4099)
			var kid := _flora_ids[h2 % _flora_ids.size()]
			var def_v: Variant = _defs.get(kid, {})
			if not (def_v is Dictionary):
				continue
			var def: Dictionary = def_v
			var tx_w := (TerrainGen.hash01(h2, tx, 3) - 0.5) * 8.0
			var ty_w := (TerrainGen.hash01(h2, ty, 5) - 0.5) * 8.0
			var pos := Vector2(origin.x + (float(tx) + 0.5) * 16.0 + tx_w, origin.y + (float(ty) + 0.5) * 16.0 + ty_w)
			out.append(_make_record(cell, tx, ty, kid, def, pos, h2))
	return out

func _make_record(cell: Vector2i, tx: int, ty: int, kid: String, def: Dictionary, pos: Vector2, h2: int) -> Dictionary:
	var base_size := float(def.get("size", 12.0)) * SIZE_SCALE
	var size := base_size * lerpf(0.82, 1.22, TerrainGen.hash01(h2, 11, 13))
	var c := _color_from(def.get("color", [0.4, 0.7, 0.4]))
	var a := _color_from(def.get("accent", [0.9, 0.9, 0.8]))
	var v := lerpf(0.88, 1.12, TerrainGen.hash01(h2, 17, 19))
	var shift := (TerrainGen.hash01(h2, 23, 29) - 0.5) * 0.08
	c = Color(clampf(c.r * v + shift, 0.0, 1.0), clampf(c.g * v, 0.0, 1.0), clampf(c.b * v - shift, 0.0, 1.0))
	var species: String = planet.species_name(kid, def, "flora")
	var hv_v: Variant = def.get("harvest", {})
	var harvest: Dictionary = hv_v if hv_v is Dictionary else {}
	var rec := {
		"id": TerrainGen.hash_int(planet.seed_value, tx * 131 + 1, ty * 17 + 7),
		"cell": cell,
		"tx": tx,
		"ty": ty,
		"kind": kid,
		"shape": str(def.get("shape", "fern")),
		"species": species,
		"pos": pos,
		"size": size,
		"rot": (TerrainGen.hash01(h2, 31, 37) - 0.5) * 0.5,
		"phase": TerrainGen.hash01(h2, 41, 43) * TAU,
		"color": c,
		"accent": a,
		"light": bool(def.get("light", false)),
		"hazard": str(def.get("hazard", "")),
		"harvest": harvest,
		"scannable": bool(def.get("scannable", true)),
		"desc": str(def.get("desc", "")),
		"harvested": false,
		"respawn": 0.0,
		"scan": {
			"kind": "flora",
			"id": "flora:%s:%s:%d" % [planet.biome_id, kid, planet.seed_value],
			"name": species,
			"base": kid,
			"desc": str(def.get("desc", "")),
			"planet": String(planet.name),
			"biome": planet.biome_id,
			"scannable": bool(def.get("scannable", true)),
		},
	}
	return rec

func _color_from(v: Variant) -> Color:
	if v is Array and (v as Array).size() >= 3:
		return Color(float((v as Array)[0]), float((v as Array)[1]), float((v as Array)[2]))
	return Color(0.5, 0.7, 0.5)

func _process(delta: float) -> void:
	if not active or planet == null or _active.is_empty():
		return
	_sway_time += delta
	var need_redraw := false
	for p_v: Variant in _active:
		var p: Dictionary = p_v
		if bool(p["harvested"]):
			var t := float(p["respawn"]) - delta
			if t <= 0.0:
				p["harvested"] = false
				p["respawn"] = 0.0
				need_redraw = true
			else:
				p["respawn"] = t
	_redraw_acc += delta
	# Adaptive performance: under load the sway animation redraws less often and stops when the
	# safety net reaches critical tier (plants still draw correctly, just without animation).
	var tier: int = 0
	if Settings.has_method("get_perf_tier"):
		tier = int(Settings.call("get_perf_tier"))
	var interval: float = 0.033
	if tier == 1:
		interval = 0.09
	elif tier >= 2:
		interval = 0.30
	if _redraw_acc >= interval and (tier < 3 or need_redraw):
		_redraw_acc = 0.0
		queue_redraw()
	elif need_redraw:
		queue_redraw()

func _update_lights() -> void:
	if _lights.is_empty():
		return
	# Adaptive performance: drop the six PointLight2D lights under load (glow is drawn in _draw).
	var perf_tier: int = 0
	if Settings.has_method("get_perf_tier"):
		perf_tier = int(Settings.call("get_perf_tier"))
	if perf_tier >= 1:
		_hide_lights()
		return
	if planet == null or not active:
		_hide_lights()
		return
	var center: Vector2 = _last_center if _last_center.x < 1e11 else planet.center
	# pick the nearest glowing plants to the camera
	var best: Array = []   # [dist2, plant]
	for p_v: Variant in _active:
		var p: Dictionary = p_v
		if not bool(p["light"]) or bool(p["harvested"]):
			continue
		var pos: Vector2 = p["pos"]
		var d2 := pos.distance_squared_to(center)
		if best.size() < MAX_LIGHTS:
			best.append([d2, p])
			best.sort_custom(func(a: Array, b: Array) -> bool: return float(a[0]) < float(b[0]))
		elif d2 < float(best[MAX_LIGHTS - 1][0]):
			best[MAX_LIGHTS - 1] = [d2, p]
			best.sort_custom(func(a: Array, b: Array) -> bool: return float(a[0]) < float(b[0]))
	for i in _lights.size():
		var l := _lights[i]
		if i < best.size():
			var p2: Dictionary = best[i][1]
			var ap: Vector2 = p2["pos"]
			l.position = ap - planet.center + Vector2(0.0, -float(p2["size"]) * 0.35)
			var ac: Color = p2["accent"]
			l.color = ac
			l.energy = 0.85
			l.enabled = true
			l.visible = true
		else:
			l.visible = false
			l.enabled = false

# --- harvesting -----------------------------------------------------------------------------

func nearest_plant(pos: Vector2, max_dist: float = HARVEST_RANGE, include_harvested: bool = false) -> Dictionary:
	var best := {}
	var best_d := max_dist * max_dist
	for p_v: Variant in _active:
		var p: Dictionary = p_v
		if bool(p["harvested"]) and not include_harvested:
			continue
		var pp: Vector2 = p["pos"]
		var d2 := pp.distance_squared_to(pos)
		if d2 <= best_d:
			best_d = d2
			best = p
	return best

## Nearest player / camera position for a no-argument harvest call.
func _user_position() -> Vector2:
	if is_inside_tree():
		var chars := get_tree().get_nodes_in_group("characters")
		var best_c: Node = null
		var best_d := INF
		for c_v: Variant in chars:
			if not (c_v is Node):
				continue
			var c: Node = c_v
			if not bool(c.get("alive")):
				continue
			var is_p: Variant = c.get("is_player")
			if is_p != null and not bool(is_p):
				continue
			var cp := _node_world_pos(c)
			var d := cp.distance_squared_to(planet.center)
			if d < best_d:
				best_d = d
				best_c = c
		if best_c != null:
			return _node_world_pos(best_c)
	if Game.player != null and is_instance_valid(Game.player):
		var pp: Node = Game.player
		if pp.has_method("character_world_pos"):
			var r_v: Variant = pp.call("character_world_pos")
			if r_v is Vector2:
				return r_v
		if pp is Node2D:
			return (pp as Node2D).global_position
	if is_instance_valid(Game.camera):
		return Game.camera.get_screen_center_position()
	return planet.center

func _node_world_pos(c: Node) -> Vector2:
	if c.has_method("world_pos"):
		var v: Variant = c.call("world_pos")
		if v is Vector2:
			return v
	if c is Node2D:
		return (c as Node2D).global_position
	return planet.center

## Harvests the nearest ripe plant within HARVEST_RANGE of `at` (defaults to the player /
## camera position). Returns {items: {resource: n}, hazard: type} (plus extra info keys).
func harvest(at: Vector2 = Vector2.INF) -> Dictionary:
	if planet == null:
		return {"items": {}, "hazard": ""}
	var target_pos := at
	if not is_finite(target_pos.x) or not is_finite(target_pos.y) or target_pos == Vector2.INF:
		target_pos = _user_position()
	var p := nearest_plant(target_pos)
	if p.is_empty():
		return {"items": {}, "hazard": ""}
	var hazard := str(p["hazard"])
	var items := {}
	var hv: Dictionary = p["harvest"]
	var res := str(hv.get("resource", ""))
	if res != "" and not DB.res(res).is_empty():
		var chance := float(hv.get("chance", 1.0))
		if TerrainGen.hash01(int(p["id"]), 91, 7) <= chance:
			items[res] = int(hv.get("amount", 1))
	p["harvested"] = true
	p["respawn"] = RESPAWN_TIME
	queue_redraw()
	_update_lights()
	var pp: Vector2 = p["pos"]
	Ev.emit("flora_harvested", {
		"planet": planet,
		"plant": p,
		"pos": pp,
		"items": items,
		"hazard": hazard,
		"species": p["species"],
		"kind": p["kind"],
	})
	return {"items": items, "hazard": hazard, "harvested": true, "species": p["species"], "kind": p["kind"], "pos": pp}

# --- drawing --------------------------------------------------------------------------------

func _add_disc(center: Vector2, r: float, col: Color, y_scale: float = 1.0) -> void:
	if r <= 0.1:
		return
	var v0 := _tri_pts.size()
	_tri_pts.append(center)
	_tri_cols.append(col)
	var ry := r * y_scale
	_tri_pts.append(Vector2(center.x + r, center.y))
	_tri_pts.append(Vector2(center.x + r * 0.7071, center.y + ry * 0.7071))
	_tri_pts.append(Vector2(center.x, center.y + ry))
	_tri_pts.append(Vector2(center.x - r * 0.7071, center.y + ry * 0.7071))
	_tri_pts.append(Vector2(center.x - r, center.y))
	_tri_pts.append(Vector2(center.x - r * 0.7071, center.y - ry * 0.7071))
	_tri_pts.append(Vector2(center.x, center.y - ry))
	_tri_pts.append(Vector2(center.x + r * 0.7071, center.y - ry * 0.7071))
	for _k in 8:
		_tri_cols.append(col)
	for i in 8:
		var a := v0 + 1 + i
		var b := v0 + 1 + ((i + 1) & 7)
		_tri_idx.append(v0)
		_tri_idx.append(a)
		_tri_idx.append(b)

func _add_seg(a: Vector2, b: Vector2, col: Color, width: float) -> void:
	var d := b - a
	var len_sq := d.length_squared()
	if len_sq < 1e-6:
		return
	var inv_l := (width * 0.5) / sqrt(len_sq)
	var nx := -d.y * inv_l
	var ny := d.x * inv_l
	var v0 := _tri_pts.size()
	_tri_pts.append(Vector2(a.x - nx, a.y - ny))
	_tri_pts.append(Vector2(b.x - nx, b.y - ny))
	_tri_pts.append(Vector2(b.x + nx, b.y + ny))
	_tri_pts.append(Vector2(a.x + nx, a.y + ny))
	_tri_cols.append(col)
	_tri_cols.append(col)
	_tri_cols.append(col)
	_tri_cols.append(col)
	_tri_idx.append(v0)
	_tri_idx.append(v0 + 1)
	_tri_idx.append(v0 + 2)
	_tri_idx.append(v0)
	_tri_idx.append(v0 + 2)
	_tri_idx.append(v0 + 3)

func _add_polyline(pts: PackedVector2Array, col: Color, width: float) -> void:
	for i in range(pts.size() - 1):
		_add_seg(pts[i], pts[i + 1], col, width)

func _add_quad(a: Vector2, b: Vector2, c: Vector2, d: Vector2, col: Color) -> void:
	var v0 := _tri_pts.size()
	_tri_pts.append(a)
	_tri_pts.append(b)
	_tri_pts.append(c)
	_tri_pts.append(d)
	_tri_cols.append(col)
	_tri_cols.append(col)
	_tri_cols.append(col)
	_tri_cols.append(col)
	_tri_idx.append(v0)
	_tri_idx.append(v0 + 1)
	_tri_idx.append(v0 + 2)
	_tri_idx.append(v0)
	_tri_idx.append(v0 + 2)
	_tri_idx.append(v0 + 3)

func _draw() -> void:
	if planet == null:
		return
	_tri_pts.clear()
	_tri_cols.clear()
	_tri_idx.clear()
	var off := planet.center
	var has_cull := _last_view.x > 0.0 and _last_center.x < 1e11
	var min_x := _last_center.x - _last_view.x * 0.5 - 48.0
	var max_x := _last_center.x + _last_view.x * 0.5 + 48.0
	var min_y := _last_center.y - _last_view.y * 0.5 - 48.0
	var max_y := _last_center.y + _last_view.y * 0.5 + 48.0
	for p_v: Variant in _active:
		var p: Dictionary = p_v
		if bool(p["harvested"]):
			continue
		var pos: Vector2 = p["pos"]
		if has_cull and (pos.x < min_x or pos.x > max_x or pos.y < min_y or pos.y > max_y):
			continue
		_draw_plant(p, pos - off)
	if not _tri_idx.is_empty():
		RenderingServer.canvas_item_add_triangle_array(
			get_canvas_item(), _tri_idx, _tri_pts, _tri_cols)

func _draw_plant(p: Dictionary, pos: Vector2) -> void:
	var s := float(p["size"])
	var col: Color = p["color"]
	var acc: Color = p["accent"]
	var shape := str(p["shape"])
	var sway := sin(_sway_time * 1.7 + float(p["phase"])) * s * 0.11
	_add_disc(pos + Vector2(0.0, s * 0.18), s * 0.42, _SHADOW_COL, 0.42)
	match shape:
		"fern":
			var tip := pos + Vector2(sway, -s * 0.95)
			_add_seg(pos, tip, col.darkened(0.2), 1.5)
			for i in 4:
				var t := float(i + 1) / 5.0
				var pt := pos.lerp(tip, t)
				var ll := s * 0.44 * (1.0 - t * 0.5)
				_add_seg(pt, pt + Vector2(-ll, -ll * 0.32), col.lightened(0.1), 1.5)
				_add_seg(pt, pt + Vector2(ll, -ll * 0.32), acc, 1.5)
			_add_disc(tip, 1.8, acc)
		"bloom":
			var top := pos + Vector2(sway, -s * 0.78)
			_add_seg(pos, top, col.darkened(0.25), 1.6)
			_add_seg(pos.lerp(top, 0.4), pos.lerp(top, 0.4) + Vector2(s * 0.3, -s * 0.12), col, 1.6)
			for i in 5:
				var ang := float(i) * TAU / 5.0 + float(p["rot"]) + sway * 0.05
				_add_disc(top + Vector2(cos(ang), sin(ang)) * s * 0.24, s * 0.2, col)
			_add_disc(top, s * 0.15, acc)
		"cap":
			var stem_top := pos + Vector2(sway * 0.7, -s * 0.55)
			_add_seg(pos, stem_top, Color(0.86, 0.82, 0.74), maxf(1.8, s * 0.17))
			_add_disc(stem_top, s * 0.46, col)
			_add_disc(stem_top + Vector2(-s * 0.16, -s * 0.14), s * 0.12, acc)
			_add_disc(stem_top + Vector2(s * 0.18, -s * 0.05), s * 0.09, acc)
			_add_disc(stem_top + Vector2(0.0, s * 0.16), s * 0.07, acc)
			_add_seg(stem_top + Vector2(-s * 0.42, s * 0.1), stem_top + Vector2(s * 0.42, s * 0.1), col.darkened(0.4), 1.4)
		"grass":
			for i in 5:
				var fx := float(i - 2)
				var bx := pos.x + fx * s * 0.13
				var tip := Vector2(bx + fx * s * 0.11 + sway * 0.8, pos.y - s * (0.66 + 0.09 * float((i * 7) % 3)))
				_add_seg(Vector2(bx, pos.y), tip, col.lerp(acc, float(i % 3) * 0.16), 1.6)
		"bulb":
			var btop := pos + Vector2(sway, -s * 0.7)
			_add_seg(pos, btop, col.darkened(0.2), 1.7)
			_add_disc(btop, s * 0.32, col)
			_add_disc(btop + Vector2(-s * 0.1, -s * 0.1), s * 0.12, acc)
			_add_seg(pos, pos + Vector2(-s * 0.3, -s * 0.16), col.darkened(0.05), 1.5)
			_add_seg(pos, pos + Vector2(s * 0.3, -s * 0.2), col.darkened(0.05), 1.5)
		"liana":
			var pts := PackedVector2Array([
				pos,
				pos + Vector2(sway * 0.3 - s * 0.14, -s * 0.35),
				pos + Vector2(sway * 0.6 + s * 0.12, -s * 0.72),
				pos + Vector2(sway + s * 0.04, -s * 1.08),
			])
			_add_polyline(pts, col.darkened(0.15), 2.0)
			for i in 4:
				var q := pts[1 + (i % 3)] if i < 3 else pts[3]
				var dir := -1.0 if i % 2 == 0 else 1.0
				_add_disc(q + Vector2(dir * s * 0.2, -s * 0.04), s * 0.13, acc if i % 2 == 0 else col.lightened(0.15))
		"bracket":
			_add_seg(pos, pos + Vector2(sway * 0.25, -s * 1.05), col.darkened(0.35), maxf(2.0, s * 0.2))
			for i in 3:
				var cy := pos.y - s * (0.28 + float(i) * 0.26)
				var cxp := pos.x + sway * (0.15 + float(i) * 0.12)
				_add_disc(Vector2(cxp, cy), s * (0.38 - float(i) * 0.06), col.lerp(acc, float(i) * 0.22))
		"pitcher":
			var ptop := pos + Vector2(sway, -s * 0.62)
			_add_seg(pos, ptop, col.darkened(0.25), 1.8)
			_add_disc(ptop + Vector2(s * 0.08, s * 0.2), s * 0.32, col)
			_add_disc(ptop + Vector2(s * 0.08, -s * 0.18), s * 0.18, acc)
			_add_seg(ptop + Vector2(s * 0.1, -s * 0.2), ptop + Vector2(s * 0.34, -s * 0.46), col.darkened(0.1), 1.8)
		"cactus":
			var top := pos + Vector2(sway * 0.4, -s * 0.9)
			_add_seg(pos + Vector2(0.0, -s * 0.12), top, col, maxf(4.0, s * 0.42))
			_add_disc(top, maxf(2.0, s * 0.21), col)
			_add_disc(pos + Vector2(0.0, -s * 0.12), maxf(2.0, s * 0.21), col)
			_add_seg(pos + Vector2(0.0, -s * 0.42), pos + Vector2(-s * 0.4, -s * 0.42), col.darkened(0.08), maxf(3.0, s * 0.2))
			_add_seg(pos + Vector2(-s * 0.4, -s * 0.42), pos + Vector2(-s * 0.4, -s * 0.68), col.darkened(0.08), maxf(3.0, s * 0.2))
			_add_seg(pos + Vector2(0.0, -s * 0.55), pos + Vector2(s * 0.36, -s * 0.55), col.darkened(0.08), maxf(3.0, s * 0.2))
			_add_seg(pos + Vector2(s * 0.36, -s * 0.55), pos + Vector2(s * 0.36, -s * 0.8), col.darkened(0.08), maxf(3.0, s * 0.2))
			_add_disc(top + Vector2(sway * 0.15, -s * 0.14), s * 0.15, acc)
			for i in 4:
				_add_disc(pos + Vector2(-s * 0.16 + float(i) * s * 0.1, -s * (0.25 + 0.16 * float(i % 2))), 1.0, acc.lightened(0.3))
		"berry":
			_add_disc(pos + Vector2(-s * 0.22, -s * 0.26), s * 0.32, col)
			_add_disc(pos + Vector2(s * 0.2, -s * 0.22), s * 0.3, col.darkened(0.08))
			_add_disc(pos + Vector2(0.0, -s * 0.46), s * 0.32, col.lightened(0.06))
			for i in 4:
				var bx2 := pos.x + (float(i) - 1.5) * s * 0.17 + sway * 0.3
				var by2 := pos.y - s * (0.3 + 0.14 * float((i * 5) % 3))
				_add_disc(Vector2(bx2, by2), s * 0.09, acc)
		"puff":
			var ptop2 := pos + Vector2(sway * 0.6, -s * 0.45)
			_add_seg(pos, ptop2, Color(0.8, 0.78, 0.72), 1.6)
			_add_disc(ptop2, s * 0.42, col)
			_add_disc(ptop2 + Vector2(-s * 0.14, -s * 0.12), s * 0.1, acc)
			_add_disc(ptop2 + Vector2(s * 0.16, s * 0.06), s * 0.08, acc)
		"thorn":
			_add_seg(pos, pos + Vector2(sway * 0.4, -s * 0.8), col, 2.4)
			for i in 5:
				var t2 := float(i + 1) / 6.0
				var q2 := pos.lerp(pos + Vector2(sway * 0.4, -s * 0.8), t2)
				var sd := 1.0 if i % 2 == 0 else -1.0
				_add_seg(q2, q2 + Vector2(sd * s * 0.3, -s * 0.14), acc, 1.6)
		"crystal":
			for i in 3:
				var offx := (float(i) - 1.0) * s * 0.3
				var hh := s * (1.0 if i == 1 else 0.68)
				var tipx := pos.x + offx + sway * (0.4 + float(i) * 0.2)
				var tipy := pos.y - hh
				var w := s * 0.17
				var basep := pos + Vector2(offx, -s * 0.05)
				_add_quad(basep + Vector2(-w, 0.0), basep + Vector2(w, 0.0), Vector2(tipx + w * 0.3, tipy + hh * 0.35), Vector2(tipx, tipy), col.darkened(0.1))
				_add_quad(basep, basep + Vector2(w, 0.0), Vector2(tipx + w * 0.3, tipy + hh * 0.35), Vector2(tipx, tipy), col.lightened(0.2))
				_add_seg(Vector2(tipx, tipy), Vector2(tipx, tipy + s * 0.16), acc, 1.6)
		"kelp":
			var pts3 := PackedVector2Array()
			for i in 6:
				var t3 := float(i) / 5.0
				pts3.append(pos + Vector2(sin(_sway_time * 1.4 + float(p["phase"]) + t3 * 2.4) * s * 0.28 * t3 + sway * t3, -s * 1.15 * t3))
			_add_polyline(pts3, col, 2.2)
			for i in 3:
				var q3 := pts3[1 + i]
				_add_disc(q3 + Vector2(s * 0.2, 0.0), s * 0.13, acc)
				_add_disc(q3 + Vector2(-s * 0.2, s * 0.05), s * 0.11, col.lightened(0.14))
		"vine":
			var pts4 := PackedVector2Array([
				pos + Vector2(-s * 0.4, 0.5 * s * 0.2),
				pos + Vector2(-s * 0.1, -s * 0.14 + sin(_sway_time + float(p["phase"])) * 1.2),
				pos + Vector2(s * 0.22, s * 0.06),
				pos + Vector2(s * 0.42, -s * 0.2),
			])
			_add_polyline(pts4, col, 2.2)
			for i in 3:
				_add_disc(pts4[i + 1], s * 0.1, acc)
				_add_seg(pts4[i + 1], pts4[i + 1] + Vector2(0.0, -s * 0.16), acc.lightened(0.2), 1.4)
		_:
			_add_disc(pos + Vector2(sway, -s * 0.4), s * 0.38, col)
			_add_disc(pos + Vector2(sway - s * 0.1, -s * 0.5), s * 0.12, acc)
	if bool(p["light"]):
		var glow_pos := pos + Vector2(0.0, -s * 0.5)
		_add_disc(glow_pos, s * 1.05, Color(acc.r, acc.g, acc.b, 0.08))
		_add_disc(glow_pos, s * 0.62, Color(acc.r, acc.g, acc.b, 0.14))
