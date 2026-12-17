class_name InteriorPainter
extends RefCounted
## Procedural 16x16 interior tiles (floors, walls, machines, doors, hatches, docks, props) drawn
## from above on a PixelCanvas: albedo + height field + emissive. Every tile is fully opaque
## (wall_glass uses a translucent pane over an opaque frame) so it can be drawn over any
## background by the interior renderer. Vertical door / hatch / dock variants are the horizontal
## tiles rotated 90 degrees clockwise. The renderer maps each 16x16 source tile onto an 8x8
## world-unit floor tile (C.ITILE) with nearest-neighbour sampling.

const S := 16

# --- shared interior palette ---
const OUTLINE := Color(0.047, 0.063, 0.098)
const D_OUT := Color(0.07, 0.09, 0.13)
const D_FRAME := Color(0.52, 0.58, 0.68)
const D_FRAME_HI := Color(0.78, 0.84, 0.92)
const D_FRAME_DK := Color(0.3, 0.35, 0.44)
const D_PANEL := Color(0.36, 0.41, 0.52)
const D_PANEL_HI := Color(0.56, 0.62, 0.74)
const D_PANEL_DK := Color(0.2, 0.24, 0.32)
const D_FLOOR := Color(0.36, 0.4, 0.47)
const D_FLOOR_HI := Color(0.52, 0.57, 0.65)
const D_FLOOR_DK := Color(0.26, 0.29, 0.35)
const AMBER := Color(1.0, 0.84, 0.26)
const AMBER_DIM := Color(0.94, 0.64, 0.14)
const AMBER_GLOW := Color(1.0, 0.78, 0.22)
const RED := Color(1.0, 0.2, 0.24)
const RED_DIM := Color(0.86, 0.12, 0.16)
const RED_GLOW := Color(1.0, 0.16, 0.2)
const GREEN := Color(0.5, 1.0, 0.55)
const GREEN_DIM := Color(0.28, 0.85, 0.4)
const GREEN_GLOW := Color(0.3, 0.95, 0.42)
const HAZARD_Y := Color(0.96, 0.79, 0.25)
const HAZARD_D := Color(0.13, 0.14, 0.17)
const HAZARD_G := Color(0.92, 0.66, 0.16)
const CYAN := Color(0.42, 0.9, 0.97)
const CYAN_HI := Color(0.84, 0.98, 1.0)
const CYAN_DIM := Color(0.2, 0.64, 0.82)
const CYAN_GLOW := Color(0.3, 0.86, 0.98)

const FLOOR_KEYS: Array[String] = [
	"floor_metal", "floor_cockpit", "floor_engine", "floor_reactor", "floor_cargo",
	"floor_quarters", "floor_medbay", "floor_hangar", "floor_airlock", "floor_lab",
	"floor_station", "floor_factory", "floor_dronebay", "floor_brig", "floor_market",
]
const WALL_KEYS: Array[String] = ["wall_metal", "wall_reinforced", "wall_glass"]
const MACHINE_KEYS: Array[String] = ["machine_0", "machine_1", "machine_2", "machine_3"]
const DOOR_BASE_KEYS: Array[String] = [
	"door_closed", "door_open", "door_locked",
	"hatch_closed", "hatch_open",
	"dock_closed", "dock_open",
]
const PROP_KEYS: Array[String] = [
	"prop_helm", "prop_terminal", "prop_core", "prop_bunk", "prop_crate", "prop_medbed",
	"prop_bench", "prop_counter", "prop_stall", "prop_turret", "prop_locker",
]
const UNKNOWN_KEY := "tile_unknown"

## Every interior key in atlas order (doors are listed _h then _v).
static func all_keys() -> Array[String]:
	var out: Array[String] = []
	out.append_array(FLOOR_KEYS)
	out.append_array(WALL_KEYS)
	out.append_array(MACHINE_KEYS)
	for dk: String in DOOR_BASE_KEYS:
		out.append(dk + "_h")
		out.append(dk + "_v")
	out.append_array(PROP_KEYS)
	out.append(UNKNOWN_KEY)
	return out

# ================================================================== helpers

static func _dk(col: Color, t: float) -> Color:
	return ArtStyle.darken(col, t)

static func _lt(col: Color, t: float) -> Color:
	return ArtStyle.lighten(col, t)

static func _b(v: float) -> int:
	if v <= 0.0:
		return 0
	if v >= 1.0:
		return 255
	return int(round(v * 255.0))

## Opaque pixel with an explicit alpha (PixelCanvas.px always writes alpha 255).
static func _pxa(c: PixelCanvas, x: int, y: int, col: Color, a: float, hgt: float) -> void:
	if x < 0 or y < 0 or x >= c.w or y >= c.h:
		return
	var i: int = (y * c.w + x) * 4
	c.albedo[i] = _b(col.r)
	c.albedo[i + 1] = _b(col.g)
	c.albedo[i + 2] = _b(col.b)
	c.albedo[i + 3] = _b(a)
	c.height[y * c.w + x] = hgt

## Shorthand pixel / rect / line helpers with explicit height (default flat 0.5).
static func _p(c: PixelCanvas, x: int, y: int, col: Color, hgt: float = 0.5) -> void:
	c.px(x, y, col, hgt)

static func _f(c: PixelCanvas, x: int, y: int, w: int, h: int, col: Color, hgt: float = 0.5) -> void:
	c.fill(x, y, w, h, col, hgt)

static func _hl(c: PixelCanvas, x: int, y: int, w: int, col: Color, hgt: float = 0.5) -> void:
	c.fill(x, y, w, 1, col, hgt)

static func _vl(c: PixelCanvas, x: int, y: int, h: int, col: Color, hgt: float = 0.5) -> void:
	c.fill(x, y, 1, h, col, hgt)

static func _box(c: PixelCanvas, x: int, y: int, w: int, h: int, col: Color, hgt: float = 0.5) -> void:
	c.outline(x, y, w, h, col, hgt)

## 1px bevel: hi along top/left, lo along bottom/right.
static func _bevel(c: PixelCanvas, x: int, y: int, w: int, h: int, hi: Color, lo: Color, hgt: float = 0.5) -> void:
	_hl(c, x, y, w, hi, hgt)
	_vl(c, x, y, h, hi, hgt)
	_hl(c, x, y + h - 1, w, lo, hgt)
	_vl(c, x + w - 1, y, h, lo, hgt)

## 2x2 rivet / bolt with a lit top-left pixel and shaded bottom-right pixel.
static func _bolt(c: PixelCanvas, x: int, y: int, hi: Color, mid: Color, lo: Color, hgt: float = 0.8) -> void:
	c.px(x, y, hi, hgt)
	c.px(x + 1, y, mid, hgt)
	c.px(x, y + 1, mid, hgt)
	c.px(x + 1, y + 1, lo, hgt)

## Dark deck plate underneath a prop tile with subtle seam lines matching the floors.
static func _prop_backdrop(c: PixelCanvas) -> void:
	c.fill(0, 0, S, S, Color(0.11, 0.13, 0.17), 0.5)
	_hl(c, 0, 0, S, Color(0.165, 0.195, 0.255), 0.5)
	_vl(c, 0, 0, S, Color(0.165, 0.195, 0.255), 0.5)
	_hl(c, 0, S - 1, S, Color(0.07, 0.085, 0.115), 0.5)
	_vl(c, S - 1, 0, S, Color(0.07, 0.085, 0.115), 0.5)
	_p(c, 1, 1, Color(0.22, 0.26, 0.33), 0.5)
	_p(c, 14, 14, Color(0.08, 0.095, 0.125), 0.5)

# ================================================================== entry point

## Paints one interior tile. `base` is the tile colour from data/tiles.json (used by floors and
## walls; other keys have fixed palettes).
static func paint(key: String, base: Color = Color(0.32, 0.35, 0.42)) -> PixelCanvas:
	var c := PixelCanvas.new(S, S)
	var is_vertical: bool = key.ends_with("_v")
	var door_key: String = key.trim_suffix("_h").trim_suffix("_v")
	if (key.ends_with("_h") or is_vertical) and DOOR_BASE_KEYS.has(door_key):
		_door(c, door_key)
		if is_vertical:
			return c.rotated_cw()
		return c
	if FLOOR_KEYS.has(key):
		_floor(c, key, base)
	elif key == "wall_metal" or key == "wall_reinforced" or key == "wall_glass":
		_wall(c, key, base)
	elif MACHINE_KEYS.has(key):
		_machine(c, key)
	elif PROP_KEYS.has(key):
		_prop(c, key)
	else:
		_unknown(c)
	return c

# ================================================================== floors

static func _floor(c: PixelCanvas, key: String, base: Color) -> void:
	match key:
		"floor_metal":
			_floor_metal(c, base)
		"floor_cockpit":
			_floor_cockpit(c, base)
		"floor_engine":
			_floor_engine(c, base)
		"floor_reactor":
			_floor_reactor(c, base)
		"floor_cargo":
			_floor_cargo(c, base)
		"floor_quarters":
			_floor_quarters(c, base)
		"floor_medbay":
			_floor_medbay(c, base)
		"floor_hangar":
			_floor_hangar(c, base)
		"floor_airlock":
			_floor_airlock(c, base)
		"floor_lab":
			_floor_lab(c, base)
		"floor_station":
			_floor_station(c, base)
		"floor_factory":
			_floor_factory(c, base)
		"floor_dronebay":
			_floor_dronebay(c, base)
		"floor_brig":
			_floor_brig(c, base)
		"floor_market":
			_floor_market(c, base)
		_:
			_unknown(c)

static func _floor_metal(c: PixelCanvas, base: Color) -> void:
	var b: Color = _dk(base, 0.14)
	var seam: Color = _dk(b, 0.3)
	var deep: Color = _dk(b, 0.46)
	var hi: Color = _lt(b, 0.12)
	var hi2: Color = _lt(b, 0.24)
	var mid: Color = _lt(b, 0.045)
	var lo: Color = _dk(b, 0.12)
	_f(c, 0, 0, S, S, b)
	# deck plate: lit top/left lip, deep bottom/right seam
	_hl(c, 0, 0, S, hi2)
	_vl(c, 0, 0, S, hi2)
	_hl(c, 1, 1, 14, hi)
	_vl(c, 1, 1, 14, hi)
	_hl(c, 0, 15, S, deep)
	_vl(c, 15, 0, S, deep)
	_hl(c, 1, 14, 14, seam)
	_vl(c, 14, 1, 14, seam)
	# recessed inner panel 2..13
	_hl(c, 2, 2, 12, seam)
	_vl(c, 2, 2, 12, seam)
	_hl(c, 3, 13, 10, _lt(b, 0.1))
	_vl(c, 13, 3, 10, _lt(b, 0.1))
	_f(c, 3, 3, 10, 10, mid)
	_p(c, 2, 2, lo)
	_p(c, 13, 2, lo)
	_p(c, 2, 13, lo)
	_p(c, 13, 13, hi)
	# bolts at the panel corners
	_bolt(c, 3, 3, hi2, _lt(b, 0.07), lo, 0.5)
	_bolt(c, 11, 3, hi2, _lt(b, 0.07), lo, 0.5)
	_bolt(c, 3, 11, hi2, _lt(b, 0.07), lo, 0.5)
	_bolt(c, 11, 11, hi2, _lt(b, 0.07), lo, 0.5)
	# raised centre boss
	_f(c, 6, 6, 4, 4, _lt(b, 0.075))
	_hl(c, 6, 6, 4, hi)
	_vl(c, 6, 6, 4, hi)
	_hl(c, 6, 9, 4, lo)
	_vl(c, 9, 6, 4, lo)
	_f(c, 7, 7, 2, 2, _lt(b, 0.12))
	_p(c, 7, 7, _lt(b, 0.18))
	_p(c, 8, 8, _dk(b, 0.02))
	# small label notches on the panel
	_p(c, 5, 7, _dk(b, 0.14))
	_p(c, 5, 8, _dk(b, 0.14))
	_p(c, 10, 7, _dk(b, 0.14))
	_p(c, 10, 8, _dk(b, 0.14))

static func _floor_cockpit(c: PixelCanvas, base: Color) -> void:
	var b: Color = _dk(base, 0.14)
	var seam: Color = _dk(b, 0.3)
	var hi: Color = _lt(b, 0.14)
	var field: Color = _dk(b, 0.08)
	var chev: Color = _lt(ArtStyle.mixc(b, CYAN, 0.62), 0.12)
	var chev_dim: Color = _lt(ArtStyle.mixc(b, CYAN, 0.3), 0.05)
	var inner: Color = _lt(b, 0.22)
	_f(c, 0, 0, S, S, b)
	_hl(c, 0, 0, S, hi)
	_vl(c, 0, 0, S, hi)
	_hl(c, 0, 15, S, seam)
	_vl(c, 15, 0, S, seam)
	# inset forward-facing deck channel 2..13
	_f(c, 2, 2, 12, 12, _dk(b, 0.06))
	_hl(c, 2, 2, 12, _dk(b, 0.24))
	_vl(c, 2, 2, 12, _dk(b, 0.24))
	_hl(c, 3, 13, 10, _lt(b, 0.12))
	_vl(c, 13, 3, 10, _lt(b, 0.12))
	_f(c, 3, 3, 10, 10, field)
	# subtle deck sheen pixels near the top
	for x in range(5, 11):
		_p(c, x, 3, _lt(field, 0.05))
	# outer forward chevron rows 4..8
	for d in 5:
		var y: int = 4 + d
		var col: Color = chev if d < 4 else chev_dim
		_p(c, 7 - d, y, col)
		_p(c, 8 + d, y, col)
	_p(c, 7, 4, _lt(chev, 0.3))
	_p(c, 8, 4, _lt(chev, 0.3))
	# inner chevron rows 8..11
	for d in 4:
		var y2: int = 8 + d
		var col2: Color = inner if d < 3 else _dk(inner, 0.16)
		_p(c, 7 - d, y2, col2)
		_p(c, 8 + d, y2, col2)
	_p(c, 7, 8, _lt(inner, 0.2))
	_p(c, 8, 8, _lt(inner, 0.2))
	# tiny corner rivets
	for p: Vector2i in [Vector2i(3, 3), Vector2i(12, 3), Vector2i(3, 12), Vector2i(12, 12)]:
		_p(c, p.x, p.y, _lt(field, 0.12))

static func _floor_engine(c: PixelCanvas, base: Color) -> void:
	var b: Color = _dk(base, 0.16)
	var seam: Color = _dk(b, 0.3)
	var hi: Color = _lt(b, 0.13)
	var lo: Color = _dk(b, 0.12)
	var slat_hi: Color = _lt(ArtStyle.mixc(b, Color(0.74, 0.62, 0.46), 0.42), 0.12)
	var slat_md: Color = _dk(ArtStyle.mixc(b, Color(0.74, 0.62, 0.46), 0.36), 0.14)
	var slot: Color = Color(0.09, 0.075, 0.065)
	_f(c, 0, 0, S, S, b)
	_hl(c, 0, 0, S, _lt(b, 0.16))
	_vl(c, 0, 0, S, _lt(b, 0.12))
	_hl(c, 0, 15, S, _dk(b, 0.38))
	_vl(c, 15, 0, S, _dk(b, 0.38))
	# recessed vent bay frame
	_hl(c, 2, 2, 12, seam)
	_vl(c, 2, 2, 12, seam)
	_hl(c, 3, 13, 10, hi)
	_vl(c, 13, 3, 10, hi)
	_f(c, 3, 3, 10, 10, _dk(b, 0.08))
	# upper and lower vent grilles: lit slat, dark slot, shaded slat
	for x in range(3, 13):
		_p(c, x, 4, slat_hi)
		_p(c, x, 5, slot)
		_p(c, x, 6, slat_md)
		_p(c, x, 9, slat_hi)
		_p(c, x, 10, slot)
		_p(c, x, 11, slat_md)
	# vertical grille dividers
	for x: int in [6, 9]:
		for y: int in [4, 5, 6, 9, 10, 11]:
			_p(c, x, y, _dk(b, 0.3))
	# brass conduit between the vents:
	for x in range(3, 13):
		_p(c, x, 7, Color(0.78, 0.52, 0.26))
		_p(c, x, 8, Color(0.4, 0.25, 0.13))
	for x in range(6, 10):
		_p(c, x, 7, Color(0.98, 0.7, 0.38))
	# conduit clamps
	for x: int in [3, 4, 11, 12]:
		_p(c, x, 7, Color(0.3, 0.33, 0.4))
		_p(c, x, 8, Color(0.16, 0.18, 0.23))
	_p(c, 3, 7, Color(0.56, 0.62, 0.72))
	_p(c, 11, 7, Color(0.56, 0.62, 0.72))
	# corner rivets
	for p: Vector2i in [Vector2i(3, 3), Vector2i(12, 3), Vector2i(3, 12), Vector2i(12, 12)]:
		_p(c, p.x, p.y, hi)
		_p(c, p.x + (1 if p.x < 8 else -1), p.y, lo)

