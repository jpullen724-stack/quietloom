extends Node
## Texture registry. Static art is baked to assets/generated/*.png by tools/bake_art.gd and loaded
## here at start; planet-specific sprites are generated at runtime and cached with register().
## Owned by the art worker. Contract (other modules may rely on it):
##   Art.tex(name) -> Texture2D                  never null (checker fallback)
##   Art.has(name) -> bool
##   Art.register(name, texture)                 runtime cache
##   Art.part_tex(def_id, rot) -> CanvasTexture  albedo + normal for a ship part (fallback plate)
##   Art.part_rect(def_id, rot) -> Rect2         region inside the part atlas (atlas pixels)
##   Art.part_emissive(def_id, rot) -> Texture2D shared additive emissive atlas, or null when the
##                                               part has no glowing features (or is unknown)
##   Art.icon(name) -> Texture2D                 16x16 UI icon (looks up "icon:" + name)
##   Art.fx(name) -> Texture2D                   shorthand for tex("fx_" + name)
##   Art.paint_color(i) -> Color                 hull paint palette (8 colours, index wraps)
##   Art.interior_tex() -> CanvasTexture         shared 16x16 interior tile atlas (albedo + normal)
##   Art.interior_rect(key) -> Rect2             16x16 region of an interior tile key in atlas px
##   Art.character_tex(kind, frame) -> CanvasTexture  shared 12x12 character atlas (albedo + normal)
##   Art.character_rect(kind, frame) -> Rect2    12x12 region of a character frame (unknown kind ->
##                                               "civilian"; frame wraps over the 3 baked frames)
## Extras: Art.paint_accent(i) -> Color (secondary faction accent), Art.paint_count() -> int,
##         Art.interior_emissive(key) -> Texture2D (shared additive emissive tile atlas, or null
##         when the tile is unknown or has no glowing pixels), Art.interior_has_emissive(key) -> bool,
##         Art.interior_size, Art.character_size,
##         Art.reload() -> void (re-read everything from disk), Art.load_ms, Art.atlas_size.
##
## Ship-part drawing: draw `Art.part_tex(id, rot)` clipped to `Art.part_rect(id, rot)`; the returned
## CanvasTexture already carries diffuse + normal maps, so 2D lights shade it. Draw the emissive
## layer on top with CanvasItemMaterial.BLEND_MODE_ADD clipped to the same rect when
## `Art.part_emissive(id, rot)` is non-null. Four rotations are baked, so rot 0..3 never needs
## runtime rotation.
##
## Interior drawing: each baked tile is 16x16 px (`INTERIOR_TILE`) and is `Art.interior_rect(key)`
## inside `Art.interior_tex()`, drawn into an 8x8 world-unit cell (C.ITILE) with nearest sampling:
## `draw_texture_rect_region(Art.interior_tex(), Rect2(tx * 8, ty * 8, 8, 8), Art.interior_rect(key), tint)`.
## Characters: `Art.character_rect(kind, frame)` inside `Art.character_tex(kind, frame)` (12x12).

const GEN_DIR := "res://assets/generated/"
const PARTS_MANIFEST := "res://assets/generated/parts_atlas.json"
const INTERIOR_MANIFEST := "res://assets/generated/interior_atlas.json"
const CHARACTER_MANIFEST := "res://assets/generated/characters_atlas.json"
const ICON_MANIFEST := "res://assets/generated/icons/icons.json"
const ICON_PREFIX := "icon:"
const FALLBACK_RECT := Rect2(0, 0, 32, 32)
const INTERIOR_TILE := 16
const CHARACTER_CELL := 12
const CHARACTER_FRAMES := 3
const UNKNOWN_CHARACTER := "civilian"
const UNKNOWN_TILE := "tile_unknown"
const FALLBACK_INTERIOR_RECT := Rect2(0, 0, 16, 16)
const FALLBACK_CHARACTER_RECT := Rect2(0, 0, 12, 12)

