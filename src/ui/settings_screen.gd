class_name SettingsScreen
extends Control
## Settings screen (opened through ScreenManager as "settings"). Pauses the world while open.
## Graphics presets (Low/Medium/High/Ultra/Custom) + individual options, window mode, vsync,
## FPS cap, gameplay toggles, audio sliders, screen shake and live key/mouse rebinding.
## Every change is applied and saved immediately through the Settings and Keys autoloads.

signal closed(data: Dictionary)

const GFX_KEYS: Array[String] = ["gi", "shadows", "glow", "debris"]
const PRESET_ORDER: Array[String] = ["Low", "Medium", "High", "Ultra", "Custom"]
const WINDOW_ORDER: Array[String] = ["windowed", "maximized", "fullscreen", "exclusive"]
const FPS_OPTIONS: Array[int] = [0, 30, 60, 120, 144, 240]
const UPSCALER_ORDER: Array[String] = ["off", "fsr1", "temporal", "fsr22", "fsr3", "fsr4", "dlss"]
const UPSCALER_LABELS: Array[String] = [
	"Off (native / bilinear)",
	"FSR 1.0 (spatial EASU + RCAS)",
	"Temporal 2D (motion vectors + TAA + RCAS)",
	"FSR 2.2 — unavailable in 2D",
	"FSR 3 — unavailable in 2D",
	"FSR 4 — unavailable in 2D",
	"DLSS — unavailable (NVIDIA NGX)",
]

var pause_world: bool = true
var _args: Dictionary = {}
var _opened_frame: int = -1
var _built: bool = false
var _rebind_action: String = ""
var _rebind_btn: Button = null
var _preset_opt: OptionButton = null
var _window_opt: OptionButton = null
var _fps_opt: OptionButton = null
var _upscaler_opt: OptionButton = null
var _render_api_opt: OptionButton = null
var _api_status_lbl: Label = null
var _restart_api_btn: Button = null
var _vsync_chk: CheckBox = null
var _toggles: Dictionary = {}      # key -> CheckBox
var _sliders: Dictionary = {}      # key -> HSlider
var _value_labels: Dictionary = {} # key -> Label
var _bind_buttons: Dictionary = {} # action -> Button
var _back_btn: Button = null
var _status: Label = null
var _tabs: Dictionary = {}         # tab name -> Button
var _panels: Dictionary = {}       # tab name -> Control
var _tab: String = "Graphics"
var _rebuild_bindings: bool = false

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	theme = UiTheme.make_theme()
	_opened_frame = Engine.get_process_frames()
	_build()
	focus.call_deferred()

func setup(args: Dictionary) -> void:
	_args = args
	if args.has("tab"):
		_tab = str(args["tab"])

func focus() -> void:
	if not is_inside_tree():
		return
	if _back_btn != null and is_instance_valid(_back_btn) and _back_btn.is_inside_tree():
		_back_btn.grab_focus()

func _close() -> void:
	if _rebind_action != "":
		_cancel_rebind()
	closed.emit({"action": "back"})

# --- input ------------------------------------------------------------------------------------

func _input(event: InputEvent) -> void:
	if _rebind_action != "":
		if event is InputEventKey:
			var ke := event as InputEventKey
			if ke.pressed and not ke.echo:
				get_viewport().set_input_as_handled()
				if ke.keycode == KEY_ESCAPE:
					_cancel_rebind()
					return
				Keys.rebind(_rebind_action, {"key": ke.keycode})
				_finish_rebind()
				return
		elif event is InputEventMouseButton:
			var mb := event as InputEventMouseButton
			if mb.pressed and mb.button_index != MOUSE_BUTTON_NONE:
				get_viewport().set_input_as_handled()
				Keys.rebind(_rebind_action, {"mouse": mb.button_index})
				_finish_rebind()
				return
		# While waiting for a new binding, swallow other input (joystick, etc.).
		get_viewport().set_input_as_handled()
		return
	if Engine.get_process_frames() <= _opened_frame:
		return
	if event.is_action_pressed("pause") or event.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		_close()

