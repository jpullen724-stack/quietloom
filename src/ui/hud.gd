class_name Hud
extends Control
## Custom-drawn flight HUD: ship status (hull, shield, power, heat, fuel), speed + velocity
## direction indicator, 12-slot binding bar, toast stack, aim cursor and a compact controls hint.
## Lives in the HUD layer (root viewport). Reads live vessel values every frame; ship panels are
## hidden when there is no piloted vessel.

const EV_TOAST := "toast"
const HudIcons := preload("res://src/ui/hud_icons.gd")

const MARGIN := 24.0
const STATUS_W := 392.0
const STATUS_H := 204.0
const SPEED_W := 240.0
const SPEED_H := 122.0
const SLOT_W := 58.0
const SLOT_H := 70.0
const SLOT_GAP := 6.0
const HINT_W := 268.0
const HINT_LINE_H := 20.0
const HINT_FONT := 13
const HULL_SEGMENTS := 24
const TOAST_W := 440.0
const TOAST_FONT := 15
const TOAST_MAX := 4
const TARGET_W := 336.0
const TARGET_H := 118.0
const RADAR_R := 90.0
# --- on-foot HUD ---
const OF_PANEL_W := 392.0
const OF_STATUS_H := 150.0
const OF_WEAPON_W := 316.0
const OF_WEAPON_H := 160.0
const OF_GADGET_SIZE := 44.0
const PROMPT_FONT := 19
const DETECT_R := 22.0
const OF_HINT_W := 340.0
const DOCK_BANNER_TIME := 4.2

const TEAM_COLORS: Dictionary = {
	C.TEAM_PLAYER: Color(0.24, 0.86, 0.80, 1.0),
	C.TEAM_MERIDIAN: Color(0.38, 0.76, 0.98, 1.0),
	C.TEAM_PIRATE: Color(0.98, 0.38, 0.32, 1.0),
	C.TEAM_VAEL: Color(0.72, 0.56, 0.98, 1.0),
	C.TEAM_KORRUN: Color(1.0, 0.62, 0.30, 1.0),
	C.TEAM_SWARM: Color(0.72, 0.90, 0.32, 1.0),
	C.TEAM_NEUTRAL: Color(0.68, 0.73, 0.77, 1.0),
}

var speed: float = 0.0
var show_hint: bool = true
var toasts: Array[Toast] = []

var _time: float = 0.0
var _font: Font = null
var _styles_ready: bool = false
var _panel_style: StyleBoxFlat = null
var _hint_style: StyleBoxFlat = null
var _slot_style: StyleBoxFlat = null
var _slot_active_style: StyleBoxFlat = null
var _slot_pressed_style: StyleBoxFlat = null
var _toast_style: StyleBoxFlat = null
var _prompt_style: StyleBoxFlat = null
var _prompt_alt_style: StyleBoxFlat = null
var _cursor_hidden: bool = false
var _slot_parts: Array = []        # slot index -> Array[Dictionary] {def, toggle}
var _slot_scratch: Array = []      # reusable per-slot arrays
var _target_state: Targeting.TargetState = null
var _trail: SignalTrail = null
var _redraw_t: float = 0.0
const REDRAW_INTERVAL := 1.0 / 30.0   # immediate-mode HUD redraws at 30 Hz, not every render frame
var _dock_banner_name: String = ""
var _dock_banner_t: float = 0.0

# On-foot detection indicator (fed by Ev "detection" {character, level, state[, by]}).
var detection_level: float = 0.0
var detection_state: String = "unaware"
var _det_sources: Array[Dictionary] = []   # {character, level, state, age}
var _det_last_time: float = -100.0

func _init() -> void:
	for i in C.BIND_SLOTS:
		_slot_scratch.append([])
		_slot_parts.append([])

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	focus_mode = Control.FOCUS_NONE
	_font = UiTheme.font(false)
	_ensure_styles()
	Ev.on(EV_TOAST, _on_toast)
	Ev.on("detection", _on_detection)
	Ev.on("docked", _on_docked_banner)
	Ev.on("undocked", _on_undocked_banner)
	if _target_state == null:
		_target_state = Targeting.TargetState.new()
		_target_state.name = "TargetState"
		add_child(_target_state)
	_trail = SignalTrail.new()
	_trail.name = "SignalTrail"
	add_child(_trail)
	_trail.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

## Progressive disclosure: widgets unlock with tutorial chapters. Without a tutorial manager
## (arena sandbox, legacy tests/tools) everything is shown. Skipping/finishing the tutorial
## unlocks all features too.
func _feature(feature: String) -> bool:
	if not Game.has_meta("tutorial"):
		return true
	var t_v: Variant = Game.get_meta("tutorial")
	if t_v == null or not is_instance_valid(t_v) or not (t_v as Object).has_method("feature_unlocked"):
		return true
	return bool((t_v as Object).call("feature_unlocked", feature))

func _tutorial_active() -> bool:
	if not Game.has_meta("tutorial"):
		return false
	var t_v: Variant = Game.get_meta("tutorial")
	return t_v != null and is_instance_valid(t_v)

## The player's targeting state node (Tab cycles hostile vessels in sensor range).
func target_state() -> Targeting.TargetState:
	return _target_state

## The currently selected target, or null when there is none / it is no longer valid.
func current_target() -> Vessel:
	if _target_state == null:
		return null
	var t: Vessel = _target_state.target
	if t != null and is_instance_valid(t) and not t.is_queued_for_deletion() and t.design != null:
		return t
	return null

func _exit_tree() -> void:
	Ev.off(EV_TOAST, _on_toast)
	Ev.off("detection", _on_detection)
	Ev.off("docked", _on_docked_banner)
	Ev.off("undocked", _on_undocked_banner)
	if _cursor_hidden:
		_cursor_hidden = false
		if DisplayServer.get_name() != "headless":
			Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)

func _ensure_styles() -> void:
	if _styles_ready:
		return
	_styles_ready = true
	# Warm stamped-instrument panels matching UiTheme's salvager datapad palette.
	_panel_style = UiTheme.panel_style(UiTheme.BG_PANEL, UiTheme.BORDER, 1, 1)
	_hint_style = UiTheme.panel_style(Color(UiTheme.BG_PANEL.r, UiTheme.BG_PANEL.g, UiTheme.BG_PANEL.b, 0.68), Color(UiTheme.BORDER.r, UiTheme.BORDER.g, UiTheme.BORDER.b, 0.24), 1, 1)
	_slot_style = UiTheme.panel_style(Color(0.035, 0.026, 0.018, 0.80), Color(UiTheme.BORDER.r, UiTheme.BORDER.g, UiTheme.BORDER.b, 0.16), 1, 0)
	_slot_active_style = UiTheme.panel_style(Color(0.10, 0.07, 0.035, 0.88), Color(UiTheme.AMBER.r, UiTheme.AMBER.g, UiTheme.AMBER.b, 0.40), 1, 0)
	_slot_pressed_style = UiTheme.panel_style(Color(0.24, 0.16, 0.06, 0.92), UiTheme.AMBER, 1, 0)
	_toast_style = UiTheme.panel_style(Color(UiTheme.BG_DEEP.r, UiTheme.BG_DEEP.g, UiTheme.BG_DEEP.b, 0.90), Color(UiTheme.AMBER.r, UiTheme.AMBER.g, UiTheme.AMBER.b, 0.45), 1, 1)
	_prompt_style = UiTheme.panel_style(Color(0.045, 0.034, 0.022, 0.90), Color(UiTheme.AMBER.r, UiTheme.AMBER.g, UiTheme.AMBER.b, 0.25), 1, 1)
	_prompt_alt_style = UiTheme.panel_style(Color(UiTheme.BG_PANEL.r, UiTheme.BG_PANEL.g, UiTheme.BG_PANEL.b, 0.82), Color(UiTheme.BORDER.r, UiTheme.BORDER.g, UiTheme.BORDER.b, 0.42), 1, 1)

# --- events / public helpers ----------------------------------------------------------------

func _on_toast(data: Dictionary) -> void:
	add_toast(str(data.get("text", "")), str(data.get("kind", "info")))

## Docking banner: names the vessel/station the player just clamped onto for a few seconds.
func _on_docked_banner(data: Dictionary) -> void:
	var tv: Variant = data.get("target", null)
	if tv == null or not is_instance_valid(tv) or not (tv is Vessel):
		return
	var t := tv as Vessel
	var nm := str(t.get_meta("station_name", ""))
	if nm == "" and t.design != null:
		nm = t.design.name
	if nm == "":
		nm = "Vessel"
	_dock_banner_name = nm
	_dock_banner_t = DOCK_BANNER_TIME

func _on_undocked_banner(_data: Dictionary) -> void:
	_dock_banner_t = 0.0

func _dock_partner_info() -> Dictionary:
	var out := {"docked": false, "name": "", "station": false}
	if Game.player == null or not is_instance_valid(Game.player):
		return out
	var pv: Variant = Game.player.get("vessel")
	if pv == null or not is_instance_valid(pv) or not (pv is Vessel):
		return out
	var v := pv as Vessel
	var bv: Variant = Game.player.get("boarding")
	if bv != null and is_instance_valid(bv) and bv is Boarding and (bv as Boarding).is_docking():
		return out
	if not Boarding.is_docked(v):
		return out
	for lv: Vessel in Boarding.linked_vessels(v, false):
		if lv == null or not is_instance_valid(lv):
			continue
		var nm := str(lv.get_meta("station_name", ""))
		if nm == "" and lv.design != null:
			nm = lv.design.name
		if nm == "":
			nm = "Vessel"
		out["docked"] = true
		out["name"] = nm
		out["station"] = Inventory.is_station(lv)
		return out
	return out

## Test/tooling snapshot of the docked HUD state: {docked, name, station, banner_visible, banner_name, banner_remaining}.
func docked_status() -> Dictionary:
	var info := _dock_partner_info()
	info["banner_visible"] = _dock_banner_t > 0.0 and _dock_banner_name != ""
	info["banner_name"] = _dock_banner_name
	info["banner_remaining"] = _dock_banner_t
	return info

func add_toast(text: String, kind: String = "info") -> void:
	if text.strip_edges() == "":
		return
	# Identical live messages fold into one log line with a repeat counter.
	for i in range(toasts.size() - 1, maxi(-1, toasts.size() - 1 - TOAST_MAX), -1):
		var prev: Toast = toasts[i]
		if prev.text == text and not prev.is_expired():
			prev.kind = Toast._clean_kind(kind)
			prev.repeat()
			toasts.remove_at(i)
			toasts.append(prev)
			return
	toasts.append(Toast.new(text, kind))
	while toasts.size() > 24:
		toasts.remove_at(0)

func toggle_hint() -> void:
	show_hint = not show_hint

## Current speed of the piloted vessel in px/s (0 when there is no vessel).
func current_speed() -> float:
	return speed

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey:
		var ke := event as InputEventKey
		if ke.pressed and not ke.echo and ke.physical_keycode == KEY_H:
			# While the guide layer is active it owns H (controls reference overlay).
			if _tutorial_active():
				return
			if is_inside_tree() and not get_tree().paused:
				toggle_hint()
				if get_viewport() != null:
					get_viewport().set_input_as_handled()

# --- per-frame ------------------------------------------------------------------------------

func _process(delta: float) -> void:
	_time += delta
	var v := _current_vessel()
	for i in range(toasts.size() - 1, -1, -1):
		toasts[i].age += delta
		if toasts[i].is_expired():
			toasts.remove_at(i)
	if _dock_banner_t > 0.0:
		_dock_banner_t = maxf(0.0, _dock_banner_t - delta)
		if _dock_banner_t <= 0.0 or not bool(_dock_partner_info().get("docked", false)):
			_dock_banner_t = 0.0
	if v != null:
		speed = v.linear_velocity.length()
	else:
		speed = 0.0
	_tick_detection(delta)
	_update_os_cursor(v)
	if _trail != null and is_instance_valid(_trail):
		_trail.visible = _feature("signal_trail")
	# Redraw at full frame rate under normal load so the custom aim cursor, target brackets,
	# and floating world tags stay silky-smooth at high refresh rates; only throttle under
	# sustained adaptive perf load (tier >= 2).
	var tier: int = Settings.get_perf_tier() if Settings.has_method("get_perf_tier") else 0
	if tier < 2:
		_redraw_t = 0.0
		queue_redraw()
	else:
		_redraw_t -= delta
		if _redraw_t <= 0.0:
			_redraw_t = REDRAW_INTERVAL
			queue_redraw()

func _update_os_cursor(v: Vessel) -> void:
	if DisplayServer.get_name() == "headless":
		return
	var mode: int = Game.player_mode
	var want_hidden: bool = ((v != null and mode == C.PM_PILOT) or (mode == C.PM_ON_FOOT and Game.player != null and is_instance_valid(Game.player)))
	want_hidden = want_hidden and is_inside_tree() and not get_tree().paused
	if want_hidden != _cursor_hidden:
		_cursor_hidden = want_hidden
		Input.set_mouse_mode(Input.MOUSE_MODE_HIDDEN if want_hidden else Input.MOUSE_MODE_VISIBLE)

# --- on-foot state helpers / detection events --------------------------------------------------

func _onfoot_player() -> OnFootPlayer:
	if Game.player == null or not is_instance_valid(Game.player):
		return null
	var pv: Variant = Game.player.get("onfoot")
	if pv != null and is_instance_valid(pv) and pv is OnFootPlayer:
		return pv as OnFootPlayer
	return null

func _onfoot_character() -> Character:
	var ofp := _onfoot_player()
	if ofp == null or ofp.character == null or not is_instance_valid(ofp.character):
		return null
	return ofp.character

func _on_detection(data: Dictionary) -> void:
	_det_last_time = _time
	var level: float = clampf(float(data.get("level", 0.0)), 0.0, 1.0)
	var st := str(data.get("state", "unaware"))
	var ch_v: Variant = data.get("character", null)
	var pchar := _onfoot_character()
	if not is_instance_valid(ch_v) or not (ch_v is Character):
		detection_level = level
		detection_state = st
		return
	var ch: Character = ch_v as Character
	if pchar != null and ch == pchar:
		detection_level = level
		detection_state = st
		var src: Character = null
		var by_v: Variant = data.get("by", data.get("source", null))
		if is_instance_valid(by_v) and by_v is Character:
			src = by_v as Character
		if src == null and pchar.vessel != null and is_instance_valid(pchar.vessel):
			var inter: ShipInterior = pchar.vessel.get_interior()
			if inter != null:
				var best := INF
				for o_v: Variant in inter.occupants:
					if is_instance_valid(o_v) and o_v is Character and o_v != pchar:
						var oc: Character = o_v as Character
						if oc.alive and oc.vessel == pchar.vessel and C.hostile(C.TEAM_PLAYER, oc.team):
							var dist: float = oc.interior_pos.distance_to(pchar.interior_pos)
							if dist < best:
								best = dist
								src = oc
		if src != null and st != "unaware" and level > 0.01:
			_touch_det_source(src, level, st)
	else:
		# The event names another character (e.g. a crew member being noticed): use it as a source.
		if pchar != null and ch.vessel == pchar.vessel and ch.alive and C.hostile(C.TEAM_PLAYER, ch.team):
			if st == "unaware" or level <= 0.01:
				_remove_det_source(ch)
			else:
				_touch_det_source(ch, level, st)
			if st != "unaware":
				if level >= detection_level:
					detection_level = level
				if st == "alert" or detection_state == "unaware" or detection_state == "suspicious":
					detection_state = st

