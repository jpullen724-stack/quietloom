class_name BuilderInspector
extends PanelContainer
## Right-column inspector for the selected part: stats, binding, logic / gate channel,
## weapon mod stack and paint.

const LOGIC_TYPE_LABELS: Array[String] = [
	"Enemy in range", "Hull %", "Shield %", "Heat %", "Cargo %", "Fuel %", "Distance", "Always",
]

var model: BuilderModel = null
var uid: int = 0

var _scroll: ScrollContainer
var _content: VBoxContainer
var _self_edit: bool = false
var _rebuilding: bool = false
var _saved_scroll: int = 0

# Logic widgets (recreated per selected part).
var _logic_type: String = ""
var _logic_error: Label
var _opt_type: OptionButton
var _opt_op: OptionButton
var _spin_value: SpinBox
var _opt_gate: OptionButton
var _in_b_box: Control
var _in_a_edit: LineEdit
var _in_b_edit: LineEdit
var _ch_edit: LineEdit
var _spin_interval: SpinBox
var _spin_duty: SpinBox
var _gate_edit: LineEdit
var _gate_error: Label
var _paint_buttons: Array[Button] = []
var _paint_label: Label

func _init() -> void:
	name = "InspectorPanel"
	add_theme_stylebox_override("panel", BuilderTheme.panel_box(BuilderTheme.BG_PANEL, BuilderTheme.BORDER, 6, 10))
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	_scroll = ScrollContainer.new()
	_scroll.name = "InspectorScroll"
	_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	add_child(_scroll)
	_content = VBoxContainer.new()
	_content.name = "InspectorContent"
	_content.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_content.add_theme_constant_override("separation", 8)
	_scroll.add_child(_content)

func setup(m: BuilderModel) -> void:
	if model != null and model.changed.is_connected(_on_model_changed):
		model.changed.disconnect(_on_model_changed)
	model = m
	uid = 0
	if model != null:
		model.changed.connect(_on_model_changed)
	_rebuild()

func show_part(new_uid: int) -> void:
	if new_uid == uid:
		return
	uid = new_uid
	_saved_scroll = 0
	_rebuild()

func _on_model_changed() -> void:
	if model == null:
		return
	if uid != 0 and not model.design.parts.has(uid):
		uid = 0
		_saved_scroll = 0
		_rebuild()
		return
	if _self_edit or _rebuilding:
		return
	if uid != 0:
		_rebuild()

# --- rebuild ---------------------------------------------------------------------------------

func _clear_content() -> void:
	_logic_type = ""
	_logic_error = null
	_opt_type = null
	_opt_op = null
	_spin_value = null
	_opt_gate = null
	_in_b_box = null
	_in_a_edit = null
	_in_b_edit = null
	_ch_edit = null
	_spin_interval = null
	_spin_duty = null
	_gate_edit = null
	_gate_error = null
	_paint_buttons.clear()
	_paint_label = null
	for c: Node in _content.get_children():
		_content.remove_child(c)
		c.queue_free()

func _rebuild() -> void:
	if _rebuilding:
		return
	_rebuilding = true
	if _scroll != null:
		_saved_scroll = _scroll.scroll_vertical
	_clear_content()
	if model == null or uid == 0 or not model.design.parts.has(uid):
		_build_placeholder()
	else:
		_build_part(uid)
	_rebuilding = false
	if _scroll != null:
		_scroll.set_deferred("scroll_vertical", _saved_scroll)

func _build_placeholder() -> void:
	var title := Label.new()
	title.text = "INSPECTOR"
	title.add_theme_color_override("font_color", BuilderTheme.ACCENT)
	title.add_theme_font_size_override("font_size", 14)
	_content.add_child(title)
	var head := Label.new()
	head.name = "InspectorEmpty"
	head.text = "No part selected"
	head.add_theme_color_override("font_color", BuilderTheme.TEXT)
	head.add_theme_font_size_override("font_size", 17)
	_content.add_child(head)
	var hint := Label.new()
	hint.text = "Click a part on the canvas to inspect it here: bind it to a key, give it logic or a gate channel, stack weapon mods and pick its paint."
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.add_theme_color_override("font_color", BuilderTheme.TEXT_DIM)
	hint.add_theme_font_size_override("font_size", 13)
	_content.add_child(hint)
	var tips := Label.new()
	tips.text = "Pick a part in the palette, then click or drag on the canvas to place it. Right-click removes. Press MMB or P over a part to copy it into the palette tool. Ctrl+Z undoes, F frames the ship. Watch STATS and the canvas thrust compass: every direction needs a pointing thruster or RCS quad."
	tips.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	tips.add_theme_color_override("font_color", BuilderTheme.TEXT_FAINT)
	tips.add_theme_font_size_override("font_size", 12)
	_content.add_child(tips)

func _section(parent: Control, title_text: String, first: bool = false) -> VBoxContainer:
	if not first:
		parent.add_child(HSeparator.new())
	var l := Label.new()
	l.text = title_text
	l.add_theme_color_override("font_color", BuilderTheme.ACCENT)
	l.add_theme_font_size_override("font_size", 13)
	parent.add_child(l)
	var box := VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_theme_constant_override("separation", 6)
	parent.add_child(box)
	return box