func _cancel_rebind() -> void:
	if _rebind_btn != null and is_instance_valid(_rebind_btn) and _rebind_action != "":
		_rebind_btn.text = Keys.label(_rebind_action)
	if _status != null:
		_status.text = "Rebinding cancelled."
	_rebind_action = ""
	_rebind_btn = null

func _finish_rebind() -> void:
	var action := _rebind_action
	_rebind_action = ""
	_rebind_btn = null
	if _status != null:
		_status.text = "%s bound to %s." % [UiTheme.action_label(action), Keys.label(action)]
	for act_v: Variant in _bind_buttons.keys():
		var act := str(act_v)
		var b: Button = _bind_buttons[act_v]
		if is_instance_valid(b):
			b.text = Keys.label(act)
			b.add_theme_color_override("font_color", UiTheme.AMBER if Keys.spec(act) != Keys.DEFAULTS.get(act, {}) else UiTheme.TEXT)

# --- build ------------------------------------------------------------------------------------

func _build() -> void:
	if _built:
		return
	_built = true
	UiTheme.add_crt_backdrop(self)

	var center := CenterContainer.new()
	center.name = "Center"
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(center)

	var panel := PanelContainer.new()
	panel.name = "Panel"
	panel.custom_minimum_size = Vector2(1060, 760)
	panel.mouse_filter = Control.MOUSE_FILTER_STOP
	panel.add_theme_stylebox_override("panel", UiTheme.panel_style(Color(0.045, 0.035, 0.026, 0.94), UiTheme.BORDER, 0, 1))
	UiTheme.decorate(panel, UiTheme.BRACKET, true, 16.0)
	center.add_child(panel)

	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 30)
	margin.add_theme_constant_override("margin_right", 30)
	margin.add_theme_constant_override("margin_top", 24)
	margin.add_theme_constant_override("margin_bottom", 24)
	panel.add_child(margin)

	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 10)
	margin.add_child(col)

	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", 14)
	col.add_child(head)
	var title := UiTheme.make_title("SETTINGS", 58, Color(1.0, 0.83, 0.58, 1.0))
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(title)
	_back_btn = UiTheme.make_button("Back  [Esc]", true)
	_back_btn.name = "BackButton"
	_back_btn.custom_minimum_size = Vector2(170, 42)
	_back_btn.pressed.connect(_close)
	head.add_child(_back_btn)

	var sub := UiTheme.make_label("Changes apply and save immediately. Graphics presets set the individual quality options below.", 13, UiTheme.TEXT_DIM)
	col.add_child(sub)

	var tab_row := HBoxContainer.new()
	tab_row.add_theme_constant_override("separation", 8)
	col.add_child(tab_row)
	for tn: String in ["Graphics", "Audio", "Controls"]:
		var tb := Button.new()
		tb.name = "Tab_" + tn
		tb.text = tn
		tb.toggle_mode = true
		tb.focus_mode = Control.FOCUS_ALL
		tb.custom_minimum_size = Vector2(150, 40)
		tb.add_theme_font_size_override("font_size", 17)
		tb.text = tn.to_upper()
		tb.add_theme_font_override("font", UiTheme.display_font())
		tb.add_theme_font_size_override("font_size", 26)
		var tn_cap := tn
		tb.pressed.connect(func() -> void: _show_tab(tn_cap))
		_tabs[tn] = tb
		tab_row.add_child(tb)

	var scroll := ScrollContainer.new()
	scroll.name = "Scroll"
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.custom_minimum_size = Vector2(0, 520)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	col.add_child(scroll)

	var body := VBoxContainer.new()
	body.name = "Body"
	body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body.add_theme_constant_override("separation", 8)
	scroll.add_child(body)

	_panels["Graphics"] = _build_graphics()
	_panels["Audio"] = _build_audio()
	_panels["Controls"] = _build_controls()
	for pn: String in _panels:
		var p: Control = _panels[pn]
		p.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		body.add_child(p)

	_status = UiTheme.make_label("", 13, UiTheme.AMBER_DEEP)
	_status.name = "Status"
	col.add_child(_status)
	UiTheme.add_scan_overlay(self, 0.08)
	_refresh_values()
	_show_tab(_tab if _panels.has(_tab) else "Graphics")

