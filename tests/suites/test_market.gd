extends RefCounted
## Station market tests: deterministic stock/prices by economy, price trend, buy/sell stock &
## demand shifts, exact credit conservation, no negatives, reputation price modifiers & station
## access refusal, trade reputation shift, save/load stock overrides, and the MarketScreen UI.

var _trade_events: Array = []

func _on_trade(d: Dictionary) -> void:
	_trade_events.append(d.duplicate())

func run(t: TestCtx) -> void:
	await t.step(1)
	Ev.on("trade", _on_trade)
	var prev_seed := Game.galaxy_seed
	Game.galaxy_seed = Galaxy.DEFAULT_SEED
	var rep := ReputationManager.new(false)
	var inv := Inventory.new(false)
	var market := MarketManager.new(rep, false)
	market.inventory = inv
	_test_deterministic_and_economy_real(t, market)
	_test_buy_sell_conservation(t, market, rep, inv)
	_test_access_and_reputation(t, market, rep, inv)
	_test_save_load(t, market, rep, inv)
	await _test_screen(t, market, rep, inv)
	Ev.off("trade", _on_trade)
	Game.galaxy_seed = prev_seed
	market.dispose()
	rep.dispose()
	await _test_main_integration(t)
	Game.galaxy_seed = prev_seed
	t.release_all()
	if t.tree.paused:
		t.tree.paused = false
	await t.step(2)

func _station(economy: String, faction: String = "meridian", stid: int = 0) -> Dictionary:
	return {"system_id": 7, "station_id": stid, "name": "Test Station %d" % stid, "faction": faction, "economy": economy, "services": ["market", "missions"]}

func _find_item(items: Array, id: String) -> Dictionary:
	for it_v: Variant in items:
		if it_v is Dictionary and str((it_v as Dictionary).get("id", "")) == id:
			return it_v as Dictionary
	return {}

func _test_deterministic_and_economy_real(t: TestCtx, market: MarketManager) -> void:
	var st := _station("industrial")
	var a := market.items_for(st)
	var b := market.items_for(st)
	t.eq(a.size(), b.size(), "items_for returns a stable item count")
	t.gt(a.size(), 15, "market lists a broad catalog (%d items)" % a.size())
	var same := true
	for i in a.size():
		var ra: Dictionary = a[i]
		var rb: Dictionary = b[i]
		if str(ra.get("id", "")) != str(rb.get("id", "")) or int(ra.get("stock", 0)) != int(rb.get("stock", 0)) or int(ra.get("buy_price", 0)) != int(rb.get("buy_price", 0)) or int(ra.get("sell_price", 0)) != int(rb.get("sell_price", 0)):
			same = false
			break
	t.ok(same, "market stock and prices are deterministic for the same station")
	var station_b := _station("industrial", "meridian", 1)
	var b2 := market.items_for(station_b)
	var same_b := b2.size() == a.size()
	if same_b:
		same_b = int((b2[0] as Dictionary).get("stock", 0)) != int((a[0] as Dictionary).get("stock", 0)) or int((b2[0] as Dictionary).get("buy_price", 0)) != int((a[0] as Dictionary).get("buy_price", 0))
	t.ok(same_b, "a different station in the same economy gets its own simulated stock/prices")
	# Every item is valid: positive stock, buy >= 2, 1 <= sell < buy, trend in up/down/flat.
	var valid := true
	var trends: Dictionary = {}
	var cats: Dictionary = {}
	for it_v: Variant in a:
		var it: Dictionary = it_v as Dictionary
		if int(it.get("stock", 0)) <= 0 or int(it.get("buy_price", 0)) < 2 or int(it.get("sell_price", 0)) < 1 or int(it.get("sell_price", 0)) >= int(it.get("buy_price", 0)):
			valid = false
			break
		var tr := str(it.get("trend", ""))
		if not ["up", "down", "flat"].has(tr):
			valid = false
			break
		trends[tr] = true
		cats[str(it.get("cat", ""))] = true
	t.ok(valid, "every market item has positive stock, sensible buy/sell prices and a valid trend")
	t.ok(cats.has("raw") and cats.has("refined") and cats.has("ammo") and cats.has("consumable"), "market catalog covers raw/refined/ammo/consumable goods")
	t.gt(trends.size(), 0, "price trend field present")
	# Economy difference: industrial exports ferrite_plate; mining exports ferrite_ore.
	var ind := market.items_for(_station("industrial"))
	var min_col := market.items_for(_station("mining"))
	var fp_ind := _find_item(ind, "ferrite_plate")
	var fp_min := _find_item(min_col, "ferrite_plate")
	t.ok(not fp_ind.is_empty() and not fp_min.is_empty(), "ferrite_plate sold in both industrial and mining markets")
	if not fp_ind.is_empty() and not fp_min.is_empty():
		t.lt(int(fp_ind.get("buy_price", 0)), int(fp_min.get("buy_price", 0)), "industrial export ferrite_plate is cheaper than in a mining colony")
		t.gt(int(fp_ind.get("stock", 0)), int(fp_min.get("stock", 0)), "industrial export ferrite_plate has more stock than in a mining colony")
	var fo_ind := _find_item(ind, "ferrite_ore")
	var fo_min := _find_item(min_col, "ferrite_ore")
	if not fo_ind.is_empty() and not fo_min.is_empty():
		t.gt(int(fo_ind.get("buy_price", 0)), int(fo_min.get("buy_price", 0)), "industrial import ferrite_ore costs more than in a mining colony")
		t.lt(int(fo_ind.get("stock", 0)), int(fo_min.get("stock", 0)), "industrial import ferrite_ore has less stock than in a mining colony")
	# Artifacts only in research/trade/core/salvage/military economies.
	var frontier := market.items_for(_station("frontier"))
	var frontier_artifact := false
	for it_v2: Variant in frontier:
		if str((it_v2 as Dictionary).get("cat", "")) == "artifact":
			frontier_artifact = true
	t.eq(frontier_artifact, false, "frontier outposts do not stock artifact goods")
	var research := market.items_for(_station("research"))
	var research_artifact := false
	for it_v3: Variant in research:
		if str((it_v3 as Dictionary).get("cat", "")) == "artifact":
			research_artifact = true
	t.eq(research_artifact, true, "research enclaves stock artifact goods")

