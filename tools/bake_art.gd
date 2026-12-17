extends SceneTree
## Headless art bake tool. Rewrites assets/generated/ (part atlases + manifest, interior tile
## atlas + manifest, character atlas + manifest, backgrounds, FX, lights, utility textures, icons)
## and assets/icon.png. Deterministic: every run writes the same bytes. Organised so later art
## workers can add painters under tools/art/ and register them here.
##
## Usage:
##   tools\godot.cmd --headless --path . --import
##   tools\godot.cmd --headless --path . -s tools/bake_art.gd
##   tools\godot.cmd --headless --path . -s tools/bake_art.gd -- --contact
## Options (after "--"):
##   --contact     also write labelled contact sheets into tests/out/ for inspection
##   --parts       only bake the ship-part atlases
##   --interior    only bake the interior tile atlas + character atlas
##   --fx          only bake backgrounds / FX / lights / utility textures
##   --icons       only bake the icon set + app icon
##   (no section flags = bake every section)

const Style := preload("res://tools/art/art_style.gd")
const Painter := preload("res://tools/art/part_painter.gd")
const Fx := preload("res://tools/art/fx_painter.gd")
const Icons := preload("res://tools/art/icon_painter.gd")
const Packer := preload("res://tools/art/atlas_packer.gd")
const Sheets := preload("res://tools/art/contact_sheet.gd")
const Interior := preload("res://tools/art/interior_painter.gd")
const Characters := preload("res://tools/art/character_painter.gd")

const GEN_DIR := "res://assets/generated/"
const ICON_DIR := "res://assets/generated/icons/"
const CONTACT_DIR := "res://tests/out/"

func _initialize() -> void:
	var t0: int = Time.get_ticks_msec()
	var want_contact: bool = false
	var sel_parts: bool = false
	var sel_interior: bool = false
	var sel_fx: bool = false
	var sel_icons: bool = false
	for a: String in OS.get_cmdline_user_args():
		if a == "--contact":
			want_contact = true
		elif a == "--parts":
			sel_parts = true
		elif a == "--interior":
			sel_interior = true
		elif a == "--fx":
			sel_fx = true
		elif a == "--icons":
			sel_icons = true
	var do_all: bool = not (sel_parts or sel_interior or sel_fx or sel_icons)
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(GEN_DIR))
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(ICON_DIR))
	if want_contact:
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(CONTACT_DIR))

	var parts: Dictionary = _read_json("res://data/parts.json")
	var resources: Dictionary = _read_json("res://data/resources.json")
	if parts.is_empty() or resources.is_empty():
		push_error("bake_art: missing data tables")
		quit(1)
		return

	var pdata: Dictionary = {}
	if do_all or sel_parts:
		pdata = _bake_parts(parts)
		if pdata.is_empty():
			quit(1)
			return
	var ndata: Dictionary = {}
	if do_all or sel_interior:
		ndata = _bake_interior(_tile_colors())
		if ndata.is_empty():
			quit(1)
			return
	var fdata: Dictionary = {}
	if do_all or sel_fx:
		fdata = _bake_fx()
	var idata: Dictionary = {}
	if do_all or sel_icons:
		idata = _bake_icons(resources)

	if want_contact:
		_write_contacts(pdata, ndata, fdata, idata)

	print("bake_art: done in %.0f ms" % float(Time.get_ticks_msec() - t0))
	quit(0)

# ------------------------------------------------------------------ parts

