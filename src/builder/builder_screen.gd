class_name BuilderScreen
extends Control
## Ship / drone / mothership builder screen. Opened by the screen manager:
##   Game.ui.open("builder", {"design": design, ...})
## Edits a working copy through BuilderModel; emits closed({saved, design}) on Apply / Cancel.

signal closed(result: Dictionary)

const MAX_UNDERSCORE_LEN := 16
const REFRESH_FRAMES := 6
const KIND_KEYS: Array[String] = ["ship", "drone", "mothership", "station"]
const KIND_LABELS: Array[String] = ["Ship", "Drone", "Mothership", "Station"]
const HELP_TEXT := "LMB place / select  ·  drag to paint  ·  RMB remove  ·  MMB / P pick  ·  R rotate ghost  ·  Shift+R rotate part  ·  M mirror  ·  X / Del remove selected  ·  Ctrl+Z / Ctrl+Y undo / redo  ·  Ctrl+S save  ·  F fit  ·  1..0 - = bind hovered part  ·  Thrust arrows + compass show 4-way coverage  ·  Esc cancel"
const TUTORIAL_HINT_TEXT := "ORIN: Check Forward / Reverse / Left / Right in STATS — an RCS quad pushes every direction, a directional thruster only pushes along its arrow. NO THRUST means you cannot move that way. Clear the validation warnings, then Apply."

var pause_world: bool = true

# --- public state ----------------------------------------------------------------------------
var model: BuilderModel = null
var canvas: BuilderCanvas = null
var palette: BuilderPalette = null
var inspector: BuilderInspector = null
var stats_panel: BuilderStatsPanel = null
var validation_panel: BuilderValidationPanel = null
var name_edit: LineEdit = null
var kind_opt: OptionButton = null
var undo_btn: Button = null
var redo_btn: Button = null
var mirror_btn: Button = null
var clear_btn: Button = null
var save_btn: Button = null
var load_btn: Button = null
var export_btn: Button = null
var import_btn: Button = null
var apply_btn: Button = null
var cancel_btn: Button = null
var test_fly_btn: Button = null

# --- internal state --------------------------------------------------------------------------
var _original: ShipDesign = null
var _economy: Object = null
var _allow_apply: bool = true
var _live: bool = false
var _title: String = ""
var _closed: bool = false
var _built: bool = false
var _last_refresh_frame: int = -1000
var _refresh_pending: bool = false
var _refresh_timer: Timer = null
var _pan_keys: Dictionary = {}
var _tool_paint: int = 0
var _paint_swatches: Array[Button] = []

var _title_label: Label = null
var _toast_label: Label = null
var _help_label: Label = null
var _tutorial_hint: PanelContainer = null
var _tooltip: PanelContainer = null
var _tooltip_label: RichTextLabel = null
var _dialog_layer: Control = null
var _dialog_box: VBoxContainer = null
var _dialog_open: bool = false
var _dialog_kind: String = ""
var _dialog_confirm_name: String = ""
var _dlg_name_edit: LineEdit = null
var _dlg_error: Label = null
var _dlg_import_text: TextEdit = null
var _dlg_export_text: TextEdit = null
var _toast_gen: int = 0
var _last_stats: Dictionary = {}
var _last_validation: Dictionary = {}

func _init() -> void:
	anchor_left = 0.0
	anchor_top = 0.0
	anchor_right = 1.0
	anchor_bottom = 1.0
	offset_left = 0.0
	offset_top = 0.0
	offset_right = 0.0
	offset_bottom = 0.0
	mouse_filter = Control.MOUSE_FILTER_STOP
	process_mode = Node.PROCESS_MODE_ALWAYS
	set_process(false)

func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT or what == NOTIFICATION_WM_WINDOW_FOCUS_OUT:
		_pan_keys.clear()
		set_process(false)

# --- setup -----------------------------------------------------------------------------------

func setup(args: Dictionary) -> void:
	var src_v: Variant = args.get("design", null)
	var src: ShipDesign = null
	if src_v is ShipDesign:
		src = src_v as ShipDesign
	if src == null:
		src = ShipDesign.new()
		src.name = "Untitled"
	_original = src
	var eco_v: Variant = args.get("economy", null)
	_economy = eco_v if (eco_v != null and eco_v is Object) else null
	var aa_v: Variant = args.get("allow_apply", true)
	_allow_apply = aa_v is bool and bool(aa_v)
	var lv_v: Variant = args.get("live", false)
	_live = lv_v is bool and bool(lv_v)
	_title = str(args.get("title", ""))
	model = BuilderModel.new(_original)
	_build_ui()
	_wire_model()
	_sync_controls_from_model()
	_sync_tutorial_hint()
	refresh_now()
	if _title_label != null:
		_title_label.text = _title.to_upper() if _title != "" else "SHIPWRIGHT"
	if name_edit != null:
		name_edit.tooltip_text = ""
	call_deferred("_post_setup")

func _ready() -> void:
	_ensure_cursor_visible()

func _ensure_cursor_visible() -> void:
	# The flight HUD hides the OS cursor in PILOT mode; the builder needs a usable pointer.
	if DisplayServer.get_name() != "headless" and Input.get_mouse_mode() != Input.MOUSE_MODE_VISIBLE:
		Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)

func _post_setup() -> void:
	_ensure_cursor_visible()
	if canvas != null and canvas.size.x > 20.0 and canvas.size.y > 20.0:
		canvas.fit()
		canvas.grab_focus()

func get_model() -> BuilderModel:
	return model

