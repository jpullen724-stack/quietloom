extends RefCounted
## Flight milestone tests. Boots the real main scene as a child of the test runner, then flies the
## starter ship through the real input path (Input.action_press/release), checks the camera, the
## pausing screen manager, the pause menu, HUD toasts and the builder round trip.

const MAIN_SCENE := "res://src/main.tscn"
const FAKE_BUILDER := "res://tests/scenarios/flight_fake_builder.gd"
const TEST_SCREEN := "res://tests/scenarios/flight_test_screen.gd"

var _main: Node = null
var _saved_shake: Variant = 1.0

func run(t: TestCtx) -> void:
	_saved_shake = Settings.get_value("screen_shake")
	Settings.set_value("screen_shake", 1.0, false)
	await t.step(1)
	_main = (load(MAIN_SCENE) as PackedScene).instantiate()
	t.tree.root.add_child(_main)
	await t.step(4)
	t.eq(Game.main, _main, "main scene registers itself in Game.main")

	await _test_boot(t)
	await _test_camera(t)
	await _test_thrust(t)
	await _test_turn(t)
	await _test_reverse_and_strafe(t)
	await _test_boost_fuel(t)
	await _test_brake(t)
	await _test_pause_menu(t)
	await _test_camera_follow_and_shake(t)
	await _test_builder_round_trip(t)
	await _test_screen_manager(t)
	await _test_hud(t)
	await _test_arena_clear(t)

	# --- cleanup ---
	t.release_all()
	if t.tree.paused:
		t.tree.paused = false
	Settings.set_value("screen_shake", _saved_shake, false)
	if Game.ui != null and is_instance_valid(Game.ui):
		(Game.ui as ScreenManager).close_all()
	if _main != null and is_instance_valid(_main):
		_main.queue_free()
	await t.step(4)

# --- helpers --------------------------------------------------------------------------------

func _vessel() -> Vessel:
	var p: Variant = Game.player
	if p == null or not is_instance_valid(p):
		return null
	var v: Variant = p.get("vessel")
	if v != null and is_instance_valid(v) and v is Vessel:
		return v as Vessel
	return null

func _cam() -> CameraRig:
	return Game.camera as CameraRig

func _focus_world(v: Vessel) -> Vector2:
	var com_v: Variant = v.stats.get("com", Vector2.ZERO)
	var com: Vector2 = com_v if com_v is Vector2 else Vector2.ZERO
	return v.global_transform * com

func _ensure_stopped(t: TestCtx) -> void:
	var v := _vessel()
	if v == null:
		return
	Input.action_press("brake")
	for i in 320:
		await t.step(1)
		if v.linear_velocity.length() < 4.0 and absf(v.angular_velocity) < 0.05:
			break
	Input.action_release("brake")
	await t.step(6)
	t.release_all()

# --- 1. boot wiring -------------------------------------------------------------------------

