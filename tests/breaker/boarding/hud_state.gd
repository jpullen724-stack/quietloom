extends RefCounted
## Breaker: HUD and state sanity after 200 random transitions (attack 6 of the boarding /
## transitions brief). Seed 20261216; every transition ends with:
##  - one valid Player.state and matching Game.player_mode,
##  - ScreenManager open screen matching MENU/BUILDER and nothing open in PILOT / ON_FOOT,
##  - get_tree().paused true exactly in MENU/BUILDER/DEAD or during pause-and-aim,
##  - HUD panel selection (pilot vs on-foot vs death overlay) consistent with the mode, with the
##    helper functions the HUD uses to pick its panels,
##  - a valid camera target (never freed) and a character parented to a live vessel,
##  - OS mouse visibility: Hud._update_os_cursor() returns early on headless, so the expected
##    hidden/visible decision is recomputed from its rule and recorded (cannot be exercised headless).

const Harness := preload("res://tests/breaker/boarding/harness.gd")
const SEED := 20261216
const COUNT := 200

var h: Harness

func run(t: TestCtx) -> void:
	h = Harness.new(t, "hud_state")
	await h.boot()
	var p := h.player()
	var rng := h.rng(SEED)
	var counts: Dictionary = {}
	var states_seen: Dictionary = {}
	var fails: Array[String] = []
	var total := 0
	var ui0 := Game.ui as ScreenManager
	if ui0 != null:
		var names: Array = ui0.screen_names()
		names.sort()
		h.t.eq(names, ["builder", "pause"], "this build has no inventory screen: registered screens are only builder + pause")
	# Stable initial state.
	await h.fresh_player_ship(ExampleDesigns.starter_ship())
	await h.t.step(2)
	var cursor_rule_checks := 0
	var menu_from_onfoot_with_ship := 0
	for step_i in COUNT:
		if p.state == Player.State.DEAD and not h.t.tree.paused:
			# Defensive: a dead player without a pause would break every later action; log and respawn.
			fails.append("iter %d seed=%d DEAD state but tree not paused" % [step_i, SEED])
			p.respawn()
			await h.t.step(4)
		var action := _pick_action(p, rng)
		counts[action] = int(counts.get(action, 0)) + 1
		await _do_action(action, rng, step_i)
		# --- state + HUD sanity after the transition ---
		total += 1
		states_seen[p.state] = int(states_seen.get(p.state, 0)) + 1
		if p.state == Player.State.MENU and p.vessel != null and is_instance_valid(p.vessel) and p.vessel.interior_visible == false:
			# paused from ON_FOOT: HUD would draw the pilot panels behind the full-screen menu
			if p.onfoot != null and p.onfoot.character != null and is_instance_valid(p.onfoot.character):
				menu_from_onfoot_with_ship += 1
		var errs := _check_config(step_i, action)
		for e: String in errs:
			if fails.size() < 25:
				fails.append(e)
		# Camera / character / vessel invariants (uses the harness invariant checks).
		if not h.check_invariants("iter %d (%s)" % [step_i, action]):
			if fails.size() < 25:
				fails.append("iter %d seed=%d action=%s: harness invariant failed (state=%d mode=%d)" % [step_i, SEED, action, p.state, Game.player_mode])
		# OS cursor decision rule (what Hud._update_os_cursor would do off-headless).
		if DisplayServer.get_name() == "headless":
			var v := h.player().vessel if (p.vessel != null and is_instance_valid(p.vessel)) else null
			var want_hidden: bool = ((v != null and Game.player_mode == C.PM_PILOT) or (Game.player_mode == C.PM_ON_FOOT and p != null))
			want_hidden = want_hidden and not h.t.tree.paused
			# In DEAD the HUD only draws toasts; all other modes follow the rule above.
			var cursor_ok: bool = (want_hidden == false) if p.state == Player.State.DEAD else true
			if p.state == Player.State.DEAD and p.vessel != null and is_instance_valid(p.vessel) and p.vessel.design != null:
				# Player.vessel may still be valid right after death; mode is PM_MENU so want_hidden is false.
				cursor_ok = want_hidden == false
			cursor_rule_checks += 1
			if not cursor_ok:
				if fails.size() < 25:
					fails.append("iter %d seed=%d action=%s: cursor rule mismatch state=%d mode=%d" % [step_i, SEED, action, p.state, Game.player_mode])
	# --- final report ---
	var keys: Array = counts.keys()
	keys.sort()
	var cnt_parts: Array[String] = []
	for k_v: Variant in keys:
		cnt_parts.append("%s=%d" % [str(k_v), int(counts[k_v])])
	var state_parts: Array[String] = []
	for st_v: Variant in states_seen:
		state_parts.append("state%d=%d" % [int(st_v), int(states_seen[st_v])])
	print("   [hud_state] seed=%d iterations=%d post-transition states: %s" % [SEED, total, ", ".join(state_parts)])
	print("   [hud_state] seed=%d iterations=%d actions: %s" % [SEED, total, ", ".join(cnt_parts)])
	print("   [hud_state] cursor-rule checks=%d (headless: Hud._update_os_cursor returns early, Input.mouse_mode untouched=%d) menu-from-onfoot-with-vessel=%d" % [cursor_rule_checks, Input.get_mouse_mode(), menu_from_onfoot_with_ship])
	h.t.eq(total, COUNT, "ran all %d random transitions (seed %d)" % [COUNT, SEED])
	h.t.eq(fails.size(), 0, "seed=%d: every transition keeps Player.state / player_mode / pause / UI / HUD panels consistent (failures: %s)" % [SEED, str(fails)])
	h.t.eq(states_seen.size(), 5, "random walk visited all 5 Player states after transitions (seed %d: %s)" % [SEED, str(states_seen)])
	h.t.gt(float(int(counts.get("dock_complete", 0))), 3.0, "random walk exercised docking (seed %d)" % SEED)
	h.t.gt(float(int(counts.get("undock", 0))), 1.0, "random walk exercised undocking (seed %d)" % SEED)
	h.t.gt(float(int(counts.get("leave", 0))), 3.0, "random walk exercised leaving the cockpit (seed %d)" % SEED)
	h.t.gt(float(int(counts.get("sit", 0))), 3.0, "random walk exercised sitting at the helm (seed %d)" % SEED)
	h.t.gt(float(int(counts.get("pause_open", 0))), 5.0, "random walk exercised the pause menu (seed %d)" % SEED)
	h.t.gt(float(int(counts.get("builder_open", 0))), 2.0, "random walk exercised the builder (seed %d)" % SEED)
	h.t.gt(float(int(counts.get("builder_save", 0))), 2.0, "random walk exercised builder save/rebuild (seed %d)" % SEED)
	h.t.gt(float(int(counts.get("pause_aim", 0))), 2.0, "random walk exercised pause-and-aim on foot (seed %d)" % SEED)
	h.t.gt(float(int(counts.get("respawn", 0))), 2.0, "random walk exercised death and respawn (seed %d)" % SEED)
	await h.shutdown()