## Large 4K painted backdrops are loaded lazily on first use so startup stays fast (the 4K PNGs
## are several MB each; pixel-art atlases/icons are tiny and load immediately).
const LAZY_TEXTURES: PackedStringArray = ["bg_nebula_a", "bg_nebula_b", "bg_nebula_c"]

## Regular textures baked into assets/generated/<name>.png.
const TEXTURE_NAMES: PackedStringArray = [
	"bg_stars_far", "bg_stars_near", "bg_nebula_a", "bg_nebula_b", "bg_nebula_c",
	"fx_glow", "fx_glow_hard", "fx_ring", "fx_smoke", "fx_spark", "fx_plume", "fx_shield",
	"fx_debris_0", "fx_debris_1", "fx_debris_2", "fx_debris_3", "fx_flare", "fx_star",
	"light_radial", "light_cone", "white", "reticle", "cursor_aim",
]

## Hull paint palette, indexed by ShipDesign.paint (0..7).
const PAINT_COLORS := [
	Color(0.86, 0.95, 0.92),   # 0 player: white-teal
	Color(0.36, 0.62, 0.92),   # 1 Meridian Compact: blue
	Color(0.86, 0.27, 0.23),   # 2 Rust Choir (pirates): red
	Color(0.62, 0.78, 0.31),   # 3 Vael: green-gold
	Color(0.62, 0.44, 0.88),   # 4 Korrun: violet
	Color(0.24, 0.22, 0.25),   # 5 machine swarm: near-black
	Color(0.72, 0.74, 0.78),   # 6 neutral grey
	Color(0.96, 0.77, 0.32),   # 7 gold
]
const PAINT_ACCENTS := [
	Color(0.25, 0.8, 0.75),    # 0 teal
	Color(0.78, 0.9, 1.0),     # 1 pale blue
	Color(1.0, 0.58, 0.28),    # 2 ember orange
	Color(0.95, 0.8, 0.35),    # 3 gold
	Color(0.86, 0.66, 1.0),    # 4 pale violet
	Color(1.0, 0.55, 0.15),    # 5 swarm orange
	Color(0.55, 0.58, 0.62),   # 6 gunmetal
	Color(1.0, 0.9, 0.56),     # 7 pale gold
]

var _tex: Dictionary = {}
var _part_rects: Dictionary = {}       # def_id -> Array[Rect2] (4 entries, rot 0..3)
var _part_glow: Dictionary = {}        # def_id -> bool (has emissive content)
var _parts_canvas: CanvasTexture = null
var _parts_data: PackedByteArray = PackedByteArray()
var _parts_data_w: int = 0
var _emissive_canvas: CanvasTexture = null
var atlas_size: Vector2i = Vector2i.ZERO
var interior_size: Vector2i = Vector2i.ZERO
var character_size: Vector2i = Vector2i.ZERO
var load_ms: float = 0.0

var _interior_canvas: CanvasTexture = null
var _interior_emissive: CanvasTexture = null
var _interior_rects: Dictionary = {}     # tile key -> Rect2 (16x16)
var _interior_glow: Dictionary = {}      # tile key -> bool (has emissive pixels)
var _interior_unknown_rect: Rect2 = FALLBACK_INTERIOR_RECT
var _char_canvas: CanvasTexture = null
var _char_rects: Dictionary = {}         # kind -> Array[Rect2] (3 frames, 12x12)

var _fb: ImageTexture = null
var _fb_canvas: CanvasTexture = null
var _fb_interior: CanvasTexture = null
var _fb_character: CanvasTexture = null

func _ready() -> void:
	_load_all()

func register(tex_name: String, tex: Texture2D) -> void:
	_tex[tex_name] = tex

func has(tex_name: String) -> bool:
	if _tex.has(tex_name):
		return true
	if LAZY_TEXTURES.has(tex_name):
		return ResourceLoader.exists(GEN_DIR + tex_name + ".png")
	return false

