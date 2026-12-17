class_name CombatRules
extends RefCounted
## On-foot safe-zone / weapons-stowed rules.
##
## While the player is on foot inside a friendly (non-hostile) station or similar safe hub,
## their guns are stowed: firing, reloading, melee and gadgets are disabled and the HUD shows
## the stowed/safe-zone state instead of the loaded weapon. Everywhere else -- hostile or
## neutral ships and stations, derelicts/wrecks, the player's own ship interior, planet
## surfaces and EVA -- weapons stay live.
##
## A "friendly station" is a vessel recognised by Inventory.is_station(v) that is not a
## derelict and is not hostile to C.TEAM_PLAYER according to C.hostile(v.team, C.TEAM_PLAYER).
## That includes player-owned, allied (e.g. Meridian) and neutral stations; pirate/swarm
## stations remain live combat zones.

const STOWED_TITLE := "WEAPONS STOWED"
const STOWED_ZONE_LABEL := "SAFE ZONE"
const STOWED_STATUS := "SAFE ZONE  ·  guns holstered"
const STOWED_AMMO_TEXT := "STOWED"
const STOWED_TOAST := "Weapons stowed in friendly station"
const STOWED_TOAST_INTERVAL := 1.5

## True when `v` is a station / safe hub that is non-hostile to the player.
static func is_friendly_station(v: Vessel) -> bool:
	if v == null or not is_instance_valid(v) or v.is_queued_for_deletion():
		return false
	if not Inventory.is_station(v):
		return false
	if v.is_derelict:
		return false
	return not C.hostile(v.team, C.TEAM_PLAYER)

## True when on-foot weapons must be stowed while the character stands inside `v`.
static func weapons_stowed_in(v: Vessel) -> bool:
	return is_friendly_station(v)

## True when on-foot weapons are stowed for `ch`. A null vessel (planet surface, EVA) is never
## a safe zone; hostile vessels/derelicts and the player's own ship are never safe zones either.
## `ch` is untyped so callers can safely pass a stale/freed character reference (returns false).
static func weapons_stowed_for_character(ch: Variant) -> bool:
	if ch == null or not is_instance_valid(ch) or not (ch is Character):
		return false
	var c: Character = ch as Character
	if c.is_queued_for_deletion():
		return false
	return weapons_stowed_in(c.vessel)

## Display name for the safe hub (station_name meta / design name), fallback "Friendly station".
static func station_display_name(v: Vessel) -> String:
	if v != null and is_instance_valid(v):
		if v.has_meta("station_name"):
			var nm := str(v.get_meta("station_name"))
			if nm != "":
				return nm
		if v.design != null:
			if v.design.has_meta("name") and str(v.design.get_meta("name")) != "":
				return str(v.design.get_meta("name"))
			if v.design.name != "":
				return v.design.name
	return "Friendly station"