func _section_title(text: String, hint: String = "") -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	var l := UiTheme.make_section_label(text, 16, UiTheme.AMBER)
	row.add_child(l)
	if hint != "":
		var h := UiTheme.make_label(hint, 13, UiTheme.TEXT_FAINT)
		h.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		h.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		row.add_child(h)
	return row

func _row(label_text: String, control: Control, hint: String = "") -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	row.custom_minimum_size = Vector2(0, 40)
	var l := UiTheme.make_label(label_text, 17, UiTheme.TEXT)
	l.custom_minimum_size = Vector2(250, 0)
	row.add_child(l)
	if control is CheckBox:
		# Toggles stay compact ("[#] ON"); a spacer keeps the hint column aligned.
		control.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
		row.add_child(control)
		var spacer := Control.new()
		spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
		row.add_child(spacer)
	else:
		control.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_child(control)
	if hint != "":
		var h := UiTheme.make_label(hint, 12, UiTheme.TEXT_FAINT)
		h.custom_minimum_size = Vector2(230, 0)
		h.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		h.clip_text = true
		h.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		h.tooltip_text = hint
		h.mouse_filter = Control.MOUSE_FILTER_PASS
		row.add_child(h)
	return row

func _note_label(text: String) -> Label:
	var l := UiTheme.make_label(text, 12, UiTheme.TEXT_FAINT)
	l.name = "Note"
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return l

func _make_check(key: String) -> CheckBox:
	var cb := CheckBox.new()
	cb.name = "Check_" + key
	cb.focus_mode = Control.FOCUS_ALL
	cb.add_theme_font_size_override("font_size", 16)
	cb.custom_minimum_size = Vector2(110, 0)
	cb.text = "OFF"
	cb.toggled.connect(func(on: bool) -> void: _on_toggle(key, on))
	cb.toggled.connect(func(on: bool) -> void: cb.text = "ON" if on else "OFF")
	_toggles[key] = cb
	return cb

func _make_slider(key: String, lo: float, hi: float) -> HSlider:
	var s := HSlider.new()
	s.name = "Slider_" + key
	s.min_value = lo
	s.max_value = hi
	s.step = 0.01
	s.focus_mode = Control.FOCUS_ALL
	s.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	s.custom_minimum_size = Vector2(260, 26)
	s.value_changed.connect(func(v: float) -> void: _on_slider(key, v))
	_sliders[key] = s
	return s

func _slider_row(text: String, key: String, lo: float, hi: float) -> HBoxContainer:
	var s := _make_slider(key, lo, hi)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	row.custom_minimum_size = Vector2(0, 40)
	var l := UiTheme.make_label(text, 17, UiTheme.TEXT)
	l.custom_minimum_size = Vector2(250, 0)
	row.add_child(l)
	row.add_child(s)
	var v := UiTheme.make_label("", 15, UiTheme.AMBER)
	v.custom_minimum_size = Vector2(60, 0)
	v.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_value_labels[key] = v
	row.add_child(v)
	return row