func _build_ui() -> void:
	if _built:
		return
	_built = true
	theme = BuilderTheme.make_theme()
	var bg := ColorRect.new()
	bg.name = "Backdrop"
	bg.color = Color(0.012, 0.018, 0.032, 0.975)
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(bg)
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var margin := MarginContainer.new()
	margin.name = "ScreenMargin"
	margin.add_theme_constant_override("margin_left", 14)
	margin.add_theme_constant_override("margin_right", 14)
	margin.add_theme_constant_override("margin_top", 12)
	margin.add_theme_constant_override("margin_bottom", 10)
	add_child(margin)
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var root := VBoxContainer.new()
	root.name = "RootLayout"
	root.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root.add_theme_constant_override("separation", 8)
	margin.add_child(root)

	root.add_child(_build_top_bar())
	_tutorial_hint = _build_tutorial_hint()
	root.add_child(_tutorial_hint)

	var body := HBoxContainer.new()
	body.name = "Body"
	body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body.add_theme_constant_override("separation", 10)
	root.add_child(body)

	palette = BuilderPalette.new()
	palette.name = "Palette"
	palette.set_economy(_economy)
	body.add_child(palette)

	var canvas_host := PanelContainer.new()
	canvas_host.name = "CanvasHost"
	canvas_host.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	canvas_host.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var host_sb := BuilderTheme.panel_box(Color(0.02, 0.03, 0.05, 0.98), Color(0.18, 0.3, 0.36, 0.95), 6, 2)
	canvas_host.add_theme_stylebox_override("panel", host_sb)
	body.add_child(canvas_host)
	canvas = BuilderCanvas.new()
	canvas.name = "BuilderCanvas"
	canvas.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	canvas.size_flags_vertical = Control.SIZE_EXPAND_FILL
	canvas_host.add_child(canvas)

	var right := VBoxContainer.new()
	right.name = "RightColumn"
	right.custom_minimum_size.x = 430
	right.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right.add_theme_constant_override("separation", 8)
	body.add_child(right)
	stats_panel = BuilderStatsPanel.new()
	right.add_child(stats_panel)
	validation_panel = BuilderValidationPanel.new()
	right.add_child(validation_panel)
	inspector = BuilderInspector.new()
	right.add_child(inspector)

	root.add_child(_build_help_bar())

	# Part tooltip (floats above everything, never under the cursor).
	_tooltip = PanelContainer.new()
	_tooltip.name = "PartTooltip"
	_tooltip.add_theme_stylebox_override("panel", BuilderTheme.panel_box(Color(0.03, 0.046, 0.07, 0.985), Color(0.22, 0.5, 0.5, 0.9), 6, 12))
	_tooltip.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_tooltip.z_index = 300
	_tooltip.visible = false
	add_child(_tooltip)
	_tooltip_label = RichTextLabel.new()
	_tooltip_label.bbcode_enabled = true
	_tooltip_label.fit_content = true
	_tooltip_label.scroll_active = false
	_tooltip_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_tooltip_label.custom_minimum_size.x = 340
	_tooltip_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_tooltip.add_child(_tooltip_label)

	# Modal dialog layer.
	_dialog_layer = Control.new()
	_dialog_layer.name = "DialogLayer"
	_dialog_layer.visible = false
	_dialog_layer.mouse_filter = Control.MOUSE_FILTER_STOP
	_dialog_layer.z_index = 200
	add_child(_dialog_layer)
	_dialog_layer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var dim := ColorRect.new()
	dim.color = Color(0.005, 0.01, 0.02, 0.72)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	_dialog_layer.add_child(dim)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var center := CenterContainer.new()
	center.name = "DialogCenter"
	_dialog_layer.add_child(center)
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var panel := PanelContainer.new()
	panel.name = "DialogPanel"
	panel.add_theme_stylebox_override("panel", BuilderTheme.panel_box(Color(0.055, 0.075, 0.108, 0.99), Color(0.25, 0.55, 0.55, 0.95), 8, 18))
	panel.custom_minimum_size.x = 660
	center.add_child(panel)
	_dialog_box = VBoxContainer.new()
	_dialog_box.name = "DialogBox"
	_dialog_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_dialog_box.add_theme_constant_override("separation", 10)
	panel.add_child(_dialog_box)

	# Timer for the throttled stats/validation refresh (single-shot, restarted as needed).
	_refresh_timer = Timer.new()
	_refresh_timer.name = "RefreshTimer"
	_refresh_timer.one_shot = true
	_refresh_timer.wait_time = 0.1
	add_child(_refresh_timer)
	_refresh_timer.timeout.connect(_on_refresh_timer)

func _mk_button(text: String, node_name: String, min_w: float = 0.0) -> Button:
	var b := Button.new()
	b.name = node_name
	b.text = text
	b.focus_mode = Control.FOCUS_NONE
	b.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	if min_w > 0.0:
		b.custom_minimum_size.x = min_w
	return b

func _divider() -> ColorRect:
	var d := ColorRect.new()
	d.color = Color(0.17, 0.25, 0.33, 0.8)
	d.custom_minimum_size = Vector2(1, 26)
	d.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	return d

func _build_top_bar() -> PanelContainer:
	var bar := PanelContainer.new()
	bar.name = "TopBar"
	bar.custom_minimum_size.y = 52
	bar.add_theme_stylebox_override("panel", BuilderTheme.panel_box(BuilderTheme.BG_PANEL, BuilderTheme.BORDER, 6, 8))
	var row := HBoxContainer.new()
	row.name = "TopBarRow"
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_theme_constant_override("separation", 6)
	bar.add_child(row)

	_title_label = Label.new()
	_title_label.name = "ScreenTitle"
	_title_label.text = "SHIPWRIGHT"
	_title_label.custom_minimum_size.x = 104
	_title_label.clip_text = true
	_title_label.add_theme_color_override("font_color", BuilderTheme.ACCENT)
	_title_label.add_theme_font_size_override("font_size", 14)
	row.add_child(_title_label)
	row.add_child(_divider())

	name_edit = LineEdit.new()
	name_edit.name = "NameEdit"
	name_edit.placeholder_text = "Design name"
	name_edit.max_length = BuilderModel.MAX_NAME_LEN
	name_edit.custom_minimum_size.x = 210
	name_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name_edit.size_flags_stretch_ratio = 0.7
	name_edit.text_changed.connect(_on_name_changed)
	name_edit.focus_exited.connect(_on_name_focus_exited)
	name_edit.text_submitted.connect(_on_name_submitted)
	row.add_child(name_edit)

	kind_opt = OptionButton.new()
	kind_opt.name = "KindOption"
	kind_opt.focus_mode = Control.FOCUS_NONE
	kind_opt.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	kind_opt.custom_minimum_size.x = 128
	for i in KIND_LABELS.size():
		kind_opt.add_item(KIND_LABELS[i], i)
	kind_opt.item_selected.connect(_on_kind_selected)
	row.add_child(kind_opt)
	row.add_child(_divider())

	undo_btn = _mk_button("Undo", "UndoButton", 62)
	undo_btn.pressed.connect(_do_undo)
	row.add_child(undo_btn)
	redo_btn = _mk_button("Redo", "RedoButton", 62)
	redo_btn.pressed.connect(_do_redo)
	row.add_child(redo_btn)

	mirror_btn = _mk_button("Mirror", "MirrorButton", 76)
	mirror_btn.toggle_mode = true
	BuilderTheme.style_toggle_button(mirror_btn, BuilderTheme.AMBER)
	mirror_btn.toggled.connect(_on_mirror_button_toggled)
	row.add_child(mirror_btn)
	row.add_child(_divider())

	var paint_row := HBoxContainer.new()
	paint_row.name = "ToolPaintRow"
	paint_row.add_theme_constant_override("separation", 4)
	row.add_child(paint_row)
	for i in BuilderTheme.PAINT_COUNT:
		var sw := Button.new()
		sw.name = "ToolPaint_%d" % i
		sw.focus_mode = Control.FOCUS_NONE
		sw.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		BuilderTheme.style_swatch_button(sw, BuilderTheme.swatch_color(i), i == _tool_paint, 22)
		sw.pressed.connect(_on_tool_paint_pressed.bind(i))
		paint_row.add_child(sw)
		_paint_swatches.append(sw)
	row.add_child(_divider())

	clear_btn = _mk_button("Clear", "ClearButton", 60)
	clear_btn.pressed.connect(_on_clear_pressed)
	row.add_child(clear_btn)
	row.add_child(_divider())

	save_btn = _mk_button("Save BP", "SaveBlueprintButton", 76)
	save_btn.pressed.connect(open_save_dialog)
	row.add_child(save_btn)
	load_btn = _mk_button("Load BP", "LoadBlueprintButton", 76)
	load_btn.pressed.connect(open_load_dialog)
	row.add_child(load_btn)
	export_btn = _mk_button("Export", "ExportButton", 68)
	export_btn.pressed.connect(open_export_dialog)
	row.add_child(export_btn)
	import_btn = _mk_button("Import", "ImportButton", 68)
	import_btn.pressed.connect(open_import_dialog)
	row.add_child(import_btn)
	row.add_child(_divider())

	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	spacer.size_flags_stretch_ratio = 0.2
	row.add_child(spacer)

	test_fly_btn = _mk_button("Test fly", "TestFlyButton", 84)
	BuilderTheme.style_accent_button(test_fly_btn)
	test_fly_btn.pressed.connect(func() -> void: apply(true))
	row.add_child(test_fly_btn)

	apply_btn = _mk_button("Apply", "ApplyButton", 84)
	apply_btn.custom_minimum_size.y = 34
	BuilderTheme.style_accent_button(apply_btn)
	apply_btn.pressed.connect(func() -> void: apply(false))
	row.add_child(apply_btn)

	cancel_btn = _mk_button("Cancel", "CancelButton", 78)
	cancel_btn.custom_minimum_size.y = 34
	cancel_btn.pressed.connect(cancel)
	row.add_child(cancel_btn)
	return bar

