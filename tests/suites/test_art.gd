extends RefCounted
## Art suite: baked atlas integrity, manifest/rects, normals, emissive, named textures, icons,
## interior tile atlas (floors, walls, machines, doors, props, emissive, unknown fallback),
## character atlas (7 kinds x 3 frames, rounded normals, civilian fallback), on-foot icons,
## the Art autoload contract and its fallbacks.

const TEX_NAMES: Array[String] = [
	"bg_stars_far", "bg_stars_near", "bg_nebula_a", "bg_nebula_b", "bg_nebula_c",
	"fx_glow", "fx_glow_hard", "fx_ring", "fx_smoke", "fx_spark", "fx_plume", "fx_shield",
	"fx_debris_0", "fx_debris_1", "fx_debris_2", "fx_debris_3", "fx_flare", "fx_star",
	"light_radial", "light_cone", "white", "reticle", "cursor_aim",
]
const CAT_ICONS: Array[String] = [
	"cat_structure", "cat_propulsion", "cat_power", "cat_defense", "cat_control", "cat_cargo",
	"cat_weapons", "cat_utility", "cat_crew", "cat_logic", "cat_station",
]
const UI_ICONS: Array[String] = [
	"hull", "shield", "power", "heat", "fuel", "cargo", "mass", "thrust", "turn", "cost",
	"lock", "warn", "check", "cross", "gear", "key", "scan", "target", "star", "planet",
	"moon", "station", "asteroid", "wreck", "anomaly", "ship", "drone", "crew", "bounty", "trade",
	"wrench", "book", "map", "skull", "heart", "o2", "hazard", "battery", "ammo", "clock",
	"plus", "minus", "up", "down", "left", "right", "save", "load", "undo", "redo",
	"mirror", "paint", "trash", "play", "pause",
]

const INTERIOR_FLOORS: Array[String] = [
	"floor_metal", "floor_cockpit", "floor_engine", "floor_reactor", "floor_cargo",
	"floor_quarters", "floor_medbay", "floor_hangar", "floor_airlock", "floor_lab",
	"floor_station", "floor_factory", "floor_dronebay", "floor_brig", "floor_market",
]
const INTERIOR_WALLS: Array[String] = ["wall_metal", "wall_reinforced", "wall_glass"]
const INTERIOR_MACHINES: Array[String] = ["machine_0", "machine_1", "machine_2", "machine_3"]
const DOOR_BASES: Array[String] = [
	"door_closed", "door_open", "door_locked", "hatch_closed", "hatch_open", "dock_closed", "dock_open",
]
const INTERIOR_PROPS: Array[String] = [
	"prop_helm", "prop_terminal", "prop_core", "prop_bunk", "prop_crate", "prop_medbed",
	"prop_bench", "prop_counter", "prop_stall", "prop_turret", "prop_locker",
]
## Interior tiles that must carry glowing pixels (screens, strips, cores, hot coils, LEDs).
const INTERIOR_GLOW: Array[String] = [
	"door_closed_h", "door_closed_v", "door_open_h", "door_open_v", "door_locked_h", "door_locked_v",
	"dock_open_h", "dock_open_v", "prop_helm", "prop_terminal", "prop_core", "prop_bench",
	"prop_counter", "prop_turret", "machine_2", "machine_3",
]
const CHARACTER_KINDS: Array[String] = ["player", "pirate", "meridian", "vael", "korrun", "swarm", "civilian"]
## On-foot / boarding icons; the first 6 already exist as resource icons or UI glyphs.
const ONFOOT_ICONS: Array[String] = [
	"gun_pistol", "gun_smg", "gun_shotgun", "gun_rifle",
	"grenade_frag", "grenade_emp", "grenade_smoke", "breach_charge",
	"multitool", "eye", "o2", "heart", "door", "hack", "melee", "sneak", "interact",
]
const NEW_ICON_GLYPHS: Array[String] = [
	"gun_pistol", "gun_smg", "gun_shotgun", "gun_rifle", "multitool", "eye", "door",
	"hack", "melee", "sneak", "interact",
]