func _touch_det_source(c: Character, level: float, st: String) -> void:
	for i in _det_sources.size():
		var s: Dictionary = _det_sources[i]
		if s.get("character") == c and is_instance_valid(s.get("character")):
			s["level"] = level
			s["state"] = st
			s["age"] = 0.0
			return
	_det_sources.append({"character": c, "level": level, "state": st, "age": 0.0})

func _remove_det_source(c: Character) -> void:
	for i in range(_det_sources.size() - 1, -1, -1):
		if _det_sources[i].get("character") == c:
			_det_sources.remove_at(i)

func _tick_detection(delta: float) -> void:
	for i in range(_det_sources.size() - 1, -1, -1):
		var s: Dictionary = _det_sources[i]
		s["age"] = float(s["age"]) + delta
		if float(s["age"]) > 0.75 or not is_instance_valid(s.get("character")):
			_det_sources.remove_at(i)
	if _time - _det_last_time > 1.0:
		if detection_level > 0.0:
			detection_level = maxf(0.0, detection_level - delta * 0.35)
		if detection_level <= 0.02:
			detection_level = 0.0
			detection_state = "unaware"
		elif detection_state == "alert" and detection_level < 0.25:
			detection_state = "suspicious"
		elif detection_state == "suspicious" and detection_level < 0.08:
			detection_state = "unaware"
	if _det_sources.is_empty() and detection_level <= 0.02:
		detection_state = "unaware"

func _current_vessel() -> Vessel:
	if Game.player == null or not is_instance_valid(Game.player):
		return null
	var pv: Variant = Game.player.get("vessel")
	if pv != null and is_instance_valid(pv) and pv is Vessel:
		return pv as Vessel
	return null

func _hull_fraction(v: Vessel) -> float:
	if v.design == null:
		return 0.0
	var cur := 0.0
	var mx := 0.0
	for uid_v: Variant in v.design.parts:
		var uid: int = int(uid_v)
		mx += v.part_hp_max(uid)
		cur += maxf(v.part_hp(uid), 0.0)
	if mx <= 0.0:
		return 0.0
	return clampf(cur / mx, 0.0, 1.0)

# --- drawing --------------------------------------------------------------------------------

func _draw() -> void:
	_ensure_styles()
	if _font == null:
		_font = UiTheme.font(false)
	# The death screen covers the play area: keep only the toast stack behind it.
	if Game.player != null and is_instance_valid(Game.player):
		var st_v: Variant = Game.player.get("state")
		if st_v is int and int(st_v) == Player.State.DEAD:
			_draw_toasts()
			return
	var on_foot: bool = Game.player_mode == C.PM_ON_FOOT
	var v := _current_vessel()
	if on_foot:
		var ofp := _onfoot_player()
		if ofp != null:
			_draw_onfoot_status(ofp)
			_draw_onfoot_weapon(ofp)
			_draw_mining(ofp)
			_draw_detection(ofp)
			_draw_surface_alert(ofp)
			_draw_crew_tags()
			_draw_base_status(ofp)
			_draw_base_build(ofp)
	else:
		if v != null:
			_draw_status(v)
			_draw_speed(v)
			_draw_bindings(v)
	_draw_supplies(v)
	_draw_crew_strip()
	if _feature("economy_hud"):
		_draw_economy()
	_draw_paim_banner()
	_draw_prompt()
	_draw_docked_status()
	_draw_hint()
	_draw_toasts()
	if on_foot:
		_draw_detection_arcs()
		_draw_cursor()
	elif v != null:
		var tgt := current_target()
		if _feature("targeting"):
			_draw_target_bracket(v, tgt)
		_draw_cursor()
		if _feature("targeting"):
			_draw_target_panel(v, tgt)
		if _feature("radar"):
			_draw_radar(v, tgt)
	if _feature("fleet"):
		_draw_fleet_summary(on_foot)
	if _feature("scan"):
		_draw_scan()

func _draw_status(v: Vessel) -> void:
	var rect := Rect2(MARGIN, size.y - MARGIN - STATUS_H, STATUS_W, STATUS_H)
	draw_style_box(_panel_style, rect)
	UiTheme.draw_plate_deco(self, rect, UiTheme.BRACKET, true, 8.0)
	var x := rect.position.x + 16.0
	var w := rect.size.x - 32.0
	var y := rect.position.y

	var stats: Dictionary = v.stats
	var hull_frac := _hull_fraction(v)
	var hull_pct := int(round(hull_frac * 100.0))
	var hull_col := UiTheme.HULL
	if hull_frac <= 0.25:
		hull_col = UiTheme.RED.lerp(Color(1, 0.75, 0.7, 1.0), 0.5 + 0.5 * sin(_time * 11.0))
	elif hull_frac <= 0.5:
		hull_col = UiTheme.AMBER

	# Title row: ship name + hull percentage.
	var ship_name := "SHIP"
	if v.design != null and v.design.name != "":
		ship_name = v.design.name.to_upper()
	_text_left(Vector2(x, y + 32.0), ship_name, 17, UiTheme.AMBER)
	var hull_txt := "%d%%" % hull_pct
	if hull_frac <= 0.25:
		hull_txt = "%d%%  !" % hull_pct
	_text_right(x + w, y + 32.0, hull_txt, 18, hull_col)
	var hull_tw: float = _font.get_string_size(hull_txt, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 18).x
	HudIcons.draw(self, "hull", Vector2(x + w - hull_tw - 14.0, y + 26.0), 7.5, hull_col)

	# Hull: segmented bar.
	_draw_segmented_bar(Rect2(x, y + 42.0, w, 16.0), hull_frac, hull_col, HULL_SEGMENTS)
	draw_rect(Rect2(x, y + 42.0, w, 16.0), Color(0, 0, 0, 0.35), false, 1.0)

	var row_y := y + 74.0
	var row_step := 31.0

	# Shield
	var sh_cap := float(stats.get("shield_cap", 0.0))
	var sh_frac := 0.0
	var sh_text := "NONE"
	var sh_col := UiTheme.SHIELD
	if sh_cap > 0.0:
		sh_frac = clampf(v.shield / sh_cap, 0.0, 1.0)
		sh_text = "%d / %d" % [roundi(v.shield), roundi(sh_cap)]
		if sh_frac < 0.2:
			sh_col = UiTheme.AMBER
	_draw_meter_row(x, row_y, w, "", sh_text, sh_frac, sh_col, UiTheme.TEXT_DIM, UiTheme.TEXT, "shield")
	row_y += row_step

	# Power (energy / battery) with brownout warning.
	var bat_cap := float(stats.get("battery", 0.0))
	var pw_frac := 0.0
	var pw_text := "NONE"
	var pw_col := UiTheme.TEAL
	var pw_label := ""
	var pw_label_col := UiTheme.TEXT_DIM
	var pw_text_col := UiTheme.TEXT
	var brownout: bool = float(v.power_ratio) < 0.999
	if bat_cap > 0.0:
		pw_frac = clampf(v.energy / bat_cap, 0.0, 1.0)
		pw_text = "%d / %d" % [roundi(v.energy), roundi(bat_cap)]
	if brownout:
		var pulse := 0.6 + 0.4 * sin(_time * 9.0)
		pw_col = Color(UiTheme.AMBER.r, UiTheme.AMBER.g, UiTheme.AMBER.b, pulse)
		pw_label = "BROWNOUT"
		pw_label_col = Color(UiTheme.AMBER.r, UiTheme.AMBER.g, UiTheme.AMBER.b, pulse)
		pw_text_col = UiTheme.AMBER
		if bat_cap <= 0.0:
			pw_text = "BROWNOUT"
	_draw_meter_row(x, row_y, w, pw_label, pw_text, pw_frac, pw_col, pw_label_col, pw_text_col, "power")
	if brownout:
		# Thin amber strip under the power bar drives the warning home even at full energy.
		draw_rect(Rect2(x, row_y + 27.0, w * clampf(float(v.power_ratio), 0.05, 1.0), 2.0), Color(UiTheme.AMBER.r, UiTheme.AMBER.g, UiTheme.AMBER.b, 0.75), true)
	row_y += row_step

	# Heat
	var heat_cap := float(stats.get("heat_cap", 0.0))
	var heat := v.heat
	var overheated := (heat > heat_cap and heat_cap > 0.0) or (heat_cap <= 0.0 and heat > 0.0)
	var heat_frac := 0.0
	if heat_cap > 0.0:
		heat_frac = clampf(heat / heat_cap, 0.0, 1.0)
	var heat_col := UiTheme.HEAT
	var heat_text := "NONE"
	var heat_text_col := UiTheme.TEXT
	var heat_label := ""
	var heat_label_col := UiTheme.TEXT_DIM
	if heat_cap > 0.0:
		heat_text = "%d / %d" % [roundi(heat), roundi(heat_cap)]
	if overheated:
		var hp_pulse := 0.45 + 0.55 * absf(sin(_time * 10.0))
		heat_col = Color(UiTheme.RED.r, UiTheme.RED.g, UiTheme.RED.b, hp_pulse)
		heat_label = ""
		heat_label_col = Color(UiTheme.RED.r, UiTheme.RED.g, UiTheme.RED.b, 0.7 + 0.3 * hp_pulse)
		heat_text = "OVERHEATED"
		heat_text_col = Color(UiTheme.RED.r, UiTheme.RED.g, UiTheme.RED.b, 0.7 + 0.3 * hp_pulse)
		heat_frac = 1.0
	_draw_meter_row(x, row_y, w, heat_label, heat_text, heat_frac, heat_col, heat_label_col, heat_text_col, "heat")
	row_y += row_step

	# Fuel
	var fuel_cap := float(stats.get("fuel_cap", 0.0))
	var fuel := v.fuel
	var fuel_frac := 0.0
	var fuel_text := "NONE"
	var fuel_col := UiTheme.FUEL
	var fuel_text_col := UiTheme.TEXT
	if fuel_cap > 0.0:
		fuel_frac = clampf(fuel / fuel_cap, 0.0, 1.0)
		fuel_text = "%d / %d" % [roundi(fuel), roundi(fuel_cap)]
	if fuel_cap > 0.0 and fuel_frac < 0.15:
		fuel_col = UiTheme.AMBER
		fuel_text_col = UiTheme.AMBER
	_draw_meter_row(x, row_y, w, "", fuel_text, fuel_frac, fuel_col, UiTheme.TEXT_DIM, fuel_text_col, "fuel")

func _draw_meter_row(x: float, y: float, w: float, label: String, value_text: String, frac: float, color: Color, label_col: Color, value_col: Color, icon: String = "") -> void:
	var bx := x
	if icon != "":
		HudIcons.draw(self, icon, Vector2(x + 7.0, y + 13.0), 7.0, Color(color.r, color.g, color.b, maxf(color.a, 0.75)))
		bx = x + 22.0
	if label != "":
		_text_left(Vector2(bx, y + 9.0), label, 13, label_col)
	_text_right(x + w, y + 9.0, value_text, 13, value_col)
	var bar := Rect2(bx, y + 15.0, x + w - bx, 8.0)
	draw_rect(bar, UiTheme.BG_TRACK, true)
	if frac > 0.0:
		var fw := bar.size.x * clampf(frac, 0.0, 1.0)
		draw_rect(Rect2(bar.position.x, bar.position.y, fw, bar.size.y), color, true)
		# Bright leading edge, like a phosphor trace head.
		draw_rect(Rect2(bar.position.x + fw - 2.0, bar.position.y - 1.0, 2.0, bar.size.y + 2.0), color.lightened(0.45), true)

func _draw_segmented_bar(rect: Rect2, frac: float, color: Color, segments: int) -> void:
	var gap := 2.0
	var sw := (rect.size.x - gap * float(segments - 1)) / float(segments)
	var filled_f := clampf(frac, 0.0, 1.0) * float(segments)
	var full := int(floor(filled_f))
	var part := filled_f - float(full)
	for i in segments:
		var sx := rect.position.x + float(i) * (sw + gap)
		draw_rect(Rect2(sx, rect.position.y, sw, rect.size.y), UiTheme.BG_TRACK, true)
		if i < full:
			draw_rect(Rect2(sx, rect.position.y, sw, rect.size.y), color, true)
		elif i == full and part > 0.02:
			draw_rect(Rect2(sx, rect.position.y, sw * part, rect.size.y), color, true)

func _draw_speed(v: Vessel) -> void:
	var hint_h := 0.0 if _tutorial_active() else _hint_height()
	var panel_y := size.y - MARGIN - hint_h - 12.0 - SPEED_H
	var rect := Rect2(size.x - MARGIN - SPEED_W, panel_y, SPEED_W, SPEED_H)
	draw_style_box(_panel_style, rect)
	UiTheme.draw_plate_deco(self, rect, UiTheme.BRACKET, true, 8.0)
	var x := rect.position.x + 16.0
	var y := rect.position.y

	HudIcons.draw(self, "speed", Vector2(x + 7.0, y + 20.0), 6.5, UiTheme.TEXT_DIM)
	var sp := speed
	var num_text := "%d" % roundi(sp)
	var num_col := Color(1.0, 0.83, 0.58, 1.0)
	if sp > 380.0:
		num_col = Color(1.0, 0.95, 0.82, 1.0)
	var dfont := UiTheme.display_font()
	draw_string(dfont, Vector2(x, y + 70.0), num_text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 58, num_col)
	var num_w := dfont.get_string_size(num_text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 58).x
	_text_left(Vector2(x + num_w + 7.0, y + 66.0), "px/s", 14, UiTheme.TEXT_DIM)

	# Velocity direction gauge: the dial's "up" is screen/world -Y; the bright arc marks the
	# ship's nose and the arrow points along the velocity vector.
	var c := Vector2(rect.position.x + rect.size.x - 58.0, y + 60.0)
	var r := 32.0
	draw_circle(c, r, Color(0.035, 0.026, 0.018, 0.85))
	draw_arc(c, r, 0.0, TAU, 40, Color(UiTheme.AMBER.r, UiTheme.AMBER.g, UiTheme.AMBER.b, 0.30), 2.0, true)
	# Facing marker (ship nose direction in world space; rotation 0 faces +X).
	var face := v.global_rotation
	draw_arc(c, r + 1.0, face - 0.30, face + 0.30, 10, UiTheme.TEXT, 3.0, true)
	# Faint crosshair ticks.
	for k in 4:
		var ang := float(k) * PI * 0.5
		var dirv := Vector2(cos(ang), sin(ang))
		draw_line(c + dirv * (r - 5.0), c + dirv * (r - 1.0), Color(1, 1, 1, 0.18), 1.0, true)
	# Velocity arrow.
	if sp > 0.5:
		var vel := v.linear_velocity
		var vdir := vel / sp
		var alen := 24.0 * clampf(sp / 320.0, 0.25, 1.0)
		var tip := c + vdir * alen
		var vcol := UiTheme.TEXT
		if bool(v.control.get("brake", false)):
			vcol = UiTheme.AMBER
		draw_line(c, tip, vcol, 2.6, true)
		var perp := Vector2(-vdir.y, vdir.x)
		var base := tip - vdir * 7.0
		draw_colored_polygon(PackedVector2Array([tip + vdir * 2.0, base + perp * 4.5, base - perp * 4.5]), vcol)
		draw_circle(c, 2.4, Color(1, 1, 1, 0.9))
	else:
		draw_circle(c, 2.2, Color(1, 1, 1, 0.35))

	# Status chips along the bottom of the panel.
	var chip_y := y + rect.size.y - 13.0
	var cx := x
	if v.is_derelict:
		_text_left(Vector2(cx, chip_y), "DERELICT", 13, UiTheme.RED)
		cx += 76.0
	else:
		if bool(v.control.get("boost", false)) and v.fuel > 0.0:
			var pulse := 0.65 + 0.35 * sin(_time * 12.0)
			_text_left(Vector2(cx, chip_y), "BOOST", 13, Color(UiTheme.AMBER.r, UiTheme.AMBER.g, UiTheme.AMBER.b, pulse))
			cx += 62.0
		if bool(v.control.get("brake", false)):
			_text_left(Vector2(cx, chip_y), "BRAKE", 13, UiTheme.TEXT)
			cx += 62.0

