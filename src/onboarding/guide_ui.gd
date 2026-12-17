class_name GuideUI
extends Control
## Draws the onboarding layer above the HUD: objective card, waypoint marker/edge arrow,
## contextual one-line hint, NPC comms card, the BEGIN/SKIP intro card and the H (controls)
## reference overlay. Purely custom-drawn in the warm salvager-datapad palette.

const MARGIN := 22.0
const CARD_W := 372.0
const AMBER := Color(1.0, 0.702, 0.278, 1.0)
const AMBER_DEEP := Color(0.91, 0.584, 0.18, 1.0)
const TEAL := Color(0.286, 0.827, 0.752, 1.0)
const INK := Color(0.055, 0.046, 0.036, 0.93)
const PLATE := Color(0.102, 0.082, 0.063, 0.97)
const IVORY := Color(0.949, 0.918, 0.847, 1.0)
const DIM := Color(0.725, 0.671, 0.576, 1.0)
const FAINT := Color(0.49, 0.443, 0.369, 0.95)
const RED := Color(1.0, 0.416, 0.361, 1.0)
const GREEN := Color(0.50, 0.88, 0.63, 1.0)
const CONTROLS_FOOTER_1 := "Reverse (S) and strafe (Q/E) never flip the hull — they need thrusters or an RCS quad pointing that way."
const CONTROLS_FOOTER_2 := "Default ships carry RCS quads for every direction; custom hulls may not. More controls appear as the Guild unlocks them."

## Physics frame until which gameplay interact presses are ignored after the guide UI consumed
## the same F/Enter/click (comms/intro/controls). Stops dialogue dismissal firing ship actions.
static var _interact_block_frame: int = -1
static var _fire_block_frame: int = -1

static func interact_blocked() -> bool:
	return Engine.get_physics_frames() <= _interact_block_frame

## Fire is also ignored while an intro/comms card is up (clicking the card to advance must not
## shoot the station you are docked to, or fire a pistol/gun).
static func fire_blocked() -> bool:
	return Engine.get_physics_frames() <= _fire_block_frame

var tutorial: TutorialGuide = null
var comms: CommsDirector = null
var waypoints: WaypointSystem = null
var controls_open: bool = false
var crew_open: bool = false

var _font: Font = null
var _font_bold: Font = null
var _t: float = 0.0
var _redraw_t: float = 0.0
var _begin_rect: Rect2 = Rect2()
var _skip_rect: Rect2 = Rect2()
var _controls_panel: Rect2 = Rect2()
var _kbd_bound: bool = false

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	focus_mode = Control.FOCUS_NONE
	_font = UiTheme.font(false)
	_font_bold = UiTheme.font(true)

func set_managers(t: TutorialGuide, c: CommsDirector, w: WaypointSystem) -> void:
	tutorial = t
	comms = c
	waypoints = w

func _active_tutorial() -> TutorialGuide:
	if tutorial != null and is_instance_valid(tutorial):
		return tutorial
	if Game.has_meta("tutorial"):
		var tv: Variant = Game.get_meta("tutorial")
		if tv is TutorialGuide and is_instance_valid(tv):
			return tv as TutorialGuide
	return null

func _active_comms() -> CommsDirector:
	if comms != null and is_instance_valid(comms):
		return comms
	if Game.has_meta("comms"):
		var cv: Variant = Game.get_meta("comms")
		if cv is CommsDirector and is_instance_valid(cv):
			return cv as CommsDirector
	return null

func _active_waypoints() -> WaypointSystem:
	if waypoints != null and is_instance_valid(waypoints):
		return waypoints
	if Game.has_meta("waypoints"):
		var wv: Variant = Game.get_meta("waypoints")
		if wv is WaypointSystem and is_instance_valid(wv):
			return wv as WaypointSystem
	return null

func _process(delta: float) -> void:
	_t += delta
	# Redraw at full frame rate so world-projected waypoint markers track camera motion smoothly;
	# only throttle under sustained adaptive perf load (tier >= 2).
	var tier: int = Settings.get_perf_tier() if Settings.has_method("get_perf_tier") else 0
	if tier < 2:
		_redraw_t = 0.0
		queue_redraw()
	else:
		_redraw_t -= delta
		if _redraw_t <= 0.0:
			_redraw_t = 1.0 / 24.0
			queue_redraw()
	var modal_open := false
	var tut := _active_tutorial()
	if tut != null:
		modal_open = tut.needs_intro()
		if not modal_open:
			var dm := _active_comms()
			modal_open = dm != null and dm.has_call()
	if modal_open:
		_fire_block_frame = Engine.get_physics_frames() + 1