func _build_graphics() -> Control:
	var v := VBoxContainer.new()
	v.name = "GraphicsPanel"
	v.add_theme_constant_override("separation", 6)

	v.add_child(_section_title("QUALITY", "Low runs at 60 FPS on weak GPUs (no GI, no shadows, low particles)"))
	_preset_opt = OptionButton.new()
	_preset_opt.name = "PresetOption"
	_preset_opt.focus_mode = Control.FOCUS_ALL
	_preset_opt.add_theme_font_size_override("font_size", 17)
	for p: String in PRESET_ORDER:
		_preset_opt.add_item(p)
	_preset_opt.item_selected.connect(func(idx: int) -> void:
		var ps := PRESET_ORDER[clampi(idx, 0, PRESET_ORDER.size() - 1)]
		if ps != "Custom":
			Settings.set_preset(ps)
		_refresh_values()
		_status.text = "Quality preset: %s" % ps
	)
	v.add_child(_row("Graphics preset", _preset_opt, "Sets GI, shadows, glow, particles, debris, resolution"))
	var gfx_names := {"gi": "Global illumination", "shadows": "Shadows", "glow": "Glow", "debris": "Debris"}
	for key: String in GFX_KEYS:
		v.add_child(_row(str(gfx_names.get(key, key.capitalize())), _make_check(key), "Lighting/effects quality"))
	v.add_child(_slider_row("Particles", "particles", 0.0, 1.0))
	v.add_child(_slider_row("Resolution scale", "res_scale", 0.5, 1.0))

	v.add_child(_section_title("UPSCALING", "FSR 1.0 = spatial, Temporal 2D = motion-vector TAA; pair with Resolution scale below 100%"))
	_upscaler_opt = OptionButton.new()
	_upscaler_opt.name = "UpscalerOption"
	_upscaler_opt.focus_mode = Control.FOCUS_ALL
	_upscaler_opt.add_theme_font_size_override("font_size", 17)
	for ui: int in UPSCALER_LABELS.size():
		_upscaler_opt.add_item(UPSCALER_LABELS[ui])
		if ui >= 3:
			_upscaler_opt.set_item_disabled(ui, true)
	_upscaler_opt.item_selected.connect(_on_upscaler_selected)
	v.add_child(_row("Upscaler", _upscaler_opt, "FSR 1.0 spatial EASU+RCAS or Temporal 2D motion-vector TAA+RCAS"))
	v.add_child(_note_label("Temporal 2D reprojects camera pan/zoom + per-object motion vectors (moving ships, orbiting planets, character) into a neighbourhood-clamped history buffer with EASU/RCAS reconstruction — a custom 2D temporal resolve, not FSR 2/3/4 or DLSS. FSR 2.2 / FSR 3 / FSR 4 and NVIDIA DLSS need engine-integrated depth/motion-vector pipelines, frame generation or the proprietary NVIDIA NGX SDK, which Godot 4.8's 2D renderer does not expose — listed above as unavailable."))

	v.add_child(_section_title("RAY TRACING", "Software 2D light transport via radiance cascades"))
	_toggles["ray_tracing"] = _make_check("ray_tracing")
	v.add_child(_row("Ray tracing", _toggles["ray_tracing"], "High-density 2D ray-traced GI: 7 cascades, finer probes (overrides preset GI quality)"))
	_toggles["path_tracing"] = _make_check("path_tracing")
	v.add_child(_row("Path tracing", _toggles["path_tracing"], "Experimental highest-density 2D light transport (slowest; requires strong GPU)"))
	v.add_child(_note_label("Ray tracing / path tracing run as high-quality software 2D radiance cascades. Hardware GPU ray tracing and path tracing (DXR / Vulkan RT) are not part of Godot's 2D canvas renderer."))

	_toggles["auto_perf"] = _make_check("auto_perf")
	v.add_child(_row("Adaptive performance", _toggles["auto_perf"], "Automatically sheds GI/glow/FX lights if frame time stays high"))
	_toggles["show_perf_overlay"] = _make_check("show_perf_overlay")
	v.add_child(_row("Performance overlay [F3]", _toggles["show_perf_overlay"], "Live FPS, 1% low, frame-time graph & engine stats"))
	var bench_btn := UiTheme.make_button("Open Benchmark Suite")
	bench_btn.name = "OpenBenchmarkButton"
	bench_btn.pressed.connect(func() -> void:
		var ui_v: Variant = Game.ui
		if ui_v != null and is_instance_valid(ui_v) and ui_v is ScreenManager:
			var sm := ui_v as ScreenManager
			var ret := "main_menu" if sm.is_open("main_menu") else ("pause" if sm.is_open("pause") else "")
			sm.close_all()
			sm.call_deferred("open", "benchmark", {"return_to": ret})
		else:
			_close()
	)
	v.add_child(_row("Built-in benchmark", bench_btn, "4-stage performance test with sparklines & JSON report"))

	v.add_child(_section_title("DISPLAY"))
	_window_opt = OptionButton.new()
	_window_opt.name = "WindowOption"
	_window_opt.focus_mode = Control.FOCUS_ALL
	_window_opt.add_theme_font_size_override("font_size", 17)
	for wn: String in WINDOW_ORDER:
		_window_opt.add_item(wn.capitalize())
	_window_opt.item_selected.connect(func(idx: int) -> void:
		var mode := WINDOW_ORDER[clampi(idx, 0, WINDOW_ORDER.size() - 1)]
		Settings.set_value("window_mode", mode)
		_status.text = "Window mode: %s" % mode.capitalize()
	)
	v.add_child(_row("Window mode", _window_opt))
	_vsync_chk = _make_check("vsync")
	v.add_child(_row("VSync", _vsync_chk))
	_fps_opt = OptionButton.new()
	_fps_opt.name = "FpsOption"
	_fps_opt.focus_mode = Control.FOCUS_ALL
	_fps_opt.add_theme_font_size_override("font_size", 17)
	for cap: int in FPS_OPTIONS:
		_fps_opt.add_item("Uncapped" if cap == 0 else "%d FPS" % cap)
	_fps_opt.item_selected.connect(func(idx: int) -> void:
		var cap := FPS_OPTIONS[clampi(idx, 0, FPS_OPTIONS.size() - 1)]
		Settings.set_value("fps_cap", cap)
		_status.text = "FPS cap: %s" % ("Uncapped" if cap == 0 else str(cap))
	)
	v.add_child(_row("FPS cap", _fps_opt, "Display refresh stays VSync'd"))

	v.add_child(_section_title("RENDERING BACKEND", "Switch API by relaunching the game (Windows)"))
	_render_api_opt = OptionButton.new()
	_render_api_opt.name = "RenderApiOption"
	_render_api_opt.focus_mode = Control.FOCUS_ALL
	_render_api_opt.add_theme_font_size_override("font_size", 17)
	for api_i: int in Settings.RENDER_API_ORDER.size():
		var api_id := Settings.RENDER_API_ORDER[api_i]
		_render_api_opt.add_item(Settings.render_api_label(api_id))
		if not Settings.render_api_available(api_id):
			_render_api_opt.set_item_disabled(api_i, true)
	_render_api_opt.item_selected.connect(_on_render_api_selected)
	v.add_child(_row("Graphics API", _render_api_opt, "Vulkan Forward+ | DirectX 12 Forward+ | OpenGL Compatibility"))
	_api_status_lbl = UiTheme.make_label("", 13, UiTheme.TEXT_DIM)
	_api_status_lbl.name = "ActiveApiLabel"
	v.add_child(_api_status_lbl)
	_restart_api_btn = UiTheme.make_button("Restart & Apply")
	_restart_api_btn.name = "RestartRenderApiButton"
	_restart_api_btn.pressed.connect(_restart_for_render_api)
	v.add_child(_row("Switch backend", _restart_api_btn, "Relaunches QUIETLOOM with the selected rendering API"))
	v.add_child(_note_label("Vulkan is the default Forward+ backend; DirectX 12 uses the same Forward+ renderer through Godot's D3D12 driver; OpenGL Compatibility is a fallback for older drivers. Changing backend requires restarting the process, so this relaunches the game with the same arguments."))

	v.add_child(_section_title("INTERFACE", "Applies to screens opened after the change"))
	_toggles["crt_effects"] = _make_check("crt_effects")
	v.add_child(_row("CRT screen effects", _toggles["crt_effects"], "Amber tube behind menus, scanlines on panels"))
	_toggles["reduce_motion"] = _make_check("reduce_motion")
	v.add_child(_row("Reduce motion", _toggles["reduce_motion"], "No flicker, hum bar, drift or boot animation"))

	v.add_child(_section_title("GAMEPLAY"))
	v.add_child(_row("Screen shake", _make_slider("screen_shake", 0.0, 1.5), "0 = off, 1 = default, 1.5 = heavy"))
	_toggles["auto_pause_aim"] = _make_check("auto_pause_aim")
	v.add_child(_row("Pause-and-aim auto pause", _toggles["auto_pause_aim"], "Pause again after each queued on-foot action"))
	_toggles["flight_assist"] = _make_check("flight_assist")
	v.add_child(_row("Flight assist", _toggles["flight_assist"], "Brake/assist keeps the ship steady"))
	_toggles["pilot_turrets_follow_mouse"] = _make_check("pilot_turrets_follow_mouse")
	v.add_child(_row("Turrets follow cursor", _toggles["pilot_turrets_follow_mouse"], "Player-piloted ship weapons aim at the mouse cursor; off = fixed hull facing"))
	_toggles["view_25d"] = _make_check("view_25d")
	v.add_child(_row("2.5D depth", _toggles["view_25d"], "Angled oblique camera, extruded ship hulls, drop shadows and layered lighting for depth"))
	return v