# --- checks ----------------------------------------------------------------------------------

func _check_config(i: int, action: String) -> Array[String]:
	var errs: Array[String] = []
	var p := h.player()
	var prefix := "iter %d seed=%d action=%s: " % [i, SEED, action]
	var want_mode := -1
	match p.state:
		Player.State.PILOT:
			want_mode = C.PM_PILOT
		Player.State.ON_FOOT:
			want_mode = C.PM_ON_FOOT
		Player.State.MENU:
			want_mode = C.PM_MENU
		Player.State.BUILDER:
			want_mode = C.PM_BUILDER
		Player.State.DEAD:
			want_mode = C.PM_MENU
		_:
			errs.append(prefix + "invalid Player.state %d" % p.state)
	if want_mode >= 0 and Game.player_mode != want_mode:
		errs.append(prefix + "player_mode %d does not match state %d (want %d)" % [Game.player_mode, p.state, want_mode])
	# Pause state.
	var pa: PauseAim = p.pause_aim
	var aiming: bool = pa != null and is_instance_valid(pa) and (pa.active or pa.executing)
	var want_paused: bool = p.state in [Player.State.MENU, Player.State.BUILDER, Player.State.DEAD] or (p.state == Player.State.ON_FOOT and pa != null and pa.active)
	if h.t.tree.paused != want_paused:
		errs.append(prefix + "tree.paused=%s but state=%d pause_aim.active=%s" % [str(h.t.tree.paused), p.state, str(pa.active if pa != null else false)])
	# Screen manager consistency.
	var ui := Game.ui as ScreenManager
	if ui != null:
		var pause_open: bool = ui.is_open("pause")
		var builder_open: bool = ui.is_open("builder")
		if p.state == Player.State.MENU and not pause_open:
			errs.append(prefix + "state MENU but the pause screen is not open")
		if p.state == Player.State.BUILDER and not builder_open:
			errs.append(prefix + "state BUILDER but the builder screen is not open")
		if p.state in [Player.State.PILOT, Player.State.ON_FOOT, Player.State.DEAD] and ui.open_count() != 0:
			errs.append(prefix + "state %d but %d screen(s) still open" % [p.state, ui.open_count()])
	# HUD panel selection (same predicates Hud._draw uses).
	var hud := Game.hud as Hud
	if hud == null:
		errs.append(prefix + "HUD missing")
	else:
		var defer: bool = p.state == Player.State.DEAD
		var want_onfoot_panels: bool = Game.player_mode == C.PM_ON_FOOT and not defer
		var want_pilot_panels: bool = Game.player_mode != C.PM_ON_FOOT and not defer
		var ofp := hud._onfoot_player()
		var hv := hud._current_vessel()
		if Game.player_mode == C.PM_ON_FOOT:
			if ofp == null:
				errs.append(prefix + "mode ON_FOOT but HUD finds no OnFootPlayer")
			elif p.character != null and is_instance_valid(p.character) and ofp.character != p.character:
				errs.append(prefix + "HUD on-foot character is not Player.character")
		if want_onfoot_panels and hud._onfoot_character() == null:
			errs.append(prefix + "on-foot panels selected but HUD has no valid character")
		if want_pilot_panels and p.state != Player.State.ON_FOOT and hv == null:
			errs.append(prefix + "pilot panels selected but HUD._current_vessel() is null (state %d)" % p.state)
		if p.state == Player.State.PILOT and hv != p.vessel:
			errs.append(prefix + "PILOT but HUD._current_vessel() != Player.vessel")
		if not is_finite(hud.detection_level) or hud.detection_level < -0.0001 or hud.detection_level > 1.0001:
			errs.append(prefix + "HUD detection_level out of 0..1 (%s)" % str(hud.detection_level))
	# Character / vessel references.
	if p.character != null and not is_instance_valid(p.character):
		errs.append(prefix + "Player.character is a freed reference")
	if p.vessel != null and not is_instance_valid(p.vessel):
		errs.append(prefix + "Player.vessel is a freed reference")
	if p.state == Player.State.ON_FOOT:
		var ch: Character = p.character
		if ch == null or not is_instance_valid(ch):
			errs.append(prefix + "ON_FOOT without a valid character")
		elif ch.get_parent() != ch.vessel and ch.get_parent() != h.world():
			errs.append(prefix + "ON_FOOT character parent is %s" % str(ch.get_parent()))
		elif ch.vessel == null or not is_instance_valid(ch.vessel):
			errs.append(prefix + "ON_FOOT character has no live vessel")
		elif ch.vessel.interior_visible != true:
			errs.append(prefix + "ON_FOOT character's vessel interior is not visible")
	return errs