func _dim_label(text: String, font_size: int = 12, col: Color = BuilderTheme.TEXT_DIM) -> Label:
	var l := Label.new()
	l.text = text
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.add_theme_color_override("font_color", col)
	l.add_theme_font_size_override("font_size", font_size)
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return l

func _build_part(part_uid: int) -> void:
	var p: Dictionary = model.design.parts[part_uid]
	var def_id := str(p.get("def", ""))
	var def: Dictionary = DB.parts.get(def_id, {})
	# Header
	var head := HBoxContainer.new()
	head.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_content.add_child(head)
	var name_lbl := Label.new()
	name_lbl.name = "InspectorName"
	name_lbl.text = str(def.get("name", def_id))
	name_lbl.add_theme_color_override("font_color", Color(1, 1, 1))
	name_lbl.add_theme_font_size_override("font_size", 20)
	name_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name_lbl.clip_text = true
	head.add_child(name_lbl)
	var id_lbl := Label.new()
	id_lbl.text = "#%d" % part_uid
	id_lbl.add_theme_color_override("font_color", BuilderTheme.TEXT_FAINT)
	id_lbl.add_theme_font_size_override("font_size", 12)
	head.add_child(id_lbl)
	var sub := _dim_label("%s · %s · tier %d" % [str(def.get("cat", "")), def_id, int(def.get("tier", 1))], 12, BuilderTheme.TEXT_FAINT)
	_content.add_child(sub)
	var desc := _dim_label(str(def.get("desc", "")), 13, BuilderTheme.TEXT_DIM)
	_content.add_child(desc)
	var thrust_hint := BuilderTheme.thrust_usage_hint(def)
	if thrust_hint != "":
		var thint_lbl := _dim_label(thrust_hint, 12, BuilderTheme.AMBER)
		thint_lbl.name = "ThrustUsageHint"
		_content.add_child(thint_lbl)
	# Core stat readout
	var pw := float(def.get("power", 0.0))
	var pw_txt := "0"
	if pw > 0.0:
		pw_txt = "+%s" % BuilderTheme.fmt_num(pw)
	elif pw < 0.0:
		pw_txt = "-%s" % BuilderTheme.fmt_num(-pw)
	var heat_v := float(def.get("heat", 0.0))
	var core_line := "HP %s   ·   Mass %s   ·   Power %s   ·   Heat %s" % [
		BuilderTheme.fmt_num(float(def.get("hp", 0.0))),
		BuilderTheme.fmt_num(float(def.get("mass", 0.0))),
		pw_txt,
		BuilderTheme.fmt_num(heat_v) if heat_v != 0.0 else "0",
	]
	var core_lbl := Label.new()
	core_lbl.name = "InspectorCoreStats"
	core_lbl.text = core_line
	core_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	core_lbl.add_theme_color_override("font_color", BuilderTheme.TEXT)
	core_lbl.add_theme_font_size_override("font_size", 13)
	_content.add_child(core_lbl)
	var all_lines: Array[String] = BuilderTheme.part_stat_lines(def_id, def)
	if all_lines.size() > 3:
		var extra: Array[String] = []
		for i in range(3, all_lines.size()):
			extra.append(all_lines[i])
		var extra_lbl := _dim_label(" · ".join(extra), 12, BuilderTheme.TEXT_DIM)
		_content.add_child(extra_lbl)

	# Weapon mods come first for weapons: the stack is the main thing to tune on a gun.
	var wid := str(def.get("weapon", ""))
	var is_weapon := def.has("weapon") and wid != ""
	if is_weapon:
		_build_mods_section(part_uid, p, def, wid)

	# Binding
	var bind_box := _section(_content, "BINDING")
	var slot_row := HBoxContainer.new()
	bind_box.add_child(slot_row)
	var slot_lbl := Label.new()
	slot_lbl.text = "Slot"
	slot_lbl.custom_minimum_size.x = 70
	slot_lbl.add_theme_color_override("font_color", BuilderTheme.TEXT_DIM)
	slot_lbl.add_theme_font_size_override("font_size", 13)
	slot_row.add_child(slot_lbl)
	var slot_opt := OptionButton.new()
	slot_opt.name = "SlotDropdown"
	slot_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	slot_opt.focus_mode = Control.FOCUS_NONE
	slot_opt.add_item("None", 0)
	for i in C.BIND_SLOTS:
		var action := "part_%d" % (i + 1)
		slot_opt.add_item("%s  [%s]" % [action, Keys.label(action)], i + 1)
	var cur_key := str(p.get("key", ""))
	var cur_idx := 0
	if cur_key != "":
		var n := int(cur_key.substr(5))
		cur_idx = clampi(n, 0, C.BIND_SLOTS)
	slot_opt.select(cur_idx)
	slot_opt.item_selected.connect(_on_slot_selected)
	slot_row.add_child(slot_opt)
	var toggle_cb := CheckBox.new()
	toggle_cb.name = "ToggleCheck"
	toggle_cb.text = "Toggle (latch on first press instead of hold)"
	toggle_cb.button_pressed = bool(p.get("toggle", false))
	toggle_cb.focus_mode = Control.FOCUS_NONE
	toggle_cb.toggled.connect(_on_toggle_toggled)
	bind_box.add_child(toggle_cb)

	# Logic or gate channel
	var logic_type := str(def.get("logic", ""))
	if logic_type != "":
		_build_logic_section(logic_type, p)
	else:
		_build_gate_section(p)

	# Paint
	var paint_box := _section(_content, "PAINT")
	var paint_row := HBoxContainer.new()
	paint_row.add_theme_constant_override("separation", 5)
	paint_box.add_child(paint_row)
	var cur_paint := clampi(int(p.get("paint", 0)), 0, BuilderTheme.PAINT_COUNT - 1)
	for i in BuilderTheme.PAINT_COUNT:
		var sw := Button.new()
		sw.name = "PaintSwatch_%d" % i
		sw.focus_mode = Control.FOCUS_NONE
		sw.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		BuilderTheme.style_swatch_button(sw, BuilderTheme.swatch_color(i), i == cur_paint, 26)
		sw.pressed.connect(_on_paint_picked.bind(i))
		paint_row.add_child(sw)
		_paint_buttons.append(sw)
	_paint_label = Label.new()
	_paint_label.name = "PaintLabel"
	_paint_label.text = BuilderTheme.PAINT_NAMES[cur_paint]
	_paint_label.add_theme_color_override("font_color", BuilderTheme.TEXT_DIM)
	_paint_label.add_theme_font_size_override("font_size", 12)
	paint_box.add_child(_paint_label)

