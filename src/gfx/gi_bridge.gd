class_name GIBridge
extends Node
## Feeds the 2D radiance-cascade global illumination module (src/gfx/gi.gd) with the live game
## world: nearby vessels (hull parts as occluders, emissive parts and shield rings as emitters),
## cut-away interiors (solid tiles, room lights, glowing props and occupants), planet surface
## terrain (solid tiles plus glowing flora and the occasional creature) and brief FX flashes
## (explosions, lightning, shield hits).
##
## The bridge owns the GI on/off + quality mapping from Settings so Graphic presets behave:
##   High / Ultra -> GI.QUALITY_HIGH (unless the "gi" toggle is off)
##   Low / Medium -> GI.QUALITY_OFF
##   Custom       -> GI.QUALITY_LOW when the "gi" toggle is on, off otherwise
## It runs after GI has synced its own settings (created later in the same tree), so the mapping
## wins while GI.follow_settings stays true. When GI is inactive the bridge submits nothing at
## all: GI.clear_frame() is not even called every frame, `last_*` counters stay zero and the
## event handlers for FX flashes return immediately.
##
## All per-frame arrays are capped (MAX_OCCLUDERS occluder rects, MAX_EMITTERS emitters) and
## culled to a view rect 1.5 screen widths across, so the cost stays bounded in big fights.

const VIEW_MULT := 1.5
const MAX_OCCLUDERS := 900
const MAX_EMITTERS := 140
const MAX_VESSEL_PARTS := 700
const MAX_INTERIOR_TILES := 700
const MAX_TERRAIN_TILES := 700
const MAX_FLASHES := 24
const MAX_PART_EMITTERS_PER_VESSEL := 14
const MAX_FLORA_EMITTERS := 10
const MAX_CREATURE_EMITTERS := 4
const PLANET_RESCAN_FRAMES := 30
## Terrain occluders and glowing-flora emitters are static world data: scanning them every frame
## costs milliseconds in GDScript. Cache them for a padded view rect and refresh on movement,
## world edits (mined/built tiles), chunk streaming or every TERRAIN_CACHE_FRAMES frames.
const TERRAIN_CACHE_FRAMES := 20
const TERRAIN_CACHE_MARGIN := 192.0
const FLORA_CACHE_CANDIDATES := 30

## Parts that are visually light / see-through and should not block bounced light.
const NON_OCCLUDING: Dictionary = {
	"glass": true,
	"strut": true,
	"sensor": true,
	"logic_sensor": true,
	"logic_gate": true,
	"logic_timer": true,
}

const PART_EMIT_COLORS: Dictionary = {
	"power": Color(1.75, 0.82, 0.30),
	"propulsion": Color(0.45, 0.85, 1.65),
	"weapons": Color(1.55, 1.05, 0.45),
	"defense": Color(0.45, 1.05, 1.65),
	"logic": Color(0.35, 1.45, 0.65),
	"station": Color(1.55, 1.10, 0.55),
	"control": Color(0.35, 1.05, 1.15),
	"crew": Color(1.05, 1.0, 0.85),
	"utility": Color(0.55, 0.95, 0.85),
}
const PART_EMIT_FALLBACK := Color(0.55, 0.90, 1.00)
const SHIELD_RING := Color(0.16, 0.40, 0.80)
const SHIELD_RING_HIT := Color(0.55, 1.05, 2.00)
const ROOM_LIGHT := Color(0.60, 0.53, 0.40)

const PROP_EMITTERS: Dictionary = {
	"prop_terminal": Color(0.45, 1.15, 1.55),
	"prop_core": Color(1.65, 0.82, 0.32),
	"prop_helm": Color(0.40, 1.05, 1.15),
	"prop_turret": Color(1.35, 0.45, 0.35),
	"prop_bench": Color(1.25, 1.00, 0.65),
	"prop_counter": Color(1.20, 0.95, 0.62),
}

var gi: GI = null
var world_viewport: SubViewport = null
var camera: Camera2D = null

