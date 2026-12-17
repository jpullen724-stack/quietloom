class_name BuilderTheme
extends RefCounted
## Shared look & feel helpers for the builder screen: palette, theme factory and text formatting.

# Warm salvager-datapad palette (matches UiTheme): ink/umber plates, bone text, amber primary.
const BG_DARK := Color(0.050, 0.040, 0.031, 0.97)
const BG_PANEL := Color(0.102, 0.082, 0.063, 0.975)
const BG_PANEL_LIGHT := Color(0.133, 0.106, 0.078, 0.98)
const BG_INPUT := Color(0.062, 0.050, 0.038, 0.96)
const BORDER := Color(0.74, 0.58, 0.38, 0.42)
const BORDER_LIGHT := Color(0.95, 0.86, 0.70, 0.55)
const ACCENT := Color(1.0, 0.702, 0.278)        # amber primary accent
const ACCENT_DARK := Color(0.38, 0.265, 0.105)
const ACCENT_HOVER := Color(1.0, 0.82, 0.54)
const TEXT := Color(0.949, 0.918, 0.847)
const TEXT_DIM := Color(0.725, 0.671, 0.576)
const TEXT_FAINT := Color(0.49, 0.443, 0.369)
const AMBER := Color(1.0, 0.702, 0.278)
const AMBER_DIM := Color(0.38, 0.265, 0.105)
const RED := Color(1.0, 0.416, 0.361)
const RED_DIM := Color(0.26, 0.09, 0.078)
const GREEN := Color(0.50, 0.88, 0.63)
const BLUE := Color(0.50, 0.73, 0.92)

## Must mirror Art.paint_color(i) (the baked hull paint palette used by the flying vessel).
const PAINT_NAMES: Array[String] = ["Default", "Blue", "Red", "Green", "Violet", "Onyx", "Grey", "Gold"]
const PAINT_COLORS: Array[Color] = [
	Color(0.86, 0.95, 0.92),
	Color(0.36, 0.62, 0.92),
	Color(0.86, 0.27, 0.23),
	Color(0.62, 0.78, 0.31),
	Color(0.62, 0.44, 0.88),
	Color(0.24, 0.22, 0.25),
	Color(0.72, 0.74, 0.78),
	Color(0.96, 0.77, 0.32),
]
const PAINT_COUNT := 8

# --- colours ---------------------------------------------------------------------------------

## Swatch colour for part paint index i (0 = unpainted default, 1..7 = Art.paint_color(i)).
static func swatch_color(idx: int) -> Color:
	if idx <= 0:
		return Color(0.9, 0.94, 0.96)
	return paint_color(idx)

static func paint_color(idx: int) -> Color:
	if idx <= 0:
		return Color.WHITE
	if Art.has_method("paint_color"):
		var c: Variant = Art.call("paint_color", idx)
		if c is Color:
			return c
	return PAINT_COLORS[posmod(idx, PAINT_COLORS.size())]

static func channel_color(ch: String) -> Color:
	if ch.is_empty():
		return TEXT_DIM
	var h: int = absi(hash(ch))
	return Color.from_hsv(float(h % 360) / 360.0, 0.62, 1.0)

# --- style boxes -----------------------------------------------------------------------------

static func box(bg: Color, border: Color = Color(0, 0, 0, 0), border_w: int = 0, radius: int = 4, mx: int = 8, my: int = 5) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.border_color = border
	sb.set_border_width_all(border_w)
	sb.set_corner_radius_all(clampi(radius, 0, 2))
	sb.content_margin_left = float(mx)
	sb.content_margin_right = float(mx)
	sb.content_margin_top = float(my)
	sb.content_margin_bottom = float(my)
	sb.anti_aliasing = false
	return sb

static func panel_box(bg: Color = BG_PANEL, border: Color = BORDER, radius: int = 6, margin: int = 10) -> StyleBoxFlat:
	return box(bg, border, 1, radius, margin, margin)