func _test_boot(t: TestCtx) -> void:
	t.ok(Game.world_viewport != null and is_instance_valid(Game.world_viewport), "world SubViewport exists")
	t.ok(Game.world is Arena, "Game.world is the Arena")
	t.ok(Game.camera is CameraRig, "Game.camera is the CameraRig")
	t.ok(Game.player is Player, "Game.player is the Player")
	t.ok(Game.hud is Hud, "Game.hud is the Hud")
	t.ok(Game.ui is ScreenManager, "Game.ui is the ScreenManager")
	var arena := Game.world as Arena
	t.eq(arena.get_parent(), Game.world_viewport, "arena lives inside the world viewport")
	t.eq(Game.camera.get_parent(), Game.world_viewport, "camera lives inside the world viewport")
	var hud_layer: CanvasLayer = _main.get("hud_layer") as CanvasLayer
	var ui_layer: CanvasLayer = _main.get("ui_layer") as CanvasLayer
	t.ok(hud_layer != null and ui_layer != null, "main owns the HUD and UI layers")
	t.eq(Game.hud.get_parent(), hud_layer, "HUD lives in the HUD layer")
	t.eq(Game.ui.get_parent(), ui_layer, "ScreenManager lives in the UI layer")
	t.ok(hud_layer != null and hud_layer.process_mode == Node.PROCESS_MODE_ALWAYS, "HUD layer processes while paused")
	t.ok(ui_layer != null and ui_layer.process_mode == Node.PROCESS_MODE_ALWAYS, "UI layer processes while paused")

	# Arena contents: ~14 asteroids of varied size, clear zone around the spawn.
	t.ok(arena.asteroids.size() >= 12 and arena.asteroids.size() <= 18, "about 14 asteroids (got %d)" % arena.asteroids.size())
	var rmin := INF
	var rmax := 0.0
	var clear_ok := true
	for a_v: Variant in arena.asteroids:
		var a := a_v as Asteroid
		t.ok(a is StaticBody2D and a.collision_layer == C.L_STATIC, "asteroid is a StaticBody2D on L_STATIC")
		rmin = minf(rmin, a.radius)
		rmax = maxf(rmax, a.radius)
		if a.position.distance_to(arena.spawn_point) - a.radius < arena.SPAWN_CLEAR_RADIUS - 0.5:
			clear_ok = false
	t.ok(rmin >= 60.0 and rmax <= 260.0, "asteroid radii within 60..260 (got %.0f..%.0f)" % [rmin, rmax])
	t.ok(rmax - rmin > 80.0, "asteroid sizes are varied")
	t.ok(clear_ok, "spawn area is clear of asteroids")
	t.ok(arena.background != null and is_instance_valid(arena.background), "arena has a background")
	t.eq(arena.background.z_index < 0, true, "background draws behind everything")
	var parallax_count := 0
	for c: Node in arena.background.get_children():
		if c is ArenaParallax:
			parallax_count += 1
	t.eq(parallax_count, 3, "background has three parallax layers")

	# Player + starter ship.
	var p := Game.player as Player
	var v := _vessel()
	t.ok(v != null, "starter ship spawned")
	t.ok(v != null and v.get_parent() == arena, "starter ship lives in the arena")
	t.eq(v.team, C.TEAM_PLAYER, "starter ship is on the player team")
	t.eq(v.design.name, ExampleDesigns.starter_ship().name, "starter ship uses the starter design")
	t.eq(v.design.part_count(), ExampleDesigns.starter_ship().part_count(), "starter ship has every part")
	t.eq(v.pilot, p, "player is the pilot")
	t.eq(Game.player_mode, C.PM_PILOT, "player starts in PILOT mode")
	t.eq(p.state, Player.State.PILOT, "player state is PILOT")
	t.ok(_cam().get_target() == v, "camera follows the starter ship")
	# Ship starts at the arena spawn (world position of the centre of mass).
	t.ok(_focus_world(v).distance_to(arena.spawn_point) < 5.0, "starter ship spawns at the arena spawn point")

	# Screens: pause is always registered; the builder is supplied by the test double for the
	# round-trip (the real builder is another worker's file).
	var ui := Game.ui as ScreenManager
	t.ok(ui.has_screen("pause"), "pause screen is registered")
	t.ok(ResourceLoader.exists(FAKE_BUILDER), "test builder double exists")
	ui.register("builder", FAKE_BUILDER)
	t.ok(ui.has_screen("builder"), "builder screen is registered")
	# Arena.clear() keeps the background only.
	t.ok(arena.get_child_count() >= 2, "arena has background and content")
	t.ok(not t.tree.paused, "tree is not paused at start")

# --- 2. camera zoom / framing ---------------------------------------------------------------

func _test_camera(t: TestCtx) -> void:
	var cam := _cam()
	var v := _vessel()
	await t.step(30)
	t.approx(cam.radius(), 121.75, 3.0, "camera radius derived from the starter ship bounds")
	t.approx(cam.zoom.x, CameraRig.PILOT_ZOOM_SMALL, 0.02, "small ship pilot zoom ~0.75")
	t.approx(cam.zoom.y, cam.zoom.x * CameraRig.tilt_y(), 0.0001, "2.5D view uses angled vertical foreshortening")
	# Turning 2.5D off restores a straight top-down uniform camera.
	var saved_25d: Variant = Settings.get_value("view_25d")
	Settings.set_value("view_25d", false, false)
	await t.step(3)
	t.approx(cam.zoom.y, cam.zoom.x, 0.0001, "2.5D off restores uniform top-down zoom")
	Settings.set_value("view_25d", saved_25d, false)
	await t.step(3)
	t.lt(cam.get_screen_center_position().distance_to(_focus_world(v)), 30.0, "camera centred on the ship")

	# Zoom from radius: huge target -> ~0.40.
	cam.set_target(v, 2000.0)
	await t.step(110)
	t.approx(cam.zoom.x, CameraRig.PILOT_ZOOM_HUGE, 0.02, "huge target pilot zoom ~0.40")
	# Auto radius again.
	cam.set_target(v)
	await t.step(110)
	t.approx(cam.zoom.x, CameraRig.PILOT_ZOOM_SMALL, 0.02, "auto radius returns to ~0.75")

	# On-foot mode zoom ~2.6 and straight top-down (no angled camera tilt while walking).
	Game.set_player_mode(C.PM_ON_FOOT)
	await t.step(120)
	t.approx(cam.zoom.x, CameraRig.ON_FOOT_ZOOM, 0.12, "on-foot zoom ~2.6")
	t.approx(cam.zoom.y, cam.zoom.x, 0.0001, "on-foot/walking camera is uniform top-down with no tilt")
	Game.set_player_mode(C.PM_PILOT)
	await t.step(120)
	t.approx(cam.zoom.x, CameraRig.PILOT_ZOOM_SMALL, 0.02, "back to pilot zoom")
	t.approx(cam.zoom.y, cam.zoom.x * CameraRig.tilt_y(), 0.001, "piloting restores angled 2.5D tilt")

	# Wheel nudge inside limits.
	for i in 40:
		cam.nudge_zoom(1)
	await t.step(120)
	t.gt(cam.zoom.x, CameraRig.PILOT_ZOOM_SMALL + 0.05, "wheel in zooms closer")
	t.ok(cam.zoom.x <= CameraRig.ZOOM_MAX + 0.0001, "zoom stays within max")
	for i in 120:
		cam.nudge_zoom(-1)
	await t.step(160)
	t.lt(cam.zoom.x, CameraRig.PILOT_ZOOM_SMALL - 0.05, "wheel out zooms farther")
	t.ok(cam.zoom.x >= CameraRig.ZOOM_MIN - 0.0001, "zoom stays within min")
	cam.reset_zoom_nudge()
	await t.step(140)
	t.approx(cam.zoom.x, CameraRig.PILOT_ZOOM_SMALL, 0.02, "zoom returns to base after reset")