# --- introspection (tests / scenarios) -------------------------------------------------------
var last_occluders: int = 0
var last_emitters: int = 0
var last_vessels: int = 0
var last_interior_occluders: int = 0
var last_terrain_occluders: int = 0
var last_flash_emitters: int = 0
var frames_active: int = 0
var frames_skipped: int = 0

var _occ_left: int = 0
var _em_left: int = 0
var _had_frame: bool = false
var _flashes: Array[Dictionary] = []
var _planets: Array[Planet] = []
var _planet_scan_frame: int = -100000
var _settings_connected: bool = false
var _events_connected: bool = false
var _perf_connected: bool = false
var _terrain_cache: Dictionary = {}     # planet instance id -> cached scan result
var _perf_tier: int = 0
var _skip_parity: int = 0
var _deferred_delta: float = 0.0
## Introspection counters (tests / probe).
var terrain_cache_hits: int = 0
var terrain_cache_builds: int = 0
var terrain_tiles_scanned: int = 0

func _ready() -> void:
	process_priority = 50
	_connect_hooks()

func _exit_tree() -> void:
	if _settings_connected:
		Ev.off("settings_changed", _on_settings_changed)
		_settings_connected = false
	if _events_connected:
		Ev.off("fx_explosion", _on_fx_explosion)
		Ev.off("fx_lightning", _on_fx_lightning)
		Ev.off("part_damaged", _on_part_damaged)
		_events_connected = false
	if _perf_connected:
		Ev.off("perf_tier_changed", _on_perf_tier_changed)
		_perf_connected = false
	_flashes.clear()
	_planets.clear()
	_terrain_cache.clear()
	if gi != null and is_instance_valid(gi) and _had_frame:
		gi.clear_frame()
	_had_frame = false

func _connect_hooks() -> void:
	if not _settings_connected:
		Ev.on("settings_changed", _on_settings_changed)
		_settings_connected = true
	if not _events_connected:
		Ev.on("fx_explosion", _on_fx_explosion)
		Ev.on("fx_lightning", _on_fx_lightning)
		Ev.on("part_damaged", _on_part_damaged)
		_events_connected = true
	if not _perf_connected:
		Ev.on("perf_tier_changed", _on_perf_tier_changed)
		_perf_connected = true
	if Settings.has_method("get_perf_tier"):
		_perf_tier = int(Settings.get_perf_tier())

## Binds the bridge to a GI instance, its world viewport and the active world camera. Safe to
## call before or after the bridge enters the tree.
func setup(gi_node: GI, vp: SubViewport, cam: Camera2D) -> void:
	gi = gi_node
	world_viewport = vp
	camera = cam
	if is_inside_tree():
		_connect_hooks()
		sync_gi_settings()

## Reads Settings into the GI instance with the graphic-preset quality mapping.
func sync_gi_settings() -> void:
	if gi == null or not is_instance_valid(gi):
		return
	var want_q: int = gi_quality_for(str(Settings.get_value("gfx_preset")), bool(Settings.get_value("gi")),
		bool(Settings.get_value("ray_tracing")), bool(Settings.get_value("path_tracing")))
	if Settings.has_method("get_perf_tier"):
		_perf_tier = int(Settings.get_perf_tier())
	want_q = GI.perf_adjusted_quality(want_q, _perf_tier)
	var want_on: bool = want_q != GI.QUALITY_OFF
	if gi.enabled != want_on:
		gi.enabled = want_on
	if gi.quality != want_q:
		gi.quality = want_q

## Quality level for a preset + "gi" toggle pair (plus optional software ray/path tracing modes).
static func gi_quality_for(preset: String, gi_on: bool, ray_tracing: bool = false, path_tracing: bool = false) -> int:
	if not gi_on:
		return GI.QUALITY_OFF
	if path_tracing:
		return GI.QUALITY_PATH
	if ray_tracing:
		return GI.QUALITY_RT
	match preset:
		"High", "Ultra":
			return GI.QUALITY_HIGH
		"Low", "Medium":
			return GI.QUALITY_OFF
		_:
			return GI.QUALITY_LOW

## True while GI is active and accepting submissions this frame.
func feeding() -> bool:
	return gi != null and is_instance_valid(gi) and gi.enabled and gi.quality > GI.QUALITY_OFF and gi.is_active()

