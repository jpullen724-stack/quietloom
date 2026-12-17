class_name BuilderCanvas
extends Control
## Centre editing canvas of the builder: one _draw() pass for grid, parts and overlays,
## plus mouse input for placing, removing, moving, picking, panning and zooming.

signal selection_changed(uid: int)
signal pick_requested(info: Dictionary)
signal active_changed(def_id: String, rot: int, paint: int)

const MIN_ZOOM := 0.25
const MAX_ZOOM := 4.0
const FIT_MAX_ZOOM := 2.6
const MOD_PIP_COLORS: Array[Color] = [
	Color(1.0, 0.48, 0.42), Color(1.0, 0.72, 0.30), Color(0.98, 0.92, 0.42), Color(0.52, 0.92, 0.50),
	Color(0.36, 0.86, 0.86), Color(0.46, 0.68, 1.0), Color(0.72, 0.56, 1.0), Color(1.0, 0.52, 0.82),
]
const COVERAGE_KEYS: Array[String] = ["thrust_fwd", "thrust_back", "thrust_left", "thrust_right"]
const COVERAGE_ARROW_MIN := 8.0
const COVERAGE_ARROW_MAX := 28.0
const COVERAGE_PANEL_SIZE := Vector2(176.0, 162.0)
const COVERAGE_EDGE_MARGIN := 12.0
const THRUST_ARROW_COLOR := Color(1.0, 0.8, 0.34, 0.98)

# --- pure thrust overlay helpers (shared by drawing and headless tests) ---------------------

## Canvas direction for each thrust axis (local +X is forward/right on screen, +Y is right/down).
static func coverage_axis_dir(key: String) -> Vector2:
	match key:
		"thrust_fwd":
			return Vector2(1.0, 0.0)
		"thrust_back":
			return Vector2(-1.0, 0.0)
		"thrust_left":
			return Vector2(0.0, -1.0)
		_:
			return Vector2(0.0, 1.0)

static func coverage_axis_short(key: String) -> String:
	match key:
		"thrust_fwd":
			return "FWD"
		"thrust_back":
			return "REV"
		"thrust_left":
			return "L"
		_:
			return "R"

## Builds the four-axis compass model from stats: arrow lengths scale with actual thrust relative
## to the strongest axis; axes with zero thrust are flagged missing (drawn as red crosses).
static func thrust_coverage_spec(stats: Dictionary) -> Dictionary:
	var tmax := 0.0
	for key: String in COVERAGE_KEYS:
		tmax = maxf(tmax, maxf(0.0, float(stats.get(key, 0.0))))
	var axes: Array = []
	var missing: Array = []
	for key: String in COVERAGE_KEYS:
		var v := maxf(0.0, float(stats.get(key, 0.0)))
		var has := v > 0.0001
		if not has:
			missing.append(key)
		var frac := 0.0 if tmax <= 0.0001 else clampf(v / tmax, 0.0, 1.0)
		var length := 0.0 if not has else COVERAGE_ARROW_MIN + (COVERAGE_ARROW_MAX - COVERAGE_ARROW_MIN) * frac
		axes.append({
			"key": key,
			"short": coverage_axis_short(key),
			"dir": coverage_axis_dir(key),
			"value": v,
			"frac": frac,
			"length": length,
			"missing": not has,
		})
	return {
		"axes": axes,
		"missing": missing,
		"any_missing": not missing.is_empty(),
		"any_thrust": tmax > 0.0001,
		"max": tmax,
	}

static func coverage_footer_text(spec: Dictionary) -> String:
	var missing: Array = spec.get("missing", [])
	if missing.is_empty():
		return "ALL DIRECTIONS COVERED"
	if not bool(spec.get("any_thrust", false)):
		return "NO THRUST"
	var names: Array[String] = []
	for key_v: Variant in missing:
		names.append(coverage_axis_short(str(key_v)))
	return "NO THRUST: " + " ".join(names)

## Top-right corner rect of the thrust-compass overlay, clamped inside small canvases.
static func coverage_panel_rect(view_size: Vector2) -> Rect2:
	var x := maxf(6.0, view_size.x - COVERAGE_PANEL_SIZE.x - COVERAGE_EDGE_MARGIN)
	var y := maxf(6.0, minf(COVERAGE_EDGE_MARGIN, view_size.y - COVERAGE_PANEL_SIZE.y))
	return Rect2(Vector2(x, y), COVERAGE_PANEL_SIZE)

## Arrow specs for a thruster part: 4 short arrows for omni RCS quads, one arrow along facing for
## directional thrusters. Used for placed parts, placement/move ghosts and mirror previews alike.
static func thruster_arrow_specs(def: Dictionary, rot: int) -> Array:
	var out: Array = []
	var thrust := float(def.get("thrust", 0.0))
	if thrust <= 0.0:
		return out
	if bool(def.get("omni", false)):
		var l_omni := clampf(8.0 + sqrt(thrust) * 0.14, 10.0, 22.0)
		for dir_i in 4:
			out.append({"dir": C.facing(dir_i), "length": l_omni, "width": 1.9})
	else:
		var l_thr := clampf(20.0 + sqrt(thrust) * 0.42, 24.0, 58.0)
		out.append({"dir": C.facing(posmod(rot, 4)), "length": l_thr, "width": 2.5})
	return out

var model: BuilderModel = null
var selected_uid: int = 0
var active_part: String = ""
var ghost_rot: int = 0
var active_paint: int = 0
var view_center: Vector2 = Vector2(16, 16)
var zoom: float = 1.0
var hover_cell: Vector2i = Vector2i.ZERO
var has_hover: bool = false
var error_items: Array = []