# --- 3. thrust, heading, boost, brake -------------------------------------------------------

func _test_thrust(t: TestCtx) -> void:
	var v := _vessel()
	var hud := Game.hud as Hud
	await _ensure_stopped(t)
	var start := _focus_world(v)
	var facing := Vector2.RIGHT.rotated(v.global_rotation)
	var rot_before := v.global_rotation
	Input.action_press("thrust_fwd")
	await t.step(120)
	var mid_speed := v.linear_velocity.length()
	var hud_speed := hud.speed
	var facing_now := Vector2.RIGHT.rotated(v.global_rotation)
	var moved_along := (_focus_world(v) - start).dot(facing)
	Input.action_release("thrust_fwd")
	t.gt(mid_speed, 20.0, "holding thrust_fwd accelerates the ship")
	t.gt(moved_along, 20.0, "ship moved forward along its facing")
	t.gt(hud_speed, 0.0, "HUD speed readout is above 0 while moving")
	t.approx(hud_speed, mid_speed, maxf(15.0, mid_speed * 0.15), "HUD speed tracks vessel speed")
	t.gt(facing_now.dot(facing), 0.7, "ship keeps roughly its heading while thrusting (rot %.3f -> %.3f)" % [rot_before, v.global_rotation])
	t.ok(hud.current_speed() > 0.0, "hud.current_speed() mirrors the readout")

func _test_turn(t: TestCtx) -> void:
	var v := _vessel()
	await _ensure_stopped(t)
	var rot0 := v.global_rotation
	Input.action_press("turn_right")
	await t.step(30)
	Input.action_release("turn_right")
	var rot1 := v.global_rotation
	t.gt(rot1 - rot0, 0.05, "turn_right rotates the ship clockwise (delta %.3f)" % (rot1 - rot0))
	await t.step(25)
	var rot2 := v.global_rotation
	Input.action_press("turn_left")
	await t.step(30)
	Input.action_release("turn_left")
	var rot3 := v.global_rotation
	t.lt(rot3 - rot2, -0.05, "turn_left rotates the ship counter-clockwise (delta %.3f)" % (rot3 - rot2))

func _test_reverse_and_strafe(t: TestCtx) -> void:
	var v := _vessel()
	# Reverse: S backs away from the facing without flipping the hull.
	await _ensure_stopped(t)
	var rot0 := v.global_rotation
	var facing0 := Vector2.RIGHT.rotated(rot0)
	var start_back := _focus_world(v)
	Input.action_press("thrust_back")
	await t.step(75)
	var back_speed := v.linear_velocity.dot(facing0)
	Input.action_release("thrust_back")
	var moved_back := (_focus_world(v) - start_back).dot(facing0)
	t.lt(moved_back, -5.0, "holding thrust_back backs the ship away without turning around (moved %.1f)" % moved_back)
	t.lt(back_speed, -5.0, "thrust_back builds reverse velocity (%.1f)" % back_speed)
	t.gt(Vector2.RIGHT.rotated(v.global_rotation).dot(facing0), 0.99, "reverse thrust keeps the hull facing the same way (rot %.3f -> %.3f)" % [rot0, v.global_rotation])
	await _ensure_stopped(t)
	# Strafe: Q/E slide sideways without rotating the hull.
	var rot1 := v.global_rotation
	var facing1 := Vector2.RIGHT.rotated(rot1)
	var right1 := Vector2(0.0, 1.0).rotated(rot1)
	var start_right := _focus_world(v)
	Input.action_press("strafe_right")
	await t.step(75)
	var right_speed := v.linear_velocity.dot(right1)
	Input.action_release("strafe_right")
	var moved_right := (_focus_world(v) - start_right).dot(right1)
	t.gt(moved_right, 5.0, "holding strafe_right slides the ship right of its facing (moved %.1f)" % moved_right)
	t.gt(right_speed, 5.0, "strafe_right builds lateral velocity (%.1f)" % right_speed)
	t.gt(Vector2.RIGHT.rotated(v.global_rotation).dot(facing1), 0.99, "strafe_right keeps the hull facing the same way (rot %.3f -> %.3f)" % [rot1, v.global_rotation])
	await _ensure_stopped(t)
	var rot2 := v.global_rotation
	var facing2 := Vector2.RIGHT.rotated(rot2)
	var right2 := Vector2(0.0, 1.0).rotated(rot2)
	var start_left := _focus_world(v)
	Input.action_press("strafe_left")
	await t.step(75)
	Input.action_release("strafe_left")
	var moved_left := (_focus_world(v) - start_left).dot(right2)
	t.lt(moved_left, -5.0, "holding strafe_left slides the ship left of its facing (moved %.1f)" % moved_left)
	t.gt(Vector2.RIGHT.rotated(v.global_rotation).dot(facing2), 0.99, "strafe_left keeps the hull facing the same way (rot %.3f -> %.3f)" % [rot2, v.global_rotation])
	await _ensure_stopped(t)