## Re-scans for Planet nodes immediately (tests / scenarios after adding a planet at runtime).
func refresh_planets() -> void:
	_planet_scan_frame = -100000
	_refresh_planets()

## Drops cached terrain/flora scans (call after teleporting or swapping the world).
func clear_terrain_cache() -> void:
	_terrain_cache.clear()
	if gi != null and is_instance_valid(gi) and gi.has_method("reset_history"):
		gi.call("reset_history")

func get_planets_tracked() -> int:
	return _planets.size()

func get_flash_count() -> int:
	return _flashes.size()

# --- frame -----------------------------------------------------------------------------------

func _process(delta: float) -> void:
	if gi == null or not is_instance_valid(gi):
		return
	if not feeding():
		if _had_frame:
			gi.clear_frame()
			_had_frame = false
		_reset_counters()
		if not _flashes.is_empty():
			_flashes.clear()
		frames_skipped += 1
		return
	# Skip redundant GDScript occluder/emitter scans on intermediate high-FPS frames between
	# 60 Hz GI ticks (GI keeps the previous frame's irradiance map with UV reprojection).
	if gi.has_method("wants_feed") and not bool(gi.call("wants_feed")):
		_deferred_delta += delta
		frames_skipped += 1
		return
	# Under adaptive load (tier >= 1) feed GI at half rate: the previous frame's submissions stay
	# in GI (clear_frame is only called on an active frame) so the overlay keeps its data.
	if _perf_tier >= 1:
		_skip_parity = (_skip_parity + 1) & 1
		if _skip_parity != 0:
			_deferred_delta += delta
			frames_skipped += 1
			return
	var vp: SubViewport = world_viewport
	if vp == null or not is_instance_valid(vp):
		return
	if vp.size.x < 8 or vp.size.y < 8:
		return
	var cam: Camera2D = null
	if vp.is_inside_tree():
		cam = vp.get_camera_2d()
	if cam == null or not is_instance_valid(cam):
		cam = camera
	if cam == null or not is_instance_valid(cam):
		cam = null
		return
	frames_active += 1
	_reset_counters()
	gi.clear_frame()
	_had_frame = true
	_occ_left = MAX_OCCLUDERS
	_em_left = MAX_EMITTERS

	# View rect in world px, 1.5 screens across, centred on the camera.
	var center: Vector2 = _camera_center(cam)
	var zoom: Vector2 = cam.zoom
	var zx: float = maxf(absf(zoom.x), 0.05)
	var zy: float = maxf(absf(zoom.y), 0.05)
	var view_size := Vector2(float(vp.size.x) / zx, float(vp.size.y) / zy)
	var view_rect := Rect2(center - view_size * (VIEW_MULT * 0.5), view_size * VIEW_MULT)

	var step_dt: float = delta + _deferred_delta
	_deferred_delta = 0.0
	_step_flashes(step_dt)
	_submit_vessels(view_rect)
	_refresh_planets()
	_submit_terrain(view_rect)
	_submit_flashes(view_rect)

func _reset_counters() -> void:
	last_occluders = 0
	last_emitters = 0
	last_vessels = 0
	last_interior_occluders = 0
	last_terrain_occluders = 0
	last_flash_emitters = 0

func _camera_center(cam: Camera2D) -> Vector2:
	if cam.has_method("view_center"):
		var v: Variant = cam.call("view_center")
		if v is Vector2:
			return v as Vector2
	if cam.is_inside_tree():
		return cam.get_screen_center_position()
	return cam.global_position

func _add_occ(xf: Transform2D, rect: Rect2) -> bool:
	if _occ_left <= 0:
		return false
	gi.add_occluder_rect(xf, rect)
	_occ_left -= 1
	last_occluders += 1
	return true

func _add_em(pos: Vector2, radius: float, color: Color) -> bool:
	if _em_left <= 0 or radius <= 0.0:
		return false
	gi.add_emitter(pos, radius, color)
	_em_left -= 1
	last_emitters += 1
	return true

# --- vessels ---------------------------------------------------------------------------------