static func _floor_reactor(c: PixelCanvas, base: Color) -> void:
	var b: Color = _dk(base, 0.2)
	var seam: Color = _dk(b, 0.32)
	var hi: Color = _lt(b, 0.14)
	var lo: Color = _dk(b, 0.32)
	_f(c, 0, 0, S, S, b)
	_hl(c, 0, 0, S, hi)
	_vl(c, 0, 0, S, hi)
	_hl(c, 0, 15, S, _dk(b, 0.42))
	_vl(c, 15, 0, S, _dk(b, 0.42))
	var steel: Color = ArtStyle.mixc(b, Color(0.66, 0.62, 0.66), 0.62)
	var ring_warm: Color = ArtStyle.mixc(base, AMBER, 0.42)
	var hub: Color = ArtStyle.mixc(base, AMBER, 0.62)
	# round access port: steel housing ring, warm warning ring, recessed hatch
	for y in S:
		for x in S:
			var dx: float = float(x) - 7.5
			var dy: float = float(y) - 7.5
			var d: float = sqrt(dx * dx + dy * dy)
			if d > 6.85:
				continue
			if d > 5.55:
				var col: Color = steel
				if dx + dy < -2.0:
					col = _lt(steel, 0.2)
				elif dx + dy > 3.0:
					col = _dk(steel, 0.32)
				_p(c, x, y, col)
			elif d > 5.05:
				_p(c, x, y, _dk(b, 0.38))
			elif d > 4.1:
				var col2: Color = ring_warm
				if dx + dy < -1.5:
					col2 = _lt(ring_warm, 0.18)
				elif dx + dy > 2.0:
					col2 = _dk(ring_warm, 0.25)
				_p(c, x, y, col2)
			elif d > 3.3:
				_p(c, x, y, _dk(b, 0.22))
			else:
				_p(c, x, y, _dk(b, 0.12))
	# ring bolts on the warm warning ring
	for p: Vector2i in [Vector2i(7, 3), Vector2i(8, 3), Vector2i(7, 12), Vector2i(8, 12), Vector2i(3, 7), Vector2i(3, 8), Vector2i(12, 7), Vector2i(12, 8)]:
		_p(c, p.x, p.y, _dk(b, 0.42))
	# centre hub with cross spokes
	_hl(c, 4, 7, 8, _dk(b, 0.26))
	_hl(c, 4, 8, 8, _dk(b, 0.26))
	_vl(c, 7, 4, 8, _dk(b, 0.26))
	_vl(c, 8, 4, 8, _dk(b, 0.26))
	_f(c, 6, 6, 4, 4, hub)
	_p(c, 6, 6, _lt(hub, 0.22))
	_p(c, 9, 9, _dk(hub, 0.26))
	_f(c, 7, 7, 2, 2, _lt(hub, 0.14))
	_p(c, 7, 7, _lt(hub, 0.3))
	# corner deck rivets
	for p: Vector2i in [Vector2i(2, 2), Vector2i(13, 2), Vector2i(2, 13), Vector2i(13, 13)]:
		_p(c, p.x, p.y, hi)
	_p(c, 2, 2, seam)

static func _floor_cargo(c: PixelCanvas, base: Color) -> void:
	var b: Color = _dk(base, 0.16)
	var seam: Color = _dk(b, 0.36)
	var hi: Color = _lt(b, 0.15)
	var hi2: Color = _lt(b, 0.26)
	var lo: Color = _dk(b, 0.2)
	_f(c, 0, 0, S, S, seam)
	# 2x2 bolted sub-plates: 7x7 plates with 1px dark grid seams at 7/15
	for oy: int in [0, 8]:
		for ox: int in [0, 8]:
			var even: bool = (((ox >> 3) + (oy >> 3)) & 1) == 0
			var plate: Color = _lt(b, 0.035) if even else _dk(b, 0.035)
			_f(c, ox, oy, 7, 7, plate)
			_hl(c, ox, oy, 7, _lt(plate, 0.13))
			_vl(c, ox, oy, 7, _lt(plate, 0.09))
			_hl(c, ox, oy + 6, 7, _dk(plate, 0.16))
			_vl(c, ox + 6, oy, 7, _dk(plate, 0.12))
			# corner rivets with a shaded tail pixel
			for r: Vector2i in [Vector2i(ox + 1, oy + 1), Vector2i(ox + 5, oy + 1), Vector2i(ox + 1, oy + 5), Vector2i(ox + 5, oy + 5)]:
				_p(c, r.x, r.y, hi)
				_p(c, r.x + 1, r.y + 1, _dk(plate, 0.22))
			# stencilled diamond inlay
			_p(c, ox + 3, oy + 2, _dk(plate, 0.18))
			_p(c, ox + 2, oy + 3, _dk(plate, 0.18))
			_p(c, ox + 4, oy + 3, _dk(plate, 0.18))
			_p(c, ox + 3, oy + 4, _dk(plate, 0.18))
			_p(c, ox + 3, oy + 3, hi2)
			_p(c, ox + 1, oy + 3, lo)

static func _floor_quarters(c: PixelCanvas, base: Color) -> void:
	# warm woven carpet with a cool cream/amber medallion, seamless 2x2 basket weave
	var b: Color = _dk(ArtStyle.mixc(base, Color(0.5, 0.26, 0.3), 0.55), 0.12)
	var hi: Color = _lt(b, 0.08)
	var lo: Color = _dk(b, 0.09)
	var cream: Color = ArtStyle.mixc(base, Color(0.95, 0.84, 0.64), 0.6)
	var amber: Color = ArtStyle.mixc(base, AMBER, 0.5)
	for y in S:
		for x in S:
			var bx: int = x >> 1
			var by: int = y >> 1
			var even: bool = ((bx + by) & 1) == 0
			var col: Color = hi if even else lo
			if (x & 1) == 0 and (y & 1) == 0:
				col = _lt(col, 0.05) if even else _dk(col, 0.05)
			_p(c, x, y, col)
	# woven medallion: cream diamond border, darker inner field, amber jewel centre
	for y in S:
		for x in S:
			var d: float = absf(float(x) - 7.5) + absf(float(y) - 7.5)
			if d > 3.35 and d <= 4.45:
				_p(c, x, y, cream)
			elif d <= 3.35:
				_p(c, x, y, _dk(b, 0.11) if d > 1.3 else _lt(b, 0.07))
			if d <= 1.2:
				_p(c, x, y, amber)
	_p(c, 7, 7, _lt(amber, 0.25))
	_p(c, 8, 8, _dk(amber, 0.15))

static func _floor_medbay(c: PixelCanvas, base: Color) -> void:
	var b: Color = _lt(base, 0.02)
	var grout: Color = _dk(b, 0.3)
	var mint: Color = ArtStyle.mixc(b, Color(0.22, 0.74, 0.72), 0.55)
	var mint_hi: Color = _lt(mint, 0.22)
	_f(c, 0, 0, S, S, grout)
	# 2x2 clinical tiles (7x7 + 1px grout) with aqua corner markers and a teal cross motif
	for oy: int in [0, 8]:
		for ox: int in [0, 8]:
			var even: bool = (((ox >> 3) + (oy >> 3)) & 1) == 0
			var tile: Color = _lt(b, 0.05) if even else _dk(b, 0.04)
			_f(c, ox, oy, 7, 7, tile)
			_hl(c, ox, oy, 7, _lt(tile, 0.12))
			_vl(c, ox, oy, 7, _lt(tile, 0.09))
			_hl(c, ox, oy + 6, 7, _dk(tile, 0.14))
			_vl(c, ox + 6, oy, 7, _dk(tile, 0.11))
			# mint corner marker
			_p(c, ox + 1, oy + 1, mint_hi)
			_p(c, ox + 2, oy + 1, mint)
			_p(c, ox + 1, oy + 2, mint)
			# teal medical cross motif
			_p(c, ox + 3, oy + 2, mint)
			_p(c, ox + 3, oy + 3, mint_hi)
			_p(c, ox + 3, oy + 4, mint)
			_p(c, ox + 2, oy + 3, mint)
			_p(c, ox + 4, oy + 3, mint)

static func _floor_hangar(c: PixelCanvas, base: Color) -> void:
	var b: Color = _dk(base, 0.1)
	var seam: Color = _dk(b, 0.34)
	var hi: Color = _lt(b, 0.12)
	_f(c, 0, 0, S, S, b)
	# continuous anti-slip diagonal grooves
	for y in S:
		for x in S:
			var m: int = (x + y) & 3
			if m == 0:
				_p(c, x, y, _dk(b, 0.2))
			elif m == 2:
				_p(c, x, y, _lt(b, 0.06))
	# outer plate lip/seam
	_hl(c, 0, 0, S, hi)
	_vl(c, 0, 0, S, hi)
	_hl(c, 0, 15, S, seam)
	_vl(c, 15, 0, S, seam)
	# central recessed tie-down ring with cross-bar
	var steel: Color = ArtStyle.mixc(b, Color(0.7, 0.76, 0.84), 0.6)
	var hole: Color = Color(0.055, 0.065, 0.085)
	for y in S:
		for x in S:
			var dx: float = float(x) - 7.5
			var dy: float = float(y) - 7.5
			var d: float = sqrt(dx * dx + dy * dy)
			if d <= 2.45:
				_p(c, x, y, hole)
			elif d <= 3.6:
				var col: Color = steel
				if dx + dy < -0.8:
					col = _lt(steel, 0.22)
				elif dx + dy > 1.2:
					col = _dk(steel, 0.32)
				_p(c, x, y, col)
	# locking cross-bar over the ring
	_f(c, 5, 7, 6, 2, Color(0.56, 0.62, 0.72))
	_hl(c, 5, 7, 6, Color(0.78, 0.84, 0.92))
	_f(c, 7, 5, 2, 6, Color(0.48, 0.54, 0.64))
	_vl(c, 7, 5, 6, Color(0.7, 0.77, 0.86))
	_f(c, 7, 7, 2, 2, Color(0.86, 0.9, 0.96))
	# hazard corner brackets
	for p: Vector2i in [Vector2i(2, 2), Vector2i(13, 2), Vector2i(2, 13), Vector2i(13, 13)]:
		_p(c, p.x, p.y, HAZARD_Y)
		_p(c, p.x + (1 if p.x < 8 else -1), p.y, HAZARD_D)

static func _floor_airlock(c: PixelCanvas, base: Color) -> void:
	var deck: Color = ArtStyle.mixc(_dk(base, 0.42), Color(0.2, 0.22, 0.27), 0.5)
	var seam: Color = _dk(deck, 0.38)
	# hazard-striped perimeter frame (2 px band, diagonal stripes tile seamlessly)
	for y in S:
		for x in S:
			if x < 2 or x > 13 or y < 2 or y > 13:
				var yellow: bool = ((x + y) & 3) < 2
				var col: Color = HAZARD_Y if yellow else HAZARD_D
				if x == 0 or y == 0:
					col = _lt(col, 0.18)
				elif x == 15 or y == 15:
					col = _dk(col, 0.28)
				_p(c, x, y, col)
	# inner deck field 2..13
	_f(c, 2, 2, 12, 12, deck)
	_hl(c, 2, 2, 12, seam)
	_vl(c, 2, 2, 12, seam)
	_hl(c, 3, 13, 10, _lt(deck, 0.1))
	_vl(c, 13, 3, 10, _lt(deck, 0.1))
	# pressure warning ring
	var steel: Color = ArtStyle.mixc(deck, Color(0.66, 0.72, 0.8), 0.55)
	var hole: Color = Color(0.06, 0.07, 0.09)
	for y in range(2, 14):
		for x in range(2, 14):
			var dx: float = float(x) - 7.5
			var dy: float = float(y) - 7.5
			var d: float = sqrt(dx * dx + dy * dy)
			if d <= 3.25:
				_p(c, x, y, hole)
			elif d <= 4.65:
				var col2: Color = steel
				if dx + dy < -1.2:
					col2 = _lt(steel, 0.22)
				elif dx + dy > 1.8:
					col2 = _dk(steel, 0.34)
				_p(c, x, y, col2)
	# caution chevron painted in the centre
	var warn: Color = _lt(HAZARD_Y, 0.12)
	for d in 3:
		_p(c, 7 - d, 5 + d, warn)
		_p(c, 8 + d, 5 + d, warn)
	for d in 2:
		_p(c, 7 - d, 8 + d, _dk(HAZARD_Y, 0.12))
		_p(c, 8 + d, 8 + d, _dk(HAZARD_Y, 0.12))
	# corner deck bolts inside the field
	for p: Vector2i in [Vector2i(3, 3), Vector2i(12, 3), Vector2i(3, 12), Vector2i(12, 12)]:
		_p(c, p.x, p.y, _lt(deck, 0.2))

static func _floor_lab(c: PixelCanvas, base: Color) -> void:
	var b: Color = _dk(base, 0.25)
	var grout: Color = _dk(b, 0.34)
	var mint: Color = _lt(ArtStyle.mixc(b, Color(0.42, 0.92, 0.8), 0.62), 0.1)
	var mint_dk: Color = _dk(ArtStyle.mixc(b, Color(0.42, 0.92, 0.8), 0.5), 0.1)
	_f(c, 0, 0, S, S, grout)
	# 2x2 lab tiles with a recessed 5x5 tech inlay and mint circuit cross
	for oy: int in [0, 8]:
		for ox: int in [0, 8]:
			var even: bool = (((ox >> 3) + (oy >> 3)) & 1) == 0
			var tile: Color = _lt(b, 0.05) if even else _dk(b, 0.03)
			_f(c, ox, oy, 7, 7, tile)
			_hl(c, ox, oy, 7, _lt(tile, 0.13))
			_vl(c, ox, oy, 7, _lt(tile, 0.09))
			_hl(c, ox, oy + 6, 7, _dk(tile, 0.16))
			_vl(c, ox + 6, oy, 7, _dk(tile, 0.12))
			_box(c, ox + 1, oy + 1, 5, 5, _dk(tile, 0.18))
			_f(c, ox + 2, oy + 2, 3, 3, _lt(tile, 0.03))
			_p(c, ox + 3, oy + 2, mint_dk)
			_p(c, ox + 2, oy + 3, mint_dk)
			_p(c, ox + 4, oy + 3, mint_dk)
			_p(c, ox + 3, oy + 4, mint_dk)
			_p(c, ox + 3, oy + 3, mint)
			_p(c, ox + 1, oy + 1, mint)
			_p(c, ox + 5, oy + 5, mint_dk)

