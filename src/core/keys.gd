extends Node
## Input actions and rebinding. Every action in DEFAULTS exists from startup; Settings may override
## the key or mouse button. Bindings use physical key codes, so WASD stays WASD on any layout.

const SLOT_ACTIONS := [
	"part_1", "part_2", "part_3", "part_4", "part_5", "part_6",
	"part_7", "part_8", "part_9", "part_10", "part_11", "part_12",
]

## action -> {key: Key} or {mouse: MouseButton}
const DEFAULTS := {
	"thrust_fwd": {"key": KEY_W},
	"thrust_back": {"key": KEY_S},
	"turn_left": {"key": KEY_A},
	"turn_right": {"key": KEY_D},
	"strafe_left": {"key": KEY_Q},
	"strafe_right": {"key": KEY_E},
	"boost": {"key": KEY_SHIFT},
	"brake": {"key": KEY_SPACE},
	"cruise": {"key": KEY_X},
	"land": {"key": KEY_L},
	"target_next": {"key": KEY_TAB},
	"scan": {"key": KEY_R},
	"move_up": {"key": KEY_W},
	"move_down": {"key": KEY_S},
	"move_left": {"key": KEY_A},
	"move_right": {"key": KEY_D},
	"sprint": {"key": KEY_SHIFT},
	"sneak": {"key": KEY_CTRL},
	"fire": {"mouse": MOUSE_BUTTON_LEFT},
	"aim": {"mouse": MOUSE_BUTTON_RIGHT},
	"melee": {"key": KEY_V},
	"reload": {"key": KEY_R},
	"gadget": {"key": KEY_G},
	"pause_aim": {"key": KEY_SPACE},
	"interact": {"key": KEY_F},
	"undock": {"key": KEY_U},
	"map": {"key": KEY_M},
	"tactical": {"key": KEY_T},
	"inventory": {"key": KEY_I},
	"logbook": {"key": KEY_J},
	"builder": {"key": KEY_B},
	"fleet": {"key": KEY_Y},
	"pause": {"key": KEY_ESCAPE},
	"part_1": {"key": KEY_1},
	"part_2": {"key": KEY_2},
	"part_3": {"key": KEY_3},
	"part_4": {"key": KEY_4},
	"part_5": {"key": KEY_5},
	"part_6": {"key": KEY_6},
	"part_7": {"key": KEY_7},
	"part_8": {"key": KEY_8},
	"part_9": {"key": KEY_9},
	"part_10": {"key": KEY_0},
	"part_11": {"key": KEY_MINUS},
	"part_12": {"key": KEY_EQUAL},
}

var _bound: Dictionary = {}   # action -> {key} | {mouse}

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	reload_bindings()

func reload_bindings() -> void:
	var overrides: Dictionary = Settings.get_value("keybinds")
	_bound.clear()
	for action: String in DEFAULTS:
		var spec: Dictionary = overrides.get(action, DEFAULTS[action])
		if typeof(spec) != TYPE_DICTIONARY or (not spec.has("key") and not spec.has("mouse")):
			spec = DEFAULTS[action]
		_apply(action, spec)

func _apply(action: String, spec: Dictionary) -> void:
	if not InputMap.has_action(action):
		InputMap.add_action(action, 0.2)
	InputMap.action_erase_events(action)
	if spec.has("key"):
		var ev := InputEventKey.new()
		ev.physical_keycode = int(spec["key"]) as Key
		InputMap.action_add_event(action, ev)
	if spec.has("mouse"):
		var mb := InputEventMouseButton.new()
		mb.button_index = int(spec["mouse"]) as MouseButton
		InputMap.action_add_event(action, mb)
	_bound[action] = spec.duplicate()

func rebind(action: String, spec: Dictionary) -> void:
	if not DEFAULTS.has(action):
		return
	# One physical input drives one action: clear it from any other action first.
	for other: String in _bound:
		if other != action and _bound[other] == spec:
			_apply(other, {})
	_apply(action, spec)
	var overrides: Dictionary = Settings.get_value("keybinds")
	overrides[action] = spec
	Settings.data["keybinds"] = overrides
	Settings.save_settings()

func reset_action(action: String) -> void:
	if not DEFAULTS.has(action):
		return
	_apply(action, DEFAULTS[action])
	var overrides: Dictionary = Settings.get_value("keybinds")
	overrides.erase(action)
	Settings.data["keybinds"] = overrides
	Settings.save_settings()

func reset_all() -> void:
	Settings.data["keybinds"] = {}
	Settings.save_settings()
	reload_bindings()

func spec(action: String) -> Dictionary:
	return _bound.get(action, {})

func actions() -> Array:
	return DEFAULTS.keys()

## Human-readable label of the input bound to an action, e.g. "W", "LMB", "Space", "?" .
func label(action: String) -> String:
	var s: Dictionary = spec(action)
	if s.has("key"):
		return OS.get_keycode_string(int(s["key"]) as Key)
	if s.has("mouse"):
		match int(s["mouse"]):
			MOUSE_BUTTON_LEFT:
				return "LMB"
			MOUSE_BUTTON_RIGHT:
				return "RMB"
			MOUSE_BUTTON_MIDDLE:
				return "MMB"
			_:
				return "Mouse %d" % int(s["mouse"])
	return "?"