# --- channel widgets -------------------------------------------------------------------------

func _chip_button(label: String) -> Button:
	var b := Button.new()
	b.text = label
	b.focus_mode = Control.FOCUS_NONE
	b.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	b.add_theme_font_size_override("font_size", 11)
	b.add_theme_stylebox_override("normal", BuilderTheme.box(Color(0.075, 0.105, 0.15), BuilderTheme.BORDER, 1, 4, 7, 2))
	b.add_theme_stylebox_override("hover", BuilderTheme.box(Color(0.1, 0.24, 0.24), BuilderTheme.ACCENT, 1, 4, 7, 2))
	b.add_theme_stylebox_override("pressed", BuilderTheme.box(Color(0.09, 0.3, 0.28), BuilderTheme.ACCENT, 1, 4, 7, 2))
	b.add_theme_stylebox_override("focus", BuilderTheme.box(Color(0, 0, 0, 0), BuilderTheme.ACCENT, 1, 4, 7, 2))
	b.add_theme_color_override("font_color", BuilderTheme.TEXT_DIM)
	b.add_theme_color_override("font_hover_color", Color(1, 1, 1))
	return b

func _make_suggestion_row(target: LineEdit, on_pick: Callable) -> HFlowContainer:
	var flow := HFlowContainer.new()
	flow.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	flow.add_theme_constant_override("h_separation", 4)
	flow.add_theme_constant_override("v_separation", 4)
	for ch: String in BuilderModel.CHANNEL_SUGGESTIONS:
		var chip := _chip_button(ch)
		chip.name = "Suggest_" + ch
		chip.pressed.connect(func() -> void:
			target.text = ch
			on_pick.call(ch)
		)
		flow.add_child(chip)
	return flow

func _make_channel_field(parent: Control, label_text: String, current: String, on_changed: Callable, on_pick: Callable) -> LineEdit:
	var row := HBoxContainer.new()
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	parent.add_child(row)
	var lbl := Label.new()
	lbl.text = label_text
	lbl.custom_minimum_size.x = 70
	lbl.add_theme_color_override("font_color", BuilderTheme.TEXT_DIM)
	lbl.add_theme_font_size_override("font_size", 13)
	row.add_child(lbl)
	var edit := LineEdit.new()
	edit.text = current
	edit.placeholder_text = "e.g. ch1"
	edit.max_length = BuilderModel.MAX_CHANNEL_LEN
	edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	edit.text_changed.connect(on_changed)
	row.add_child(edit)
	parent.add_child(_make_suggestion_row(edit, on_pick))
	return edit

# --- logic section ---------------------------------------------------------------------------

