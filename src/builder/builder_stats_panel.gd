class_name BuilderStatsPanel
extends PanelContainer
## Live stats panel (right column, top).

const THRUST_COVERAGE_HINT := "RCS quad pushes every direction · directional thrusters push along their arrow/facing."

var _rows: Dictionary = {}
var _thrust_bars: Dictionary = {}
var _thrust_labels: Dictionary = {}
var _thrust_axis_labels: Dictionary = {}
var _cost_label: Label
var _afford_label: Label

func _init() -> void:
	name = "StatsPanel"
	add_theme_stylebox_override("panel", BuilderTheme.panel_box(BuilderTheme.BG_PANEL, BuilderTheme.BORDER, 6, 10))
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_build()

func _build() -> void:
	var root := VBoxContainer.new()
	root.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root.add_theme_constant_override("separation", 3)
	add_child(root)
	root.add_child(_title("STATS"))
	_add_row(root, "mass", "Mass")
	_add_row(root, "accel", "Acceleration fwd")
	_add_row(root, "turn", "Turn acceleration")
	# Embedded thrust coverage: every axis shows live authority or an explicit NO THRUST warning.
	var cov_title := Label.new()
	cov_title.name = "ThrustCoverageTitle"
	cov_title.text = "THRUST COVERAGE"
	cov_title.add_theme_color_override("font_color", BuilderTheme.ACCENT)
	cov_title.add_theme_font_size_override("font_size", 12)
	root.add_child(cov_title)
	var cov_hint := Label.new()
	cov_hint.name = "ThrustCoverageHint"
	cov_hint.text = THRUST_COVERAGE_HINT
	cov_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	cov_hint.add_theme_color_override("font_color", BuilderTheme.TEXT_FAINT)
	cov_hint.add_theme_font_size_override("font_size", 11)
	root.add_child(cov_hint)
	for key: String in ["thrust_fwd", "thrust_back", "thrust_left", "thrust_right"]:
		var hb := HBoxContainer.new()
		hb.name = "ThrustRow_" + key
		hb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		hb.add_theme_constant_override("separation", 6)
		var lbl := Label.new()
		lbl.name = "ThrustAxis_" + key
		lbl.text = _thrust_label(key)
		lbl.custom_minimum_size.x = 62
		lbl.add_theme_color_override("font_color", BuilderTheme.TEXT_DIM)
		lbl.add_theme_font_size_override("font_size", 13)
		hb.add_child(lbl)
		var bar := BuilderBar.new()
		bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		hb.add_child(bar)
		var val := Label.new()
		val.name = "ThrustValue_" + key
		val.custom_minimum_size.x = 72
		val.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		val.add_theme_color_override("font_color", BuilderTheme.TEXT)
		val.add_theme_font_size_override("font_size", 13)
		hb.add_child(val)
		root.add_child(hb)
		_thrust_bars[key] = bar
		_thrust_labels[key] = val
		_thrust_axis_labels[key] = lbl
	_add_row(root, "power", "Power gen / draw")
	_add_row(root, "battery", "Battery")
	_add_row(root, "heat", "Heat cap / dissipation")
	_add_row(root, "shield", "Shield (regen)")
	_add_row(root, "cargo", "Cargo")
	_add_row(root, "fuel", "Fuel")
	_add_row(root, "sensor", "Sensor range")
	_add_row(root, "hp", "Hull HP")
	_add_row(root, "dps", "DPS estimate")
	_add_row(root, "parts", "Part count")
	# Cost block.
	var sep := HSeparator.new()
	sep.custom_minimum_size.y = 6
	root.add_child(sep)
	var cost_hb := HBoxContainer.new()
	root.add_child(cost_hb)
	var cl := Label.new()
	cl.text = "Total cost"
	cl.add_theme_color_override("font_color", BuilderTheme.TEXT_DIM)
	cl.add_theme_font_size_override("font_size", 13)
	cost_hb.add_child(cl)
	_cost_label = Label.new()
	_cost_label.name = "TotalCostLabel"
	_cost_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_cost_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_cost_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_cost_label.add_theme_font_size_override("font_size", 13)
	_cost_label.add_theme_color_override("font_color", BuilderTheme.TEXT)
	cost_hb.add_child(_cost_label)
	_afford_label = Label.new()
	_afford_label.name = "AffordLabel"
	_afford_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_afford_label.add_theme_font_size_override("font_size", 13)
	root.add_child(_afford_label)

