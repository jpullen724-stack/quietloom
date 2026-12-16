class_name GalaxyMap
extends Control
## Full-screen galaxy map screen, registered with ScreenManager as "galaxy_map" (pause_world).
## Drawn entirely with _draw(): ~500 stars in their star-type colours, additive-looking faction
## nebula clouds, a subtle grid, warp range rings, THE QUIET marked on the rim, reachable systems,
## the current system with a ring, hover tooltips and a selected-system side panel with the warp
## button. Drag / WASD pan, wheel zooms 0.5x..3x fit-to-window, click selects, Enter / the button
## warps, M / Esc closes.

signal closed(data: Dictionary)

const PANEL_W := 360.0
const PANEL_TOP := 96.0
const PANEL_H := 492.0
const MIN_ZOOM := 0.5
const MAX_ZOOM := 3.0
const WHEEL_STEP := 1.14
const PAN_SPEED := 720.0
const STAR_PICK_PX := 15.0
const DISC_PAD := 46.0
const MAP_TOP_PAD := 78.0
const MAP_BOTTOM_PAD := 46.0
const BLOB_CELL_LY := 54.0
const CONTROLS_TEXT := "Drag / WASD  Pan    ·    Wheel  Zoom    ·    Click  Select    ·    Enter  Warp    ·    M / Esc  Close"

var pause_world: bool = true
var zoom_level: float = 1.0
var pan: Vector2 = Vector2.ZERO
var selected_id: int = -1
var hover_id: int = -1

var _args: Dictionary = {}
var _opened_frame: int = -1
var _galaxy: Galaxy = null
var _player: Player = null
var _dragging: bool = false
var _drag_moved: bool = false
var _press_pos: Vector2 = Vector2.ZERO
var _press_pan: Vector2 = Vector2.ZERO
var _mouse_pos: Vector2 = Vector2.ZERO
var _warp_btn: Button = null
var _status_message: String = ""
var _status_kind: String = "info"
var _blobs: Array[Dictionary] = []
var _sb_panel: StyleBoxFlat = null
var _sb_card: StyleBoxFlat = null
var _sb_chip: StyleBoxFlat = null

func setup(args: Dictionary) -> void:
	_args = args

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	mouse_filter = Control.MOUSE_FILTER_STOP
	focus_mode = Control.FOCUS_ALL
	theme = UiTheme.make_theme()
	_opened_frame = Engine.get_process_frames()
	_sb_panel = UiTheme.panel_style(Color(0.072, 0.055, 0.039, 0.93), Color(1.0, 0.70, 0.28, 0.34), 10, 1)
	_sb_card = UiTheme.panel_style(Color(0.052, 0.039, 0.028, 0.96), Color(1.0, 1.0, 1.0, 0.16), 8, 1)
	_sb_chip = UiTheme.panel_style(Color(0.083, 0.063, 0.045, 0.90), Color(1.0, 0.70, 0.28, 0.26), 7, 1)
	_warp_btn = UiTheme.make_button("WARP", true)
	_warp_btn.name = "WarpButton"
	_warp_btn.focus_mode = Control.FOCUS_NONE
	_warp_btn.alignment = HORIZONTAL_ALIGNMENT_CENTER
	_warp_btn.custom_minimum_size = Vector2(0, 48)
	_warp_btn.visible = false
	_warp_btn.pressed.connect(_on_warp_pressed)
	add_child(_warp_btn)
	resized.connect(_on_resized)
	_refresh_context()
	focus.call_deferred()

func focus() -> void:
	if is_inside_tree():
		grab_focus()

func _refresh_context() -> void:
	_galaxy = null
	_player = null
	var pv: Variant = Game.player
	if pv is Player and is_instance_valid(pv):
		_player = pv as Player
	if _player != null:
		_galaxy = _player.current_galaxy()
	if _galaxy == null:
		var mv: Variant = Game.main
		if mv != null and is_instance_valid(mv):
			var gv: Variant = (mv as Object).get("galaxy")
			if gv is Galaxy:
				_galaxy = gv as Galaxy
	_build_blobs()
	_update_warp_button()

func _current_id() -> int:
	if _player != null and is_instance_valid(_player):
		return _player.system_id
	return 0

func _build_blobs() -> void:
	_blobs.clear()
	if _galaxy == null:
		return
	var cells: Dictionary = {}
	for sys: Dictionary in _galaxy.systems:
		var pos: Vector2 = sys["pos"]
		var cell := Vector2i(floori(pos.x / BLOB_CELL_LY), floori(pos.y / BLOB_CELL_LY))
		var rec_v: Variant = cells.get(cell, null)
		if rec_v == null:
			rec_v = {"sum": Vector2.ZERO, "count": 0, "factions": {}}
			cells[cell] = rec_v
		var rec: Dictionary = rec_v
		rec["sum"] = (rec["sum"] as Vector2) + pos
		rec["count"] = int(rec["count"]) + 1
		var fac := str(sys.get("faction", "none"))
		var fl: Dictionary = rec["factions"]
		fl[fac] = int(fl.get(fac, 0)) + 1
	for cell_v: Variant in cells:
		var rec2: Dictionary = cells[cell_v]
		var count := int(rec2["count"])
		if count < 3:
			continue
		var fl2: Dictionary = rec2["factions"]
		var best_fac := "none"
		var best_n := 0
		for fac_v: Variant in fl2:
			var n := int(fl2[fac_v])
			if n > best_n:
				best_n = n
				best_fac = str(fac_v)
		if best_fac == "none" and best_n < count:
			continue
		var col: Color = Galaxy.FACTION_COLORS.get(best_fac, Color(0.6, 0.66, 0.72))
		var centre: Vector2 = (rec2["sum"] as Vector2) / float(count)
		_blobs.append({
			"pos": centre,
			"color": col,
			"radius": BLOB_CELL_LY * (0.85 + 0.5 * clampf(float(count) / 7.0, 0.0, 1.0)),
			"strength": clampf(float(best_n) / float(count), 0.35, 1.0) * clampf(float(count) / 3.0, 0.6, 1.2),
		})