func _build_tutorial_hint() -> PanelContainer:
	var panel := PanelContainer.new()
	panel.name = "BuilderTutorialHint"
	panel.visible = false
	panel.add_theme_stylebox_override("panel", BuilderTheme.box(Color(0.16, 0.115, 0.045, 0.96), Color(BuilderTheme.AMBER, 0.72), 1, 5, 10, 6))
	var row := HBoxContainer.new()
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_theme_constant_override("separation", 8)
	panel.add_child(row)
	var marker := Label.new()
	marker.text = "SHIPWRIGHT"
	marker.add_theme_color_override("font_color", BuilderTheme.AMBER)
	marker.add_theme_font_size_override("font_size", 11)
	row.add_child(marker)
	var lbl := Label.new()
	lbl.name = "BuilderTutorialHintLabel"
	lbl.text = TUTORIAL_HINT_TEXT
	lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	lbl.add_theme_color_override("font_color", BuilderTheme.TEXT)
	lbl.add_theme_font_size_override("font_size", 12)
	row.add_child(lbl)
	return panel

func _tutorial_is_active() -> bool:
	if not Game.has_meta("tutorial"):
		return false
	var tv: Variant = Game.get_meta("tutorial")
	return tv is TutorialGuide and is_instance_valid(tv) and (tv as TutorialGuide).tutorial_active()

func _sync_tutorial_hint() -> void:
	if _tutorial_hint != null:
		_tutorial_hint.visible = _tutorial_is_active()

func _build_help_bar() -> PanelContainer:
	var bar := PanelContainer.new()
	bar.name = "HelpBar"
	bar.custom_minimum_size.y = 28
	bar.add_theme_stylebox_override("panel", BuilderTheme.panel_box(Color(0.045, 0.063, 0.094, 0.92), BuilderTheme.BORDER, 6, 6))
	var row := HBoxContainer.new()
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_theme_constant_override("separation", 12)
	bar.add_child(row)
	_help_label = Label.new()
	_help_label.name = "HelpLine"
	_help_label.text = HELP_TEXT
	_help_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_help_label.clip_text = true
	_help_label.add_theme_color_override("font_color", BuilderTheme.TEXT_DIM)
	_help_label.add_theme_font_size_override("font_size", 12)
	row.add_child(_help_label)
	_toast_label = Label.new()
	_toast_label.name = "ToastLabel"
	_toast_label.text = ""
	_toast_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_toast_label.add_theme_font_size_override("font_size", 12)
	row.add_child(_toast_label)
	return bar

func _wire_model() -> void:
	canvas.set_model(model)
	canvas.selection_changed.connect(_on_selection_changed)
	canvas.pick_requested.connect(_on_pick_requested)
	canvas.active_changed.connect(_on_canvas_active_changed)
	palette.part_selected.connect(_on_palette_part_selected)
	palette.part_hovered.connect(_on_palette_part_hovered)
	palette.part_unhovered.connect(_on_palette_part_unhovered)
	validation_panel.entry_clicked.connect(_on_validation_entry_clicked)
	inspector.setup(model)
	model.changed.connect(_on_model_changed)

func _on_model_changed() -> void:
	if _closed:
		return
	_sync_controls_from_model()
	_schedule_refresh()

# --- sync / throttled refresh ----------------------------------------------------------------

func _sync_controls_from_model() -> void:
	if model == null:
		return
	if name_edit != null and not name_edit.has_focus() and name_edit.text != model.design.name:
		name_edit.text = model.design.name
	if kind_opt != null:
		var ki := KIND_KEYS.find(model.design.kind)
		if ki >= 0 and kind_opt.selected != ki:
			kind_opt.select(ki)
	if mirror_btn != null and mirror_btn.button_pressed != model.mirror_enabled:
		mirror_btn.set_pressed_no_signal(model.mirror_enabled)
	if undo_btn != null:
		undo_btn.disabled = not model.can_undo()
	if redo_btn != null:
		redo_btn.disabled = not model.can_redo()

func _schedule_refresh() -> void:
	var now_f := int(Engine.get_physics_frames())
	var elapsed := now_f - _last_refresh_frame
	if elapsed >= REFRESH_FRAMES:
		refresh_now()
	elif not _refresh_pending:
		_refresh_pending = true
		var wait_frames := REFRESH_FRAMES - elapsed
		if _refresh_timer != null and _refresh_timer.is_inside_tree():
			_refresh_timer.start(maxf(0.01, float(wait_frames) / 60.0))