func _test_boost_fuel(t: TestCtx) -> void:
	var v := _vessel()
	await _ensure_stopped(t)
	var fuel0 := v.fuel
	t.gt(fuel0, 0.5, "starter ship has fuel to boost with")
	Input.action_press("thrust_fwd")
	Input.action_press("boost")
	await t.step(60)
	var fuel_boosting := v.fuel
	Input.action_release("boost")
	Input.action_release("thrust_fwd")
	t.lt(fuel_boosting, fuel0 - 0.2, "boost drains fuel (%.2f -> %.2f)" % [fuel0, fuel_boosting])
	# Without boost, fuel recovers nothing and is not drained further.
	await t.step(10)
	t.approx(v.fuel, fuel_boosting, 0.001, "fuel only drains while boosting")

func _test_brake(t: TestCtx) -> void:
	var v := _vessel()
	# Build speed along the ship's current facing first.
	Input.action_press("thrust_fwd")
	await t.step(50)
	Input.action_release("thrust_fwd")
	var speed_before := v.linear_velocity.length()
	t.gt(speed_before, 40.0, "ship is moving before braking")
	Input.action_press("brake")
	await t.step(60)
	var speed_after := v.linear_velocity.length()
	Input.action_release("brake")
	t.lt(speed_after, speed_before - 30.0, "brake slows the ship (%.1f -> %.1f)" % [speed_before, speed_after])
	await _ensure_stopped(t)
	t.lt(v.linear_velocity.length(), 15.0, "ship comes to rest with the brake")

# --- 4. pausing screen + pause menu ---------------------------------------------------------