func _submit_vessels(view_rect: Rect2) -> void:
	if not is_inside_tree():
		return
	var part_px := float(C.PART)
	for n_v: Node in get_tree().get_nodes_in_group("vessels"):
		if _occ_left <= 0 and _em_left <= 0:
			break
		if not (n_v is Vessel) or not is_instance_valid(n_v):
			continue
		var v: Vessel = n_v as Vessel
		if v.design == null or not v.is_inside_tree() or not v.is_visible_in_tree():
			continue
		if v.is_queued_for_deletion():
			continue
		var b: Rect2i = v.design.bounds()
		if b.size.x <= 0 or b.size.y <= 0:
			continue
		var w_px: float = float(b.size.x) * part_px
		var h_px: float = float(b.size.y) * part_px
		var xf: Transform2D = v.global_transform
		var local_c := Vector2((float(b.position.x) * part_px) + w_px * 0.5, (float(b.position.y) * part_px) + h_px * 0.5)
		var wc: Vector2 = xf * local_c
		var radius: float = 0.5 * sqrt(w_px * w_px + h_px * h_px)
		if not view_rect.grow(radius).has_point(wc):
			continue
		last_vessels += 1
		if v.interior_visible:
			_submit_interior(v, xf, view_rect)
		else:
			_submit_hull(v, xf, view_rect, wc, w_px, h_px)

func _submit_hull(v: Vessel, xf: Transform2D, view_rect: Rect2, center_w: Vector2, w_px: float, h_px: float) -> void:
	var d: ShipDesign = v.design
	if d == null:
		return
	var hp: Dictionary = v.hp
	var part_px := float(C.PART)
	var part_emitters: int = 0
	var processed: int = 0
	for uid_v: Variant in d.parts:
		if _occ_left <= 0 and (_em_left <= 0 or part_emitters >= MAX_PART_EMITTERS_PER_VESSEL):
			break
		processed += 1
		if processed > MAX_VESSEL_PARTS:
			break
		var uid: int = int(uid_v)
		if float(hp.get(uid, 0.0)) <= 0.0:
			continue
		var p: Dictionary = d.parts[uid_v]
		var def_id := str(p.get("def", ""))
		var rot := posmod(int(p.get("rot", 0)), 4)
		var cell: Vector2i = p.get("cell", Vector2i.ZERO)
		var size: Vector2i = DB.part_size(def_id, rot)
		var local_rect := Rect2(float(cell.x) * part_px, float(cell.y) * part_px,
			float(size.x) * part_px, float(size.y) * part_px)
		if _occ_left > 0 and not NON_OCCLUDING.has(def_id):
			_add_occ(xf, local_rect)
		if _em_left > 0 and part_emitters < MAX_PART_EMITTERS_PER_VESSEL:
			var def: Dictionary = DB.parts.get(def_id, {})
			if def.is_empty():
				continue
			var art_v: Variant = def.get("art", {})
			if art_v is Dictionary and bool((art_v as Dictionary).get("emissive", false)):
				var wp: Vector2 = xf * Vector2(
					local_rect.position.x + local_rect.size.x * 0.5,
					local_rect.position.y + local_rect.size.y * 0.5)
				if not view_rect.has_point(wp):
					continue
				var cat := str(def.get("cat", ""))
				var col_v: Variant = PART_EMIT_COLORS.get(cat, PART_EMIT_FALLBACK)
				var col: Color = col_v if col_v is Color else PART_EMIT_FALLBACK
				var em_radius: float = clampf(float(maxi(size.x, size.y)) * 21.0, 22.0, 58.0)
				if _add_em(wp, em_radius, col):
					part_emitters += 1
	# Soft shield ring glow around shielded vessels; flares up briefly after the shield is hit.
	if _em_left > 0 and v.shield > 0.0 and view_rect.has_point(center_w):
		var cap: float = float(v.stats.get("shield_cap", 0.0))
		if cap > 0.0:
			var col_s: Color = SHIELD_RING
			if v.shield < cap - 0.5:
				col_s = SHIELD_RING_HIT
			var rad_s: float = clampf(maxf(w_px, h_px) * 0.55, 34.0, 180.0)
			_add_em(center_w, rad_s, col_s)