func _on_refresh_timer() -> void:
	_refresh_pending = false
	if _closed:
		return
	refresh_now()

## Recomputes stats, validation, affordability and repaints the panels immediately.
func refresh_now() -> void:
	if model == null or stats_panel == null:
		return
	_refresh_pending = false
	_last_refresh_frame = int(Engine.get_physics_frames())
	var ev := _evaluate()
	var s: Dictionary = ev["stats"]
	var v: Dictionary = ev["validation"]
	var aff_state := int(ev["afford_state"])
	_last_stats = s
	_last_validation = v
	stats_panel.update_stats(s, aff_state)
	if _economy != null:
		stats_panel.set_afford_state(aff_state, str(ev["afford_detail"]))
	validation_panel.update_validation(v)
	canvas.set_error_items(v.get("items", []))
	_update_apply_state(v, aff_state)

func _update_apply_state(v: Dictionary, aff_state: int) -> void:
	var can_apply := bool(v.get("ok", false)) and aff_state != 0
	if apply_btn != null:
		apply_btn.visible = _allow_apply
		apply_btn.disabled = not can_apply
	if test_fly_btn != null:
		test_fly_btn.visible = _allow_apply and _live
		test_fly_btn.disabled = not can_apply

func _evaluate() -> Dictionary:
	var diff := model.cost_diff()
	var s := model.stats_now()
	var v := _validation_full()
	var aff := _afford_state(diff)
	return {"stats": s, "validation": v, "afford_state": aff[0], "afford_detail": aff[1], "diff": diff}

## Validation = ShipDesign.validate() plus builder checks (locked parts when an economy is attached).
func _validation_full() -> Dictionary:
	var v: Dictionary = model.validate()
	var errors: Array = (v.get("errors", []) as Array).duplicate()
	var warnings: Array = (v.get("warnings", []) as Array).duplicate()
	var items: Array = (v.get("items", []) as Array).duplicate(true)
	if _economy != null and _economy.has_method("available"):
		var checked: Dictionary = {}
		var orig_parts: Dictionary = model.original.parts
		for uid_v: Variant in model.design.parts:
			var uid := int(uid_v)
			var p: Dictionary = model.design.parts[uid_v]
			var def_id := str(p.get("def", ""))
			var was_same := false
			if orig_parts.has(uid):
				var op: Dictionary = orig_parts[uid]
				was_same = str(op.get("def", "")) == def_id
			if was_same or checked.has(def_id):
				continue
			checked[def_id] = true
			var ok_av := BuilderModel.as_bool(_economy.call("available", def_id))
			if ok_av:
				continue
			var pname := str(DB.parts.get(def_id, {}).get("name", def_id))
			var reason := "not unlocked yet"
			if _economy.has_method("unavailable_reason"):
				var rv: Variant = _economy.call("unavailable_reason", def_id)
				if rv != null and str(rv) != "":
					reason = str(rv)
			var txt := "%s is locked: %s" % [pname, reason]
			errors.append(txt)
			items.append({"text": txt, "severity": "error", "cell": p.get("cell", Vector2i.ZERO), "uid": uid})
	# Onboarding rule: the Guild loaner must keep a Warp Drive until Lio's signal jump, otherwise
	# the tutorial's warp lesson would become impossible to finish.
	if Game.has_meta("tutorial"):
		var tv: Variant = Game.get_meta("tutorial")
		if tv is TutorialGuide and is_instance_valid(tv) and (tv as TutorialGuide).tutorial_active():
			var has_warp := false
			for uid_v2: Variant in model.design.parts:
				var p2: Dictionary = model.design.parts[uid_v2]
				var def2: Dictionary = DB.parts.get(str(p2.get("def", "")), {})
				if int(def2.get("warp_range", 0)) > 0:
					has_warp = true
					break
			if not has_warp:
				var wtxt := "Guild loaner rule: keep a Warp Drive fitted until after the signal jump."
				errors.append(wtxt)
				items.append({"text": wtxt, "severity": "error", "cell": Vector2i.ZERO, "uid": 0})
	v["errors"] = errors
	v["warnings"] = warnings
	v["items"] = items
	v["ok"] = errors.is_empty()
	return v

func _afford_state(diff: Dictionary) -> Array:
	if _economy == null:
		return [-1, ""]
	var pos: Dictionary = {}
	for k_v: Variant in diff:
		if int(diff[k_v]) > 0:
			pos[str(k_v)] = int(diff[k_v])
	if pos.is_empty():
		return [1, "No charge for these changes"]
	var can := true
	if _economy.has_method("can_afford"):
		can = BuilderModel.as_bool(_economy.call("can_afford", pos))
	if can:
		return [1, "You can afford these changes"]
	return [0, "Cannot afford: need %s" % BuilderTheme.format_cost(pos)]

# --- actions: apply / cancel -----------------------------------------------------------------

func apply(test_fly: bool = false) -> bool:
	if _closed or not _allow_apply or _dialog_open:
		return false
	var ev := _evaluate()
	refresh_now()
	var v: Dictionary = ev["validation"]
	if not bool(v.get("ok", false)):
		var first_err := "unknown error"
		if not (v.get("errors", []) as Array).is_empty():
			first_err = str((v.get("errors", []) as Array)[0])
		_toast("Fix validation errors first: " + first_err, "error")
		return false
	if _economy != null:
		var diff: Dictionary = ev["diff"]
		var pos: Dictionary = {}
		var neg: Dictionary = {}
		for k_v: Variant in diff:
			var d := int(diff[k_v])
			if d > 0:
				pos[str(k_v)] = d
			elif d < 0:
				neg[str(k_v)] = -d
		if not pos.is_empty():
			var can := true
			if _economy.has_method("can_afford"):
				can = BuilderModel.as_bool(_economy.call("can_afford", pos))
			if not can:
				_toast("Cannot afford: %s" % BuilderTheme.format_cost(pos), "error")
				return false
			if _economy.has_method("spend"):
				_economy.call("spend", pos)
		if not neg.is_empty() and _economy.has_method("refund"):
			_economy.call("refund", neg)
	_closed = true
	var result := {"saved": true, "design": model.design}
	if test_fly:
		result["test_fly"] = true
	closed.emit(result)
	return true

func cancel() -> void:
	if _closed:
		return
	if _dialog_open:
		_close_dialog()
	_closed = true
	_pan_keys.clear()
	set_process(false)
	closed.emit({"saved": false, "design": _original})