func _bake_parts(parts: Dictionary) -> Dictionary:
	var ids: Array = parts.keys()
	var items: Array = []
	var emissive_flags: Dictionary = {}
	var glow_count: int = 0
	for id: String in ids:
		var def: Dictionary = parts[id]
		var art: Dictionary = def.get("art", {})
		var shape: String = str(art.get("shape", ""))
		var canonical: PixelCanvas = Painter.paint(shape, def)
		var size: Array = def.get("size", [1, 1])
		var cw: int = int(size[0]) * 32
		var chh: int = int(size[1]) * 32
		if canonical.w != cw or canonical.h != chh:
			push_error("bake_art: part %s canvas is %dx%d, expected %dx%d" % [id, canonical.w, canonical.h, cw, chh])
			return {}
		var has_em: bool = canonical.has_emissive()
		emissive_flags[id] = has_em
		if has_em:
			glow_count += 1
		var cur: PixelCanvas = canonical
		for rot in 4:
			if rot > 0:
				cur = cur.rotated_cw()
			var expect_w: int = cw if (rot & 1) == 0 else chh
			var expect_h: int = chh if (rot & 1) == 0 else cw
			if cur.w != expect_w or cur.h != expect_h:
				push_error("bake_art: part %s rot %d is %dx%d, expected %dx%d" % [id, rot, cur.w, cur.h, expect_w, expect_h])
				return {}
			items.append({"key": "%s/%d" % [id, rot], "canvas": cur})
	var packed: Dictionary = Packer.pack(items, Style.PAD, 2048, 2048, Style.NORMAL_STRENGTH)
	if not packed["ok"]:
		packed = Packer.pack(items, Style.PAD, 4096, 2048, Style.NORMAL_STRENGTH)
	if not packed["ok"]:
		push_error("bake_art: parts do not fit into a 4096x2048 atlas")
		return {}
	var asize: Vector2i = packed["size"]
	var alb_img := Image.create_from_data(asize.x, asize.y, false, Image.FORMAT_RGBA8, packed["albedo"])
	var nrm_img := Image.create_from_data(asize.x, asize.y, false, Image.FORMAT_RGBA8, packed["normal"])
	var emi_img := Image.create_from_data(asize.x, asize.y, false, Image.FORMAT_RGBA8, packed["emissive"])
	_save(alb_img, GEN_DIR + "parts.png")
	_save(nrm_img, GEN_DIR + "parts_n.png")
	_save(emi_img, GEN_DIR + "parts_e.png")
	var rects: Dictionary = packed["rects"]
	var manifest: Dictionary = {}
	for id2: String in ids:
		var arr: Array = []
		for rot2 in 4:
			arr.append(rects["%s/%d" % [id2, rot2]])
		manifest[id2] = arr
	manifest["_meta"] = {
		"cell": 32,
		"padding": Style.PAD,
		"size": [asize.x, asize.y],
		"rot_order": [0, 1, 2, 3],
		"emissive": emissive_flags,
	}
	_write_text(GEN_DIR + "parts_atlas.json", JSON.stringify(manifest, "  ") + "\n")
	print("  parts: %d parts (%d with emissive) -> %dx%d atlas" % [ids.size(), glow_count, asize.x, asize.y])
	return {"ids": ids, "rects": rects, "alb": alb_img, "nrm": nrm_img, "emi": emi_img, "size": asize}

# ------------------------------------------------------------------ interior tiles + characters

## Floor / wall base colours keyed by tile key, read from data/tiles.json (ids 1..23).
func _tile_colors() -> Dictionary:
	var out: Dictionary = {}
	for entry: Variant in _read_json_array("res://data/tiles.json"):
		if not (entry is Dictionary):
			continue
		var def: Dictionary = entry
		var tkey: String = str(def.get("key", ""))
		var col: Array = def.get("color", [0.32, 0.35, 0.42])
		if tkey == "" or col.size() < 3:
			continue
		out[tkey] = Color(float(col[0]), float(col[1]), float(col[2]))
	return out