func _build_logic_section(logic_type: String, p: Dictionary) -> void:
	_logic_type = logic_type
	var cfg: Dictionary = p.get("custom", {}) if p.get("custom", {}) is Dictionary else {}
	var box := _section(_content, "LOGIC — " + logic_type.to_upper())
	match logic_type:
		"sensor":
			var type_row := HBoxContainer.new()
			box.add_child(type_row)
			var tl := Label.new()
			tl.text = "Sensor"
			tl.custom_minimum_size.x = 70
			tl.add_theme_color_override("font_color", BuilderTheme.TEXT_DIM)
			tl.add_theme_font_size_override("font_size", 13)
			type_row.add_child(tl)
			_opt_type = OptionButton.new()
			_opt_type.name = "SensorType"
			_opt_type.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			_opt_type.focus_mode = Control.FOCUS_NONE
			for i in BuilderModel.SENSOR_TYPES.size():
				_opt_type.add_item(LOGIC_TYPE_LABELS[i], i)
			var cur_type := str(cfg.get("type", "enemy_in_range"))
			var ti := BuilderModel.SENSOR_TYPES.find(cur_type)
			_opt_type.select(ti if ti >= 0 else 0)
			_opt_type.item_selected.connect(_on_sensor_type_changed)
			type_row.add_child(_opt_type)
			var op_row := HBoxContainer.new()
			box.add_child(op_row)
			var ol := Label.new()
			ol.text = "Trigger"
			ol.custom_minimum_size.x = 70
			ol.add_theme_color_override("font_color", BuilderTheme.TEXT_DIM)
			ol.add_theme_font_size_override("font_size", 13)
			op_row.add_child(ol)
			_opt_op = OptionButton.new()
			_opt_op.name = "SensorOp"
			_opt_op.focus_mode = Control.FOCUS_NONE
			for i in BuilderModel.SENSOR_OPS.size():
				_opt_op.add_item(BuilderModel.SENSOR_OPS[i], i)
			var cur_op := str(cfg.get("op", "<"))
			var oi := BuilderModel.SENSOR_OPS.find(cur_op)
			_opt_op.select(oi if oi >= 0 else 0)
			_opt_op.item_selected.connect(_on_logic_ui_changed)
			op_row.add_child(_opt_op)
			_spin_value = SpinBox.new()
			_spin_value.name = "SensorValue"
			_spin_value.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			_spin_value.update_on_text_changed = true
			_spin_value.allow_greater = true
			_spin_value.value = float(cfg.get("value", 600.0))
			_spin_value.value_changed.connect(_on_logic_ui_changed)
			op_row.add_child(_spin_value)
			_configure_sensor_value_widget()
			_ch_edit = _make_channel_field(box, "Channel", str(cfg.get("channel", "")), _on_logic_ui_changed, _on_logic_ui_changed)
			_ch_edit.name = "LogicChannel"
			_ch_edit.focus_exited.connect(_on_logic_field_focus_lost)
		"timer":
			var iv_row := HBoxContainer.new()
			box.add_child(iv_row)
			var il := Label.new()
			il.text = "Interval"
			il.custom_minimum_size.x = 70
			il.add_theme_color_override("font_color", BuilderTheme.TEXT_DIM)
			il.add_theme_font_size_override("font_size", 13)
			iv_row.add_child(il)
			_spin_interval = SpinBox.new()
			_spin_interval.name = "TimerInterval"
			_spin_interval.min_value = 0.05
			_spin_interval.max_value = 3600.0
			_spin_interval.step = 0.05
			_spin_interval.suffix = " s"
			_spin_interval.allow_greater = true
			_spin_interval.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			_spin_interval.update_on_text_changed = true
			_spin_interval.value = float(cfg.get("interval", 1.0))
			_spin_interval.value_changed.connect(_on_logic_ui_changed)
			iv_row.add_child(_spin_interval)
			var dv_row := HBoxContainer.new()
			box.add_child(dv_row)
			var dl := Label.new()
			dl.text = "Duty"
			dl.custom_minimum_size.x = 70
			dl.add_theme_color_override("font_color", BuilderTheme.TEXT_DIM)
			dl.add_theme_font_size_override("font_size", 13)
			dv_row.add_child(dl)
			_spin_duty = SpinBox.new()
			_spin_duty.name = "TimerDuty"
			_spin_duty.min_value = 0.05
			_spin_duty.max_value = 1.0
			_spin_duty.step = 0.05
			_spin_duty.update_on_text_changed = true
			_spin_duty.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			_spin_duty.value = float(cfg.get("duty", 0.5))
			_spin_duty.value_changed.connect(_on_logic_ui_changed)
			dv_row.add_child(_spin_duty)
			box.add_child(_dim_label("Duty is the fraction of each interval the channel stays on (0.05 – 1.0).", 11, BuilderTheme.TEXT_FAINT))
			_ch_edit = _make_channel_field(box, "Channel", str(cfg.get("channel", "")), _on_logic_ui_changed, _on_logic_ui_changed)
			_ch_edit.name = "LogicChannel"
			_ch_edit.focus_exited.connect(_on_logic_field_focus_lost)
		"gate":
			var g_row := HBoxContainer.new()
			box.add_child(g_row)
			var gl := Label.new()
			gl.text = "Gate"
			gl.custom_minimum_size.x = 70
			gl.add_theme_color_override("font_color", BuilderTheme.TEXT_DIM)
			gl.add_theme_font_size_override("font_size", 13)
			g_row.add_child(gl)
			_opt_gate = OptionButton.new()
			_opt_gate.name = "GateType"
			_opt_gate.focus_mode = Control.FOCUS_NONE
			_opt_gate.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			for i in BuilderModel.GATE_TYPES.size():
				_opt_gate.add_item(str(BuilderModel.GATE_TYPES[i]).to_upper(), i)
			var cur_gate := str(cfg.get("gate", "and"))
			var gi := BuilderModel.GATE_TYPES.find(cur_gate)
			_opt_gate.select(gi if gi >= 0 else 0)
			_opt_gate.item_selected.connect(_on_gate_type_changed)
			g_row.add_child(_opt_gate)
			_in_a_edit = _make_channel_field(box, "Input A", str(cfg.get("in_a", "")), _on_logic_ui_changed, _on_logic_ui_changed)
			_in_a_edit.name = "GateInA"
			_in_a_edit.focus_exited.connect(_on_logic_field_focus_lost)
			var b_holder := VBoxContainer.new()
			b_holder.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			b_holder.add_theme_constant_override("separation", 6)
			box.add_child(b_holder)
			_in_b_box = b_holder
			_in_b_edit = _make_channel_field(b_holder, "Input B", str(cfg.get("in_b", "")), _on_logic_ui_changed, _on_logic_ui_changed)
			_in_b_edit.name = "GateInB"
			_in_b_edit.focus_exited.connect(_on_logic_field_focus_lost)
			_ch_edit = _make_channel_field(box, "Output", str(cfg.get("channel", "")), _on_logic_ui_changed, _on_logic_ui_changed)
			_ch_edit.name = "LogicChannel"
			_ch_edit.focus_exited.connect(_on_logic_field_focus_lost)
			_in_b_box.visible = _current_gate() != "not"
			box.add_child(_dim_label("The output channel turns on when the gate condition is true. Gated parts show a coloured dot; select this node to see the links.", 11, BuilderTheme.TEXT_FAINT))
	_logic_error = Label.new()
	_logic_error.name = "LogicError"
	_logic_error.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_logic_error.add_theme_color_override("font_color", BuilderTheme.RED)
	_logic_error.add_theme_font_size_override("font_size", 12)
	_logic_error.visible = false
	box.add_child(_logic_error)
	var saved_now := false
	if logic_type == "sensor":
		saved_now = cfg.has("type") and str(cfg.get("channel", "")) != ""
	elif logic_type == "timer":
		saved_now = cfg.has("interval") and str(cfg.get("channel", "")) != ""
	elif logic_type == "gate":
		saved_now = cfg.has("gate") and str(cfg.get("channel", "")) != ""
	if not saved_now:
		box.add_child(_dim_label("Choose a channel name (ch1–ch8 or your own) to activate this logic node.", 11, BuilderTheme.AMBER))