# --- toolbar callbacks -----------------------------------------------------------------------

func _on_name_changed(text: String) -> void:
	if model == null:
		return
	model.set_name(text)

func _on_name_focus_exited() -> void:
	if model != null and name_edit != null and name_edit.text != model.design.name:
		name_edit.text = model.design.name

func _on_name_submitted(_text: String) -> void:
	if name_edit != null:
		name_edit.release_focus()
		if canvas != null:
			canvas.grab_focus()

func _on_kind_selected(idx: int) -> void:
	if model == null or idx < 0 or idx >= KIND_KEYS.size():
		return
	model.set_kind(KIND_KEYS[idx])

func _do_undo() -> void:
	if model != null and model.undo():
		_hide_tooltip()

func _do_redo() -> void:
	if model != null and model.redo():
		_hide_tooltip()

func _toggle_mirror() -> void:
	if model == null:
		return
	model.mirror_x(not model.mirror_enabled)

func _on_mirror_button_toggled(on: bool) -> void:
	if model == null:
		return
	model.mirror_x(on)

func _on_tool_paint_pressed(idx: int) -> void:
	_tool_paint = clampi(idx, 0, BuilderTheme.PAINT_COUNT - 1)
	if canvas != null:
		canvas.active_paint = _tool_paint
	if model != null and canvas != null and canvas.selected_uid != 0 and model.design.parts.has(canvas.selected_uid):
		model.set_paint(canvas.selected_uid, _tool_paint)
	_sync_tool_paint_swatches()

func _sync_tool_paint_swatches() -> void:
	for i in _paint_swatches.size():
		BuilderTheme.style_swatch_button(_paint_swatches[i], BuilderTheme.swatch_color(i), i == _tool_paint, 22)

func _on_clear_pressed() -> void:
	if model == null:
		return
	if model.clear():
		_toast("Cleared the design — Ctrl+Z to undo", "info")

# --- canvas / palette callbacks --------------------------------------------------------------

func _on_selection_changed(uid: int) -> void:
	if inspector != null:
		inspector.show_part(uid)
	if uid != 0 and model != null and model.design.parts.has(uid):
		var p: Dictionary = model.design.parts[uid]
		_tool_paint = clampi(int(p.get("paint", 0)), 0, BuilderTheme.PAINT_COUNT - 1)
		if canvas != null:
			canvas.active_paint = _tool_paint
		_sync_tool_paint_swatches()

func _on_pick_requested(info: Dictionary) -> void:
	if info.is_empty():
		return
	palette.set_active(str(info.get("def", "")))
	_tool_paint = clampi(int(info.get("paint", 0)), 0, BuilderTheme.PAINT_COUNT - 1)
	_sync_tool_paint_swatches()

func _on_canvas_active_changed(def_id: String, _rot: int, paint: int) -> void:
	if palette != null:
		palette.set_active(def_id)
	_tool_paint = clampi(paint, 0, BuilderTheme.PAINT_COUNT - 1)
	_sync_tool_paint_swatches()

func _on_palette_part_selected(def_id: String) -> void:
	if model == null or canvas == null:
		return
	if def_id == "":
		canvas.clear_active()
		palette.set_active("")
	else:
		var rot := canvas.ghost_rot
		canvas.set_active_part(def_id, rot, _tool_paint)
		palette.set_active(def_id)
	canvas.grab_focus()

func _on_palette_part_hovered(def_id: String) -> void:
	_show_tooltip_for_part(def_id)

func _on_palette_part_unhovered() -> void:
	_hide_tooltip()

func _on_validation_entry_clicked(cell: Vector2i) -> void:
	if canvas == null:
		return
	canvas.center_on_cell(cell)
	_hide_tooltip()

# --- tooltip ---------------------------------------------------------------------------------

func _mouse_local() -> Vector2:
	return get_global_mouse_position() - global_position

func _show_tooltip_for_part(def_id: String) -> void:
	if _tooltip == null or _dialog_open:
		return
	var def: Dictionary = DB.parts.get(def_id, {})
	if def.is_empty():
		return
	_tooltip_label.text = BuilderTheme.part_tooltip_bbcode(def_id, def)
	_tooltip.visible = true
	_tooltip.reset_size()
	call_deferred("_position_tooltip")

func _position_tooltip() -> void:
	if _tooltip == null or not _tooltip.visible:
		return
	var ts := _tooltip.get_combined_minimum_size()
	if ts.x < 10.0 or ts.y < 10.0:
		ts = _tooltip.size
	_tooltip.size = ts
	var mp := _mouse_local()
	var margin := 8.0
	var x := mp.x + 22.0
	if x + ts.x > size.x - margin:
		x = mp.x - ts.x - 18.0
	var y := mp.y + 18.0
	if y + ts.y > size.y - margin:
		y = size.y - margin - ts.y
	x = clampf(x, margin, maxf(margin, size.x - margin - ts.x))
	y = clampf(y, margin, maxf(margin, size.y - margin - ts.y))
	_tooltip.position = Vector2(x, y)

func _hide_tooltip() -> void:
	if _tooltip != null:
		_tooltip.visible = false

# --- toast -----------------------------------------------------------------------------------

func _toast(text: String, kind: String = "info") -> void:
	if _toast_label == null:
		return
	_toast_gen += 1
	var gen := _toast_gen
	_toast_label.text = text
	var col := BuilderTheme.TEXT_DIM
	match kind:
		"ok":
			col = BuilderTheme.GREEN
		"error":
			col = BuilderTheme.RED
		"warn":
			col = BuilderTheme.AMBER
		"info":
			col = BuilderTheme.ACCENT
	_toast_label.add_theme_color_override("font_color", col)
	_expire_toast(gen)

func _expire_toast(gen: int) -> void:
	if not is_inside_tree():
		return
	var timer := get_tree().create_timer(3.5, true, false, true)
	timer.timeout.connect(func() -> void:
		if gen == _toast_gen and _toast_label != null:
			_toast_label.text = ""
	)

# --- input -----------------------------------------------------------------------------------

func _typing() -> bool:
	var fo := get_viewport().gui_get_focus_owner()
	return fo is LineEdit or fo is TextEdit