func _test_buy_sell_conservation(t: TestCtx, market: MarketManager, rep: ReputationManager, inv: Inventory) -> void:
	var st := _station("industrial")
	inv.bank.clear()
	inv.credits = 2000
	inv.unlocked.clear()
	rep.set_rep("meridian", 0)
	var before_items := market.items_for(st)
	var pick := {}
	for it_v: Variant in before_items:
		if it_v is Dictionary and int((it_v as Dictionary).get("stock", 0)) >= 10 and str((it_v as Dictionary).get("cat", "")) == "raw":
			pick = it_v as Dictionary
			break
	if pick.is_empty():
		pick = before_items[0] as Dictionary
	var id := str(pick.get("id", ""))
	var price0 := int(pick.get("buy_price", 0))
	var stock0 := int(pick.get("stock", 0))
	var credits0 := inv.credits
	var qty := 5 if stock0 >= 10 else 2
	_trade_events.clear()
	var res := market.buy(st, id, qty)
	t.eq(bool(res.get("ok", false)), true, "buy succeeds with credits and stock")
	t.eq(int(res.get("total", 0)), price0 * qty, "buy total is price * qty")
	t.eq(inv.credits, credits0 - price0 * qty, "buy deducts exact credits")
	t.eq(inv.count(id), qty, "bought goods land in the Inventory bank")
	t.eq(int(res.get("stock", -1)), stock0 - qty, "buy drains station stock")
	t.eq(int(market.item_info(st, id).get("stock", -1)), stock0 - qty, "stock change is reflected by item_info")
	t.gt(int(market.item_info(st, id).get("buy_price", 0)), price0, "buying out stock raises the price (demand)")
	t.eq(rep.rep("meridian"), 1, "buying shifts owning-faction reputation slightly")
	t.eq(_trade_events.size(), 1, "buy emits one Ev trade event")
	if _trade_events.size() == 1:
		var ev: Dictionary = _trade_events[0]
		t.eq(str(ev.get("kind", "")), "buy", "trade event kind buy")
		t.eq(str(ev.get("item", "")), id, "trade event item id")
		t.eq(int(ev.get("qty", 0)), qty, "trade event qty")
		t.eq(str(ev.get("faction", "")), "meridian", "trade event faction")
		t.gt(int(ev.get("credits", 0)), 0, "trade event credits")
	# Buying more than the stock fails cleanly.
	var stock_now := int(market.item_info(st, id).get("stock", 0))
	var cr_now := inv.credits
	var fail_stock := market.buy(st, id, stock_now + 1)
	t.eq(bool(fail_stock.get("ok", true)), false, "cannot buy more than station stock")
	t.eq(inv.credits, cr_now, "failed stock buy spends nothing")
	t.eq(inv.count(id), qty, "failed stock buy adds nothing")
	# Cannot afford.
	var expensive := inv.credits
	inv.credits = 0
	var fail_cr := market.buy(st, id, 1)
	t.eq(bool(fail_cr.get("ok", true)), false, "cannot buy without credits")
	t.eq(inv.credits, 0, "failed credit buy leaves credits at 0 (never negative)")
	t.eq(int(market.item_info(st, id).get("stock", -1)), stock_now, "failed credit buy leaves stock unchanged")
	inv.credits = expensive
	# Unknown item and invalid qty.
	t.eq(bool(market.buy(st, "not_a_real_item", 1).get("ok", true)), false, "unknown item cannot be bought")
	t.eq(bool(market.buy(st, id, 0).get("ok", true)), false, "qty 0 rejected")
	t.eq(bool(market.buy(st, id, -3).get("ok", true)), false, "negative qty rejected")
	# Sell: price lower than buy, stock rises, price drops.
	var info_sell := market.item_info(st, id)
	var sell_price := int(info_sell.get("sell_price", 0))
	var stock_pre := int(info_sell.get("stock", 0))
	var credits_pre := inv.credits
	t.lt(float(sell_price), float(int(info_sell.get("buy_price", 0))), "sell price is below buy price (spread)")
	_trade_events.clear()
	var sres := market.sell(st, id, qty)
	t.eq(bool(sres.get("ok", false)), true, "sell succeeds with bank goods")
	t.eq(inv.count(id), 0, "sold goods leave the Inventory bank")
	t.eq(inv.credits, credits_pre + sell_price * qty, "sell adds exact credits")
	t.eq(int(market.item_info(st, id).get("stock", -1)), stock_pre + qty, "sell refills station stock")
	t.lt(int(market.item_info(st, id).get("sell_price", 0)), sell_price, "selling into stock lowers the price")
	t.eq(rep.rep("meridian"), 2, "selling shifts reputation slightly")
	t.eq(_trade_events.size(), 1, "sell emits Ev trade")
	if _trade_events.size() == 1:
		t.eq(str((_trade_events[0] as Dictionary).get("kind", "")), "sell", "trade event kind sell")
	# Sell more than owned / no negatives.
	var c_before := inv.credits
	var s_fail := market.sell(st, id, 1)
	t.eq(bool(s_fail.get("ok", true)), false, "cannot sell goods not owned")
	t.eq(inv.count(id), 0, "bank never goes negative on failed sell")
	t.eq(inv.credits, c_before, "failed sell changes no credits")
	# Round-trip conservation: buy 5 then sell 5 (prices differ because stock/demand moves); credits
	# must equal start + (sell total - buy total) exactly.
	inv.credits = 5000
	inv.bank.clear()
	rep.set_rep("meridian", 0)
	var start_cr := inv.credits
	var b3 := market.buy(st, id, 5)
	var buy_total := int(b3.get("total", 0))
	var s3 := market.sell(st, id, 5)
	var sell_total := int(s3.get("total", 0))
	t.eq(inv.credits, start_cr - buy_total + sell_total, "credits are conserved across a buy/sell round-trip")
	t.ok(buy_total > 0 and sell_total > 0, "round-trip totals positive")
	t.ok(inv.credits >= 0, "credits never negative")
	inv.bank.clear()