func _current_sensor_type() -> String:
	if _opt_type == null:
		return "enemy_in_range"
	var idx := clampi(_opt_type.selected, 0, BuilderModel.SENSOR_TYPES.size() - 1)
	return BuilderModel.SENSOR_TYPES[idx]

func _current_gate() -> String:
	if _opt_gate == null:
		return "and"
	var idx := clampi(_opt_gate.selected, 0, BuilderModel.GATE_TYPES.size() - 1)
	return BuilderModel.GATE_TYPES[idx]

func _configure_sensor_value_widget() -> void:
	if _spin_value == null:
		return
	var st := _current_sensor_type()
	var old_rebuilding := _rebuilding
	_rebuilding = true
	match st:
		"hull_pct", "shield_pct", "heat_pct", "cargo_pct", "fuel_pct":
			_spin_value.max_value = 100.0
			_spin_value.step = 1.0
			_spin_value.suffix = " %"
		"enemy_in_range":
			_spin_value.max_value = 100000.0
			_spin_value.step = 10.0
			_spin_value.suffix = " px"
		"distance":
			_spin_value.max_value = 100000.0
			_spin_value.step = 10.0
			_spin_value.suffix = " px"
		_:
			_spin_value.max_value = 100000.0
			_spin_value.step = 1.0
			_spin_value.suffix = ""
	_rebuilding = old_rebuilding

func _build_logic_cfg() -> Dictionary:
	match _logic_type:
		"sensor":
			var op_idx := clampi(_opt_op.selected, 0, BuilderModel.SENSOR_OPS.size() - 1) if _opt_op != null else 0
			return {
				"type": _current_sensor_type(),
				"op": BuilderModel.SENSOR_OPS[op_idx],
				"value": _spin_value.value if _spin_value != null else 0.0,
				"channel": _ch_edit.text if _ch_edit != null else "",
			}
		"timer":
			return {
				"interval": _spin_interval.value if _spin_interval != null else 1.0,
				"duty": _spin_duty.value if _spin_duty != null else 0.5,
				"channel": _ch_edit.text if _ch_edit != null else "",
			}
		"gate":
			var g := _current_gate()
			return {
				"gate": g,
				"in_a": _in_a_edit.text if _in_a_edit != null else "",
				"in_b": (_in_b_edit.text if (_in_b_edit != null and g != "not") else ""),
				"channel": _ch_edit.text if _ch_edit != null else "",
			}
	return {}

func _on_sensor_type_changed(_idx: int) -> void:
	if _rebuilding:
		return
	_configure_sensor_value_widget()
	_on_logic_ui_changed(0)

func _on_gate_type_changed(_idx: int) -> void:
	if _rebuilding:
		return
	if _in_b_box != null:
		_in_b_box.visible = _current_gate() != "not"
	_on_logic_ui_changed(0)

func _on_logic_ui_changed(_arg: Variant = null) -> void:
	if _rebuilding or _self_edit:
		return
	_apply_logic(_build_logic_cfg())