static func _style_buttons(th: Theme, type_name: String) -> void:
	th.set_stylebox("normal", type_name, box(Color(0.098, 0.133, 0.184), BORDER, 1, 4, 10, 5))
	th.set_stylebox("hover", type_name, box(Color(0.133, 0.192, 0.263), ACCENT, 1, 4, 10, 5))
	th.set_stylebox("pressed", type_name, box(Color(0.09, 0.28, 0.27), ACCENT, 1, 4, 10, 5))
	th.set_stylebox("disabled", type_name, box(Color(0.071, 0.09, 0.122), Color(0.11, 0.15, 0.2), 1, 4, 10, 5))
	th.set_stylebox("focus", type_name, box(Color(0, 0, 0, 0), ACCENT, 1, 4, 10, 5))
	th.set_color("font_color", type_name, TEXT)
	th.set_color("font_hover_color", type_name, Color(1, 1, 1))
	th.set_color("font_pressed_color", type_name, Color(1, 1, 1))
	th.set_color("font_focus_color", type_name, TEXT)
	th.set_color("font_disabled_color", type_name, Color(0.42, 0.48, 0.56))
	th.set_color("icon_normal_color", type_name, TEXT)
	th.set_color("icon_disabled_color", type_name, Color(0.42, 0.48, 0.56))
	th.set_font_size("font_size", type_name, 15)

static func make_theme() -> Theme:
	var th := Theme.new()
	th.default_font_size = 15
	th.default_font = UiTheme.font(false)
	# Buttons & option buttons
	_style_buttons(th, "Button")
	_style_buttons(th, "OptionButton")
	_style_buttons(th, "MenuButton")
	th.set_color("font_color", "Label", TEXT)
	th.set_font_size("font_size", "Label", 15)
	# Line edits
	var le_normal := box(BG_INPUT, BORDER, 1, 4, 8, 5)
	var le_focus := box(BG_INPUT, ACCENT, 1, 4, 8, 5)
	th.set_stylebox("normal", "LineEdit", le_normal)
	th.set_stylebox("focus", "LineEdit", le_focus)
	th.set_stylebox("read_only", "LineEdit", box(Color(0.06, 0.075, 0.1), BORDER, 1, 4, 8, 5))
	th.set_color("font_color", "LineEdit", TEXT)
	th.set_color("font_placeholder_color", "LineEdit", TEXT_FAINT)
	th.set_color("caret_color", "LineEdit", ACCENT)
	th.set_color("selection_color", "LineEdit", Color(0.184, 0.761, 0.690, 0.35))
	th.set_font_size("font_size", "LineEdit", 15)
	# Text edits
	th.set_stylebox("normal", "TextEdit", box(BG_INPUT, BORDER, 1, 4, 8, 6))
	th.set_stylebox("focus", "TextEdit", box(BG_INPUT, ACCENT, 1, 4, 8, 6))
	th.set_stylebox("read_only", "TextEdit", box(Color(0.05, 0.065, 0.09), BORDER, 1, 4, 8, 6))
	th.set_color("font_color", "TextEdit", TEXT)
	th.set_color("font_readonly_color", "TextEdit", TEXT_DIM)
	th.set_color("caret_color", "TextEdit", ACCENT)
	th.set_color("selection_color", "TextEdit", Color(0.184, 0.761, 0.690, 0.35))
	th.set_font_size("font_size", "TextEdit", 14)
	# Check boxes / buttons
	for cb_type: String in ["CheckBox", "CheckButton"]:
		th.set_color("font_color", cb_type, TEXT)
		th.set_color("font_hover_color", cb_type, Color(1, 1, 1))
		th.set_color("font_pressed_color", cb_type, TEXT)
		th.set_color("font_hover_pressed_color", cb_type, Color(1, 1, 1))
		th.set_color("font_focus_color", cb_type, TEXT)
		th.set_font_size("font_size", cb_type, 15)
		th.set_stylebox("normal", cb_type, StyleBoxEmpty.new())
		th.set_stylebox("hover", cb_type, StyleBoxEmpty.new())
		th.set_stylebox("pressed", cb_type, StyleBoxEmpty.new())
		th.set_stylebox("hover_pressed", cb_type, StyleBoxEmpty.new())
		th.set_stylebox("focus", cb_type, StyleBoxEmpty.new())
	# Panels
	th.set_stylebox("panel", "PanelContainer", panel_box(BG_PANEL, BORDER, 6, 10))
	th.set_stylebox("panel", "Panel", panel_box(BG_PANEL, BORDER, 6, 10))
	# Popup menus (OptionButton dropdowns)
	th.set_stylebox("panel", "PopupMenu", box(Color(0.063, 0.086, 0.125, 0.98), BORDER_LIGHT, 1, 5, 4, 4))
	th.set_stylebox("hover", "PopupMenu", box(Color(0.09, 0.28, 0.27), ACCENT, 1, 3, 6, 4))
	th.set_color("font_color", "PopupMenu", TEXT)
	th.set_color("font_hover_color", "PopupMenu", Color(1, 1, 1))
	th.set_color("font_disabled_color", "PopupMenu", TEXT_FAINT)
	th.set_font_size("font_size", "PopupMenu", 15)
	th.set_constant("v_separation", "PopupMenu", 6)
	# Scrollbars
	for sb_type: String in ["VScrollBar", "HScrollBar"]:
		th.set_stylebox("scroll", sb_type, box(Color(0.04, 0.055, 0.08, 0.7), Color(0, 0, 0, 0), 0, 4, 3, 3))
		th.set_stylebox("grabber", sb_type, box(Color(0.22, 0.33, 0.42, 0.9), Color(0, 0, 0, 0), 0, 4, 3, 3))
		th.set_stylebox("grabber_highlight", sb_type, box(Color(0.26, 0.62, 0.58, 0.95), Color(0, 0, 0, 0), 0, 4, 3, 3))
		th.set_stylebox("grabber_pressed", sb_type, box(ACCENT, Color(0, 0, 0, 0), 0, 4, 3, 3))
	# Rich text
	th.set_color("default_color", "RichTextLabel", TEXT)
	th.set_font_size("normal_font_size", "RichTextLabel", 14)
	th.set_font_size("bold_font_size", "RichTextLabel", 15)
	# SpinBox
	th.set_color("font_color", "SpinBox", TEXT)
	# Separators
	th.set_stylebox("separator", "HSeparator", box(Color(0.16, 0.24, 0.32, 0.7), Color(0, 0, 0, 0), 0, 0, 0, 1))
	th.set_constant("separation", "HSeparator", 8)
	return th