func _test_access_and_reputation(t: TestCtx, market: MarketManager, rep: ReputationManager, inv: Inventory) -> void:
	var st := _station("core", "meridian")
	inv.bank.clear()
	inv.credits = 5000
	inv.add("ferrite_plate", 10)
	rep.set_rep("meridian", 0)
	var neutral := market.items_for(st)
	var n_item := neutral[0] as Dictionary
	var n_id := str(n_item.get("id", ""))
	var n_buy := int(n_item.get("buy_price", 0))
	var n_sell := int(n_item.get("sell_price", 0))
	# High rep discount / sell bonus
	rep.set_rep("meridian", 600)
	var high := market.item_info(st, n_id)
	t.lt(int(high.get("buy_price", 0)), n_buy, "high standing lowers buy prices")
	t.gt(int(high.get("sell_price", 0)), n_sell, "high standing raises sell prices")
	# Low rep (still trading) worse prices
	rep.set_rep("meridian", -100)
	var low := market.item_info(st, n_id)
	t.gt(int(low.get("buy_price", 0)), n_buy, "low standing raises buy prices")
	t.lt(int(low.get("sell_price", 0)), n_sell, "low standing lowers sell prices")
	# Embargo: docking allowed, trade refused
	rep.set_rep("meridian", -200)
	var view := market.market_view(st)
	t.eq(bool((view.get("access", {}) as Dictionary).get("trade_allowed", true)), false, "market view reports embargo trade refusal")
	var cr_b := inv.credits
	var stock_b := int(market.item_info(st, n_id).get("stock", 0))
	var b_emb := market.buy(st, n_id, 1)
	t.eq(bool(b_emb.get("ok", true)), false, "embargoed station refuses buying")
	var s_emb := market.sell(st, n_id, 1)
	t.eq(bool(s_emb.get("ok", true)), false, "embargoed station refuses selling")
	t.eq(inv.credits, cr_b, "refused embargo trades change no credits")
	t.eq(int(market.item_info(st, n_id).get("stock", 0)), stock_b, "refused embargo trades change no stock")
	# Hostile: trade refused too
	rep.set_rep("meridian", -500)
	var b_hos := market.buy(st, n_id, 1)
	t.eq(bool(b_hos.get("ok", true)), false, "hostile station refuses buying")
	t.ok(str(b_hos.get("reason", "")).find("hostile") >= 0 or str(b_hos.get("reason", "")).find("Hostile") >= 0 or str(b_hos.get("reason", "")) != "", "refusal carries a reason")
	t.eq(bool((market.market_view(st).get("access", {}) as Dictionary).get("hostile", false)), true, "market view reports hostile station")
	# Independent stations are unaffected by reputation and always trade.
	var st_ind := _station("frontier", "none")
	rep.set_rep("none", -900)
	var ind_view := market.market_view(st_ind)
	t.eq(bool((ind_view.get("access", {}) as Dictionary).get("trade_allowed", false)), true, "independent station trades regardless of rep")
	var ind_item: Dictionary = (ind_view.get("items", []) as Array)[0] if not (ind_view.get("items", []) as Array).is_empty() else {}
	if not ind_item.is_empty():
		var iid := str(ind_item.get("id", ""))
		var ires := market.buy(st_ind, iid, 1)
		t.eq(bool(ires.get("ok", false)), true, "independent station buy succeeds")
	# Station without market service.
	var no_market := {"system_id": 7, "station_id": 0, "name": "Dry Dock", "faction": "none", "economy": "frontier", "services": ["missions"]}
	t.eq(market.items_for(no_market).size(), 0, "station without market service lists no items")
	t.eq(bool(market.buy(no_market, "ferrite_plate", 1).get("ok", true)), false, "station without market service refuses buy")
	rep.set_rep("meridian", 0)
	inv.bank.clear()