func _build_audio() -> Control:
	var v := VBoxContainer.new()
	v.name = "AudioPanel"
	v.add_theme_constant_override("separation", 6)
	v.add_child(_section_title("VOLUME", "Applied live to the Master / Music / SFX buses"))
	v.add_child(_slider_row("Master volume", "vol_master", 0.0, 1.0))
	v.add_child(_slider_row("Music volume", "vol_music", 0.0, 1.0))
	v.add_child(_slider_row("SFX volume", "vol_sfx", 0.0, 1.0))
	var note := UiTheme.make_label("Synthesised soundtrack: menu/lullaby layers, flight pulse, danger tension and station ambience. Music responds to combat and location.", 14, UiTheme.TEXT_DIM)
	note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	v.add_child(note)
	return v

func _build_controls() -> Control:
	var v := VBoxContainer.new()
	v.name = "ControlsPanel"
	v.add_theme_constant_override("separation", 4)
	v.add_child(_section_title("KEY BINDINGS", "Click a binding, then press a key or mouse button. Esc cancels. Amber = changed from default."))
	var scroll := ScrollContainer.new()
	scroll.name = "BindScroll"
	scroll.custom_minimum_size = Vector2(0, 470)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	v.add_child(scroll)
	var grid := GridContainer.new()
	grid.name = "BindGrid"
	grid.columns = 2
	grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grid.add_theme_constant_override("h_separation", 28)
	grid.add_theme_constant_override("v_separation", 4)
	scroll.add_child(grid)
	for act: String in Keys.actions():
		var row := HBoxContainer.new()
		row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_theme_constant_override("separation", 8)
		row.custom_minimum_size = Vector2(470, 34)
		var l := UiTheme.make_label(UiTheme.action_label(act), 15, UiTheme.TEXT_DIM)
		l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		l.clip_text = true
		row.add_child(l)
		var b := Button.new()
		b.name = "Bind_" + act
		b.text = Keys.label(act)
		b.custom_minimum_size = Vector2(150, 30)
		b.focus_mode = Control.FOCUS_ALL
		b.add_theme_font_size_override("font_size", 14)
		b.add_theme_stylebox_override("normal", UiTheme.button_style(Color(0.075, 0.060, 0.046, 0.94), Color(UiTheme.BORDER.r, UiTheme.BORDER.g, UiTheme.BORDER.b, 0.45), 1, 10, 4))
		b.add_theme_stylebox_override("hover", UiTheme.button_style(Color(0.20, 0.145, 0.08, 0.96), UiTheme.AMBER_DEEP, 1, 10, 4))
		b.add_theme_stylebox_override("pressed", UiTheme.button_style(UiTheme.AMBER_DIM, UiTheme.AMBER, 2, 10, 4))
		var act_cap := act
		b.pressed.connect(func() -> void: _begin_rebind(act_cap, b))
		_bind_buttons[act] = b
		row.add_child(b)
		grid.add_child(row)
	var reset_btn := UiTheme.make_button("Reset All Bindings", false)
	reset_btn.name = "ResetBindingsButton"
	reset_btn.custom_minimum_size = Vector2(0, 40)
	reset_btn.pressed.connect(func() -> void:
		_cancel_rebind()
		Keys.reset_all()
		for act_v: Variant in _bind_buttons.keys():
			var act := str(act_v)
			var b: Button = _bind_buttons[act_v]
			if is_instance_valid(b):
				b.text = Keys.label(act)
				b.add_theme_color_override("font_color", UiTheme.TEXT)
		_status.text = "All key bindings reset to defaults."
	)
	v.add_child(reset_btn)
	return v