# --- transforms ------------------------------------------------------------------------------

func _map_size() -> Vector2:
	var s := size
	if s.x < 10.0 or s.y < 10.0:
		s = Vector2(1600.0, 900.0)
	return s

func _fit_scale() -> float:
	var sz := _map_size()
	var avail_w := sz.x - PANEL_W - 70.0
	var avail_h := sz.y - MAP_TOP_PAD - MAP_BOTTOM_PAD - 8.0
	return minf(avail_w, avail_h) / (2.0 * (Galaxy.DISC_RADIUS + DISC_PAD)) * zoom_level

func _map_center() -> Vector2:
	var sz := _map_size()
	var base := Vector2((sz.x - PANEL_W - 26.0) * 0.5, (sz.y + MAP_TOP_PAD - MAP_BOTTOM_PAD) * 0.5)
	return base + pan

func to_screen(ly_pos: Vector2) -> Vector2:
	return _map_center() + ly_pos * _fit_scale()

func to_world(screen_pos: Vector2) -> Vector2:
	return (screen_pos - _map_center()) / _fit_scale()

func _apply_pan_clamp() -> void:
	var sz := _map_size()
	var r := Galaxy.DISC_RADIUS * _fit_scale()
	var limit := Vector2(maxf(sz.x * 0.42, r * 0.9) + 120.0, maxf(sz.y * 0.42, r * 0.9) + 120.0)
	pan.x = clampf(pan.x, -limit.x, limit.x)
	pan.y = clampf(pan.y, -limit.y, limit.y)

func _system_at_screen(sp: Vector2) -> int:
	if _galaxy == null:
		return -1
	var best := -1
	var best_d := STAR_PICK_PX * STAR_PICK_PX
	for i in _galaxy.systems.size():
		var s_pos := to_screen(_galaxy.systems[i]["pos"] as Vector2)
		var d := s_pos.distance_squared_to(sp)
		if d <= best_d:
			best_d = d
			best = i
	return best

# --- input -----------------------------------------------------------------------------------

func _input(event: InputEvent) -> void:
	if Engine.get_process_frames() <= _opened_frame:
		return
	if event is InputEventKey:
		var k := event as InputEventKey
		if not k.pressed or k.echo:
			return
		if k.keycode == KEY_ESCAPE or k.physical_keycode == KEY_ESCAPE or k.is_action_pressed("map"):
			accept_event()
			_close()
			return
		if k.keycode == KEY_ENTER or k.keycode == KEY_KP_ENTER:
			accept_event()
			attempt_warp()
			return
	elif event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_WHEEL_UP:
			if mb.pressed:
				_zoom_at(mb.position, WHEEL_STEP)
				accept_event()
			return
		if mb.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			if mb.pressed:
				_zoom_at(mb.position, 1.0 / WHEEL_STEP)
				accept_event()
			return
		if mb.button_index == MOUSE_BUTTON_LEFT:
			if mb.pressed:
				if _warp_btn != null and _warp_btn.visible and _warp_btn.get_global_rect().has_point(mb.position):
					return   # let the Button handle it
				_dragging = true
				_drag_moved = false
				_press_pos = mb.position
				_press_pan = pan
				accept_event()
			elif _dragging:
				_dragging = false
				if not _drag_moved:
					var hit := _system_at_screen(mb.position)
					select_system(hit)
				accept_event()
	elif event is InputEventMouseMotion:
		var mm := event as InputEventMouseMotion
		_mouse_pos = mm.position
		if _dragging:
			if not _drag_moved and mm.position.distance_to(_press_pos) > 5.0:
				_drag_moved = true
			if _drag_moved:
				pan = _press_pan + (mm.position - _press_pos)
				_apply_pan_clamp()
				queue_redraw()
		else:
			var h := _system_at_screen(_mouse_pos)
			if h != hover_id:
				hover_id = h
				queue_redraw()

func _on_resized() -> void:
	_update_warp_button()
	queue_redraw()

func _process(delta: float) -> void:
	if not visible:
		return
	var mv := Vector2.ZERO
	if Input.is_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT):
		mv.x += 1.0
	if Input.is_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT):
		mv.x -= 1.0
	if Input.is_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP):
		mv.y += 1.0
	if Input.is_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN):
		mv.y -= 1.0
	if mv != Vector2.ZERO:
		pan += mv.normalized() * PAN_SPEED * delta
		_apply_pan_clamp()
		queue_redraw()

func _zoom_at(screen_pos: Vector2, factor: float) -> void:
	var old_scale := _fit_scale()
	var world_pt := (screen_pos - _map_center()) / old_scale
	var new_zoom := clampf(zoom_level * factor, MIN_ZOOM, MAX_ZOOM)
	if is_equal_approx(new_zoom, zoom_level):
		return
	zoom_level = new_zoom
	var new_scale := _fit_scale()
	var sz := _map_size()
	var base := Vector2((sz.x - PANEL_W - 26.0) * 0.5, (sz.y + MAP_TOP_PAD - MAP_BOTTOM_PAD) * 0.5)
	pan = (screen_pos - world_pt * new_scale) - base
	_apply_pan_clamp()
	_update_warp_button()
	queue_redraw()