# --- random action selection / execution -----------------------------------------------------

func _pick_action(p: Player, rng: RandomNumberGenerator) -> String:
	var r := rng.randf()
	match p.state:
		Player.State.PILOT:
			if p.boarding != null and p.boarding.is_docking():
				return "dock_wait"
			if r < 0.12: return "dock_complete"
			if r < 0.16: return "dock_pause_mid"
			if r < 0.19: return "dock_destroy_target_mid"
			if r < 0.23: return "dock_builder_mid"
			if r < 0.45: return "leave"
			if r < 0.55: return "pause_open"
			if r < 0.67: return "builder_open"
			if r < 0.73: return "undock"
			if r < 0.77: return "ship_destroy"
			return "thrust"
		Player.State.ON_FOOT:
			if r < 0.24: return "sit"
			if r < 0.42: return "walk"
			if r < 0.52: return "fire"
			if r < 0.62: return "pause_open"
			if r < 0.72: return "builder_blocked"
			if r < 0.87: return "pause_aim"
			if r < 0.93: return "onfoot_die"
			return "walk"
		Player.State.MENU:
			return "menu_close"
		Player.State.BUILDER:
			if r < 0.5: return "builder_save"
			return "builder_close"
		Player.State.DEAD:
			return "respawn"
	return "thrust"

