extends Node
## Windowed contact sheet for the interior art: a ship-interior room mock-up assembled from the
## baked 16x16 tiles (normal-mapped CanvasTexture + additive emissive atlas) lit by one PointLight2D
## under a dark CanvasModulate with HDR glow, plus a 6x character line-up (all kinds, 3 frames),
## the on-foot icon row and the full 48-tile gallery. Designed for a 1600x900 window.
## TILE is the 8 world-unit interior tile size (C.ITILE); each tile's source art is 16x16 px.
##
## Run it through the windowed shot tool (which captures and saves the PNG):
##   tools\godot.cmd --path . --quit-after 300 res://tests/shot.tscn -- ^
##       --scene=res://tools/art/interior_sheet.tscn --frames=12 --size=1600x900 ^
##       --out=tests/out/contact_interior.png
##
## Never run it without --quit-after; shot.gd quits after the capture.

const W: int = 1600
const H: int = 900
const TILE: int = 8        # world units per interior tile (unchanged); source art is 16x16 px
const SCALE: int = 4
const ROOM_ORIGIN := Vector2(24, 54)
const COLS: int = 24
const ROWS: int = 15

const FLOORS := {
	"c": "floor_cockpit", "r": "floor_reactor", "q": "floor_quarters", "m": "floor_medbay",
	".": "floor_metal", "g": "floor_cargo", "e": "floor_engine", "k": "floor_airlock",
	"s": "floor_station",
}
const SINGLE := {
	"W": "wall_metal", "R": "wall_reinforced", "G": "wall_glass",
	"0": "machine_0", "1": "machine_1", "2": "machine_2", "3": "machine_3",
	"H": "prop_helm", "T": "prop_terminal", "O": "prop_core", "B": "prop_bunk", "X": "prop_crate",
	"M": "prop_medbed", "N": "prop_bench", "C": "prop_counter", "S": "prop_stall",
	"U": "prop_turret", "L": "prop_locker",
}
# horizontal doors: anchor tile stretches across 2 tiles in X; the next char is ',' (covered)
const HDOORS := {
	"D": "door_closed_h", "E": "door_open_h", "F": "door_locked_h",
	"A": "hatch_closed_h", "Z": "hatch_open_h", "K": "dock_closed_h", "J": "dock_open_h",
}
# vertical doors: anchor tile stretches across 2 tiles in Y; the tile below is ';' (covered)
const VDOORS := {
	"d": "door_closed_v", "o": "door_open_v", "f": "door_locked_v",
	"a": "hatch_closed_v", "z": "hatch_open_v", "k": "dock_closed_v", "j": "dock_open_v",
}

const GALLERY_KEYS: Array[String] = [
	"floor_metal", "floor_cockpit", "floor_engine", "floor_reactor", "floor_cargo",
	"floor_quarters", "floor_medbay", "floor_hangar", "floor_airlock", "floor_lab",
	"floor_station", "floor_factory", "floor_dronebay", "floor_brig", "floor_market",
	"wall_metal", "wall_reinforced", "wall_glass", "machine_0", "machine_1", "machine_2", "machine_3",
	"door_closed_h", "door_closed_v", "door_open_h", "door_open_v", "door_locked_h", "door_locked_v",
	"hatch_closed_h", "hatch_closed_v", "hatch_open_h", "hatch_open_v", "dock_closed_h", "dock_closed_v",
	"dock_open_h", "dock_open_v",
	"prop_helm", "prop_terminal", "prop_core", "prop_bunk", "prop_crate", "prop_medbed", "prop_bench",
	"prop_counter", "prop_stall", "prop_turret", "prop_locker", "tile_unknown",
]
const KINDS: Array[String] = ["player", "pirate", "meridian", "vael", "korrun", "swarm", "civilian"]
const NEW_ICONS: Array[String] = [
	"gun_pistol", "gun_smg", "gun_shotgun", "gun_rifle", "multitool", "eye", "door",
	"hack", "melee", "sneak", "interact",
]