static func _floor_station(c: PixelCanvas, base: Color) -> void:
	var b: Color = _lt(base, 0.06)
	var seam: Color = _dk(b, 0.32)
	var lip: Color = _lt(b, 0.2)
	var inlay: Color = ArtStyle.mixc(b, Color(0.62, 0.9, 0.98), 0.42)
	_f(c, 0, 0, S, S, b)
	_hl(c, 0, 0, S, lip)
	_vl(c, 0, 0, S, lip)
	_hl(c, 1, 1, 14, _lt(b, 0.1))
	_vl(c, 1, 1, 14, _lt(b, 0.08))
	_hl(c, 0, 15, S, seam)
	_vl(c, 15, 0, S, seam)
	_hl(c, 1, 14, 14, _dk(b, 0.16))
	_vl(c, 14, 1, 14, _dk(b, 0.14))
	# polished plate field with a soft diagonal sheen and inlaid diamond
	_f(c, 2, 2, 12, 12, _lt(b, 0.02))
	for y in range(2, 14):
		for x in range(2, 14):
			var s: int = x + y
			if s >= 7 and s <= 10:
				_p(c, x, y, _lt(b, 0.07))
			elif s >= 20 and s <= 22:
				_p(c, x, y, _dk(b, 0.04))
	for y in range(2, 14):
		for x in range(2, 14):
			var d: float = absf(float(x) - 7.5) + absf(float(y) - 7.5)
			if d > 2.85 and d <= 4.0:
				_p(c, x, y, inlay)
			elif d <= 2.85:
				_p(c, x, y, _dk(b, 0.12))
	_f(c, 7, 7, 2, 2, _lt(b, 0.22))
	_p(c, 7, 7, _lt(b, 0.32))
	_p(c, 8, 8, _dk(b, 0.02))
	# corner bolts
	_bolt(c, 2, 2, _lt(b, 0.28), _lt(b, 0.1), _dk(b, 0.24), 0.5)
	_bolt(c, 12, 2, _lt(b, 0.28), _lt(b, 0.1), _dk(b, 0.24), 0.5)
	_bolt(c, 2, 12, _lt(b, 0.28), _lt(b, 0.1), _dk(b, 0.24), 0.5)
	_bolt(c, 12, 12, _lt(b, 0.28), _lt(b, 0.1), _dk(b, 0.24), 0.5)

static func _floor_factory(c: PixelCanvas, base: Color) -> void:
	var b: Color = _dk(ArtStyle.mixc(base, Color(0.3, 0.32, 0.36), 0.42), 0.16)
	var hi: Color = _lt(b, 0.3)
	var mid: Color = _lt(b, 0.14)
	_f(c, 0, 0, S, S, b)
	_hl(c, 0, 0, S, _lt(b, 0.16))
	_vl(c, 0, 0, S, _lt(b, 0.12))
	_hl(c, 0, 15, S, _dk(b, 0.4))
	_vl(c, 15, 0, S, _dk(b, 0.4))
	# continuous diamond tread plate: alternating '/' and '\' lozenges on a 4 px cell grid
	for y in range(1, 15):
		for x in range(1, 15):
			var lx: int = x & 3
			var ly: int = y & 3
			var even: bool = (((x >> 2) + (y >> 2)) & 1) == 0
			if even:
				if lx == 2 and ly == 1:
					_p(c, x, y, hi)
				elif lx == 1 and ly == 2:
					_p(c, x, y, mid)
				elif lx == 3 and ly == 2:
					_p(c, x, y, _dk(b, 0.14))
			else:
				if lx == 1 and ly == 1:
					_p(c, x, y, hi)
				elif lx == 2 and ly == 2:
					_p(c, x, y, mid)
				elif lx == 1 and ly == 3:
					_p(c, x, y, _dk(b, 0.14))

static func _floor_dronebay(c: PixelCanvas, base: Color) -> void:
	var b: Color = _dk(base, 0.14)
	var seam: Color = _dk(b, 0.34)
	var hi: Color = _lt(b, 0.14)
	var steel: Color = ArtStyle.mixc(b, Color(0.68, 0.76, 0.84), 0.58)
	var pad: Color = _dk(b, 0.18)
	var mark: Color = ArtStyle.mixc(b, Color(0.78, 0.9, 0.96), 0.55)
	_f(c, 0, 0, S, S, _dk(b, 0.05))
	_hl(c, 0, 0, S, hi)
	_vl(c, 0, 0, S, hi)
	_hl(c, 0, 15, S, seam)
	_vl(c, 15, 0, S, seam)
	for y in range(1, 15):
		for x in range(1, 15):
			var dx: float = float(x) - 7.5
			var dy: float = float(y) - 7.5
			var d: float = sqrt(dx * dx + dy * dy)
			if d > 7.0:
				continue
			if d > 6.1:
				var col: Color = steel
				if dx + dy < -2.5:
					col = _lt(steel, 0.22)
				elif dx + dy > 3.0:
					col = _dk(steel, 0.34)
				_p(c, x, y, col)
			elif d > 5.2:
				var seg: int = int(floor((atan2(dy, dx) + PI) / (PI / 4.0)))
				var yellow: bool = (seg & 1) == 0
				var col2: Color = HAZARD_Y if yellow else HAZARD_D
				if dx + dy < -1.5:
					col2 = _lt(col2, 0.14)
				elif dx + dy > 2.0:
					col2 = _dk(col2, 0.18)
				_p(c, x, y, col2)
			else:
				_p(c, x, y, pad)
	# inner target ring + crosshair bars
	for y in range(2, 14):
		for x in range(2, 14):
			var dx2: float = float(x) - 7.5
			var dy2: float = float(y) - 7.5
			var d2: float = sqrt(dx2 * dx2 + dy2 * dy2)
			if d2 > 4.35 and d2 <= 4.8:
				_p(c, x, y, _lt(pad, 0.14))
	_f(c, 5, 7, 6, 2, mark)
	_vl(c, 7, 5, 6, _lt(mark, 0.06))
	_vl(c, 8, 5, 6, _lt(mark, 0.06))
	_hl(c, 5, 7, 6, _lt(mark, 0.16))
	_f(c, 7, 7, 2, 2, _lt(mark, 0.28))
	_p(c, 8, 8, _dk(mark, 0.18))
	# corner deck bolts
	for p: Vector2i in [Vector2i(2, 2), Vector2i(13, 2), Vector2i(2, 13), Vector2i(13, 13)]:
		_p(c, p.x, p.y, hi)
		_p(c, p.x + (1 if p.x < 8 else -1), p.y, _dk(b, 0.1))

static func _floor_brig(c: PixelCanvas, base: Color) -> void:
	var b: Color = _dk(base, 0.2)
	var plate: Color = _lt(b, 0.08)
	var hi: Color = _lt(b, 0.2)
	var hi2: Color = _lt(b, 0.34)
	_f(c, 0, 0, S, S, b)
	_hl(c, 0, 0, S, _lt(b, 0.16))
	_vl(c, 0, 0, S, _lt(b, 0.12))
	_hl(c, 0, 15, S, _dk(b, 0.45))
	_vl(c, 15, 0, S, _dk(b, 0.45))
	# heavy riveted plate frame 1..14
	_f(c, 1, 1, 14, 14, plate)
	_hl(c, 1, 1, 14, _lt(plate, 0.14))
	_vl(c, 1, 1, 14, _lt(plate, 0.1))
	_hl(c, 1, 14, 14, _dk(plate, 0.2))
	_vl(c, 14, 1, 14, _dk(plate, 0.18))
	for p: Vector2i in [Vector2i(2, 2), Vector2i(12, 2), Vector2i(2, 12), Vector2i(12, 12)]:
		_bolt(c, p.x, p.y, hi2, _lt(b, 0.1), _dk(b, 0.3), 0.5)
	# warning lamp strip centred on top frame band
	_p(c, 6, 2, Color(0.42, 0.14, 0.15))
	_p(c, 7, 2, Color(0.88, 0.3, 0.28))
	_p(c, 8, 2, Color(0.88, 0.3, 0.28))
	_p(c, 9, 2, Color(0.42, 0.14, 0.15))
	_p(c, 7, 13, Color(0.3, 0.33, 0.38))
	_p(c, 8, 13, Color(0.3, 0.33, 0.38))
	# recessed dark pit 4..11
	_f(c, 4, 4, 8, 8, _dk(b, 0.5))
	_hl(c, 4, 4, 8, _dk(b, 0.64))
	_vl(c, 4, 4, 8, _dk(b, 0.64))
	_hl(c, 4, 11, 8, _lt(b, 0.02))
	_vl(c, 11, 4, 8, _lt(b, 0.02))
	# iron grate: horizontal tie bar + vertical bars across the pit
	_hl(c, 5, 8, 6, _lt(b, 0.14))
	for y in range(5, 11):
		for x: int in [5, 7, 9, 11]:
			var col: Color = _lt(b, 0.24)
			if y == 5:
				col = _lt(b, 0.36)
			elif y == 10:
				col = _lt(b, 0.08)
			_p(c, x, y, col)

static func _floor_market(c: PixelCanvas, base: Color) -> void:
	var tile_a: Color = _lt(base, 0.2)
	var tile_b: Color = ArtStyle.mixc(_dk(base, 0.12), Color(0.62, 0.32, 0.25), 0.4)
	var grout: Color = _dk(base, 0.4)
	_f(c, 0, 0, S, S, grout)
	# warm 2x2 checkerboard of 7x7 glazed tiles with diamond inlays
	for oy: int in [0, 8]:
		for ox: int in [0, 8]:
			var even: bool = (((ox >> 3) + (oy >> 3)) & 1) == 0
			var tile: Color = tile_a if even else tile_b
			_f(c, ox, oy, 7, 7, tile)
			_hl(c, ox, oy, 7, _lt(tile, 0.15))
			_vl(c, ox, oy, 7, _lt(tile, 0.1))
			_hl(c, ox, oy + 6, 7, _dk(tile, 0.16))
			_vl(c, ox + 6, oy, 7, _dk(tile, 0.13))
			var inlay: Color = _dk(tile_b, 0.12) if even else _lt(tile_a, 0.12)
			_p(c, ox + 3, oy + 2, inlay)
			_p(c, ox + 2, oy + 3, inlay)
			_p(c, ox + 4, oy + 3, inlay)
			_p(c, ox + 3, oy + 4, inlay)
			_p(c, ox + 3, oy + 3, _lt(tile, 0.28))

static func _unknown(c: PixelCanvas) -> void:
	_f(c, 0, 0, S, S, Color(0.2, 0.2, 0.23))
	for y in S:
		for x in S:
			if ((x + y) & 3) == 0:
				_p(c, x, y, Color(0.26, 0.26, 0.3))
	_hl(c, 0, 0, S, Color(0.28, 0.28, 0.32))
	_vl(c, 0, 0, S, Color(0.28, 0.28, 0.32))
	_hl(c, 0, 15, S, Color(0.13, 0.13, 0.16))
	_vl(c, 15, 0, S, Color(0.13, 0.13, 0.16))
	_box(c, 3, 3, 10, 10, Color(0.15, 0.15, 0.18))
	_hl(c, 4, 13, 8, Color(0.3, 0.3, 0.34))
	_vl(c, 13, 4, 8, Color(0.3, 0.3, 0.34))
	# neutral centre rune
	for p: Vector2i in [Vector2i(7, 5), Vector2i(8, 5), Vector2i(9, 6), Vector2i(8, 7), Vector2i(8, 8), Vector2i(8, 10), Vector2i(7, 6), Vector2i(6, 6)]:
		_p(c, p.x, p.y, Color(0.33, 0.33, 0.37))

# ================================================================== walls

static func _wall(c: PixelCanvas, key: String, base: Color) -> void:
	match key:
		"wall_metal":
			_wall_metal(c, base)
		"wall_reinforced":
			_wall_reinforced(c, base)
		"wall_glass":
			_wall_glass(c, base)

static func _wall_metal(c: PixelCanvas, base: Color) -> void:
	var top: Color = _lt(base, 0.26)
	var top_hi: Color = _lt(base, 0.5)
	var top_lt: Color = _lt(top, 0.1)
	var top_lo: Color = _dk(top, 0.22)
	var bevel_lt: Color = _dk(base, 0.38)
	var bevel_dk: Color = _dk(base, 0.56)
	var deep: Color = _dk(base, 0.72)
	# outer shaded bevel ring
	_f(c, 0, 0, S, S, bevel_dk, 0.38)
	_hl(c, 1, 0, 14, bevel_lt, 0.44)
	_vl(c, 0, 1, 14, bevel_lt, 0.44)
	_hl(c, 1, 15, 14, bevel_dk, 0.34)
	_vl(c, 15, 1, 14, bevel_dk, 0.34)
	_p(c, 0, 0, _dk(base, 0.42), 0.42)
	_p(c, 15, 0, _dk(base, 0.48), 0.4)
	_p(c, 0, 15, _dk(base, 0.48), 0.4)
	_p(c, 15, 15, deep, 0.36)
	# raised top face 1..14
	_f(c, 1, 1, 14, 14, top, 0.78)
	_hl(c, 2, 1, 12, top_hi, 0.84)
	_hl(c, 1, 2, 14, top_lt, 0.82)
	_vl(c, 1, 3, 10, top_lt, 0.82)
	_hl(c, 2, 14, 13, top_lo, 0.72)
	_vl(c, 14, 2, 13, top_lo, 0.72)
	_hl(c, 2, 13, 12, _dk(top, 0.1), 0.74)
	# corner bolts
	_bolt(c, 2, 2, top_hi, _lt(base, 0.12), _dk(base, 0.3), 0.9)
	_bolt(c, 12, 2, top_hi, _lt(base, 0.12), _dk(base, 0.3), 0.9)
	_bolt(c, 2, 12, top_hi, _lt(base, 0.12), _dk(base, 0.3), 0.9)
	_bolt(c, 12, 12, top_hi, _lt(base, 0.12), _dk(base, 0.3), 0.9)
	# recessed inner panel 4..11
	_f(c, 4, 4, 8, 8, _dk(base, 0.46), 0.62)
	_hl(c, 4, 4, 8, _dk(base, 0.52), 0.58)
	_vl(c, 4, 4, 8, _dk(base, 0.52), 0.58)
	_hl(c, 4, 11, 8, top_hi, 0.84)
	_vl(c, 11, 4, 8, top_hi, 0.84)
	_f(c, 5, 5, 6, 6, _lt(top, 0.03), 0.74)
	# vent louvre
	_hl(c, 5, 5, 6, _dk(base, 0.46), 0.68)
	_hl(c, 6, 6, 4, _lt(base, 0.32), 0.78)
	_hl(c, 5, 7, 6, _dk(base, 0.5), 0.66)
	# painted teal trim band
	_hl(c, 5, 8, 6, _dk(CYAN_DIM, 0.25), 0.74)
	_p(c, 7, 8, CYAN_DIM, 0.76)
	_p(c, 8, 8, CYAN_DIM, 0.76)
	# small access plate + indicator dots
	_hl(c, 5, 9, 6, _lt(top, 0.12), 0.8)
	_f(c, 5, 10, 6, 1, _lt(top, 0.05), 0.74)
	_p(c, 6, 10, CYAN_DIM, 0.74)
	_p(c, 7, 10, CYAN, 0.76)
	_p(c, 8, 10, CYAN, 0.76)
	_p(c, 9, 10, CYAN_DIM, 0.74)
	_p(c, 5, 9, _dk(top, 0.2), 0.72)
	_p(c, 10, 9, _dk(top, 0.2), 0.72)