var _lmb_down: bool = false
var _rmb_down: bool = false
var _mmb_down: bool = false
var _mmb_panned: bool = false
var _mmb_start: Vector2 = Vector2.ZERO
var _panning: bool = false
var _placing: bool = false
var _erasing: bool = false
var _place_group_open: bool = false
var _erase_group_open: bool = false
var _has_last_place: bool = false
var _last_place_cell: Vector2i = Vector2i.ZERO
var _has_last_erase: bool = false
var _last_erase_cell: Vector2i = Vector2i.ZERO
var _move_uid: int = 0
var _move_orig_cell: Vector2i = Vector2i.ZERO
var _move_orig_rot: int = 0
var _move_rot: int = 0
var _move_grab: Vector2i = Vector2i.ZERO
var _move_target: Vector2i = Vector2i.ZERO
var _moving: bool = false
# Cached merged-hull silhouette (Nimbatus-style ink contour behind the design).
var _sil_tex: ImageTexture = null
var _sil_rect: Rect2 = Rect2()
var _sil_sig: int = 0
var _sil_sig_valid: bool = false
## True while the view should keep re-fitting the design whenever the canvas is resized
## (until the player pans or zooms it manually).
var _auto_fit: bool = true
var _last_hover_drawn: Vector2i = Vector2i(999999, 999999)

var _badge_sb: StyleBoxFlat
var _badge_text_sb: StyleBoxFlat
var _pill_sb: StyleBoxFlat

func _init() -> void:
	focus_mode = Control.FOCUS_CLICK
	mouse_filter = Control.MOUSE_FILTER_STOP
	clip_contents = true
	custom_minimum_size = Vector2(420, 300)
	_badge_sb = BuilderTheme.box(Color(0.03, 0.05, 0.08, 0.92), BuilderTheme.ACCENT, 1, 4, 0, 0)
	_badge_text_sb = BuilderTheme.box(Color(0.03, 0.05, 0.08, 0.88), Color(1, 1, 1, 0.25), 1, 3, 0, 0)
	_pill_sb = BuilderTheme.box(Color(0.03, 0.05, 0.08, 0.88), BuilderTheme.ACCENT, 1, 4, 8, 3)
	mouse_exited.connect(_on_mouse_exited)

func _notification(what: int) -> void:
	if what == NOTIFICATION_RESIZED:
		if model != null and _auto_fit and size.x > 20.0 and size.y > 20.0:
			fit()
		queue_redraw()

func set_model(m: BuilderModel) -> void:
	if model != null and model.changed.is_connected(_on_model_changed):
		model.changed.disconnect(_on_model_changed)
	model = m
	selected_uid = 0
	_auto_fit = true
	if model != null:
		model.changed.connect(_on_model_changed)
		if size.x > 20.0 and size.y > 20.0:
			fit()
	queue_redraw()

func _on_model_changed() -> void:
	if selected_uid != 0 and (model == null or not model.design.parts.has(selected_uid)):
		selected_uid = 0
		selection_changed.emit(0)
	queue_redraw()

# --- view transform --------------------------------------------------------------------------

func world_to_screen(p: Vector2) -> Vector2:
	return size * 0.5 + (p - view_center) * zoom

func screen_to_world(p: Vector2) -> Vector2:
	if zoom <= 0.0001:
		return view_center
	return view_center + (p - size * 0.5) / zoom

func screen_to_cell(p: Vector2) -> Vector2i:
	var w := screen_to_world(p)
	return Vector2i(int(floor(w.x / float(C.PART))), int(floor(w.y / float(C.PART))))

func cell_to_screen_rect(cell: Vector2i, cell_size: Vector2i) -> Rect2:
	var part_px := float(C.PART)
	var world_rect := Rect2(float(cell.x) * part_px, float(cell.y) * part_px, float(cell_size.x) * part_px, float(cell_size.y) * part_px)
	return Rect2(world_to_screen(world_rect.position), world_rect.size * zoom)

func fit() -> void:
	if model == null or size.x < 4.0 or size.y < 4.0:
		return
	var b: Rect2i = model.view_bounds()
	var part_px := float(C.PART)
	var world_rect := Rect2(float(b.position.x) * part_px, float(b.position.y) * part_px, float(b.size.x) * part_px, float(b.size.y) * part_px)
	var margin := 64.0
	var avail := Vector2(maxf(size.x - margin * 2.0, 32.0), maxf(size.y - margin * 2.0, 32.0))
	var z := minf(avail.x / maxf(world_rect.size.x, 1.0), avail.y / maxf(world_rect.size.y, 1.0))
	zoom = clampf(z, MIN_ZOOM, FIT_MAX_ZOOM)
	view_center = world_rect.position + world_rect.size * 0.5
	_auto_fit = true
	queue_redraw()

func center_on_cell(cell: Vector2i) -> void:
	_auto_fit = false
	view_center = (Vector2(cell) + Vector2(0.5, 0.5)) * float(C.PART)
	queue_redraw()

func pan_screen(delta_px: Vector2) -> void:
	if zoom <= 0.0001:
		return
	_auto_fit = false
	view_center -= delta_px / zoom
	queue_redraw()

func zoom_at(pos: Vector2, factor: float) -> void:
	var before := screen_to_world(pos)
	var new_zoom := clampf(zoom * factor, MIN_ZOOM, MAX_ZOOM)
	if is_equal_approx(new_zoom, zoom):
		return
	_auto_fit = false
	zoom = new_zoom
	view_center = before - (pos - size * 0.5) / zoom
	if has_hover:
		hover_cell = screen_to_cell(pos)
	queue_redraw()

# --- state setters ---------------------------------------------------------------------------

## Arrow specs the placement ghost currently previews (empty unless hovering a thruster part).
func ghost_arrow_specs() -> Array:
	if active_part == "" or not DB.parts.has(active_part) or not has_hover or _moving:
		return []
	return thruster_arrow_specs(DB.parts.get(active_part, {}), ghost_rot)