# --- input ------------------------------------------------------------------------------------

func _mouse_local(event: InputEventMouseButton) -> Vector2:
	var xf := get_global_transform_with_canvas()
	if xf.determinant() != 0.0:
		return xf.affine_inverse() * event.position
	return event.position - global_position

func _input(event: InputEvent) -> void:
	var tut := _active_tutorial()
	if tut == null:
		return
	var dm := _active_comms()
	# Intro card modal: BEGIN / SKIP by click or Enter/Esc.
	if tut.needs_intro():
		if event is InputEventMouseButton:
			var mb := event as InputEventMouseButton
			if mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
				_layout_intro()
				var mp := _mouse_local(mb)
				if _begin_rect.has_point(mp):
					tut.start_tutorial(false)
					_consume()
				elif _skip_rect.has_point(mp):
					tut.start_tutorial(true)
					_consume()
			return
		if event is InputEventKey:
			var ke := event as InputEventKey
			if ke.pressed and not ke.echo:
				if ke.keycode == KEY_ENTER or ke.keycode == KEY_KP_ENTER:
					tut.start_tutorial(false)
					_consume()
				elif ke.keycode == KEY_ESCAPE:
					tut.start_tutorial(true)
					_consume()
		return
	# Comms card: F / Space / Enter / click advances and is consumed so it doesn't fire a gun.
	if dm != null and dm.has_call():
		if event is InputEventKey:
			var ke2 := event as InputEventKey
			if ke2.pressed and not ke2.echo:
				if ke2.is_action_pressed("interact") or ke2.keycode == KEY_SPACE or ke2.keycode == KEY_ENTER or ke2.keycode == KEY_KP_ENTER:
					dm.advance()
					_consume()
		elif event is InputEventMouseButton:
			var mb2 := event as InputEventMouseButton
			if mb2.pressed and mb2.button_index == MOUSE_BUTTON_LEFT:
				dm.advance()
				_consume()
		return
	# Crew panel open: C / Esc / click closes it.
	if crew_open:
		if event is InputEventKey:
			var ke5 := event as InputEventKey
			if ke5.pressed and not ke5.echo and (ke5.physical_keycode == KEY_C or ke5.keycode == KEY_ESCAPE):
				crew_open = false
				_consume()
		elif event is InputEventMouseButton:
			var mb5 := event as InputEventMouseButton
			if mb5.pressed and mb5.button_index == MOUSE_BUTTON_LEFT:
				crew_open = false
				_consume()
		return
	# Controls overlay open: H / Esc / click closes it.
	if controls_open:
		if event is InputEventKey:
			var ke3 := event as InputEventKey
			if ke3.pressed and not ke3.echo and (ke3.physical_keycode == KEY_H or ke3.keycode == KEY_ESCAPE):
				controls_open = false
				_consume()
		elif event is InputEventMouseButton:
			var mb3 := event as InputEventMouseButton
			if mb3.pressed and mb3.button_index == MOUSE_BUTTON_LEFT:
				controls_open = false
				_consume()
		return
	# H opens the controls reference at any time (HUD ignores H when a tutorial exists).
	if event is InputEventKey:
		var ke4 := event as InputEventKey
		if ke4.pressed and not ke4.echo and ke4.physical_keycode == KEY_H:
			controls_open = true
			crew_open = false
			_consume()
			return
		if ke4.pressed and not ke4.echo and ke4.physical_keycode == KEY_C and tut.feature_unlocked("crew"):
			crew_open = true
			controls_open = false
			_consume()

func _consume() -> void:
	_interact_block_frame = Engine.get_physics_frames() + 1
	_fire_block_frame = Engine.get_physics_frames() + 1
	if get_viewport() != null:
		get_viewport().set_input_as_handled()

func toggle_controls() -> void:
	controls_open = not controls_open
	queue_redraw()

func show_controls(v: bool) -> void:
	controls_open = v
	queue_redraw()

# --- drawing ----------------------------------------------------------------------------------