func _close() -> void:
	closed.emit({})

# --- public API (also used by tests) ---------------------------------------------------------

func select_system(id: int) -> void:
	if _galaxy == null or id < 0 or id >= _galaxy.systems.size():
		selected_id = -1
	else:
		selected_id = id
	_status_message = ""
	_status_kind = "info"
	_update_warp_button()
	queue_redraw()

func reachable_ids() -> Array[int]:
	if _galaxy == null or _player == null or not is_instance_valid(_player):
		return []
	var st := _player.warp_stats()
	return _galaxy.within_range(_current_id(), int(st.get("range", 0)))

func can_selected_warp() -> Dictionary:
	if _player == null or not is_instance_valid(_player):
		return {"ok": false, "cost": 0, "distance": 0.0, "range_ly": 0.0, "reason": "No ship"}
	if _galaxy == null:
		return {"ok": false, "cost": 0, "distance": 0.0, "range_ly": 0.0, "reason": "The galaxy is out of reach."}
	if selected_id < 0:
		return {"ok": false, "cost": 0, "distance": 0.0, "range_ly": 0.0, "reason": "Select a star system."}
	return _player.can_warp_to(selected_id)

## Message shown in the side panel for the selected system ("" when nothing is selected).
func status_text() -> String:
	if _galaxy == null or selected_id < 0:
		return ""
	if _status_message != "":
		return _status_message
	if selected_id == _current_id():
		return "You are here."
	var chk := can_selected_warp()
	if bool(chk.get("ok", false)):
		return "Ready to jump — costs %d warp fuel." % int(chk.get("cost", 1))
	return str(chk.get("reason", ""))

func warp_button_label() -> String:
	var chk := can_selected_warp()
	if bool(chk.get("ok", false)):
		return "WARP — %d warp fuel" % int(chk.get("cost", 1))
	return ""

func attempt_warp() -> bool:
	if _player == null or not is_instance_valid(_player) or _galaxy == null:
		_status_message = "No ship to warp."
		_status_kind = "warn"
		queue_redraw()
		return false
	if selected_id < 0:
		_status_message = "Select a star system first."
		_status_kind = "warn"
		Ev.toast(_status_message, "warn")
		queue_redraw()
		return false
	var chk := _player.can_warp_to(selected_id)
	if not bool(chk.get("ok", false)):
		_status_message = str(chk.get("reason", "Cannot warp."))
		_status_kind = "warn"
		Ev.toast(_status_message, "warn")
		queue_redraw()
		return false
	_status_message = ""
	_status_kind = "info"
	var ok := _player.begin_warp(selected_id)
	if not ok:
		var st := _player.warp_stats()
		_status_message = str(st.get("reason", "Cannot warp."))
		_status_kind = "warn"
		queue_redraw()
	return ok

func _on_warp_pressed() -> void:
	attempt_warp()

func _panel_rect() -> Rect2:
	var sz := _map_size()
	return Rect2(sz.x - PANEL_W - 20.0, PANEL_TOP, PANEL_W, PANEL_H)

func _update_warp_button() -> void:
	if _warp_btn == null or not is_instance_valid(_warp_btn):
		return
	var chk := can_selected_warp()
	if bool(chk.get("ok", false)):
		var pr := _panel_rect()
		_warp_btn.visible = true
		_warp_btn.disabled = false
		_warp_btn.text = "WARP — %d warp fuel" % int(chk.get("cost", 1))
		_warp_btn.position = Vector2(pr.position.x + 22.0, pr.end.y - 76.0)
		_warp_btn.size = Vector2(pr.size.x - 44.0, 48.0)
	else:
		_warp_btn.visible = false

# --- drawing ---------------------------------------------------------------------------------