func _test_save_load(t: TestCtx, market: MarketManager, rep: ReputationManager, inv: Inventory) -> void:
	rep.set_rep("meridian", 0)
	market.reset()
	market.inventory = inv
	inv.bank.clear()
	inv.credits = 1000
	var st := _station("trade")
	var items := market.items_for(st)
	var item: Dictionary = items[0] as Dictionary
	var id := str(item.get("id", ""))
	var stock_before := int(item.get("stock", 0))
	var res := market.buy(st, id, 1)
	t.eq(bool(res.get("ok", false)), true, "save fixture buy succeeds")
	var data := market.save_data()
	t.eq(Save.check(data), "", "market save_data is JSON-safe")
	var parsed: Variant = JSON.parse_string(JSON.stringify(data))
	var m2 := MarketManager.new(rep, false)
	var inv2 := Inventory.new(false)
	m2.inventory = inv2
	m2.load_data(parsed as Dictionary)
	t.eq(int(m2.item_info(st, id).get("stock", -1)), stock_before - 1, "stock override persists across save/load")
	m2.load_data({"stock": {"7:0": {"ferrite_plate": -5, "nope": 3}, "bad": []}})
	t.eq(int(m2.item_info(st, "ferrite_plate").get("stock", -1)), 0, "malformed negative stock clamps to 0 and unknown items dropped")
	m2.load_data({})
	t.eq(int(m2.item_info(st, id).get("stock", -1)), stock_before, "empty load clears stock overrides")
	# Untouched station still deterministic fresh.
	var st2 := _station("trade", "meridian", 5)
	var fresh := MarketManager.new(rep, false)
	fresh.inventory = inv2
	var a := m2.items_for(st2)
	var b := fresh.items_for(st2)
	t.eq(a.size(), b.size(), "untouched station catalog size matches fresh manager")
	if not a.is_empty() and not b.is_empty():
		t.eq(int((a[0] as Dictionary).get("buy_price", 0)), int((b[0] as Dictionary).get("buy_price", 0)), "untouched station deterministic after load")
	m2.dispose()
	fresh.dispose()
	market.reset()
	market.inventory = inv
	inv.bank.clear()
	inv.credits = 0
	inv2 = null