func tex(tex_name: String) -> Texture2D:
	if _tex.has(tex_name):
		return _tex[tex_name]
	if LAZY_TEXTURES.has(tex_name):
		var lazy: Texture2D = _load_tex(GEN_DIR + tex_name + ".png")
		if lazy != null:
			_tex[tex_name] = lazy
			return lazy
	return _fallback()

func icon(icon_name: String) -> Texture2D:
	return tex(ICON_PREFIX + icon_name)

func fx(fx_name: String) -> Texture2D:
	return tex("fx_" + fx_name)

## Hull paint colour for palette index i (wraps around the 8-colour palette).
func paint_color(i: int) -> Color:
	return PAINT_COLORS[posmod(i, PAINT_COLORS.size())]

## Optional secondary accent colour paired with paint_color(i).
func paint_accent(i: int) -> Color:
	return PAINT_ACCENTS[posmod(i, PAINT_ACCENTS.size())]

func paint_count() -> int:
	return PAINT_COLORS.size()

## Shared atlas CanvasTexture (diffuse + normal) for a known ship part; fallback plate otherwise.
func part_tex(def_id: String, _rot: int) -> CanvasTexture:
	if _parts_canvas != null and _part_rects.has(def_id):
		return _parts_canvas
	return _fallback_canvas()

## Region of `def_id` at rotation `rot` inside the part atlas, in atlas pixels.
## Unknown parts (or a missing atlas) return a 32x32 rect matching the fallback plate.
## Raw RGBA8 bytes + width of the part albedo atlas, used to build per-vessel ink silhouettes.
func parts_data() -> PackedByteArray:
	return _parts_data

func parts_data_width() -> int:
	return _parts_data_w

func part_rect(def_id: String, rot: int) -> Rect2:
	if _part_rects.has(def_id):
		var arr: Array = _part_rects[def_id]
		return arr[posmod(rot, 4)]
	return FALLBACK_RECT

## Shared emissive atlas texture (draw additively, clipped to part_rect) or null.
func part_emissive(def_id: String, _rot: int) -> Texture2D:
	if _emissive_canvas != null and bool(_part_glow.get(def_id, false)):
		return _emissive_canvas
	return null

## Shared interior tile atlas (albedo + normal, 16x16 tiles, 1 px padding). Never null: a neutral
## 16x16 canvas is returned when the baked atlas is missing.
func interior_tex() -> CanvasTexture:
	if _interior_canvas != null:
		return _interior_canvas
	return _interior_fallback()

## Region of tile `tile_key` inside the interior atlas, in atlas pixels (always 16x16).
## Unknown keys return the neutral tile rect (0,0,16,16 when the atlas is missing).
func interior_rect(tile_key: String) -> Rect2:
	if _interior_rects.has(tile_key):
		return _interior_rects[tile_key] as Rect2
	return _interior_unknown_rect

## Shared emissive atlas for interior tiles (draw additively, clipped to interior_rect), or null
## when `tile_key` is unknown or has no glowing pixels (screens, strips, cores).
func interior_emissive(tile_key: String) -> Texture2D:
	if _interior_emissive != null and bool(_interior_glow.get(tile_key, false)):
		return _interior_emissive
	return null

## True when `tile_key` is a known interior tile with emissive pixels.
func interior_has_emissive(tile_key: String) -> bool:
	return bool(_interior_glow.get(tile_key, false))

## Shared character atlas CanvasTexture (albedo + normal, 12x12 frames). Never null: an unknown
## kind uses the "civilian" sprites of the shared atlas, a missing atlas a neutral silhouette.
func character_tex(kind: String, _frame: int) -> CanvasTexture:
	if _char_canvas != null and _char_rects.has(kind):
		return _char_canvas
	if _char_canvas != null and _char_rects.has(UNKNOWN_CHARACTER):
		return _char_canvas
	return _character_fallback()