## Fills the reusable per-slot binding lists from `v.design` (parts with a `key` naming a
## fire-group slot). Called by the binding bar draw and by the test/tooling helpers below.
func _collect_binding_slots(v: Vessel) -> void:
	for i in C.BIND_SLOTS:
		(_slot_scratch[i] as Array).clear()
	if v == null or v.design == null:
		return
	for uid_v: Variant in v.design.parts:
		var p: Dictionary = v.design.parts[uid_v]
		var key := str(p.get("key", ""))
		if key == "":
			continue
		var idx := Keys.SLOT_ACTIONS.find(key)
		if idx < 0 or idx >= C.BIND_SLOTS:
			continue
		(_slot_scratch[idx] as Array).append({"def": str(p.get("def", "")), "toggle": bool(p.get("toggle", false))})

## Test/tooling: bound entries per binding slot (Array of 12 Arrays of {def, toggle}).
func binding_slots(v: Vessel) -> Array:
	_collect_binding_slots(v)
	var out: Array = []
	for i in C.BIND_SLOTS:
		out.append((_slot_scratch[i] as Array).duplicate())
	return out

## Test/tooling: the icon the binding bar draws for a bound part definition: the part's art
## crop from the baked part atlas (32x32 source rect) with its texture.
func binding_icon(def_id: String) -> Dictionary:
	var tex: Texture2D = Art.part_tex(def_id, 0)
	var src: Rect2 = Art.part_rect(def_id, 0)
	return {"tex": tex, "src": src, "is_part_art": tex != null}

func _draw_bindings(v: Vessel) -> void:
	_collect_binding_slots(v)
	# Only keys that are actually bound are shown: empty slots are noise (the builder lists them).
	var indices: Array[int] = []
	for i in C.BIND_SLOTS:
		if not (_slot_scratch[i] as Array).is_empty():
			indices.append(i)
	if indices.is_empty():
		return
	var total_w := float(indices.size()) * SLOT_W + float(indices.size() - 1) * SLOT_GAP
	var x0 := (size.x - total_w) * 0.5
	var y0 := size.y - MARGIN - SLOT_H
	for order in indices.size():
		var i: int = indices[order]
		var action: String = str(Keys.SLOT_ACTIONS[i])
		var sx := x0 + float(order) * (SLOT_W + SLOT_GAP)
		var r := Rect2(sx, y0, SLOT_W, SLOT_H)
		var parts: Array = _slot_scratch[i]
		var has_parts := not parts.is_empty()
		var pressed := Input.is_action_pressed(action)
		var active := false
		for e_v: Variant in parts:
			if bool((e_v as Dictionary).get("toggle", false)):
				active = true
				break
		var sb := _slot_style
		if pressed:
			sb = _slot_pressed_style
		elif active:
			sb = _slot_active_style
		draw_style_box(sb, r)
		UiTheme.draw_plate_deco(self, r, UiTheme.BRACKET if (active or pressed) else Color(UiTheme.BRACKET.r, UiTheme.BRACKET.g, UiTheme.BRACKET.b, 0.45), false, 5.0)

		# Key cap: inverse-video amber tab while held, amber glyph otherwise.
		var key_text := Keys.label(action)
		var dfont := UiTheme.display_font()
		var kw: float = dfont.get_string_size(key_text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 22).x
		if pressed or active:
			draw_rect(Rect2(sx + (SLOT_W - kw) * 0.5 - 5.0, y0 + 4.0, kw + 10.0, 19.0), UiTheme.AMBER, true)
		var key_col := UiTheme.TEXT_DARK if (pressed or active) else UiTheme.AMBER
		draw_string(dfont, Vector2(sx + (SLOT_W - kw) * 0.5, y0 + 20.0), key_text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 22, key_col)

		if has_parts:
			var first: Dictionary = parts[0]
			var def_id := str(first.get("def", ""))
			var icon: Dictionary = binding_icon(def_id)
			var icon_tex: Texture2D = icon.get("tex", null)
			var icon_src: Rect2 = icon.get("src", Rect2(0, 0, 32, 32))
			if icon_tex != null:
				var isz := Vector2(30.0, 30.0)
				var icon_dst := Rect2(sx + (SLOT_W - isz.x) * 0.5, y0 + 25.0, isz.x, isz.y)
				var tint := Color(1, 1, 1, 1) if (active or pressed) else Color(1.0, 0.96, 0.9, 0.96)
				draw_texture_rect_region(icon_tex, icon_dst, icon_src, tint)
			else:
				var short := UiTheme.short_part_name(def_id)
				var txt_col := Color(1.0, 0.97, 0.9, 1.0) if (active or pressed) else UiTheme.TEXT
				_text_center(sx + SLOT_W * 0.5, y0 + 48.0, short, 12, txt_col)
			if parts.size() > 1:
				var extra := "+%d" % (parts.size() - 1)
				_text_right(sx + SLOT_W - 6.0, y0 + 57.0, extra, 11, UiTheme.AMBER)
		else:
			draw_circle(Vector2(sx + SLOT_W * 0.5, y0 + 41.0), 1.6, UiTheme.TEXT_FAINT)

func _hint_height() -> float:
	return 4.0 * HINT_LINE_H + 18.0

func _draw_hint() -> void:
	# The NPC tutorial/guide layer provides one contextual hint line and a full Controls overlay
	# on H, so the old 4-line static cheat sheet is hidden during guided play.
	if _tutorial_active():
		return
	if not show_hint:
		return
	var h := _hint_height()
	var on_foot: bool = Game.player_mode == C.PM_ON_FOOT
	var hint_w: float = OF_HINT_W if on_foot else HINT_W
	var rect := Rect2(size.x - MARGIN - hint_w, size.y - MARGIN - h, hint_w, h)
	draw_style_box(_hint_style, rect)
	var x := rect.position.x + 14.0
	var y := rect.position.y + 10.0
	var key_col := UiTheme.TEAL
	var d_col := UiTheme.TEXT_DIM
	if on_foot:
		var ofp_hint := _onfoot_player()
		var surface_hint: bool = ofp_hint != null and ofp_hint.is_surface_outside()
		var eva_hint: bool = ofp_hint != null and ch_is_eva(ofp_hint)
		var wasd: String = Keys.label("move_up") + Keys.label("move_left") + Keys.label("move_down") + Keys.label("move_right")
		if eva_hint:
			_hint_line(x, y, [[wasd, "drift"], [Keys.label("sprint"), "boost"], [Keys.label("sneak"), "brake"]], key_col, d_col)
			y += HINT_LINE_H
			_hint_line(x, y, [[Keys.label("interact"), "re-enter at hatch"], [Keys.label("inventory"), "inventory"], ["Esc", "pause"]], key_col, d_col)
			return
		_hint_line(x, y, [[wasd, "move"], [Keys.label("sprint"), "sprint"], [Keys.label("sneak"), "sneak"]], key_col, d_col)
		y += HINT_LINE_H
		if surface_hint:
			_hint_line(x, y, [[Keys.label("fire"), "fire"], [Keys.label("reload"), "reload"], [Keys.label("melee"), "melee"]], key_col, d_col)
			y += HINT_LINE_H
			_hint_line(x, y, [[Keys.label("interact"), "harvest / loot / board"], [Keys.label("aim"), "mine"], [Keys.label("builder"), "base"]], key_col, d_col)
			y += HINT_LINE_H
			_hint_line(x, y, [["7/8/9", "medkit / O2 / cell"], [Keys.label("inventory"), "inventory"], ["Esc", "pause"]], key_col, d_col)
		else:
			var stowed_hint: bool = ofp_hint != null and ofp_hint.weapons_stowed()
			_hint_line(x, y, [[Keys.label("fire"), "stowed (safe zone)" if stowed_hint else "fire"], [Keys.label("reload"), "reload"], [Keys.label("melee"), "melee"]], key_col, d_col)
			y += HINT_LINE_H
			_hint_line(x, y, [[Keys.label("gadget"), "gadget"], [Keys.label("aim"), "cycle"], ["1-4", "weapon"]], key_col, d_col)
			y += HINT_LINE_H
			_hint_line(x, y, [[Keys.label("interact"), "use / hack"], [Keys.label("pause_aim"), "pause-aim"], ["Esc", "pause"]], key_col, d_col)
		return
	# Each line: key labels in teal, descriptions in dim grey.
	_hint_line(x, y, [[Keys.label("thrust_fwd") + "/" + Keys.label("thrust_back"), "thrust"], [Keys.label("turn_left") + "/" + Keys.label("turn_right"), "turn"]], key_col, d_col)
	y += HINT_LINE_H
	_hint_line(x, y, [[Keys.label("strafe_left") + "/" + Keys.label("strafe_right"), "strafe"], [Keys.label("boost"), "boost"]], key_col, d_col)
	y += HINT_LINE_H
	_hint_line(x, y, [[Keys.label("brake"), "brake"], [Keys.label("builder"), "builder"]], key_col, d_col)
	y += HINT_LINE_H
	_hint_line(x, y, [[Keys.label("pause"), "pause"], ["H", "hide hints"]], key_col, d_col)

func _hint_line(x: float, y: float, pairs: Array, key_col: Color, desc_col: Color) -> void:
	var cx := x
	var baseline := y + float(HINT_FONT) + 1.0
	for pair_v: Variant in pairs:
		var pair: Array = pair_v
		var key_text := str(pair[0])
		var desc := str(pair[1])
		_text_left(Vector2(cx, baseline), key_text, HINT_FONT, key_col)
		cx += _font.get_string_size(key_text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, HINT_FONT).x + 5.0
		_text_left(Vector2(cx, baseline), desc, HINT_FONT, desc_col)
		cx += _font.get_string_size(desc, HORIZONTAL_ALIGNMENT_LEFT, -1.0, HINT_FONT).x + 16.0

func _draw_toasts() -> void:
	if toasts.is_empty():
		return
	# Terminal log: unboxed lines typed in at the right edge, newest on top. A kind-coloured
	# prompt glyph carries the meaning; repeats fold into one line with an xN counter.
	var right := size.x - MARGIN
	var y := MARGIN + (112.0 if _tutorial_active() else 0.0)
	var fs := TOAST_FONT
	var max_text_w := TOAST_W - 30.0
	var shown := 0
	for i in range(toasts.size() - 1, -1, -1):
		if shown >= TOAST_MAX:
			break
		var t: Toast = toasts[i]
		var a := t.alpha()
		if a <= 0.01:
			continue
		var col := t.color()
		var full := t.text
		var one_w: float = _font.get_string_size(full, HORIZONTAL_ALIGNMENT_LEFT, -1.0, fs).x
		var text_w := minf(one_w + 2.0, max_text_w)
		var measured: Vector2 = _font.get_multiline_string_size(full, HORIZONTAL_ALIGNMENT_LEFT, text_w, fs, 3)
		var h := maxf(measured.y, float(fs) + 4.0) + 8.0
		var tag := ("x%d" % t.count) if t.count > 1 else ""
		var tag_w := 0.0
		if tag != "":
			tag_w = _font.get_string_size(tag, HORIZONTAL_ALIGNMENT_LEFT, -1.0, fs - 2).x + 10.0
		var box_w := 22.0 + text_w + tag_w + 8.0
		var slide := (1.0 - t.slide_in()) * 18.0
		var x := right - box_w + slide
		# Faint smoked backing so lines stay legible over explosions; no border, no card.
		draw_rect(Rect2(x, y, box_w, h), Color(0.02, 0.014, 0.008, 0.46 * a), true)
		draw_rect(Rect2(right - 2.0 + slide, y + 3.0, 2.0, h - 6.0), Color(col.r, col.g, col.b, 0.85 * a), true)
		var base_y := y + 4.0 + float(fs)
		_text_left(Vector2(x + 6.0, base_y), ">", fs, Color(col.r, col.g, col.b, a))
		var tcol := UiTheme.TEXT if t.kind == "info" else col.lerp(UiTheme.TEXT, 0.45)
		var n := t.revealed_chars()
		var typed := full.substr(0, n)
		draw_multiline_string(_font, Vector2(x + 22.0, base_y), typed, HORIZONTAL_ALIGNMENT_LEFT, text_w, fs, 3, Color(tcol.r, tcol.g, tcol.b, a))
		if n < full.length() and measured.y <= float(fs) * 1.6:
			var cw: float = _font.get_string_size(typed, HORIZONTAL_ALIGNMENT_LEFT, -1.0, fs).x
			draw_rect(Rect2(x + 23.0 + cw, base_y - float(fs) + 3.0, 7.0, float(fs) - 1.0), Color(UiTheme.AMBER.r, UiTheme.AMBER.g, UiTheme.AMBER.b, 0.9 * a), true)
		if tag != "":
			_text_left(Vector2(x + 22.0 + text_w + 10.0, base_y), tag, fs - 2, Color(UiTheme.AMBER.r, UiTheme.AMBER.g, UiTheme.AMBER.b, a))
		y += h + 3.0
		shown += 1

func _draw_cursor() -> void:
	if (Game.player_mode != C.PM_PILOT and Game.player_mode != C.PM_ON_FOOT) or not is_inside_tree() or get_tree().paused:
		return
	var sp := Game.world_to_screen(Game.world_mouse())
	if Art.has("cursor_aim"):
		var tex: Texture2D = Art.tex("cursor_aim")
		if tex != null and tex.get_width() > 0 and tex.get_height() > 0:
			var tsz := Vector2(float(tex.get_width()), float(tex.get_height()))
			var m := maxf(tsz.x, tsz.y)
			var sc := 1.0
			if m > 48.0:
				sc = 40.0 / m
			elif m < 20.0:
				sc = 28.0 / m
			var dsz := tsz * sc
			draw_texture_rect(tex, Rect2(sp - dsz * 0.5, dsz), false, Color(1, 1, 1, 0.95))
			return
	# Fallback reticle (used until the art atlas is present).
	var shadow := Color(0.0, 0.02, 0.03, 0.6)
	var teal := Color(0.30, 0.94, 0.88, 0.95)
	draw_arc(sp, 10.5, 0.0, TAU, 36, shadow, 4.5, true)
	draw_arc(sp, 10.5, 0.0, TAU, 36, teal, 2.0, true)
	var dirs: Array[Vector2] = [Vector2.RIGHT, Vector2.LEFT, Vector2.UP, Vector2.DOWN]
	for d: Vector2 in dirs:
		draw_line(sp + d * 12.5, sp + d * 18.5, shadow, 4.0, true)
		draw_line(sp + d * 12.5, sp + d * 18.5, teal, 2.0, true)
	draw_circle(sp, 2.4, shadow)
	draw_circle(sp, 1.6, teal)