static func _wall_reinforced(c: PixelCanvas, base: Color) -> void:
	var face: Color = _dk(base, 0.06)
	var rib: Color = _lt(base, 0.28)
	var rib_hi: Color = _lt(base, 0.5)
	var rib_lo: Color = _dk(base, 0.22)
	var bevel_lt: Color = _dk(base, 0.32)
	var bevel_dk: Color = _dk(base, 0.58)
	var deep: Color = _dk(base, 0.72)
	_f(c, 0, 0, S, S, bevel_dk, 0.38)
	_hl(c, 1, 0, 14, bevel_lt, 0.44)
	_vl(c, 0, 1, 14, bevel_lt, 0.44)
	_hl(c, 1, 15, 14, bevel_dk, 0.34)
	_vl(c, 15, 1, 14, bevel_dk, 0.34)
	_p(c, 0, 0, _dk(base, 0.44), 0.42)
	_p(c, 15, 0, _dk(base, 0.5), 0.4)
	_p(c, 0, 15, _dk(base, 0.5), 0.4)
	_p(c, 15, 15, deep, 0.36)
	# raised face
	_f(c, 1, 1, 14, 14, face, 0.72)
	_hl(c, 2, 1, 12, _lt(base, 0.2), 0.78)
	_vl(c, 1, 2, 12, _lt(base, 0.12), 0.76)
	_hl(c, 2, 14, 13, _dk(face, 0.22), 0.64)
	_vl(c, 14, 2, 13, _dk(face, 0.2), 0.64)
	# four 5x5 inset armour plates with corner rivets
	for oy: int in [2, 9]:
		for ox: int in [2, 9]:
			_f(c, ox, oy, 5, 5, _dk(face, 0.1), 0.66)
			_hl(c, ox, oy, 5, _dk(face, 0.3), 0.62)
			_vl(c, ox, oy, 5, _dk(face, 0.3), 0.62)
			_hl(c, ox, oy + 4, 5, _lt(face, 0.14), 0.72)
			_vl(c, ox + 4, oy, 5, _lt(face, 0.14), 0.72)
			_p(c, ox + 1, oy + 1, rib_hi, 0.84)
			_p(c, ox + 3, oy + 1, rib, 0.8)
			_p(c, ox + 1, oy + 3, rib, 0.8)
			_p(c, ox + 3, oy + 3, rib_lo, 0.78)
			_p(c, ox + 2, oy + 2, _dk(face, 0.04), 0.72)
	# heavy cross ribs through the centre gap (cols 7..8, rows 7..8)
	for y in range(1, 15):
		_p(c, 7, y, rib_hi, 0.88)
		_p(c, 8, y, rib_lo, 0.78)
	for x in range(1, 15):
		_p(c, x, 7, rib_hi, 0.88)
		_p(c, x, 8, rib_lo, 0.78)
	# raised central boss with a 2x2 bolt
	_f(c, 6, 6, 4, 4, rib, 0.92)
	_hl(c, 6, 6, 4, rib_hi, 0.96)
	_vl(c, 6, 6, 4, rib_hi, 0.96)
	_hl(c, 6, 9, 4, rib_lo, 0.84)
	_vl(c, 9, 6, 4, rib_lo, 0.84)
	_bolt(c, 7, 7, rib_hi, rib, rib_lo, 0.98)

static func _wall_glass(c: PixelCanvas, base: Color) -> void:
	var frame_hi: Color = Color(0.52, 0.68, 0.78)
	var frame_lt: Color = Color(0.38, 0.54, 0.65)
	var frame: Color = Color(0.3, 0.44, 0.55)
	var frame_dk: Color = Color(0.15, 0.25, 0.33)
	var frame_dp: Color = Color(0.09, 0.16, 0.22)
	var pane: Color = ArtStyle.mixc(base, Color(0.3, 0.78, 0.95), 0.45)
	# opaque frame fill (all glass panes are painted over it with explicit alpha)
	_f(c, 0, 0, S, S, frame_dp, 0.84)
	_hl(c, 1, 0, 14, frame_hi, 0.88)
	_vl(c, 0, 1, 14, frame_lt, 0.86)
	_hl(c, 1, 15, 14, frame_dk, 0.82)
	_vl(c, 15, 1, 14, _lt(frame_dk, 0.08), 0.82)
	_p(c, 0, 0, _lt(frame_hi, 0.12), 0.9)
	_p(c, 15, 0, frame, 0.84)
	_p(c, 0, 15, frame, 0.84)
	_p(c, 15, 15, frame_dp, 0.8)
	# four 6x6 panes with diagonal sky reflections and white glints
	for p in 4:
		var px0: int = 1 if (p & 1) == 0 else 9
		var py0: int = 1 if p < 2 else 9
		for ly in 6:
			for lx in 6:
				var k: int = lx + ly
				var col: Color = pane
				var a: float = 0.82
				if k == 2 or k == 3:
					col = _lt(pane, 0.34)
					a = 0.88
				elif k == 4:
					col = _lt(pane, 0.16)
					a = 0.85
				elif k >= 8:
					col = ArtStyle.mixc(pane, Color(0.08, 0.36, 0.58), clampf(0.45 + float(k - 8) * 0.1, 0.0, 0.85))
					a = 0.86
				if (lx == 2 and ly == 0) or (lx == 0 and ly == 2):
					col = Color(0.88, 0.99, 1.0)
					a = 0.92
				_pxa(c, px0 + lx, py0 + ly, col, a, 0.5)
	# mullions: 2px cross bars with bright top/left and shaded bottom/right
	_vl(c, 7, 1, 14, frame_hi, 0.86)
	_vl(c, 8, 1, 14, frame_dk, 0.8)
	_hl(c, 1, 7, 14, _lt(frame_hi, 0.06), 0.87)
	_hl(c, 1, 8, 14, frame_dk, 0.8)
	_p(c, 7, 7, _lt(frame_hi, 0.16), 0.9)

# ================================================================== machines

static func _machine(c: PixelCanvas, key: String) -> void:
	match key:
		"machine_0":
			_machine_pipes(c)
		"machine_1":
			_machine_vent(c)
		"machine_2":
			_machine_coils(c)
		_:
			_machine_block(c)

static func _machine_pipes(c: PixelCanvas) -> void:
	var bay: Color = Color(0.09, 0.11, 0.15)
	_f(c, 0, 0, S, S, bay, 0.38)
	_hl(c, 0, 0, S, Color(0.22, 0.27, 0.35), 0.42)
	_hl(c, 0, 15, S, Color(0.055, 0.07, 0.095), 0.36)
	_vl(c, 0, 1, 14, Color(0.14, 0.17, 0.22), 0.4)
	_vl(c, 15, 1, 14, Color(0.06, 0.075, 0.1), 0.4)
	# top steel pipe rows 2..5 (cool steel) and bottom steel pipe rows 10..13
	var top_rows: Array = [
		[Color(0.76, 0.82, 0.91), 0.84],
		[Color(0.56, 0.62, 0.72), 0.8],
		[Color(0.4, 0.46, 0.56), 0.74],
		[Color(0.22, 0.26, 0.34), 0.66],
	]
	var bot_rows: Array = [
		[Color(0.64, 0.7, 0.79), 0.82],
		[Color(0.46, 0.52, 0.62), 0.8],
		[Color(0.3, 0.35, 0.44), 0.74],
		[Color(0.16, 0.19, 0.25), 0.66],
	]
	for x in S:
		for i in 4:
			_p(c, x, 2 + i, top_rows[i][0] as Color, float(top_rows[i][1]))
			_p(c, x, 10 + i, bot_rows[i][0] as Color, float(bot_rows[i][1]))
	# copper conduit rows 7..8 between dark gaps
	for x in S:
		_p(c, x, 6, Color(0.055, 0.065, 0.09), 0.32)
		_p(c, x, 7, Color(0.76, 0.5, 0.26), 0.66)
		_p(c, x, 8, Color(0.42, 0.26, 0.14), 0.6)
		_p(c, x, 9, Color(0.055, 0.065, 0.09), 0.32)
	for x: int in [1, 2, 5, 6, 9, 13, 14]:
		_p(c, x, 7, Color(0.96, 0.68, 0.36), 0.68)
	# clamp bands across the steel pipes at cols 3..4 and 11..12
	for cx: int in [3, 11]:
		for x: int in [cx, cx + 1]:
			for i in 6:
				_p(c, x, 1 + i, Color(0.26, 0.3, 0.38) if x == cx else Color(0.15, 0.18, 0.24), 0.88)
				_p(c, x, 9 + i, Color(0.26, 0.3, 0.38) if x == cx else Color(0.15, 0.18, 0.24), 0.88)
		_p(c, cx, 1, Color(0.56, 0.63, 0.74), 0.92)
		_p(c, cx, 9, Color(0.56, 0.63, 0.74), 0.92)
		_p(c, cx, 6, Color(0.4, 0.46, 0.56), 0.9)
		_p(c, cx, 14, Color(0.4, 0.46, 0.56), 0.9)
	# copper coupling at cols 6..7
	for x: int in [6, 7]:
		_p(c, x, 6, Color(0.56, 0.38, 0.22), 0.76)
		_p(c, x, 7, Color(0.88, 0.6, 0.32), 0.76)
		_p(c, x, 8, Color(0.52, 0.32, 0.17), 0.7)
		_p(c, x, 9, Color(0.24, 0.17, 0.12), 0.68)
	# rail rivets
	for x: int in [1, 6, 9, 14]:
		_p(c, x, 0, Color(0.34, 0.4, 0.5), 0.46)
		_p(c, x, 15, Color(0.15, 0.18, 0.24), 0.4)

static func _machine_vent(c: PixelCanvas) -> void:
	var bay: Color = Color(0.09, 0.105, 0.14)
	var f_hi: Color = Color(0.7, 0.76, 0.85)
	var f_lt: Color = Color(0.54, 0.6, 0.7)
	var f_md: Color = Color(0.4, 0.46, 0.55)
	var f_dk: Color = Color(0.24, 0.28, 0.36)
	var f_dp: Color = Color(0.12, 0.15, 0.2)
	var gap: Color = Color(0.045, 0.055, 0.075)
	_f(c, 0, 0, S, S, bay, 0.38)
	_hl(c, 0, 0, S, Color(0.22, 0.27, 0.35), 0.42)
	_hl(c, 0, 15, S, Color(0.055, 0.07, 0.095), 0.36)
	# raised vent frame 1..14
	_f(c, 1, 1, 14, 14, f_md, 0.72)
	_hl(c, 1, 1, 14, f_hi, 0.8)
	_vl(c, 1, 1, 14, f_lt, 0.78)
	_hl(c, 1, 14, 14, f_dk, 0.66)
	_vl(c, 14, 1, 14, f_dk, 0.66)
	_hl(c, 2, 2, 12, f_lt, 0.76)
	_vl(c, 2, 2, 12, _lt(f_md, 0.08), 0.72)
	# corner bolts on the frame
	for p: Vector2i in [Vector2i(1, 1), Vector2i(13, 1), Vector2i(1, 13), Vector2i(13, 13)]:
		_bolt(c, p.x, p.y, _lt(f_hi, 0.1), f_md, _dk(f_dk, 0.1), 0.86)
	# dark recessed grille cavity 3..12
	_f(c, 3, 3, 10, 10, gap, 0.32)
	_hl(c, 3, 3, 10, Color(0.02, 0.03, 0.045), 0.26)
	_vl(c, 3, 3, 10, Color(0.02, 0.03, 0.045), 0.26)
	# three louvre slats: lit top edge, shaded lower edge, deep slot between
	var slat_hi: Color = Color(0.68, 0.74, 0.83)
	var slat_lo: Color = Color(0.28, 0.33, 0.42)
	for sx in range(4, 12):
		_p(c, sx, 4, slat_hi, 0.66)
		_p(c, sx, 5, slat_lo, 0.52)
		_p(c, sx, 7, slat_hi, 0.66)
		_p(c, sx, 8, slat_lo, 0.52)
		_p(c, sx, 10, slat_hi, 0.64)
		_p(c, sx, 11, slat_lo, 0.5)
		_p(c, sx, 12, Color(0.03, 0.04, 0.055), 0.3)
	# centre vertical support bar
	for sy in range(4, 13):
		_p(c, 7, sy, f_lt, 0.72)
		_p(c, 8, sy, f_dk, 0.68)
	_p(c, 7, 4, _lt(f_hi, 0.08), 0.76)
	_p(c, 7, 12, f_dk, 0.66)
	# small hazard label on the bottom frame band
	for i in 3:
		_p(c, 6 + i, 14, HAZARD_Y if (i & 1) == 0 else HAZARD_D, 0.68)

static func _machine_coils(c: PixelCanvas) -> void:
	var bay: Color = Color(0.1, 0.105, 0.13)
	var steel: Color = Color(0.44, 0.49, 0.58)
	var c_hi: Color = Color(0.98, 0.68, 0.34)
	var c_mid: Color = Color(0.74, 0.43, 0.2)
	var c_dk: Color = Color(0.4, 0.22, 0.11)
	_f(c, 0, 0, S, S, bay, 0.38)
	_hl(c, 0, 0, S, Color(0.23, 0.25, 0.3), 0.42)
	_hl(c, 0, 15, S, Color(0.06, 0.065, 0.085), 0.36)
	for y in S:
		for x in S:
			var dx: float = float(x) - 7.5
			var dy: float = float(y) - 7.5
			var d: float = sqrt(dx * dx + dy * dy)
			if d > 7.25:
				continue
			if d > 6.05:
				var col: Color = steel
				if dx + dy < -2.5:
					col = _lt(steel, 0.26)
				elif dx + dy > 3.0:
					col = _dk(steel, 0.36)
				_p(c, x, y, col, 0.82)
			elif d > 3.55:
				# copper induction windings: alternating angular segments, two radial bands
				var ang: float = atan2(dy, dx) + PI
				var seg: int = int(floor(ang / (PI / 8.0)))
				var band_inner: bool = d <= 4.8
				var lit: bool = ((seg + (1 if band_inner else 0)) & 1) == 0
				var col2: Color = c_hi if lit else c_mid
				if band_inner:
					col2 = c_mid if lit else c_dk
				if dx + dy < -3.0 and lit:
					col2 = _lt(col2, 0.14)
				_p(c, x, y, col2, 0.78)
			elif d > 2.05:
				# glowing inner energy ring
				var col3: Color = Color(0.98, 0.74, 0.3)
				if d <= 2.8:
					col3 = Color(0.8, 0.48, 0.14)
				_p(c, x, y, col3, 0.72)
				c.glow_px(x, y, Color(0.92, 0.5, 0.12) if d > 2.8 else Color(0.88, 0.44, 0.1))
			else:
				# white-hot core
				_p(c, x, y, Color(1.0, 0.96, 0.8), 0.74)
				c.glow_px(x, y, Color(1.0, 0.76, 0.34))
	# steel clamp tabs at the cardinals over the housing ring
	_f(c, 7, 0, 2, 2, _lt(steel, 0.34), 0.88)
	_hl(c, 7, 1, 2, _lt(steel, 0.08), 0.84)
	_f(c, 7, 14, 2, 2, steel, 0.84)
	_hl(c, 7, 15, 2, _dk(steel, 0.34), 0.8)
	_f(c, 0, 7, 2, 2, _lt(steel, 0.34), 0.88)
	_vl(c, 1, 7, 2, _lt(steel, 0.08), 0.84)
	_f(c, 14, 7, 2, 2, steel, 0.84)
	_vl(c, 15, 7, 2, _dk(steel, 0.34), 0.8)
	# corner mount bolts
	for p: Vector2i in [Vector2i(1, 1), Vector2i(14, 1), Vector2i(1, 14), Vector2i(14, 14)]:
		_p(c, p.x, p.y, Color(0.52, 0.58, 0.68), 0.52)