func _bake_interior(tile_colors: Dictionary) -> Dictionary:
	# ---- interior tile atlas: 16x16 tiles (4x the texels of the old 8x8 set), 1 px extruded padding
	var keys: Array[String] = Interior.all_keys()
	var items: Array = []
	var glow_flags: Dictionary = {}
	var glow_count: int = 0
	for k: String in keys:
		var base: Color = tile_colors.get(k, Color(0.32, 0.35, 0.42))
		var cv: PixelCanvas = Interior.paint(k, base)
		if cv.w != 16 or cv.h != 16:
			push_error("bake_art: interior tile %s is %dx%d, expected 16x16" % [k, cv.w, cv.h])
			return {}
		var has_em: bool = cv.has_emissive()
		glow_flags[k] = has_em
		if has_em:
			glow_count += 1
		items.append({"key": k, "canvas": cv})
	# 48 tiles of 16x16 + 1px padding pack into 7x7 slots of 18x18 = 126x126 (128x128 atlas).
	var packed: Dictionary = Packer.pack(items, 1, 128, 128, Style.NORMAL_STRENGTH)
	if not packed["ok"]:
		push_error("bake_art: interior tiles do not fit into a 128x128 atlas")
		return {}
	var asize: Vector2i = packed["size"]
	var alb_img := Image.create_from_data(asize.x, asize.y, false, Image.FORMAT_RGBA8, packed["albedo"])
	var nrm_img := Image.create_from_data(asize.x, asize.y, false, Image.FORMAT_RGBA8, packed["normal"])
	var emi_img := Image.create_from_data(asize.x, asize.y, false, Image.FORMAT_RGBA8, packed["emissive"])
	_save(alb_img, GEN_DIR + "interior.png")
	_save(nrm_img, GEN_DIR + "interior_n.png")
	_save(emi_img, GEN_DIR + "interior_e.png")
	var rects: Dictionary = packed["rects"]
	var manifest: Dictionary = {}
	for k2: String in keys:
		manifest[k2] = rects[k2]
	manifest["_meta"] = {
		"cell": 16,
		"padding": 1,
		"size": [asize.x, asize.y],
		"emissive": glow_flags,
		"unknown": Interior.UNKNOWN_KEY,
	}
	_write_text(GEN_DIR + "interior_atlas.json", JSON.stringify(manifest, "  ") + "\n")
	print("  interior: %d tiles (%d with emissive) -> %dx%d atlas" % [keys.size(), glow_count, asize.x, asize.y])

	# ---- character atlas: 12x12 people, 3 frames each, 1 px extruded padding
	var char_items: Array = []
	for kind: String in Characters.KINDS:
		for frame in Characters.FRAMES:
			char_items.append({"key": "%s/%d" % [kind, frame], "canvas": Characters.paint(kind, frame)})
	var cpacked: Dictionary = Packer.pack(char_items, 1, 128, 128, Style.NORMAL_STRENGTH)
	if not cpacked["ok"]:
		push_error("bake_art: character sprites do not fit into a 128x128 atlas")
		return {}
	var csize: Vector2i = cpacked["size"]
	var calb_img := Image.create_from_data(csize.x, csize.y, false, Image.FORMAT_RGBA8, cpacked["albedo"])
	var cnrm_img := Image.create_from_data(csize.x, csize.y, false, Image.FORMAT_RGBA8, cpacked["normal"])
	_save(calb_img, GEN_DIR + "characters.png")
	_save(cnrm_img, GEN_DIR + "characters_n.png")
	var crects: Dictionary = cpacked["rects"]
	var cmanifest: Dictionary = {}
	var crects_by_kind: Dictionary = {}
	for kind2: String in Characters.KINDS:
		var arr: Array = []
		for frame2 in Characters.FRAMES:
			arr.append(crects["%s/%d" % [kind2, frame2]])
		cmanifest[kind2] = arr
		crects_by_kind[kind2] = arr
	cmanifest["_meta"] = {
		"cell": 12,
		"padding": 1,
		"size": [csize.x, csize.y],
		"frames": Characters.FRAMES,
	}
	_write_text(GEN_DIR + "characters_atlas.json", JSON.stringify(cmanifest, "  ") + "\n")
	print("  characters: %d kinds x %d frames -> %dx%d atlas" % [Characters.KINDS.size(), Characters.FRAMES, csize.x, csize.y])

	return {
		"keys": keys, "rects": rects, "size": asize,
		"alb": alb_img, "nrm": nrm_img, "emi": emi_img, "glow": glow_flags,
		"kinds": Characters.KINDS, "crects": crects_by_kind, "csize": csize,
		"calb": calb_img, "cnrm": cnrm_img,
	}

# ------------------------------------------------------------------ backgrounds, FX, lights, utility