func set_active_part(def_id: String, rot: int = 0, paint: int = -1) -> void:
	active_part = def_id
	ghost_rot = posmod(rot, 4)
	if paint >= 0:
		active_paint = paint
	queue_redraw()

func clear_active() -> void:
	active_part = ""
	queue_redraw()

func rotate_ghost() -> void:
	ghost_rot = (ghost_rot + 1) & 3
	queue_redraw()

func rotate_hovered() -> bool:
	if model == null or not has_hover:
		return false
	return model.rotate_at(hover_cell)

func pick_hovered() -> bool:
	if model == null or not has_hover:
		return false
	var info: Dictionary = model.pick_at(hover_cell)
	if info.is_empty():
		return false
	active_part = str(info.get("def", ""))
	ghost_rot = posmod(int(info.get("rot", 0)), 4)
	active_paint = int(info.get("paint", 0))
	pick_requested.emit(info)
	active_changed.emit(active_part, ghost_rot, active_paint)
	queue_redraw()
	return true

func remove_selected() -> bool:
	if model == null or selected_uid == 0:
		return false
	if not model.design.parts.has(selected_uid):
		_set_selected(0)
		return false
	var cell: Vector2i = (model.design.parts[selected_uid] as Dictionary).get("cell", Vector2i.ZERO)
	var ok := model.remove_at(cell)
	if ok:
		_set_selected(0)
	return ok

func set_selected(uid: int) -> void:
	_set_selected(uid)

func _set_selected(uid: int) -> void:
	if selected_uid == uid:
		return
	selected_uid = uid
	selection_changed.emit(uid)
	queue_redraw()

func get_hover_uid() -> int:
	if model == null or not has_hover:
		return 0
	return model.design.part_at(hover_cell)

func set_error_items(items: Array) -> void:
	error_items = items
	queue_redraw()

func is_stroke_active() -> bool:
	return _place_group_open or _erase_group_open

# --- input -----------------------------------------------------------------------------------

func _on_mouse_exited() -> void:
	if _panning or _lmb_down:
		return
	if has_hover:
		has_hover = false
		queue_redraw()

func _gui_input(event: InputEvent) -> void:
	if model == null:
		return
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		has_hover = true
		_last_hover_drawn = hover_cell
		hover_cell = screen_to_cell(mb.position)
		if mb.button_index == MOUSE_BUTTON_MIDDLE:
			if mb.pressed:
				_mmb_down = true
				_mmb_panned = false
				_mmb_start = mb.position
				_panning = false
				grab_focus()
			else:
				var was_panned := _mmb_panned
				_mmb_down = false
				_mmb_panned = false
				_panning = false
				if not was_panned:
					# A middle click without dragging picks the part under the cursor.
					hover_cell = screen_to_cell(mb.position)
					pick_hovered()
			accept_event()
		elif mb.button_index == MOUSE_BUTTON_WHEEL_UP and mb.pressed:
			zoom_at(mb.position, 1.15)
			accept_event()
		elif mb.button_index == MOUSE_BUTTON_WHEEL_DOWN and mb.pressed:
			zoom_at(mb.position, 1.0 / 1.15)
			accept_event()
		elif mb.button_index == MOUSE_BUTTON_LEFT:
			if mb.pressed:
				_on_lmb_down(mb.position)
			else:
				_on_lmb_up(mb.position)
			accept_event()
		elif mb.button_index == MOUSE_BUTTON_RIGHT:
			if mb.pressed:
				_on_rmb_down(mb.position)
			else:
				_on_rmb_up(mb.position)
			accept_event()
	elif event is InputEventMouseMotion:
		var mm := event as InputEventMouseMotion
		has_hover = true
		if _mmb_down:
			if not _mmb_panned and mm.position.distance_to(_mmb_start) > 4.0:
				_mmb_panned = true
				_panning = true
			if _mmb_panned:
				_auto_fit = false
				view_center -= mm.relative / zoom
				_last_mouse = mm.position
				hover_cell = screen_to_cell(mm.position)
				queue_redraw()
			accept_event()
			return
		if _panning:
			view_center -= mm.relative / zoom
			_last_mouse = mm.position
			queue_redraw()
			accept_event()
			return
		var prev_cell := hover_cell
		_last_mouse = mm.position
		hover_cell = screen_to_cell(mm.position)
		var changed_view := false
		if hover_cell != prev_cell:
			changed_view = true
		if _placing and _lmb_down:
			if not _has_last_place or hover_cell != _last_place_cell:
				_try_place(hover_cell)
		elif _erasing and _rmb_down:
			if not _has_last_erase or hover_cell != _last_erase_cell:
				_try_erase(hover_cell)
		elif _lmb_down and _move_uid != 0:
			var delta := hover_cell - _move_grab
			var target: Vector2i = _move_orig_cell + delta
			var was_moving := _moving
			_moving = target != _move_orig_cell or _move_rot != _move_orig_rot
			_move_target = target
			if _moving != was_moving or _moving:
				changed_view = true
		if changed_view or hover_cell != _last_hover_drawn:
			_last_hover_drawn = hover_cell
			queue_redraw()
		accept_event()

var _last_mouse: Vector2 = Vector2.ZERO