func _input(event: InputEvent) -> void:
	if _closed:
		return
	if not (event is InputEventKey):
		return
	var k := event as InputEventKey
	var code := k.physical_keycode if k.physical_keycode != 0 else k.keycode
	if k.pressed and (k.keycode == KEY_ESCAPE or code == KEY_ESCAPE):
		if _dialog_open:
			_close_dialog()
			get_viewport().set_input_as_handled()
			return
		if _typing():
			return
		cancel()
		get_viewport().set_input_as_handled()
		return
	if _dialog_open:
		return
	if k.echo:
		return
	if _typing():
		return
	if k.ctrl_pressed or k.meta_pressed:
		if k.pressed:
			if code == KEY_Z and k.shift_pressed:
				_do_redo()
				get_viewport().set_input_as_handled()
			elif code == KEY_Z:
				_do_undo()
				get_viewport().set_input_as_handled()
			elif code == KEY_Y:
				_do_redo()
				get_viewport().set_input_as_handled()
			elif code == KEY_S:
				open_save_dialog()
				get_viewport().set_input_as_handled()
		return
	if code == KEY_LEFT or code == KEY_RIGHT or code == KEY_UP or code == KEY_DOWN:
		if k.pressed:
			_pan_keys[code] = true
		else:
			_pan_keys.erase(code)
		set_process(not _pan_keys.is_empty())
		return
	if not k.pressed:
		return
	match code:
		KEY_R:
			if k.shift_pressed:
				if canvas != null and not canvas.rotate_hovered():
					_toast("Hover a part and press Shift+R to rotate it", "info")
			elif canvas != null:
				canvas.rotate_ghost()
		KEY_M:
			_toggle_mirror()
		KEY_P:
			if canvas != null:
				canvas.pick_hovered()
		KEY_X, KEY_DELETE:
			_remove_selected()
		KEY_F:
			if canvas != null:
				canvas.fit()
		_:
			_try_bind_key(code)

func _remove_selected() -> void:
	if canvas == null or model == null:
		return
	if canvas.selected_uid == 0:
		_toast("Select a part first (X / Delete removes the selected part)", "info")
		return
	canvas.remove_selected()

func _try_bind_key(code: int) -> void:
	if canvas == null or model == null:
		return
	var uid := canvas.get_hover_uid()
	if uid == 0:
		return
	var target_action := ""
	for i in C.BIND_SLOTS:
		var action := "part_%d" % (i + 1)
		var spec: Dictionary = Keys.spec(action)
		if spec.has("key") and int(spec["key"]) == code:
			target_action = action
			break
	if target_action == "":
		return
	var p: Dictionary = model.design.parts[uid]
	var cur := str(p.get("key", ""))
	var new_key := "" if cur == target_action else target_action
	if model.set_key(uid, new_key):
		if new_key == "":
			_toast("Unbound hovered part from [%s]" % Keys.label(target_action), "info")
		else:
			_toast("Bound hovered part to [%s]" % Keys.label(target_action), "ok")

func _process(delta: float) -> void:
	if _pan_keys.is_empty() or _closed or canvas == null:
		set_process(false)
		return
	var dir := Vector2.ZERO
	if _pan_keys.has(KEY_LEFT):
		dir.x -= 1.0
	if _pan_keys.has(KEY_RIGHT):
		dir.x += 1.0
	if _pan_keys.has(KEY_UP):
		dir.y -= 1.0
	if _pan_keys.has(KEY_DOWN):
		dir.y += 1.0
	if dir != Vector2.ZERO:
		canvas.pan_screen(dir.normalized() * 650.0 * delta)

# --- dialogs ---------------------------------------------------------------------------------

func is_dialog_open() -> bool:
	return _dialog_open

func dialog_kind() -> String:
	return _dialog_kind

func close_dialog() -> void:
	_close_dialog()

func _open_dialog_layer(kind: String) -> VBoxContainer:
	_dialog_open = true
	_dialog_kind = kind
	_hide_tooltip()
	for c: Node in _dialog_box.get_children():
		_dialog_box.remove_child(c)
		c.queue_free()
	_dlg_name_edit = null
	_dlg_error = null
	_dlg_import_text = null
	_dlg_export_text = null
	_dialog_layer.visible = true
	return _dialog_box

func _close_dialog() -> void:
	if _dialog_layer == null:
		return
	_dialog_open = false
	_dialog_kind = ""
	_dialog_confirm_name = ""
	_dialog_layer.visible = false
	for c: Node in _dialog_box.get_children():
		_dialog_box.remove_child(c)
		c.queue_free()
	_dlg_name_edit = null
	_dlg_error = null
	_dlg_import_text = null
	_dlg_export_text = null
	if canvas != null and is_inside_tree():
		canvas.grab_focus()

func _dialog_title(box: VBoxContainer, text: String) -> void:
	var l := Label.new()
	l.name = "DialogTitle"
	l.text = text
	l.add_theme_color_override("font_color", Color(1, 1, 1))
	l.add_theme_font_size_override("font_size", 20)
	box.add_child(l)

func _dialog_text(box: VBoxContainer, text: String, col: Color = BuilderTheme.TEXT_DIM, size_px: int = 13) -> Label:
	var l := Label.new()
	l.text = text
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.add_theme_color_override("font_color", col)
	l.add_theme_font_size_override("font_size", size_px)
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_child(l)
	return l

func _dialog_buttons(box: VBoxContainer) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.name = "DialogButtons"
	row.alignment = BoxContainer.ALIGNMENT_END
	row.add_theme_constant_override("separation", 8)
	box.add_child(row)
	return row

func _dialog_button(text: String, node_name: String, primary: bool = false) -> Button:
	var b := _mk_button(text, node_name, 96)
	if primary:
		BuilderTheme.style_accent_button(b)
	return b

func _dialog_button_spacer(row: HBoxContainer) -> void:
	var sp := Control.new()
	sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(sp)

# Save dialog ---------------------------------------------------------------------------------

func open_save_dialog() -> void:
	if _closed:
		return
	_dialog_confirm_name = ""
	var box := _open_dialog_layer("save")
	_dialog_title(box, "Save blueprint")
	_dialog_text(box, "Blueprints are stored locally as JSON files and can be loaded from any shipyard.")
	_dlg_name_edit = LineEdit.new()
	_dlg_name_edit.name = "SaveNameEdit"
	_dlg_name_edit.text = model.design.name
	_dlg_name_edit.max_length = Blueprints.MAX_NAME_LEN
	_dlg_name_edit.placeholder_text = "Blueprint name"
	_dlg_name_edit.select_all_on_focus = true
	_dlg_name_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_dlg_name_edit.text_submitted.connect(_on_save_name_submitted)
	box.add_child(_dlg_name_edit)
	_dlg_error = Label.new()
	_dlg_error.name = "DialogError"
	_dlg_error.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_dlg_error.add_theme_color_override("font_color", BuilderTheme.RED)
	_dlg_error.add_theme_font_size_override("font_size", 13)
	_dlg_error.visible = false
	box.add_child(_dlg_error)
	var row := _dialog_buttons(box)
	var cancel_b := _dialog_button("Cancel", "DialogCancelButton")
	cancel_b.pressed.connect(_close_dialog)
	row.add_child(cancel_b)
	var save_b := _dialog_button("Save", "DialogSaveButton", true)
	save_b.pressed.connect(_on_save_pressed)
	row.add_child(save_b)
	call_deferred("_focus_dialog_edit", _dlg_name_edit)