func _test_screen(t: TestCtx, market: MarketManager, rep: ReputationManager, inv: Inventory) -> void:
	var st := _station("industrial")
	inv.bank.clear()
	inv.credits = 1500
	rep.set_rep("meridian", 40)
	var screen := MarketScreen.new()
	screen.setup({"station": st, "market": market, "inventory": inv})
	t.tree.root.add_child(screen)
	await t.tree.process_frame
	t.eq(screen.pause_world, true, "market screen pauses the world")
	t.gt(screen.row_count(), 10, "market screen builds item rows")
	t.eq(screen._title_lbl.text.find("Test Station 0") >= 0, true, "market screen shows the station name")
	screen.set_category("raw")
	t.gt(screen.row_count(), 0, "raw category has rows")
	t.lt(float(screen.row_count()), 30.0, "category filter reduces visible rows")
	var rows_before := screen.row_count()
	var raw_items := screen.visible_rows()
	var raw_id := str((raw_items[0] as Dictionary).get("id", ""))
	var cr_before := inv.credits
	var buy_res := screen.buy_item(raw_id, 1)
	t.eq(bool(buy_res.get("ok", false)), true, "screen buy_item works")
	t.lt(float(inv.credits), float(cr_before), "screen buy updates shared credits")
	screen.refresh()
	t.eq(screen.row_count(), rows_before, "screen refresh keeps filtered row count")
	var sell_res := screen.sell_item(raw_id, 1)
	t.eq(bool(sell_res.get("ok", false)), true, "screen sell_item works")
	screen.set_category("all")
	screen.refresh()
	t.ok(screen.row_count() > 10, "all category shows full list again")
	var close_count := [0]
	screen.closed.connect(func(_d: Dictionary) -> void: close_count[0] = int(close_count[0]) + 1)
	screen._close()
	await t.tree.process_frame
	t.eq(close_count[0], 1, "market screen emits closed once")
	if is_instance_valid(screen):
		screen.queue_free()
	await t.tree.process_frame
	rep.set_rep("meridian", 0)
	inv.bank.clear()

# --- real-main integration: station services, market/board screens, scrapping -----------------

const MAIN_SCENE := "res://src/main.tscn"
var _main: Node = null
var _scrap_events: Array = []
var _services_events: Array = []

func _on_wreck_scrapped(d: Dictionary) -> void:
	_scrap_events.append(d.duplicate(true))

func _on_ship_repaired(d: Dictionary) -> void:
	_services_events.append(d.duplicate(true))