# --- interiors -------------------------------------------------------------------------------

func _submit_interior(v: Vessel, xf: Transform2D, view_rect: Rect2) -> void:
	var inter: ShipInterior = v.get_interior()
	if inter == null or inter.size.x <= 0 or inter.size.y <= 0:
		return
	var ts := float(C.ITILE)
	# Transform the world view rect into the vessel's local frame (AABB of its four corners).
	var inv: Transform2D = xf.affine_inverse()
	var corners: Array[Vector2] = [
		view_rect.position,
		Vector2(view_rect.end.x, view_rect.position.y),
		view_rect.end,
		Vector2(view_rect.position.x, view_rect.end.y),
	]
	var min_l := Vector2(INF, INF)
	var max_l := Vector2(-INF, -INF)
	for c: Vector2 in corners:
		var lp: Vector2 = inv * c
		min_l = Vector2(minf(min_l.x, lp.x), minf(min_l.y, lp.y))
		max_l = Vector2(maxf(max_l.x, lp.x), maxf(max_l.y, lp.y))
	var tx0: int = maxi(inter.origin.x, floori(min_l.x / ts))
	var ty0: int = maxi(inter.origin.y, floori(min_l.y / ts))
	var tx1: int = mini(inter.origin.x + inter.size.x - 1, floori(max_l.x / ts))
	var ty1: int = mini(inter.origin.y + inter.size.y - 1, floori(max_l.y / ts))

	# Solid tiles (walls, machines, consoles, crates) as occluders.
	var scanned: int = 0
	for ty: int in range(ty0, ty1 + 1):
		if _occ_left <= 0 or scanned >= MAX_INTERIOR_TILES:
			break
		for tx: int in range(tx0, tx1 + 1):
			if _occ_left <= 0 or scanned >= MAX_INTERIOR_TILES:
				break
			scanned += 1
			var t := Vector2i(tx, ty)
			if not inter.is_solid(t):
				continue
			var tid: int = inter.tile_id_raw(t)
			if (TileWorld.flags_of(tid) & C.T_GLASS) != 0:
				continue
			if _add_occ(xf, Rect2(float(tx) * ts, float(ty) * ts, ts, ts)):
				last_interior_occluders += 1

	# Room lights: soft warm glow at the centre of visible, lit rooms.
	var room_em: int = 0
	for rid_v: Variant in inter.rooms:
		if _em_left <= 0 or room_em >= 10:
			break
		var rid: int = int(rid_v)
		if not bool(inter.visible_rooms.get(rid, false)):
			continue
		var room_v: Variant = inter.rooms[rid_v]
		if not (room_v is Dictionary):
			continue
		var room: Dictionary = room_v
		if not bool(room.get("lit", true)) or bool(room.get("breached", false)):
			continue
		var c_v: Variant = room.get("center", Vector2.ZERO)
		if not (c_v is Vector2):
			continue
		var wc: Vector2 = xf * (c_v as Vector2)
		if not view_rect.has_point(wc):
			continue
		var b_v: Variant = room.get("bounds", Rect2i(0, 0, 1, 1))
		var b: Rect2i = b_v if b_v is Rect2i else Rect2i(0, 0, 1, 1)
		var rad: float = clampf(float(maxi(b.size.x, b.size.y)) * ts * 0.55, 24.0, 150.0)
		if _add_em(wc, rad, ROOM_LIGHT):
			room_em += 1

	# Props (terminals, cores, helms, turrets, benches) in visible rooms.
	var prop_em: int = 0
	for prop_v: Variant in inter.props:
		if _em_left <= 0 or prop_em >= 16:
			break
		if not (prop_v is Dictionary):
			continue
		var prop: Dictionary = prop_v
		var kind := str(prop.get("kind", ""))
		if not PROP_EMITTERS.has(kind):
			continue
		var rid_p: int = int(prop.get("room", -1))
		if not bool(inter.visible_rooms.get(rid_p, false)):
			continue
		var tile_v: Variant = prop.get("tile", Vector2i.ZERO)
		var tile: Vector2i = tile_v if tile_v is Vector2i else Vector2i.ZERO
		if tile.x < tx0 or tile.x > tx1 or tile.y < ty0 or tile.y > ty1:
			continue
		var wp: Vector2 = xf * Vector2((float(tile.x) + 0.5) * ts, (float(tile.y) + 0.5) * ts)
		if not view_rect.has_point(wp):
			continue
		var col_v: Variant = PROP_EMITTERS.get(kind, null)
		var col: Color = col_v if col_v is Color else Color(0.55, 0.95, 1.0)
		if _add_em(wp, 22.0, col):
			prop_em += 1

	# Occupants (the player character, crew, civilians) cast a small warm glow.
	var occ_em: int = 0
	for occ_v: Variant in inter.occupants:
		if _em_left <= 0 or occ_em >= 8:
			break
		if not (occ_v is Object):
			continue
		var obj: Object = occ_v as Object
		if not is_instance_valid(obj):
			continue
		var ip_v: Variant = obj.get("interior_pos")
		if not (ip_v is Vector2):
			continue
		var ip: Vector2 = ip_v
		var wp2: Vector2 = xf * ip
		if not view_rect.has_point(wp2):
			continue
		if _add_em(wp2, 18.0, Color(1.20, 1.02, 0.78)):
			occ_em += 1