func _focus_dialog_edit(edit: Control) -> void:
	if edit != null and is_instance_valid(edit) and edit.is_inside_tree():
		edit.grab_focus()
		if edit is LineEdit:
			(edit as LineEdit).select_all()

func _on_save_name_submitted(_text: String) -> void:
	_on_save_pressed()

func _on_save_pressed() -> void:
	if _dlg_name_edit == null:
		return
	var nm := _dlg_name_edit.text.strip_edges()
	if nm.is_empty():
		if _dlg_error != null:
			_dlg_error.text = "Enter a name for the blueprint."
			_dlg_error.visible = true
		return
	if Blueprints.exists(nm) and _blueprint_differs(nm):
		_show_overwrite_confirm(nm)
		return
	_do_save_blueprint(nm)

func _blueprint_differs(nm: String) -> bool:
	var existing: ShipDesign = Blueprints.load_blueprint(nm)
	if existing == null:
		return false
	var a := existing.to_dict()
	var b := model.design.to_dict()
	a.erase("name")
	b.erase("name")
	a.erase("saved_at")
	b.erase("saved_at")
	return a != b

func _show_overwrite_confirm(nm: String) -> void:
	_dialog_confirm_name = nm
	var box := _open_dialog_layer("save_confirm")
	_dialog_title(box, "Overwrite blueprint?")
	_dialog_text(box, "A different blueprint named “%s” is already saved. Overwriting replaces it permanently." % nm, BuilderTheme.AMBER, 14)
	var row := _dialog_buttons(box)
	var cancel_b := _dialog_button("Cancel", "DialogCancelButton")
	cancel_b.pressed.connect(_close_dialog)
	row.add_child(cancel_b)
	var over_b := _dialog_button("Overwrite", "DialogOverwriteButton", true)
	BuilderTheme.style_toggle_button(over_b, BuilderTheme.AMBER)
	over_b.pressed.connect(func() -> void: _do_save_blueprint(nm))
	row.add_child(over_b)

## Saves the working design under blueprint_name (no overwrite prompt; the dialog asks first).
func save_blueprint_as(blueprint_name: String) -> bool:
	var nm := blueprint_name.strip_edges()
	if nm.is_empty() or nm.length() > Blueprints.MAX_NAME_LEN:
		return false
	var d: ShipDesign = model.design.clone()
	d.name = nm
	var ok := Blueprints.save(d)
	if ok:
		_toast("Saved blueprint “%s”" % nm, "ok")
	else:
		_toast("Could not save blueprint “%s”" % nm, "error")
	return ok

func _do_save_blueprint(nm: String) -> void:
	var ok := save_blueprint_as(nm)
	if ok:
		_close_dialog()
	elif _dlg_error != null and is_instance_valid(_dlg_error):
		_dlg_error.text = "Could not write the blueprint file."
		_dlg_error.visible = true

# Load dialog ---------------------------------------------------------------------------------

func open_load_dialog() -> void:
	if _closed:
		return
	var box := _open_dialog_layer("load")
	_dialog_title(box, "Load blueprint")
	_dialog_text(box, "Loading replaces the design you are editing. You can undo it with Ctrl+Z.")
	var scroll := ScrollContainer.new()
	scroll.name = "LoadScroll"
	scroll.custom_minimum_size = Vector2(0, 430)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	box.add_child(scroll)
	var list := VBoxContainer.new()
	list.name = "LoadList"
	list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	list.add_theme_constant_override("separation", 6)
	scroll.add_child(list)
	# Saved blueprints.
	_section_label(list, "SAVED BLUEPRINTS")
	var saved: Array[Dictionary] = Blueprints.list()
	if saved.is_empty():
		_dialog_text(list, "No saved blueprints yet. Use “Save BP” to store the current design.", BuilderTheme.TEXT_FAINT, 12)
	var now := int(Time.get_unix_time_from_system())
	for entry_v: Variant in saved:
		var e: Dictionary = entry_v
		var ename := str(e.get("name", ""))
		var meta := "%s · %d parts · saved %s" % [_kind_label(str(e.get("kind", "ship"))), int(e.get("parts", 0)), BuilderTheme.format_duration(float(now - int(e.get("saved", now))))]
		_add_load_row(list, ename, meta, "LoadSavedRow", "LoadedRow", func() -> void: _load_blueprint_named(ename), func() -> void: _delete_blueprint_named(ename))
	# Built-in examples.
	_section_label(list, "EXAMPLE BLUEPRINTS")
	var examples: Dictionary = ExampleDesigns.all()
	for key_v: Variant in examples:
		var key := str(key_v)
		var ex_v: Variant = examples[key_v]
		if not (ex_v is ShipDesign):
			continue
		var ex: ShipDesign = ex_v
		var emeta := "%s · %d parts · built-in" % [_kind_label(ex.kind), ex.part_count()]
		_add_load_row(list, ex.name, emeta, "LoadExampleRow", "LoadedRow", func() -> void: _load_example(key), Callable())
	var row := _dialog_buttons(box)
	_dialog_button_spacer(row)
	var close_b := _dialog_button("Close", "DialogCloseButton")
	close_b.pressed.connect(_close_dialog)
	row.add_child(close_b)

func _section_label(parent: Control, text: String) -> void:
	var l := Label.new()
	l.text = text
	l.add_theme_color_override("font_color", BuilderTheme.ACCENT)
	l.add_theme_font_size_override("font_size", 13)
	parent.add_child(l)

func _kind_label(kind: String) -> String:
	match kind:
		"ship":
			return "Ship"
		"drone":
			return "Drone"
		"mothership":
			return "Mothership"
		"station":
			return "Station"
	return kind.capitalize()