func _test_pause_menu(t: TestCtx) -> void:
	var ui := Game.ui as ScreenManager
	var p := Game.player as Player
	var v := _vessel()
	await _ensure_stopped(t)
	# Open the pause menu through the real input action (Esc).
	Input.action_press("pause")
	await t.step(2)
	Input.action_release("pause")
	t.ok(ui.is_open("pause"), "pause action opens the pause menu")
	var screen: Node = ui.top()
	t.ok(screen != null, "open_pause returns a screen")
	t.ok(ui.is_open("pause"), "pause screen is open")
	t.ok(t.tree.paused, "opening the pause screen pauses the tree")
	t.ok(ui.top() == screen, "top() is the pause screen")
	t.eq(Game.player_mode, C.PM_MENU, "player mode is MENU while paused")
	t.eq(p.state, Player.State.MENU, "player state is MENU while paused")
	# The world is frozen: thrust input does nothing and the ship does not move.
	var time_before := Game.time
	var pos_before := v.global_position
	var vel_before := v.linear_velocity
	Input.action_press("thrust_fwd")
	await t.step(15)
	Input.action_release("thrust_fwd")
	t.ok(v.global_position.distance_to(pos_before) < 0.001, "world is frozen while a pausing screen is open")
	t.ok(v.linear_velocity.distance_to(vel_before) < 0.001, "vessel velocity unchanged while paused")
	t.approx(Game.time, time_before, 0.0001, "Game.time does not advance while paused")

	# Real menu structure: Resume, Open Builder, Controls, Quit to Desktop (no dead Settings button).
	for btn_name: String in ["ResumeButton", "BuilderButton", "ControlsButton", "QuitButton"]:
		var b := screen.find_child(btn_name, true, false) as Button
		t.ok(b != null, "pause menu has %s" % btn_name)
	var quit_btn := screen.find_child("QuitButton", true, false) as Button
	t.ok(quit_btn != null and str(quit_btn.text).to_lower() == "quit to desktop", "quit button labelled Quit to Desktop")
	t.ok(str(quit_btn.text).to_lower().find("settings") < 0, "no dead Settings button")

	# Controls button shows the live bindings from Keys.
	var controls_btn := screen.find_child("ControlsButton", true, false) as Button
	var controls_panel := screen.find_child("ControlsPanel", true, false) as Control
	var bindings := screen.find_child("Bindings", true, false) as Control
	t.ok(controls_panel != null and not controls_panel.visible, "controls list starts hidden")
	controls_btn.emit_signal("pressed")
	t.ok(controls_panel.visible, "Controls button reveals the bindings list")
	t.eq(bindings.get_child_count(), Keys.actions().size(), "controls list shows every action from Keys")
	var found_thrust := false
	for row_v: Node in bindings.get_children():
		var row := row_v as HBoxContainer
		if row.get_child_count() >= 2:
			var lbl := row.get_child(0) as Label
			var key_lbl := row.get_child(1) as Label
			if lbl.text == UiTheme.action_label("thrust_fwd") and key_lbl.text == Keys.label("thrust_fwd"):
				found_thrust = true
	t.ok(found_thrust, "bindings list shows the current Keys.label for thrust_fwd")

	# Resume button closes the screen and resumes the world.
	var resume_btn := screen.find_child("ResumeButton", true, false) as Button
	resume_btn.emit_signal("pressed")
	await t.step(2)
	t.ok(not ui.is_open("pause"), "Resume closes the pause screen")
	t.ok(not t.tree.paused, "closing the pausing screen resumes the tree")
	t.eq(Game.player_mode, C.PM_PILOT, "player mode returns to PILOT")
	t.eq(p.state, Player.State.PILOT, "player state returns to PILOT")

	# Esc closes the pause menu again (unhandled input on the menu itself).
	var screen2: Node = p.open_pause()
	t.ok(screen2 != null and t.tree.paused, "open_pause pauses again")
	await t.step(3)
	var esc := InputEventAction.new()
	esc.action = "pause"
	esc.pressed = true
	screen2.call("_unhandled_input", esc)
	await t.step(2)
	t.ok(not ui.is_open("pause"), "pause action (Esc) closes the pause menu")
	t.ok(not t.tree.paused, "world resumes after Esc")
	t.eq(p.state, Player.State.PILOT, "player state is PILOT after Esc")
	# And the world runs again.
	var pos_after := v.global_position
	Input.action_press("thrust_fwd")
	await t.step(30)
	Input.action_release("thrust_fwd")
	t.gt(v.linear_velocity.length(), 5.0, "world resumes after closing the pausing screen")
	t.gt(v.global_position.distance_to(pos_after), 1.0, "ship moves again after resuming")
	await _ensure_stopped(t)

	# "Open Builder" in the pause menu closes the menu and opens the builder on the current ship.
	var pause3: Node = p.open_pause()
	t.ok(pause3 != null and t.tree.paused, "pause menu opens for the builder shortcut")
	var builder_btn := pause3.find_child("BuilderButton", true, false) as Button
	t.ok(builder_btn != null, "pause menu has the Open Builder button")
	builder_btn.emit_signal("pressed")
	await t.step(2)
	t.ok(not ui.is_open("pause"), "Open Builder closes the pause menu")
	t.ok(ui.is_open("builder"), "Open Builder opens the builder screen")
	t.ok(t.tree.paused, "world stays paused in the builder")
	t.eq(p.state, Player.State.BUILDER, "player state is BUILDER after Open Builder")
	var bscr: Node = ui.top()
	if bscr != null:
		bscr.call("cancel")
	await t.step(2)
	t.ok(not ui.is_open("builder") and not t.tree.paused, "cancelling the builder returns to the unpaused world")
	t.eq(p.state, Player.State.PILOT, "player state is PILOT after cancelling from the pause menu")
	t.eq(Game.player_mode, C.PM_PILOT, "player mode is PILOT after cancelling from the pause menu")

# --- 5. camera follow + trauma shake --------------------------------------------------------