func _show_tab(tab_name: String) -> void:
	if not _panels.has(tab_name):
		return
	_tab = tab_name
	for tn: String in _panels:
		(_panels[tn] as Control).visible = tn == tab_name
	for tn2: Variant in _tabs:
		(_tabs[tn2] as Button).set_pressed_no_signal(str(tn2) == tab_name)

# --- value binding ----------------------------------------------------------------------------

func _refresh_values() -> void:
	if _preset_opt != null:
		var preset := str(Settings.get_value("gfx_preset"))
		var pi := PRESET_ORDER.find(preset)
		_preset_opt.selected = pi if pi >= 0 else 4
	for key: Variant in _toggles:
		var cb_v: Variant = _toggles[key]
		if cb_v is CheckBox and is_instance_valid(cb_v):
			var cb := cb_v as CheckBox
			var on := bool(Settings.get_value(str(key)))
			cb.set_pressed_no_signal(on)
			cb.text = "ON" if on else "OFF"
	for key3: Variant in _sliders:
		var sk := str(key3)
		var s: HSlider = _sliders[key3]
		if is_instance_valid(s):
			s.set_value_no_signal(float(Settings.get_value(sk)))
		_update_value_label(sk)
	if _window_opt != null:
		var wi := WINDOW_ORDER.find(str(Settings.get_value("window_mode")))
		_window_opt.selected = wi if wi >= 0 else 0
	if _fps_opt != null:
		var fi := FPS_OPTIONS.find(int(Settings.get_value("fps_cap")))
		_fps_opt.selected = fi if fi >= 0 else 0
	if _upscaler_opt != null:
		var ui := UPSCALER_ORDER.find(str(Settings.get_value("upscaler")))
		_upscaler_opt.selected = ui if ui >= 0 else 0
	if _render_api_opt != null:
		var ri := Settings.RENDER_API_ORDER.find(str(Settings.get_value("render_api")))
		_render_api_opt.selected = ri if ri >= 0 else 0
	if _api_status_lbl != null:
		_api_status_lbl.text = "Active now: %s" % Settings.render_api_label(Settings.current_render_api())
	if _restart_api_btn != null:
		var sel_api := str(Settings.get_value("render_api"))
		_restart_api_btn.disabled = sel_api == Settings.current_render_api() or not Settings.render_api_available(sel_api)