# --- planets / terrain -----------------------------------------------------------------------

func _refresh_planets() -> void:
	var frame: int = Engine.get_process_frames()
	if frame - _planet_scan_frame < PLANET_RESCAN_FRAMES and not _planets.is_empty():
		return
	# Also refresh early if every tracked planet was freed.
	if not _planets.is_empty() and frame - _planet_scan_frame < PLANET_RESCAN_FRAMES:
		var any_live: bool = false
		for p_v: Planet in _planets:
			if p_v != null and is_instance_valid(p_v):
				any_live = true
				break
		if any_live:
			return
	_planet_scan_frame = frame
	_planets.clear()
	if world_viewport == null or not is_instance_valid(world_viewport):
		return
	_scan_planets(world_viewport)
	_prune_terrain_cache()

func _scan_planets(node: Node) -> void:
	var kids: Array[Node] = node.get_children()
	for ch: Node in kids:
		if ch is Planet:
			_planets.append(ch as Planet)
		elif ch != self:
			_scan_planets(ch)

func _submit_terrain(view_rect: Rect2) -> void:
	if _planets.is_empty():
		return
	for p_v: Planet in _planets:
		if _occ_left <= 0 and _em_left <= 0:
			break
		if p_v == null or not is_instance_valid(p_v):
			continue
		if p_v.view_mode == Planet.VIEW_ORBIT or not p_v.camera_in_range:
			continue
		if p_v.world == null or p_v.gen == null:
			continue
		_submit_planet(p_v, view_rect)

func _on_perf_tier_changed(data: Dictionary) -> void:
	_perf_tier = int(data.get("tier", _perf_tier))
	_skip_parity = 0
	sync_gi_settings()

func _prune_terrain_cache() -> void:
	if _terrain_cache.is_empty():
		return
	var live: Dictionary = {}
	for p_v: Planet in _planets:
		if p_v != null and is_instance_valid(p_v):
			var id: int = p_v.get_instance_id()
			if _terrain_cache.has(id):
				live[id] = _terrain_cache[id]
	_terrain_cache = live