func _draw() -> void:
	var sz := size
	if sz.x < 10.0 or sz.y < 10.0:
		return
	var font := UiTheme.font()
	# Deep navy base with a soft top glow band.
	draw_rect(Rect2(Vector2.ZERO, sz), Color(0.029, 0.022, 0.016, 1.0))
	draw_rect(Rect2(0.0, 0.0, sz.x, sz.y * 0.35), Color(0.054, 0.041, 0.029, 0.55))
	if _galaxy == null:
		_draw_text_centered(font, "NO GALAXY DATA", sz.y * 0.5, 26, UiTheme.TEXT_DIM, sz.x)
		return
	var scale := _fit_scale()
	_draw_grid(sz, scale)

	# Faction nebula blobs (layered translucent circles -> soft additive-looking clouds).
	for blob_v: Variant in _blobs:
		var blob: Dictionary = blob_v
		var bc := to_screen(blob["pos"] as Vector2)
		var br := float(blob["radius"]) * scale * 1.7
		if bc.x + br < 0.0 or bc.x - br > sz.x or bc.y + br < 0.0 or bc.y - br > sz.y:
			continue
		var col: Color = blob["color"]
		var strength := float(blob["strength"])
		for k in 5:
			var rr := br * (1.0 - 0.18 * float(k))
			var a := (0.011 + 0.008 * float(k)) * strength
			draw_circle(bc, rr, Color(col.r, col.g, col.b, a))

	_draw_quiet(sz, scale, font)

	var cur := _current_id()
	var st: Dictionary = {"range": 0, "fuel": 0}
	if _player != null and is_instance_valid(_player):
		st = _player.warp_stats()
	var warp_range := int(st.get("range", 0))
	var range_ly := Galaxy.warp_range_ly(warp_range)
	var cur_pos_ly: Vector2 = _galaxy.system(cur)["pos"]
	var cur_screen := to_screen(cur_pos_ly)

	# Warp range rings around the current system.
	if range_ly > 0.0:
		var rr := range_ly * scale
		draw_arc(cur_screen, rr, 0.0, TAU, 96, Color(1.0, 0.70, 0.28, 0.34), 1.6, true)
		draw_arc(cur_screen, rr * 0.985, 0.0, TAU, 96, Color(1.0, 0.70, 0.28, 0.10), 5.0, true)
		if warp_range >= 2:
			draw_arc(cur_screen, Galaxy.LONG_JUMP_LY * scale, 0.0, TAU, 64, Color(1.0, 0.70, 0.28, 0.15), 1.2, true)
		var rl_text := "WARP RANGE %d ly" % int(range_ly)
		var rl_w := font.get_string_size(rl_text, HORIZONTAL_ALIGNMENT_LEFT, -1, 12).x
		_draw_text(font, rl_text, cur_screen + Vector2(-rl_w * 0.5, rr + 20.0), 12, Color(1.0, 0.70, 0.28, 0.68))

	var reach_list := reachable_ids()
	var reach: Dictionary = {}
	for rid: int in reach_list:
		reach[rid] = true

	# Stars.
	var n := _galaxy.systems.size()
	for i in n:
		var sys: Dictionary = _galaxy.systems[i]
		var sp := to_screen(sys["pos"] as Vector2)
		if sp.x < -24.0 or sp.x > sz.x + 24.0 or sp.y < -24.0 or sp.y > sz.y + 24.0:
			continue
		var sc_v: Variant = sys.get("star_color", [1.0, 0.9, 0.7])
		var col := Color(1.0, 0.9, 0.7)
		if sc_v is Array and (sc_v as Array).size() >= 3:
			col = Color(float(sc_v[0]), float(sc_v[1]), float(sc_v[2]))
		var stype := str(sys.get("star_type", "G"))
		var r := 2.5 * float(Galaxy.STAR_RADII.get(stype, 1.0))
		if stype == "red_giant":
			r = 4.4
		elif stype == "neutron" or stype == "pulsar":
			r = 3.3
		# Outer glow.
		if zoom_level >= 0.9:
			draw_circle(sp, r * 3.6, Color(col.r, col.g, col.b, 0.07))
		draw_circle(sp, r * 1.9, Color(col.r, col.g, col.b, 0.16))
		# Visited ring.
		if _galaxy.is_visited(i) and i != cur:
			draw_arc(sp, r + 4.0, 0.0, TAU, 16, Color(0.85, 0.93, 0.98, 0.30), 1.2, true)
		# Reachable ring.
		if reach.has(i):
			draw_arc(sp, r + 3.6, 0.0, TAU, 20, Color(1.0, 0.70, 0.28, 0.88), 1.6, true)
		draw_circle(sp, r, col)
		draw_circle(sp, r * 0.45, Color(1.0, 1.0, 1.0, 0.55))

	# Labels: reachable names when zoomed in, visited names when very close.
	if zoom_level >= 1.55:
		for rid2: int in reach_list:
			if rid2 == cur or rid2 == selected_id or rid2 == hover_id:
				continue
			var sys2: Dictionary = _galaxy.system(rid2)
			var sp2 := to_screen(sys2["pos"] as Vector2)
			if sp2.x < 0.0 or sp2.x > sz.x - PANEL_W - 30.0 or sp2.y < 70.0 or sp2.y > sz.y - 46.0:
				continue
			_draw_text(font, _sys_name(rid2, sys2), sp2 + Vector2(8.0, 4.0), 12, Color(0.66, 0.86, 0.92, 0.82))
	if zoom_level >= 2.0:
		for i2 in n:
			if not _galaxy.is_visited(i2) or reach.has(i2) or i2 == cur or i2 == selected_id or i2 == hover_id:
				continue
			var sys3: Dictionary = _galaxy.system(i2)
			var sp3 := to_screen(sys3["pos"] as Vector2)
			if sp3.x < 0.0 or sp3.x > sz.x - PANEL_W - 30.0 or sp3.y < 70.0 or sp3.y > sz.y - 46.0:
				continue
			_draw_text(font, _sys_name(i2, sys3), sp3 + Vector2(7.0, 4.0), 11, Color(0.75, 0.82, 0.88, 0.62))

	# Current system: double ring + in-system marker + label.
	var cur_col := Color(0.92, 0.98, 1.0, 0.95)
	draw_arc(cur_screen, 15.0, 0.0, TAU, 32, cur_col, 2.2, true)
	draw_arc(cur_screen, 20.0, 0.0, TAU, 32, Color(1.0, 0.70, 0.28, 0.55), 1.4, true)
	draw_line(cur_screen + Vector2(15.0, 0.0), cur_screen + Vector2(23.0, 0.0), cur_col, 2.0, true)
	draw_line(cur_screen + Vector2(-15.0, 0.0), cur_screen + Vector2(-23.0, 0.0), cur_col, 2.0, true)
	draw_line(cur_screen + Vector2(0.0, 15.0), cur_screen + Vector2(0.0, 23.0), cur_col, 2.0, true)
	draw_line(cur_screen + Vector2(0.0, -15.0), cur_screen + Vector2(0.0, -23.0), cur_col, 2.0, true)
	draw_circle(cur_screen, 4.5, Color(0.95, 0.99, 1.0, 1.0))
	var cur_name := _sys_name(cur, _galaxy.system(cur))
	_draw_text(font, cur_name, cur_screen + Vector2(24.0, -8.0), 15, Color(0.92, 0.98, 1.0, 0.96))
	_draw_text(font, "CURRENT", cur_screen + Vector2(24.0, 8.0), 11, Color(1.0, 0.70, 0.28, 0.85))

	# Selected system highlight.
	if selected_id >= 0 and selected_id < n:
		var sel_sys: Dictionary = _galaxy.system(selected_id)
		var sel_sp := to_screen(sel_sys["pos"] as Vector2)
		draw_arc(sel_sp, 11.0, 0.0, TAU, 28, UiTheme.FOCUS_RING, 2.2, true)
		draw_arc(sel_sp, 14.0, 0.0, TAU, 28, Color(1.0, 0.78, 0.36, 0.35), 1.2, true)
		if selected_id != cur and selected_id != hover_id:
			_draw_text(font, _sys_name(selected_id, sel_sys), sel_sp + Vector2(14.0, -10.0), 14, UiTheme.FOCUS_RING)

	# Hover highlight.
	if hover_id >= 0 and hover_id < n:
		var hov_sys: Dictionary = _galaxy.system(hover_id)
		var hov_sp := to_screen(hov_sys["pos"] as Vector2)
		draw_arc(hov_sp, 9.0, 0.0, TAU, 24, Color(1.0, 1.0, 1.0, 0.85), 1.6, true)
		if hover_id != selected_id and hover_id != cur:
			_draw_text(font, _sys_name(hover_id, hov_sys), hov_sp + Vector2(13.0, -9.0), 14, Color(0.96, 0.99, 1.0, 0.95))

	_draw_header(sz, font, cur, st)
	_draw_side_panel(sz, font, cur, st)
	_draw_mission_markers(font)
	_draw_legend_and_controls(sz, font)
	SignalTrail.draw_map_overlay(self, Callable(self, "to_screen"), _galaxy, cur)
	if hover_id >= 0 and hover_id != selected_id:
		_draw_tooltip(sz, font, hover_id, cur, reach.has(hover_id))