static func style_accent_button(b: Button, font_size: int = 15) -> void:
	b.add_theme_stylebox_override("normal", box(Color(0.14, 0.54, 0.49), Color(0.3, 0.86, 0.78), 1, 4, 12, 6))
	b.add_theme_stylebox_override("hover", box(Color(0.19, 0.68, 0.62), Color(0.55, 0.95, 0.88), 1, 4, 12, 6))
	b.add_theme_stylebox_override("pressed", box(Color(0.10, 0.42, 0.39), ACCENT, 1, 4, 12, 6))
	b.add_theme_stylebox_override("disabled", box(Color(0.09, 0.14, 0.16), Color(0.14, 0.2, 0.22), 1, 4, 12, 6))
	b.add_theme_stylebox_override("focus", box(Color(0, 0, 0, 0), ACCENT_HOVER, 1, 4, 12, 6))
	b.add_theme_color_override("font_color", Color(0.96, 1.0, 0.99))
	b.add_theme_color_override("font_hover_color", Color(1, 1, 1))
	b.add_theme_color_override("font_pressed_color", Color(1, 1, 1))
	b.add_theme_color_override("font_focus_color", Color(0.96, 1.0, 0.99))
	b.add_theme_color_override("font_disabled_color", Color(0.45, 0.55, 0.58))
	b.add_theme_font_size_override("font_size", font_size)