## Region of character `kind` frame 0..2 inside the character atlas, in atlas pixels (12x12).
## Unknown kinds fall back to "civilian"; frames wrap over the baked frames.
func character_rect(kind: String, frame: int) -> Rect2:
	var arr: Variant = _char_rects.get(kind, null)
	if arr == null:
		arr = _char_rects.get(UNKNOWN_CHARACTER, null)
	if arr is Array and not (arr as Array).is_empty():
		var rects: Array = arr
		return rects[posmod(frame, rects.size())] as Rect2
	return FALLBACK_CHARACTER_RECT

## Re-reads every baked texture and manifest from disk (e.g. after re-running the bake tool).
func reload() -> void:
	_tex.clear()
	_part_rects.clear()
	_part_glow.clear()
	_parts_canvas = null
	_parts_data = PackedByteArray()
	_parts_data_w = 0
	_emissive_canvas = null
	atlas_size = Vector2i.ZERO
	_load_all()

# ------------------------------------------------------------------ loading

func _load_all() -> void:
	var t0: int = Time.get_ticks_usec()
	for tex_name: String in TEXTURE_NAMES:
		if LAZY_TEXTURES.has(tex_name):
			continue
		var t: Texture2D = _load_tex(GEN_DIR + tex_name + ".png")
		if t != null:
			_tex[tex_name] = t
	# Icons: names come from the baked list so exported builds need no directory scanning.
	var icon_names: Array = _read_json(ICON_MANIFEST).get("names", [])
	for icon_name: Variant in icon_names:
		var n: String = str(icon_name)
		var it: Texture2D = _load_tex(GEN_DIR + "icons/icon_" + n + ".png")
		if it != null:
			_tex[ICON_PREFIX + n] = it
	_load_parts()
	_load_interior()
	_load_characters()
	load_ms = float(Time.get_ticks_usec() - t0) / 1000.0

func _load_parts() -> void:
	var manifest: Dictionary = _read_json(PARTS_MANIFEST)
	if manifest.is_empty():
		return
	var albedo: Texture2D = _load_tex(GEN_DIR + "parts.png")
	if albedo == null:
		return
	_parts_data = PackedByteArray()
	_parts_data_w = 0
	var alb_img: Image = albedo.get_image()
	if alb_img != null:
		if alb_img.get_format() != Image.FORMAT_RGBA8:
			alb_img.convert(Image.FORMAT_RGBA8)
		_parts_data = alb_img.get_data()
		_parts_data_w = alb_img.get_width()
	var normal: Texture2D = _load_tex(GEN_DIR + "parts_n.png")
	var emissive: Texture2D = _load_tex(GEN_DIR + "parts_e.png")
	_parts_canvas = CanvasTexture.new()
	_parts_canvas.diffuse_texture = albedo
	if normal != null:
		_parts_canvas.normal_texture = normal
	if emissive != null:
		_emissive_canvas = CanvasTexture.new()
		_emissive_canvas.diffuse_texture = emissive
	var meta: Dictionary = manifest.get("_meta", {})
	if meta.has("size"):
		var sz: Array = meta["size"]
		if sz.size() == 2:
			atlas_size = Vector2i(int(sz[0]), int(sz[1]))
	var glow: Dictionary = meta.get("emissive", {})
	for key: Variant in manifest:
		var id: String = str(key)
		if id.begins_with("_"):
			continue
		var arr: Variant = manifest[key]
		if not (arr is Array) or (arr as Array).size() != 4:
			continue
		var rects: Array = []
		for r: Variant in arr:
			if r is Array and (r as Array).size() == 4:
				var ra: Array = r
				rects.append(Rect2(float(ra[0]), float(ra[1]), float(ra[2]), float(ra[3])))
			else:
				rects.append(FALLBACK_RECT)
		if rects.size() == 4:
			_part_rects[id] = rects
			_part_glow[id] = bool(glow.get(id, false))