func _draw() -> void:
	if _font == null:
		_font = UiTheme.font(false)
		_font_bold = UiTheme.font(true)
	var tut := _active_tutorial()
	if tut == null:
		return
	var dm := _active_comms()
	if tut.needs_intro():
		_draw_intro()
		return
	if dm != null and dm.has_call():
		_draw_comms(dm.current_call())
	if tut.tutorial_active():
		_draw_objective(tut)
		if not (dm != null and dm.has_call()):
			_draw_hint(tut)
	# Waypoints stay visible after onboarding too (player-set navigation waypoints).
	_draw_waypoint()
	if controls_open:
		_draw_controls(tut)
	if crew_open:
		_draw_crew_panel()

func _panel(rect: Rect2, border: Color = Color(0.74, 0.58, 0.38, 0.45), bg: Color = INK, accent: Color = Color(0, 0, 0, 0)) -> void:
	var sb := UiTheme.panel_style(bg, border, 1, 1)
	draw_style_box(sb, rect)
	UiTheme.draw_plate_deco(self, rect, Color(accent.r, accent.g, accent.b, 0.9) if accent.a > 0.0 else UiTheme.BRACKET, true, 10.0)

func _draw_objective(tut: TutorialGuide) -> void:
	var step := tut.current_step()
	var ch := int(step.get("ch", 0))
	var ch_title := str(step.get("chapter_title", "")).to_upper()
	var title := str(step.get("title", ""))
	var keys := tut.objective_keys()
	var rect := Rect2(size.x - MARGIN - CARD_W, MARGIN, CARD_W, 86.0)
	_panel(rect, Color(1.0, 0.70, 0.28, 0.55), INK, AMBER)
	var x := rect.position.x + 16.0
	var w := rect.size.x - 28.0
	var ch_total := TutorialGuide.CHAPTER_TITLES.size()
	var tag := "CH %d / %d  ·  %s" % [ch + 1, ch_total, ch_title]
	_text(Vector2(x, rect.position.y + 22.0), tag, 12, AMBER, true)
	# Tiny step dots on the right of the tag row: completed / current / upcoming steps.
	var step_idx := int(step.get("index", 0))
	var dots := int(step.get("count", TutorialGuide.STEPS.size()))
	var dot_w := 3.0
	var dot_gap := 2.0
	var dx := rect.end.x - 12.0 - float(dots) * (dot_w + dot_gap)
	for i in dots:
		var col := Color(AMBER.r, AMBER.g, AMBER.b, 0.25)
		if i < step_idx:
			col = Color(0.50, 0.88, 0.63, 0.65)
		elif i == step_idx:
			col = AMBER
		draw_rect(Rect2(dx + float(i) * (dot_w + dot_gap), rect.position.y + 13.0, dot_w, 4.0), col, true)
	_text(Vector2(x, rect.position.y + 46.0), _fit(title, 17, w, true), 17, IVORY, true)
	# Key chips.
	var kx := x
	for kv: Variant in keys:
		var ks := str(kv)
		var kw := _tw(ks, 11, true) + 10.0
		if kx + kw > rect.end.x - 74.0:
			break
		var kr := Rect2(kx, rect.position.y + 56.0, kw, 19.0)
		draw_style_box(UiTheme.panel_style(Color(0.20, 0.145, 0.06, 0.95), Color(AMBER.r, AMBER.g, AMBER.b, 0.65), 1, 1), kr)
		_text(Vector2(kx + 5.0, rect.position.y + 70.0), ks, 11, AMBER, true)
		kx += kw + 4.0
	_text(Vector2(rect.end.x - 66.0, rect.position.y + 70.0), "H controls", 11, FAINT, false)