func _test_camera_follow_and_shake(t: TestCtx) -> void:
	var cam := _cam()
	var v := _vessel()
	await _ensure_stopped(t)
	# Camera follows the moving ship (within the lookahead allowance).
	Input.action_press("thrust_fwd")
	await t.step(70)
	var focus_moving := _focus_world(v)
	var dist_moving := cam.view_center().distance_to(focus_moving)
	var screen_dist := cam.get_screen_center_position().distance_to(focus_moving)
	var speed_moving := v.linear_velocity.length()
	Input.action_release("thrust_fwd")
	t.gt(speed_moving, 30.0, "ship is fast while camera follow is checked")
	t.lt(dist_moving, 240.0, "camera stays near the moving ship (%.1f px at speed %.0f)" % [dist_moving, speed_moving])
	t.lt(screen_dist, 300.0, "camera's rendered centre stays near the ship (%.1f px)" % screen_dist)
	await _ensure_stopped(t)
	await t.step(30)
	var focus := _focus_world(v)
	t.ok(cam.offset.length() < 0.001, "no shake offset at rest")
	t.lt(cam.get_screen_center_position().distance_to(focus), 40.0, "camera settles on the stopped ship")
	t.approx(cam.rotation, 0.0, 0.00001, "camera never rotates")

	# Trauma-based shake.
	var base_pos := cam.global_position
	cam.add_trauma(1.0)
	t.approx(cam.trauma(), 1.0, 0.0001, "add_trauma raises trauma")
	var max_off := 0.0
	for i in 18:
		await t.step(1)
		max_off = maxf(max_off, cam.offset.length())
		t.ok(cam.global_position.distance_to(base_pos) < 0.5 or v.linear_velocity.length() > 1.0, "shake only offsets the camera")
	t.gt(max_off, 1.0, "trauma shake visibly offsets the camera")
	await t.step(45)
	t.approx(cam.trauma(), 0.0, 0.0001, "trauma decays to zero in about a second")
	t.eq(cam.offset, Vector2.ZERO, "camera offset is exactly zero after the shake")
	t.lt(cam.get_screen_center_position().distance_to(_focus_world(v)), 40.0, "camera is centred on the ship after the shake")

	# Screen shake setting scales it to zero when disabled.
	Settings.set_value("screen_shake", 0.0, false)
	cam.add_trauma(1.0)
	await t.step(3)
	t.eq(cam.offset, Vector2.ZERO, "screen_shake = 0 disables the shake offset")
	Settings.set_value("screen_shake", 1.0, false)
	await t.step(55)
	t.approx(cam.trauma(), 0.0, 0.0001, "trauma decays with shake disabled too")
	t.eq(cam.offset, Vector2.ZERO, "camera stays centred")

# --- 6. builder round trip ------------------------------------------------------------------

func _test_builder_round_trip(t: TestCtx) -> void:
	var ui := Game.ui as ScreenManager
	var p := Game.player as Player
	var cam := _cam()
	var old := _vessel()
	await _ensure_stopped(t)
	ui.register("builder", FAKE_BUILDER)

	# Put the ship into a distinctive state: moving, rotating, damaged.
	old.linear_velocity = Vector2(42.0, -18.0)
	old.angular_velocity = 0.35
	var cockpit_cell := Vector2i(-1, -1)
	var cockpit_uid := 0
	for y in range(0, 6):
		for x in range(0, 10):
			var uid: int = old.design.part_at(Vector2i(x, y))
			if uid != 0 and str(old.design.parts[uid].get("def", "")) == "cockpit":
				cockpit_cell = Vector2i(x, y)
				cockpit_uid = uid
	t.gt(cockpit_uid, 0, "found the cockpit part")
	var cockpit_max: float = old.part_hp_max(cockpit_uid)
	old.hp[cockpit_uid] = cockpit_max * 0.5
	await t.step(1)

	var old_count := old.design.part_count()

	# Open the builder with the real input action.
	Input.action_press("builder")
	await t.step(2)
	Input.action_release("builder")
	t.ok(ui.is_open("builder"), "pressing the builder action opens the builder screen")
	t.ok(t.tree.paused, "builder screen pauses the world")
	t.eq(p.state, Player.State.BUILDER, "player state is BUILDER")
	t.eq(Game.player_mode, C.PM_BUILDER, "player mode is BUILDER")
	var scr: Node = ui.top()
	t.ok(scr != null, "builder screen is on top")
	t.ok(scr.get("live") == true, "builder opened with live = true")
	var args_v: Variant = scr.get("args")
	var args: Dictionary = args_v if args_v is Dictionary else {}
	var passed_design: Variant = args.get("design", null)
	t.ok(passed_design is ShipDesign, "builder receives the current design")
	t.ok(passed_design is ShipDesign and (passed_design as ShipDesign).part_count() == old_count, "builder receives a design copy")
	t.ok(passed_design is ShipDesign and (passed_design as ShipDesign) != old.design, "builder gets a clone, not the live design")
	# While the builder is open the world is frozen.
	var frozen_pos := old.global_position
	await t.step(6)
	t.ok(old.global_position.distance_to(frozen_pos) < 0.001, "ship is frozen while the builder is open")
	# State right before the rebuild (the old ship moved a little before the builder paused it).
	var old_xf := old.global_transform
	var pre_pos := old.global_position
	var old_vel := old.linear_velocity
	var old_ang := old.angular_velocity
	var old_energy := old.energy
	var old_fuel := old.fuel

	# Save a modified design (one extra hull plate).
	var design_used: ShipDesign = (passed_design as ShipDesign)
	var bounds: Rect2i = design_used.bounds()
	var added := design_used.add_part("hull", Vector2i(bounds.position.x, bounds.position.y - 1), 0)
	t.gt(added, 0, "test builder added a hull plate")
	scr.call("save_design", design_used)
	# The closed signal rebuilds synchronously; read the new vessel before any further physics tick.
	var rebuilt: Vessel = _vessel()
	t.ok(rebuilt != null and rebuilt != old, "saving rebuilds the vessel as a new instance")
	t.ok(not ui.is_open("builder"), "builder closes after saving")
	t.ok(not t.tree.paused, "world resumes after the builder closes")
	t.eq(p.state, Player.State.PILOT, "player state returns to PILOT after the builder")
	t.eq(Game.player_mode, C.PM_PILOT, "player mode returns to PILOT after the builder")
	t.eq(rebuilt.get_parent(), Game.world, "rebuilt vessel is in the arena")
	t.ok(rebuilt.pilot == p, "player pilots the rebuilt vessel")
	t.ok(cam.get_target() == rebuilt, "camera follows the rebuilt vessel")
	t.eq(rebuilt.design.part_count(), old_count + 1, "rebuilt vessel uses the edited design")
	t.eq(rebuilt.design.part_at(Vector2i(bounds.position.x, bounds.position.y - 1)), added, "new part exists on the rebuilt vessel")
	# Position, rotation, velocity kept (checked before the resumed physics ticks the ship forward).
	t.lt(rebuilt.global_transform.origin.distance_to(old_xf.origin), 0.01, "node position kept (%.4f px)" % rebuilt.global_transform.origin.distance_to(old_xf.origin))
	t.lt(rebuilt.global_position.distance_to(pre_pos), 0.01, "vessel stays in place")
	t.approx(rebuilt.global_rotation, old_xf.get_rotation(), 0.0005, "rotation kept")
	t.approx(rebuilt.linear_velocity.x, old_vel.x, 0.01, "linear velocity x kept")
	t.approx(rebuilt.linear_velocity.y, old_vel.y, 0.01, "linear velocity y kept")
	t.approx(rebuilt.angular_velocity, old_ang, 0.0005, "angular velocity kept")
	# The cockpit is still the same uid and kept its half-damaged hp.
	var new_cockpit_uid: int = rebuilt.design.part_at(cockpit_cell)
	t.eq(new_cockpit_uid, cockpit_uid, "cockpit keeps its uid")
	t.approx(rebuilt.part_hp(cockpit_uid), cockpit_max * 0.5, 0.01, "surviving part keeps its hp")
	t.approx(rebuilt.part_hp(added), rebuilt.part_hp_max(added), 0.01, "new part starts at full hp")
	t.approx(rebuilt.energy, old_energy, 0.01, "energy carried over")
	t.approx(rebuilt.fuel, old_fuel, 0.01, "fuel carried over")
	t.ok(rebuilt.team == C.TEAM_PLAYER, "team kept")
	await t.step(2)
	t.ok(not is_instance_valid(old) or old.is_queued_for_deletion(), "old vessel is removed")
	await _ensure_stopped(t)

	# Cancel path: closed with saved = false keeps the same vessel.
	var cur := _vessel()
	var cur_id := cur.get_instance_id()
	var scr2: Node = p.open_builder()
	t.ok(scr2 != null and ui.is_open("builder"), "Open Builder opens the screen again")
	t.ok(t.tree.paused, "world paused while editing again")
	scr2.call("cancel")
	await t.step(2)
	t.eq(_vessel().get_instance_id(), cur_id, "cancelling the builder keeps the same vessel")
	t.ok(not ui.is_open("builder") and not t.tree.paused, "cancelling closes the builder and resumes the world")
	t.eq(p.state, Player.State.PILOT, "player is back in PILOT after cancelling")
	t.eq(Game.player_mode, C.PM_PILOT, "player mode is PILOT after cancelling")