func _bake_fx() -> Dictionary:
	var tex: Dictionary = {}
	tex["bg_stars_far"] = Fx.stars_far()
	tex["bg_stars_near"] = Fx.stars_near()
	tex["bg_nebula_a"] = Fx.nebula(0)
	tex["bg_nebula_b"] = Fx.nebula(1)
	tex["bg_nebula_c"] = Fx.nebula(2)
	tex["fx_glow"] = Fx.glow(64, 2.0)
	tex["fx_glow_hard"] = Fx.glow(32, 3.0, 0.6)
	tex["fx_ring"] = Fx.ring(128)
	tex["fx_smoke"] = Fx.smoke()
	tex["fx_spark"] = Fx.spark()
	tex["fx_plume"] = Fx.plume()
	tex["fx_shield"] = Fx.shield()
	tex["fx_debris_0"] = Fx.debris(0)
	tex["fx_debris_1"] = Fx.debris(1)
	tex["fx_debris_2"] = Fx.debris(2)
	tex["fx_debris_3"] = Fx.debris(3)
	tex["fx_flare"] = Fx.flare()
	tex["fx_star"] = Fx.star(256)
	tex["light_radial"] = Fx.light_radial()
	tex["light_cone"] = Fx.light_cone()
	tex["white"] = Fx.white()
	tex["reticle"] = Fx.reticle()
	tex["cursor_aim"] = Fx.cursor_aim()
	for tname: String in tex:
		_save(tex[tname], GEN_DIR + tname + ".png")
	print("  fx: %d textures" % tex.size())
	return {"tex": tex}

# ------------------------------------------------------------------ icons + app icon

func _bake_icons(resources: Dictionary) -> Dictionary:
	var icon_names: Array = []
	var res_entries: Array = []
	var ui_entries: Array = []
	var seen: Dictionary = {}
	for rid: String in resources:
		var rc: Array = resources[rid].get("color", [1.0, 1.0, 1.0])
		var col := Color(float(rc[0]), float(rc[1]), float(rc[2]))
		var cv: PixelCanvas = Icons.paint_resource(rid, col)
		_save(cv.to_image(), ICON_DIR + "icon_" + rid + ".png")
		icon_names.append(rid)
		seen[rid] = true
		res_entries.append([rid, cv.to_image()])
	for cat: String in Icons.CATEGORIES:
		var cv2: PixelCanvas = Icons.paint_category(cat)
		_save(cv2.to_image(), ICON_DIR + "icon_cat_" + cat + ".png")
		icon_names.append("cat_" + cat)
		seen["cat_" + cat] = true
		ui_entries.append(["cat_" + cat, cv2.to_image()])
	for uname: String in Icons.UI_NAMES:
		var cv3: PixelCanvas = Icons.paint_ui(uname)
		_save(cv3.to_image(), ICON_DIR + "icon_" + uname + ".png")
		icon_names.append(uname)
		seen[uname] = true
		ui_entries.append([uname, cv3.to_image()])
	# on-foot / boarding glyphs: names already baked above (grenades, breach charge, heart, o2)
	# are skipped so every icon name appears exactly once.
	for oname: String in Icons.ONFOOT_NAMES:
		if seen.has(oname):
			continue
		seen[oname] = true
		var cv4: PixelCanvas = Icons.paint_ui(oname)
		_save(cv4.to_image(), ICON_DIR + "icon_" + oname + ".png")
		icon_names.append(oname)
		ui_entries.append([oname, cv4.to_image()])
	icon_names.sort()
	_write_text(GEN_DIR + "icons/icons.json", JSON.stringify({"names": icon_names}, "  ") + "\n")
	var app_img: Image = Icons.app_icon()
	_save(app_img, "res://assets/icon.png")
	print("  icons: %d icons + app icon" % icon_names.size())
	return {"res": res_entries, "ui": ui_entries, "app": app_img, "count": icon_names.size()}

# ------------------------------------------------------------------ contact sheets