func _draw_waypoint() -> void:
	var wp := _active_waypoints()
	if wp == null:
		return
	var res := wp.resolve(Game.player)
	if not bool(res.get("valid", false)):
		return
	var wv: Variant = res.get("world_pos", null)
	if not (wv is Vector2):
		return
	var sp: Vector2 = Game.world_to_screen(wv as Vector2)
	var col: Color = res.get("color", AMBER) if res.get("color", null) is Color else AMBER
	var pulse := 0.78 + 0.22 * sin(_t * 4.5)
	var c := Color(col.r, col.g, col.b, pulse)
	var min_x := 84.0
	var max_x := size.x - 84.0
	var min_y := 132.0
	var max_y := size.y - 214.0
	var on_screen := sp.x >= 56.0 and sp.x <= size.x - 56.0 and sp.y >= 56.0 and sp.y <= size.y - 150.0
	var p := sp
	var show_arrow := false
	if not on_screen:
		p = Vector2(clampf(sp.x, min_x, max_x), clampf(sp.y, min_y, max_y))
		show_arrow = true
	var r := 11.0
	var pts := PackedVector2Array([p + Vector2(0, -r), p + Vector2(r, 0), p + Vector2(0, r), p + Vector2(-r, 0)])
	draw_colored_polygon(pts, Color(col.r, col.g, col.b, 0.20 * pulse))
	draw_polyline(PackedVector2Array([pts[0], pts[1], pts[2], pts[3], pts[0]]), Color(0.0, 0.0, 0.0, 0.55), 4.0, true)
	draw_polyline(PackedVector2Array([pts[0], pts[1], pts[2], pts[3], pts[0]]), c, 2.0, true)
	draw_circle(p, 2.2, c)
	if show_arrow:
		var dirv := sp - p
		if dirv.length() > 1.0:
			var dn := dirv.normalized()
			var perp := Vector2(-dn.y, dn.x)
			var base := p + dn * (r + 3.0)
			var tip := base + dn * 10.0
			draw_colored_polygon(PackedVector2Array([tip, base + perp * 6.0, base - perp * 6.0]), c)
	# Label + distance pill.
	var label := str(res.get("label", "Objective"))
	var dist_v: Variant = res.get("distance", null)
	var dist_txt := ""
	if dist_v is float or dist_v is int:
		var d := float(dist_v)
		if d >= 1000.0:
			dist_txt = "%.1f km" % (d / 1000.0)
		else:
			dist_txt = "%d m" % roundi(d)
	var txt := label if dist_txt == "" else "%s  ·  %s" % [label, dist_txt]
	var tw := _tw(txt, 12, false)
	var pw := tw + 18.0
	var ph := 22.0
	var px := clampf(p.x - pw * 0.5, 8.0, maxf(size.x - pw - 8.0, 8.0))
	var py := p.y + r + 8.0
	if py + ph > size.y - 8.0:
		py = p.y - r - 8.0 - ph
	_panel(Rect2(px, py, pw, ph), Color(col.r, col.g, col.b, 0.5), Color(0.055, 0.046, 0.036, 0.88))
	_text(Vector2(px + 9.0, py + 15.0), txt, 12, IVORY, false)

func _draw_hint(tut: TutorialGuide) -> void:
	var hint := tut.objective_hint()
	if hint == "":
		return
	var tw := _tw(hint, 13, false)
	var w := minf(tw + 34.0, size.x - 80.0)
	var on_foot := Game.player_mode == C.PM_ON_FOOT
	var y := size.y - MARGIN - (196.0 if on_foot else 214.0)
	var rect := Rect2((size.x - w) * 0.5, y, w, 28.0)
	_panel(rect, Color(0.74, 0.58, 0.38, 0.30), Color(0.055, 0.046, 0.036, 0.80))
	draw_rect(Rect2(rect.position.x + 9.0, rect.position.y + 11.0, 5.0, 5.0), AMBER, true)
	_text(Vector2(rect.position.x + 21.0, rect.position.y + 19.0), _fit(hint, 13, w - 32.0, false), 13, DIM, false)

func _draw_comms(call: Dictionary) -> void:
	if call.is_empty():
		return
	var w := minf(660.0, size.x - 60.0)
	var h := 128.0
	var rect := Rect2((size.x - w) * 0.5, size.y - MARGIN - h - 8.0, w, h)
	var col: Color = call.get("color", AMBER) if call.get("color", null) is Color else AMBER
	_panel(rect, Color(col.r, col.g, col.b, 0.65), Color(0.075, 0.061, 0.046, 0.97), col)
	# Pixel monogram portrait.
	var pr := Rect2(rect.position.x + 16.0, rect.position.y + 16.0, 58.0, 58.0)
	draw_rect(pr, Color(col.r * 0.35, col.g * 0.35, col.b * 0.35, 0.95), true)
	draw_rect(pr, Color(col.r, col.g, col.b, 0.85), false, 2.0)
	var nm := str(call.get("name", "Contact"))
	var initials_ := _initials(nm)
	_text_centered(pr.position.x + pr.size.x * 0.5, pr.position.y + 38.0, initials_, 22, Color(col.r, col.g, col.b, 1.0), true)
	# Name / role + line.
	var tx := rect.position.x + 88.0
	var tw := w - 108.0
	_text(Vector2(tx, rect.position.y + 27.0), nm.to_upper(), 16, col, true)
	_text(Vector2(tx + _tw(nm.to_upper(), 16, true) + 10.0, rect.position.y + 27.0), str(call.get("role", "")).to_upper(), 11, DIM, false)
	var line := str(call.get("line", ""))
	draw_multiline_string(_font, Vector2(tx, rect.position.y + 52.0), line, HORIZONTAL_ALIGNMENT_LEFT, tw, 15, 2, IVORY)
	var idx := int(call.get("line_index", 0)) + 1
	var cnt := int(call.get("line_count", 1))
	var foot := "[F] / Click: continue" if idx < cnt else "[F] / Click: done"
	_text_right(Vector2(rect.end.x - 16.0, rect.end.y - 13.0), "%s   (%d/%d)" % [foot, idx, cnt], 11, FAINT, false)