## Player-chosen (logbook) name for a system when one exists, else the generated name.
func _sys_name(sid: int, sys: Dictionary) -> String:
	var mv: Variant = Game.main
	if mv != null and is_instance_valid(mv):
		var dv: Variant = (mv as Object).get("discoveries")
		if dv is Discoveries and is_instance_valid(dv):
			var nm: String = (dv as Discoveries).system_name(sid)
			if nm != "":
				return nm
	return str(sys.get("name", "System"))

func _draw_grid(sz: Vector2, scale: float) -> void:
	var tl := to_world(Vector2(0.0, 0.0))
	var br := to_world(sz)
	var step := 40.0
	var i0 := int(floorf(tl.x / step))
	var i1 := int(ceilf(br.x / step))
	for i in range(i0, i1 + 1):
		var sx := to_screen(Vector2(float(i) * step, 0.0)).x
		var major := posmod(i, 4) == 0
		draw_line(Vector2(sx, 0.0), Vector2(sx, sz.y), Color(0.30, 0.48, 0.76, 0.085 if major else 0.032), 1.0)
	var j0 := int(floorf(tl.y / step))
	var j1 := int(ceilf(br.y / step))
	for j in range(j0, j1 + 1):
		var sy := to_screen(Vector2(0.0, float(j) * step)).y
		var major2 := posmod(j, 4) == 0
		draw_line(Vector2(0.0, sy), Vector2(sz.x, sy), Color(0.30, 0.48, 0.76, 0.085 if major2 else 0.032), 1.0)
	# Faint disc boundary.
	draw_arc(to_screen(Vector2.ZERO), Galaxy.DISC_RADIUS * scale, 0.0, TAU, 96, Color(0.30, 0.50, 0.80, 0.14), 1.2, true)

func _draw_quiet(_sz: Vector2, scale: float, font: Font) -> void:
	if _galaxy == null:
		return
	var qc := to_screen(_galaxy.quiet_center)
	var qr := _galaxy.quiet_radius * scale
	draw_circle(qc, qr, Color(0.30, 0.16, 0.48, 0.10))
	draw_circle(qc, qr * 0.72, Color(0.36, 0.20, 0.56, 0.07))
	# Dashed purple ring.
	var segs := 28
	for i in segs:
		var a0 := TAU * float(i) / float(segs)
		var a1 := a0 + TAU / float(segs) * 0.58
		draw_arc(qc, qr, a0, a1, 10, Color(0.66, 0.42, 0.92, 0.62), 2.0, true)
		draw_arc(qc, qr + 5.0, a0 + 0.03, a1 - 0.02, 8, Color(0.52, 0.32, 0.80, 0.22), 2.0, true)
	_draw_text_centered(font, "THE QUIET", qc.y - qr - 12.0, 16, Color(0.74, 0.52, 0.96, 0.88), _map_size().x)