# --- targeting / radar ----------------------------------------------------------------------

func _team_color(team: int) -> Color:
	if TEAM_COLORS.has(team):
		return TEAM_COLORS[team] as Color
	return UiTheme.TEXT_DIM

func _team_label(team: int) -> String:
	match team:
		C.TEAM_PLAYER:
			return "PLAYER"
		C.TEAM_MERIDIAN:
			return "MERIDIAN"
		C.TEAM_PIRATE:
			return "PIRATE"
		C.TEAM_VAEL:
			return "VAEL"
		C.TEAM_KORRUN:
			return "KORRUN"
		C.TEAM_SWARM:
			return "SWARM"
		C.TEAM_NEUTRAL:
			return "NEUTRAL"
		_:
			return "UNKNOWN"

func _blip_color(player_team: int, other_team: int) -> Color:
	if other_team == player_team:
		return UiTheme.TEAL
	if other_team == C.TEAM_NEUTRAL:
		return Color(0.86, 0.80, 0.68, 1.0)
	if C.hostile(player_team, other_team):
		return UiTheme.RED
	return UiTheme.AMBER

func _world_to_screen(p: Vector2) -> Vector2:
	if Game.has_method("world_to_screen"):
		return Game.world_to_screen(p)
	if Game.camera == null or not is_instance_valid(Game.camera) or Game.world_viewport == null or not is_instance_valid(Game.world_viewport):
		return Vector2.ZERO
	var vis: Vector2 = get_viewport().get_visible_rect().size if is_inside_tree() else size
	var px: Vector2 = Game.world_viewport.get_visible_rect().size
	var d: Vector2 = (p - Game.camera.get_screen_center_position()) * Game.camera.zoom
	return vis * 0.5 + Vector2(d.x * vis.x / maxf(px.x, 1.0), d.y * vis.y / maxf(px.y, 1.0))

func _canvas_per_world() -> float:
	if Game.camera == null or not is_instance_valid(Game.camera):
		return 1.0
	var zx: float = maxf(Game.camera.zoom.x, 0.001)
	if Game.world_viewport != null and is_instance_valid(Game.world_viewport):
		var vis: Vector2 = get_viewport().get_visible_rect().size if is_inside_tree() else size
		var px: Vector2 = Game.world_viewport.get_visible_rect().size
		return zx * vis.x / maxf(px.x, 1.0)
	return zx

func _draw_target_bracket(v: Vessel, t: Vessel) -> void:
	if t == null or not is_instance_valid(t) or t.design == null:
		return
	var center_w := Targeting.center(t)
	var sp := _world_to_screen(center_w)
	var radius_w := Targeting.radius(t)
	var screen_r := maxf(radius_w * _canvas_per_world(), 14.0)
	var h := clampf(screen_r * 0.95 + 10.0, 22.0, 320.0)
	var col := UiTheme.RED
	if t.team == v.team:
		col = UiTheme.TEAL
	elif t.team == C.TEAM_NEUTRAL:
		col = Color(0.72, 0.78, 0.82, 1.0)
	var pulse := 0.80 + 0.20 * sin(_time * 5.0)
	var c := Color(col.r, col.g, col.b, pulse)
	var shadow := Color(0.0, 0.02, 0.03, 0.55 * pulse)
	var margin := 46.0
	var on_screen := sp.x >= margin and sp.y >= margin and sp.x <= size.x - margin and sp.y <= size.y - margin
	if on_screen:
		var arm := clampf(h * 0.36, 7.0, 22.0)
		var corners: Array[Vector2] = [Vector2(-1, -1), Vector2(1, -1), Vector2(1, 1), Vector2(-1, 1)]
		for corner: Vector2 in corners:
			var p := sp + corner * h
			var ax := Vector2(-corner.x * arm, 0.0)
			var ay := Vector2(0.0, -corner.y * arm)
			draw_line(p, p + ax, shadow, 4.6, true)
			draw_line(p, p + ay, shadow, 4.6, true)
			draw_line(p, p + ax, c, 2.2, true)
			draw_line(p, p + ay, c, 2.2, true)
		# Small mid-edge ticks.
		draw_line(sp + Vector2(0.0, -h - 5.0), sp + Vector2(0.0, -h + 5.0), c, 1.8, true)
		draw_line(sp + Vector2(0.0, h - 5.0), sp + Vector2(0.0, h + 5.0), c, 1.8, true)
		draw_line(sp + Vector2(-h - 5.0, 0.0), sp + Vector2(-h + 5.0, 0.0), c, 1.8, true)
		draw_line(sp + Vector2(h - 5.0, 0.0), sp + Vector2(h + 5.0, 0.0), c, 1.8, true)
	else:
		# Off-screen: pin a small diamond to the screen edge with a pointer toward the target.
		var edge := Vector2(clampf(sp.x, margin, size.x - margin), clampf(sp.y, margin, size.y - margin))
		var r := 11.0
		var pts := PackedVector2Array([edge + Vector2(0, -r), edge + Vector2(r, 0), edge + Vector2(0, r), edge + Vector2(-r, 0), edge + Vector2(0, -r)])
		draw_polyline(pts, shadow, 4.4, true)
		draw_polyline(pts, c, 2.0, true)
		var dirv := sp - edge
		if dirv.length() > 2.0:
			var dn := dirv.normalized()
			var tip := edge + dn * (r + 10.0)
			var base := edge + dn * (r + 2.0)
			var perp := Vector2(-dn.y, dn.x)
			draw_colored_polygon(PackedVector2Array([tip, base + perp * 5.0, base - perp * 5.0]), c)

func _draw_target_panel(v: Vessel, t: Vessel) -> void:
	if not _feature("targeting"):
		return
	if t == null or not is_instance_valid(t) or t.design == null:
		return
	var rect := Rect2(MARGIN, MARGIN, TARGET_W, TARGET_H)
	draw_style_box(_panel_style, rect)
	UiTheme.draw_plate_deco(self, rect, UiTheme.BRACKET, true, 8.0)
	var tcol := _team_color(t.team)
	draw_rect(Rect2(rect.position.x + 3.0, rect.position.y + 8.0, 4.0, TARGET_H - 16.0), tcol, true)
	var x := rect.position.x + 18.0
	var w := rect.size.x - 34.0
	var y := rect.position.y
	var nm := str(t.design.name).to_upper().strip_edges()
	if nm == "":
		nm = "UNKNOWN"
	if nm.length() > 26:
		nm = nm.substr(0, 26)
	_text_left(Vector2(x, y + 27.0), nm, 16, tcol)
	var kind_txt := str(t.design.meta.get("role", "")).to_upper()
	if kind_txt == "":
		kind_txt = t.design.kind.to_upper()
	if kind_txt == "":
		kind_txt = "SHIP"
	_text_right(x + w, y + 27.0, kind_txt, 12, UiTheme.TEXT_DIM)
	var dist := Targeting.center(v).distance_to(Targeting.center(t))
	_text_left(Vector2(x, y + 45.0), _team_label(t.team), 12, tcol)
	_text_right(x + w, y + 45.0, "%d px" % roundi(dist), 13, UiTheme.TEXT)
	# Hull bar.
	var hull_frac := _hull_fraction(t)
	var hull_col := UiTheme.HULL
	if hull_frac <= 0.25:
		hull_col = UiTheme.RED
	elif hull_frac <= 0.5:
		hull_col = UiTheme.AMBER
	_text_left(Vector2(x, y + 66.0), "HULL", 12, UiTheme.TEXT_DIM)
	_text_right(x + w, y + 66.0, "%d%%" % roundi(hull_frac * 100.0), 12, UiTheme.TEXT)
	draw_rect(Rect2(x, y + 71.0, w, 9.0), UiTheme.BG_TRACK, true)
	if hull_frac > 0.0:
		draw_rect(Rect2(x, y + 71.0, w * clampf(hull_frac, 0.0, 1.0), 9.0), hull_col, true)
	# Shield bar.
	var sh_cap := float(t.stats.get("shield_cap", 0.0))
	var sh_frac := 0.0
	var sh_txt := "NONE"
	if sh_cap > 0.0:
		sh_frac = clampf(t.shield / sh_cap, 0.0, 1.0)
		sh_txt = "%d / %d" % [roundi(t.shield), roundi(sh_cap)]
	_text_left(Vector2(x, y + 96.0), "SHIELD", 12, UiTheme.TEXT_DIM)
	_text_right(x + w, y + 96.0, sh_txt, 12, UiTheme.TEXT if sh_cap > 0.0 else UiTheme.TEXT_FAINT)
	draw_rect(Rect2(x, y + 101.0, w, 7.0), UiTheme.BG_TRACK, true)
	if sh_frac > 0.0:
		draw_rect(Rect2(x, y + 101.0, w * sh_frac, 7.0), UiTheme.SHIELD, true)

## Compact fleet roster line (owned ships / drones) + tactical map key hint. Drawn above the
## bottom-left status panel so it never overlaps existing HUD elements.
func _draw_fleet_summary(on_foot: bool) -> void:
	if not _feature("fleet"):
		return
	var fleet_now: FleetManager = FleetManager.current()
	if fleet_now == null:
		return
	var ships := 0
	var drones := 0
	var crew_n := 0
	for v in fleet_now.owned_list():
		if v.kind == "drone" or (v.design != null and v.design.kind == "drone"):
			drones += 1
		else:
			ships += 1
		crew_n += fleet_now.crew_roster(v).size()
	if ships + drones <= 0:
		return
	# A lone starter ship with no drones/fleet crew is not worth a HUD line.
	if ships <= 1 and drones == 0 and crew_n == 0:
		return
	if _font == null:
		_font = UiTheme.font(false)
		if _hint_style == null:
			_ensure_styles()
	var items: Array = [["ship", str(ships)], ["drone", str(drones)], ["crew", str(crew_n)]]
	var keyp := _prompt_parts("%s: TACTICAL" % Keys.label("tactical"))
	var tw := _icon_row(items, 0.0, 0.0, 13, UiTheme.TEXT, false) + 18.0 + _prompt_row(keyp, 0.0, 0.0, 12, 19, UiTheme.TEXT_DIM, false)
	# PILOT: sits just below the top-left radar. ON_FOOT: under the top-left supplies chip.
	var fy := 66.0 if on_foot else 376.0
	var rect := Rect2(MARGIN, fy, tw + 26.0, 26.0)
	if rect.position.y + rect.size.y > size.y - 8.0:
		return
	draw_style_box(_hint_style, rect)
	var ex := _icon_row(items, rect.position.x + 12.0, rect.position.y + 18.0, 13, UiTheme.TEXT, true)
	_prompt_row(keyp, rect.position.x + 12.0 + ex + 18.0, rect.position.y + 18.0, 12, 19, UiTheme.TEXT_DIM, true)

func _draw_radar(v: Vessel, tgt: Vessel) -> void:
	if not _feature("radar"):
		return
	var center := Vector2(MARGIN + RADAR_R + 4.0, MARGIN + TARGET_H + 14.0 + RADAR_R + 4.0)
	var r := RADAR_R
	var amb := UiTheme.AMBER
	# Phosphor scope: smoked glass, faint range rings, bezel ticks.
	draw_circle(center, r + 7.0, Color(0.03, 0.022, 0.014, 0.86))
	draw_arc(center, r + 7.0, 0.0, TAU, 64, Color(amb.r, amb.g, amb.b, 0.22), 1.0, true)
	draw_circle(center, r, Color(0.045, 0.030, 0.014, 0.90))
	var ring_col := Color(amb.r, amb.g, amb.b, 0.13)
	draw_arc(center, r * 0.66, 0.0, TAU, 48, ring_col, 1.0, true)
	draw_arc(center, r * 0.33, 0.0, TAU, 36, ring_col, 1.0, true)
	draw_line(center + Vector2(-r, 0.0), center + Vector2(r, 0.0), Color(amb.r, amb.g, amb.b, 0.07), 1.0)
	draw_line(center + Vector2(0.0, -r), center + Vector2(0.0, r), Color(amb.r, amb.g, amb.b, 0.07), 1.0)
	for k in 24:
		var ta := float(k) * TAU / 24.0
		var tl := 5.0 if k % 6 == 0 else 2.5
		var td := Vector2(cos(ta), sin(ta))
		draw_line(center + td * (r + 1.5), center + td * (r + 1.5 + tl), Color(amb.r, amb.g, amb.b, 0.42 if k % 6 == 0 else 0.2), 1.0)
	draw_arc(center, r, 0.0, TAU, 64, Color(amb.r, amb.g, amb.b, 0.38), 1.4, true)
	# Rotating sweep with a fading phosphor wake (a short fan of translucent wedges).
	var sweep_a := fmod(_time * 1.4 * UiTheme.motion(), TAU)
	const WAKE := 9
	const WAKE_SPAN := 0.75
	for k in WAKE:
		var a0 := sweep_a - WAKE_SPAN * float(k + 1) / float(WAKE)
		var a1 := sweep_a - WAKE_SPAN * float(k) / float(WAKE)
		var wa := 0.16 * (1.0 - float(k) / float(WAKE))
		draw_colored_polygon(PackedVector2Array([center, center + Vector2(cos(a0), sin(a0)) * r, center + Vector2(cos(a1), sin(a1)) * r]), Color(amb.r, amb.g, amb.b, wa))
	draw_line(center, center + Vector2(cos(sweep_a), sin(sweep_a)) * r, Color(1.0, 0.86, 0.6, 0.7), 1.4, true)
	# Contacts, scaled to sensor range.
	var sensor := maxf(float(v.stats.get("sensor_range", 0.0)), 600.0)
	var pcenter := Targeting.center(v)
	var inner := r - 9.0
	var fleet_now: FleetManager = FleetManager.current()
	if is_inside_tree():
		for n_v: Node in get_tree().get_nodes_in_group("vessels"):
			if not (n_v is Vessel):
				continue
			var o: Vessel = n_v
			if o == v or not is_instance_valid(o) or o.is_queued_for_deletion() or o.design == null:
				continue
			var rel := Targeting.center(o) - pcenter
			var scaled := rel / sensor * inner
			var l := scaled.length()
			var alpha := 1.0
			if l > inner:
				scaled = scaled / maxf(l, 0.001) * inner
				alpha = 0.34
			if o.is_derelict:
				alpha = minf(alpha, 0.42)
			var bp := center + scaled
			var col := _blip_color(v.team, o.team)
			# Blips flare as the sweep passes and decay until the next revolution.
			if UiTheme.motion() > 0.0:
				var since := fposmod(sweep_a - scaled.angle(), TAU) / TAU
				alpha *= 0.35 + 0.65 * (1.0 - since) * (1.0 - since)
			var br := 3.4
			if o.kind == "drone":
				br = 2.3
			draw_circle(bp, br + 1.4, Color(0.0, 0.0, 0.0, 0.55 * alpha))
			draw_circle(bp, br, Color(col.r, col.g, col.b, alpha))
			if fleet_now != null and fleet_now.is_owned(o):
				# Owned fleet contacts get a teal ring so escorts/drones stand out from contacts.
				draw_arc(bp, br + 3.0, 0.0, TAU, 14, Color(UiTheme.TEAL.r, UiTheme.TEAL.g, UiTheme.TEAL.b, 0.85 * alpha), 1.2, true)
			if tgt != null and o == tgt:
				draw_arc(bp, br + 4.6, 0.0, TAU, 20, Color(UiTheme.RED.r, UiTheme.RED.g, UiTheme.RED.b, 0.95), 1.8, true)
	# Player marker at the centre, pointing along the ship's heading.
	var fdir := Vector2.RIGHT.rotated(v.global_rotation)
	var fperp := Vector2(-fdir.y, fdir.x)
	var tip := center + fdir * 7.5
	var bl := center - fdir * 4.5 + fperp * 4.4
	var br2 := center - fdir * 4.5 - fperp * 4.4
	draw_colored_polygon(PackedVector2Array([tip, bl, br2]), UiTheme.TEXT)