func run(t: TestCtx) -> void:
	# ---------------------------------------------------------------- manifest + atlas images
	var mtext: String = FileAccess.get_file_as_string("res://assets/generated/parts_atlas.json")
	var parsed: Variant = JSON.parse_string(mtext)
	t.ok(parsed is Dictionary, "parts_atlas.json parses as a Dictionary")
	if not (parsed is Dictionary):
		return
	var manifest: Dictionary = parsed
	var meta: Dictionary = manifest.get("_meta", {})
	t.ok(meta.has("size"), "manifest has _meta.size")
	var msize: Array = meta.get("size", [0, 0])
	var atlas_size := Vector2i(int(msize[0]), int(msize[1]))
	t.ok(atlas_size.x > 0 and atlas_size.y > 0, "atlas size is positive")
	# blueprint-size sanity: atlas no larger than 4096x2048
	t.ok(atlas_size.x <= 4096 and atlas_size.y <= 2048, "atlas fits within 4096x2048 (got %dx%d)" % [atlas_size.x, atlas_size.y])
	t.eq(Art.atlas_size, atlas_size, "Art.atlas_size matches manifest")
	t.eq(int(meta.get("padding", -1)), 2, "manifest padding is 2 px")
	var pad: int = int(meta.get("padding", 2))

	var alb_tex: Texture2D = load("res://assets/generated/parts.png")
	var nrm_tex: Texture2D = load("res://assets/generated/parts_n.png")
	var emi_tex: Texture2D = load("res://assets/generated/parts_e.png")
	t.ok(alb_tex != null and nrm_tex != null and emi_tex != null, "part atlases load as textures")
	if alb_tex == null or nrm_tex == null or emi_tex == null:
		return
	var alb_img: Image = alb_tex.get_image()
	var nrm_img: Image = nrm_tex.get_image()
	var emi_img: Image = emi_tex.get_image()
	t.eq(Vector2i(alb_img.get_width(), alb_img.get_height()), atlas_size, "albedo atlas image size matches manifest")
	t.eq(Vector2i(nrm_img.get_width(), nrm_img.get_height()), atlas_size, "normal atlas image size matches manifest")
	t.eq(Vector2i(emi_img.get_width(), emi_img.get_height()), atlas_size, "emissive atlas image size matches manifest")
	t.eq(alb_img.get_format(), Image.FORMAT_RGBA8, "albedo atlas is RGBA8")
	t.eq(nrm_img.get_format(), Image.FORMAT_RGBA8, "normal atlas is RGBA8")
	t.eq(emi_img.get_format(), Image.FORMAT_RGBA8, "emissive atlas is RGBA8")

	# ---------------------------------------------------------------- every part, 4 rotations
	var padded: Array[Rect2] = []
	var ok_rects: int = 0
	var glow_meta: Dictionary = meta.get("emissive", {})
	var glow_parts: int = 0
	for id: String in DB.parts:
		var def: Dictionary = DB.part(id)
		var want_glow: bool = bool(def.get("art", {}).get("emissive", false))
		t.ok(manifest.has(id), "manifest has part %s" % id)
		if not manifest.has(id):
			continue
		var arr: Array = manifest[id]
		t.eq(arr.size(), 4, "part %s has 4 rotation rects" % id)
		if arr.size() != 4:
			continue
		var pt := Art.part_tex(id, 0)
		t.ok(pt != null and pt.diffuse_texture != null, "part_tex %s is a CanvasTexture with diffuse" % id)
		t.ok(pt.diffuse_texture == alb_tex, "part_tex %s uses the shared atlas diffuse texture" % id)
		t.ok(pt.normal_texture == nrm_tex, "part_tex %s uses the shared normal atlas" % id)
		var pe: Texture2D = Art.part_emissive(id, 0)
		if want_glow:
			glow_parts += 1
			t.ok(pe != null, "emissive-flagged part %s serves an emissive texture" % id)
			t.ok(bool(glow_meta.get(id, false)), "manifest marks %s as emissive" % id)
		else:
			t.ok(bool(glow_meta.get(id, false)) == (pe != null), "part %s emissive flag matches served texture" % id)
		if pe != null:
			t.ok(pe is CanvasTexture and (pe as CanvasTexture).diffuse_texture == emi_tex, "part_emissive %s is the shared emissive atlas" % id)
		for rot in 4:
			var psize: Vector2i = DB.part_size(id, rot)
			var expect := Vector2i(psize.x * 32, psize.y * 32)
			var ra: Array = arr[rot]
			t.eq(ra.size(), 4, "part %s rot %d rect has 4 numbers" % [id, rot])
			var rect := Rect2(float(ra[0]), float(ra[1]), float(ra[2]), float(ra[3]))
			t.eq(Art.part_rect(id, rot), rect, "Art.part_rect matches manifest for %s rot %d" % [id, rot])
			t.eq(Vector2i(int(rect.size.x), int(rect.size.y)), Vector2i(expect.x, expect.y), "part %s rot %d rect size matches footprint" % [id, rot])
			# inside the atlas with full padding around it
			var fits: bool = rect.position.x >= pad and rect.position.y >= pad \
				and rect.end.x <= float(atlas_size.x - pad) and rect.end.y <= float(atlas_size.y - pad)
			t.ok(fits, "part %s rot %d rect inside atlas with padding" % [id, rot])
			if fits:
				ok_rects += 1
			padded.append(rect.grow(float(pad)))
			# samples inside the rect: albedo has opaque pixels; emissive has glow iff flagged
			var any_opaque: bool = false
			var any_glow: bool = false
			var gx: int = int(rect.position.x)
			var gy: int = int(rect.position.y)
			var gw: int = int(rect.size.x)
			var gh: int = int(rect.size.y)
			for sy in range(0, gh, 4):
				for sx in range(0, gw, 4):
					if alb_img.get_pixel(gx + sx, gy + sy).a > 0.5:
						any_opaque = true
					if emi_img.get_pixel(gx + sx, gy + sy).a > 0.5:
						any_glow = true
			# also scan the full rect for glow (sparse glows can fall between samples)
			if want_glow and not any_glow:
				for sy in gh:
					for sx in gw:
						if emi_img.get_pixel(gx + sx, gy + sy).a > 0.5:
							any_glow = true
							break
					if any_glow:
						break
			if want_glow:
				t.ok(any_glow, "emissive atlas has glowing pixels for %s rot %d" % [id, rot])
			if rot == 0:
				t.ok(any_opaque, "albedo atlas has opaque pixels for %s" % id)
	t.eq(ok_rects, DB.parts.size() * 4, "all part rects are inside the atlas with padding")
	t.ok(glow_parts >= 18, "at least 18 parts carry emissive maps (got %d)" % glow_parts)

	# ---------------------------------------------------------------- no overlaps (including padding)
	var overlaps: int = 0
	for i in padded.size():
		var a: Rect2 = padded[i]
		for j in range(i + 1, padded.size()):
			if a.intersects(padded[j]):
				overlaps += 1
	t.eq(overlaps, 0, "no two sprite rects overlap, even with %d px padding" % pad)

	# ---------------------------------------------------------------- normal atlas: flat majority
	var total_px: int = atlas_size.x * atlas_size.y
	var flat_px: int = 0
	var tilted_px: int = 0
	var acc := 0
	var nbytes: PackedByteArray = nrm_img.get_data()
	var ebytes: PackedByteArray = emi_img.get_data()
	for i in range(0, nbytes.size(), 4):
		var nr: int = nbytes[i]
		var ng: int = nbytes[i + 1]
		var nb: int = nbytes[i + 2]
		if absi(nr - 128) <= 2 and absi(ng - 128) <= 2 and nb >= 250:
			flat_px += 1
		else:
			tilted_px += 1
		if ebytes[i + 3] > 0 and (ebytes[i] > 8 or ebytes[i + 1] > 8 or ebytes[i + 2] > 8):
			acc += 1
	var flat_ratio: float = float(flat_px) / float(maxi(total_px, 1))
	t.gt(flat_ratio, 0.5, "flat normals (0.5,0.5,1) are the majority of the normal atlas (%.1f%%)" % (flat_ratio * 100.0))
	t.gt(float(tilted_px) / float(total_px), 0.02, "normal atlas contains real bevel gradients")
	# every pixel in the normal atlas is opaque (padding + transparent parts stay valid)
	var nrm_alpha_ok: bool = true
	for i in range(3, nbytes.size(), 4):
		if nbytes[i] != 255:
			nrm_alpha_ok = false
			break
	t.ok(nrm_alpha_ok, "normal atlas is fully opaque")
	# emissive atlas: black except glowing features
	t.gt(float(acc), 0.0, "emissive atlas has glowing pixels")
	t.lt(float(acc) / float(total_px), 0.15, "emissive atlas is black except glowing features (%.2f%% lit)" % (float(acc) / float(total_px) * 100.0))

	# flat sample check: interior flat pixel of a known part is exactly (128,128,255)
	var hull_rect: Rect2 = Art.part_rect("hull", 0)
	var hx: int = int(hull_rect.position.x)
	var hy: int = int(hull_rect.position.y)
	var probe_col: Color = nrm_img.get_pixel(hx + 16, hy + 16)
	t.ok(absi(probe_col.r8 - 128) <= 2 and absi(probe_col.g8 - 128) <= 2 and probe_col.b8 == 255, "flat interior pixel of hull is a flat normal")
	# padding around a sprite is extruded from its own edge pixels, never from a neighbour
	t.eq(alb_img.get_pixel(hx - 1, hy + 16), alb_img.get_pixel(hx, hy + 16), "albedo padding 1 px left is extruded from the sprite edge")
	t.eq(alb_img.get_pixel(hx - 2, hy + 16), alb_img.get_pixel(hx, hy + 16), "albedo padding 2 px left is extruded from the sprite edge")
	t.eq(alb_img.get_pixel(hx + 16, hy - 2), alb_img.get_pixel(hx + 16, hy), "albedo padding 2 px above is extruded from the sprite edge")
	t.eq(nrm_img.get_pixel(hx - 1, hy + 16), nrm_img.get_pixel(hx, hy + 16), "normal padding is extruded from the sprite edge")
	var pad_n: Color = nrm_img.get_pixel(hx - 2, hy + 16)
	t.ok(absi(pad_n.r8 - 128) <= 2 and absi(pad_n.g8 - 128) <= 2 and pad_n.b8 == 255, "extruded padding around the frame is a flat normal")

	# ---------------------------------------------------------------- named textures
	for tex_name: String in TEX_NAMES:
		t.ok(Art.has(tex_name), "Art.has(%s)" % tex_name)
		var tx: Texture2D = Art.tex(tex_name)
		var fb: Texture2D = Art.tex("__missing__")
		t.ok(tx != null and tx != fb, "Art.tex(%s) returns a real texture" % tex_name)
		if tx != null:
			t.ok(tx.get_width() > 0 and tx.get_height() > 0, "%s has a valid size" % tex_name)
	var expect_sizes := {
		"bg_stars_far": Vector2i(512, 512), "bg_stars_near": Vector2i(512, 512),
		# Painted backdrop skies are baked at 4K (see tools/make_4k_textures.py); sprite/tile atlases
		# intentionally stay at native pixel-art resolution for crisp nearest-neighbour rendering.
		"bg_nebula_a": Vector2i(4096, 4096), "bg_nebula_b": Vector2i(4096, 4096), "bg_nebula_c": Vector2i(4096, 4096),
		"fx_glow": Vector2i(64, 64), "fx_glow_hard": Vector2i(32, 32), "fx_ring": Vector2i(128, 128),
		"fx_smoke": Vector2i(64, 64), "fx_spark": Vector2i(16, 16), "fx_plume": Vector2i(64, 32),
		"fx_shield": Vector2i(128, 128), "fx_debris_0": Vector2i(16, 16), "fx_debris_1": Vector2i(16, 16),
		"fx_debris_2": Vector2i(16, 16), "fx_debris_3": Vector2i(16, 16), "fx_flare": Vector2i(64, 16),
		"fx_star": Vector2i(256, 256), "light_radial": Vector2i(256, 256), "light_cone": Vector2i(256, 256),
		"white": Vector2i(4, 4), "reticle": Vector2i(32, 32), "cursor_aim": Vector2i(32, 32),
	}
	for sname: String in expect_sizes:
		var st: Texture2D = Art.tex(sname)
		var es: Vector2i = expect_sizes[sname]
		t.eq(Vector2i(st.get_width(), st.get_height()), es, "%s has the expected size %dx%d" % [sname, es.x, es.y])
	t.ok(Art.fx("glow") == Art.tex("fx_glow"), "Art.fx('glow') == tex('fx_glow')")
	t.ok(Art.fx("plume") == Art.tex("fx_plume"), "Art.fx('plume') == tex('fx_plume')")
	t.ok(Art.fx("debris_2") == Art.tex("fx_debris_2"), "Art.fx('debris_2') == tex('fx_debris_2')")
	t.ok(Art.tex("fx_shield").get_image().detect_alpha() != Image.ALPHA_NONE, "fx_shield has an alpha channel with transparency")
	t.ok(Art.tex("white").get_image().get_pixel(0, 0) == Color(1, 1, 1, 1), "white.png is opaque white")

	# ---------------------------------------------------------------- icons
	var icon_manifest: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://assets/generated/icons/icons.json"))
	var listed: Array = icon_manifest.get("names", [])
	var fb_icon: Texture2D = Art.tex("__missing__")
	var want_icons: Array[String] = []
	var want_seen: Dictionary = {}
	for rid: String in DB.resources:
		want_icons.append(rid)
		want_seen[rid] = true
	for cname: String in CAT_ICONS:
		want_icons.append(cname)
		want_seen[cname] = true
	for uname: String in UI_ICONS:
		want_icons.append(uname)
		want_seen[uname] = true
	# new on-foot glyphs only; names already backed by a resource icon or UI glyph are deduplicated
	var new_glyph_count: int = 0
	for oname: String in ONFOOT_ICONS:
		if not want_seen.has(oname):
			want_seen[oname] = true
			want_icons.append(oname)
			new_glyph_count += 1
	t.eq(UI_ICONS.size(), 55, "UI glyph list has 55 names")
	t.eq(NEW_ICON_GLYPHS.size(), 11, "11 new on-foot glyphs are baked")
	t.eq(new_glyph_count, 11, "all 11 new on-foot glyphs are new names")
	t.eq(want_icons.size(), DB.resources.size() + 11 + 55 + 11, "expected icon count")
	t.eq(listed.size(), want_icons.size(), "icons.json lists every baked icon")
	t.eq(listed.size(), want_seen.size(), "icons.json has no duplicate names")
	t.gt(DB.resources.size(), 30, "resources table is loaded")
	for iname: String in want_icons:
		t.ok(listed.has(iname), "icons.json lists %s" % iname)
		t.ok(Art.has("icon:" + iname), "Art.has('icon:%s')" % iname)
		var it: Texture2D = Art.icon(iname)
		t.ok(it != null and it != fb_icon, "Art.icon(%s) returns a real texture" % iname)
		if it != null:
			t.eq(Vector2i(it.get_width(), it.get_height()), Vector2i(16, 16), "icon %s is 16x16" % iname)
	# every on-foot icon (new and pre-existing) loads as a drawn 16x16 glyph
	for gname: String in ONFOOT_ICONS:
		t.ok(listed.has(gname), "icons.json lists on-foot icon %s" % gname)
		t.ok(Art.has("icon:" + gname), "Art.has('icon:%s')" % gname)
		var gt: Texture2D = Art.icon(gname)
		t.ok(gt != null and gt != fb_icon, "Art.icon(%s) returns a real texture" % gname)
		if gt != null:
			var gi: Image = gt.get_image()
			t.eq(Vector2i(gi.get_width(), gi.get_height()), Vector2i(16, 16), "on-foot icon %s is 16x16" % gname)
			var g_opaque: int = 0
			for yy in 16:
				for xx in 16:
					if gi.get_pixel(xx, yy).a > 0.5:
						g_opaque += 1
			t.ok(g_opaque >= 50, "on-foot icon %s has a real drawn glyph (%d opaque px)" % [gname, g_opaque])
	# every part category has a category icon
	var cats_seen: Dictionary = {}
	for pid: String in DB.parts:
		cats_seen[str(DB.part(pid).get("cat", ""))] = true
	for cat: String in cats_seen:
		t.ok(Art.has("icon:cat_" + cat), "category icon exists for part category '%s'" % cat)

	# ---------------------------------------------------------------- interior tile atlas
	var im_parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string("res://assets/generated/interior_atlas.json"))
	t.ok(im_parsed is Dictionary, "interior_atlas.json parses as a Dictionary")
	if not (im_parsed is Dictionary):
		return
	var im: Dictionary = im_parsed
	var imeta: Dictionary = im.get("_meta", {})
	t.eq(int(imeta.get("cell", -1)), 16, "interior manifest cell is 16")
	t.eq(int(imeta.get("padding", -1)), 1, "interior manifest padding is 1 px")
	t.eq(Art.INTERIOR_TILE, 16, "Art.INTERIOR_TILE is 16 px per interior tile")
	t.eq(Art.FALLBACK_INTERIOR_RECT, Rect2(0, 0, 16, 16), "Art fallback interior rect is 16x16")
	var isz: Array = imeta.get("size", [0, 0])
	t.eq(isz.size(), 2, "interior manifest has a 2-number atlas size")
	if isz.size() != 2:
		return
	var interior_size := Vector2i(int(isz[0]), int(isz[1]))
	t.ok(interior_size.x > 0 and interior_size.y > 0, "interior atlas size is positive")
	t.eq(interior_size, Vector2i(128, 128), "16x16 interior tile atlas fits 128x128 (48 tiles + 1 px padding)")
	t.eq(Art.interior_size, interior_size, "Art.interior_size matches interior manifest")
	var ia_tex: Texture2D = load("res://assets/generated/interior.png")
	var in_tex: Texture2D = load("res://assets/generated/interior_n.png")
	var ie_tex: Texture2D = load("res://assets/generated/interior_e.png")
	t.ok(ia_tex != null and in_tex != null and ie_tex != null, "interior atlases load as textures")
	if ia_tex == null or in_tex == null or ie_tex == null:
		return
	var ia_img: Image = ia_tex.get_image()
	var in_img: Image = in_tex.get_image()
	var ie_img: Image = ie_tex.get_image()
	t.eq(Vector2i(ia_img.get_width(), ia_img.get_height()), interior_size, "interior albedo size matches manifest")
	t.eq(Vector2i(in_img.get_width(), in_img.get_height()), interior_size, "interior normal size matches manifest")
	t.eq(Vector2i(ie_img.get_width(), ie_img.get_height()), interior_size, "interior emissive size matches manifest")
	t.eq(ia_img.get_format(), Image.FORMAT_RGBA8, "interior albedo is RGBA8")
	t.eq(in_img.get_format(), Image.FORMAT_RGBA8, "interior normal is RGBA8")
	t.eq(ie_img.get_format(), Image.FORMAT_RGBA8, "interior emissive is RGBA8")

	var itex: CanvasTexture = Art.interior_tex()
	t.ok(itex != null, "Art.interior_tex() returns a CanvasTexture")
	if itex != null:
		t.ok(itex.diffuse_texture == ia_tex, "interior_tex shares interior.png as its diffuse texture")
		t.ok(itex.normal_texture == in_tex, "interior_tex shares interior_n.png as its normal texture")
		t.ok(Art.interior_tex() == itex, "interior_tex() returns the same shared atlas instance")
	t.ok(ia_img.get_width() == 128 and ia_img.get_height() == 128 and Art.interior_rect("prop_core").size == Vector2(16, 16), "16x16 interior atlas is loaded with 16x16 rects")

	# every required interior key: 16x16 rect inside the atlas, matching Art.interior_rect
	var ireq: Array[String] = []
	ireq.append_array(INTERIOR_FLOORS)
	ireq.append_array(INTERIOR_WALLS)
	ireq.append_array(INTERIOR_MACHINES)
	for dbase: String in DOOR_BASES:
		ireq.append(dbase + "_h")
		ireq.append(dbase + "_v")
	ireq.append_array(INTERIOR_PROPS)
	t.eq(ireq.size(), 47, "47 named interior tiles are required")
	t.eq(INTERIOR_FLOORS.size(), 15, "15 floor tiles are required")
	var i_seen: Dictionary = {}
	var i_inside: int = 0
	for ikey: String in ireq:
		t.ok(im.has(ikey), "interior manifest has %s" % ikey)
		if not im.has(ikey):
			continue
		var irr: Array = im[ikey]
		t.eq(irr.size(), 4, "interior rect %s has 4 numbers" % ikey)
		if irr.size() != 4:
			continue
		var ir := Rect2(float(irr[0]), float(irr[1]), float(irr[2]), float(irr[3]))
		t.eq(ir.size, Vector2(16, 16), "interior tile %s is 16x16" % ikey)
		t.eq(Art.interior_rect(ikey), ir, "Art.interior_rect(%s) matches manifest" % ikey)
		t.ok(not i_seen.has(ir), "interior tile %s has a unique rect" % ikey)
		i_seen[ir] = ikey
		var i_fits: bool = ir.position.x >= 1.0 and ir.position.y >= 1.0 and ir.end.x <= float(interior_size.x - 1) and ir.end.y <= float(interior_size.y - 1)
		t.ok(i_fits, "interior tile %s is inside the atlas with 1 px padding" % ikey)
		if i_fits:
			i_inside += 1
		var gx: int = int(ir.position.x)
		var gy: int = int(ir.position.y)
		var min_a: float = 1.0
		var max_a: float = 0.0
		for sy in 16:
			for sx in 16:
				var pa: float = ia_img.get_pixel(gx + sx, gy + sy).a
				min_a = minf(min_a, pa)
				max_a = maxf(max_a, pa)
		if ikey == "wall_glass":
			t.ok(min_a < 0.95 and max_a >= 0.99, "wall_glass is a translucent pane inside an opaque frame (alpha %.2f..%.2f)" % [min_a, max_a])
		else:
			t.ok(min_a >= 0.99, "interior tile %s is fully opaque (min alpha %.2f)" % [ikey, min_a])
		# 1 px extruded padding copies the tile edge pixels (albedo + normal)
		t.eq(ia_img.get_pixel(gx - 1, gy + 3), ia_img.get_pixel(gx, gy + 3), "interior albedo padding extrudes %s" % ikey)
		t.eq(ia_img.get_pixel(gx + 4, gy - 1), ia_img.get_pixel(gx + 4, gy), "interior albedo top padding extrudes %s" % ikey)
		t.eq(in_img.get_pixel(gx - 1, gy + 3), in_img.get_pixel(gx, gy + 3), "interior normal padding extrudes %s" % ikey)
	t.eq(i_inside, ireq.size(), "all 47 required interior tiles are inside the atlas with padding")

	# unknown key -> neutral tile_unknown rect
	var unknown_key: String = str(imeta.get("unknown", "tile_unknown"))
	t.ok(im.has(unknown_key), "interior manifest has the neutral unknown tile")
	var u_rect: Rect2 = Art.interior_rect("definitely_not_an_interior_tile")
	t.eq(u_rect.size, Vector2(16, 16), "unknown interior key returns a 16x16 rect")
	if im.has(unknown_key):
		var urr: Array = im[unknown_key]
		var u_expected := Rect2(float(urr[0]), float(urr[1]), float(urr[2]), float(urr[3]))
		t.eq(u_rect, u_expected, "unknown interior key returns the neutral tile_unknown rect")
		t.ok(u_rect.position.x >= 1.0 and u_rect.position.y >= 1.0 and u_rect.end.x <= float(interior_size.x - 1) and u_rect.end.y <= float(interior_size.y - 1), "neutral unknown tile is inside the atlas with padding")
		var u_col: Color = ia_img.get_pixel(int(u_rect.position.x) + 1, int(u_rect.position.y) + 1)
		t.ok(absf(u_col.r - u_col.g) < 0.06 and absf(u_col.g - u_col.b) < 0.08, "neutral unknown tile is a desaturated grey")
		t.ok(not i_seen.has(u_rect), "neutral unknown tile does not collide with a named tile")

	# no overlaps between any interior tile rects, padding included
	var all_irects: Array[Rect2] = []
	for ik: Variant in im:
		var iks: String = str(ik)
		if iks.begins_with("_"):
			continue
		var irr2: Variant = im[ik]
		if irr2 is Array and (irr2 as Array).size() == 4:
			var ia: Array = irr2
			all_irects.append(Rect2(float(ia[0]), float(ia[1]), float(ia[2]), float(ia[3])))
	t.eq(all_irects.size(), 48, "interior manifest lists 48 tiles (47 named + neutral)")
	var i_overlaps: int = 0
	for i in all_irects.size():
		var pa_rect: Rect2 = all_irects[i].grow(1.0)
		for j in range(i + 1, all_irects.size()):
			if pa_rect.intersects(all_irects[j].grow(1.0)):
				i_overlaps += 1
	t.eq(i_overlaps, 0, "no two interior tile rects overlap, even with 1 px padding")

	# interior normal atlas: flat floors, bevel gradients on walls / props, fully opaque
	var i_total: int = interior_size.x * interior_size.y
	var i_flat: int = 0
	var i_tilt: int = 0
	var i_nrm_opaque: bool = true
	var inb: PackedByteArray = in_img.get_data()
	for i in range(0, inb.size(), 4):
		if inb[i + 3] != 255:
			i_nrm_opaque = false
		if absi(int(inb[i]) - 128) <= 2 and absi(int(inb[i + 1]) - 128) <= 2 and int(inb[i + 2]) >= 250:
			i_flat += 1
		else:
			i_tilt += 1
	t.ok(i_nrm_opaque, "interior normal atlas is fully opaque")
	t.gt(float(i_flat) / float(i_total), 0.3, "interior normal atlas is mostly flat with bevelled details (%.1f%% flat)" % (100.0 * float(i_flat) / float(i_total)))
	t.gt(float(i_tilt) / float(i_total), 0.08, "interior normal atlas has real bevel gradients on walls and props (%.1f%% tilted)" % (100.0 * float(i_tilt) / float(i_total)))
	var fm_rect: Rect2 = Art.interior_rect("floor_metal")
	var fm_n: Color = in_img.get_pixel(int(fm_rect.position.x) + 3, int(fm_rect.position.y) + 3)
	t.ok(absi(fm_n.r8 - 128) <= 1 and absi(fm_n.g8 - 128) <= 1 and fm_n.b8 == 255, "floor_metal flat pixel normal is exactly (128,128,255)")
	# a bevel pixel on wall_metal's edge must be tilted
	var wm_rect: Rect2 = Art.interior_rect("wall_metal")
	var wm_n: Color = in_img.get_pixel(int(wm_rect.position.x), int(wm_rect.position.y) + 3)
	t.ok(absi(wm_n.r8 - 128) > 2 or absi(wm_n.g8 - 128) > 2, "wall_metal bevel edge carries a tilted normal")

	# interior emissive atlas: glowing screens / strips / cores, black elsewhere
	var iglow_meta: Dictionary = imeta.get("emissive", {})
	var ieb: PackedByteArray = ie_img.get_data()
	var i_lit: int = 0
	for i in range(0, ieb.size(), 4):
		if ieb[i + 3] > 0 and (ieb[i] > 8 or ieb[i + 1] > 8 or ieb[i + 2] > 8):
			i_lit += 1
	t.gt(float(i_lit), 0.0, "interior emissive atlas has glowing pixels")
	t.lt(float(i_lit) / float(i_total), 0.15, "interior emissive atlas is black except glowing features (%.2f%% lit)" % (100.0 * float(i_lit) / float(i_total)))
	t.eq(INTERIOR_GLOW.size(), 16, "16 emissive interior tiles are expected")
	for gkey: String in INTERIOR_GLOW:
		t.ok(bool(iglow_meta.get(gkey, false)), "interior manifest marks %s as emissive" % gkey)
		var ge: Texture2D = Art.interior_emissive(gkey)
		t.ok(ge != null and ge is CanvasTexture and (ge as CanvasTexture).diffuse_texture == ie_tex, "interior_emissive(%s) is the shared additive atlas" % gkey)
		var gr: Rect2 = Art.interior_rect(gkey)
		var has_glow: bool = false
		for gy2 in 16:
			for gx2 in 16:
				if ie_img.get_pixel(int(gr.position.x) + gx2, int(gr.position.y) + gy2).a > 0.5:
					has_glow = true
					break
			if has_glow:
				break
		t.ok(has_glow, "interior emissive atlas has glowing pixels inside %s" % gkey)
	var non_glow: Array[String] = ["floor_metal", "floor_medbay", "wall_metal", "wall_glass", "prop_crate", "prop_bunk", "hatch_closed_h", "hatch_open_v", "dock_closed_h", "tile_unknown"]
	for nkey: String in non_glow:
		t.ok(not bool(iglow_meta.get(nkey, false)), "interior manifest marks %s as non-emissive" % nkey)
		t.ok(Art.interior_emissive(nkey) == null, "interior_emissive(%s) is null" % nkey)
	t.ok(Art.interior_emissive("no_such_tile") == null, "unknown tile interior_emissive returns null")
	t.ok(Art.interior_has_emissive("prop_core") and (Art.interior_emissive("prop_core") as CanvasTexture).diffuse_texture == ie_tex, "interior emissive works for a glowing 16x16 tile (prop_core)")
	t.ok(not Art.interior_has_emissive("floor_metal") and Art.interior_emissive("floor_metal") == null, "interior emissive stays off for a dark 16x16 tile (floor_metal)")

	# door orientations: every _v tile is the _h tile rotated 90 degrees clockwise
	for dbase2: String in DOOR_BASES:
		var hk: String = dbase2 + "_h"
		var vk: String = dbase2 + "_v"
		var hr: Rect2 = Art.interior_rect(hk)
		var vr: Rect2 = Art.interior_rect(vk)
		t.ok(hr != vr, "door pair %s has distinct _h and _v rects" % dbase2)
		var rot_ok: bool = true
		for vy in 16:
			for vx in 16:
				var hp: Color = ia_img.get_pixel(int(hr.position.x) + vy, int(hr.position.y) + (15 - vx))
				var vp: Color = ia_img.get_pixel(int(vr.position.x) + vx, int(vr.position.y) + vy)
				if hp != vp:
					rot_ok = false
		t.ok(rot_ok, "%s_v is %s_h rotated 90 degrees clockwise" % [dbase2, dbase2])
	# the two door states differ: open doors show brighter deck pixels than closed ones
	var dh_r: Rect2 = Art.interior_rect("door_closed_h")
	var do_r: Rect2 = Art.interior_rect("door_open_h")
	t.ok(ia_img.get_pixel(int(do_r.position.x) + 3, int(do_r.position.y) + 4) != ia_img.get_pixel(int(dh_r.position.x) + 3, int(dh_r.position.y) + 4), "door_open_h centre differs from door_closed_h centre")

	# ---------------------------------------------------------------- character atlas
	var cm_parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string("res://assets/generated/characters_atlas.json"))
	t.ok(cm_parsed is Dictionary, "characters_atlas.json parses as a Dictionary")
	if not (cm_parsed is Dictionary):
		return
	var cm: Dictionary = cm_parsed
	var cmeta: Dictionary = cm.get("_meta", {})
	t.eq(int(cmeta.get("cell", -1)), 12, "characters manifest cell is 12")
	t.eq(int(cmeta.get("padding", -1)), 1, "characters manifest padding is 1 px")
	t.eq(int(cmeta.get("frames", -1)), 3, "characters manifest frames is 3")
	var csz: Array = cmeta.get("size", [0, 0])
	t.eq(csz.size(), 2, "characters manifest has a 2-number atlas size")
	if csz.size() != 2:
		return
	var char_size := Vector2i(int(csz[0]), int(csz[1]))
	t.ok(char_size.x > 0 and char_size.y > 0, "character atlas size is positive")
	t.eq(Art.character_size, char_size, "Art.character_size matches characters manifest")
	var ca_tex: Texture2D = load("res://assets/generated/characters.png")
	var cn_tex: Texture2D = load("res://assets/generated/characters_n.png")
	t.ok(ca_tex != null and cn_tex != null, "character atlases load as textures")
	if ca_tex == null or cn_tex == null:
		return
	var ca_img: Image = ca_tex.get_image()
	var cn_img: Image = cn_tex.get_image()
	t.eq(Vector2i(ca_img.get_width(), ca_img.get_height()), char_size, "character albedo size matches manifest")
	t.eq(Vector2i(cn_img.get_width(), cn_img.get_height()), char_size, "character normal size matches manifest")
	t.eq(ca_img.get_format(), Image.FORMAT_RGBA8, "character albedo is RGBA8")
	t.eq(cn_img.get_format(), Image.FORMAT_RGBA8, "character normal is RGBA8")
	var ctex0: CanvasTexture = Art.character_tex("player", 0)
	t.ok(ctex0 != null, "Art.character_tex() returns a CanvasTexture")
	if ctex0 != null:
		t.ok(ctex0.diffuse_texture == ca_tex, "character_tex shares characters.png as its diffuse texture")
		t.ok(ctex0.normal_texture == cn_tex, "character_tex shares characters_n.png as its normal texture")

	var KINDS_COUNT: int = CHARACTER_KINDS.size()
	t.eq(KINDS_COUNT, 7, "7 character kinds are required")
	var cpad: Array[Rect2] = []
	var c_inside: int = 0
	var c_sigs: Dictionary = {}
	for kind: String in CHARACTER_KINDS:
		t.ok(cm.has(kind), "characters manifest has kind %s" % kind)
		if not cm.has(kind):
			continue
		var carr: Array = cm[kind]
		t.eq(carr.size(), 3, "character kind %s has 3 frames" % kind)
		if carr.size() != 3:
			continue
		for f in 3:
			var ra: Array = carr[f]
			t.eq(ra.size(), 4, "character rect %s/%d has 4 numbers" % [kind, f])
			if ra.size() != 4:
				continue
			var cr := Rect2(float(ra[0]), float(ra[1]), float(ra[2]), float(ra[3]))
			t.eq(cr.size, Vector2(12, 12), "character %s/%d is 12x12" % [kind, f])
			t.eq(Art.character_rect(kind, f), cr, "Art.character_rect(%s,%d) matches manifest" % [kind, f])
			t.ok(Art.character_tex(kind, f) == ctex0, "character_tex(%s,%d) returns the shared atlas instance" % [kind, f])
			var c_fits: bool = cr.position.x >= 1.0 and cr.position.y >= 1.0 and cr.end.x <= float(char_size.x - 1) and cr.end.y <= float(char_size.y - 1)
			t.ok(c_fits, "character %s/%d is inside the atlas with padding" % [kind, f])
			if c_fits:
				c_inside += 1
			cpad.append(cr.grow(1.0))
			var cx: int = int(cr.position.x)
			var cy: int = int(cr.position.y)
			var n_opaque: int = 0
			var n_clear: int = 0
			var n_dark: int = 0
			var n_tilt: int = 0
			var sig: String = ""
			for sy in 12:
				for sx in 12:
					var cc: Color = ca_img.get_pixel(cx + sx, cy + sy)
					sig += "%d,%d,%d,%d;" % [cc.r8, cc.g8, cc.b8, cc.a8]
					if cc.a8 > 240:
						n_opaque += 1
						if cc.r8 < 36 and cc.g8 < 40 and cc.b8 < 52:
							n_dark += 1
					elif cc.a8 < 16:
						n_clear += 1
					var nc: Color = cn_img.get_pixel(cx + sx, cy + sy)
					if absi(nc.r8 - 128) > 2 or absi(nc.g8 - 128) > 2 or nc.b8 < 250:
						n_tilt += 1
			t.ok(n_opaque >= 70, "character %s/%d has a real body (%d opaque px)" % [kind, f, n_opaque])
			t.ok(n_clear >= 8, "character %s/%d has a transparent background (%d clear px)" % [kind, f, n_clear])
			t.ok(n_dark >= 12, "character %s/%d has a dark outline (%d px)" % [kind, f, n_dark])
			t.ok(n_tilt >= 20, "character %s/%d normal map is rounded (%d tilted px)" % [kind, f, n_tilt])
			t.ok(not c_sigs.has(sig), "character %s/%d is visually unique" % [kind, f])
			c_sigs[sig] = true
			# 1 px extruded padding copies the sprite edge pixels (albedo + normal)
			t.eq(ca_img.get_pixel(cx - 1, cy + 5), ca_img.get_pixel(cx, cy + 5), "character albedo padding extrudes %s/%d" % [kind, f])
			t.eq(cn_img.get_pixel(cx - 1, cy + 5), cn_img.get_pixel(cx, cy + 5), "character normal padding extrudes %s/%d" % [kind, f])
	t.eq(c_inside, KINDS_COUNT * 3, "all 21 character frames are inside the atlas with padding")
	var c_overlaps: int = 0
	for i in cpad.size():
		for j in range(i + 1, cpad.size()):
			if cpad[i].intersects(cpad[j]):
				c_overlaps += 1
	t.eq(c_overlaps, 0, "no two character frames overlap, even with padding")
	var cn_bytes: PackedByteArray = cn_img.get_data()
	var cn_opaque: bool = true
	for i in range(3, cn_bytes.size(), 4):
		if cn_bytes[i] != 255:
			cn_opaque = false
			break
	t.ok(cn_opaque, "character normal atlas is fully opaque")
	t.ok(ca_img.detect_alpha() != Image.ALPHA_NONE, "character albedo atlas has transparency")
	# unknown kind falls back to civilian; frames wrap
	for f2 in 3:
		t.eq(Art.character_rect("no_such_kind", f2), Art.character_rect("civilian", f2), "unknown character kind falls back to civilian frame %d" % f2)
		t.ok(Art.character_tex("no_such_kind", f2) == ctex0, "unknown character kind still uses the shared atlas (frame %d)" % f2)
	t.eq(Art.character_rect("player", 3), Art.character_rect("player", 0), "character frame wraps (3 -> 0)")
	t.eq(Art.character_rect("player", -1), Art.character_rect("player", 2), "character frame wraps (-1 -> 2)")

	# ---------------------------------------------------------------- new atlases: import settings (mipmaps on, lossless)
	for imp_name: String in ["interior.png", "interior_n.png", "interior_e.png", "characters.png", "characters_n.png"]:
		var imp_txt: String = FileAccess.get_file_as_string("res://assets/generated/" + imp_name + ".import")
		t.ok(imp_txt.contains("mipmaps/generate=true"), "%s is imported with mipmaps on" % imp_name)
		t.ok(imp_txt.contains("compress/mode=0"), "%s is imported lossless" % imp_name)

	# ---------------------------------------------------------------- paint palette
	t.eq(Art.paint_count(), 8, "paint palette has 8 colours")
	var seen_cols: Array[Color] = []
	for i in 8:
		var pc: Color = Art.paint_color(i)
		t.ok(pc.a >= 0.999, "paint colour %d is opaque" % i)
		t.ok(not seen_cols.has(pc), "paint colour %d is distinct" % i)
		seen_cols.append(pc)
		t.ok(Art.paint_accent(i).a >= 0.999, "paint accent %d is opaque" % i)
	t.eq(Art.paint_color(8), Art.paint_color(0), "paint_color wraps around the palette")
	t.eq(Art.paint_color(-1), Art.paint_color(7), "paint_color wraps for negative indices")
	# player 0 is light white-teal, swarm 5 is dark
	var p0: Color = Art.paint_color(0)
	var p5: Color = Art.paint_color(5)
	t.ok(p0.r > 0.8 and p0.g > 0.85 and p0.b > 0.8, "palette 0 is light white-teal")
	t.ok(p5.r < 0.35 and p5.g < 0.35 and p5.b < 0.35, "palette 5 is near-black")

	# ---------------------------------------------------------------- missing textures never crash
	var miss: Texture2D = Art.tex("definitely_not_a_texture")
	t.ok(miss != null, "missing texture returns the non-null checker fallback")
	t.eq(Vector2i(miss.get_width(), miss.get_height()), Vector2i(8, 8), "checker fallback is 8x8")
	t.ok(not Art.has("definitely_not_a_texture"), "has() is false for a missing texture")
	var no_icon: Texture2D = Art.icon("no_such_icon")
	t.ok(no_icon == miss, "missing icon returns the checker fallback")
	var fb_pt: CanvasTexture = Art.part_tex("no_such_part", 0)
	t.ok(fb_pt != null and fb_pt.diffuse_texture != null, "unknown part returns the fallback plate CanvasTexture")
	t.ok(fb_pt.diffuse_texture != alb_tex, "fallback plate is not the atlas")
	t.eq(Vector2i(fb_pt.diffuse_texture.get_width(), fb_pt.diffuse_texture.get_height()), Vector2i(32, 32), "fallback plate is 32x32")
	t.eq(Art.part_rect("no_such_part", 2), Rect2(0, 0, 32, 32), "unknown part_rect is a 32x32 rect")
	t.ok(Art.part_emissive("no_such_part", 0) == null, "unknown part_emissive returns null")
	t.eq(Art.part_rect("hull", 4), Art.part_rect("hull", 0), "rot wraps (4 -> 0)")
	t.eq(Art.part_rect("hull", -1), Art.part_rect("hull", 3), "negative rot wraps (-1 -> 3)")
	t.ok(Art.part_emissive("hull", 0) == null, "non-glowing part_emissive is null")
	t.ok(Art.part_emissive("thruster_m", 2) != null, "glowing part_emissive is non-null for every rotation")

	# ---------------------------------------------------------------- register / runtime cache
	var probe: ImageTexture = ImageTexture.create_from_image(Image.create_empty(2, 2, false, Image.FORMAT_RGBA8))
	Art.register("test:probe", probe)
	t.ok(Art.has("test:probe"), "register() adds a runtime texture")
	t.ok(Art.tex("test:probe") == probe, "tex() returns the registered texture")

	# ---------------------------------------------------------------- app icon
	var app_tex: Texture2D = load("res://assets/icon.png")
	t.ok(app_tex != null, "assets/icon.png loads")
	if app_tex != null:
		t.eq(Vector2i(app_tex.get_width(), app_tex.get_height()), Vector2i(128, 128), "app icon is 128x128")
		var app_img: Image = app_tex.get_image()
		t.ok(app_img.get_pixel(64, 64).a > 0.9 and app_img.detect_alpha() == Image.ALPHA_NONE, "app icon is fully opaque")

	# ---------------------------------------------------------------- missing interior / character atlases never crash
	var saved_int: CanvasTexture = Art._interior_canvas
	var saved_int_em: CanvasTexture = Art._interior_emissive
	var saved_int_rects: Dictionary = Art._interior_rects.duplicate()
	var saved_int_unk: Rect2 = Art._interior_unknown_rect
	Art._interior_canvas = null
	Art._interior_emissive = null
	Art._interior_rects = {}
	Art._interior_unknown_rect = Art.FALLBACK_INTERIOR_RECT
	var fb_int: CanvasTexture = Art.interior_tex()
	t.ok(fb_int != null and fb_int.diffuse_texture != null and fb_int.diffuse_texture != ia_tex, "missing interior atlas returns a neutral fallback CanvasTexture")
	if fb_int != null and fb_int.diffuse_texture != null:
		t.eq(Vector2i(fb_int.diffuse_texture.get_width(), fb_int.diffuse_texture.get_height()), Vector2i(16, 16), "interior fallback canvas is 16x16")
	t.eq(Art.interior_rect("floor_metal"), Rect2(0, 0, 16, 16), "missing interior atlas: interior_rect returns a neutral 16x16 rect")
	t.ok(Art.interior_emissive("prop_core") == null, "missing interior atlas: interior_emissive returns null")
	Art._interior_canvas = saved_int
	Art._interior_emissive = saved_int_em
	Art._interior_rects = saved_int_rects
	Art._interior_unknown_rect = saved_int_unk

	var saved_char: CanvasTexture = Art._char_canvas
	var saved_char_rects: Dictionary = Art._char_rects.duplicate()
	Art._char_canvas = null
	Art._char_rects = {}
	var fb_char: CanvasTexture = Art.character_tex("player", 0)
	t.ok(fb_char != null and fb_char.diffuse_texture != null and fb_char.diffuse_texture != ca_tex, "missing character atlas returns a neutral fallback CanvasTexture")
	if fb_char != null and fb_char.diffuse_texture != null:
		t.eq(Vector2i(fb_char.diffuse_texture.get_width(), fb_char.diffuse_texture.get_height()), Vector2i(12, 12), "character fallback canvas is 12x12")
	t.eq(Art.character_rect("player", 0), Rect2(0, 0, 12, 12), "missing character atlas: character_rect returns a neutral 12x12 rect")
	Art._char_canvas = saved_char
	Art._char_rects = saved_char_rects
	# restored state still serves the real atlases
	t.ok(Art.interior_tex() == itex and Art.interior_rect("prop_core").size == Vector2(16, 16), "interior atlas state is intact after the fallback probe")
	t.ok(Art.character_tex("vael", 0) == ctex0 and Art.character_rect("swarm", 1).size == Vector2(12, 12), "character atlas state is intact after the fallback probe")

	# ---------------------------------------------------------------- load performance
	t.lt(Art.load_ms, 300.0, "Art startup loading is well under 300 ms (%.1f ms)" % Art.load_ms)
	t.lt(Art.load_ms, 400.0, "Art startup including interior + character atlases stays under 400 ms (%.1f ms)" % Art.load_ms)
	# reload from disk must work and stay fast
	Art.reload()
	t.lt(Art.load_ms, 300.0, "Art.reload() is under 300 ms (%.1f ms)" % Art.load_ms)
	t.ok(Art.has("fx_glow") and Art.has("icon:ferrite_ore") and Art.part_emissive("reactor_l", 0) != null, "reload() restores textures, icons and parts")
	t.eq(Art.tex("fx_glow").get_width(), 64, "reload() restores texture sizes")
	var ia_after: Texture2D = load("res://assets/generated/interior.png")
	var ca_after: Texture2D = load("res://assets/generated/characters.png")
	t.ok(Art.interior_tex() != null and Art.interior_tex().diffuse_texture == ia_after and Art.interior_rect("prop_core").size == Vector2(16, 16), "reload() restores the interior atlas and rects")
	t.ok(Art.character_tex("vael", 0) != null and Art.character_tex("vael", 0).diffuse_texture == ca_after and Art.character_rect("swarm", 1).size == Vector2(12, 12), "reload() restores the character atlas and rects")
	t.ok(Art.interior_emissive("prop_core") != null and Art.interior_emissive("floor_metal") == null, "reload() restores interior emissive flags")
	# register survives nothing across reload; add a harmless probe again for any later suites
	Art.register("test:probe2", probe)