func _draw_header(_sz: Vector2, font: Font, cur: int, st: Dictionary) -> void:
	var cur_sys: Dictionary = _galaxy.system(cur)
	draw_string(UiTheme.display_font(), Vector2(30.0, 54.0), "GALAXY MAP", HORIZONTAL_ALIGNMENT_LEFT, -1.0, 48, Color(1.0, 0.83, 0.58, 1.0))
	_draw_text(font, "%s  ·  %s  ·  %d systems" % [_sys_name(cur, cur_sys), Galaxy.faction_display(str(cur_sys.get("faction", "none"))), _galaxy.systems.size()], Vector2(31.0, 68.0), 14, UiTheme.TEXT_DIM)
	# Right status chips.
	var fuel := int(st.get("fuel", 0))
	var rng_v := int(st.get("range", 0))
	var range_ly := Galaxy.warp_range_ly(rng_v)
	var fuel_text := "WARP FUEL  %d" % fuel
	var range_text := "NO WARP DRIVE" if rng_v <= 0 else "DRIVE %d  ·  %d ly" % [rng_v, int(range_ly)]
	var pr := _panel_rect()
	var y := 30.0
	draw_style_box(_sb_chip, Rect2(pr.position.x, y, PANEL_W, 32.0))
	var fuel_col := UiTheme.FUEL if fuel > 0 else UiTheme.TEXT_FAINT
	_draw_text(font, fuel_text, Vector2(pr.position.x + 14.0, y + 21.0), 15, fuel_col)
	var range_col := UiTheme.TEAL if rng_v > 0 else UiTheme.AMBER
	var rtw := font.get_string_size(range_text, HORIZONTAL_ALIGNMENT_LEFT, -1, 13).x
	_draw_text(font, range_text, Vector2(pr.end.x - 14.0 - rtw, y + 21.0), 13, range_col)

func _draw_side_panel(_sz: Vector2, font: Font, cur: int, _st: Dictionary) -> void:
	var pr := _panel_rect()
	draw_style_box(_sb_panel, pr)
	var x := pr.position.x + 22.0
	var w := pr.size.x - 44.0
	var y := pr.position.y + 26.0
	var show_id := selected_id if selected_id >= 0 else cur
	if show_id < 0 or show_id >= _galaxy.systems.size():
		return
	var sys: Dictionary = _galaxy.system(show_id)
	var is_cur := show_id == cur
	_draw_text(font, "CURRENT SYSTEM" if is_cur else "SELECTED SYSTEM", Vector2(x, y), 12, UiTheme.AMBER)
	y += 30.0
	var sc_v: Variant = sys.get("star_color", [1.0, 0.9, 0.7])
	var star_col := Color(1.0, 0.9, 0.7)
	if sc_v is Array and (sc_v as Array).size() >= 3:
		star_col = Color(float(sc_v[0]), float(sc_v[1]), float(sc_v[2]))
	_draw_text(font, _sys_name(show_id, sys), Vector2(x, y), 27, star_col.lightened(0.18))
	y += 26.0
	var faction := str(sys.get("faction", "none"))
	var econ_id := str(sys.get("economy", "none"))
	var econ_name := str(_galaxy.economy_info(econ_id).get("name", econ_id.capitalize()))
	_draw_text(font, "%s  ·  %s" % [Galaxy.faction_display(faction), econ_name], Vector2(x, y), 14, UiTheme.TEXT_DIM)
	y += 16.0
	var stand_line := _standing_text(show_id, sys)
	if stand_line != "":
		_draw_text(font, stand_line, Vector2(x, y + 14.0), 12, _standing_color(show_id, sys))
		y += 17.0
	draw_line(Vector2(x, y), Vector2(x + w, y), Color(1.0, 0.70, 0.28, 0.24), 1.0)
	y += 24.0
	var stype := str(sys.get("star_type", "G"))
	var planets := int(sys.get("planet_count", 0))
	var danger := float(sys.get("danger", 0.0))
	var dist := 0.0
	var cost := 1
	if _player != null and is_instance_valid(_player):
		dist = _galaxy.distance_ly(cur, show_id)
		cost = _galaxy.fuel_cost(cur, show_id)
	var rows: Array = [
		["Star", _star_type_label(stype)],
		["Planets", str(planets)],
		["Danger", "%d%%  (%s)" % [int(round(danger * 100.0)), _danger_label(danger)]],
		["Distance", "%.1f ly" % dist],
		["Warp cost", "%d warp fuel" % cost],
		["Charted", "Visited" if _galaxy.is_visited(show_id) else "Uncharted"],
	]
	for row_v: Variant in rows:
		var row: Array = row_v
		_draw_text(font, str(row[0]), Vector2(x, y), 14, UiTheme.TEXT_FAINT)
		var val_text := str(row[1])
		var vw := font.get_string_size(val_text, HORIZONTAL_ALIGNMENT_LEFT, -1, 15).x
		var vcol := UiTheme.TEXT
		if str(row[0]) == "Danger":
			vcol = UiTheme.RED if danger > 0.6 else (UiTheme.AMBER if danger > 0.3 else UiTheme.GREEN)
		_draw_text(font, val_text, Vector2(x + w - vw, y), 15, vcol)
		y += 25.0
	# Danger bar.
	var bar_w := w
	draw_rect(Rect2(x, y - 8.0, bar_w, 6.0), Color(1.0, 1.0, 1.0, 0.07))
	var dcol := UiTheme.RED.lerp(UiTheme.GREEN, clampf(1.0 - danger, 0.0, 1.0))
	draw_rect(Rect2(x, y - 8.0, bar_w * clampf(danger, 0.0, 1.0), 6.0), dcol)
	y += 22.0
	# System features from the cached details (cheap: already generated when visited).
	var det := _galaxy.system_details(show_id)
	var n_fields := (det.get("asteroid_fields", []) as Array).size()
	var n_anom := (det.get("anomalies", []) as Array).size()
	var n_wrecks := (det.get("wrecks", []) as Array).size()
	var n_stations := (det.get("stations", []) as Array).size()
	_draw_text(font, "Stations %d  ·  Fields %d  ·  Anomalies %d  ·  Wrecks %d" % [n_stations, n_fields, n_anom, n_wrecks], Vector2(x, y), 12, UiTheme.TEXT_DIM)
	y += 18.0
	var econ_desc := str(_galaxy.economy_info(econ_id).get("desc", ""))
	if econ_desc != "":
		_draw_wrapped(font, econ_desc, Vector2(x, y), w, 12, UiTheme.TEXT_FAINT, 16.0)

	# Bottom status / warp button area.
	var msg := status_text()
	if _warp_btn != null and _warp_btn.visible:
		# Button occupies the lower area; a short hint line sits underneath.
		_draw_text(font, "Enter / click to jump.  Keep %d spare fuel in cargo." % cost, Vector2(x, pr.end.y - 14.0), 11, UiTheme.TEXT_FAINT)
	elif not is_cur and selected_id >= 0:
		var mcol := UiTheme.AMBER
		if _status_kind == "warn":
			mcol = UiTheme.RED
		var lines := _wrapped_lines(font, msg, w, 14)
		var my := pr.end.y - 52.0 - float(maxi(lines.size() - 1, 0)) * 19.0
		draw_rect(Rect2(x - 4.0, my - 18.0, w + 8.0, float(lines.size()) * 19.0 + 12.0), Color(0.0, 0.0, 0.0, 0.22))
		for i in lines.size():
			_draw_text(font, lines[i], Vector2(x, my + float(i) * 19.0), 14, mcol)
	elif is_cur and selected_id < 0:
		_draw_wrapped(font, "Click a star system to inspect it or set a warp course.", Vector2(x, pr.end.y - 42.0), w, 12, UiTheme.TEXT_FAINT, 16.0)