# --- on-foot HUD ----------------------------------------------------------------------------

func _draw_onfoot_status(ofp: OnFootPlayer) -> void:
	var surface: bool = ch_is_surface(ofp)
	var eva: bool = ch_is_eva(ofp)
	var panel_h: float = OF_STATUS_H + (30.0 if surface else 0.0)
	var rect := Rect2(MARGIN, size.y - MARGIN - panel_h, OF_PANEL_W, panel_h)
	draw_style_box(_panel_style, rect)
	UiTheme.draw_plate_deco(self, rect, UiTheme.BRACKET, true, 8.0)
	var x := rect.position.x + 16.0
	var w := rect.size.x - 32.0
	var y := rect.position.y
	var ch: Character = ofp.character if (ofp.character != null and is_instance_valid(ofp.character)) else null
	var header := "ON FOOT"
	if eva:
		header = "ON FOOT  ·  EVA"
	elif surface:
		header = "ON FOOT  ·  SURFACE"
	_text_left(Vector2(x, y + 26.0), header, 16, UiTheme.AMBER)
	var env: Dictionary = ch.environment() if ch != null else {}
	var vacuum: bool = ch != null and float(env.get("pressure", 1.0)) < 0.1 and not surface and not eva
	var right_txt := "SUIT SEALED"
	var right_col := UiTheme.TEXT_DIM
	if surface:
		right_txt = ofp.surface_env_label
		if right_txt.find("DRAINING") >= 0 or right_txt.find("HAZARD") >= 0:
			var pulse: float = 0.6 + 0.4 * sin(_time * 8.0)
			right_col = Color(UiTheme.AMBER.r, UiTheme.AMBER.g, UiTheme.AMBER.b, pulse) if right_txt.find("HAZARD") >= 0 else Color(UiTheme.RED.r, UiTheme.RED.g, UiTheme.RED.b, pulse)
		else:
			right_col = UiTheme.TEAL_SOFT
	elif eva:
		if Game.is_creative():
			right_txt = "VACUUM  ·  SUIT O2 STABLE"
			right_col = UiTheme.TEAL_SOFT
		else:
			var pulse_e: float = 0.55 + 0.45 * sin(_time * 9.0)
			right_txt = "VACUUM  ·  O2 DRAINING"
			right_col = Color(UiTheme.RED.r, UiTheme.RED.g, UiTheme.RED.b, pulse_e)
	elif vacuum:
		var pulse2: float = 0.55 + 0.45 * sin(_time * 9.0)
		right_txt = "VACUUM  ·  O2 DRAINING"
		right_col = Color(UiTheme.RED.r, UiTheme.RED.g, UiTheme.RED.b, pulse2)
	elif ch != null and ofp.oxygen < ofp.o2_capacity() - 0.5:
		right_txt = "REPRESSURISING"
		right_col = UiTheme.TEAL_SOFT
	_text_right(x + w, y + 26.0, right_txt, 12, right_col)

	# Health
	var hp: float = ch.hp if ch != null else 0.0
	var mx: float = ch.max_hp if ch != null and ch.max_hp > 0.0 else 100.0
	var hf: float = clampf(hp / mx, 0.0, 1.0)
	var hcol := UiTheme.HULL
	if hf <= 0.25:
		hcol = UiTheme.RED.lerp(Color(1.0, 0.75, 0.7, 1.0), 0.5 + 0.5 * sin(_time * 11.0))
	elif hf <= 0.5:
		hcol = UiTheme.AMBER
	HudIcons.draw(self, "health", Vector2(x + 7.0, y + 47.0), 6.5, hcol)
	_text_right(x + w, y + 52.0, "%d / %d" % [ceili(hp), roundi(mx)], 14, hcol)
	draw_rect(Rect2(x, y + 58.0, w, 12.0), UiTheme.BG_TRACK, true)
	if hf > 0.0:
		draw_rect(Rect2(x, y + 58.0, w * hf, 12.0), hcol, true)
	draw_rect(Rect2(x, y + 58.0, w, 12.0), Color(0.0, 0.0, 0.0, 0.3), false, 1.0)

	# Suit oxygen (capacity scales with the o2_cap gear upgrade).
	var o2_cap: float = maxf(ofp.o2_capacity(), 1.0)
	var of: float = clampf(ofp.oxygen / o2_cap, 0.0, 1.0)
	var ocol := Color(0.46, 0.82, 1.0, 1.0)
	var otxt := "%d / %d" % [roundi(ofp.oxygen), roundi(o2_cap)]
	if of <= 0.001:
		ocol = UiTheme.RED.lerp(Color(1.0, 0.75, 0.7, 1.0), 0.5 + 0.5 * sin(_time * 12.0))
		otxt = "0%  ·  SUIT FAILING"
	elif of <= 0.25:
		ocol = UiTheme.RED
	elif of <= 0.5:
		ocol = UiTheme.AMBER
	HudIcons.draw(self, "oxygen", Vector2(x + 7.0, y + 85.0), 7.0, ocol)
	_text_right(x + w, y + 90.0, otxt, 14, ocol)
	draw_rect(Rect2(x, y + 96.0, w, 10.0), UiTheme.BG_TRACK, true)
	if of > 0.0:
		draw_rect(Rect2(x, y + 96.0, w * of, 10.0), ocol, true)

	# Surface hazard protection meter (current biome hazard, capacity scales with hazard_cap).
	var chip_y := y + 128.0
	if surface:
		var htype := ofp.surface_hazard_type
		var hcap: float = maxf(ofp.hazard_capacity(), 1.0)
		var hval: float = ofp.hazard_meter("thermal" if htype == "none" else htype)
		var hfrac: float = clampf(hval / hcap, 0.0, 1.0)
		var hz_label := "" if htype == "none" else htype.to_upper()
		var hz_col := UiTheme.TEAL_SOFT if htype == "none" else (UiTheme.RED if hfrac <= 0.25 else (UiTheme.AMBER if hfrac <= 0.5 else Color(1.0, 0.82, 0.42, 1.0)))
		HudIcons.draw(self, "hazard", Vector2(x + 7.0, y + 119.0), 7.0, hz_col)
		if hz_label != "":
			_text_left(Vector2(x + 22.0, y + 124.0), hz_label, 13, UiTheme.TEXT_DIM)
		_text_right(x + w, y + 124.0, "%d / %d" % [roundi(hval), roundi(hcap)], 14, hz_col)
		draw_rect(Rect2(x, y + 130.0, w, 8.0), UiTheme.BG_TRACK, true)
		if hfrac > 0.0:
			draw_rect(Rect2(x, y + 130.0, w * hfrac, 8.0), hz_col, true)
		chip_y = y + 160.0

	# Status chips
	var cx := x
	if ch != null:
		if ch.knocked_out:
			_text_left(Vector2(cx, chip_y), "KNOCKED OUT", 12, UiTheme.RED)
			cx += 100.0
		elif not ch.can_act():
			_text_left(Vector2(cx, chip_y), "STUNNED", 12, UiTheme.AMBER)
			cx += 76.0
		if ch.sneaking:
			_text_left(Vector2(cx, chip_y), "SNEAKING", 12, UiTheme.CYAN)
			cx += 82.0
		elif ch.sprinting:
			_text_left(Vector2(cx, chip_y), "SPRINTING", 12, UiTheme.AMBER)
			cx += 92.0
		if not surface and bool(env.get("fire", false)):
			_text_left(Vector2(cx, chip_y), "ON FIRE", 12, UiTheme.RED)
			cx += 72.0
		elif not surface and float(env.get("smoke", 0.0)) > 0.0:
			_text_left(Vector2(cx, chip_y), "SMOKE", 12, UiTheme.TEXT_DIM)
			cx += 64.0
		if cx <= x + 1.0:
			var vessel: Vessel = ch.vessel
			var ship_name := "SURFACE" if surface else "ON FOOT"
			if eva:
				ship_name = "EVA  ·  SPACEWALK"
				var ev_v: Vessel = ofp.eva_vessel
				if ev_v != null and is_instance_valid(ev_v) and ev_v.design != null and ev_v.design.name != "":
					ship_name = ev_v.design.name.to_upper() + "  ·  EVA"
			elif vessel != null and is_instance_valid(vessel) and vessel.design != null and vessel.design.name != "":
				ship_name = vessel.design.name.to_upper()
			_text_left(Vector2(cx, chip_y), ship_name.substr(0, 30), 12, UiTheme.TEXT_FAINT)

func ch_is_eva(ofp: OnFootPlayer) -> bool:
	return ofp != null and is_instance_valid(ofp) and ofp.is_eva_outside()

func ch_is_surface(ofp: OnFootPlayer) -> bool:
	return ofp.character != null and is_instance_valid(ofp.character) and ofp.character.vessel == null and not ch_is_eva(ofp)

func _base_manager() -> BaseManager:
	if Game.has_meta("bases"):
		var mv: Variant = Game.get_meta("bases")
		if mv is BaseManager and is_instance_valid(mv):
			return mv as BaseManager
	if Game.main != null and is_instance_valid(Game.main):
		var bv: Variant = (Game.main as Object).get("bases")
		if bv is BaseManager and is_instance_valid(bv):
			return bv as BaseManager
	return null

## Nearby base status panel (top-left, under the supply strip) shown on foot within 60 px.
func _draw_base_status(ofp: OnFootPlayer) -> void:
	if ofp.character == null or not is_instance_valid(ofp.character):
		return
	var bm := _base_manager()
	if bm == null:
		return
	var near := bm.nearest_base(ofp.character.world_pos(), 60.0)
	if near.is_empty():
		return
	var bv: Variant = near.get("base", null)
	if not (bv is PlayerBase):
		return
	var base: PlayerBase = bv as PlayerBase
	var w := 368.0
	var h := 78.0
	var r := Rect2(MARGIN, MARGIN + 38.0, w, h)
	draw_style_box(_hint_style, r)
	var x := r.position.x + 13.0
	var y := r.position.y
	_text_left(Vector2(x, y + 20.0), base.name.to_upper().substr(0, 30), 15, UiTheme.TEAL)
	_text_right(r.end.x - 13.0, y + 20.0, "BASE", 11, UiTheme.TEXT_FAINT)
	var ratio := clampf(base.power_ratio, 0.0, 1.0)
	var pwr_col := UiTheme.TEXT_DIM if ratio >= 0.999 else UiTheme.AMBER
	var pwr_txt := "POWER +%.0f / %.0f" % [base.power_gen, base.power_demand]
	if base.battery_cap > 0.0:
		pwr_txt += "   BAT %.0f/%.0f" % [base.battery, base.battery_cap]
	if ratio < 0.999:
		pwr_txt += "   BROWNOUT %d%%" % roundi(ratio * 100.0)
	_text_left(Vector2(x, y + 41.0), pwr_txt, 12, pwr_col)
	if base.shield > 0.0 or base.has_module_id("shield_projector"):
		_text_right(r.end.x - 13.0, y + 41.0, "SHIELD %.0f" % base.shield, 12, UiTheme.SHIELD)
	_text_left(Vector2(x, y + 62.0), "STORAGE %d / %d    ·    U: Base panel    ·    %s: Build" % [bm.pool_used(base), bm.pool_capacity(base), Keys.label("builder")], 12, UiTheme.TEXT_DIM)

## Build mode overlay: world-space tile ghost (green/red) + toolbar with module, cost and reason.
func _draw_base_build(ofp: OnFootPlayer) -> void:
	if not ofp.is_build_mode():
		return
	var st: Dictionary = ofp.build_state()
	if not bool(st.get("active", false)):
		return
	var rw_v: Variant = st.get("rect_world", Rect2())
	var ok := bool(st.get("ok", false))
	var col := UiTheme.GREEN if ok else UiTheme.RED
	if rw_v is Rect2:
		var rw: Rect2 = rw_v as Rect2
		if rw.size.x > 0.0:
			var a := Game.world_to_screen(rw.position)
			var b := Game.world_to_screen(rw.end)
			var sr := Rect2(a, b - a)
			var fill := Color(col.r, col.g, col.b, 0.20)
			draw_rect(sr, fill, true)
			draw_rect(sr, Color(0.0, 0.0, 0.0, 0.5), false, 4.0)
			draw_rect(sr, Color(col.r, col.g, col.b, 0.95), false, 2.0)
			# Footprint tile grid lines + centre cross.
			var tiles := Vector2i.ZERO
			var pid := str(st.get("part_id", ""))
			tiles = BaseBuild.footprint(pid)
			for ix in range(1, tiles.x):
				var gx := sr.position.x + sr.size.x * float(ix) / float(tiles.x)
				draw_line(Vector2(gx, sr.position.y), Vector2(gx, sr.end.y), Color(col.r, col.g, col.b, 0.28), 1.0)
			for iy in range(1, tiles.y):
				var gy := sr.position.y + sr.size.y * float(iy) / float(tiles.y)
				draw_line(Vector2(sr.position.x, gy), Vector2(sr.end.x, gy), Color(col.r, col.g, col.b, 0.28), 1.0)
			var c := sr.position + sr.size * 0.5
			draw_line(c + Vector2(-6.0, 0.0), c + Vector2(6.0, 0.0), Color(col.r, col.g, col.b, 0.9), 1.6)
			draw_line(c + Vector2(0.0, -6.0), c + Vector2(0.0, 6.0), Color(col.r, col.g, col.b, 0.9), 1.6)
	# Toolbar.
	var line1 := "BASE BUILD   ·   %s   ·   %s" % [str(st.get("part_name", "")), str(st.get("cost_text", ""))]
	var line2 := "%s place   ·   %s pick up   ·   %s palette   ·   %s cycle   ·   %s / Esc exit" % [
		Keys.label("fire"), Keys.label("aim"), "U", Keys.label("gadget"), Keys.label("builder")]
	var reason := str(st.get("reason", ""))
	var line3 := "Click the ground to place" if ok else reason
	var w := maxf(maxf(_font.get_string_size(line1, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 14).x, _font.get_string_size(line2, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 12).x), _font.get_string_size(line3, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 13).x) + 36.0
	var h := 78.0
	var r := Rect2((size.x - w) * 0.5, MARGIN + 64.0, w, h)
	draw_style_box(_panel_style, r)
	UiTheme.draw_plate_deco(self, r, UiTheme.BRACKET, true, 8.0)
	draw_rect(Rect2(r.position.x + 3.0, r.position.y + 8.0, 4.0, h - 16.0), col, true)
	_text_left(Vector2(r.position.x + 16.0, r.position.y + 21.0), line1, 14, UiTheme.TEXT)
	_text_left(Vector2(r.position.x + 16.0, r.position.y + 42.0), line2, 12, UiTheme.TEXT_DIM)
	_text_left(Vector2(r.position.x + 16.0, r.position.y + 63.0), line3, 13, col)