## Returns {cover, frame, revision, surface, rects, flora} for a planet, reusing the cached scan
## whenever the padded cover still contains the view, the tile world is unchanged and the cache
## entry is fresh. Terrain rects are world-space Rect2s; flora entries carry {plant, pos, radius,
## color} and are re-validated against `harvested` on every frame.
func _terrain_entry(p: Planet, view_rect: Rect2) -> Dictionary:
	var pid: int = p.get_instance_id()
	var surface: bool = p.view_mode == Planet.VIEW_SURFACE
	var revision: int = p.world.get_revision() if p.world.has_method("get_revision") else 0
	var key: Dictionary = _terrain_cache.get(pid, {})
	if not key.is_empty():
		var cover: Rect2 = key["cover"]
		if key["revision"] == revision and key["surface"] == surface and cover.encloses(view_rect) \
				and (Engine.get_process_frames() - int(key["frame"])) < TERRAIN_CACHE_FRAMES:
			terrain_cache_hits += 1
			return key
	# --- rebuild ---
	var cover_new: Rect2 = view_rect.grow(TERRAIN_CACHE_MARGIN)
	var ts: float = Planet.TILE_PX
	var origin: Vector2 = p.gen.origin
	var wt0 := Vector2i(floori((cover_new.position.x - origin.x) / ts), floori((cover_new.position.y - origin.y) / ts))
	var wt1 := Vector2i(floori((cover_new.end.x - origin.x) / ts), floori((cover_new.end.y - origin.y) / ts))
	var rects: Array[Rect2] = []
	var scanned: int = 0
	var world: TileWorld = p.world
	for ty: int in range(wt0.y, wt1.y + 1):
		if scanned >= MAX_TERRAIN_TILES:
			break
		for tx: int in range(wt0.x, wt1.x + 1):
			if scanned >= MAX_TERRAIN_TILES:
				break
			scanned += 1
			if not world.has_chunk(world.chunk_of(tx, ty)):
				continue
			var tid: int = world.get_tile(tx, ty)
			if tid <= 0:
				continue
			var flags: int = TileWorld.flags_of(tid)
			if (flags & C.T_SOLID) == 0 or (flags & C.T_GLASS) != 0:
				continue
			rects.append(Rect2(origin + Vector2(float(tx) * ts, float(ty) * ts), Vector2(ts, ts)))
	terrain_tiles_scanned = scanned
	var flora_out: Array = []
	if surface and p.flora != null:
		var plants: Array = p.flora.get_plants()
		var limit: int = MAX_FLORA_EMITTERS * 3
		for pl_v: Variant in plants:
			if flora_out.size() >= limit:
				break
			if not (pl_v is Dictionary):
				continue
			var pl: Dictionary = pl_v
			if bool(pl.get("harvested", false)) or not bool(pl.get("light", false)):
				continue
			var pos_v: Variant = pl.get("pos", Vector2.ZERO)
			if not (pos_v is Vector2):
				continue
			var pos: Vector2 = pos_v
			if not cover_new.has_point(pos):
				continue
			var acc_v: Variant = pl.get("accent", Color(0.80, 0.95, 0.70))
			var acc: Color = acc_v if acc_v is Color else Color(0.80, 0.95, 0.70)
			var col := Color(acc.r * 1.6 + 0.15, acc.g * 1.6 + 0.15, acc.b * 1.6 + 0.15)
			var sz: float = float(pl.get("size", 12.0))
			flora_out.append({"plant": pl, "pos": pos, "radius": clampf(sz * 0.9, 14.0, 38.0), "color": col})
	var entry := {
		"cover": cover_new,
		"frame": Engine.get_process_frames(),
		"revision": revision,
		"surface": surface,
		"rects": rects,
		"flora": flora_out,
	}
	_terrain_cache[pid] = entry
	terrain_cache_builds += 1
	return entry

func _submit_planet(p: Planet, view_rect: Rect2) -> void:
	var entry: Dictionary = _terrain_entry(p, view_rect)
	var rects: Array = entry["rects"]
	if _occ_left > 0:
		for r_v: Variant in rects:
			if _occ_left <= 0:
				break
			var r: Rect2 = r_v
			if _add_occ(Transform2D.IDENTITY, r):
				last_terrain_occluders += 1
	if p.view_mode != Planet.VIEW_SURFACE:
		return
	# Glowing flora (rare, capped). The candidate list is cached; harvested flags are live.
	if _em_left > 0:
		var flora_em: int = 0
		var flora_list: Array = entry["flora"]
		for f_v: Variant in flora_list:
			if _em_left <= 0 or flora_em >= MAX_FLORA_EMITTERS:
				break
			var f: Dictionary = f_v
			var pl: Dictionary = f["plant"]
			if bool(pl.get("harvested", false)):
				continue
			var pos: Vector2 = f["pos"]
			if not view_rect.has_point(pos):
				continue
			if _add_em(pos, float(f["radius"]), f["color"]):
				flora_em += 1
	# Creatures: dim accent glow, at most a handful near the camera.
	if not p.creatures.is_empty() and _em_left > 0:
		var cr_em: int = 0
		for c_v: Creature in p.creatures:
			if _em_left <= 0 or cr_em >= MAX_CREATURE_EMITTERS:
				break
			if c_v == null or not is_instance_valid(c_v):
				continue
			if not c_v.alive or not c_v.active:
				continue
			if not view_rect.has_point(c_v.world_pos):
				continue
			var acc2: Color = c_v.accent
			var col2 := Color(acc2.r * 0.9, acc2.g * 0.9, acc2.b * 0.9)
			if _add_em(c_v.world_pos, clampf(c_v.size * 1.6, 12.0, 30.0), col2):
				cr_em += 1