func _draw_tooltip(sz: Vector2, font: Font, id: int, cur: int, in_range: bool) -> void:
	var sys: Dictionary = _galaxy.system(id)
	var lines: Array = []
	lines.append({"text": _sys_name(id, sys), "size": 17, "col": Color(1.0, 0.95, 0.86)})
	var sc_v: Variant = sys.get("star_color", [1.0, 0.9, 0.7])
	if sc_v is Array and (sc_v as Array).size() >= 3:
		lines[0]["col"] = Color(float(sc_v[0]), float(sc_v[1]), float(sc_v[2])).lightened(0.25)
	var econ_id := str(sys.get("economy", "none"))
	var econ_name := str(_galaxy.economy_info(econ_id).get("name", econ_id.capitalize()))
	lines.append({"text": "%s  ·  %s" % [Galaxy.faction_display(str(sys.get("faction", "none"))), econ_name], "size": 13, "col": UiTheme.TEXT_DIM})
	lines.append({"text": "Star %s  ·  %d planets  ·  danger %d%%" % [_star_type_label(str(sys.get("star_type", "G"))), int(sys.get("planet_count", 0)), int(round(float(sys.get("danger", 0.0)) * 100.0))], "size": 13, "col": UiTheme.TEXT})
	var dist := _galaxy.distance_ly(cur, id)
	var cost := _galaxy.fuel_cost(cur, id)
	if id == cur:
		lines.append({"text": "Current system", "size": 13, "col": UiTheme.TEAL})
	else:
		var cost_col := UiTheme.FUEL if in_range else UiTheme.TEXT_FAINT
		lines.append({"text": "Distance %.1f ly  ·  warp cost %d fuel" % [dist, cost], "size": 13, "col": cost_col})
		if not in_range:
			lines.append({"text": "Out of range", "size": 12, "col": UiTheme.AMBER})
	var tw := 190.0
	for ln_v: Variant in lines:
		var ln: Dictionary = ln_v
		var lt := font.get_string_size(str(ln["text"]), HORIZONTAL_ALIGNMENT_LEFT, -1, int(ln["size"])).x
		tw = maxf(tw, lt)
	var pad := 12.0
	var box := Rect2(_mouse_pos + Vector2(18.0, 16.0), Vector2(tw + pad * 2.0, float(lines.size()) * 21.0 + pad * 2.0 - 2.0))
	if box.end.x > sz.x - 8.0:
		box.position.x = _mouse_pos.x - box.size.x - 18.0
	if box.end.y > sz.y - 8.0:
		box.position.y = _mouse_pos.y - box.size.y - 14.0
	box.position.x = maxf(box.position.x, 8.0)
	box.position.y = maxf(box.position.y, 8.0)
	draw_style_box(_sb_card, box)
	var ty := box.position.y + pad + 14.0
	for ln2_v: Variant in lines:
		var ln2: Dictionary = ln2_v
		_draw_text(font, str(ln2["text"]), Vector2(box.position.x + pad, ty), int(ln2["size"]), ln2["col"] as Color)
		ty += 21.0