static func _machine_block(c: PixelCanvas) -> void:
	var bay: Color = Color(0.09, 0.105, 0.14)
	_f(c, 0, 0, S, S, bay, 0.38)
	_hl(c, 0, 0, S, Color(0.22, 0.27, 0.35), 0.42)
	_hl(c, 0, 15, S, Color(0.055, 0.07, 0.095), 0.36)
	# top and bottom bay rails with rivets
	_hl(c, 1, 1, 14, Color(0.18, 0.21, 0.28), 0.44)
	_hl(c, 1, 14, 14, Color(0.13, 0.15, 0.2), 0.42)
	for p: Vector2i in [Vector2i(2, 2), Vector2i(5, 2), Vector2i(8, 2), Vector2i(2, 13), Vector2i(8, 13), Vector2i(11, 13)]:
		_p(c, p.x, p.y, Color(0.38, 0.43, 0.52), 0.46)
	# amber warning tag in the bottom bay
	for x in [4, 5, 6]:
		_p(c, x, 13, Color(0.78, 0.6, 0.2), 0.46)
	# cylinder block rows 4..11, cols 1..14: lit top to shaded bottom + cooling fin grooves
	var rows: Array = [
		Color(0.72, 0.78, 0.87),
		Color(0.58, 0.64, 0.74),
		Color(0.48, 0.54, 0.64),
		Color(0.4, 0.45, 0.55),
		Color(0.33, 0.38, 0.47),
		Color(0.27, 0.31, 0.4),
		Color(0.2, 0.24, 0.31),
		Color(0.13, 0.16, 0.21),
	]
	for y in 8:
		var row: Color = rows[y] as Color
		for x in range(1, 15):
			var col: Color = row
			var hgt: float = 0.8 - float(y) * 0.025
			if x == 1 or x == 14:
				col = _dk(row, 0.18)
			elif x == 2:
				col = _lt(row, 0.08)
			elif x == 13:
				col = _dk(row, 0.1)
			elif x == 5 or x == 8 or x == 11:
				col = _dk(row, 0.4)
			elif x == 6 or x == 9 or x == 12:
				col = _lt(row, 0.14)
			_p(c, x, 4 + y, col, hgt)
	# end-cap studs
	for p: Vector2i in [Vector2i(1, 5), Vector2i(1, 10), Vector2i(14, 5), Vector2i(14, 10)]:
		_p(c, p.x, p.y, Color(0.66, 0.72, 0.82), 0.86)
	# green status LED top-right (2x2, emissive)
	_f(c, 10, 1, 4, 2, Color(0.05, 0.07, 0.09), 0.5)
	_p(c, 11, 1, Color(0.68, 1.0, 0.72), 0.56)
	_p(c, 12, 1, Color(0.5, 0.95, 0.56), 0.56)
	_p(c, 11, 2, Color(0.5, 0.95, 0.56), 0.56)
	_p(c, 12, 2, GREEN_DIM, 0.56)
	for p: Vector2i in [Vector2i(11, 1), Vector2i(12, 1), Vector2i(11, 2), Vector2i(12, 2)]:
		c.glow_px(p.x, p.y, GREEN_GLOW if p.x == 11 and p.y == 1 else _dk(GREEN_GLOW, 0.12))

# ================================================================== doors, hatches, docks

static func _door(c: PixelCanvas, key: String) -> void:
	match key:
		"door_closed":
			_door_slab(c, false)
		"door_locked":
			_door_slab(c, true)
		"door_open":
			_door_open(c)
		"hatch_closed":
			_hatch(c, false)
		"hatch_open":
			_hatch(c, true)
		"dock_closed":
			_dock(c, false)
		"dock_open":
			_dock(c, true)

## Steel frame posts at cols 0..1 and 14..15 for every horizontal door / hatch / dock tile.
static func _door_posts(c: PixelCanvas) -> void:
	for y in S:
		var fc: Color = D_FRAME
		if y == 0:
			fc = D_FRAME_HI
		elif y == 15:
			fc = D_FRAME_DK
		_p(c, 0, y, fc, 0.88)
		_p(c, 15, y, _dk(fc, 0.24), 0.86)
	# top and bottom post caps (inner columns)
	_p(c, 1, 0, _dk(D_FRAME_HI, 0.2), 0.84)
	_p(c, 14, 0, D_FRAME, 0.84)
	_p(c, 1, 15, D_FRAME_DK, 0.82)
	_p(c, 14, 15, D_OUT, 0.8)
	# inner post seams
	for yy in [1, 3, 4, 6, 7, 8, 9, 11, 12, 14]:
		_p(c, 1, yy, _dk(D_FRAME, 0.24), 0.8)
		_p(c, 14, yy, _dk(D_FRAME, 0.32), 0.8)
		_p(c, 0, yy, _lt(D_FRAME, 0.06), 0.86)
		_p(c, 15, yy, _dk(D_FRAME, 0.3), 0.84)
	# rivets on the outer post edges
	for yy: int in [2, 5, 10, 13]:
		_p(c, 0, yy, D_FRAME_HI, 0.92)
		_p(c, 15, yy, D_FRAME, 0.88)
		_p(c, 1, yy, D_FRAME, 0.84)
		_p(c, 14, yy, D_FRAME_DK, 0.82)
	_p(c, 0, 0, D_FRAME_HI, 0.92)
	_p(c, 15, 0, D_FRAME_DK, 0.88)
	_p(c, 0, 15, D_FRAME_DK, 0.86)
	_p(c, 15, 15, D_OUT, 0.84)

## Horizontal sliding door: frame posts at cols 0..1 / 14..15, two panels meeting at the centre.
static func _door_slab(c: PixelCanvas, locked: bool) -> void:
	var panel: Color = D_PANEL
	var panel_hi: Color = D_PANEL_HI
	var panel_dk: Color = D_PANEL_DK
	var strip: Color = AMBER
	var strip_dim: Color = AMBER_DIM
	var glow: Color = AMBER_GLOW
	if locked:
		panel = Color(0.25, 0.28, 0.37)
		panel_hi = Color(0.4, 0.44, 0.56)
		panel_dk = Color(0.14, 0.16, 0.23)
		strip = RED
		strip_dim = RED_DIM
		glow = RED_GLOW
	var panel_dp: Color = _dk(panel_dk, 0.4)
	# dark track rails top/bottom
	_hl(c, 2, 0, 12, D_OUT, 0.42)
	_hl(c, 2, 15, 12, D_OUT, 0.42)
	# panel body cols 2..13 rows 1..14 with two mirrored leaves meeting at the centre seam
	for y in range(1, 15):
		for x in range(2, 14):
			var col: Color = panel
			if x <= 7:
				if x == 2:
					col = panel_hi
				elif x == 3:
					col = _lt(panel, 0.05)
				elif x <= 5:
					col = panel
				elif x == 6:
					col = panel_dk
				else:
					col = panel_dp
			else:
				if x == 13:
					col = panel_hi
				elif x == 12:
					col = _lt(panel, 0.05)
				elif x >= 10:
					col = panel
				elif x == 9:
					col = panel_dk
				else:
					col = panel_dp
			_p(c, x, y, col, 0.74)
	# top/bottom bevel highlight & shade
	for x in range(2, 14):
		if x == 7 or x == 8:
			_p(c, x, 1, panel_dp, 0.68)
			_p(c, x, 14, panel_dp, 0.6)
		else:
			_p(c, x, 1, _lt(panel_hi, 0.18), 0.8)
			_p(c, x, 14, _dk(panel, 0.32), 0.64)
	# centre seam deep groove
	for y in range(2, 14):
		_p(c, 7, y, panel_dp, 0.66)
		_p(c, 8, y, panel_dp, 0.66)
	# horizontal panel grooves rows 3 and 12
	for x: int in [3, 4, 5, 6, 9, 10, 11, 12]:
		_p(c, x, 3, _dk(panel, 0.34), 0.68)
		_p(c, x, 12, _dk(panel, 0.34), 0.68)
		_p(c, x, 4, _lt(panel, 0.06), 0.76)
		_p(c, x, 13, panel, 0.74)
	# small vent recesses on each leaf (rows 4..5)
	for x: int in [4, 5, 10, 11]:
		_p(c, x, 4, _dk(panel, 0.3), 0.7)
		_p(c, x, 5, _dk(panel, 0.16), 0.68)
	# rivets
	for p: Vector2i in [Vector2i(3, 2), Vector2i(12, 2), Vector2i(3, 13), Vector2i(12, 13), Vector2i(3, 8), Vector2i(12, 8)]:
		_p(c, p.x, p.y, _lt(panel_hi, 0.14), 0.86)
		_p(c, p.x, p.y + 1, _dk(panel, 0.3), 0.7)
	# recessed lower plate rows 10..11
	for x: int in [4, 5, 6, 9, 10, 11]:
		_p(c, x, 10, _dk(panel, 0.22), 0.7)
		_p(c, x, 11, _lt(panel, 0.03), 0.74)
	# light strip across both leaves rows 6..7
	for x: int in [2, 3, 4, 5, 6, 9, 10, 11, 12, 13]:
		_p(c, x, 6, strip, 0.8)
		c.glow_px(x, 6, glow)
		_p(c, x, 7, strip_dim, 0.78)
		c.glow_px(x, 7, _dk(glow, 0.22))
	_p(c, 3, 6, _lt(strip, 0.25), 0.82)
	_p(c, 12, 6, _lt(strip, 0.25), 0.82)
	if locked:
		# central lock clamp over the seam with a red warning core
		c.no_glow_fill(5, 5, 6, 6)
		_f(c, 5, 5, 6, 6, _dk(panel_dk, 0.25), 0.9)
		_box(c, 5, 5, 6, 6, D_FRAME_DK, 0.94)
		_f(c, 6, 6, 4, 4, Color(0.21, 0.24, 0.31), 0.92)
		_hl(c, 6, 6, 4, D_FRAME_HI, 0.96)
		_vl(c, 6, 6, 4, D_FRAME, 0.94)
		_hl(c, 6, 9, 4, D_FRAME_DK, 0.86)
		_vl(c, 9, 6, 4, D_FRAME_DK, 0.86)
		_p(c, 7, 7, Color(1.0, 0.34, 0.34), 0.94)
		_p(c, 8, 7, RED, 0.94)
		_p(c, 7, 8, RED, 0.94)
		_p(c, 8, 8, RED_DIM, 0.94)
		c.glow_px(7, 7, Color(1.0, 0.3, 0.28))
		c.glow_px(8, 7, RED_GLOW)
		c.glow_px(7, 8, RED_GLOW)
		c.glow_px(8, 8, _dk(RED_GLOW, 0.2))
	# draw posts last so the frame overlaps panel edges cleanly
	_door_posts(c)

static func _door_open(c: PixelCanvas) -> void:
	var panel: Color = D_PANEL
	var panel_hi: Color = D_PANEL_HI
	var panel_dk: Color = D_PANEL_DK
	_hl(c, 2, 0, 12, D_OUT, 0.42)
	_hl(c, 2, 15, 12, D_OUT, 0.42)
	# retracted panel stacks at cols 2..3 and 12..13
	for y in range(1, 15):
		_p(c, 2, y, panel_hi, 0.78)
		_p(c, 3, y, panel_dk, 0.72)
		_p(c, 12, y, panel_dk, 0.72)
		_p(c, 13, y, panel_hi, 0.76)
	for yy: int in [2, 5, 9, 12]:
		_p(c, 3, yy, _dk(panel_dk, 0.3), 0.68)
		_p(c, 12, yy, _dk(panel_dk, 0.3), 0.68)
	_p(c, 2, 1, _lt(panel_hi, 0.2), 0.82)
	_p(c, 13, 1, _lt(panel_hi, 0.2), 0.8)
	_p(c, 2, 14, _dk(panel, 0.3), 0.66)
	_p(c, 13, 14, _dk(panel, 0.3), 0.66)
	# exposed deck through the opening cols 4..11
	_f(c, 4, 1, 8, 14, D_FLOOR, 0.5)
	_hl(c, 4, 1, 8, D_FLOOR_HI, 0.5)
	_hl(c, 4, 14, 8, D_OUT, 0.46)
	_hl(c, 4, 13, 8, D_FLOOR_DK, 0.5)
	_vl(c, 4, 1, 13, D_FLOOR_DK, 0.5)
	_vl(c, 11, 1, 13, D_FLOOR_DK, 0.5)
	_hl(c, 5, 7, 6, D_FLOOR_DK, 0.5)
	_hl(c, 5, 8, 6, _lt(D_FLOOR, 0.06), 0.5)
	for p: Vector2i in [Vector2i(6, 4), Vector2i(9, 4), Vector2i(6, 10), Vector2i(9, 10)]:
		_p(c, p.x, p.y, _lt(D_FLOOR, 0.12), 0.5)
		_p(c, p.x + 1, p.y + 1, D_FLOOR_DK, 0.5)
	# small amber indicators on the retracted stacks
	for sx: int in [2, 3, 12, 13]:
		_p(c, sx, 6, AMBER, 0.8)
		c.glow_px(sx, 6, AMBER_GLOW)
		_p(c, sx, 7, AMBER_DIM, 0.78)
		c.glow_px(sx, 7, _dk(AMBER_GLOW, 0.24))
	_door_posts(c)

## 2px rounded steel frame ring around a hatch / dock tile; cols/rows 2..13 are left for content.
static func _hatch_frame(c: PixelCanvas, pal: Array) -> void:
	var f_hi: Color = pal[0] as Color
	var f_lt: Color = pal[1] as Color
	var f_md: Color = pal[2] as Color
	var f_dk: Color = pal[3] as Color
	var f_dp: Color = pal[4] as Color
	_f(c, 0, 0, S, S, f_dp, 0.36)
	_p(c, 0, 0, f_dp, 0.36)
	_p(c, 15, 0, f_dp, 0.36)
	_p(c, 0, 15, f_dp, 0.36)
	_p(c, 15, 15, f_dp, 0.34)
	# outer top edge + inner top bevel
	_hl(c, 1, 0, 14, f_hi, 0.82)
	_hl(c, 1, 1, 14, f_lt, 0.76)
	# left band (outer lit, inner mid)
	_vl(c, 0, 1, 14, f_lt, 0.76)
	_vl(c, 1, 1, 14, f_md, 0.72)
	# right band (inner dark, outer deeper)
	_vl(c, 14, 1, 14, f_dk, 0.68)
	_vl(c, 15, 1, 14, _dk(f_dk, 0.2), 0.64)
	# bottom band
	_hl(c, 1, 14, 14, _dk(f_dk, 0.16), 0.62)
	_hl(c, 1, 15, 14, f_dp, 0.42)
	# rounded corner highlights
	_p(c, 1, 0, _lt(f_hi, 0.12), 0.84)
	_p(c, 14, 0, f_hi, 0.8)
	_p(c, 0, 1, _lt(f_lt, 0.05), 0.78)
	_p(c, 0, 14, f_dk, 0.68)
	_p(c, 15, 1, f_dk, 0.68)
	# small bolts on the top/bottom frame bands
	for bx: int in [4, 7, 10]:
		_p(c, bx, 1, _lt(f_hi, 0.1), 0.82)
		_p(c, bx + 1, 1, f_md, 0.74)
		_p(c, bx, 14, f_md, 0.68)
		_p(c, bx + 1, 14, _dk(f_dk, 0.2), 0.62)