func _clear_input() -> void:
	for a: String in ["interact", "undock", "pause", "builder", "move_left", "move_right", "move_up", "move_down", "fire", "thrust_fwd", "pause_aim", "gadget", "melee"]:
		Input.action_release(a)

func _spawn_pair() -> Array:
	var p := h.player()
	var a := await h.fresh_player_ship(ExampleDesigns.starter_ship())
	a.global_transform = Transform2D(0.0, Vector2(-198.0, -160.0))
	a.linear_velocity = Vector2.ZERO
	a.angular_velocity = 0.0
	a.reset_physics_interpolation()
	var b := await h.spawn_vessel(ExampleDesigns.starter_ship(), Transform2D(PI, Vector2(300.0, 0.0)), C.TEAM_PIRATE)
	await h.t.step(3)
	return [a, b]

func _destroy_all(v: Vessel) -> void:
	var guard := 0
	while is_instance_valid(v) and not v.is_queued_for_deletion() and v.design != null and v.design.parts.size() > 0 and guard < 100:
		guard += 1
		v.destroy_part(int(v.design.parts.keys()[0]), "test")

func _do_action(action: String, rng: RandomNumberGenerator, iter: int) -> void:
	var p := h.player()
	_clear_input()
	match action:
		"dock_complete", "dock_pause_mid", "dock_destroy_target_mid", "dock_builder_mid":
			var pair := await _spawn_pair()
			var a: Vessel = pair[0]
			var b: Vessel = pair[1]
			var started: bool = p.boarding.begin_dock(b, p.boarding.candidate)
			if not started:
				return
			if action == "dock_complete":
				await h.t.step(72)
			elif action == "dock_pause_mid":
				await h.t.step(12)
				Input.action_press("pause")
				await h.t.step(2)
				Input.action_release("pause")
				await h.t.step(3)
				if Game.ui != null and is_instance_valid(Game.ui):
					(Game.ui as ScreenManager).close_all()
				await h.t.step(3)
				await h.t.step(72)
			elif action == "dock_destroy_target_mid":
				await h.t.step(12)
				_destroy_all(b)
				await h.t.step(4)
			elif action == "dock_builder_mid":
				await h.t.step(12)
				Input.action_press("builder")
				await h.t.step(2)
				Input.action_release("builder")
				await h.t.step(2)
				if Game.ui != null and is_instance_valid(Game.ui):
					(Game.ui as ScreenManager).close_all()
				await h.t.step(3)
				await h.t.step(72)
		"dock_wait":
			await h.t.step(72)
		"docked_leave_then_actions":
			pass
		"leave":
			# Make sure F leaves the cockpit instead of starting a dock: stay clear of other ships.
			if p.boarding != null and p.boarding.has_candidate():
				var pv: Vessel = p.vessel
				pv.global_transform = Transform2D(pv.global_transform.get_rotation(), pv.global_transform.origin + Vector2(900.0, 0.0))
				pv.reset_physics_interpolation()
				await h.t.step(3)
			Input.action_press("interact")
			await h.t.step(2)
			Input.action_release("interact")
			await h.t.step(3)
		"pause_open":
			Input.action_press("pause")
			await h.t.step(2)
			Input.action_release("pause")
			await h.t.step(2)
		"builder_open":
			Input.action_press("builder")
			await h.t.step(2)
			Input.action_release("builder")
			await h.t.step(2)
		"builder_blocked":
			var scr: Node = p.open_builder()
			await h.t.step(2)
			if scr != null:
				# Unexpectedly opened from ON_FOOT; close so the next check is still meaningful.
				(Game.ui as ScreenManager).close_all()
				await h.t.step(2)
		"builder_save_direct":
			pass
		"undock":
			if Boarding.is_docked(p.vessel):
				Input.action_press("undock")
				await h.t.step(36)
				Input.action_release("undock")
				await h.t.step(2)
			else:
				# Not docked: holding U does nothing harmful.
				await h.t.step(2)
		"ship_destroy":
			if p.vessel != null and is_instance_valid(p.vessel) and p.boarding != null and p.boarding.is_docking():
				p.boarding.abort_dock()
			_destroy_all(p.vessel)
			await h.t.step(4)
		"thrust":
			Input.action_press("thrust_fwd")
			await h.t.step(8)
			Input.action_release("thrust_fwd")
			await h.t.step(1)
		"sit":
			var ch: Character = p.character
			if ch != null and is_instance_valid(ch) and ch.vessel != null and is_instance_valid(ch.vessel):
				var inter: ShipInterior = ch.vessel.get_interior()
				if inter != null and not OnFootPlayer.find_helm_prop(inter).is_empty():
					h.place(ch, ch.vessel, OnFootPlayer.helm_stand_spot(inter))
					await h.t.step(2)
					Input.action_press("interact")
					await h.t.step(2)
					Input.action_release("interact")
					await h.t.step(3)
		"walk":
			var dirs := ["move_left", "move_right", "move_up", "move_down"]
			var d: String = dirs[rng.randi_range(0, dirs.size() - 1)]
			Input.action_press(d)
			await h.t.step(10)
			Input.action_release(d)
			await h.t.step(2)
		"fire":
			Input.action_press("fire")
			await h.t.step(2)
			Input.action_release("fire")
			await h.t.step(2)
		"pause_aim":
			Input.action_press("pause_aim")
			await h.t.step(2)
			Input.action_release("pause_aim")
			await h.t.step(1)
			var pa: PauseAim = p.pause_aim
			if pa != null and pa.active:
				var ch2: Character = p.character
				if ch2 != null and is_instance_valid(ch2) and ch2.vessel != null and is_instance_valid(ch2.vessel):
					p.onfoot.set_aim_override_world(ch2.world_pos() + Vector2(30.0, 0.0))
					pa.queue_shot_at(ch2.world_pos() + Vector2(30.0, 0.0))
				Input.action_press("pause_aim")
				await h.t.step(2)
				Input.action_release("pause_aim")
				await h.t.step(1)
				var guard := 0
				while pa != null and (pa.executing or pa.active) and guard < 120:
					guard += 1
					await h.t.step(1)
				if p.onfoot != null and is_instance_valid(p.onfoot):
					p.onfoot.clear_aim_override()
			else:
				# Could not aim (stunned / dead / not on foot): make sure nothing is stuck paused.
				if p.pause_aim != null and is_instance_valid(p.pause_aim):
					p.pause_aim.cancel_all()
		"onfoot_die":
			var ch3: Character = p.character
			if ch3 != null and is_instance_valid(ch3):
				ch3.take_damage(999.0, "kinetic")
			await h.t.step(3)
		"menu_close":
			if Game.ui != null and is_instance_valid(Game.ui):
				(Game.ui as ScreenManager).close_all()
			await h.t.step(3)
		"builder_save", "builder_close":
			var ui := Game.ui as ScreenManager
			if ui == null or not ui.is_open("builder"):
				if ui != null:
					ui.close_all()
				await h.t.step(2)
				return
			if action == "builder_save":
				var top: Node = ui.top()
				var d := ExampleDesigns.starter_ship()
				d.name = "Random Walk Rebuild %d" % iter
				if top != null and top.has_signal("closed"):
					top.emit_signal("closed", {"saved": true, "design": d})
			else:
				ui.close_all()
			await h.t.step(4)
		"respawn":
			p.respawn()
			await h.t.step(4)
		_:
			await h.t.step(1)