func _intro_layout() -> Rect2:
	var w := minf(680.0, size.x - 80.0)
	var h := 356.0
	return Rect2((size.x - w) * 0.5, (size.y - h) * 0.5, w, h)

func _layout_intro() -> void:
	var p := _intro_layout()
	_begin_rect = Rect2(p.position.x + 40.0, p.end.y - 68.0, 190.0, 42.0)
	_skip_rect = Rect2(p.position.x + 246.0, p.end.y - 68.0, 140.0, 42.0)

func _draw_intro() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), Color(0.045, 0.036, 0.026, 0.72), true)
	_layout_intro()
	var p := _intro_layout()
	_panel(p, Color(0.74, 0.58, 0.38, 0.55), Color(0.085, 0.069, 0.051, 0.985), AMBER)
	var x := p.position.x + 40.0
	var w := p.size.x - 80.0
	draw_string(UiTheme.display_font(), Vector2(x, p.position.y + 54.0), "SALVAGE GUILD ONBOARDING", HORIZONTAL_ALIGNMENT_LEFT, -1.0, 38, Color(1.0, 0.83, 0.58, 1.0))
	draw_line(Vector2(x, p.position.y + 76.0), Vector2(x + w, p.position.y + 76.0), Color(0.74, 0.58, 0.38, 0.28), 1.0)
	var lines := [
		"You wake in the cockpit of a Guild loaner Pathfinder, in orbit off Meridian Station.",
		"Mara Voss has a licence for you, a salvage contract, and a lead on a Lanternkeeper signal.",
		"Follow her calls and the amber markers: each lesson takes one action, then gets out of your way.",
		"Fly, walk your ship, scavenge, refine, refit, fight, board and hire a crew. Controls: H at any time.",
	]
	var ly := p.position.y + 100.0
	for l: String in lines:
		draw_multiline_string(_font, Vector2(x, ly), l, HORIZONTAL_ALIGNMENT_LEFT, w, 14, 2, IVORY)
		ly += 32.0
	# BEGIN button (amber primary).
	var bs := UiTheme.row_style(AMBER, Color(1.0, 0.9, 0.7, 1.0), 6, 1)
	draw_style_box(bs, _begin_rect)
	_text_centered(_begin_rect.position.x + _begin_rect.size.x * 0.5, _begin_rect.position.y + 27.0, "BEGIN  [Enter]", 15, UiTheme.TEXT_DARK, true)
	var ss := UiTheme.row_style(Color(0.08, 0.064, 0.048, 0.9), Color(AMBER.r, AMBER.g, AMBER.b, 0.36), 3, 1)
	draw_style_box(ss, _skip_rect)
	_text_centered(_skip_rect.position.x + _skip_rect.size.x * 0.5, _skip_rect.position.y + 27.0, "SKIP  [Esc]", 14, DIM, false)