# 24 cols x 15 rows. Characters not listed above are ',' / ';' placeholders covered by a door.
const ROOM: Array[String] = [
	"RGGGGGGWWWWWWWWWWWGGGGWR",
	"WTcccW0rr2rWBqqLqWmmmmTW",
	"WcHccdrrrrroqqqLqammMmmmW",
	"Wcccc;rrOrr;Bqqqq;mmmmmW",
	"WccccWrrrrrWqqqqqWmMmCmW",
	"WccccWrrrrrWqqqqqWmmmmmW",
	"WWD,WWE,WWWWF,WWWWZ,WWW",
	"R......................R",
	"R......................R",
	"WWD,WWE,WWWWD,WWWWF,WWW",
	"WkkkkWgXXgLW13eeeWsSsCsW",
	"WkkkkjggXggzeeeeTossssXW",
	"Wkkkk;ggggg;eeeee;ssssUW",
	"RWA,WWWWWWWWWWWWWWJ,WWWR",
]

# [kind, frame, tile_x, tile_y] drawn over the room at character scale 3
const ROOM_CHARS: Array = [
	["player", 1, 4, 8],
	["pirate", 2, 11, 7],
	["meridian", 0, 20, 3],
]

class Starfield extends Node2D:
	func _draw() -> void:
		texture_repeat = CanvasItem.TEXTURE_REPEAT_ENABLED
		draw_texture_rect(Art.tex("bg_stars_far"), Rect2(0, 0, W, H), true)

class Room extends Node2D:
	var pass_emissive: bool = false
	var draw_chars: bool = true

	func _init() -> void:
		texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST

	func _draw() -> void:
		var tex: CanvasTexture = Art.interior_tex()
		var s: float = float(SCALE)
		for y in ROOM.size():
			var row: String = ROOM[y]
			for x in row.length():
				var ch: String = row[x]
				if ch == "," or ch == ";":
					continue
				var key: String = ""
				var dest := Rect2()
				if HDOORS.has(ch):
					key = HDOORS[ch]
					dest = Rect2(ROOM_ORIGIN + Vector2(float(x) * TILE * s, float(y) * TILE * s), Vector2(TILE * 2 * s, TILE * s))
				elif VDOORS.has(ch):
					key = VDOORS[ch]
					dest = Rect2(ROOM_ORIGIN + Vector2(float(x) * TILE * s, float(y) * TILE * s), Vector2(TILE * s, TILE * 2 * s))
				else:
					if FLOORS.has(ch):
						key = FLOORS[ch]
					elif SINGLE.has(ch):
						key = SINGLE[ch]
					if key == "":
						continue
					dest = Rect2(ROOM_ORIGIN + Vector2(float(x) * TILE * s, float(y) * TILE * s), Vector2(TILE * s, TILE * s))
				var rect: Rect2 = Art.interior_rect(key)
				if pass_emissive:
					var em: Texture2D = Art.interior_emissive(key)
					if em != null:
						draw_texture_rect_region(em, dest, rect, Color(1, 1, 1, 0.95))
				else:
					draw_texture_rect_region(tex, dest, rect, Color(1, 1, 1, 1))
		if draw_chars and not pass_emissive:
			# characters drawn on foot at 3x, centred on their tile
			for c: Array in ROOM_CHARS:
				var kind: String = str(c[0])
				var frame: int = int(c[1])
				var tx: int = int(c[2])
				var ty: int = int(c[3])
				var ctex: CanvasTexture = Art.character_tex(kind, frame)
				var crect: Rect2 = Art.character_rect(kind, frame)
				var tile_px: float = float(TILE) * s
				var size_px: float = 12.0 * 3.0
				var pos: Vector2 = ROOM_ORIGIN + Vector2((float(tx) + 0.5) * tile_px - size_px * 0.5, (float(ty) + 0.5) * tile_px - size_px * 0.5)
				draw_texture_rect_region(ctex, Rect2(pos, Vector2(size_px, size_px)), crect, Color(1, 1, 1, 1))