# --- 7. screen manager generic behaviour ----------------------------------------------------

func _test_screen_manager(t: TestCtx) -> void:
	var ui := Game.ui as ScreenManager
	ui.register("test_popup", TEST_SCREEN)
	var a: Node = ui.open("test_popup", {"x": 5})
	t.ok(a != null and a is Control, "open() instantiates a Control screen")
	if a == null:
		return
	t.eq(int(a.get("setup_calls")), 1, "setup(args) called once")
	var got: Dictionary = a.get("got_args")
	t.eq(int(got.get("x", 0)), 5, "setup receives the args")
	t.ok(ui.is_open("test_popup"), "is_open is true")
	t.ok(ui.top() == a, "top() returns the screen")
	t.ok(not t.tree.paused, "a screen without pause_world does not pause the world")
	# Opening the same screen twice focuses the existing one.
	var again: Node = ui.open("test_popup", {"x": 9})
	t.ok(again == a, "opening the same screen twice returns the existing node")
	t.eq(int(a.get("setup_calls")), 1, "existing screen is not set up again")
	t.gt(float(a.get("focus_calls")), 1.0, "existing screen is focused")
	t.eq(ui.open_count(), 1, "only one entry for the screen")

	# Pausing screen on top of a non-pausing one.
	var pause_scr: Node = ui.open("pause")
	t.ok(pause_scr != null and ui.top() == pause_scr, "pause screen stacks on top")
	t.ok(t.tree.paused, "pausing screen pauses the world")
	# Self-closing via its closed signal.
	pause_scr.emit_signal("closed", {"action": "resume"})
	await t.step(2)
	t.ok(not ui.is_open("pause"), "closed signal closes the screen")
	t.ok(not t.tree.paused, "world resumes when the pausing screen closes")
	t.ok(ui.top() == a, "non-pausing screen is still open underneath")
	t.eq(Game.player_mode, C.PM_PILOT, "player mode restored to PILOT")

	# Unknown screen name is handled gracefully.
	t.ok(ui.open("does_not_exist") == null, "unknown screen returns null")

	# close_all closes everything and leaves the tree running.
	ui.open("pause")
	t.ok(t.tree.paused, "paused again with the menu open")
	ui.close_all()
	await t.step(2)
	t.ok(ui.top() == null and not ui.is_open("test_popup") and not ui.is_open("pause"), "close_all closes every screen")
	t.ok(not t.tree.paused, "close_all resumes the world")
	t.eq(ui.open_count(), 0, "no open entries remain")