static func _hatch(c: PixelCanvas, is_open: bool) -> void:
	_hatch_frame(c, [Color(0.74, 0.79, 0.87), Color(0.56, 0.61, 0.7), Color(0.42, 0.47, 0.56), Color(0.26, 0.3, 0.38), Color(0.1, 0.13, 0.18)])
	if not is_open:
		# hazard-striped hatch plate 2..13
		for y in range(2, 14):
			for x in range(2, 14):
				var yellow: bool = ((x + y) & 3) < 2
				var col: Color = HAZARD_Y if yellow else HAZARD_D
				if y == 2:
					col = _lt(col, 0.16)
				elif y == 13:
					col = _dk(col, 0.24)
				_p(c, x, y, col, 0.68)
		# octagonal steel hatch assembly inside the hazard plate
		for y in range(2, 14):
			for x in range(2, 14):
				var dx: float = float(x) - 7.5
				var dy: float = float(y) - 7.5
				var d: float = sqrt(dx * dx + dy * dy)
				if d > 4.45:
					continue
				if d > 3.55:
					var col2: Color = Color(0.56, 0.62, 0.72)
					if dx + dy < -1.6:
						col2 = Color(0.8, 0.86, 0.94)
					elif dx + dy > 2.0:
						col2 = Color(0.32, 0.37, 0.46)
					_p(c, x, y, col2, 0.86)
				elif d > 2.65:
					var dish: Color = Color(0.24, 0.28, 0.35)
					if dx + dy < -1.0:
						dish = Color(0.34, 0.39, 0.48)
					elif dx + dy > 1.4:
						dish = Color(0.16, 0.19, 0.25)
					_p(c, x, y, dish, 0.76)
				else:
					var boss: Color = Color(0.5, 0.56, 0.66)
					if dx + dy < -0.8:
						boss = Color(0.68, 0.74, 0.83)
					elif dx + dy > 1.0:
						boss = Color(0.34, 0.39, 0.48)
					_p(c, x, y, boss, 0.88)
		# radial bolts on the outer ring
		for p: Vector2i in [Vector2i(5, 4), Vector2i(10, 4), Vector2i(5, 11), Vector2i(10, 11)]:
			_p(c, p.x, p.y, Color(0.88, 0.92, 0.97), 0.92)
			_p(c, p.x + 1, p.y, Color(0.5, 0.56, 0.66), 0.86)
		# centre locking bar + hub
		_f(c, 5, 7, 6, 2, Color(0.2, 0.23, 0.3), 0.92)
		_hl(c, 5, 7, 6, Color(0.54, 0.6, 0.7), 0.94)
		_f(c, 7, 6, 2, 4, Color(0.3, 0.34, 0.42), 0.94)
		_p(c, 7, 6, Color(0.76, 0.81, 0.89), 0.96)
		_p(c, 8, 9, Color(0.14, 0.17, 0.22), 0.9)
		_f(c, 7, 7, 2, 2, Color(0.84, 0.88, 0.94), 0.96)
		_p(c, 8, 8, Color(0.42, 0.47, 0.56), 0.94)
	else:
		# open hatch: hazard-striped side rails cols 2..3 and 12..13, deck cavity cols 4..11
		for y in range(2, 14):
			for x: int in [2, 3, 12, 13]:
				var yellow: bool = (((x - 2) + (y - 2)) & 3) < 2
				var col: Color = HAZARD_Y if yellow else HAZARD_D
				if y == 2:
					col = _lt(col, 0.14)
				elif y == 13:
					col = _dk(col, 0.22)
				elif x == 3 or x == 12:
					col = _dk(col, 0.1)
				_p(c, x, y, col, 0.7)
		# cavity: dark lip -> lit deck -> shadowed bottom
		_f(c, 4, 2, 8, 12, D_FLOOR, 0.5)
		_hl(c, 4, 2, 8, D_OUT, 0.42)
		_hl(c, 4, 3, 8, D_FLOOR_HI, 0.5)
		_hl(c, 4, 12, 8, D_FLOOR_DK, 0.5)
		_hl(c, 4, 13, 8, D_FLOOR_DK, 0.5)
		_hl(c, 4, 14, 8, D_OUT, 0.42)
		_vl(c, 4, 3, 11, D_FLOOR_DK, 0.5)
		_vl(c, 11, 3, 11, D_FLOOR_DK, 0.5)
		_hl(c, 5, 7, 6, D_FLOOR_DK, 0.5)
		_hl(c, 5, 8, 6, _lt(D_FLOOR, 0.06), 0.5)
		for p: Vector2i in [Vector2i(6, 5), Vector2i(9, 5), Vector2i(6, 10), Vector2i(9, 10)]:
			_p(c, p.x, p.y, _lt(D_FLOOR, 0.1), 0.5)
			_p(c, p.x + 1, p.y + 1, D_FLOOR_DK, 0.5)

static func _dock_clamp_bands(c: PixelCanvas) -> void:
	# toothed clamp collar bands at rows 2..4 (top) and 11..13 (bottom), cols 2..13
	for band in 2:
		var y0: int = 2 if band == 0 else 11
		for x in range(2, 14):
			var tooth: bool = ((x - 2) & 3) < 2
			var base_hi: Color = Color(0.76, 0.82, 0.88) if tooth else Color(0.32, 0.36, 0.44)
			var base_md: Color = Color(0.56, 0.62, 0.7) if tooth else Color(0.2, 0.24, 0.3)
			var base_lo: Color = Color(0.34, 0.39, 0.47) if tooth else Color(0.12, 0.15, 0.2)
			if band == 0:
				_p(c, x, y0, _lt(base_hi, 0.08), 0.82)
				_p(c, x, y0 + 1, base_md, 0.78)
				_p(c, x, y0 + 2, base_lo, 0.72)
			else:
				_p(c, x, y0, base_md, 0.76)
				_p(c, x, y0 + 1, base_hi, 0.78)
				_p(c, x, y0 + 2, base_lo, 0.68)

static func _dock(c: PixelCanvas, is_open: bool) -> void:
	_hatch_frame(c, [Color(0.72, 0.78, 0.84), Color(0.54, 0.6, 0.68), Color(0.4, 0.46, 0.54), Color(0.25, 0.3, 0.37), Color(0.1, 0.13, 0.17)])
	_dock_clamp_bands(c)
	if not is_open:
		# shut dock collar: two heavy slab halves meeting on a dark centre seam, rows 5..10
		var slab: Color = Color(0.4, 0.44, 0.52)
		var slab_hi: Color = Color(0.58, 0.64, 0.72)
		var slab_lt: Color = Color(0.48, 0.53, 0.61)
		var slab_dk: Color = Color(0.3, 0.34, 0.42)
		var slab_dp: Color = Color(0.18, 0.21, 0.27)
		var seam: Color = Color(0.07, 0.09, 0.12)
		# left slab cols 2..6, right slab cols 9..13, seam cols 7..8
		for y in range(5, 11):
			_p(c, 2, y, slab_hi, 0.78)
			_p(c, 3, y, slab_lt, 0.76)
			_p(c, 4, y, slab, 0.74)
			_p(c, 5, y, slab_dk, 0.72)
			_p(c, 6, y, slab_dp, 0.7)
			_p(c, 7, y, seam, 0.64)
			_p(c, 8, y, _dk(seam, 0.15), 0.62)
			_p(c, 9, y, slab_dp, 0.7)
			_p(c, 10, y, slab_dk, 0.72)
			_p(c, 11, y, slab, 0.74)
			_p(c, 12, y, slab_lt, 0.76)
			_p(c, 13, y, slab_hi, 0.78)
		# top highlight & bottom shade
		for x in range(2, 14):
			if x == 7 or x == 8:
				continue
			_p(c, x, 5, _lt(slab_hi, 0.2), 0.82)
			_p(c, x, 10, _dk(slab_dk, 0.22), 0.68)
		# recessed latch groove rows 7..8 on both slabs
		for x: int in [3, 4, 5, 10, 11, 12]:
			_p(c, x, 7, _dk(slab, 0.3), 0.7)
			_p(c, x, 8, _lt(slab, 0.06), 0.74)
		# latch pins near the seam
		for p: Vector2i in [Vector2i(5, 6), Vector2i(10, 6), Vector2i(5, 9), Vector2i(10, 9)]:
			_p(c, p.x, p.y, Color(0.84, 0.88, 0.94), 0.9)
		# yellow caution dashes
		for x: int in [3, 4, 11, 12]:
			_p(c, x, 9, HAZARD_Y, 0.72)
	else:
		# open dock: side piston clamps cols 2..3 and 12..13, green light strips + deck in the middle
		for y in range(5, 11):
			_p(c, 2, y, Color(0.54, 0.6, 0.68), 0.82)
			_p(c, 3, y, Color(0.2, 0.24, 0.31), 0.74)
			_p(c, 12, y, Color(0.2, 0.24, 0.31), 0.74)
			_p(c, 13, y, Color(0.54, 0.6, 0.68), 0.82)
		for yy: int in [6, 9]:
			_p(c, 2, yy, Color(0.3, 0.34, 0.42), 0.78)
			_p(c, 13, yy, Color(0.3, 0.34, 0.42), 0.78)
		_p(c, 2, 5, Color(0.76, 0.82, 0.9), 0.86)
		_p(c, 13, 5, Color(0.76, 0.82, 0.9), 0.86)
		_p(c, 2, 10, Color(0.32, 0.37, 0.45), 0.74)
		_p(c, 13, 10, Color(0.32, 0.37, 0.45), 0.74)
		# deck rows 6..9 cols 4..11
		_f(c, 4, 5, 8, 6, D_FLOOR, 0.5)
		# green emissive strip lights along rows 5 and 10
		for x in range(4, 12):
			var bright: bool = x == 5 or x == 7 or x == 9 or x == 10
			_p(c, x, 5, _lt(GREEN, 0.16) if bright else GREEN, 0.74)
			c.glow_px(x, 5, _lt(GREEN_GLOW, 0.12) if bright else GREEN_GLOW)
			_p(c, x, 10, GREEN_DIM, 0.72)
			c.glow_px(x, 10, _dk(GREEN_GLOW, 0.18))
		_hl(c, 4, 6, 8, D_FLOOR_HI, 0.5)
		_f(c, 4, 7, 8, 2, D_FLOOR, 0.5)
		_hl(c, 4, 9, 8, D_FLOOR_DK, 0.5)
		_vl(c, 4, 6, 4, D_FLOOR_DK, 0.5)
		_vl(c, 11, 6, 4, D_FLOOR_DK, 0.5)
		_hl(c, 5, 7, 6, _dk(D_FLOOR, 0.16), 0.5)
		for p: Vector2i in [Vector2i(6, 7), Vector2i(9, 8)]:
			_p(c, p.x, p.y, _lt(D_FLOOR, 0.12), 0.5)

# ================================================================== props

static func _prop(c: PixelCanvas, key: String) -> void:
	match key:
		"prop_helm":
			_prop_helm(c)
		"prop_terminal":
			_prop_terminal(c)
		"prop_core":
			_prop_core(c)
		"prop_bunk":
			_prop_bunk(c)
		"prop_crate":
			_prop_crate(c)
		"prop_medbed":
			_prop_medbed(c)
		"prop_bench":
			_prop_bench(c)
		"prop_counter":
			_prop_counter(c)
		"prop_stall":
			_prop_stall(c)
		"prop_turret":
			_prop_turret(c)
		_:
			_prop_locker(c)

static func _prop_helm(c: PixelCanvas) -> void:
	_prop_backdrop(c)
	# --- pilot seat (left): orange padded chair with steel armrests, facing the console ---
	_f(c, 0, 1, 8, 14, OUTLINE, 0.44)
	for ay: int in [2, 12]:
		_f(c, 1, ay, 6, 2, Color(0.38, 0.43, 0.52), 0.76)
		_hl(c, 1, ay, 6, Color(0.62, 0.68, 0.79), 0.8)
		_hl(c, 1, ay + 1, 6, Color(0.25, 0.29, 0.37), 0.72)
		_p(c, 6, ay, Color(0.5, 0.56, 0.67), 0.78)
		_p(c, 6, ay + 1, Color(0.2, 0.23, 0.3), 0.7)
	# backrest cols 1..2 rows 4..11
	for y in range(4, 12):
		_p(c, 1, y, Color(0.92, 0.56, 0.28), 0.72)
		_p(c, 2, y, Color(0.7, 0.38, 0.18), 0.68)
	_hl(c, 1, 4, 2, Color(1.0, 0.68, 0.38), 0.74)
	_hl(c, 1, 11, 2, Color(0.5, 0.26, 0.12), 0.66)
	_vl(c, 1, 5, 4, Color(0.98, 0.62, 0.32), 0.72)
	# cushion cols 3..6 rows 4..11
	_f(c, 3, 4, 4, 8, Color(0.74, 0.4, 0.18), 0.68)
	_hl(c, 3, 4, 4, Color(0.94, 0.58, 0.3), 0.72)
	_vl(c, 3, 5, 6, Color(0.86, 0.5, 0.24), 0.7)
	_hl(c, 3, 11, 4, Color(0.52, 0.27, 0.12), 0.66)
	_vl(c, 6, 5, 6, Color(0.6, 0.32, 0.15), 0.68)
	_p(c, 4, 7, Color(0.56, 0.29, 0.13), 0.68)
	_p(c, 4, 8, Color(0.56, 0.29, 0.13), 0.68)
	_p(c, 5, 5, Color(1.0, 0.7, 0.42), 0.72)
	_p(c, 5, 9, Color(0.62, 0.32, 0.15), 0.68)
	# --- helm console (right): dark bezel with two glowing screens and a keypad ---
	_f(c, 8, 1, 8, 14, OUTLINE, 0.44)
	_f(c, 9, 2, 6, 12, Color(0.36, 0.42, 0.52), 0.76)
	_hl(c, 9, 2, 6, Color(0.6, 0.67, 0.79), 0.82)
	_vl(c, 9, 3, 10, Color(0.5, 0.57, 0.68), 0.78)
	_hl(c, 9, 13, 6, Color(0.19, 0.23, 0.3), 0.68)
	_vl(c, 14, 3, 10, Color(0.25, 0.3, 0.38), 0.7)
	# bezel cavity for both screens + keypad
	_f(c, 10, 3, 4, 9, Color(0.06, 0.085, 0.12), 0.62)
	# upper cyan scanner screen rows 4..7 cols 10..13
	var cyan_screen: Array[String] = [
		"####",
		"#..#",
		".#.#",
		"####",
	]
	for ry in 4:
		var line: String = cyan_screen[ry]
		for rx in 4:
			var ch: String = line[rx]
			var col: Color = CYAN_HI if (ch == "#" and ry == 0) else CYAN
			if ch == ".":
				col = _dk(CYAN_DIM, 0.3)
			elif ry == 3:
				col = CYAN_DIM
			_p(c, 10 + rx, 4 + ry, col, 0.74)
			c.glow_px(10 + rx, 4 + ry, _dk(col, 0.12))
	# lower amber chart screen rows 9..10 cols 10..13
	for rx in 4:
		var col_a: Color = AMBER if (rx == 0 or rx == 2) else AMBER_DIM
		_p(c, 10 + rx, 9, col_a, 0.74)
		c.glow_px(10 + rx, 9, _dk(col_a, 0.1))
		_p(c, 10 + rx, 10, AMBER_DIM if (rx == 1 or rx == 3) else _dk(AMBER_DIM, 0.25), 0.72)
		c.glow_px(10 + rx, 10, _dk(AMBER_GLOW, 0.2))
	# keypad row 11 and console front lip 12
	_p(c, 10, 11, AMBER, 0.82)
	_p(c, 12, 11, CYAN, 0.82)
	_p(c, 13, 11, GREEN, 0.82)
	_p(c, 11, 11, Color(0.24, 0.28, 0.36), 0.74)
	_hl(c, 10, 12, 4, Color(0.14, 0.17, 0.23), 0.68)
	_p(c, 10, 12, Color(0.4, 0.46, 0.56), 0.72)
	_p(c, 13, 12, Color(0.4, 0.46, 0.56), 0.72)