func _load_interior() -> void:
	_interior_canvas = null
	_interior_emissive = null
	_interior_rects.clear()
	_interior_glow.clear()
	_interior_unknown_rect = FALLBACK_INTERIOR_RECT
	interior_size = Vector2i.ZERO
	var manifest: Dictionary = _read_json(INTERIOR_MANIFEST)
	if manifest.is_empty():
		return
	var albedo: Texture2D = _load_tex(GEN_DIR + "interior.png")
	if albedo == null:
		return
	var normal: Texture2D = _load_tex(GEN_DIR + "interior_n.png")
	var emissive: Texture2D = _load_tex(GEN_DIR + "interior_e.png")
	var canvas := CanvasTexture.new()
	canvas.diffuse_texture = albedo
	if normal != null:
		canvas.normal_texture = normal
	_interior_canvas = canvas
	if emissive != null:
		var ecanvas := CanvasTexture.new()
		ecanvas.diffuse_texture = emissive
		_interior_emissive = ecanvas
	var meta: Dictionary = manifest.get("_meta", {})
	if meta.has("size"):
		var sz: Array = meta["size"]
		if sz.size() == 2:
			interior_size = Vector2i(int(sz[0]), int(sz[1]))
	var glow: Dictionary = meta.get("emissive", {})
	for key: Variant in manifest:
		var tile_key: String = str(key)
		if tile_key.begins_with("_"):
			continue
		var rect: Variant = _parse_rect(manifest[key], INTERIOR_TILE)
		if rect != null:
			_interior_rects[tile_key] = rect
			_interior_glow[tile_key] = bool(glow.get(tile_key, false))
	if _interior_rects.has(UNKNOWN_TILE):
		_interior_unknown_rect = _interior_rects[UNKNOWN_TILE]
	elif _interior_rects.has("floor_metal"):
		_interior_unknown_rect = _interior_rects["floor_metal"]

func _load_characters() -> void:
	_char_canvas = null
	_char_rects.clear()
	character_size = Vector2i.ZERO
	var manifest: Dictionary = _read_json(CHARACTER_MANIFEST)
	if manifest.is_empty():
		return
	var albedo: Texture2D = _load_tex(GEN_DIR + "characters.png")
	if albedo == null:
		return
	var normal: Texture2D = _load_tex(GEN_DIR + "characters_n.png")
	var canvas := CanvasTexture.new()
	canvas.diffuse_texture = albedo
	if normal != null:
		canvas.normal_texture = normal
	_char_canvas = canvas
	var meta: Dictionary = manifest.get("_meta", {})
	if meta.has("size"):
		var sz: Array = meta["size"]
		if sz.size() == 2:
			character_size = Vector2i(int(sz[0]), int(sz[1]))
	for key: Variant in manifest:
		var kind: String = str(key)
		if kind.begins_with("_"):
			continue
		var arr: Variant = manifest[key]
		if not (arr is Array):
			continue
		var rects: Array[Rect2] = []
		for r: Variant in (arr as Array):
			var rect: Variant = _parse_rect(r, CHARACTER_CELL)
			if rect != null:
				rects.append(rect as Rect2)
		if not rects.is_empty():
			_char_rects[kind] = rects

## Parses a baked manifest rect [x, y, w, h]; returns null unless it has the expected square size.
func _parse_rect(v: Variant, expect: int) -> Variant:
	if not (v is Array) or (v as Array).size() != 4:
		return null
	var ra: Array = v
	var rw: float = float(ra[2])
	var rh: float = float(ra[3])
	if absf(rw - float(expect)) > 0.001 or absf(rh - float(expect)) > 0.001:
		return null
	return Rect2(float(ra[0]), float(ra[1]), rw, rh)

func _load_tex(path: String) -> Texture2D:
	if not ResourceLoader.exists(path):
		return null
	var res: Resource = ResourceLoader.load(path)
	if res is Texture2D:
		return res as Texture2D
	return null