func _update_value_label(key: String) -> void:
	if not _value_labels.has(key):
		return
	var l: Label = _value_labels[key]
	if not is_instance_valid(l):
		return
	var v := float(Settings.get_value(key))
	if key == "particles" or key == "vol_master" or key == "vol_music" or key == "vol_sfx":
		l.text = "%d%%" % int(round(v * 100.0))
	elif key == "res_scale":
		l.text = "%.2fx" % v
	else:
		l.text = "%.2f" % v

func _on_toggle(key: String, on: bool) -> void:
	if key == "ray_tracing" or key == "path_tracing":
		if on:
			var other := "path_tracing" if key == "ray_tracing" else "ray_tracing"
			Settings.set_value(other, false, false)
			Settings.set_value("gi", true, false)
		Settings.set_value(key, on, false)
		Settings.set_value("gfx_preset", "Custom", false)
		Settings.apply()
		Settings.save_settings()
		_refresh_values()
		_status.text = "%s: %s" % ["Ray tracing" if key == "ray_tracing" else "Path tracing", "On (software 2D GI)" if on else "Off"]
		return
	if key == "gi" and not on:
		Settings.set_value("ray_tracing", false, false)
		Settings.set_value("path_tracing", false, false)
	Settings.set_value(key, on)
	if GFX_KEYS.has(key):
		Settings.set_value("gfx_preset", "Custom", false)
		Settings.save_settings()
		_refresh_values()
	_status.text = "%s: %s" % [key.capitalize(), "On" if on else "Off"]