# --- FX flashes ------------------------------------------------------------------------------

func _step_flashes(delta: float) -> void:
	if _flashes.is_empty():
		return
	var i: int = _flashes.size() - 1
	while i >= 0:
		var f: Dictionary = _flashes[i]
		var ttl: float = float(f["ttl"]) - delta
		if ttl <= 0.0:
			_flashes.remove_at(i)
		else:
			f["ttl"] = ttl
		i -= 1

func _submit_flashes(view_rect: Rect2) -> void:
	for f_v: Dictionary in _flashes:
		if _em_left <= 0:
			break
		var pos_v: Variant = f_v.get("pos", Vector2.ZERO)
		if not (pos_v is Vector2):
			continue
		var pos: Vector2 = pos_v
		if not view_rect.has_point(pos):
			continue
		var life: float = maxf(float(f_v.get("life", 0.1)), 0.001)
		var k: float = clampf(float(f_v.get("ttl", 0.0)) / life, 0.0, 1.0)
		var c_v: Variant = f_v.get("color", Color.WHITE)
		var c: Color = c_v if c_v is Color else Color.WHITE
		var col := Color(c.r * k, c.g * k, c.b * k)
		var radius: float = float(f_v.get("radius", 80.0))
		if _add_em(pos, radius * (0.7 + 0.3 * k), col):
			last_flash_emitters += 1

func _push_flash(pos: Vector2, radius: float, color: Color, ttl: float) -> void:
	if _flashes.size() >= MAX_FLASHES:
		_flashes.remove_at(0)
	_flashes.append({"pos": pos, "radius": radius, "color": color, "ttl": ttl, "life": ttl})

func _on_fx_explosion(data: Dictionary) -> void:
	if not feeding():
		return
	var pos_v: Variant = data.get("pos", null)
	if not (pos_v is Vector2):
		return
	var size: float = 1.0
	var sv: Variant = data.get("size", 1.0)
	if sv is float or sv is int:
		size = float(sv)
	if size > 6.0:
		size = clampf(size / 64.0, 0.35, 3.2)
	var u: float = clampf(size, 0.12, 6.0)
	_push_flash(pos_v as Vector2, clampf(70.0 * u * 1.8, 45.0, 520.0), Color(2.30, 1.35, 0.50), 0.20 + 0.04 * u)

func _on_fx_lightning(data: Dictionary) -> void:
	if not feeding():
		return
	var a_v: Variant = data.get("from", null)
	var b_v: Variant = data.get("to", null)
	if not (a_v is Vector2) or not (b_v is Vector2):
		return
	var mid: Vector2 = ((a_v as Vector2) + (b_v as Vector2)) * 0.5
	_push_flash(mid, 150.0, Color(0.80, 1.20, 2.20), 0.14)

func _on_part_damaged(data: Dictionary) -> void:
	if not feeding():
		return
	if not bool(data.get("shield", false)):
		return
	var pos_v: Variant = data.get("pos", null)
	if not (pos_v is Vector2):
		return
	_push_flash(pos_v as Vector2, 90.0, Color(0.65, 1.25, 2.10), 0.12)

func _on_settings_changed(_data: Dictionary) -> void:
	sync_gi_settings()