func _on_lmb_down(pos: Vector2) -> void:
	grab_focus()
	has_hover = true
	hover_cell = screen_to_cell(pos)
	_last_hover_drawn = hover_cell
	_lmb_down = true
	if active_part != "" and DB.parts.has(active_part):
		if not _place_group_open:
			model.begin_group()
			_place_group_open = true
		_placing = true
		_has_last_place = false
		_try_place(hover_cell)
		queue_redraw()
		return
	var uid := model.design.part_at(hover_cell)
	if uid != 0:
		if uid != selected_uid:
			_set_selected(uid)
		var p: Dictionary = model.design.parts[uid]
		_move_uid = uid
		_move_orig_cell = p.get("cell", Vector2i.ZERO)
		_move_orig_rot = posmod(int(p.get("rot", 0)), 4)
		_move_rot = _move_orig_rot
		_move_grab = hover_cell
		_move_target = _move_orig_cell
		_moving = false
	else:
		if selected_uid != 0:
			_set_selected(0)
	queue_redraw()

func _on_lmb_up(pos: Vector2) -> void:
	_lmb_down = false
	has_hover = true
	hover_cell = screen_to_cell(pos)
	if _moving and _move_uid != 0:
		var uid := _move_uid
		model.move(uid, _move_target, _move_rot)
	_moving = false
	_move_uid = 0
	_placing = false
	if _place_group_open:
		_place_group_open = false
		model.end_group()
	queue_redraw()

func _on_rmb_down(pos: Vector2) -> void:
	has_hover = true
	hover_cell = screen_to_cell(pos)
	_rmb_down = true
	if not _erase_group_open:
		model.begin_group()
		_erase_group_open = true
	_erasing = true
	_has_last_erase = false
	_try_erase(hover_cell)
	queue_redraw()

func _on_rmb_up(pos: Vector2) -> void:
	_rmb_down = false
	_erasing = false
	has_hover = true
	hover_cell = screen_to_cell(pos)
	if _erase_group_open:
		_erase_group_open = false
		model.end_group()
	queue_redraw()

func _try_place(cell: Vector2i) -> void:
	_has_last_place = true
	_last_place_cell = cell
	if active_part == "" or not DB.parts.has(active_part):
		return
	if not model.can_place(active_part, cell, ghost_rot):
		return
	model.place(active_part, cell, ghost_rot, active_paint)

func _try_erase(cell: Vector2i) -> void:
	_has_last_erase = true
	_last_erase_cell = cell
	model.remove_at(cell)

# --- drawing ---------------------------------------------------------------------------------