func _on_upscaler_selected(idx: int) -> void:
	if idx < 0 or idx >= 3:
		_refresh_values()
		return
	var val := UPSCALER_ORDER[idx]
	Settings.set_value("upscaler", val)
	_refresh_values()
	if _status != null:
		if val == "off":
			_status.text = "Upscaler: Off"
		elif val == "fsr1":
			_status.text = "Upscaler: FSR 1.0 (EASU + RCAS) — lower Resolution scale below 100% to see spatial upscaling."
		else:
			_status.text = "Upscaler: Temporal 2D (motion vectors + TAA + RCAS) — lower Resolution scale below 100% to see scaling."

func _on_render_api_selected(idx: int) -> void:
	if idx < 0 or idx >= Settings.RENDER_API_ORDER.size():
		return
	var api := Settings.RENDER_API_ORDER[idx]
	if not Settings.render_api_available(api):
		_refresh_values()
		if _status != null:
			_status.text = "%s is not available on this platform." % Settings.render_api_label(api)
		return
	Settings.set_value("render_api", api)
	_refresh_values()
	if _status != null:
		if api == Settings.current_render_api():
			_status.text = "Active rendering backend: %s." % Settings.render_api_label(api)
		else:
			_status.text = "Backend set to %s — press Restart & Apply to switch now." % Settings.render_api_label(api)

func _restart_for_render_api() -> void:
	var api := str(Settings.get_value("render_api"))
	if api == Settings.current_render_api():
		if _status != null:
			_status.text = "Already running on %s." % Settings.render_api_label(api)
		return
	if Settings.relaunch_with_render_api(api, true):
		if _status != null:
			_status.text = "Restarting with %s..." % Settings.render_api_label(api)
	else:
		if _status != null:
			_status.text = "Cannot relaunch here; close and relaunch the game to apply %s." % Settings.render_api_label(api)

func _on_slider(key: String, value: float) -> void:
	Settings.set_value(key, clampf(value, 0.0, 10.0))
	if key == "particles" or key == "res_scale":
		Settings.set_value("gfx_preset", "Custom", false)
		Settings.save_settings()
		_refresh_values()
	_update_value_label(key)

func _begin_rebind(action: String, btn: Button) -> void:
	if _rebind_action != "":
		_cancel_rebind()
	_rebind_action = action
	_rebind_btn = btn
	btn.text = "Press a key..."
	_status.text = "Press a key or mouse button for %s (Esc cancels)..." % UiTheme.action_label(action)