static func style_toggle_button(b: Button, active_color: Color = AMBER) -> void:
	b.add_theme_stylebox_override("normal", box(Color(0.098, 0.133, 0.184), BORDER, 1, 4, 10, 5))
	b.add_theme_stylebox_override("hover", box(Color(0.133, 0.192, 0.263), active_color, 1, 4, 10, 5))
	b.add_theme_stylebox_override("pressed", box(Color(active_color.r * 0.28, active_color.g * 0.28, active_color.b * 0.28, 0.96), active_color, 1, 4, 10, 5))
	b.add_theme_stylebox_override("focus", box(Color(0, 0, 0, 0), active_color, 1, 4, 10, 5))
	b.add_theme_color_override("font_pressed_color", active_color.lightened(0.35))
	b.add_theme_color_override("font_hover_pressed_color", active_color.lightened(0.5))

static func style_swatch_button(b: Button, col: Color, selected: bool, size_px: int = 22) -> void:
	var border_col := Color(1, 1, 1, 0.95) if selected else Color(0.1, 0.12, 0.16, 0.9)
	var bw := 2 if selected else 1
	var sb := box(col, border_col, bw, 4, 0, 0)
	sb.content_margin_left = 0.0
	sb.content_margin_right = 0.0
	sb.content_margin_top = 0.0
	sb.content_margin_bottom = 0.0
	var hover := box(col.lightened(0.15), ACCENT, 2, 4, 0, 0)
	hover.content_margin_left = 0.0
	hover.content_margin_right = 0.0
	hover.content_margin_top = 0.0
	hover.content_margin_bottom = 0.0
	b.add_theme_stylebox_override("normal", sb)
	b.add_theme_stylebox_override("hover", hover)
	b.add_theme_stylebox_override("pressed", hover)
	b.add_theme_stylebox_override("focus", hover)
	b.custom_minimum_size = Vector2(size_px, size_px)
	b.tooltip_text = ""

# --- formatting ------------------------------------------------------------------------------

static func fmt_num(v: float) -> String:
	if not is_finite(v):
		return "-"
	var a := absf(v)
	if a < 0.0005:
		return "0"
	if a >= 1000000.0:
		return "%.2fM" % (v / 1000000.0)
	if a >= 10000.0:
		return "%.1fk" % (v / 1000.0)
	if absf(v - round(v)) < 0.0005:
		return "%d" % int(round(v))
	if a >= 100.0:
		return "%.1f" % v
	if a >= 1.0:
		return "%.2f" % v
	return "%.4f" % v

static func fmt_accel(v: float) -> String:
	if not is_finite(v):
		return "-"
	if absf(v) >= 100.0:
		return "%.1f" % v
	return "%.2f" % v

static func format_cost(cost: Dictionary, max_items: int = 0) -> String:
	if cost.is_empty():
		return "Free"
	var keys: Array = cost.keys()
	keys.sort()
	var parts_out: Array[String] = []
	for i in keys.size():
		var rid := str(keys[i])
		var qty := int(cost[keys[i]])
		if qty == 0:
			continue
		if max_items > 0 and parts_out.size() >= max_items:
			parts_out.append("+%d more" % (keys.size() - i))
			break
		var rd: Dictionary = DB.res(rid)
		var rname := str(rd.get("name", rid))
		parts_out.append("%d %s" % [qty, rname])
	if parts_out.is_empty():
		return "Free"
	return ", ".join(parts_out)

static func cost_credits(cost: Dictionary) -> int:
	var total := 0
	for rid_v: Variant in cost:
		var rid := str(rid_v)
		total += int(DB.res(rid).get("value", 0)) * int(cost[rid_v])
	return total