func _write_contacts(pdata: Dictionary, ndata: Dictionary, fdata: Dictionary, idata: Dictionary) -> void:
	if not pdata.is_empty():
		var ids: Array = pdata["ids"]
		var rects: Dictionary = pdata["rects"]
		_save(Sheets.parts_sheet(pdata["alb"], rects, ids, 0, 3, "PARTS ROT 0 - ALBEDO", 1900), CONTACT_DIR + "contact_parts_r0.png")
		_save(Sheets.parts_sheet(pdata["alb"], rects, ids, 1, 2, "PARTS ROT 1 - ALBEDO (ROTATED CW)", 1900), CONTACT_DIR + "contact_parts_r1.png")
		_save(Sheets.parts_sheet(pdata["alb"], rects, ids, 2, 2, "PARTS ROT 2 - ALBEDO", 1900), CONTACT_DIR + "contact_parts_r2.png")
		_save(Sheets.parts_sheet(pdata["alb"], rects, ids, 3, 2, "PARTS ROT 3 - ALBEDO", 1900), CONTACT_DIR + "contact_parts_r3.png")
		_save(Sheets.parts_sheet(pdata["nrm"], rects, ids, 0, 2, "PARTS ROT 0 - NORMAL MAP (TANGENT SPACE)", 1900), CONTACT_DIR + "contact_parts_normal.png")
		_save(Sheets.parts_sheet(pdata["emi"], rects, ids, 0, 2, "PARTS ROT 0 - EMISSIVE MAP", 1900), CONTACT_DIR + "contact_parts_emissive.png")
	if not ndata.is_empty():
		var keys: Array = ndata["keys"]
		var irects: Dictionary = ndata["rects"]
		_save(_interior_tiles_sheet(ndata["alb"], irects, keys, 4, "INTERIOR TILES (16X16 @4X) - ALBEDO", 8), CONTACT_DIR + "contact_interior_tiles.png")
		_save(_interior_tiles_sheet(ndata["nrm"], irects, keys, 4, "INTERIOR TILES (16X16 @4X) - NORMAL MAP", 8), CONTACT_DIR + "contact_interior_tiles_normal.png")
		_save(_interior_tiles_sheet(ndata["emi"], irects, keys, 4, "INTERIOR TILES (16X16 @4X) - EMISSIVE MAP", 8), CONTACT_DIR + "contact_interior_tiles_emissive.png")
		_save(Sheets.character_sheet(ndata["calb"], ndata["crects"], ndata["kinds"], 8, "CHARACTERS (12X12 @8X) - FRAMES 0 IDLE / 1 / 2 WALK"), CONTACT_DIR + "contact_characters.png")
		_save(Sheets.character_sheet(ndata["cnrm"], ndata["crects"], ndata["kinds"], 6, "CHARACTERS - NORMAL MAP (@6X)"), CONTACT_DIR + "contact_characters_normal.png")
	if not fdata.is_empty():
		var tex: Dictionary = fdata["tex"]
		var flow: Array = []
		flow.append(["bg_stars_far (512)", tex["bg_stars_far"], 1])
		flow.append(["bg_stars_near (512)", tex["bg_stars_near"], 1])
		for nb: String in ["bg_nebula_a", "bg_nebula_b", "bg_nebula_c"]:
			var nb_img: Image = tex[nb]
			var thumb := Image.create_from_data(nb_img.get_width(), nb_img.get_height(), false, Image.FORMAT_RGBA8, nb_img.get_data())
			thumb.resize(256, 256, Image.INTERPOLATE_BILINEAR)
			flow.append([nb + " (1024, shown 256)", thumb, 1])
		for fn: String in ["fx_glow", "fx_glow_hard", "fx_ring", "fx_smoke", "fx_spark", "fx_plume", "fx_shield", "fx_debris_0", "fx_debris_1", "fx_debris_2", "fx_debris_3", "fx_flare", "fx_star"]:
			var fimg: Image = tex[fn]
			var sc: int = 2 if fimg.get_width() <= 64 else 1
			if fn == "fx_spark" or fn == "fx_debris_0" or fn == "fx_debris_1" or fn == "fx_debris_2" or fn == "fx_debris_3":
				sc = 4
			flow.append([fn, fimg, sc])
		flow.append(["light_radial", tex["light_radial"], 1])
		flow.append(["light_cone", tex["light_cone"], 1])
		flow.append(["white (4)", tex["white"], 4])
		flow.append(["reticle", tex["reticle"], 3])
		flow.append(["cursor_aim", tex["cursor_aim"], 3])
		if not idata.is_empty():
			flow.append(["assets/icon.png", idata["app"], 1])
		_save(Sheets.flow_sheet(flow, 1400, "BACKGROUNDS, FX, LIGHTS, UTILITY, APP ICON"), CONTACT_DIR + "contact_fx.png")
	if not idata.is_empty():
		_save(Sheets.icons_sheet(idata["res"], 5, 6, "RESOURCE ICONS (16X16 @5X)", 136, 106), CONTACT_DIR + "contact_icons_resources.png")
		_save(Sheets.icons_sheet(idata["ui"], 4, 8, "CATEGORY + UI ICONS (16X16 @4X)", 126, 88), CONTACT_DIR + "contact_icons_ui.png")