func _draw_onfoot_weapon(ofp: OnFootPlayer) -> void:
	var hint_h := _hint_height()
	var rect := Rect2(size.x - MARGIN - OF_WEAPON_W, size.y - MARGIN - hint_h - 12.0 - OF_WEAPON_H, OF_WEAPON_W, OF_WEAPON_H)
	draw_style_box(_panel_style, rect)
	UiTheme.draw_plate_deco(self, rect, UiTheme.BRACKET, true, 8.0)
	var x := rect.position.x + 14.0
	var y := rect.position.y
	var iw := rect.size.x - 28.0
	var hs: Dictionary = ofp.weapon_hud_state()
	var stowed: bool = bool(hs.get("stowed", false))
	var wid: String = str(hs.get("weapon_id", ofp.weapon_id()))
	var icon_name := "gun_" + wid
	if Art.has("icon:" + icon_name):
		var tex: Texture2D = Art.tex("icon:" + icon_name)
		if tex != null:
			var icon_a: float = 0.26 if stowed else 0.95
			draw_texture_rect(tex, Rect2(x, y + 10.0, 34.0, 34.0), false, Color(1.0, 1.0, 1.0, icon_a))
	if stowed:
		# Friendly station / safe hub: guns are put away, so show STOWED / SAFE ZONE instead of
		# the loaded weapon and ammo count.
		_text_left(Vector2(x + 42.0, y + 24.0), str(hs.get("title", CombatRules.STOWED_TITLE)), 15, UiTheme.TEAL_SOFT)
		_text_left(Vector2(x + 42.0, y + 41.0), str(hs.get("subtitle", CombatRules.STOWED_ZONE_LABEL)), 11, UiTheme.TEXT_FAINT)
		_text_right(x + iw, y + 42.0, str(hs.get("weapon_name", "")).to_upper(), 11, UiTheme.TEXT_FAINT)
		draw_rect(Rect2(x, y + 57.0, iw, 6.0), UiTheme.BG_TRACK, true)
		_text_left(Vector2(x, y + 78.0), str(hs.get("status", CombatRules.STOWED_STATUS)), 12, UiTheme.TEAL_SOFT)
	else:
		_text_left(Vector2(x + 42.0, y + 24.0), str(hs.get("title", ofp.weapon_name().to_upper())), 15, UiTheme.TEXT)
		_text_left(Vector2(x + 42.0, y + 41.0), str(hs.get("subtitle", "")), 11, UiTheme.TEXT_FAINT)
		var atxt: String = str(hs.get("ammo_text", ofp.ammo_text()))
		var acol := UiTheme.TEAL
		if atxt == "0":
			acol = UiTheme.RED.lerp(Color(1.0, 0.75, 0.7, 1.0), 0.5 + 0.5 * sin(_time * 10.0))
		_text_right(x + iw, y + 42.0, atxt, 28, acol)
		var uses_ammo: bool = bool(hs.get("uses_ammo", false))
		if ofp.is_reloading():
			var rp: float = ofp.reload_progress()
			draw_rect(Rect2(x, y + 57.0, iw, 6.0), UiTheme.BG_TRACK, true)
			draw_rect(Rect2(x, y + 57.0, iw * rp, 6.0), UiTheme.AMBER, true)
			_text_left(Vector2(x, y + 78.0), "RELOADING  %d%%" % roundi(rp * 100.0), 12, UiTheme.AMBER)
		elif uses_ammo and int(ofp.ammo_count()) <= 0:
			_text_left(Vector2(x, y + 78.0), "EMPTY  ·  %s reload" % Keys.label("reload"), 12, UiTheme.RED)
		elif ofp.is_hacking():
			var hk: Dictionary = ofp.hack_state()
			_text_left(Vector2(x, y + 78.0), str(hk.get("label", "")).to_upper(), 12, UiTheme.TEAL_SOFT)
		else:
			_text_left(Vector2(x, y + 78.0), "%s  reload" % Keys.label("reload"), 12, UiTheme.TEXT_FAINT)
	draw_line(Vector2(x, y + 86.0), Vector2(x + iw, y + 86.0), Color(1.0, 1.0, 1.0, 0.08), 1.0)
	# Gadget slots
	var order: Array[String] = Gadgets.GADGET_ORDER
	var gs := OF_GADGET_SIZE
	var gap := 8.0
	var gy := y + 94.0
	var gx := x
	for i in order.size():
		var kind: String = order[i]
		var r := Rect2(gx, gy, gs, gs)
		var sel: bool = kind == ofp.selected_gadget
		var cnt: int = ofp.gadget_count(kind)
		draw_style_box(_slot_active_style if sel else _slot_style, r)
		var ic := "icon:" + str(Gadgets.ICONS.get(kind, ""))
		if Art.has(ic):
			var gtex: Texture2D = Art.tex(ic)
			if gtex != null:
				var tint := Color(1.0, 1.0, 1.0, 0.95 if cnt > 0 else 0.28)
				if sel:
					tint = Color(1.0, 1.0, 1.0, 1.0 if cnt > 0 else 0.4)
				draw_texture_rect(gtex, Rect2(gx + 9.0, gy + 5.0, gs - 18.0, gs - 18.0), false, tint)
		else:
			_text_center(gx + gs * 0.5, gy + gs * 0.5 + 4.0, str(Gadgets.NAMES.get(kind, kind)).substr(0, 2).to_upper(), 11, UiTheme.TEXT)
		var ccol := UiTheme.TEXT if cnt > 0 else UiTheme.TEXT_FAINT
		_text_right(gx + gs - 4.0, gy + gs - 4.0, "x%d" % cnt, 11, ccol)
		if sel:
			_text_center(gx + gs * 0.5, gy + gs + 12.0, str(Gadgets.NAMES.get(kind, kind)).to_upper(), 10, UiTheme.TEAL)
		gx += gs + gap

## Top-left supply summary: ship cargo used/capacity from the shared Inventory bank + net worth.
func _draw_supplies(v: Vessel) -> void:
	if Game.player == null or not is_instance_valid(Game.player):
		return
	var inv := Inventory.current()
	if inv == null:
		return
	# Icon chips instead of words: [crate] used/cap   [coin] credits   [I] key cap.
	var items: Array = []
	if v != null and is_instance_valid(v):
		items.append(["cargo", "%d/%d" % [v.cargo_used(), v.cargo_cap()]])
	items.append(["credits", "%d" % inv.credits])
	var keyp := _prompt_parts("%s: " % Keys.label("inventory"))
	var tw := _icon_row(items, 0.0, 0.0, 13, UiTheme.TEXT, false) + 14.0 + _prompt_row(keyp, 0.0, 0.0, 12, 19, UiTheme.TEXT_DIM, false)
	var rect := Rect2(MARGIN, MARGIN, tw + 24.0, 26.0)
	draw_style_box(_hint_style, rect)
	var ex := _icon_row(items, rect.position.x + 12.0, rect.position.y + 18.0, 13, UiTheme.TEXT, true)
	_prompt_row(keyp, rect.position.x + 12.0 + ex + 14.0, rect.position.y + 18.0, 12, 19, UiTheme.TEXT_DIM, true)

## Draws (or measures) a row of [icon, text] pairs; returns the row width.
func _icon_row(items: Array, x: float, base: float, fs: int, col: Color, do_draw: bool) -> float:
	var cx := x
	for i in items.size():
		var it: Array = items[i]
		if i > 0:
			cx += 16.0
		if do_draw:
			HudIcons.draw(self, str(it[0]), Vector2(cx + 7.0, base - float(fs) * 0.36), 6.5, UiTheme.AMBER)
		cx += 19.0
		var txt := str(it[1])
		if do_draw:
			_text_left(Vector2(cx, base), txt, fs, col)
		cx += _font.get_string_size(txt, HORIZONTAL_ALIGNMENT_LEFT, -1.0, fs).x
	return cx - x

## Compact top-center crew strip: hired specialists + autopilot status. Hidden until the crew
## chapter unlocks and at least one specialist is aboard.
func _draw_crew_strip() -> void:
	if not _feature("crew") or not Game.has_meta("ship_crew"):
		return
	var cv: Variant = Game.get_meta("ship_crew")
	if not (cv is ShipCrew) or not is_instance_valid(cv):
		return
	var sc := cv as ShipCrew
	var list := sc.assigned_list()
	if list.is_empty():
		return
	var parts: Array[String] = []
	var cols: Array[Color] = []
	for m: Dictionary in list:
		var rid := str(m.get("role", ""))
		parts.append("%s: %s" % [sc.role_title(rid).to_upper(), str(m.get("name", ""))])
		cols.append(sc.role_color(rid))
	var auto_txt := ""
	if sc.autopilot_active():
		auto_txt = "AUTOPILOT → %s" % (sc.destination_label() if sc.destination_label() != "" else "waypoint")
	# Build total width from measured text.
	var sep := "  ·  "
	var total := 0.0
	for s: String in parts:
		total += _font.get_string_size(s, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 11).x
	total += float(maxi(parts.size() - 1, 0)) * _font.get_string_size(sep, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 11).x
	if auto_txt != "":
		total += 18.0 + _font.get_string_size(auto_txt, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 11).x
	var w := total + 92.0
	# Sit below the signal-trail panel (top-centre, 14..70 px) so the two never overlap.
	var rect := Rect2((size.x - w) * 0.5, 78.0, w, 24.0)
	if rect.end.y > size.y - 8.0:
		return
	draw_style_box(_hint_style, rect)
	var x := rect.position.x + 10.0
	draw_rect(Rect2(x, rect.position.y + 9.0, 5.0, 5.0), UiTheme.AMBER, true)
	x += 11.0
	_text_left(Vector2(x, rect.position.y + 16.0), "CREW", 11, UiTheme.AMBER)
	x += _font.get_string_size("CREW", HORIZONTAL_ALIGNMENT_LEFT, -1.0, 11).x + 8.0
	for i in parts.size():
		var s2: String = parts[i]
		var col: Color = cols[i] if i < cols.size() else UiTheme.TEXT_DIM
		_text_left(Vector2(x, rect.position.y + 16.0), s2, 11, col)
		x += _font.get_string_size(s2, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 11).x
		if i < parts.size() - 1:
			_text_left(Vector2(x, rect.position.y + 16.0), sep, 11, UiTheme.TEXT_FAINT)
			x += _font.get_string_size(sep, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 11).x
	if auto_txt != "":
		var pulse := 0.65 + 0.35 * sin(_time * 4.0)
		_text_left(Vector2(x + 14.0, rect.position.y + 16.0), auto_txt, 11, Color(UiTheme.TEAL.r, UiTheme.TEAL.g, UiTheme.TEAL.b, pulse))

## Prominent, actionable suit warning while outside on a planet: says what hazard is active,
## how much protection is left and exactly what to do about it (board ship F, take off L).
func _draw_surface_alert(ofp: OnFootPlayer) -> void:
	if not ofp.surface_active:
		return
	var hazard_on := ofp.surface_hazard_type != "none" and ofp.surface_hazard_intensity > 0.0
	var no_air := not ofp.surface_breathable
	if not hazard_on and not no_air:
		return
	var o2cap := maxf(ofp.o2_capacity(), 1.0)
	var o2frac := clampf(ofp.oxygen / o2cap, 0.0, 1.0)
	var hcap := maxf(ofp.hazard_capacity(), 1.0)
	var htype := ofp.surface_hazard_type
	var hfrac := clampf(ofp.hazard_meter(htype) / hcap, 0.0, 1.0) if hazard_on else 1.0
	var critical := (hazard_on and hfrac <= 0.25) or (no_air and o2frac <= 0.25)
	var col := UiTheme.RED if critical else UiTheme.AMBER
	var parts: Array[String] = []
	if hazard_on:
		var hname := ofp.surface_hazard_name if ofp.surface_hazard_name != "" else htype.capitalize()
		parts.append("SUIT HAZARD: %s  ·  protection %d%%" % [hname.to_upper(), roundi(hfrac * 100.0)])
	if no_air:
		parts.append("NO BREATHABLE AIR  ·  oxygen %d%%" % roundi(o2frac * 100.0))
	var line1 := "   ·   ".join(parts)
	var line2 := "Return to your ship and press %s to board, then %s to take off to orbit." % [Keys.label("interact"), Keys.label("land")]
	if critical:
		line2 = "CRITICAL - " + line2
	var w1 := _font.get_string_size(line1, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 13).x
	var w2 := _font.get_string_size(line2, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 12).x
	var pw := minf(maxf(w1, w2) + 44.0, size.x - 120.0)
	var rect := Rect2((size.x - pw) * 0.5, 114.0, pw, 58.0)
	var pulse := 0.72 + 0.28 * sin(_time * 6.0) if critical else 1.0
	draw_style_box(UiTheme.panel_style(Color(0.075, 0.050, 0.036, 0.94), Color(col.r, col.g, col.b, 0.75 * pulse), 1, 2), rect)
	draw_rect(Rect2(rect.position.x + 4.0, rect.position.y + 8.0, 4.0, rect.size.y - 16.0), Color(col.r, col.g, col.b, pulse), true)
	_text_left(Vector2(rect.position.x + 20.0, rect.position.y + 24.0), _clip_text(line1, 13, pw - 40.0), 13, Color(col.r, col.g, col.b, 1.0))
	_text_left(Vector2(rect.position.x + 20.0, rect.position.y + 44.0), _clip_text(line2, 12, pw - 40.0), 12, UiTheme.TEXT)

func _clip_text(text: String, font_size: int, max_w: float) -> String:
	if _font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size).x <= max_w:
		return text
	var t := text
	while t.length() > 4 and _font.get_string_size(t + "...", HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size).x > max_w:
		t = t.substr(0, t.length() - 1)
	return t + "..."

## Floating name tags above hired crew inside your own ship interior (constant screen size, so
## they stay readable at every zoom level). Only drawn when walking your own ship on foot.
func _draw_crew_tags() -> void:
	if not _feature("crew") or not Game.has_meta("ship_crew"):
		return
	var ofp := _onfoot_player()
	if ofp == null or ofp.character == null or not is_instance_valid(ofp.character):
		return
	var ch: Character = ofp.character
	var pv: Variant = Game.player.get("vessel") if (Game.player != null and is_instance_valid(Game.player)) else null
	if not (pv is Vessel) or ch.vessel != pv:
		return
	var v: Vessel = pv as Vessel
	if not v.interior_visible:
		return
	var cv: Variant = Game.get_meta("ship_crew")
	if not (cv is ShipCrew) or not is_instance_valid(cv):
		return
	var sc := cv as ShipCrew
	for entry: Dictionary in sc.crew_world_positions():
		var lp_v: Variant = entry.get("pos", null)
		if not (lp_v is Vector2):
			continue
		var sp := _world_to_screen(v.to_global(lp_v as Vector2))
		if sp.x < 40.0 or sp.y < 40.0 or sp.x > size.x - 40.0 or sp.y > size.y - 40.0:
			continue
		var role := str(entry.get("role", ""))
		var nm := str(entry.get("name", "Crew"))
		var first := nm.split(" ", false)
		var short_nm := str(first[0]) if not first.is_empty() else nm
		var label := "%s · %s" % [short_nm, sc.role_title(role)]
		var col := sc.role_color(role)
		var tw := _font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 10).x
		var r := Rect2(sp.x - tw * 0.5 - 6.0, sp.y - 28.0, tw + 12.0, 16.0)
		draw_style_box(UiTheme.panel_style(Color(0.055, 0.046, 0.036, 0.82), Color(col.r, col.g, col.b, 0.55), 1, 1), r)
		draw_rect(Rect2(r.position.x + 3.0, r.position.y + 5.0, 3.0, 6.0), col, true)
		_text_left(Vector2(r.position.x + 9.0, r.position.y + 12.0), label, 10, UiTheme.TEXT)