func _add_load_row(parent: Control, title: String, meta: String, row_name: String, loaded_sig: String, on_load: Callable, on_delete: Callable) -> PanelContainer:
	var panel := PanelContainer.new()
	panel.name = row_name
	panel.add_theme_stylebox_override("panel", BuilderTheme.box(Color(0.07, 0.095, 0.135, 0.9), BuilderTheme.BORDER, 1, 5, 10, 7))
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	parent.add_child(panel)
	var row := HBoxContainer.new()
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_theme_constant_override("separation", 8)
	panel.add_child(row)
	var col := VBoxContainer.new()
	col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	col.add_theme_constant_override("separation", 1)
	row.add_child(col)
	var t := Label.new()
	t.text = title
	t.clip_text = true
	t.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	t.add_theme_color_override("font_color", BuilderTheme.TEXT)
	t.add_theme_font_size_override("font_size", 15)
	col.add_child(t)
	var m := Label.new()
	m.text = meta
	m.add_theme_color_override("font_color", BuilderTheme.TEXT_FAINT)
	m.add_theme_font_size_override("font_size", 12)
	col.add_child(m)
	if on_delete.is_valid():
		var del_b := _dialog_button("Delete", "DeleteButton")
		del_b.custom_minimum_size.x = 70
		del_b.add_theme_color_override("font_color", BuilderTheme.RED.lightened(0.15))
		del_b.pressed.connect(on_delete)
		row.add_child(del_b)
	var load_b := _dialog_button("Load", "LoadButton", false)
	load_b.custom_minimum_size.x = 74
	load_b.add_theme_stylebox_override("normal", BuilderTheme.box(Color(0.1, 0.26, 0.25), BuilderTheme.ACCENT, 1, 4, 10, 5))
	load_b.add_theme_stylebox_override("hover", BuilderTheme.box(Color(0.14, 0.38, 0.36), BuilderTheme.ACCENT_HOVER, 1, 4, 10, 5))
	if on_load.is_valid():
		load_b.pressed.connect(on_load)
	row.add_child(load_b)
	return panel

func _load_blueprint_named(nm: String) -> void:
	var d: ShipDesign = Blueprints.load_blueprint(nm)
	if d == null:
		_toast("Could not load blueprint “%s” (missing or corrupt)" % nm, "error")
		_close_dialog()
		return
	var replaced := load_design(d, nm)
	_close_dialog()
	if not replaced:
		_toast("“%s” is already loaded" % d.name, "info")

func _load_example(key: String) -> void:
	var examples: Dictionary = ExampleDesigns.all()
	var ex_v: Variant = examples.get(key, null)
	if not (ex_v is ShipDesign):
		return
	var d: ShipDesign = ex_v
	var replaced := load_design(d, d.name)
	_close_dialog()
	if not replaced:
		_toast("“%s” is already loaded" % d.name, "info")

func _delete_blueprint_named(nm: String) -> void:
	var ok := Blueprints.delete(nm)
	if ok:
		_toast("Deleted blueprint “%s”" % nm, "info")
	else:
		_toast("Could not delete blueprint “%s”" % nm, "error")
	open_load_dialog()

## Replaces the working design (undoable), clears selection and re-frames the canvas.
func load_design(new_design: ShipDesign, _source_label: String = "") -> bool:
	if new_design == null or model == null:
		return false
	var replaced := model.replace_design(new_design)
	if canvas != null:
		canvas.set_selected(0)
		canvas.fit()
	if replaced:
		_toast("Loaded “%s” — Ctrl+Z to undo" % model.design.name, "ok")
	refresh_now()
	return replaced

# Export dialog -------------------------------------------------------------------------------

func open_export_dialog() -> void:
	if _closed:
		return
	var box := _open_dialog_layer("export")
	_dialog_title(box, "Export blueprint")
	_dialog_text(box, "Share this string with other players. They can paste it into Import.")
	_dlg_export_text = TextEdit.new()
	_dlg_export_text.name = "ExportText"
	_dlg_export_text.text = Blueprints.export_string(model.design)
	_dlg_export_text.editable = false
	_dlg_export_text.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	_dlg_export_text.custom_minimum_size = Vector2(0, 180)
	_dlg_export_text.add_theme_font_size_override("font_size", 12)
	box.add_child(_dlg_export_text)
	var row := _dialog_buttons(box)
	_dialog_button_spacer(row)
	var close_b := _dialog_button("Close", "DialogCloseButton")
	close_b.pressed.connect(_close_dialog)
	row.add_child(close_b)
	var copy_b := _dialog_button("Copy", "DialogCopyButton", true)
	copy_b.pressed.connect(func() -> void:
		if _dlg_export_text != null:
			DisplayServer.clipboard_set(_dlg_export_text.text)
			copy_b.text = "Copied!"
			_toast("Blueprint string copied to clipboard", "ok")
	)
	row.add_child(copy_b)

# Import dialog -------------------------------------------------------------------------------

func open_import_dialog() -> void:
	if _closed:
		return
	var box := _open_dialog_layer("import")
	_dialog_title(box, "Import blueprint")
	_dialog_text(box, "Paste a QL1: blueprint string below. Line breaks and spaces are ignored.")
	_dlg_import_text = TextEdit.new()
	_dlg_import_text.name = "ImportText"
	_dlg_import_text.placeholder_text = "QL1:..."
	_dlg_import_text.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	_dlg_import_text.custom_minimum_size = Vector2(0, 180)
	_dlg_import_text.add_theme_font_size_override("font_size", 12)
	box.add_child(_dlg_import_text)
	_dlg_error = Label.new()
	_dlg_error.name = "DialogError"
	_dlg_error.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_dlg_error.add_theme_color_override("font_color", BuilderTheme.RED)
	_dlg_error.add_theme_font_size_override("font_size", 13)
	_dlg_error.visible = false
	box.add_child(_dlg_error)
	var row := _dialog_buttons(box)
	var cancel_b := _dialog_button("Cancel", "DialogCancelButton")
	cancel_b.pressed.connect(_close_dialog)
	row.add_child(cancel_b)
	var imp_b := _dialog_button("Import", "DialogImportButton", true)
	imp_b.pressed.connect(_on_import_pressed)
	row.add_child(imp_b)
	call_deferred("_focus_dialog_edit", _dlg_import_text)

func _on_import_pressed() -> void:
	if _dlg_error != null:
		_dlg_error.visible = false
	var text := _dlg_import_text.text if _dlg_import_text != null else ""
	var d: ShipDesign = Blueprints.import_string(text)
	if d == null:
		if _dlg_error != null:
			_dlg_error.text = Blueprints.last_error if Blueprints.last_error != "" else "Could not import this string."
			_dlg_error.visible = true
		return
	var replaced := load_design(d, d.name)
	_close_dialog()
	if not replaced:
		_toast("“%s” is already loaded" % d.name, "info")

## Imports a blueprint string into the editor (no dialog). Returns true on success; on failure
## Blueprints.last_error explains why.
func import_from_text(text: String) -> bool:
	if model == null:
		return false
	var d: ShipDesign = Blueprints.import_string(text)
	if d == null:
		return false
	load_design(d, d.name)
	return true