func _draw() -> void:
	if model == null:
		return
	var d: ShipDesign = model.design
	var font: Font = get_theme_default_font()
	var view_rect := Rect2(Vector2.ZERO, size)
	# Nimbatus-blueprint canvas: deep teal drafting field with brighter cyan grid lines.
	draw_rect(view_rect, Color(0.068, 0.155, 0.195, 0.99))
	_draw_grid()
	_draw_ship_silhouette(d)
	var part_px := float(C.PART)
	var cull := Rect2(-96.0, -96.0, size.x + 192.0, size.y + 192.0)
	var parts: Dictionary = d.parts

	# Pass 1: part sprites.
	for uid_v: Variant in parts:
		var uid := int(uid_v)
		var p: Dictionary = parts[uid_v]
		var def_id := str(p.get("def", ""))
		if not DB.parts.has(def_id):
			continue
		var rot := posmod(int(p.get("rot", 0)), 4)
		var cell: Vector2i = p.get("cell", Vector2i.ZERO)
		var sz: Vector2i = DB.part_size(def_id, rot)
		var dest := cell_to_screen_rect(cell, sz)
		if not cull.intersects(dest):
			continue
		var tex: Texture2D = Art.part_tex(def_id, rot)
		if tex == null:
			continue
		var src: Rect2 = Art.part_rect(def_id, rot)
		var tint := Color.WHITE
		var paint_i := int(p.get("paint", 0))
		if paint_i > 0:
			tint = BuilderTheme.paint_color(paint_i)
		if _moving and uid == _move_uid:
			tint.a = 0.35
		draw_texture_rect_region(tex, dest, src, tint)

	# Pass 2: overlays on top of every sprite.
	var badge_scale := clampf(zoom, 0.55, 1.25)
	var badge_font := maxi(9, int(round(12.0 * badge_scale)))
	var pip_size := maxf(3.0, 5.0 * badge_scale)
	var dot_r := maxf(2.5, 4.5 * badge_scale)
	for uid_v: Variant in parts:
		var uid2 := int(uid_v)
		var p2: Dictionary = parts[uid_v]
		var def_id2 := str(p2.get("def", ""))
		if not DB.parts.has(def_id2):
			continue
		var def2: Dictionary = DB.parts[def_id2]
		var rot2 := posmod(int(p2.get("rot", 0)), 4)
		var cell2: Vector2i = p2.get("cell", Vector2i.ZERO)
		var sz2: Vector2i = DB.part_size(def_id2, rot2)
		var dest2 := cell_to_screen_rect(cell2, sz2)
		if not cull.intersects(dest2):
			continue
		var center := dest2.position + dest2.size * 0.5
		# Thrust arrows (4-way for omni RCS, single facing arrow for directional thrusters).
		_draw_part_thrust_arrows(center, def2, rot2, 1.0)
		# Key badge.
		var key := str(p2.get("key", ""))
		if key != "":
			var lbl := Keys.label(key)
			var fs := badge_font
			var tw := font.get_string_size(lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x
			var bw := maxf(16.0 * badge_scale, tw + 8.0)
			var bh := float(fs + 6)
			var brect := Rect2(dest2.position + Vector2(3.0, 3.0), Vector2(bw, bh))
			draw_style_box(_badge_sb, brect)
			draw_string(font, Vector2(brect.position.x + (bw - tw) * 0.5, brect.position.y + bh - 4.0), lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, Color(0.95, 1.0, 1.0))
		# Gating channel dot.
		var ch := str(p2.get("channel", ""))
		if ch != "":
			var dpos := dest2.position + Vector2(dest2.size.x - 3.0 - dot_r, 3.0 + dot_r)
			draw_circle(dpos, dot_r + 1.5, Color(0.02, 0.03, 0.05, 0.92))
			draw_circle(dpos, dot_r, BuilderTheme.channel_color(ch))
		# Mod pips.
		var mods_v: Variant = p2.get("mods", [])
		if mods_v is Array and not (mods_v as Array).is_empty():
			var px := dest2.position.x + 3.0
			var py := dest2.end.y - 3.0 - pip_size
			var drawn := 0
			var mods_arr: Array = mods_v
			for mi in mods_arr.size():
				var m_v: Variant = mods_arr[mi]
				if not (m_v is Dictionary):
					continue
				var n := int((m_v as Dictionary).get("n", 1))
				var mcol: Color = MOD_PIP_COLORS[mi % MOD_PIP_COLORS.size()]
				for _k in n:
					if drawn >= 8 or px + pip_size > dest2.end.x - 2.0:
						break
					draw_rect(Rect2(px, py, pip_size, pip_size), Color(0.02, 0.03, 0.05, 0.9))
					draw_rect(Rect2(px + 1.0, py + 1.0, pip_size - 2.0, pip_size - 2.0), mcol)
					px += pip_size + 1.5
					drawn += 1
				if drawn >= 8:
					break

	# Validation error highlights.
	for item_v: Variant in error_items:
		if not (item_v is Dictionary):
			continue
		var it: Dictionary = item_v
		if str(it.get("severity", "")) != "error":
			continue
		var iuid := int(it.get("uid", 0))
		if iuid == 0 or not d.parts.has(iuid):
			continue
		var ip: Dictionary = d.parts[iuid]
		var idef := str(ip.get("def", ""))
		if not DB.parts.has(idef):
			continue
		var irot := posmod(int(ip.get("rot", 0)), 4)
		var idest := cell_to_screen_rect(ip.get("cell", Vector2i.ZERO), DB.part_size(idef, irot))
		if cull.intersects(idest):
			draw_rect(idest.grow(1.5), Color(BuilderTheme.RED, 0.95), false, 2.5)

	# Logic links from the selected logic node.
	if selected_uid != 0 and parts.has(selected_uid):
		_draw_logic_links(font, selected_uid, badge_scale)

	# Selection outline.
	if selected_uid != 0 and parts.has(selected_uid):
		var sp: Dictionary = parts[selected_uid]
		var sdef := str(sp.get("def", ""))
		if DB.parts.has(sdef):
			var srot := posmod(int(sp.get("rot", 0)), 4)
			var sdest := cell_to_screen_rect(sp.get("cell", Vector2i.ZERO), DB.part_size(sdef, srot))
			if cull.intersects(sdest):
				draw_rect(sdest, Color(BuilderTheme.ACCENT, 0.10))
				draw_rect(sdest.grow(4.0), Color(BuilderTheme.ACCENT, 0.28), false, 5.0)
				draw_rect(sdest.grow(1.5), Color(0.62, 1.0, 0.94), false, 2.2)
				# Bright corner brackets make the selection readable over busy part art.
				var sb_rect := sdest.grow(5.0)
				var arm := clampf(minf(sb_rect.size.x, sb_rect.size.y) * 0.26, 7.0, 18.0)
				var sel_col := Color(0.72, 1.0, 0.96)
				var tl := sb_rect.position
				var tr := Vector2(sb_rect.end.x, sb_rect.position.y)
				var bl := Vector2(sb_rect.position.x, sb_rect.end.y)
				var br := sb_rect.end
				draw_line(tl, tl + Vector2(arm, 0), sel_col, 3.0)
				draw_line(tl, tl + Vector2(0, arm), sel_col, 3.0)
				draw_line(tr, tr + Vector2(-arm, 0), sel_col, 3.0)
				draw_line(tr, tr + Vector2(0, arm), sel_col, 3.0)
				draw_line(bl, bl + Vector2(arm, 0), sel_col, 3.0)
				draw_line(bl, bl + Vector2(0, -arm), sel_col, 3.0)
				draw_line(br, br + Vector2(-arm, 0), sel_col, 3.0)
				draw_line(br, br + Vector2(0, -arm), sel_col, 3.0)

	# Hover highlight in select mode.
	if has_hover and active_part == "" and not _panning:
		var huid := d.part_at(hover_cell)
		if huid != 0 and huid != selected_uid:
			var hp: Dictionary = parts[huid]
			var hdef := str(hp.get("def", ""))
			if DB.parts.has(hdef):
				var hrot := posmod(int(hp.get("rot", 0)), 4)
				var hdest := cell_to_screen_rect(hp.get("cell", Vector2i.ZERO), DB.part_size(hdef, hrot))
				draw_rect(hdest.grow(1.0), Color(1, 1, 1, 0.35), false, 1.5)

	# Centre-of-mass marker.
	_draw_com_marker(font, d)

	# Mirror axis.
	if model.mirror_enabled:
		var axis_world_x := model.mirror_axis_x() * part_px
		var sx := world_to_screen(Vector2(axis_world_x, 0.0)).x
		if sx > -8.0 and sx < size.x + 8.0:
			var y := 0.0
			while y < size.y:
				draw_line(Vector2(sx, y), Vector2(sx, minf(y + 9.0, size.y)), Color(BuilderTheme.ACCENT, 0.8), 2.0)
				y += 16.0
			var mlbl := "MIRROR AXIS"
			var mw := font.get_string_size(mlbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11).x
			var lx := clampf(sx - mw * 0.5, 6.0, size.x - mw - 6.0)
			draw_rect(Rect2(lx - 6.0, 6.0, mw + 12.0, 20.0), Color(0.03, 0.05, 0.08, 0.85))
			draw_string(font, Vector2(lx, 21.0), mlbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color(BuilderTheme.ACCENT, 0.95))

	# Ghost of the part being placed.
	if active_part != "" and has_hover and DB.parts.has(active_part) and not _moving:
		_draw_place_ghost(active_part, hover_cell, ghost_rot)

	# Ghost of the part being moved.
	if _moving and _move_uid != 0 and d.parts.has(_move_uid):
		var mp: Dictionary = d.parts[_move_uid]
		var mdef := str(mp.get("def", ""))
		if DB.parts.has(mdef):
			var ok_move := model.can_move(_move_uid, _move_target, _move_rot)
			var msz: Vector2i = DB.part_size(mdef, _move_rot)
			var mdest := cell_to_screen_rect(_move_target, msz)
			var mtex: Texture2D = Art.part_tex(mdef, _move_rot)
			if mtex != null:
				var mtint := Color(0.45, 1.0, 0.62, 0.72) if ok_move else Color(1.0, 0.32, 0.32, 0.72)
				draw_texture_rect_region(mtex, mdest, Art.part_rect(mdef, _move_rot), mtint)
			draw_rect(mdest.grow(1.0), BuilderTheme.GREEN if ok_move else BuilderTheme.RED, false, 2.0)
			_draw_part_thrust_arrows(mdest.get_center(), DB.parts.get(mdef, {}), _move_rot, 0.9)

	# Four-axis thrust compass (top-right, live from current design stats).
	_draw_thrust_coverage(font, d)

func _design_sig(d: ShipDesign) -> int:
	var acc: int = 17
	for uid_v: Variant in d.parts:
		var p: Dictionary = d.parts[uid_v]
		var cell: Vector2i = p.get("cell", Vector2i.ZERO)
		acc = (acc * 31 + int(uid_v) * 7 + str(p.get("def", "")).hash() + cell.x * 131 + cell.y * 977 + int(p.get("rot", 0)) * 13) & 0x3fffffff
	return acc

## Draws the merged ink silhouette behind the placed parts so the blueprint reads as one chunky
## object (shared ShipSilhouette mask with the flying vessel). Rebuilt only when parts change.
func _draw_ship_silhouette(d: ShipDesign) -> void:
	var sig := _design_sig(d)
	if not _sil_sig_valid or sig != _sil_sig:
		_sil_sig = sig
		_sil_sig_valid = true
		var built: Dictionary = ShipSilhouette.build(d)
		_sil_tex = null
		_sil_rect = Rect2()
		if not built.is_empty():
			var tv: Variant = built.get("tex", null)
			if tv is ImageTexture:
				_sil_tex = tv as ImageTexture
			var rv: Variant = built.get("rect", Rect2())
			if rv is Rect2:
				_sil_rect = rv as Rect2
	if _sil_tex == null:
		return
	var dest := Rect2(world_to_screen(_sil_rect.position), _sil_rect.size * zoom)
	if not dest.grow(32.0).intersects(Rect2(Vector2.ZERO, size)):
		return
	var o := Vector2(4.0, 6.0) * zoom
	draw_texture_rect(_sil_tex, Rect2(dest.position + o, dest.size), false, Color(0.0, 0.02, 0.03, 0.32))
	draw_texture_rect(_sil_tex, dest, false, Color(0.012, 0.026, 0.038, 0.98))

func _draw_grid() -> void:
	var part_px := float(C.PART)
	var step_px := part_px * zoom
	if step_px < 2.0:
		return
	var w0 := screen_to_world(Vector2.ZERO)
	var w1 := screen_to_world(size)
	var x0 := int(floor(w0.x / part_px))
	var x1 := int(floor(w1.x / part_px))
	var y0 := int(floor(w0.y / part_px))
	var y1 := int(floor(w1.y / part_px))
	var minor_col := Color(0.20, 0.42, 0.50, 0.55)
	var major_col := Color(0.30, 0.58, 0.66, 0.82)
	var axis_col := Color(0.46, 0.86, 0.86, 0.90)
	var minor_w := 1.0
	# Guard against absurd line counts (should never happen with zoom >= 0.25).
	if float(x1 - x0) > 4000.0:
		x1 = x0 + 4000
	if float(y1 - y0) > 4000.0:
		y1 = y0 + 4000
	var draw_minor := step_px >= 9.0
	# Vertical lines.
	for cx in range(x0, x1 + 1):
		var sx := world_to_screen(Vector2(float(cx) * part_px, 0.0)).x
		if sx < -2.0 or sx > size.x + 2.0:
			continue
		if cx == 0:
			draw_line(Vector2(sx, 0.0), Vector2(sx, size.y), axis_col, 1.5)
		elif cx % 4 == 0:
			draw_line(Vector2(sx, 0.0), Vector2(sx, size.y), major_col, minor_w)
		elif draw_minor:
			draw_line(Vector2(sx, 0.0), Vector2(sx, size.y), minor_col, minor_w)
	for cy in range(y0, y1 + 1):
		var sy := world_to_screen(Vector2(0.0, float(cy) * part_px)).y
		if sy < -2.0 or sy > size.y + 2.0:
			continue
		if cy == 0:
			draw_line(Vector2(0.0, sy), Vector2(size.x, sy), axis_col, 1.5)
		elif cy % 4 == 0:
			draw_line(Vector2(0.0, sy), Vector2(size.x, sy), major_col, minor_w)
		elif draw_minor:
			draw_line(Vector2(0.0, sy), Vector2(size.x, sy), minor_col, minor_w)

func _draw_arrow(from: Vector2, dir: Vector2, length_px: float, col: Color, width: float, alpha: float = 1.0) -> void:
	var to := from + dir * length_px
	var left := dir.rotated(2.55) * (length_px * 0.36)
	var right := dir.rotated(-2.55) * (length_px * 0.36)
	# Dark halo first so the arrow stays readable over bright or orange part sprites.
	var halo := Color(0.02, 0.03, 0.05, 0.78 * alpha)
	var c := Color(col.r, col.g, col.b, col.a * alpha)
	draw_line(from, to, halo, width + 2.6)
	draw_line(to, to + left, halo, width + 2.6)
	draw_line(to, to + right, halo, width + 2.6)
	draw_line(from, to, c, width)
	draw_line(to, to + left, c, width)
	draw_line(to, to + right, c, width)

func _draw_part_thrust_arrows(center: Vector2, def: Dictionary, rot: int, alpha: float = 1.0) -> void:
	for spec_v: Variant in thruster_arrow_specs(def, rot):
		var spec: Dictionary = spec_v
		_draw_arrow(center, spec.get("dir", Vector2.RIGHT), float(spec.get("length", 0.0)), THRUST_ARROW_COLOR, float(spec.get("width", 2.5)), alpha)

func _draw_centered_text(font: Font, center_pos: Vector2, text: String, fs: int, col: Color) -> void:
	var tw := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x
	draw_string(font, Vector2(center_pos.x - tw * 0.5, center_pos.y + float(fs) * 0.36), text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, col)

func _draw_missing_cross(pos: Vector2, r: float) -> void:
	var halo := Color(0.02, 0.03, 0.05, 0.88)
	draw_line(pos + Vector2(-r, -r), pos + Vector2(r, r), halo, 4.4)
	draw_line(pos + Vector2(-r, r), pos + Vector2(r, -r), halo, 4.4)
	draw_line(pos + Vector2(-r, -r), pos + Vector2(r, r), BuilderTheme.RED, 2.4)
	draw_line(pos + Vector2(-r, r), pos + Vector2(r, -r), BuilderTheme.RED, 2.4)

## Low-clutter four-axis thrust compass in the top-right corner: bright arrows sized to actual
## fwd/rev/left/right authority, red crosses + footer text for uncovered directions.
func _draw_thrust_coverage(font: Font, d: ShipDesign) -> void:
	if font == null:
		return
	var spec := thrust_coverage_spec(d.compute_stats())
	var rect := coverage_panel_rect(size)
	var sb := BuilderTheme.box(Color(0.03, 0.05, 0.08, 0.90), Color(BuilderTheme.ACCENT, 0.65), 1, 5, 0, 0)
	draw_style_box(sb, rect)
	_draw_centered_text(font, Vector2(rect.position.x + rect.size.x * 0.5, rect.position.y + 16.0), "THRUST COVERAGE", 10, BuilderTheme.ACCENT)
	var center := rect.position + Vector2(rect.size.x * 0.5, 76.0)
	var label_dist := 43.0
	for ax_v: Variant in spec.get("axes", []):
		if not (ax_v is Dictionary):
			continue
		var ax: Dictionary = ax_v
		var dir: Vector2 = ax.get("dir", Vector2.RIGHT)
		var key := str(ax.get("key", ""))
		var short_lbl := str(ax.get("short", ""))
		var label_pos := center + dir * label_dist
		if bool(ax.get("missing", true)):
			_draw_missing_cross(center + dir * 17.0, 5.5)
			_draw_centered_text(font, label_pos, short_lbl, 9, BuilderTheme.RED)
		else:
			var length := float(ax.get("length", 0.0))
			_draw_arrow(center + dir * 4.0, dir, length, THRUST_ARROW_COLOR, 2.6)
			_draw_centered_text(font, label_pos, short_lbl, 9, BuilderTheme.TEXT_DIM)
	var footer := coverage_footer_text(spec)
	var fcol := BuilderTheme.GREEN if not bool(spec.get("any_missing", true)) else BuilderTheme.RED
	_draw_centered_text(font, Vector2(rect.position.x + rect.size.x * 0.5, rect.end.y - 10.0), footer, 10, fcol)

func _part_center_screen(uid: int, p: Dictionary) -> Vector2:
	var def_id := str(p.get("def", ""))
	if not DB.parts.has(def_id):
		return Vector2.ZERO
	var rot := posmod(int(p.get("rot", 0)), 4)
	var sz: Vector2i = DB.part_size(def_id, rot)
	var r := cell_to_screen_rect(p.get("cell", Vector2i.ZERO), sz)
	return r.position + r.size * 0.5

func _draw_logic_links(font: Font, sel_uid: int, badge_scale: float) -> void:
	var parts: Dictionary = model.design.parts
	var sp: Dictionary = parts[sel_uid]
	var sdef: Dictionary = DB.parts.get(str(sp.get("def", "")), {})
	var logic_type := str(sdef.get("logic", ""))
	if logic_type == "":
		return
	var cfg: Dictionary = sp.get("custom", {}) if sp.get("custom", {}) is Dictionary else {}
	var out_ch := str(cfg.get("channel", ""))
	var from := _part_center_screen(sel_uid, sp)
	var fs := maxi(10, int(round(12.0 * badge_scale)))
	if out_ch != "":
		var col := BuilderTheme.channel_color(out_ch)
		for uid_v: Variant in parts:
			var uid := int(uid_v)
			if uid == sel_uid:
				continue
			var p: Dictionary = parts[uid_v]
			if str(p.get("channel", "")) != out_ch:
				continue
			var to := _part_center_screen(uid, p)
			draw_line(from, to, Color(col, 0.18), 6.0)
			draw_line(from, to, Color(col, 0.9), 2.0)
			draw_circle(to, 5.0, Color(0.02, 0.03, 0.05, 0.9))
			draw_circle(to, 3.5, col)
		# Label near the logic node.
		var text := "%s ▸ %s" % [logic_type, out_ch]
		var tw := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x
		var lrect := Rect2(from + Vector2(10.0, -22.0), Vector2(tw + 12.0, fs + 8.0))
		draw_style_box(_badge_text_sb, lrect)
		draw_string(font, Vector2(lrect.position.x + 6.0, lrect.position.y + fs + 1.0), text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, col.lightened(0.25))
	# Gate inputs: dashed links from the parts that produce the input channels.
	if logic_type == "gate":
		var inputs: Array[String] = []
		var ia := str(cfg.get("in_a", ""))
		var ib := str(cfg.get("in_b", ""))
		if ia != "":
			inputs.append(ia)
		if ib != "" and ib != ia:
			inputs.append(ib)
		for ch_in: String in inputs:
			var icol := BuilderTheme.channel_color(ch_in)
			for uid_v: Variant in parts:
				var uid2 := int(uid_v)
				if uid2 == sel_uid:
					continue
				var p2: Dictionary = parts[uid_v]
				var c2: Variant = p2.get("custom", {})
				if not (c2 is Dictionary):
					continue
				if str((c2 as Dictionary).get("channel", "")) != ch_in:
					continue
				var from2 := _part_center_screen(uid2, p2)
				var dist := from.distance_to(from2)
				var steps := maxi(1, int(dist / 14.0))
				for s in steps:
					if s % 2 == 0:
						var a := from2.lerp(from, float(s) / float(steps))
						var b := from2.lerp(from, float(s + 1) / float(steps))
						draw_line(a, b, Color(icol, 0.7), 1.6)

func _draw_com_marker(font: Font, d: ShipDesign) -> void:
	if d.parts.is_empty():
		return
	var s: Dictionary = model.stats()
	if int(s.get("part_count", 0)) <= 0:
		return
	var com_v: Variant = s.get("com", Vector2.ZERO)
	if not (com_v is Vector2):
		return
	var sp := world_to_screen(com_v as Vector2)
	if sp.x < -20.0 or sp.y < -20.0 or sp.x > size.x + 20.0 or sp.y > size.y + 20.0:
		return
	var col := Color(1.0, 0.82, 0.32, 0.95)
	draw_arc(sp, 9.0, 0.0, TAU, 20, Color(0.02, 0.03, 0.05, 0.85), 4.0)
	draw_arc(sp, 9.0, 0.0, TAU, 20, col, 1.8)
	draw_line(sp + Vector2(-13, 0), sp + Vector2(-4, 0), col, 1.8)
	draw_line(sp + Vector2(4, 0), sp + Vector2(13, 0), col, 1.8)
	draw_line(sp + Vector2(0, -13), sp + Vector2(0, -4), col, 1.8)
	draw_line(sp + Vector2(0, 4), sp + Vector2(0, 13), col, 1.8)
	draw_circle(sp, 2.2, col)
	var lbl := "COM"
	var tw := font.get_string_size(lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 10).x
	var lrect := Rect2(sp.x - tw * 0.5 - 4.0, sp.y + 15.0, tw + 8.0, 15.0)
	draw_style_box(_badge_text_sb, lrect)
	draw_string(font, Vector2(sp.x - tw * 0.5, sp.y + 26.0), lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Color(col, 0.98))

func _draw_place_ghost(def_id: String, cell: Vector2i, rot: int) -> void:
	var tex: Texture2D = Art.part_tex(def_id, rot)
	if tex == null:
		return
	var src: Rect2 = Art.part_rect(def_id, rot)
	var sz: Vector2i = DB.part_size(def_id, rot)
	var primary_cells: Array[Vector2i] = model.design.footprint(def_id, cell, rot)
	var valid := model.can_place(def_id, cell, rot)
	var dest := cell_to_screen_rect(cell, sz)
	var tint := Color(0.45, 1.0, 0.62, 0.72) if valid else Color(1.0, 0.3, 0.3, 0.72)
	draw_texture_rect_region(tex, dest, src, tint)
	draw_rect(dest.grow(1.0), Color(0.45, 1.0, 0.62, 0.95) if valid else Color(1.0, 0.32, 0.32, 0.95), false, 2.0)
	if model.mirror_enabled:
		var mp: Dictionary = model.mirror_preview(def_id, cell, rot)
		if not bool(mp.get("same", true)):
			var mcell: Vector2i = mp.get("cell", cell)
			var mrot: int = int(mp.get("rot", rot))
			var msz: Vector2i = DB.part_size(def_id, mrot)
			var mcells: Array[Vector2i] = model.design.footprint(def_id, mcell, mrot)
			var mvalid := not mcells.is_empty()
			if mvalid:
				for c: Vector2i in mcells:
					if primary_cells.has(c) or model.design.part_at(c) != 0:
						mvalid = false
						break
			var mdest := cell_to_screen_rect(mcell, msz)
			var mtint := Color(0.45, 1.0, 0.62, 0.46) if mvalid else Color(1.0, 0.3, 0.3, 0.42)
			var mtex: Texture2D = Art.part_tex(def_id, mrot)
			var msrc: Rect2 = Art.part_rect(def_id, mrot)
			if mtex != null:
				draw_texture_rect_region(mtex, mdest, msrc, mtint)
			draw_rect(mdest.grow(1.0), Color(0.45, 1.0, 0.62, 0.7) if mvalid else Color(1.0, 0.32, 0.32, 0.7), false, 1.5)
			_draw_part_thrust_arrows(mdest.get_center(), DB.parts.get(def_id, {}), mrot, 0.8)
	# Show what the ghost will do before placement: same thrust arrows as a placed thruster.
	_draw_part_thrust_arrows(dest.get_center(), DB.parts.get(def_id, {}), rot, 1.0)