func _title(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_color_override("font_color", BuilderTheme.ACCENT)
	l.add_theme_font_size_override("font_size", 14)
	return l

func _thrust_label(key: String) -> String:
	match key:
		"thrust_fwd":
			return "Forward"
		"thrust_back":
			return "Reverse"
		"thrust_left":
			return "Left"
		_:
			return "Right"

func _thrust_axis_word(key: String) -> String:
	match key:
		"thrust_fwd":
			return "forward"
		"thrust_back":
			return "backward"
		"thrust_left":
			return "strafe left"
		_:
			return "strafe right"

func _add_row(parent: Control, key: String, label_text: String) -> void:
	var hb := HBoxContainer.new()
	hb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var lbl := Label.new()
	lbl.text = label_text
	lbl.add_theme_color_override("font_color", BuilderTheme.TEXT_DIM)
	lbl.add_theme_font_size_override("font_size", 13)
	lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hb.add_child(lbl)
	var val := Label.new()
	val.name = "Stat_" + key
	val.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	val.add_theme_color_override("font_color", BuilderTheme.TEXT)
	val.add_theme_font_size_override("font_size", 13)
	hb.add_child(val)
	parent.add_child(hb)
	_rows[key] = val

func _set_row(key: String, text: String, col: Color = BuilderTheme.TEXT) -> void:
	var l: Label = _rows.get(key)
	if l == null:
		return
	l.text = text
	l.add_theme_color_override("font_color", col)

## afford_state: -1 = no economy (free build), 0 = cannot afford, 1 = affordable.
func update_stats(s: Dictionary, afford_state: int) -> void:
	_set_row("mass", BuilderTheme.fmt_num(float(s.get("mass", 0.0))))
	_set_row("accel", "%s px/s²" % BuilderTheme.fmt_accel(float(s.get("accel_fwd", 0.0))))
	_set_row("turn", "%s rad/s²" % BuilderTheme.fmt_accel(float(s.get("turn_accel", 0.0))))
	var tf := float(s.get("thrust_fwd", 0.0))
	var tb := float(s.get("thrust_back", 0.0))
	var tl := float(s.get("thrust_left", 0.0))
	var tr := float(s.get("thrust_right", 0.0))
	var tmax := maxf(maxf(tf, tb), maxf(tl, tr))
	if tmax <= 0.0:
		tmax = 1.0
	var vals := {"thrust_fwd": tf, "thrust_back": tb, "thrust_left": tl, "thrust_right": tr}
	for key_v: Variant in vals:
		var key := str(key_v)
		var v := float(vals[key])
		var missing := v <= 0.0001
		var frac := 0.0 if missing else v / tmax
		var col := BuilderTheme.ACCENT.lerp(BuilderTheme.AMBER, clampf((frac - 0.75) * 2.0, 0.0, 1.0)) if not missing else BuilderTheme.RED
		(_thrust_bars[key] as BuilderBar).set_bar(v if not missing else 0.0, tmax, col)
		var lbl: Label = _thrust_labels[key]
		var axis_lbl: Label = _thrust_axis_labels.get(key)
		if missing:
			lbl.text = "NO THRUST"
			lbl.add_theme_font_size_override("font_size", 12)
			lbl.add_theme_color_override("font_color", BuilderTheme.RED)
			lbl.tooltip_text = "No thruster or RCS quad points %s - this vessel cannot move %s." % [_thrust_axis_word(key), _thrust_axis_word(key)]
			if axis_lbl != null:
				axis_lbl.add_theme_color_override("font_color", Color(BuilderTheme.RED, 0.95))
				axis_lbl.tooltip_text = lbl.tooltip_text
		else:
			lbl.text = BuilderTheme.fmt_num(v)
			lbl.add_theme_font_size_override("font_size", 13)
			lbl.add_theme_color_override("font_color", BuilderTheme.TEXT)
			lbl.tooltip_text = ""
			if axis_lbl != null:
				axis_lbl.add_theme_color_override("font_color", BuilderTheme.TEXT_DIM)
				axis_lbl.tooltip_text = ""
	var gen := float(s.get("power_gen", 0.0))
	var draw := float(s.get("power_draw", 0.0))
	var deficit := draw > gen + 0.0001
	var ptext := "%s / %s" % [BuilderTheme.fmt_num(gen), BuilderTheme.fmt_num(draw)]
	if deficit:
		ptext += "  (-%s)" % BuilderTheme.fmt_num(draw - gen)
	_set_row("power", ptext, BuilderTheme.RED if deficit else BuilderTheme.TEXT)
	_set_row("battery", BuilderTheme.fmt_num(float(s.get("battery", 0.0))))
	_set_row("heat", "%s / %s/s" % [BuilderTheme.fmt_num(float(s.get("heat_cap", 0.0))), BuilderTheme.fmt_num(float(s.get("heat_diss", 0.0)))])
	var sc := float(s.get("shield_cap", 0.0))
	var sr := float(s.get("shield_regen", 0.0))
	_set_row("shield", "%s (%s/s)" % [BuilderTheme.fmt_num(sc), BuilderTheme.fmt_num(sr)])
	_set_row("cargo", BuilderTheme.fmt_num(float(s.get("cargo_cap", 0.0))))
	_set_row("fuel", BuilderTheme.fmt_num(float(s.get("fuel_cap", 0.0))))
	_set_row("sensor", BuilderTheme.fmt_num(float(s.get("sensor_range", 0.0))))
	_set_row("hp", BuilderTheme.fmt_num(float(s.get("hp_total", 0.0))))
	_set_row("dps", BuilderTheme.fmt_num(float(s.get("dps", 0.0))))
	_set_row("parts", str(int(s.get("part_count", 0))))
	var cost: Dictionary = s.get("total_cost", s.get("cost", {})) if s.get("total_cost", null) is Dictionary else {}
	_cost_label.text = BuilderTheme.format_cost(cost)
	if afford_state < 0:
		_afford_label.text = "Free build (no economy attached)"
		_afford_label.add_theme_color_override("font_color", BuilderTheme.TEXT_FAINT)
	elif afford_state == 1:
		_afford_label.text = "You can afford these changes"
		_afford_label.add_theme_color_override("font_color", BuilderTheme.GREEN)
	else:
		_afford_label.text = "Cannot afford these changes"
		_afford_label.add_theme_color_override("font_color", BuilderTheme.RED)

func set_afford_state(state: int, detail: String = "") -> void:
	if state < 0:
		_afford_label.text = "Free build (no economy attached)"
		_afford_label.add_theme_color_override("font_color", BuilderTheme.TEXT_FAINT)
	elif state == 1:
		_afford_label.text = detail if detail != "" else "You can afford these changes"
		_afford_label.add_theme_color_override("font_color", BuilderTheme.GREEN)
	else:
		_afford_label.text = detail if detail != "" else "Cannot afford these changes"
		_afford_label.add_theme_color_override("font_color", BuilderTheme.RED)