static func _prop_terminal(c: PixelCanvas) -> void:
	_prop_backdrop(c)
	_f(c, 1, 1, 14, 14, OUTLINE, 0.44)
	# terminal housing 2..13
	_f(c, 2, 2, 12, 12, Color(0.32, 0.36, 0.45), 0.72)
	_hl(c, 2, 2, 12, Color(0.56, 0.62, 0.73), 0.8)
	_vl(c, 2, 2, 12, Color(0.46, 0.52, 0.63), 0.76)
	_hl(c, 2, 13, 12, Color(0.17, 0.2, 0.27), 0.64)
	_vl(c, 13, 2, 12, Color(0.23, 0.27, 0.35), 0.66)
	# screen bezel 3..12 x 3..10
	_f(c, 3, 3, 10, 8, Color(0.06, 0.08, 0.12), 0.62)
	# glowing teal screen 4..11 x 4..9 with readable text bars + amber cursor
	var teal_hi: Color = Color(0.64, 0.98, 0.96)
	var teal: Color = Color(0.36, 0.88, 0.9)
	var teal_md: Color = Color(0.24, 0.72, 0.78)
	var teal_dk: Color = Color(0.1, 0.36, 0.44)
	var rows: Array[String] = [
		"########",
		"##.##.##",
		"#..#.#..",
		"........",
		"###.#.#.",
		"#.##.#c#",
	]
	for ry in 6:
		var line: String = rows[ry]
		for rx in 8:
			var ch: String = line[rx]
			var col: Color = teal_hi
			if ch == ".":
				col = teal_dk if ry != 3 else Color(0.07, 0.28, 0.36)
			elif ry == 0:
				col = teal_hi
			elif ry >= 5:
				col = teal_md
			else:
				col = teal
			if ch == "c":
				_p(c, 4 + rx, 4 + ry, AMBER, 0.86)
				c.glow_px(4 + rx, 4 + ry, AMBER_GLOW)
				continue
			_p(c, 4 + rx, 4 + ry, col, 0.72)
			c.glow_px(4 + rx, 4 + ry, _dk(col, 0.12))
	# keypad strip rows 11..12
	_f(c, 3, 11, 10, 2, Color(0.1, 0.13, 0.18), 0.66)
	for x: int in [4, 5, 7, 8, 10, 11]:
		_p(c, x, 11, Color(0.46, 0.52, 0.63), 0.76)
		_p(c, x, 12, Color(0.2, 0.24, 0.31), 0.68)
	_p(c, 12, 11, Color(1.0, 0.42, 0.32), 0.82)
	c.glow_px(12, 11, RED_GLOW)
	_p(c, 12, 12, Color(0.5, 0.18, 0.15), 0.68)

static func _prop_core(c: PixelCanvas) -> void:
	_prop_backdrop(c)
	# glowing reactor core in a circular steel housing
	for y in S:
		for x in S:
			var dx: float = float(x) - 7.5
			var dy: float = float(y) - 7.5
			var d: float = sqrt(dx * dx + dy * dy)
			if d > 7.15:
				continue
			if d > 6.3:
				var col: Color = Color(0.48, 0.54, 0.64)
				if dx + dy < -2.5:
					col = Color(0.74, 0.8, 0.9)
				elif dx + dy > 3.0:
					col = Color(0.26, 0.31, 0.4)
				_p(c, x, y, col, 0.84)
			elif d > 5.45:
				_p(c, x, y, Color(0.11, 0.14, 0.2), 0.62)
			elif d > 4.75:
				_p(c, x, y, Color(0.16, 0.62, 0.78), 0.7)
				c.glow_px(x, y, Color(0.12, 0.52, 0.7))
			elif d > 3.55:
				_p(c, x, y, Color(0.34, 0.86, 0.96), 0.72)
				c.glow_px(x, y, Color(0.24, 0.76, 0.92))
			elif d > 2.15:
				_p(c, x, y, Color(0.68, 0.97, 1.0), 0.74)
				c.glow_px(x, y, Color(0.42, 0.9, 1.0))
			else:
				_p(c, x, y, Color(1.0, 1.0, 1.0), 0.76)
				c.glow_px(x, y, Color(0.72, 0.97, 1.0))
	# containment ring bolts on the dark groove
	for p: Vector2i in [Vector2i(4, 3), Vector2i(11, 3), Vector2i(4, 12), Vector2i(11, 12)]:
		_p(c, p.x, p.y, Color(0.54, 0.6, 0.7), 0.8)
	# steel clamp tabs at the cardinals
	_f(c, 7, 0, 2, 3, Color(0.7, 0.77, 0.87), 0.92)
	_vl(c, 8, 0, 3, Color(0.46, 0.52, 0.62), 0.88)
	_f(c, 7, 13, 2, 3, Color(0.5, 0.56, 0.66), 0.88)
	_vl(c, 8, 13, 3, Color(0.28, 0.33, 0.42), 0.84)
	_f(c, 0, 7, 3, 2, Color(0.7, 0.77, 0.87), 0.92)
	_hl(c, 0, 8, 3, Color(0.46, 0.52, 0.62), 0.88)
	_f(c, 13, 7, 3, 2, Color(0.5, 0.56, 0.66), 0.88)
	_hl(c, 13, 8, 3, Color(0.28, 0.33, 0.42), 0.84)
	# corner mounting bolts
	for p: Vector2i in [Vector2i(1, 1), Vector2i(14, 1), Vector2i(1, 14), Vector2i(14, 14)]:
		_p(c, p.x, p.y, Color(0.5, 0.56, 0.66), 0.52)

static func _prop_bunk(c: PixelCanvas) -> void:
	_prop_backdrop(c)
	_f(c, 0, 2, 16, 12, OUTLINE, 0.44)
	# headboard & footboard
	_f(c, 1, 3, 2, 10, Color(0.4, 0.34, 0.26), 0.66)
	_vl(c, 1, 3, 10, Color(0.62, 0.52, 0.38), 0.72)
	_p(c, 1, 3, Color(0.78, 0.66, 0.48), 0.74)
	_p(c, 2, 12, Color(0.24, 0.2, 0.15), 0.62)
	_f(c, 13, 3, 2, 10, Color(0.34, 0.28, 0.22), 0.64)
	_vl(c, 14, 3, 10, Color(0.2, 0.17, 0.13), 0.6)
	_p(c, 13, 3, Color(0.52, 0.44, 0.33), 0.68)
	# top/bottom side rails
	_hl(c, 3, 3, 10, Color(0.56, 0.47, 0.35), 0.7)
	_hl(c, 3, 12, 10, Color(0.24, 0.2, 0.15), 0.62)
	# mattress block cols 3..12 rows 4..11
	_f(c, 3, 4, 10, 8, Color(0.5, 0.55, 0.63), 0.62)
	# white pillow cols 3..6 rows 4..11
	_f(c, 3, 4, 4, 8, Color(0.86, 0.88, 0.87), 0.76)
	_hl(c, 3, 4, 4, Color(0.98, 0.99, 0.98), 0.78)
	_vl(c, 3, 5, 6, Color(0.94, 0.95, 0.94), 0.76)
	_vl(c, 6, 5, 6, Color(0.68, 0.73, 0.76), 0.72)
	_hl(c, 3, 11, 4, Color(0.64, 0.69, 0.72), 0.72)
	_p(c, 4, 5, Color(1.0, 1.0, 1.0), 0.78)
	_p(c, 4, 7, Color(0.74, 0.79, 0.82), 0.74)
	_p(c, 5, 7, Color(0.78, 0.82, 0.85), 0.74)
	_p(c, 4, 8, Color(1.0, 1.0, 1.0), 0.78)
	# teal blanket cols 7..12 rows 4..11
	_f(c, 7, 4, 6, 8, Color(0.24, 0.45, 0.6), 0.7)
	_hl(c, 7, 4, 6, Color(0.56, 0.8, 0.9), 0.74)
	_hl(c, 7, 5, 6, Color(0.42, 0.66, 0.8), 0.72)
	_vl(c, 7, 4, 8, Color(0.48, 0.72, 0.84), 0.72)
	_hl(c, 7, 11, 6, Color(0.15, 0.3, 0.42), 0.66)
	_vl(c, 12, 5, 6, Color(0.17, 0.33, 0.46), 0.68)
	# woven blanket checks + fold crease
	for y in range(6, 11):
		for x in range(8, 12):
			if (((x >> 1) + (y >> 1)) & 1) == 0:
				_p(c, x, y, Color(0.32, 0.56, 0.7), 0.7)
	_vl(c, 10, 6, 5, Color(0.2, 0.39, 0.53), 0.68)

static func _prop_crate(c: PixelCanvas) -> void:
	_prop_backdrop(c)
	_f(c, 1, 2, 14, 12, OUTLINE, 0.44)
	# crate body 2..13 x 3..12
	_f(c, 2, 3, 12, 10, Color(0.56, 0.46, 0.28), 0.74)
	_hl(c, 2, 3, 12, Color(0.8, 0.68, 0.44), 0.82)
	_vl(c, 2, 3, 10, Color(0.72, 0.6, 0.38), 0.8)
	_hl(c, 2, 12, 12, Color(0.34, 0.27, 0.16), 0.66)
	_vl(c, 13, 3, 10, Color(0.4, 0.32, 0.19), 0.68)
	# horizontal panel grooves
	for x in range(3, 13):
		_p(c, x, 5, Color(0.4, 0.32, 0.19), 0.7)
		_p(c, x, 10, Color(0.68, 0.56, 0.35), 0.76)
	# diagonal straps across the body
	var strap: Color = Color(0.28, 0.22, 0.13)
	c.line(4, 4, 11, 11, strap, 1, 0.74)
	c.line(11, 4, 4, 11, strap, 1, 0.74)
	# steel corner brackets 2x2
	for bp: Vector2i in [Vector2i(3, 4), Vector2i(11, 4), Vector2i(3, 10), Vector2i(11, 10)]:
		_f(c, bp.x, bp.y, 2, 2, Color(0.62, 0.68, 0.77), 0.8)
		_p(c, bp.x, bp.y, Color(0.86, 0.9, 0.95), 0.84)
		_p(c, bp.x + 1, bp.y + 1, Color(0.34, 0.39, 0.48), 0.76)
	# central latch 4x4 with dark frame
	_f(c, 5, 5, 6, 6, OUTLINE, 0.84)
	_f(c, 6, 6, 4, 4, Color(0.74, 0.79, 0.86), 0.94)
	_hl(c, 6, 6, 4, Color(0.9, 0.94, 0.98), 0.96)
	_vl(c, 6, 6, 4, Color(0.82, 0.87, 0.93), 0.95)
	_hl(c, 6, 9, 4, Color(0.42, 0.47, 0.56), 0.88)
	_vl(c, 9, 6, 4, Color(0.46, 0.51, 0.6), 0.88)
	_f(c, 7, 7, 2, 2, Color(0.42, 0.47, 0.56), 0.94)
	_p(c, 7, 7, Color(0.92, 0.95, 0.98), 0.96)
	# small amber stencil mark top-left face
	_p(c, 3, 3, Color(0.92, 0.72, 0.26), 0.78)
	_p(c, 4, 3, Color(0.72, 0.54, 0.18), 0.76)

static func _prop_medbed(c: PixelCanvas) -> void:
	_prop_backdrop(c)
	_f(c, 0, 2, 16, 12, OUTLINE, 0.44)
	# head/foot boards (clinical teal-grey)
	_f(c, 1, 3, 2, 10, Color(0.26, 0.4, 0.44), 0.66)
	_vl(c, 1, 3, 10, Color(0.56, 0.74, 0.78), 0.72)
	_p(c, 1, 3, Color(0.76, 0.92, 0.94), 0.74)
	_p(c, 2, 12, Color(0.14, 0.24, 0.28), 0.62)
	_f(c, 13, 3, 2, 10, Color(0.2, 0.32, 0.36), 0.64)
	_vl(c, 14, 3, 10, Color(0.12, 0.2, 0.24), 0.6)
	_p(c, 13, 3, Color(0.4, 0.56, 0.6), 0.68)
	_hl(c, 3, 3, 10, Color(0.42, 0.6, 0.64), 0.7)
	_hl(c, 3, 12, 10, Color(0.14, 0.24, 0.28), 0.62)
	# mattress cols 3..12 rows 4..11
	_f(c, 3, 4, 10, 8, Color(0.7, 0.85, 0.86), 0.62)
	# white pillow cols 3..6 rows 4..11
	_f(c, 3, 4, 4, 8, Color(0.93, 0.97, 0.98), 0.76)
	_hl(c, 3, 4, 4, Color(1.0, 1.0, 1.0), 0.78)
	_vl(c, 6, 5, 6, Color(0.74, 0.84, 0.88), 0.72)
	_hl(c, 3, 11, 4, Color(0.7, 0.82, 0.86), 0.72)
	_p(c, 4, 7, Color(0.8, 0.9, 0.93), 0.74)
	_p(c, 5, 7, Color(0.84, 0.93, 0.95), 0.74)
	# teal blanket cols 7..12 rows 4..11
	_f(c, 7, 4, 6, 8, Color(0.38, 0.7, 0.78), 0.7)
	_hl(c, 7, 4, 6, Color(0.68, 0.93, 0.96), 0.74)
	_hl(c, 7, 5, 6, Color(0.54, 0.84, 0.9), 0.72)
	_vl(c, 7, 4, 8, Color(0.6, 0.88, 0.93), 0.72)
	_hl(c, 7, 11, 6, Color(0.24, 0.5, 0.6), 0.66)
	_vl(c, 12, 5, 6, Color(0.26, 0.52, 0.62), 0.68)
	# red cross emblem on the blanket
	var cross: Color = Color(0.96, 0.36, 0.34)
	var cross_hi: Color = Color(1.0, 0.58, 0.52)
	_p(c, 10, 6, cross, 0.76)
	_p(c, 9, 7, cross, 0.76)
	_p(c, 10, 7, cross_hi, 0.78)
	_p(c, 11, 7, cross, 0.76)
	_p(c, 10, 8, cross, 0.76)