func _apply_logic(cfg: Dictionary) -> void:
	var res: Dictionary = BuilderModel.validate_logic(_logic_type, cfg)
	if not bool(res.get("ok", false)):
		if _logic_error != null:
			_logic_error.text = str(res.get("error", "Invalid configuration"))
			_logic_error.visible = true
		return
	_self_edit = true
	var ok := model.set_logic(uid, cfg)
	_self_edit = false
	if _logic_error != null:
		if ok:
			_logic_error.text = ""
			_logic_error.visible = false
		else:
			_logic_error.text = "Could not apply this logic configuration."
			_logic_error.visible = true

func _on_logic_field_focus_lost() -> void:
	if _logic_error != null and _logic_error.visible:
		_restore_logic_fields()

func _restore_logic_fields() -> void:
	if model == null or not model.design.parts.has(uid):
		return
	var p: Dictionary = model.design.parts[uid]
	var cfg: Dictionary = p.get("custom", {}) if p.get("custom", {}) is Dictionary else {}
	if _ch_edit != null:
		_ch_edit.text = str(cfg.get("channel", ""))
	if _in_a_edit != null:
		_in_a_edit.text = str(cfg.get("in_a", ""))
	if _in_b_edit != null:
		_in_b_edit.text = str(cfg.get("in_b", ""))
	if _logic_error != null:
		_logic_error.text = ""
		_logic_error.visible = false

# --- gate channel (non-logic parts) ----------------------------------------------------------

func _build_gate_section(p: Dictionary) -> void:
	var box := _section(_content, "GATE CHANNEL")
	box.add_child(_dim_label("This part only runs while the channel is on. Leave empty to keep it always on.", 11, BuilderTheme.TEXT_FAINT))
	var row := HBoxContainer.new()
	box.add_child(row)
	var lbl := Label.new()
	lbl.text = "Channel"
	lbl.custom_minimum_size.x = 70
	lbl.add_theme_color_override("font_color", BuilderTheme.TEXT_DIM)
	lbl.add_theme_font_size_override("font_size", 13)
	row.add_child(lbl)
	_gate_edit = LineEdit.new()
	_gate_edit.name = "GateChannelEdit"
	_gate_edit.text = str(p.get("channel", ""))
	_gate_edit.placeholder_text = "always on — or ch1..ch8"
	_gate_edit.max_length = BuilderModel.MAX_CHANNEL_LEN
	_gate_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_gate_edit.text_changed.connect(_on_gate_changed)
	_gate_edit.focus_exited.connect(_on_gate_focus_lost)
	row.add_child(_gate_edit)
	box.add_child(_make_suggestion_row(_gate_edit, _on_gate_changed))
	_gate_error = Label.new()
	_gate_error.name = "GateChannelError"
	_gate_error.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_gate_error.text = "Channel must be 1–16 characters: letters, digits or _"
	_gate_error.add_theme_color_override("font_color", BuilderTheme.RED)
	_gate_error.add_theme_font_size_override("font_size", 12)
	_gate_error.visible = false
	box.add_child(_gate_error)

func _on_gate_changed(text: String) -> void:
	if _rebuilding or _gate_edit == null:
		return
	_self_edit = true
	var ok := model.set_channel(uid, text)
	_self_edit = false
	if _gate_error != null:
		_gate_error.visible = not ok

func _on_gate_focus_lost() -> void:
	if _gate_error != null and _gate_error.visible and _gate_edit != null and model != null and model.design.parts.has(uid):
		var p: Dictionary = model.design.parts[uid]
		_gate_edit.text = str(p.get("channel", ""))
		_gate_error.visible = false

# --- binding callbacks -----------------------------------------------------------------------

func _on_slot_selected(idx: int) -> void:
	if _rebuilding:
		return
	var slot := "" if idx <= 0 else "part_%d" % idx
	_self_edit = true
	model.set_key(uid, slot)
	_self_edit = false

func _on_toggle_toggled(on: bool) -> void:
	if _rebuilding:
		return
	_self_edit = true
	model.set_toggle(uid, on)
	_self_edit = false

# --- weapon mods -----------------------------------------------------------------------------

func _mod_action_button(text: String, enabled: bool, tip: String = "") -> Button:
	var b := Button.new()
	b.text = text
	b.focus_mode = Control.FOCUS_NONE
	b.disabled = not enabled
	b.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND if enabled else Control.CURSOR_ARROW
	b.custom_minimum_size = Vector2(26, 24)
	b.add_theme_font_size_override("font_size", 13)
	b.add_theme_stylebox_override("normal", BuilderTheme.box(Color(0.08, 0.112, 0.16), BuilderTheme.BORDER, 1, 4, 4, 2))
	b.add_theme_stylebox_override("hover", BuilderTheme.box(Color(0.1, 0.24, 0.24), BuilderTheme.ACCENT, 1, 4, 4, 2))
	b.add_theme_stylebox_override("pressed", BuilderTheme.box(Color(0.09, 0.3, 0.28), BuilderTheme.ACCENT, 1, 4, 4, 2))
	b.add_theme_stylebox_override("disabled", BuilderTheme.box(Color(0.055, 0.07, 0.095), Color(0.11, 0.15, 0.2), 1, 4, 4, 2))
	b.add_theme_stylebox_override("focus", BuilderTheme.box(Color(0, 0, 0, 0), BuilderTheme.ACCENT, 1, 4, 4, 2))
	b.tooltip_text = ""
	if tip != "":
		b.name = tip
	return b