## Mission tracker + credits + faction standing panel (bottom-left above the status panel).
func _draw_economy() -> void:
	if not _feature("economy_hud"):
		return
	if Game.player == null or not is_instance_valid(Game.player):
		return
	var main_n := Game.main
	if main_n == null or not is_instance_valid(main_n):
		return
	var inv := Inventory.current()
	var missions_v: Variant = (main_n as Object).get("missions")
	var rep_v: Variant = (main_n as Object).get("reputation")
	var missions: MissionManager = missions_v as MissionManager if missions_v is MissionManager else null
	var rep_mgr: ReputationManager = rep_v as ReputationManager if rep_v is ReputationManager else null
	if inv == null and missions == null and rep_mgr == null:
		return
	var active: Array = missions.active if missions != null else []
	# No active contracts -> no big contract panel. Keep the screen calm; contracts are picked up
	# at stations and shown here only when you actually have one.
	if active.is_empty():
		return
	var shown_n := mini(active.size(), 4)
	var panel_w := 392.0
	var panel_h := 58.0 + float(shown_n) * 22.0 + (10.0 if shown_n == 0 else 4.0)
	var status_h := OF_STATUS_H if Game.player_mode == C.PM_ON_FOOT else STATUS_H
	var px := MARGIN
	# Leave room above the status panel for the scanner's off-screen target line.
	var py := size.y - MARGIN - status_h - 12.0 - panel_h - 34.0
	if py < 64.0:
		py = 64.0
	var rect := Rect2(px, py, panel_w, panel_h)
	draw_style_box(_panel_style, rect)
	UiTheme.draw_plate_deco(self, rect, UiTheme.BRACKET, true, 8.0)
	var x := px + 14.0
	var w := panel_w - 28.0
	var y := py + 22.0
	var cx := x
	var head_items: Array = [["contract", "%d/%d" % [active.size(), missions.max_active() if missions != null else 4]]]
	if inv != null:
		head_items.append(["credits", "%d" % inv.credits])
	_icon_row(head_items, cx, y, 13, UiTheme.TEXT, true)
	# Faction standing line (current system faction; pirate truce/aggro status on the right).
	var stand_txt := "Independent space"
	var stand_col := UiTheme.TEXT_DIM
	if Game.system is StarSystem and rep_mgr != null:
		var sys := Game.system as StarSystem
		var fac := "none"
		if sys.galaxy != null and sys.sid >= 0 and sys.sid < sys.galaxy.systems.size():
			fac = str(sys.galaxy.systems[sys.sid].get("faction", "none"))
		if fac != "" and fac != "none" and Factions.known(fac):
			stand_txt = "%s  %+d · %s" % [Factions.short_name(fac), rep_mgr.rep(fac), rep_mgr.standing(fac)]
			stand_col = rep_mgr.standing_color(fac)
		else:
			stand_txt = "Unclaimed space  ·  no flag"
	if rep_mgr != null:
		var aggro := "Pirates: %s" % rep_mgr.pirate_aggro_label()
		_text_right(x + w, y, aggro, 11, UiTheme.AMBER if rep_mgr.is_hostile("rust") else UiTheme.TEXT_FAINT)
	y += 17.0
	_text_left(Vector2(x, y), stand_txt, 12, stand_col)
	y += 12.0
	draw_line(Vector2(x, y), Vector2(x + w, y), Color(UiTheme.BORDER.r, UiTheme.BORDER.g, UiTheme.BORDER.b, 0.28), 1.0)
	y += 17.0
	if missions == null or active.is_empty():
		_text_left(Vector2(x, y), "No active contracts — dock at a station and open its Mission Board.", 11, UiTheme.TEXT_FAINT)
		return
	for i in shown_n:
		var mv: Variant = active[i]
		if not (mv is Dictionary):
			continue
		var m: Dictionary = mv as Dictionary
		var st := str(m.get("state", "active"))
		var title := str(m.get("title", "Contract"))
		if title.length() > 24:
			title = title.substr(0, 23) + "…"
		var tcol := UiTheme.TEXT
		if st == "ready":
			tcol = UiTheme.GREEN
		_text_left(Vector2(x, y), "● " + title, 12, tcol)
		var ptxt := missions.progress_text(m)
		if st == "ready":
			ptxt = "READY · " + ptxt
		var max_pw := 168.0
		if _font.get_string_size(ptxt, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 11).x > max_pw:
			ptxt = ptxt.substr(0, 22) + "…"
		_text_right(x + w, y, ptxt, 11, UiTheme.GREEN if st == "ready" else UiTheme.TEXT_DIM)
		y += 22.0
	if active.size() > shown_n:
		_text_left(Vector2(x, y - 4.0), "+%d more active contract(s)" % (active.size() - shown_n), 11, UiTheme.TEXT_FAINT)

## Mining beam progress banner above the interaction prompt.
func _draw_mining(ofp: OnFootPlayer) -> void:
	var ms: Dictionary = ofp.mining_state()
	if not bool(ms.get("active", false)):
		return
	var prog: float = clampf(float(ms.get("progress", 0.0)), 0.0, 1.0)
	var label := "MINING  %s  %d%%" % [str(ms.get("name", "Rock")).to_upper(), roundi(prog * 100.0)]
	var rw := 300.0
	var rect := Rect2((size.x - rw) * 0.5, size.y - MARGIN - 148.0, rw, 42.0)
	draw_style_box(_hint_style, rect)
	_text_left(Vector2(rect.position.x + 14.0, rect.position.y + 19.0), label, 12, UiTheme.AMBER)
	draw_rect(Rect2(rect.position.x + 14.0, rect.position.y + 26.0, rw - 28.0, 8.0), UiTheme.BG_TRACK, true)
	if prog > 0.0:
		draw_rect(Rect2(rect.position.x + 14.0, rect.position.y + 26.0, (rw - 28.0) * prog, 8.0), UiTheme.AMBER, true)

func _draw_detection(ofp: OnFootPlayer) -> void:
	# Nobody is watching you aboard your own ship or out on a planet surface: only show the
	# stealth eye when it actually matters (hostile ship / detection active).
	if not _feature("combat_hud"):
		return
	if detection_level <= 0.01 and detection_state == "unaware":
		var ch_d := ofp.character if (ofp.character != null and is_instance_valid(ofp.character)) else null
		if ch_d == null or ch_d.vessel == null:
			return
		var own_v: Variant = Game.player.get("vessel") if (Game.player != null and is_instance_valid(Game.player)) else null
		if own_v != null and ch_d.vessel == own_v:
			return
	var cx: float = size.x * 0.5
	var cy: float = MARGIN + 34.0
	var r := DETECT_R
	var lvl: float = clampf(detection_level, 0.0, 1.0)
	var st: String = detection_state
	var col := UiTheme.TEAL
	if st == "alert":
		col = UiTheme.RED
	elif st == "suspicious" or lvl > 0.01:
		col = UiTheme.AMBER
	var c := Vector2(cx, cy)
	draw_circle(c, r + 8.0, Color(UiTheme.BG_PANEL.r, UiTheme.BG_PANEL.g, UiTheme.BG_PANEL.b, 0.84))
	draw_arc(c, r + 8.0, 0.0, TAU, 48, Color(UiTheme.BORDER.r, UiTheme.BORDER.g, UiTheme.BORDER.b, 0.5), 1.2, true)
	draw_arc(c, r + 3.0, 0.0, TAU, 44, Color(1.0, 1.0, 1.0, 0.09), 3.4, true)
	if lvl > 0.005:
		draw_arc(c, r + 3.0, -PI * 0.5, -PI * 0.5 + TAU * lvl, 44, col, 3.4, true)
	if Art.has("icon:eye"):
		var tex: Texture2D = Art.icon("eye")
		if tex != null:
			var sz := 28.0
			var tint := Color(1.0, 1.0, 1.0, 0.35 + 0.65 * lvl)
			if st == "alert":
				tint = Color(1.0, 0.52, 0.48, 1.0)
			elif st == "suspicious" or lvl > 0.01:
				tint = Color(1.0, 0.84, 0.55, 0.4 + 0.6 * lvl)
			draw_texture_rect(tex, Rect2(cx - sz * 0.5, cy - sz * 0.5, sz, sz), false, tint)
	else:
		var ec := Color(col.r, col.g, col.b, 0.35 + 0.65 * lvl)
		draw_arc(c, 10.0, PI * 0.15, PI * 0.85, 12, ec, 2.0, true)
		draw_arc(c, 10.0, PI * 1.15, PI * 1.85, 12, ec, 2.0, true)
		draw_circle(c, 3.6, ec)
	var label := "HIDDEN"
	var lcol := UiTheme.TEXT_FAINT
	if st == "alert":
		label = "ALERT"
		lcol = UiTheme.RED
	elif st == "suspicious":
		label = "SUSPICIOUS"
		lcol = UiTheme.AMBER
	elif lvl > 0.01:
		label = "NOTICED"
		lcol = UiTheme.AMBER
	_text_center(cx, cy + r + 26.0, label, 12, lcol)

func _draw_detection_arcs() -> void:
	if _det_sources.is_empty():
		return
	var pchar := _onfoot_character()
	if pchar == null or pchar.vessel == null or not is_instance_valid(pchar.vessel):
		return
	var vessel: Vessel = pchar.vessel
	var center: Vector2 = size * 0.5
	var radius: float = minf(size.x, size.y) * 0.205
	var ppos: Vector2 = pchar.world_pos()
	for s_v: Variant in _det_sources:
		var s: Dictionary = s_v
		var c_v: Variant = s.get("character", null)
		if not is_instance_valid(c_v) or not (c_v is Character):
			continue
		var c: Character = c_v as Character
		if not c.alive or c.vessel != vessel:
			continue
		var st := str(s.get("state", "unaware"))
		if st == "unaware":
			continue
		var lvl: float = clampf(float(s.get("level", 0.0)), 0.0, 1.0)
		var age: float = float(s.get("age", 0.0))
		var alpha: float = clampf(lvl * 1.6, 0.25, 1.0) * clampf(1.0 - age / 0.75, 0.25, 1.0)
		var col := UiTheme.AMBER
		if st == "alert":
			col = UiTheme.RED
		var dirw: Vector2 = c.world_pos() - ppos
		if dirw.length_squared() < 0.0001:
			continue
		var ang: float = dirw.angle()
		var span: float = 0.09 + 0.10 * lvl
		var c2 := Color(col.r, col.g, col.b, alpha)
		draw_arc(center, radius, ang - span, ang + span, 16, Color(0.0, 0.0, 0.0, 0.45 * alpha), 7.0, true)
		draw_arc(center, radius, ang - span, ang + span, 16, c2, 3.4, true)
		var dirv := Vector2(cos(ang), sin(ang))
		var perp := Vector2(-dirv.y, dirv.x)
		var tip: Vector2 = center + dirv * (radius + 14.0 + 4.0 * lvl)
		var base: Vector2 = center + dirv * (radius + 5.0)
		draw_colored_polygon(PackedVector2Array([tip, base + perp * 5.0, base - perp * 5.0]), c2)

func _draw_paim_banner() -> void:
	if Game.player == null or not is_instance_valid(Game.player) or not (Game.player is Player):
		return
	var pl := Game.player as Player
	if pl.pause_aim == null or not is_instance_valid(pl.pause_aim):
		return
	var pa: PauseAim = pl.pause_aim
	var text := ""
	if pa.active:
		text = "PAUSE-AND-AIM   ·   %s shot   %s move   Backspace clear   %s execute   (%d / %d)" % [
			Keys.label("fire"), Keys.label("aim"), Keys.label("pause_aim"), pa.queue_size(), PauseAim.MAX_ACTIONS]
	elif pa.executing:
		text = "EXECUTING…"
	if text == "":
		return
	var tw: float = _font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 14).x
	var pw: float = tw + 34.0
	var r := Rect2((size.x - pw) * 0.5, MARGIN + 88.0, pw, 30.0)
	draw_style_box(_prompt_alt_style, r)
	_text_center(size.x * 0.5, r.position.y + 20.0, text, 14, UiTheme.AMBER if pa.active else UiTheme.TEXT_DIM)

func _draw_prompt() -> void:
	if Game.player == null or not is_instance_valid(Game.player) or not (Game.player is Player):
		return
	var pl := Game.player as Player
	var text: String = pl.prompt_text()
	var alt: String = pl.prompt_secondary_text()
	var dock_prog := -1.0
	if pl.boarding != null and is_instance_valid(pl.boarding) and pl.boarding.is_docking():
		dock_prog = pl.boarding.dock_progress()
	var hack: Dictionary = pl.hack_state()
	var hack_active: bool = bool(hack.get("active", false))
	var hack_p: float = clampf(float(hack.get("progress", 0.0)), 0.0, 1.0)
	var breach_t := -1.0
	if pl.gadgets != null and is_instance_valid(pl.gadgets):
		var ch := _onfoot_character()
		if ch != null and ch.vessel != null and is_instance_valid(ch.vessel):
			breach_t = pl.gadgets.breach_countdown(ch.vessel)
	if dock_prog >= 0.0:
		text = "Docking…  %d%%" % roundi(dock_prog * 100.0)
	if breach_t > 0.0:
		var bt := "Breach charge  %.1f s" % breach_t
		if alt != "":
			alt = alt + "   ·   " + bt
		elif text == "":
			text = bt
		else:
			alt = bt
	if text == "" and alt == "":
		return
	var on_foot: bool = Game.player_mode == C.PM_ON_FOOT
	var base_center: float = size.y - MARGIN - 52.0
	if not on_foot:
		base_center = size.y - MARGIN - SLOT_H - 12.0 - 28.0
	var main_h: float = 40.0 if text != "" else 0.0
	var alt_h: float = 28.0 if alt != "" else 0.0
	var gap_h: float = 5.0 if (main_h > 0.0 and alt_h > 0.0) else 0.0
	var total: float = main_h + gap_h + alt_h
	var top: float = base_center - total * 0.5
	if main_h > 0.0:
		var parts := _prompt_parts(text)
		var tw: float = _prompt_row(parts, 0.0, 0.0, PROMPT_FONT - 2, 26, UiTheme.TEXT, false)
		var lead: float = 46.0 if hack_active else 18.0
		var pw: float = tw + lead + 20.0
		var px: float = (size.x - pw) * 0.5
		var rect := Rect2(px, top, pw, main_h)
		draw_style_box(_prompt_style, rect)
		UiTheme.draw_plate_deco(self, rect, UiTheme.BRACKET, false, 7.0)
		if hack_active:
			var cc := Vector2(px + 25.0, top + 20.0)
			draw_arc(cc, 12.0, 0.0, TAU, 28, Color(1.0, 1.0, 1.0, 0.14), 3.4, true)
			if hack_p > 0.001:
				draw_arc(cc, 12.0, -PI * 0.5, -PI * 0.5 + TAU * hack_p, 28, UiTheme.AMBER, 3.4, true)
			draw_circle(cc, 2.2, UiTheme.AMBER)
		_prompt_row(parts, px + lead, top + 26.0, PROMPT_FONT - 2, 26, UiTheme.TEXT, true)
		if dock_prog >= 0.0:
			draw_rect(Rect2(px + 10.0, top + main_h - 6.0, (pw - 20.0) * dock_prog, 3.0), UiTheme.AMBER, true)
		top += main_h + gap_h
	if alt_h > 0.0:
		var aparts := _prompt_parts(alt)
		var aw: float = _prompt_row(aparts, 0.0, 0.0, 13, 20, UiTheme.TEXT_DIM, false)
		var apw: float = aw + 24.0
		var ar := Rect2((size.x - apw) * 0.5, top, apw, alt_h)
		draw_style_box(_prompt_alt_style, ar)
		_prompt_row(aparts, ar.position.x + 12.0, top + 19.0, 13, 20, UiTheme.TEXT_DIM, true)