func _read_json(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if parsed is Dictionary:
		return parsed as Dictionary
	return {}

# ------------------------------------------------------------------ fallbacks

func _fallback() -> ImageTexture:
	if _fb == null:
		var img := Image.create_empty(8, 8, false, Image.FORMAT_RGBA8)
		for y in 8:
			for x in 8:
				var c := Color(0.9, 0.1, 0.8) if ((x + y) & 1) == 0 else Color(0.1, 0.1, 0.12)
				img.set_pixel(x, y, c)
		_fb = ImageTexture.create_from_image(img)
	return _fb

func _fallback_canvas() -> CanvasTexture:
	if _fb_canvas == null:
		var img := Image.create_empty(32, 32, false, Image.FORMAT_RGBA8)
		img.fill(Color(0.55, 0.6, 0.68))
		img.fill_rect(Rect2i(0, 0, 32, 1), Color(0.2, 0.22, 0.28))
		img.fill_rect(Rect2i(0, 31, 32, 1), Color(0.2, 0.22, 0.28))
		img.fill_rect(Rect2i(0, 0, 1, 32), Color(0.2, 0.22, 0.28))
		img.fill_rect(Rect2i(31, 0, 1, 32), Color(0.2, 0.22, 0.28))
		_fb_canvas = CanvasTexture.new()
		_fb_canvas.diffuse_texture = ImageTexture.create_from_image(img)
	return _fb_canvas

func _interior_fallback() -> CanvasTexture:
	if _fb_interior == null:
		var img := Image.create_empty(INTERIOR_TILE, INTERIOR_TILE, false, Image.FORMAT_RGBA8)
		img.fill(Color(0.3, 0.32, 0.36))
		var edge := Color(0.2, 0.22, 0.26)
		img.fill_rect(Rect2i(0, 0, INTERIOR_TILE, 1), edge)
		img.fill_rect(Rect2i(0, INTERIOR_TILE - 1, INTERIOR_TILE, 1), edge)
		img.fill_rect(Rect2i(0, 0, 1, INTERIOR_TILE), edge)
		img.fill_rect(Rect2i(INTERIOR_TILE - 1, 0, 1, INTERIOR_TILE), edge)
		_fb_interior = CanvasTexture.new()
		_fb_interior.diffuse_texture = ImageTexture.create_from_image(img)
	return _fb_interior

func _character_fallback() -> CanvasTexture:
	if _fb_character == null:
		var n: int = CHARACTER_CELL
		var img := Image.create_empty(n, n, false, Image.FORMAT_RGBA8)
		img.fill(Color(0, 0, 0, 0))
		var body := Color(0.55, 0.56, 0.5)
		var head := Color(0.75, 0.76, 0.72)
		for y in n:
			for x in n:
				var fx: float = (float(x) - 4.4) / 3.25
				var fy: float = (float(y) - 5.5) / 4.15
				if fx * fx + fy * fy <= 1.0:
					img.set_pixel(x, y, body)
				var hx: float = float(x) - 5.5
				var hy: float = float(y) - 5.5
				if hx * hx + hy * hy <= 9.0:
					img.set_pixel(x, y, head)
		# 1px dark outline around the opaque silhouette
		var copy: Image = Image.create_from_data(n, n, false, Image.FORMAT_RGBA8, img.get_data())
		var out := Color(0.05, 0.06, 0.09)
		for y in n:
			for x in n:
				if copy.get_pixel(x, y).a > 0.5:
					continue
				var touch: bool = false
				for dy in range(-1, 2):
					for dx in range(-1, 2):
						var nx: int = x + dx
						var ny: int = y + dy
						if nx >= 0 and ny >= 0 and nx < n and ny < n and copy.get_pixel(nx, ny).a > 0.5:
							touch = true
				if touch:
					img.set_pixel(x, y, out)
		_fb_character = CanvasTexture.new()
		_fb_character.diffuse_texture = ImageTexture.create_from_image(img)
	return _fb_character