func _controls_rows(tut: TutorialGuide) -> Array:
	# [group, key, label, feature]
	var rows: Array = [
		["PILOTING", "W / S", "Fly forward / reverse (no flip)", ""],
		["PILOTING", "Q / E", "Strafe sideways", ""],
		["PILOTING", "A / D", "Rotate hull (turn only)", ""],
		["PILOTING", "Space", "Brake (stop drift)", ""],
		["PILOTING", "Shift", "Boost", ""],
		["PILOTING", "Mouse + LMB", "Aim turrets & fire (or 1-9)", ""],
		["PILOTING", "F", "Dock / station services / interact", ""],
		["PILOTING", "U", "Undock", ""],
		["PILOTING", "V", "Walk your ship (when docked)", ""],
		["PILOTING", "L", "Land / take off", ""],
		["PILOTING", "R", "Scan target", "scan"],
		["PILOTING", "Tab", "Cycle targets", "targeting"],
		["PILOTING", "T", "Tactical map", "tactical"],
		["PILOTING", "M", "Galaxy map", "galaxy_map"],
		["PILOTING", "B", "Ship builder", "builder"],
		["ON FOOT", "W A S D", "Move", ""],
		["ON FOOT", "Shift / Ctrl", "Sprint / sneak", ""],
		["ON FOOT", "Mouse + LMB", "Shoot", ""],
		["ON FOOT", "R / V / G", "Reload / melee / gadget", ""],
		["ON FOOT", "Space", "Pause-and-aim", ""],
		["ON FOOT", "F", "Interact / loot / hack doors", ""],
		["ON FOOT", "Hold RMB", "Mine ore (on a planet)", ""],
		["ON FOOT", "Scroll", "Zoom in on doors, bunks & crew", ""],
		["ON FOOT", "B / U", "Build base mode / base panel", "bases"],
		["SHIP & MENUS", "I", "Inventory & crafting", ""],
		["SHIP & MENUS", "C", "Crew & autopilot", "crew"],
		["SHIP & MENUS", "J", "Logbook", "logbook"],
		["SHIP & MENUS", "K", "Decipher ruins", "logbook"],
		["SHIP & MENUS", "Esc", "Pause", ""],
		["SHIP & MENUS", "H", "This controls sheet", ""],
	]
	if tut == null:
		return rows
	var out: Array = []
	for r_v: Variant in rows:
		var r: Array = r_v
		var feat := str(r[3])
		if feat == "" or tut.feature_unlocked(feat):
			out.append(r)
	return out

func _draw_controls(tut: TutorialGuide) -> void:
	draw_rect(Rect2(Vector2.ZERO, size), Color(0.03, 0.024, 0.018, 0.62), true)
	var w := minf(820.0, size.x - 60.0)
	var h := minf(610.0, size.y - 60.0)
	_controls_panel = Rect2((size.x - w) * 0.5, (size.y - h) * 0.5, w, h)
	_panel(_controls_panel, Color(0.74, 0.58, 0.38, 0.55), Color(0.085, 0.069, 0.051, 0.985), AMBER)
	var p := _controls_panel
	draw_string(UiTheme.display_font(), Vector2(p.position.x + 28.0, p.position.y + 44.0), "CONTROLS", HORIZONTAL_ALIGNMENT_LEFT, -1.0, 36, Color(1.0, 0.83, 0.58, 1.0))
	_text_right(Vector2(p.end.x - 28.0, p.position.y + 36.0), "H / Esc / click to close", 12, FAINT, false)
	draw_line(Vector2(p.position.x + 28.0, p.position.y + 48.0), Vector2(p.end.x - 28.0, p.position.y + 48.0), Color(0.74, 0.58, 0.38, 0.3), 1.0)
	var rows := _controls_rows(tut)
	# Split into two balanced columns.
	var half := int(ceil(float(rows.size()) / 2.0))
	var col_w := (p.size.x - 72.0) / 2.0
	for i in rows.size():
		var r: Array = rows[i]
		var col := 0 if i < half else 1
		var row := i if col == 0 else i - half
		var x := p.position.x + 28.0 + float(col) * (col_w + 16.0)
		var y := p.position.y + 78.0 + float(row) * 22.0
		_text(Vector2(x, y), str(r[1]), 12, AMBER, true)
		_text(Vector2(x + 118.0, y), str(r[2]), 12, IVORY, false)
	_text(Vector2(p.position.x + 28.0, p.end.y - 34.0), CONTROLS_FOOTER_1, 11, DIM, false)
	_text(Vector2(p.position.x + 28.0, p.end.y - 18.0), CONTROLS_FOOTER_2, 11, FAINT, false)