## Docked feedback: a persistent subtle top-centre status pill (names the docked station/vessel)
## plus a brief arrival banner with the current key prompts. Drawn only while docked / just docked.
func _draw_docked_status() -> void:
	var info := _dock_partner_info()
	if not bool(info.get("docked", false)):
		return
	var name_up := str(info.get("name", "")).to_upper()
	if name_up == "":
		name_up = _dock_banner_name.to_upper()
	var cx: float = size.x * 0.5
	var tc := UiTheme.TEAL
	var dfont := UiTheme.display_font()
	# Persistent subtle status chip at top centre (clear of the top-right objective card).
	var chip_label := "DOCKED  ·  " + name_up
	var chip_fs := 12
	var chip_tw: float = dfont.get_string_size(chip_label, HORIZONTAL_ALIGNMENT_LEFT, -1.0, chip_fs).x
	var chip_w: float = chip_tw + 42.0
	var chip := Rect2(cx - chip_w * 0.5, MARGIN, chip_w, 26.0)
	draw_style_box(_prompt_alt_style, chip)
	draw_rect(Rect2(chip.position.x + 1.0, chip.position.y + 4.0, 3.0, chip.size.y - 8.0), Color(tc.r, tc.g, tc.b, 0.95), true)
	var glyph_c := Vector2(chip.position.x + 17.0, chip.position.y + 13.0)
	draw_arc(glyph_c + Vector2(-2.0, 0.0), 3.4, 0.0, TAU, 14, tc, 1.4, true)
	draw_arc(glyph_c + Vector2(2.0, 0.0), 3.4, 0.0, TAU, 14, UiTheme.AMBER, 1.4, true)
	draw_string(dfont, Vector2(chip.position.x + 30.0, chip.position.y + 18.0), chip_label, HORIZONTAL_ALIGNMENT_LEFT, -1.0, chip_fs, UiTheme.TEXT)
	# Brief arrival banner directly under the chip.
	if _dock_banner_t <= 0.0 or _dock_banner_name == "":
		return
	var age: float = DOCK_BANNER_TIME - _dock_banner_t
	var alpha: float = clampf(age / 0.18, 0.0, 1.0) * clampf(_dock_banner_t / 0.6, 0.0, 1.0)
	if alpha <= 0.01:
		return
	var bw: float = minf(460.0, size.x - 48.0)
	var bh := 58.0
	var slide: float = -8.0 * (1.0 - clampf(age / 0.22, 0.0, 1.0))
	var br := Rect2(cx - bw * 0.5, MARGIN + 34.0 + slide, bw, bh)
	draw_rect(br, Color(0.05, 0.06, 0.08, 0.93 * alpha), true)
	draw_rect(br, Color(tc.r, tc.g, tc.b, 0.55 * alpha), false, 1.0)
	draw_rect(Rect2(br.position.x + 4.0, br.position.y + 8.0, 4.0, bh - 16.0), Color(tc.r, tc.g, tc.b, 0.95 * alpha), true)
	var title := "DOCKED  ·  " + name_up
	var title_fs := 20
	var max_title_w := bw - 36.0
	while title_fs > 13 and dfont.get_string_size(title, HORIZONTAL_ALIGNMENT_LEFT, -1.0, title_fs).x > max_title_w:
		title_fs -= 1
	var title_col := Color(0.94, 1.0, 0.99, alpha)
	draw_string(dfont, Vector2(br.position.x + 18.0, br.position.y + 26.0), title, HORIZONTAL_ALIGNMENT_LEFT, -1.0, title_fs, title_col)
	var hint := ""
	if bool(info.get("station", false)):
		hint = "%s: Station services   |   %s: Walk ship   |   Hold %s: Undock" % [Keys.label("interact"), Keys.label("melee"), Keys.label("undock")]
	else:
		hint = "%s: Board / leave   |   Hold %s: Undock" % [Keys.label("interact"), Keys.label("undock")]
	var parts := _prompt_parts(hint)
	var sw: float = _prompt_row(parts, 0.0, 0.0, 12, 18, UiTheme.TEXT_DIM, false)
	_prompt_row(parts, cx - sw * 0.5, br.position.y + 48.0, 12, 18, Color(UiTheme.TEXT_DIM.r, UiTheme.TEXT_DIM.g, UiTheme.TEXT_DIM.b, alpha), true, alpha)

## Splits a prompt like "Hold U: Undock   |   V: Walk ship" into key-cap segments.
func _prompt_parts(text: String) -> Array:
	var out: Array = []
	for seg_v: String in text.split("|"):
		var sg := seg_v.strip_edges()
		if sg == "":
			continue
		var hold := false
		if sg.begins_with("Hold "):
			hold = true
			sg = sg.substr(5)
		if sg.ends_with(":") and sg.length() <= 13:
			out.append({"key": sg.trim_suffix(":"), "label": "", "hold": hold})
			continue
		var ci := sg.find(": ")
		if ci > 0 and ci <= 12:
			out.append({"key": sg.substr(0, ci), "label": sg.substr(ci + 2).strip_edges().to_upper(), "hold": hold})
		else:
			out.append({"key": "", "label": (("Hold " if hold else "") + sg).to_upper(), "hold": false})
	return out

## Draws (or just measures, when do_draw is false) a row of key-cap prompt segments:
## inverse-video amber key caps in the display face followed by the action in caps.
## Returns the row width.
func _prompt_row(parts: Array, x: float, base: float, fs: int, kfs: int, col: Color, do_draw: bool, alpha: float = 1.0) -> float:
	var dfont := UiTheme.display_font()
	var cx := x
	for i in parts.size():
		var p: Dictionary = parts[i]
		if i > 0:
			if do_draw:
				draw_rect(Rect2(cx + 9.0, base - float(fs) * 0.42, 3.0, 3.0), Color(col.r, col.g, col.b, 0.45 * col.a * alpha), true)
			cx += 22.0
		if bool(p.get("hold", false)):
			var hw: float = _font.get_string_size("HOLD", HORIZONTAL_ALIGNMENT_LEFT, -1.0, fs - 4).x
			if do_draw:
				_text_left(Vector2(cx, base), "HOLD", fs - 4, Color(UiTheme.AMBER.r, UiTheme.AMBER.g, UiTheme.AMBER.b, 0.8 * alpha))
			cx += hw + 6.0
		var key := str(p.get("key", ""))
		if key != "":
			var kw: float = dfont.get_string_size(key, HORIZONTAL_ALIGNMENT_LEFT, -1.0, kfs).x
			if do_draw:
				var kh := float(kfs) * 0.86
				draw_rect(Rect2(cx, base - kh * 0.80, kw + 10.0, kh), Color(UiTheme.AMBER.r, UiTheme.AMBER.g, UiTheme.AMBER.b, UiTheme.AMBER.a * alpha), true)
				draw_string(dfont, Vector2(cx + 5.0, base + 1.0), key, HORIZONTAL_ALIGNMENT_LEFT, -1.0, kfs, Color(UiTheme.TEXT_DARK.r, UiTheme.TEXT_DARK.g, UiTheme.TEXT_DARK.b, UiTheme.TEXT_DARK.a * alpha))
			cx += kw + 10.0 + 8.0
		var label := str(p.get("label", ""))
		if do_draw:
			_text_left(Vector2(cx, base), label, fs, Color(col.r, col.g, col.b, col.a * alpha))
		cx += _font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1.0, fs).x
	return cx - x

# --- discovery scanner ----------------------------------------------------------------------

func _scanner() -> Scanner:
	if Game.main == null or not is_instance_valid(Game.main):
		return null
	var sv: Variant = (Game.main as Object).get("scanner")
	if sv is Scanner and is_instance_valid(sv):
		return sv as Scanner
	return null

## Scan prompt + progress: a marker on the target with its label and the "R: Scan" hint (or the
## scanned tick), a channel progress ring, and an unobtrusive "R: scan — <name>" line above the
## bottom-left status panel when the target is off-screen.
func _draw_scan() -> void:
	var sc := _scanner()
	if sc == null:
		return
	var cur: Dictionary = sc.current
	if cur.is_empty():
		return
	var label := str(cur.get("label", ""))
	var scanned := bool(cur.get("scanned", false))
	var scanning_now := sc.scanning and sc.scan_id == str(cur.get("id", ""))
	var prog := clampf(sc.scan_progress, 0.0, 1.0) if scanning_now else 0.0
	var pos_v: Variant = cur.get("pos", Vector2.ZERO)
	var pos_w: Vector2 = pos_v if pos_v is Vector2 else Vector2.ZERO
	var sp := _world_to_screen(pos_w)
	var mx := 54.0
	var my := 54.0
	var on_screen := sp.x >= mx and sp.y >= my and sp.x <= size.x - mx and sp.y <= size.y - my
	var accent := UiTheme.TEAL if scanned and not scanning_now else UiTheme.AMBER
	if scanning_now:
		accent = UiTheme.AMBER
	if on_screen:
		_draw_scan_marker(sp, cur, label, scanned, scanning_now, prog, accent)
	else:
		_draw_scan_offscreen(label, scanned, scanning_now, prog, accent)

func _draw_scan_marker(sp: Vector2, cur: Dictionary, label: String, scanned: bool, scanning_now: bool, prog: float, accent: Color) -> void:
	# Marker: diamond + corner ticks around the target point.
	var pulse := 0.80 + 0.20 * sin(_time * 5.0)
	var c := Color(accent.r, accent.g, accent.b, pulse)
	var shadow := Color(0.0, 0.02, 0.03, 0.55 * pulse)
	var r := 15.0
	var pts := PackedVector2Array([sp + Vector2(0.0, -r), sp + Vector2(r, 0.0), sp + Vector2(0.0, r), sp + Vector2(-r, 0.0), sp + Vector2(0.0, -r)])
	draw_polyline(pts, shadow, 4.6, true)
	draw_polyline(pts, c, 1.8, true)
	draw_circle(sp, 2.2, c)
	if scanning_now:
		draw_arc(sp, 23.0, 0.0, TAU, 40, Color(1.0, 1.0, 1.0, 0.12), 3.4, true)
		draw_arc(sp, 23.0, -PI * 0.5, -PI * 0.5 + TAU * prog, 40, UiTheme.AMBER, 3.4, true)
	# Label pill below the marker.
	var show_key := not scanned and not scanning_now
	var text := label
	if scanning_now:
		text = "Scanning…  %d%%" % roundi(prog * 100.0)
	elif scanned:
		text = label
	else:
		text = label
	var fs := 14
	var tw := _font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, fs).x
	var key_w := 26.0 if show_key else 0.0
	var pw := tw + key_w + 22.0
	var ph := 28.0
	var px := clampf(sp.x - pw * 0.5, 8.0, maxf(size.x - pw - 8.0, 8.0))
	var py := clampf(sp.y + 26.0, 8.0, maxf(size.y - ph - 8.0, 8.0))
	if py < sp.y + 20.0:
		py = clampf(sp.y - 26.0 - ph, 8.0, maxf(size.y - ph - 8.0, 8.0))
	var prect := Rect2(px, py, pw, ph)
	draw_style_box(_prompt_alt_style, prect)
	var tx := px + 11.0
	if show_key:
		var kr := Rect2(tx, py + 5.0, 18.0, 18.0)
		draw_style_box(UiTheme.panel_style(Color(0.10, 0.16, 0.18, 0.95), Color(UiTheme.AMBER.r, UiTheme.AMBER.g, UiTheme.AMBER.b, 0.85), 4, 1), kr)
		_text_center(kr.position.x + 9.0, py + 18.0, Keys.label("scan"), 12, UiTheme.AMBER)
		tx += key_w
	var tcol := Color(0.94, 1.0, 0.99, 1.0) if not scanned else UiTheme.TEAL
	if scanning_now:
		tcol = UiTheme.AMBER
	_text_left(Vector2(tx, py + 19.0), text, fs, tcol)
	if scanning_now:
		draw_rect(Rect2(px + 8.0, py + ph - 4.0, (pw - 16.0) * prog, 2.5), UiTheme.AMBER, true)

func _draw_scan_offscreen(label: String, scanned: bool, scanning_now: bool, prog: float, accent: Color) -> void:
	var on_foot: bool = Game.player_mode == C.PM_ON_FOOT
	var of_h := OF_STATUS_H
	if on_foot:
		var ofp_s := _onfoot_player()
		if ofp_s != null and ch_is_surface(ofp_s):
			of_h += 30.0
	var y := size.y - MARGIN - of_h - 38.0 if on_foot else size.y - MARGIN - STATUS_H - 38.0
	var text := ""
	var key: String = Keys.label("scan")
	if scanning_now:
		text = "Scanning…  %d%%" % roundi(prog * 100.0)
	elif scanned:
		text = label
	else:
		text = "%s: scan — %s" % [key, label.trim_prefix("Scan ")]
	var fs := 13
	var parts := _prompt_parts(text)
	var tcol := accent if (scanned or scanning_now) else UiTheme.TEXT_DIM
	var tw := _prompt_row(parts, 0.0, 0.0, fs, 19, tcol, false)
	var pw := tw + 26.0
	var ph := 26.0
	var prect := Rect2(MARGIN, y, pw, ph)
	draw_style_box(_hint_style, prect)
	_prompt_row(parts, prect.position.x + 13.0, prect.position.y + 18.0, fs, 19, tcol, true)
	if scanning_now:
		draw_rect(Rect2(prect.position.x + 8.0, prect.position.y + ph - 3.0, (pw - 16.0) * prog, 2.0), UiTheme.AMBER, true)

# --- text helpers ---------------------------------------------------------------------------

func _text_left(pos: Vector2, text: String, font_size: int, color: Color) -> void:
	draw_string(_font, pos, text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size, color)

func _text_right(right_x: float, baseline_y: float, text: String, font_size: int, color: Color) -> void:
	var w := _font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size).x
	draw_string(_font, Vector2(right_x - w, baseline_y), text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size, color)

func _text_center(cx: float, baseline_y: float, text: String, font_size: int, color: Color) -> void:
	var w := _font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size).x
	draw_string(_font, Vector2(cx - w * 0.5, baseline_y), text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size, color)