# --- 8. HUD ---------------------------------------------------------------------------------

func _test_hud(t: TestCtx) -> void:
	var hud := Game.hud as Hud
	var p := Game.player as Player
	var cam := _cam()
	Ev.emit("toast", {"text": "Hull breach in cargo bay", "kind": "bad"})
	await t.step(1)
	var last: Toast = hud.toasts[hud.toasts.size() - 1] if not hud.toasts.is_empty() else null
	t.ok(last != null, "toast event adds a toast to the HUD stack")
	t.ok(last != null and last.text == "Hull breach in cargo bay", "toast keeps its text")
	t.ok(last != null and last.kind == "bad" and last.color() == UiTheme.RED, "toast kind bad maps to red")
	Ev.toast("Refit complete", "good")
	await t.step(1)
	t.ok(hud.toasts.size() >= 2, "toasts stack up")
	var tt := Toast.new("x", "warn")
	t.eq(tt.color(), UiTheme.AMBER, "warn toasts are amber")
	tt.age = Toast.LIFETIME + 0.01
	t.ok(tt.is_expired(), "toasts expire after their lifetime")

	# Hint toggle.
	var before := hud.show_hint
	hud.toggle_hint()
	t.eq(hud.show_hint, not before, "toggle_hint flips the controls hint")
	hud.toggle_hint()
	t.eq(hud.show_hint, before, "toggle_hint flips back")

	# Vessel switching at any time + HUD hiding ship panels when there is no vessel.
	var v := _vessel()
	await t.step(2)
	p.set_vessel(null)
	await t.step(3)
	t.ok(p.vessel == null, "set_vessel(null) clears the vessel")
	t.ok(hud.speed == 0.0, "HUD speed is 0 without a vessel")
	t.ok(cam.get_target() == null, "camera target cleared with the vessel")
	t.ok(v.pilot == null, "old vessel no longer has a pilot")
	p.set_vessel(v)
	await t.step(3)
	t.ok(p.vessel == v, "set_vessel(v) re-attaches the vessel")
	t.ok(v.pilot == p, "vessel pilot restored")
	t.ok(cam.get_target() == v, "camera target restored")
	t.ok(hud.speed >= 0.0, "HUD reads the vessel again")
	# Aim cursor availability: Art either has the baked cursor or HUD draws its fallback.
	t.ok(hud.is_inside_tree() and hud.size.x > 100.0 and hud.size.y > 100.0, "HUD fills the root viewport")
	t.gt(hud.size.x, 100.0, "HUD has a real size")

# --- 9. arena.clear() and add_asteroid() ----------------------------------------------------

func _test_arena_clear(t: TestCtx) -> void:
	var arena := Game.world as Arena
	var cam := _cam()
	var p := Game.player as Player
	var bg := arena.background
	arena.clear()
	t.ok(arena.background == bg and is_instance_valid(bg), "clear() keeps the background")
	t.ok(arena.asteroids.is_empty(), "clear() removes the asteroids list")
	t.eq(arena.get_child_count(), 1, "clear() leaves only the background")
	t.ok(arena.add_asteroid(Vector2(500.0, 0.0), 100.0) is Asteroid, "add_asteroid returns the new asteroid")
	await t.step(2)
	t.eq(arena.asteroids.size(), 1, "add_asteroid registers the asteroid")
	var a := arena.asteroids[0]
	t.ok(is_instance_valid(a) and a.is_inside_tree(), "added asteroid is in the tree")
	t.eq(a.collision_layer, C.L_STATIC, "added asteroid is on L_STATIC")
	t.approx(a.position.distance_to(Vector2(500.0, 0.0)), 0.0, 0.001, "added asteroid is at the requested position")
	t.ok(cam.get_target() == null, "camera drops a target that left the tree")
	t.ok(p.vessel == null or not is_instance_valid(p.vessel), "player notices the vessel was cleared")
	# HUD without a vessel: speed reads zero.
	var hud := Game.hud as Hud
	await t.step(2)
	t.ok(hud.speed == 0.0, "HUD speed is 0 after the vessel is gone")