class SheetUi extends Node2D:
	func _init() -> void:
		texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST

	func _draw() -> void:
		var font: Font = ThemeDB.fallback_font
		var accent := Color(0.45, 0.9, 0.95)
		var label := Color(0.78, 0.86, 0.95)
		var dim := Color(0.55, 0.65, 0.78)
		# title bar
		draw_rect(Rect2(0, 0, W, 34), Color(0.08, 0.105, 0.17))
		draw_rect(Rect2(0, 33, W, 1), Color(0.25, 0.55, 0.68))
		draw_string(font, Vector2(14, 23), "QUIETLOOM - INTERIOR TILES (16X16 SOURCE) + CHARACTERS: LIT ROOM MOCK-UP (ONE POINTLIGHT2D), @6X CHARACTER LINE-UP, 48-TILE GALLERY", HORIZONTAL_ALIGNMENT_LEFT, -1, 17, Color(0.8, 0.93, 1.0))
		# panels (opaque, on the unlit UI layer)
		draw_rect(Rect2(806, 42, 782, 502), Color(0.075, 0.09, 0.13))
		draw_rect(Rect2(12, 556, 830, 336), Color(0.075, 0.09, 0.13))
		draw_rect(Rect2(850, 556, 738, 336), Color(0.075, 0.09, 0.13))
		# room border + caption
		draw_rect(Rect2(ROOM_ORIGIN.x - 2.0, ROOM_ORIGIN.y - 2.0, COLS * TILE * SCALE + 4.0, ROWS * TILE * SCALE + 4.0), Color(0.2, 0.26, 0.36), false, 2.0)
		draw_string(font, Vector2(24, 549), "SHIP INTERIOR MOCK-UP: 24x15 WORLD TILES (16x16 SOURCE PIXELS EACH) AT 4X - NORMAL-MAPPED TILE ATLAS + ADDITIVE EMISSIVE, ONE POINTLIGHT2D, DARK AMBIENT, HDR GLOW.  CHARACTERS AT 3X ON FOOT.", HORIZONTAL_ALIGNMENT_LEFT, -1, 12, dim)

		# ---------------- character line-up @6x
		draw_string(font, Vector2(818, 62), "CHARACTERS 12x12 @6X - FRAMES 0 (IDLE) / 1 / 2 (WALK)", HORIZONTAL_ALIGNMENT_LEFT, -1, 14, accent)
		for i in KINDS.size():
			var kind: String = KINDS[i]
			var col: int = i / 4
			var row: int = i % 4
			var x0: float = 820.0 + float(col) * 384.0
			var y0: float = 76.0 + float(row) * 88.0
			draw_string(font, Vector2(x0, y0 + 36.0), kind.to_upper(), HORIZONTAL_ALIGNMENT_LEFT, -1, 14, label)
			for f in 3:
				var ctex: CanvasTexture = Art.character_tex(kind, f)
				var crect: Rect2 = Art.character_rect(kind, f)
				var dest := Rect2(x0 + 78.0 + float(f) * 78.0, y0, 72.0, 72.0)
				# subtle cell backdrop so the sprite silhouette reads
				draw_rect(Rect2(dest.position - Vector2(2, 2), dest.size + Vector2(4, 4)), Color(0.11, 0.135, 0.19))
				draw_texture_rect_region(ctex, dest, crect)
				draw_string(font, Vector2(dest.position.x + 32.0, y0 + 84.0), str(f), HORIZONTAL_ALIGNMENT_LEFT, -1, 10, dim)

		# ---------------- on-foot icon row @3x
		draw_string(font, Vector2(818, 446), "ON-FOOT ICONS 16x16 @3X (GRENADES, BREACH CHARGE, HEART, O2 IN THE EXISTING SETS)", HORIZONTAL_ALIGNMENT_LEFT, -1, 12, accent)
		for i in NEW_ICONS.size():
			var icon_name: String = NEW_ICONS[i]
			var ix: float = 820.0 + float(i) * 70.0
			var iy: float = 456.0
			draw_rect(Rect2(ix - 2.0, iy - 2.0, 52.0, 52.0), Color(0.11, 0.135, 0.19))
			draw_texture_rect(Art.icon(icon_name), Rect2(ix, iy, 48.0, 48.0), false)
			draw_string(font, Vector2(ix - 2.0, iy + 66.0), icon_name, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, label)

		# ---------------- tile gallery 12 cols x 4 rows, 16x16 source tiles @3x (48 px)
		draw_string(font, Vector2(22, 574), "ALL 48 INTERIOR TILES 16x16 SOURCE @3X - FLOORS / WALLS / MACHINES / DOORS, HATCHES, DOCKS (H + V) / PROPS / UNKNOWN", HORIZONTAL_ALIGNMENT_LEFT, -1, 12, accent)
		for i in GALLERY_KEYS.size():
			var key: String = GALLERY_KEYS[i]
			var col2: int = i % 12
			var row2: int = i / 12
			var gx: float = 22.0 + float(col2) * 67.0
			var gy: float = 586.0 + float(row2) * 74.0
			draw_rect(Rect2(gx - 2.0, gy - 2.0, 52.0, 52.0), Color(0.11, 0.135, 0.19))
			draw_texture_rect_region(Art.interior_tex(), Rect2(gx, gy, 48.0, 48.0), Art.interior_rect(key), Color(1, 1, 1, 1))
			draw_string(font, Vector2(gx - 1.0, gy + 59.0), key, HORIZONTAL_ALIGNMENT_LEFT, -1, 8, label)

		# ---------------- notes panel
		var nx: float = 864.0
		var ny: float = 580.0
		draw_string(font, Vector2(nx, ny), "ART API SERVED BY THE AUTOLOAD (src/core/art.gd)", HORIZONTAL_ALIGNMENT_LEFT, -1, 13, accent)
		var lines: Array[String] = [
			"Art.interior_tex() -> CanvasTexture - shared 16x16 tile atlas (albedo + normal, 1 px padding)",
			"Art.interior_rect(key) -> Rect2(16x16) - unknown key returns the neutral tile_unknown rect",
			"Art.interior_emissive(key) -> shared additive emissive atlas, or null when the tile is dark",
			"Art.character_tex(kind, frame) -> shared 12x12 atlas (albedo + normal, 3 frames)",
			"Art.character_rect(kind, frame) -> Rect2(12x12); unknown kind falls back to civilian",
			"kinds: player, pirate, meridian, vael, korrun, swarm, civilian",
			"emissive tiles (16): door_closed/open/locked _h/_v, dock_open _h/_v, prop_helm, prop_terminal,",
			"prop_core, prop_bench, prop_counter, prop_turret, machine_2, machine_3",
			"interior.png / interior_n.png / interior_e.png = 128x128, characters.png / characters_n.png = 128x64",
			"mipmaps on, lossless, deterministic bake: tools\\godot.cmd --headless --path . -s tools/bake_art.gd",
		]
		for i in lines.size():
			draw_string(font, Vector2(nx, ny + 22.0 + float(i) * 18.0), lines[i], HORIZONTAL_ALIGNMENT_LEFT, -1, 12, label)
		# scale legend: tile @4x vs character @3x side by side
		var lx: float = 864.0
		var ly: float = 808.0
		draw_rect(Rect2(lx - 2.0, ly - 2.0, 36.0, 36.0), Color(0.11, 0.135, 0.19))
		draw_texture_rect_region(Art.interior_tex(), Rect2(lx, ly, 32.0, 32.0), Art.interior_rect("floor_cockpit"))
		draw_rect(Rect2(lx + 50.0 - 2.0, ly - 2.0, 40.0, 40.0), Color(0.11, 0.135, 0.19))
		draw_texture_rect_region(Art.character_tex("player", 0), Rect2(lx + 50.0, ly - 2.0, 36.0, 36.0), Art.character_rect("player", 0))
		draw_string(font, Vector2(lx + 102.0, ly + 12.0), "IN-ROOM SCALE: 16x16 TILE @2X (32 PX) = ONE 8-UNIT WORLD TILE, NEXT TO A 12x12 CHARACTER @3X (36 PX)", HORIZONTAL_ALIGNMENT_LEFT, -1, 12, dim)
		draw_string(font, Vector2(lx + 102.0, ly + 28.0), "ROOMS: COCKPIT, REACTOR, QUARTERS, MEDBAY | CORRIDOR | AIRLOCK, CARGO, ENGINE, STATION + DOCK", HORIZONTAL_ALIGNMENT_LEFT, -1, 11, dim)