func _build_mods_section(part_uid: int, p: Dictionary, def: Dictionary, wid: String) -> void:
	var wd: Dictionary = DB.weapon(wid)
	var box := _section(_content, "WEAPON MODS")
	var dps := float(wd.get("dmg", 0.0)) * float(wd.get("rate", 0.0)) * float(wd.get("pellets", 1))
	var winfo := "%s — %s dmg %s, %s/s, %s dps" % [
		str(wd.get("name", wid)), BuilderTheme.fmt_num(float(wd.get("dmg", 0.0))), str(wd.get("type", "")),
		BuilderTheme.fmt_num(float(wd.get("rate", 0.0))), BuilderTheme.fmt_num(dps)]
	box.add_child(_dim_label(winfo, 12, BuilderTheme.TEXT_DIM))
	box.add_child(_dim_label("Order = firing order. Mods trigger from top to bottom.", 11, BuilderTheme.TEXT_FAINT))
	var mods_v: Variant = p.get("mods", [])
	var mods: Array = mods_v if mods_v is Array else []
	if mods.is_empty():
		box.add_child(_dim_label("No mods on this weapon yet — add one below.", 12, BuilderTheme.TEXT_FAINT))
	var mods_box := VBoxContainer.new()
	mods_box.name = "ModStack"
	mods_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	mods_box.add_theme_constant_override("separation", 5)
	box.add_child(mods_box)
	for i in mods.size():
		if not (mods[i] is Dictionary):
			continue
		var entry: Dictionary = mods[i]
		var mid := str(entry.get("id", ""))
		var n := int(entry.get("n", 1))
		var mdef: Dictionary = DB.mods.get(mid, {})
		var maxn := maxi(1, int(mdef.get("max", 1)))
		var row_panel := PanelContainer.new()
		row_panel.add_theme_stylebox_override("panel", BuilderTheme.box(Color(0.055, 0.078, 0.11, 0.92), Color(0.14, 0.2, 0.27, 0.95), 1, 4, 6, 5))
		row_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		mods_box.add_child(row_panel)
		var col := VBoxContainer.new()
		col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		col.add_theme_constant_override("separation", 3)
		row_panel.add_child(col)
		var row := HBoxContainer.new()
		row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_theme_constant_override("separation", 3)
		col.add_child(row)
		var idx_lbl := Label.new()
		idx_lbl.text = "%d." % (i + 1)
		idx_lbl.custom_minimum_size.x = 20
		idx_lbl.add_theme_color_override("font_color", BuilderTheme.ACCENT)
		idx_lbl.add_theme_font_size_override("font_size", 13)
		row.add_child(idx_lbl)
		var nm := Label.new()
		nm.name = "ModName_%d" % i
		nm.text = str(mdef.get("name", mid))
		nm.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		nm.clip_text = true
		nm.add_theme_color_override("font_color", BuilderTheme.TEXT)
		nm.add_theme_font_size_override("font_size", 13)
		row.add_child(nm)
		var b_minus := _mod_action_button("−", n > 1)
		b_minus.name = "ModMinus_%d" % i
		b_minus.pressed.connect(_on_mod_stacks.bind(i, n - 1))
		row.add_child(b_minus)
		var n_lbl := Label.new()
		n_lbl.name = "ModStacks_%d" % i
		n_lbl.text = str(n)
		n_lbl.custom_minimum_size.x = 20
		n_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		n_lbl.add_theme_color_override("font_color", BuilderTheme.AMBER if n >= maxn else BuilderTheme.TEXT)
		n_lbl.add_theme_font_size_override("font_size", 13)
		row.add_child(n_lbl)
		var b_plus := _mod_action_button("+", n < maxn)
		b_plus.name = "ModPlus_%d" % i
		b_plus.pressed.connect(_on_mod_stacks.bind(i, n + 1))
		row.add_child(b_plus)
		var b_up := _mod_action_button("▲", i > 0)
		b_up.name = "ModUp_%d" % i
		b_up.pressed.connect(_on_mod_move.bind(i, -1))
		row.add_child(b_up)
		var b_down := _mod_action_button("▼", i < mods.size() - 1)
		b_down.name = "ModDown_%d" % i
		b_down.pressed.connect(_on_mod_move.bind(i, 1))
		row.add_child(b_down)
		var b_rm := _mod_action_button("✕", true)
		b_rm.name = "ModRemove_%d" % i
		b_rm.pressed.connect(_on_mod_remove.bind(i))
		row.add_child(b_rm)
		col.add_child(_dim_label(str(mdef.get("desc", "")), 11, BuilderTheme.TEXT_DIM))
	# Add mod list.
	box.add_child(_dim_label("ADD MOD", 12, BuilderTheme.ACCENT))
	var add_box := VBoxContainer.new()
	add_box.name = "AddModList"
	add_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_box.add_theme_constant_override("separation", 6)
	box.add_child(add_box)
	var mod_ids: Array[String] = []
	for id_v: Variant in DB.mods:
		mod_ids.append(str(id_v))
	mod_ids.sort_custom(func(a: String, b: String) -> bool:
		var da: Dictionary = DB.mods[a]
		var db: Dictionary = DB.mods[b]
		var ta := int(da.get("tier", 1))
		var tb := int(db.get("tier", 1))
		if ta != tb:
			return ta < tb
		return str(da.get("name", a)) < str(db.get("name", b))
	)
	for mid2: String in mod_ids:
		var mdef2: Dictionary = DB.mods[mid2]
		var maxn2 := maxi(1, int(mdef2.get("max", 1)))
		var have := 0
		for m_v: Variant in mods:
			if m_v is Dictionary and str((m_v as Dictionary).get("id", "")) == mid2:
				have = int((m_v as Dictionary).get("n", 1))
				break
		var entry_panel := PanelContainer.new()
		entry_panel.add_theme_stylebox_override("panel", BuilderTheme.box(Color(0.05, 0.07, 0.098, 0.82), Color(0.12, 0.17, 0.23, 0.9), 1, 4, 7, 5))
		entry_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		add_box.add_child(entry_panel)
		var ecol := VBoxContainer.new()
		ecol.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		ecol.add_theme_constant_override("separation", 2)
		entry_panel.add_child(ecol)
		var erow := HBoxContainer.new()
		erow.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		erow.add_theme_constant_override("separation", 6)
		ecol.add_child(erow)
		var enm := Label.new()
		enm.text = str(mdef2.get("name", mid2))
		enm.add_theme_color_override("font_color", BuilderTheme.TEXT)
		enm.add_theme_font_size_override("font_size", 13)
		erow.add_child(enm)
		var ecost := Label.new()
		var mc: Dictionary = mdef2.get("cost", {}) if mdef2.get("cost", {}) is Dictionary else {}
		ecost.text = BuilderTheme.format_cost(mc, 3)
		ecost.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		ecost.clip_text = true
		ecost.add_theme_color_override("font_color", BuilderTheme.TEXT_FAINT)
		ecost.add_theme_font_size_override("font_size", 11)
		erow.add_child(ecost)
		var add_btn := Button.new()
		add_btn.name = "AddMod_" + mid2
		add_btn.focus_mode = Control.FOCUS_NONE
		add_btn.custom_minimum_size = Vector2(68, 24)
		add_btn.add_theme_font_size_override("font_size", 12)
		add_btn.add_theme_stylebox_override("normal", BuilderTheme.box(Color(0.08, 0.14, 0.17), BuilderTheme.BORDER, 1, 4, 8, 2))
		add_btn.add_theme_stylebox_override("hover", BuilderTheme.box(Color(0.1, 0.3, 0.28), BuilderTheme.ACCENT, 1, 4, 8, 2))
		add_btn.add_theme_stylebox_override("pressed", BuilderTheme.box(Color(0.08, 0.36, 0.33), BuilderTheme.ACCENT, 1, 4, 8, 2))
		add_btn.add_theme_stylebox_override("disabled", BuilderTheme.box(Color(0.055, 0.07, 0.095), Color(0.11, 0.15, 0.2), 1, 4, 8, 2))
		add_btn.add_theme_stylebox_override("focus", BuilderTheme.box(Color(0, 0, 0, 0), BuilderTheme.ACCENT, 1, 4, 8, 2))
		if have >= maxn2:
			add_btn.text = "Maxed"
			add_btn.disabled = true
		elif have > 0:
			add_btn.text = "+1 (%d/%d)" % [have, maxn2]
			add_btn.pressed.connect(_on_mod_add.bind(mid2))
		else:
			add_btn.text = "Add"
			add_btn.pressed.connect(_on_mod_add.bind(mid2))
		erow.add_child(add_btn)
		ecol.add_child(_dim_label("%s  (max %d stacks)" % [str(mdef2.get("desc", "")), maxn2], 11, BuilderTheme.TEXT_DIM))

func _on_mod_add(mod_id: String) -> void:
	_self_edit = true
	model.add_mod(uid, mod_id)
	_self_edit = false
	_rebuild()

func _on_mod_stacks(index: int, n: int) -> void:
	_self_edit = true
	model.set_mod_stacks(uid, index, n)
	_self_edit = false
	_rebuild()

func _on_mod_remove(index: int) -> void:
	_self_edit = true
	model.remove_mod(uid, index)
	_self_edit = false
	_rebuild()

func _on_mod_move(index: int, delta: int) -> void:
	_self_edit = true
	model.move_mod(uid, index, delta)
	_self_edit = false
	_rebuild()

# --- paint -----------------------------------------------------------------------------------

func _on_paint_picked(idx: int) -> void:
	if model == null or not model.design.parts.has(uid):
		return
	_self_edit = true
	var ok := model.set_paint(uid, idx)
	_self_edit = false
	if not ok:
		return
	for i in _paint_buttons.size():
		BuilderTheme.style_swatch_button(_paint_buttons[i], BuilderTheme.swatch_color(i), i == idx, 26)
	if _paint_label != null:
		_paint_label.text = BuilderTheme.PAINT_NAMES[clampi(idx, 0, BuilderTheme.PAINT_COUNT - 1)]