func _draw_legend_and_controls(sz: Vector2, font: Font) -> void:
	# Bottom controls line, centered.
	_draw_text_centered(font, CONTROLS_TEXT, sz.y - 22.0, 14, Color(0.72, 0.82, 0.88, 0.86), sz.x)
	# Compact faction legend at the bottom-left (only when there is room).
	if sz.x > 1320.0:
		var lx := 26.0
		var ly := sz.y - 22.0
		var legend: Array = [
			["meridian", "Meridian"], ["rust", "Rust"], ["vael", "Vael"], ["korrun", "Korrun"], ["swarm", "Swarm"],
		]
		for item_v: Variant in legend:
			var item: Array = item_v
			var c: Color = Galaxy.FACTION_COLORS.get(str(item[0]), Color(0.6, 0.66, 0.72))
			draw_circle(Vector2(lx + 5.0, ly - 5.0), 5.0, c)
			_draw_text(font, str(item[1]), Vector2(lx + 15.0, ly), 12, Color(0.68, 0.78, 0.84, 0.8))
			lx += 24.0 + font.get_string_size(str(item[1]), HORIZONTAL_ALIGNMENT_LEFT, -1, 12).x

# --- text helpers ----------------------------------------------------------------------------

# --- economy overlays: faction standing + active mission markers ------------------------------

func _reputation_manager() -> ReputationManager:
	if Game.main != null and is_instance_valid(Game.main):
		var rv: Variant = (Game.main as Object).get("reputation")
		if rv is ReputationManager:
			return rv as ReputationManager
	return null

func _mission_manager() -> MissionManager:
	if Game.main != null and is_instance_valid(Game.main):
		var mv: Variant = (Game.main as Object).get("missions")
		if mv is MissionManager:
			return mv as MissionManager
	return null

func _standing_text(sid: int, sys: Dictionary) -> String:
	var rep_mgr := _reputation_manager()
	if rep_mgr == null:
		return ""
	var fac := str(sys.get("faction", "none"))
	if fac == "" or fac == "none":
		return "Standing: independent space  ·  Pirates: %s" % rep_mgr.pirate_aggro_label()
	return "Standing: %s (%+d)  ·  Pirates: %s" % [rep_mgr.standing(fac), rep_mgr.rep(fac), rep_mgr.pirate_aggro_label()]

func _standing_color(sid: int, sys: Dictionary) -> Color:
	var rep_mgr := _reputation_manager()
	if rep_mgr == null:
		return UiTheme.TEXT_DIM
	var fac := str(sys.get("faction", "none"))
	if fac == "" or fac == "none":
		return UiTheme.TEXT_DIM
	return rep_mgr.standing_color(fac)

func _draw_mission_markers(font: Font) -> void:
	var mm := _mission_manager()
	if mm == null or _galaxy == null:
		return
	for m_v: Variant in mm.active:
		if not (m_v is Dictionary):
			continue
		var m: Dictionary = m_v as Dictionary
		var tsid := int(m.get("target_sid", -1))
		if tsid < 0 or tsid >= _galaxy.systems.size():
			continue
		var pos := to_screen(_galaxy.systems[tsid]["pos"] as Vector2)
		var col := UiTheme.GREEN if str(m.get("state", "")) == "ready" else UiTheme.FOCUS_RING
		var r := 8.0
		var pts := PackedVector2Array([pos + Vector2(0, -r), pos + Vector2(r, 0), pos + Vector2(0, r), pos + Vector2(-r, 0), pos + Vector2(0, -r)])
		draw_polyline(pts, Color(0.0, 0.0, 0.0, 0.65), 4.0, true)
		draw_polyline(pts, col, 1.8, true)
		var lbl := "◆ " + str(m.get("title", "Contract"))
		if lbl.length() > 34:
			lbl = lbl.substr(0, 33) + "…"
		_draw_text(font, lbl, pos + Vector2(12.0, -10.0), 12, col)

func _draw_text(font: Font, text: String, pos: Vector2, fsize: int, col: Color) -> void:
	draw_string(font, pos, text, HORIZONTAL_ALIGNMENT_LEFT, -1, fsize, col)

func _draw_text_centered(font: Font, text: String, y: float, fsize: int, col: Color, width: float) -> void:
	var tw := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, fsize).x
	draw_string(font, Vector2((width - tw) * 0.5, y), text, HORIZONTAL_ALIGNMENT_LEFT, -1, fsize, col)

func _wrapped_lines(font: Font, text: String, max_w: float, fsize: int) -> Array[String]:
	var out: Array[String] = []
	var words := text.split(" ", false)
	var line := ""
	for w_v: Variant in words:
		var w := str(w_v)
		var trial := w if line == "" else line + " " + w
		var tw := font.get_string_size(trial, HORIZONTAL_ALIGNMENT_LEFT, -1, fsize).x
		if tw > max_w and line != "":
			out.append(line)
			line = w
		else:
			line = trial
	if line != "":
		out.append(line)
	return out

func _draw_wrapped(font: Font, text: String, pos: Vector2, max_w: float, fsize: int, col: Color, line_h: float) -> float:
	var lines := _wrapped_lines(font, text, max_w, fsize)
	var y := pos.y
	for ln: String in lines:
		draw_string(font, Vector2(pos.x, y), ln, HORIZONTAL_ALIGNMENT_LEFT, -1, fsize, col)
		y += line_h
	return y

static func _star_type_label(stype: String) -> String:
	match stype:
		"red_giant":
			return "Red giant"
		"neutron":
			return "Neutron star"
		"pulsar":
			return "Pulsar"
		_:
			return "%s-class" % stype

static func _danger_label(d: float) -> String:
	if d < 0.12:
		return "safe"
	if d < 0.32:
		return "low"
	if d < 0.56:
		return "moderate"
	if d < 0.78:
		return "high"
	return "extreme"