func _ready() -> void:
	# 1:1 pixel mapping so the sheet renders crisp 1600x900 pixels regardless of the project stretch
	var win: Window = get_tree().root
	win.content_scale_mode = Window.CONTENT_SCALE_MODE_DISABLED
	win.content_scale_size = Vector2i(W, H)
	# shot.gd is still inside its own _ready() adding this scene, so defer building one tick
	_build.call_deferred()

func _build() -> void:
	var root: Window = get_tree().root
	# ---- HDR 2D glow
	var we := WorldEnvironment.new()
	var env := Environment.new()
	env.background_mode = Environment.BG_CANVAS
	env.glow_enabled = true
	env.glow_intensity = 0.8
	env.glow_strength = 0.9
	env.glow_bloom = 0.08
	env.glow_hdr_threshold = 0.9
	env.glow_hdr_scale = 2.0
	env.glow_blend_mode = Environment.GLOW_BLEND_MODE_ADDITIVE
	we.environment = env
	add_child(we)

	# ---- layer 0: lit room world
	var world := CanvasLayer.new()
	world.name = "LitWorld"
	world.layer = 0
	root.add_child(world)
	var cm := CanvasModulate.new()
	cm.color = Color(0.25, 0.3, 0.43)
	world.add_child(cm)
	var stars := Starfield.new()
	stars.name = "Starfield"
	world.add_child(stars)

	var room_alb := Room.new()
	room_alb.name = "RoomAlbedoAndCharacters"
	room_alb.pass_emissive = false
	room_alb.draw_chars = true
	world.add_child(room_alb)

	var additive := CanvasItemMaterial.new()
	additive.blend_mode = CanvasItemMaterial.BLEND_MODE_ADD
	var room_em := Room.new()
	room_em.name = "RoomEmissiveAdditive"
	room_em.pass_emissive = true
	room_em.draw_chars = false
	room_em.material = additive
	world.add_child(room_em)

	# ---- the single PointLight2D lighting the mock-up
	var light := PointLight2D.new()
	light.name = "RoomLight"
	light.texture = Art.tex("light_radial")
	light.position = ROOM_ORIGIN + Vector2(COLS * TILE * SCALE * 0.45, ROWS * TILE * SCALE * 0.42)
	light.color = Color(1.0, 0.95, 0.87)
	light.energy = 1.6
	light.texture_scale = 3.5
	light.height = 260.0
	light.blend_mode = Light2D.BLEND_MODE_ADD
	light.range_item_cull_mask = 1
	light.shadow_enabled = false
	world.add_child(light)

	# ---- layer 1: unlit UI sheet (line-up, icons, gallery, notes)
	var ui_layer := CanvasLayer.new()
	ui_layer.name = "SheetUi"
	ui_layer.layer = 1
	root.add_child(ui_layer)
	var ui := SheetUi.new()
	ui.name = "Sheet"
	ui_layer.add_child(ui)