static func fit_text(font: Font, text: String, font_size: int, max_width: float) -> String:
	if font == null:
		return text
	if font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x <= max_width:
		return text
	var t := text
	while t.length() > 1 and font.get_string_size(t + "…", HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x > max_width:
		t = t.substr(0, t.length() - 1)
	return t + "…"

static func format_duration(seconds: float) -> String:
	var s := maxi(0, int(seconds))
	if s < 60:
		return "%ds ago" % s
	if s < 3600:
		return "%dm ago" % (s / 60)
	if s < 86400:
		return "%dh ago" % (s / 3600)
	return "%dd ago" % (s / 86400)

# --- part descriptions -----------------------------------------------------------------------

## Short placement hint for propulsion parts: embedded omni RCS pushes every way; directional
## thrusters only push along their arrow/facing.
static func thrust_usage_hint(def: Dictionary) -> String:
	if float(def.get("thrust", 0.0)) <= 0.0:
		return ""
	if bool(def.get("omni", false)):
		return "Embedded omnidirectional RCS quad: pushes forward, reverse, left and right."
	return "Directional thruster: pushes only along its arrow/facing - rotate it to cover the direction you need."

## Every notable stat of a part, one "Label: value" line per stat, for tooltips and inspectors.
static func part_stat_lines(def_id: String, def: Dictionary) -> Array[String]:
	var lines: Array[String] = []
	if def.is_empty():
		return lines
	var cost: Dictionary = def.get("cost", {})
	if cost is Dictionary and not (cost as Dictionary).is_empty():
		lines.append("Cost: %s (%d cr)" % [format_cost(cost), cost_credits(cost)])
	lines.append("Mass: %s   HP: %s   Armor: %d%%" % [fmt_num(float(def.get("mass", 0.0))), fmt_num(float(def.get("hp", 0.0))), int(round(float(def.get("armor", 0.0)) * 100.0))])
	var size: Array = def.get("size", [1, 1])
	lines.append("Size: %dx%d   Tier: %d" % [int(size[0]), int(size[1]), int(def.get("tier", 1))])
	var pw := float(def.get("power", 0.0))
	if pw > 0.0:
		lines.append("Power: +%s generated" % fmt_num(pw))
	elif pw < 0.0:
		lines.append("Power: %s drawn" % fmt_num(-pw))
	if def.has("heat") and float(def.get("heat", 0.0)) != 0.0:
		lines.append("Heat: %s/s" % fmt_num(float(def.get("heat", 0.0))))
	if float(def.get("heat_cap", 0.0)) > 0.0:
		lines.append("Heat capacity: %s" % fmt_num(float(def.get("heat_cap", 0.0))))
	if float(def.get("heat_diss", 0.0)) > 0.0:
		lines.append("Heat dissipation: %s/s" % fmt_num(float(def.get("heat_diss", 0.0))))
	if float(def.get("thrust", 0.0)) > 0.0:
		if bool(def.get("omni", false)):
			lines.append("Thrust: %s in all directions (embedded RCS quad, omnidirectional)" % fmt_num(float(def.get("thrust", 0.0))))
		else:
			lines.append("Thrust: %s along its facing/arrow (directional)" % fmt_num(float(def.get("thrust", 0.0))))
	if float(def.get("torque", 0.0)) > 0.0:
		lines.append("Torque: %s" % fmt_num(float(def.get("torque", 0.0))))
	if float(def.get("energy_cap", 0.0)) > 0.0:
		lines.append("Battery: %s" % fmt_num(float(def.get("energy_cap", 0.0))))
	if float(def.get("fuel_cap", 0.0)) > 0.0:
		lines.append("Fuel capacity: %s" % fmt_num(float(def.get("fuel_cap", 0.0))))
	if float(def.get("shield", 0.0)) > 0.0:
		lines.append("Shield: %s (regen %s/s)" % [fmt_num(float(def.get("shield", 0.0))), fmt_num(float(def.get("shield_regen", 0.0)))])
	if float(def.get("cargo", 0.0)) > 0.0:
		lines.append("Cargo: %s" % fmt_num(float(def.get("cargo", 0.0))))
	if float(def.get("sensor", 0.0)) > 0.0:
		lines.append("Sensor range: %s" % fmt_num(float(def.get("sensor", 0.0))))
	if def.has("weapon"):
		var wid := str(def.get("weapon", ""))
		var wd: Dictionary = DB.weapon(wid)
		if not wd.is_empty():
			var wline := "Weapon: %s — %s dmg, %s/s" % [str(wd.get("name", wid)), fmt_num(float(wd.get("dmg", 0.0))), fmt_num(float(wd.get("rate", 0.0)))]
			if int(wd.get("pellets", 1)) > 1:
				wline += ", %d pellets" % int(wd.get("pellets", 1))
			wline += " (%s)" % str(wd.get("type", ""))
			lines.append(wline)
			var extras: Array[String] = []
			if float(wd.get("heat_per_shot", 0.0)) > 0.0:
				extras.append("heat %s/shot" % fmt_num(float(wd.get("heat_per_shot", 0.0))))
			if float(wd.get("energy_per_shot", 0.0)) > 0.0:
				extras.append("energy %s/shot" % fmt_num(float(wd.get("energy_per_shot", 0.0))))
			var ammo_v: Variant = wd.get("ammo", null)
			if ammo_v != null and str(ammo_v) != "":
				extras.append("ammo %s" % str(DB.res(str(ammo_v)).get("name", str(ammo_v))))
			if not extras.is_empty():
				lines.append("  " + ", ".join(extras))
	if float(def.get("tractor", 0.0)) > 0.0:
		lines.append("Tractor strength: %s" % fmt_num(float(def.get("tractor", 0.0))))
	if float(def.get("drill", 0.0)) > 0.0:
		lines.append("Drill: %s" % fmt_num(float(def.get("drill", 0.0))))
	if float(def.get("repair", 0.0)) > 0.0:
		lines.append("Repair rate: %s/s" % fmt_num(float(def.get("repair", 0.0))))
	if int(def.get("crew", 0)) > 0:
		lines.append("Crew capacity: %d" % int(def.get("crew", 0)))
	if int(def.get("hangar", 0)) > 0:
		lines.append("Hangar bays: %d" % int(def.get("hangar", 0)))
	if int(def.get("drones", 0)) > 0:
		lines.append("Drone capacity: %d" % int(def.get("drones", 0)))
	if bool(def.get("factory", false)):
		lines.append("Drone factory: builds drones from blueprints")
	if bool(def.get("dock", false)):
		lines.append("Docking clamp")
	if bool(def.get("airlock", false)):
		lines.append("Airlock")
	if bool(def.get("scoop", false)):
		lines.append("Fuel scoop")
	if float(def.get("warp_range", 0.0)) > 0.0:
		lines.append("Warp range: %s" % fmt_num(float(def.get("warp_range", 0.0))))
	if float(def.get("volatile", 0.0)) > 0.0:
		lines.append("Volatile: explodes for %s when destroyed" % fmt_num(float(def.get("volatile", 0.0))))
	if str(def.get("core", "")) != "":
		lines.append("Core: %s" % str(def.get("core", "")))
	if str(def.get("logic", "")) != "":
		lines.append("Logic node: %s" % str(def.get("logic", "")))
	if str(def.get("service", "")) != "":
		lines.append("Station service: %s" % str(def.get("service", "")))
	if str(def.get("interior", "")) != "" and str(def.get("interior", "")) != "solid":
		lines.append("Interior: %s" % str(def.get("interior", "")))
	return lines

static func part_tooltip_bbcode(def_id: String, def: Dictionary) -> String:
	var out := "[b][color=#ecf3fb]%s[/color][/b]" % str(def.get("name", def_id))
	var tier := int(def.get("tier", 1))
	out += "  [color=#8fa2b8]Tier %d · %s[/color]\n" % [tier, str(def.get("cat", ""))]
	var desc := str(def.get("desc", ""))
	if desc != "":
		out += "[color=#b9c7d6]%s[/color]\n" % desc
	var usage := thrust_usage_hint(def)
	if usage != "":
		out += "[color=#ffd27a]%s[/color]\n" % usage
	out += "\n"
	for line_v: Variant in part_stat_lines(def_id, def):
		var line := str(line_v)
		var idx := line.find(":")
		if idx > 0 and not line.begins_with(" "):
			out += "[color=#8fa2b8]%s[/color][color=#e4edf5]%s[/color]\n" % [line.substr(0, idx + 1), line.substr(idx + 1)]
		else:
			out += "[color=#e4edf5]%s[/color]\n" % line
	return out