## 16x16-aware labelled contact sheet of interior tiles (the shared ContactSheet grid helper is
## sized for the legacy 8x8 stride, so the interior bake builds its own cells here).
func _interior_tiles_sheet(atlas: Image, rects: Dictionary, keys: Array, scale: int, title: String, cols: int = 8) -> Image:
	var max_label: int = 0
	for k: String in keys:
		max_label = maxi(max_label, Sheets.text_width(k))
	var cell_w: int = maxi(16 * scale, max_label) + 14
	var cell_h: int = 16 * scale + 20
	var rows: int = int(ceil(float(keys.size()) / float(maxi(cols, 1))))
	var img_w: int = cols * cell_w + 8
	var img_h: int = rows * cell_h + 34
	var img := Image.create_empty(img_w, img_h, false, Image.FORMAT_RGBA8)
	img.fill(Color(0.06, 0.07, 0.1, 1.0))
	img.fill_rect(Rect2i(0, 0, img_w, 24), Color(0.1, 0.13, 0.2, 1.0))
	Sheets.text(img, 10, 7, title, Color(0.45, 0.9, 0.95, 1.0), 2)
	for i in keys.size():
		var k2: String = str(keys[i])
		if not rects.has(k2):
			continue
		var r: Array = rects[k2]
		var src := Rect2i(int(r[0]), int(r[1]), int(r[2]), int(r[3]))
		var col: int = i % cols
		var row: int = i / cols
		var cx: int = 8 + col * cell_w
		var cy: int = 30 + row * cell_h
		img.fill_rect(Rect2i(cx, cy, cell_w - 4, cell_h - 4), Color(0.09, 0.105, 0.15, 1.0))
		var reg: Image = atlas.get_region(src)
		var scaled: Image = Image.create_from_data(reg.get_width(), reg.get_height(), false, Image.FORMAT_RGBA8, reg.get_data())
		if scale != 1:
			scaled.resize(reg.get_width() * scale, reg.get_height() * scale, Image.INTERPOLATE_NEAREST)
		img.blit_rect(scaled, Rect2i(0, 0, scaled.get_width(), scaled.get_height()), Vector2i(cx + 3, cy + 2))
		Sheets.text(img, cx + 3, cy + src.size.y * scale + 5, k2, Color(0.78, 0.84, 0.92, 1.0), 1)
	return img

# ------------------------------------------------------------------ io helpers

func _read_json(path: String) -> Dictionary:
	var txt: String = FileAccess.get_file_as_string(path)
	var parsed: Variant = JSON.parse_string(txt)
	if parsed == null or not (parsed is Dictionary):
		push_error("bake_art: cannot parse " + path)
		return {}
	return parsed

func _read_json_array(path: String) -> Array:
	var txt: String = FileAccess.get_file_as_string(path)
	var parsed: Variant = JSON.parse_string(txt)
	if parsed is Array:
		return parsed as Array
	push_error("bake_art: cannot parse " + path)
	return []

func _save(img: Image, path: String) -> void:
	var abs_path: String = ProjectSettings.globalize_path(path)
	DirAccess.make_dir_recursive_absolute(abs_path.get_base_dir())
	var err: int = img.save_png(abs_path)
	if err != OK:
		push_error("bake_art: cannot write %s (error %d)" % [path, err])

func _write_text(path: String, text: String) -> void:
	var abs_path: String = ProjectSettings.globalize_path(path)
	DirAccess.make_dir_recursive_absolute(abs_path.get_base_dir())
	var f := FileAccess.open(abs_path, FileAccess.WRITE)
	if f == null:
		push_error("bake_art: cannot write " + path)
		return
	f.store_string(text)
	f.close()