static func _prop_bench(c: PixelCanvas) -> void:
	_prop_backdrop(c)
	_f(c, 1, 1, 14, 14, OUTLINE, 0.44)
	# wooden workbench top 2..13
	var wood: Color = Color(0.52, 0.41, 0.3)
	_f(c, 2, 2, 12, 12, wood, 0.74)
	_hl(c, 2, 2, 12, Color(0.76, 0.61, 0.44), 0.82)
	_vl(c, 2, 2, 12, Color(0.68, 0.54, 0.39), 0.8)
	_hl(c, 2, 13, 12, Color(0.32, 0.25, 0.18), 0.66)
	_vl(c, 13, 2, 12, Color(0.38, 0.3, 0.21), 0.68)
	# wood grain flecks
	for p: Vector2i in [Vector2i(4, 7), Vector2i(5, 7), Vector2i(8, 4), Vector2i(12, 7), Vector2i(3, 9)]:
		_p(c, p.x, p.y, _dk(wood, 0.14), 0.74)
	# bright hand tool top-left
	_p(c, 3, 3, Color(0.88, 0.92, 0.97), 0.88)
	_p(c, 4, 3, Color(0.66, 0.72, 0.81), 0.86)
	_p(c, 3, 4, Color(0.6, 0.66, 0.75), 0.86)
	_p(c, 5, 4, Color(0.46, 0.51, 0.6), 0.84)
	_p(c, 6, 5, Color(0.32, 0.36, 0.44), 0.82)
	# glowing cyan sample vial cols 9..10 rows 3..6
	_p(c, 9, 3, Color(0.5, 0.56, 0.66), 0.86)
	_p(c, 10, 3, Color(0.22, 0.26, 0.34), 0.8)
	_p(c, 9, 4, Color(0.66, 0.99, 1.0), 0.86)
	_p(c, 10, 4, Color(0.44, 0.92, 1.0), 0.84)
	c.glow_px(9, 4, CYAN_HI)
	c.glow_px(10, 4, CYAN_GLOW)
	_p(c, 9, 5, Color(0.44, 0.92, 1.0), 0.84)
	_p(c, 10, 5, Color(0.3, 0.8, 0.9), 0.84)
	c.glow_px(9, 5, CYAN_GLOW)
	c.glow_px(10, 5, _dk(CYAN_GLOW, 0.15))
	_p(c, 9, 6, Color(0.28, 0.7, 0.82), 0.82)
	_p(c, 10, 6, Color(0.2, 0.54, 0.66), 0.8)
	c.glow_px(9, 6, _dk(CYAN_GLOW, 0.34))
	c.glow_px(10, 6, _dk(CYAN_GLOW, 0.42))
	# amber nut / bolt cols 4..5 rows 8..9
	_p(c, 4, 8, Color(0.98, 0.8, 0.34), 0.84)
	_p(c, 5, 8, Color(0.8, 0.6, 0.22), 0.82)
	_p(c, 4, 9, Color(0.72, 0.54, 0.2), 0.82)
	_p(c, 5, 9, Color(0.44, 0.32, 0.12), 0.8)
	# vise / metal clamp block bottom-right rows 8..11 cols 8..11
	_f(c, 8, 8, 4, 4, Color(0.44, 0.48, 0.56), 0.88)
	_hl(c, 8, 8, 4, Color(0.68, 0.74, 0.84), 0.9)
	_vl(c, 8, 8, 4, Color(0.58, 0.64, 0.74), 0.89)
	_hl(c, 8, 11, 4, Color(0.22, 0.26, 0.33), 0.82)
	_vl(c, 11, 8, 4, Color(0.26, 0.3, 0.38), 0.84)
	_p(c, 9, 9, Color(0.84, 0.88, 0.94), 0.92)
	_p(c, 10, 9, Color(0.18, 0.21, 0.27), 0.86)
	_p(c, 9, 10, Color(0.6, 0.66, 0.76), 0.88)
	_p(c, 10, 10, Color(0.32, 0.36, 0.44), 0.84)
	# screwdriver bottom-left row 11
	_p(c, 3, 11, Color(0.94, 0.68, 0.3), 0.84)
	_p(c, 4, 11, Color(0.78, 0.52, 0.22), 0.82)
	_p(c, 5, 11, Color(0.8, 0.85, 0.92), 0.84)
	_p(c, 6, 11, Color(0.56, 0.62, 0.71), 0.82)

static func _prop_counter(c: PixelCanvas) -> void:
	_prop_backdrop(c)
	_f(c, 1, 1, 14, 14, OUTLINE, 0.44)
	# wooden counter top rows 2..8 cols 2..13
	_f(c, 2, 2, 12, 7, Color(0.68, 0.54, 0.36), 0.76)
	_hl(c, 2, 2, 12, Color(0.88, 0.74, 0.52), 0.82)
	_vl(c, 2, 2, 7, Color(0.8, 0.66, 0.46), 0.78)
	_hl(c, 2, 8, 12, Color(0.5, 0.39, 0.26), 0.7)
	_vl(c, 13, 2, 7, Color(0.54, 0.42, 0.28), 0.72)
	# wood grain flecks
	for p: Vector2i in [Vector2i(3, 4), Vector2i(4, 4), Vector2i(6, 6), Vector2i(6, 7)]:
		_p(c, p.x, p.y, Color(0.58, 0.45, 0.3), 0.74)
	# goods on the left: amber box + teal bottle
	_p(c, 4, 4, Color(1.0, 0.84, 0.4), 0.8)
	_p(c, 5, 4, Color(0.86, 0.68, 0.28), 0.78)
	_p(c, 4, 5, Color(0.86, 0.68, 0.28), 0.78)
	_p(c, 5, 5, Color(0.58, 0.44, 0.16), 0.76)
	_p(c, 6, 5, Color(0.5, 0.94, 0.98), 0.8)
	_p(c, 6, 6, Color(0.24, 0.52, 0.6), 0.76)
	# glowing register housing rows 3..7 cols 8..12
	_f(c, 8, 3, 5, 5, OUTLINE, 0.82)
	_f(c, 9, 4, 3, 3, Color(0.18, 0.22, 0.29), 0.88)
	var reg_rows: Array[String] = ["###", "#.#"]
	for ry in 2:
		var line: String = reg_rows[ry]
		for rx in 3:
			var col: Color = Color(0.62, 0.98, 1.0) if (ry == 0 and line[rx] == "#") else Color(0.34, 0.82, 0.92)
			if line[rx] == ".":
				col = Color(0.2, 0.6, 0.72)
			_p(c, 9 + rx, 4 + ry, col, 0.88)
			c.glow_px(9 + rx, 4 + ry, _dk(col, 0.1))
	_p(c, 9, 6, Color(0.96, 0.78, 0.3), 0.86)
	_p(c, 10, 6, Color(0.42, 0.48, 0.58), 0.82)
	_p(c, 11, 6, Color(0.7, 0.76, 0.86), 0.86)
	# counter trim + panelled front face rows 9..13
	_hl(c, 2, 9, 12, Color(0.46, 0.36, 0.25), 0.72)
	_f(c, 2, 10, 12, 3, Color(0.38, 0.3, 0.21), 0.66)
	_hl(c, 2, 10, 12, Color(0.5, 0.4, 0.28), 0.7)
	_hl(c, 2, 12, 12, Color(0.26, 0.2, 0.14), 0.62)
	_hl(c, 2, 13, 12, Color(0.18, 0.14, 0.1), 0.6)
	_vl(c, 7, 10, 3, Color(0.22, 0.17, 0.12), 0.62)
	_vl(c, 8, 10, 3, Color(0.5, 0.4, 0.28), 0.66)
	# gold drawer handles
	_p(c, 4, 11, Color(0.94, 0.78, 0.36), 0.74)
	_p(c, 5, 11, Color(0.7, 0.54, 0.24), 0.7)
	_p(c, 10, 11, Color(0.94, 0.78, 0.36), 0.74)
	_p(c, 11, 11, Color(0.7, 0.54, 0.24), 0.7)

static func _prop_stall(c: PixelCanvas) -> void:
	_prop_backdrop(c)
	_f(c, 1, 1, 14, 14, OUTLINE, 0.44)
	var red: Color = Color(0.82, 0.3, 0.26)
	var red_hi: Color = Color(0.98, 0.48, 0.4)
	var red_dk: Color = Color(0.54, 0.18, 0.16)
	var cream: Color = Color(0.93, 0.86, 0.69)
	var cream_hi: Color = Color(1.0, 0.96, 0.82)
	var cream_dk: Color = Color(0.7, 0.62, 0.46)
	# striped red/cream awning rows 2..7, 2px stripes
	for y in range(2, 8):
		for x in range(2, 14):
			var s: int = (x - 2) >> 1
			var is_red: bool = (s & 1) == 0
			var col: Color = red if is_red else cream
			if y == 2:
				col = red_hi if is_red else cream_hi
			elif y == 4:
				col = _lt(col, 0.1)
			elif y == 7:
				col = red_dk if is_red else cream_dk
			_p(c, x, y, col, 0.76)
	# dark shadow under awning row 8
	_hl(c, 2, 8, 12, Color(0.16, 0.12, 0.11), 0.58)
	# counter top rows 9..10
	_f(c, 2, 9, 12, 2, Color(0.7, 0.55, 0.36), 0.74)
	_hl(c, 2, 9, 12, Color(0.88, 0.72, 0.48), 0.8)
	# goods on the counter: amber box, cyan bottle, coral jar
	_f(c, 3, 9, 2, 2, Color(0.98, 0.8, 0.3), 0.82)
	_p(c, 3, 9, Color(1.0, 0.92, 0.56), 0.84)
	_p(c, 4, 10, Color(0.66, 0.5, 0.16), 0.78)
	_p(c, 7, 9, Color(0.56, 0.94, 1.0), 0.82)
	_p(c, 7, 10, Color(0.3, 0.72, 0.82), 0.8)
	_p(c, 8, 10, Color(0.34, 0.78, 0.88), 0.8)
	_f(c, 11, 9, 2, 2, Color(0.9, 0.42, 0.34), 0.82)
	_p(c, 11, 9, Color(1.0, 0.62, 0.5), 0.84)
	_p(c, 12, 10, Color(0.6, 0.24, 0.2), 0.78)
	# trim + front face rows 11..13
	_hl(c, 2, 11, 12, Color(0.48, 0.37, 0.25), 0.7)
	_hl(c, 2, 12, 12, Color(0.38, 0.29, 0.2), 0.66)
	_hl(c, 2, 13, 12, Color(0.24, 0.18, 0.13), 0.62)
	for x: int in [5, 10]:
		_p(c, x, 12, Color(0.24, 0.18, 0.13), 0.62)
		_p(c, x, 13, Color(0.16, 0.12, 0.09), 0.6)

static func _prop_turret(c: PixelCanvas) -> void:
	_prop_backdrop(c)
	var steel: Color = Color(0.46, 0.52, 0.62)
	var body: Color = Color(0.5, 0.56, 0.66)
	# mount ring + turret body discs
	for y in S:
		for x in S:
			var dx: float = float(x) - 7.5
			var dy: float = float(y) - 7.5
			var d: float = sqrt(dx * dx + dy * dy)
			if d > 7.25:
				continue
			if d > 6.2:
				var col: Color = steel
				if dx + dy < -2.5:
					col = _lt(steel, 0.24)
				elif dx + dy > 3.0:
					col = _dk(steel, 0.34)
				_p(c, x, y, col, 0.78)
			elif d > 5.55:
				_p(c, x, y, Color(0.12, 0.15, 0.2), 0.64)
			else:
				var bcol: Color = body
				if dx + dy < -2.0:
					bcol = _lt(body, 0.24)
				elif dx + dy > 2.4:
					bcol = _dk(body, 0.32)
				if d > 4.25 and d <= 4.62:
					bcol = _dk(body, 0.22)
				_p(c, x, y, bcol, 0.88)
	# clamp tabs at cardinal points on the mount ring
	_f(c, 7, 0, 2, 2, _lt(steel, 0.34), 0.9)
	_hl(c, 7, 1, 2, _lt(steel, 0.06), 0.86)
	_f(c, 7, 14, 2, 2, _lt(steel, 0.06), 0.86)
	_hl(c, 7, 15, 2, _dk(steel, 0.3), 0.82)
	_f(c, 0, 7, 2, 2, _lt(steel, 0.34), 0.9)
	_vl(c, 1, 7, 2, _lt(steel, 0.06), 0.86)
	# red sensor eye housing (left of the barrel)
	_f(c, 2, 6, 4, 4, OUTLINE, 0.84)
	_p(c, 3, 7, Color(1.0, 0.52, 0.42), 0.9)
	_p(c, 4, 7, Color(0.94, 0.28, 0.22), 0.9)
	_p(c, 3, 8, Color(0.82, 0.2, 0.17), 0.9)
	_p(c, 4, 8, Color(0.5, 0.1, 0.1), 0.88)
	c.glow_px(3, 7, Color(1.0, 0.32, 0.26))
	c.glow_px(4, 7, RED_GLOW)
	c.glow_px(3, 8, _dk(RED_GLOW, 0.12))
	c.glow_px(4, 8, _dk(RED_GLOW, 0.34))
	# barrel silhouette + barrel pointing +X
	_f(c, 5, 5, 11, 6, OUTLINE, 0.46)
	var bar_rows: Array[Color] = [
		Color(0.78, 0.84, 0.93),
		Color(0.6, 0.66, 0.76),
		Color(0.4, 0.45, 0.55),
		Color(0.24, 0.28, 0.36),
	]
	for ry in 4:
		var bc: Color = bar_rows[ry]
		for rx in range(6, 13):
			var col2: Color = bc
			if rx == 7:
				col2 = _dk(bc, 0.34)
			elif rx == 8:
				col2 = _lt(bc, 0.12)
			_p(c, rx, 6 + ry, col2, 0.92)
	# muzzle ring + dark bore
	_p(c, 13, 6, Color(0.86, 0.9, 0.96), 0.94)
	_p(c, 13, 7, Color(0.68, 0.74, 0.83), 0.94)
	_p(c, 13, 8, Color(0.46, 0.52, 0.62), 0.92)
	_p(c, 13, 9, Color(0.3, 0.34, 0.42), 0.9)
	_p(c, 14, 6, Color(0.62, 0.68, 0.78), 0.92)
	_p(c, 14, 7, Color(0.08, 0.1, 0.14), 0.9)
	_p(c, 14, 8, Color(0.05, 0.06, 0.09), 0.9)
	_p(c, 14, 9, Color(0.26, 0.3, 0.38), 0.88)
	# corner mounting bolts
	for p: Vector2i in [Vector2i(2, 2), Vector2i(13, 2), Vector2i(2, 13), Vector2i(13, 13)]:
		_p(c, p.x, p.y, Color(0.5, 0.56, 0.66), 0.52)

static func _prop_locker(c: PixelCanvas) -> void:
	_prop_backdrop(c)
	_f(c, 1, 1, 14, 14, OUTLINE, 0.44)
	var base: Color = Color(0.38, 0.48, 0.6)
	var light: Color = Color(0.54, 0.66, 0.8)
	var dark: Color = Color(0.25, 0.34, 0.45)
	var deep: Color = Color(0.14, 0.2, 0.28)
	# locker body rows 2..13 cols 2..13
	_f(c, 2, 2, 12, 12, base, 0.78)
	_hl(c, 2, 2, 12, Color(0.74, 0.84, 0.93), 0.86)
	_hl(c, 2, 3, 12, Color(0.58, 0.7, 0.83), 0.82)
	_hl(c, 2, 12, 12, dark, 0.72)
	_hl(c, 2, 13, 12, deep, 0.66)
	# left door 2..6, dark centre seam 7..8, right door 9..13
	for y in range(3, 13):
		_p(c, 2, y, light, 0.82)
		_p(c, 6, y, dark, 0.76)
		_p(c, 7, y, deep, 0.7)
		_p(c, 8, y, _dk(deep, 0.15), 0.68)
		_p(c, 9, y, dark, 0.76)
		_p(c, 13, y, light, 0.8)
		_p(c, 3, y, base, 0.78)
		_p(c, 4, y, base, 0.78)
		_p(c, 5, y, base, 0.78)
		_p(c, 10, y, base, 0.78)
		_p(c, 11, y, base, 0.78)
		_p(c, 12, y, base, 0.78)
	_p(c, 2, 12, dark, 0.72)
	_p(c, 13, 12, dark, 0.72)
	# door top/bottom bevels
	for x: int in [3, 4, 5, 10, 11, 12]:
		_p(c, x, 3, _lt(base, 0.14), 0.82)
		_p(c, x, 12, dark, 0.72)
	# vent slits rows 4 and 6
	for x: int in [3, 4, 5, 10, 11, 12]:
		_p(c, x, 4, _dk(base, 0.5), 0.7)
		_p(c, x, 5, _lt(base, 0.08), 0.8)
		_p(c, x, 6, _dk(base, 0.5), 0.7)
		_p(c, x, 7, _lt(base, 0.05), 0.78)
	# gold handles rows 8..10 at cols 5 and 10
	for hx: int in [5, 10]:
		_p(c, hx, 8, Color(1.0, 0.86, 0.44), 0.88)
		_p(c, hx, 9, Color(0.92, 0.74, 0.32), 0.88)
		_p(c, hx, 10, Color(0.62, 0.48, 0.18), 0.84)
	# small rivets near the bottom corners
	_p(c, 3, 11, _lt(base, 0.22), 0.82)
	_p(c, 12, 11, _lt(base, 0.22), 0.82)