func _test_main_integration(t: TestCtx) -> void:
	print("   -- market/services/scrapping main integration --")
	Ev.on("wreck_scrapped", _on_wreck_scrapped)
	Ev.on("ship_repaired", _on_ship_repaired)
	_main = (load(MAIN_SCENE) as PackedScene).instantiate()
	_main.set("forced_mode", "galaxy")
	t.tree.root.add_child(_main)
	await t.step(6)
	t.ok(Game.main == _main, "galaxy main boots for economy integration")
	var player := Game.player as Player
	var sys := Game.system as StarSystem
	var inv := _main.get("inventory") as Inventory
	var rep := _main.get("reputation") as ReputationManager
	var market := _main.get("market") as MarketManager
	var salvage := _main.get("salvage") as SalvageManager
	var services := _main.get("services") as StationServices
	var missions := _main.get("missions") as MissionManager
	var language := _main.get("language") as LanguageManager
	var die := _main.get("discoveries") as Discoveries
	t.ok(player != null and sys != null and inv != null and rep != null and market != null and salvage != null and services != null and missions != null and language != null and die != null, "main exposes all economy managers")
	if player == null or sys == null or inv == null or rep == null or market == null or salvage == null or services == null or missions == null or language == null or die == null:
		await _cleanup_main(t)
		return
	for prop: String in ["reputation", "market", "salvage", "missions", "language", "services"]:
		t.ok(Game.has_meta(prop), "Game metadata '%s' present" % prop)
	var st: Vessel = null
	if not sys.station_list.is_empty():
		st = sys.station_list[0] as Vessel
	t.ok(st != null, "home station exists")
	if st == null:
		await _cleanup_main(t)
		return
	inv.bank.clear()
	inv.credits = 2000
	rep.set_rep("meridian", 0)
	# Screens registered and openable through the real main.
	var ui := Game.ui as ScreenManager
	t.ok(ui != null and ui.has_screen("market") and ui.has_screen("missions") and ui.has_screen("services") and ui.has_screen("decipher") and ui.has_screen("epilogue"), "all economy screens are registered")
	var hub := _main.call("open_station_screen", st, "") as ServicesScreen
	await t.step(1)
	t.ok(hub != null, "open_station_screen opens the services hub")
	if hub != null:
		for tab_name: String in ["shipyard", "hangar", "crew", "bar"]:
			hub.open_tab(tab_name)
			await t.step(1)
			t.eq(hub.tab, tab_name, "services hub switches to %s tab" % tab_name)
		t.ok(hub._title_lbl.text.find(str(st.get_meta("station_name", ""))) >= 0, "services hub shows station name")
		hub._on_open_market()
		await t.step(1)
		t.ok(ui.is_open("market"), "hub Market button opens the market screen")
		var mscr := ui.top() as MarketScreen
		if mscr != null:
			t.gt(mscr.row_count(), 10, "real station market lists goods")
			var sitems := mscr.visible_rows()
			var first := sitems[0] as Dictionary
			var iid := str(first.get("id", ""))
			var cr0 := inv.credits
			var bres := mscr.buy_item(iid, 1)
			t.eq(bool(bres.get("ok", false)), true, "buying from the real station market works")
			t.lt(float(inv.credits), float(cr0), "real station trade spends credits")
			t.gt(float(rep.rep("meridian")), 0.0, "real station trade shifts reputation")
			ui.close(mscr)
			await t.step(1)
		hub._on_open_missions()
		await t.step(1)
		t.ok(ui.is_open("missions"), "hub Mission Board button opens the missions screen")
		var topm := ui.top()
		if topm != null:
			ui.close(topm)
			await t.step(1)
		ui.close(hub)
		await t.step(1)
	# Station prompt/access helpers (docked to a station -> F: Station services; hostile denies).
	rep.set_rep("meridian", 0)
	var old_docked_to: Vessel = player.vessel.docked_to
	player.vessel.docked_to = st
	t.ok(player._docked_station() == st, "docked station detected through Boarding.linked_vessels")
	t.eq(player.prompt_text(), "F: Station services", "docked to a station the pilot prompt opens station services")
	t.eq(player.prompt_secondary_text(), "Hold U: Undock   |   V: Walk ship", "docked to a station secondary prompt offers undock on U and walking the ship on V")
	rep.set_rep("meridian", -500)
	t.eq(bool(player._station_access(st).get("dock_allowed", true)), false, "player sees hostile station access denied")
	player.vessel.docked_to = old_docked_to
	rep.set_rep("meridian", 0)
	# Shipyard: repair & refuel.
	t.ok(services.has_service(st, "shipyard"), "home station has a shipyard")
	var v := player.vessel
	var uid0 := 0
	for uid_v: Variant in v.design.parts:
		if v.part_hp_max(int(uid_v)) >= 40.0:
			uid0 = int(uid_v)
			break
	if uid0 > 0:
		var mx := v.part_hp_max(uid0)
		v.hp[uid0] = maxf(1.0, mx - 25.0)
	var fuel_cap := float(v.stats.get("fuel_cap", 0.0))
	if fuel_cap > 20.0:
		v.fuel = fuel_cap * 0.5
	var quote := services.repair_quote(st, v)
	t.eq(bool(quote.get("ok", false)), true, "repair quote works on the real vessel")
	if uid0 > 0:
		t.gt(float(quote.get("missing_hp", 0.0)), 0.0, "damaged part creates missing hp in quote")
	var cr_b := inv.credits
	_services_events.clear()
	var rres := services.repair_ship(st, v)
	t.eq(bool(rres.get("ok", false)), true, "repair_ship succeeds")
	t.lt(float(inv.credits), float(cr_b), "repair spends credits")
	if uid0 > 0:
		t.approx(v.part_hp(uid0), v.part_hp_max(uid0), 0.01, "repair restores damaged part hp")
	if fuel_cap > 0.0:
		t.approx(v.fuel, fuel_cap, 0.01, "repair refuels the ship")
	t.eq(_services_events.size(), 1, "ship_repaired event emitted")
	# Blueprint purchase with reputation discount.
	rep.set_rep("meridian", 500)
	var bps := services.blueprints_for_sale(st)
	t.gt(bps.size(), 0.0, "shipyard lists locked blueprints")
	if not bps.is_empty():
		var bp: Dictionary = bps[0] as Dictionary
		var pid := str(bp.get("id", ""))
		var cost := int(bp.get("cost", 0))
		var base_cost := int(bp.get("base_cost", 0))
		t.lt(float(cost), float(base_cost), "friendly standing discounts shipyard blueprint cost")
		inv.credits = maxi(inv.credits, cost + 50)
		var cr_bp := inv.credits
		var bres2 := services.buy_blueprint(st, pid)
		t.eq(bool(bres2.get("ok", false)), true, "buy_blueprint succeeds with credits")
		t.eq(inv.credits, cr_bp - cost, "blueprint purchase charges the discounted cost")
		t.eq(inv.available(pid), true, "bought blueprint is unlocked in Inventory")
		t.eq(bool(services.buy_blueprint(st, pid).get("ok", true)), false, "already unlocked blueprint cannot be bought twice")
	# Hangar: store/retrieve the active ship.
	rep.set_rep("meridian", 0)
	t.ok(services.has_service(st, "hangar"), "home station has a hangar")
	var ship_name := v.design.name
	v.cargo.clear()
	v.cargo["ferrite_ore"] = 3
	var store := services.store_current_ship(st)
	t.eq(bool(store.get("ok", false)), true, "store_current_ship succeeds")
	t.eq(inv.count("ferrite_ore"), 3, "storing a ship transfers its cargo to the bank")
	t.eq(services.hangar_ships(st).size(), 1, "stored ship appears in hangar list")
	t.eq(player.vessel.design.name, "Hangar Skiff", "storing swaps to a hangar skiff")
	var ret := services.retrieve_ship(st, 0)
	t.eq(bool(ret.get("ok", false)), true, "retrieve_ship succeeds")
	t.eq(player.vessel.design.name, ship_name, "retrieved ship restores the stored design")
	t.eq(services.hangar_ships(st).size(), 0, "hangar is empty after retrieval")
	await t.step(2)
	# Crew office: applicants + hiring into roster.
	t.ok(services.has_service(st, "crew"), "home station has a crew office")
	var apps := services.crew_applicants(st)
	t.eq(apps.size(), 3, "crew office lists three deterministic applicants")
	var roster_before := services.crew_roster().size()
	var hire_cost := int((apps[0] as Dictionary).get("cost", 0))
	inv.credits = maxi(inv.credits, hire_cost + 10)
	var cr_hire := inv.credits
	var hres := services.hire_crew(st, 0)
	t.eq(bool(hres.get("ok", false)), true, "hire_crew succeeds")
	t.eq(services.crew_roster().size(), roster_before + 1, "crew roster grows after hiring")
	t.eq(inv.credits, cr_hire - hire_cost, "hiring charges the applicant cost")
	# Bar: rumours + buying a phrase in the local tongue.
	t.ok(services.has_service(st, "bar"), "home station has a bar")
	var rumors := services.bar_rumors(st)
	t.eq(rumors.size(), 4, "bar returns four distinct rumours")
	var phrase_species := Factions.species_for(str(Factions.station_info(st).get("faction", "none")))
	var learned_before := language.learned_count(phrase_species)
	inv.credits = 500
	var cr_phrase := inv.credits
	var pres := services.buy_phrase(st)
	t.eq(bool(pres.get("ok", false)), true, "buy_phrase succeeds at the bar")
	t.eq(inv.credits, cr_phrase - StationServices.PHRASE_COST, "buying a phrase costs 120 cr")
	t.eq(language.learned_count(phrase_species), learned_before + 1, "buying a phrase teaches one word")
	# Hostile faction refuses services and trade.
	rep.set_rep("meridian", -500)
	t.eq(bool(services.repair_ship(st, player.vessel).get("ok", true)), false, "hostile station refuses repairs")
	t.eq(bool(services.buy_phrase(st).get("ok", true)), false, "hostile station refuses bar purchases")
	t.eq(bool(market.buy(st, "ferrite_plate", 1).get("ok", true)), false, "hostile station refuses market trades")
	rep.set_rep("meridian", 0)
	# Scrapping a derelict wreck through the real Player helper + persistence across system rebuild.
	var galaxy := _main.get("galaxy") as Galaxy
	var wreck_sid := -1
	for sid in range(1, galaxy.systems.size()):
		var det: Dictionary = galaxy.system_details(sid)
		if not (det.get("wrecks", []) as Array).is_empty():
			wreck_sid = sid
			break
	t.ok(wreck_sid >= 0, "found a system with a derelict wreck")
	if wreck_sid >= 0:
		# Clear station safe state / keep player undocked; enter the wreck system directly.
		player.enter_system(wreck_sid, Vector2.INF, 0.0)
		await t.step(3)
		var wsys := Game.system as StarSystem
		t.ok(wsys != null and wsys.sid == wreck_sid and not wsys.wrecks.is_empty(), "wreck system has wrecks")
		if wsys != null and not wsys.wrecks.is_empty():
			var wreck := wsys.wrecks[0] as Vessel
			var wreck_id := int(wreck.get_meta("wreck_id", -1))
			inv.bank.clear()
			inv.credits = 100
			_scrap_events.clear()
			# Move the player beside the wreck (just clear of its hull, still inside scrap range)
			# and use the Player-facing scrapping path.
			var wpos := Targeting.center(wreck)
			var beside := clampf(Targeting.radius(wreck) + Targeting.radius(player.vessel) + 18.0, 140.0, 390.0)
			player.place_ship(wpos + Vector2(beside, 0.0), 0.0)
			await t.step(1)
			var target := player._scrap_target()
			t.ok(target == wreck, "player finds the derelict wreck in scrap range")
			# Near an unowned derelict F claims it (single clear action); scrapping is explicit
			# via X while docked or the direct _scrap_vessel path tested below.
			t.ok(player.prompt_text().find("Claim") >= 0 or player.prompt_text().find("Scrap") >= 0, "pilot prompt offers to claim/scrap the wreck ('%s')" % player.prompt_text())
			var ok_scrap := player._scrap_vessel(wreck)
			t.eq(ok_scrap, true, "player scraps the wreck")
			t.eq(wsys.wrecks.has(wreck), false, "scrapped wreck is removed from the system")
			t.ok(wreck.is_queued_for_deletion() or not is_instance_valid(wreck), "scrapped wreck node is freed")
			var total_bank := 0
			for rid_v: Variant in inv.bank:
				total_bank += int(inv.bank[rid_v])
			t.gt(float(total_bank), 0.0, "scrapping yields resources into Inventory")
			t.eq(_scrap_events.size(), 1, "wreck_scrapped event emitted")
			if _scrap_events.size() == 1:
				var sev: Dictionary = _scrap_events[0]
				t.eq(str(sev.get("key", "")), "%d:%d" % [wreck_sid, wreck_id], "wreck_scrapped carries the persistent key")
				var yields: Dictionary = sev.get("yields", {}) as Dictionary
				t.gt(yields.size(), 0.0, "wreck_scrapped lists the yield bundle")
			t.eq(bool(salvage.scrap(wreck).get("ok", true)), false, "scrapped wreck cannot be scrapped again")
			# Rebuild the system: the scrapped wreck must not respawn.
			var other_sid := 0 if wreck_sid != 0 else 1
			player.enter_system(other_sid, Vector2.INF, 0.0)
			await t.step(2)
			player.enter_system(wreck_sid, Vector2.INF, 0.0)
			await t.step(3)
			var rebuilt := Game.system as StarSystem
			var still_there := false
			for w_v: Variant in rebuilt.wrecks:
				if w_v is Vessel and int((w_v as Vessel).get_meta("wreck_id", -1)) == wreck_id:
					still_there = true
			t.eq(still_there, false, "scrapped wreck stays gone after rebuilding the system")
	# Save providers round-trip all economy managers registered in main.
	var svc_data := services.save_data()
	t.eq(Save.check(svc_data), "", "services save is JSON-safe")
	var lang_data := language.save_data()
	t.eq(Save.check(lang_data), "", "language save is JSON-safe")
	var mis_data := missions.save_data()
	t.eq(Save.check(mis_data), "", "missions save is JSON-safe")
	var rep_data := rep.save_data()
	t.eq(Save.check(rep_data), "", "reputation save is JSON-safe")
	# Full Save autoload round-trip across every persistent provider (new in this milestone).
	rep.set_rep("meridian", 222)
	rep.set_rep("rust", -111)
	language.learn_word("lanternkeepers", "loom")
	inv.credits = 777
	var crew_before := services.crew_roster().size()
	var saved_ok := Save.save_game("__economy_test__", "economy_test")
	t.ok(saved_ok, "Save.save_game succeeds with all economy providers (%s)" % Save.last_error)
	if saved_ok:
		rep.set_rep("meridian", -50)
		language.learned.clear()
		inv.credits = 1
		services.crew_roster_data.clear()
		var loaded_ok := Save.load_game("__economy_test__")
		t.ok(loaded_ok, "Save.load_game succeeds with all economy providers (%s)" % Save.last_error)
		t.eq(rep.rep("meridian"), 222, "reputation restored by Save.load_game")
		t.eq(rep.rep("rust"), -111, "second faction restored by Save.load_game")
		t.eq(language.is_learned("lanternkeepers", "loom"), true, "language words restored by Save.load_game")
		t.eq(inv.credits, 777, "inventory credits restored by Save.load_game")
		t.eq(services.crew_roster().size(), crew_before, "services crew roster restored by Save.load_game")
		await t.step(2)
	Save.delete_save("__economy_test__")
	# new_game resets the economy managers (fresh reputation/missions/language/bank/services).
	_main.call("new_game", Galaxy.DEFAULT_SEED, 0)
	await t.step(4)
	t.eq(rep.rep("meridian"), 0, "new_game resets reputation")
	t.eq(language.learned_count("lanternkeepers"), 0, "new_game resets learned words")
	t.eq(missions.active_count(), 0, "new_game clears active missions")
	t.eq(inv.credits, 150, "new_game resets the Inventory to the small starter purse (150 cr)")
	t.ok(services.last_safe_station().is_empty(), "new_game clears the last safe station")
	t.eq((Game.player as Player).system_id, 0, "new_game returns the player to the home system")
	await _cleanup_main(t)

func _cleanup_main(t: TestCtx) -> void:
	Ev.off("wreck_scrapped", _on_wreck_scrapped)
	Ev.off("ship_repaired", _on_ship_repaired)
	t.release_all()
	if t.tree.paused:
		t.tree.paused = false
	if Game.ui != null and is_instance_valid(Game.ui) and Game.ui is ScreenManager:
		(Game.ui as ScreenManager).close_all()
	if _main != null and is_instance_valid(_main):
		_main.queue_free()
	_main = null
	await t.step(4)