func _draw_crew_panel() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), Color(0.03, 0.024, 0.018, 0.62), true)
	var w := minf(760.0, size.x - 60.0)
	var h := minf(560.0, size.y - 60.0)
	var p := Rect2((size.x - w) * 0.5, (size.y - h) * 0.5, w, h)
	_panel(p, Color(0.74, 0.58, 0.38, 0.55), Color(0.085, 0.069, 0.051, 0.985), AMBER)
	draw_string(UiTheme.display_font(), Vector2(p.position.x + 28.0, p.position.y + 44.0), "SHIP CREW", HORIZONTAL_ALIGNMENT_LEFT, -1.0, 36, Color(1.0, 0.83, 0.58, 1.0))
	_text_right(Vector2(p.end.x - 28.0, p.position.y + 36.0), "C / Esc / click to close", 12, FAINT, false)
	draw_line(Vector2(p.position.x + 28.0, p.position.y + 48.0), Vector2(p.end.x - 28.0, p.position.y + 48.0), Color(0.74, 0.58, 0.38, 0.3), 1.0)
	var sc: ShipCrew = null
	if Game.has_meta("ship_crew"):
		var scv: Variant = Game.get_meta("ship_crew")
		if scv is ShipCrew and is_instance_valid(scv):
			sc = scv as ShipCrew
	if sc == null:
		_text(Vector2(p.position.x + 28.0, p.position.y + 84.0), "Crew roster unavailable.", 14, DIM, false)
		return
	var y := p.position.y + 78.0
	var x := p.position.x + 28.0
	var cw := p.size.x - 56.0
	for rid: String in sc.role_ids():
		var info := sc.role_info(rid)
		var has := sc.has_role(rid)
		var col := sc.role_color(rid)
		draw_rect(Rect2(x, y - 11.0, 4.0, 42.0), Color(col.r, col.g, col.b, 0.9 if has else 0.25), true)
		var head := sc.role_title(rid).to_upper()
		if has:
			head += "  ·  %s" % str(sc.member(rid).get("name", ""))
		_text(Vector2(x + 14.0, y + 4.0), head, 15, col if has else FAINT, true)
		var status := ""
		if has:
			status = "ABOARD"
			if rid == "pilot":
				status = "AUTOPILOT: %s" % (sc.destination_label() if sc.autopilot_active() else ("paused" if sc.has_custom_destination() else "awaiting waypoint"))
			elif rid == "gunner":
				status = "AUTO-FIRE"
		else:
			status = "Hire: %d cr at Station Services → Crew Office" % sc.role_cost(rid)
		_text_right(Vector2(x + cw, y + 4.0), status, 11, GREEN if has else FAINT, false)
		_text(Vector2(x + 14.0, y + 23.0), str(info.get("summary", "")), 12, DIM if has else FAINT, false)
		y += 58.0
	_text(Vector2(x, p.end.y - 18.0), "Buffs apply while the specialist is aboard. Talk to them on foot (F) to toggle or ask.", 11, FAINT, false)

# --- text helpers -----------------------------------------------------------------------------

func _fit(text: String, font_size: int, width: float, bold: bool) -> String:
	var f: Font = _font_bold if bold else _font
	if f.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size).x <= width:
		return text
	var t := text
	while t.length() > 3 and f.get_string_size(t + "…", HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size).x > width:
		t = t.substr(0, t.length() - 1)
	return t + "…"

func _initials(nm: String) -> String:
	var parts := nm.split(" ", false)
	if parts.is_empty():
		return "?"
	if parts.size() == 1:
		return str(parts[0]).substr(0, 2).to_upper()
	return (str(parts[0]).substr(0, 1) + str(parts[1]).substr(0, 1)).to_upper()

func _tw(text: String, font_size: int, bold: bool = false) -> float:
	var f: Font = _font_bold if bold else _font
	return f.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size).x

func _text(pos: Vector2, text: String, font_size: int, color: Color, bold: bool) -> void:
	draw_string(_font_bold if bold else _font, pos, text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size, color)

func _text_right(pos: Vector2, text: String, font_size: int, color: Color, bold: bool) -> void:
	var f: Font = _font_bold if bold else _font
	var w := f.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size).x
	draw_string(f, Vector2(pos.x - w, pos.y), text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size, color)

func _text_centered(cx: float, baseline: float, text: String, font_size: int, color: Color, bold: bool) -> void:
	var f: Font = _font_bold if bold else _font
	var w := f.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size).x
	draw_string(f, Vector2(cx - w * 0.5, baseline), text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size, color)
