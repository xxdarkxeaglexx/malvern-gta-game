extends Node
## progression.gd — Progression sink chunk (Malvern crime game).
##
## Money finally has something to buy: car upgrades, new weapons + ammo,
## and an impound lot that charges to get a busted car back. Owns the
## persistent player profile (user://profile.cfg): money, upgrade tiers,
## owned weapons + per-weapon ammo, current weapon. The profile survives
## Quit to Menu AND closing the tab — health / wanted / the run itself
## still reset (main._reset_run), but what you bought stays bought.
##
## Money flow: GameState stays the live money holder during play;
## progression mirrors it into the profile on every purchase / reclaim /
## weapon switch / quit-to-menu (save_profile). It does NOT save on
## every money_changed — payouts and pickups land in GameState and are
## captured by the next save point.
##
## Impound lasts for the run only: Quit to Menu returns the sedan to the
## spawn for free (a fresh run always gives your car back) and clears
## the lot. Inside a run, a busted car sits in the lot behind Papa Auto
## Parts until the fee is paid at the shop.
##
## No new lights, no new textures, no new audio. No changes to police
## behaviour, missions, car jacking, drive-by, menu/settings, or the
## touch dispatcher — the shop is a menu screen, the SWAP button is a
## tap-only touch button like RELOAD.

const PROFILE_PATH := "user://profile.cfg"

# ------------------------------------------------------------------ tables
# Prices are tuned against mission income (Food Run $120, Repo & Tow
# $150, Contraband $200; cash pickups $575 total): a tier costs roughly
# 1-3 missions' pay. Buying EVERYTHING (all upgrades + both weapons)
# is $3,370 — about three full clears of missions + cash.

const UPGRADES := {
	"engine": {
		"name": "ENGINE", "desc": "Top speed",
		"prices": [150, 300, 500],
		"effect": "+12% top speed per tier",
	},
	"armour": {
		"name": "ARMOUR", "desc": "PIT + ram protection",
		"prices": [120, 250, 450],
		"effect": "Keep more speed after a PIT / ram",
	},
	"brakes": {
		"name": "BRAKES", "desc": "Stopping power",
		"prices": [100, 200, 350],
		"effect": "+25% braking per tier",
	},
}

const WEAPONS := {
	"pistol": {
		"name": "PISTOL", "price": 0, "damage": 34, "interval": 0.35,
		"mag": 12, "ammo_box": 12, "ammo_price": 15,
		"desc": "Standard sidearm — yours from the start",
	},
	"smg": {
		"name": "SMG", "price": 400, "damage": 14, "interval": 0.12,
		"mag": 30, "ammo_box": 30, "ammo_price": 30,
		"desc": "Fast and close — sprays, eats ammo",
	},
	"shotgun": {
		"name": "SHOTGUN", "price": 550, "damage": 60, "interval": 0.9,
		"mag": 6, "ammo_box": 6, "ammo_price": 20,
		"desc": "One big hit — slow, close range",
	},
}
const WEAPON_ORDER := ["pistol", "smg", "shotgun"]

# Busted fine by wanted stars at arrest (1 star stays cheap so an
# early mistake does not ruin a new player).
const BUSTED_FINES := [0, 50, 100, 175, 250, 350]
# Impound fee by wanted stars at bust: $50 + $50 per star.
const IMPOUND_FEES := [0, 100, 150, 200, 250, 300]

# Papa Auto Parts shop: the Repo garage forecourt (walkable, verified
# by the solid probe's mission points).
const SHOP_POS := Vector3(-28.0, 0.0, -178.0)
const SHOP_RADIUS := 15.0
# Impound lot: open ground behind Papa Auto Parts (clear of the
# building box; the probe asserts it with carjacking.spot_clear).
const IMPOUND_LOT := Vector3(-70.0, 0.0, -195.0)


static func busted_fine(stars: int) -> int:
	return BUSTED_FINES[clampi(stars, 0, 5)]


static func impound_fee(stars: int) -> int:
	return IMPOUND_FEES[clampi(stars, 0, 5)]


# Upgrade effects (the numbers the probe measures).
static func engine_speed_mult(tier: int) -> float:
	return 1.0 + 0.12 * float(clampi(tier, 0, 3))


static func brakes_mult(tier: int) -> float:
	return 1.0 + 0.25 * float(clampi(tier, 0, 3))


static func pit_keep_mult(tier: int) -> float:
	return 0.45 + 0.15 * float(clampi(tier, 0, 3))


static func pit_yaw_mult(tier: int) -> float:
	return 1.0 - 0.15 * float(clampi(tier, 0, 3))


static func ram_keep_mult(tier: int) -> float:
	return 0.6 + 0.13 * float(clampi(tier, 0, 3))


# ------------------------------------------------------------------ state

var _main: Node = null
var _gs: Node = null
var _weapons: Node = null

var money: int = 0
var tiers := {"engine": 0, "armour": 0, "brakes": 0}
var owned_weapons: Array = ["pistol"]
var current_weapon := "pistol"
# id -> {"mag": int, "reserve": int} (the CURRENT weapon's live numbers
# live in GameState; the profile holds every weapon's stash).
var ammo := {
	"pistol": {"mag": 12, "reserve": 36},
	"smg": {"mag": 0, "reserve": 0},
	"shotgun": {"mag": 0, "reserve": 0},
}
# Impound records: {"kind": "player"|"parked", "label": String,
# "fee": int, "parked_index": int}. The car node itself stays in the
# tree, parked in the lot with meta impounded=true.
var impounded: Array = []


func setup(main_ref: Node) -> void:
	_main = main_ref
	_gs = main_ref.get("gs") if main_ref != null else null
	_weapons = main_ref.get("weapons") if main_ref != null else null


# ------------------------------------------------------------------ profile

func load_profile() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(PROFILE_PATH) != OK:
		return  # first run: defaults above stand
	money = int(cfg.get_value("profile", "money", 0))
	for track in tiers.keys():
		tiers[track] = clampi(int(cfg.get_value("profile", "tier_" + track, 0)), 0, 3)
	var ow: Array = cfg.get_value("profile", "owned_weapons", ["pistol"])
	owned_weapons = []
	for w in ow:
		if String(w) in WEAPONS and not owned_weapons.has(String(w)):
			owned_weapons.append(String(w))
	if owned_weapons.is_empty():
		owned_weapons = ["pistol"]
	current_weapon = String(cfg.get_value("profile", "current_weapon", "pistol"))
	if current_weapon not in owned_weapons:
		current_weapon = "pistol"
	for wid in WEAPONS.keys():
		var st: Dictionary = cfg.get_value("profile", "ammo_" + wid, {})
		ammo[wid] = {
			"mag": clampi(int(st.get("mag", 0)), 0, int(WEAPONS[wid]["mag"])),
			"reserve": maxi(0, int(st.get("reserve", 0))),
		}
	# A weapon with no ammo at all still keeps a full mag on load if it
	# is the current one — never hand the player an empty gun.
	if int(ammo[current_weapon]["mag"]) == 0 and int(ammo[current_weapon]["reserve"]) == 0:
		ammo[current_weapon]["mag"] = int(WEAPONS[current_weapon]["mag"])
	# Impound does NOT survive a reload: a fresh boot rebuilds the
	# world from scratch (cars back on their spots), so any saved lot
	# record would point at cars that no longer exist there.
	impounded = []


func save_profile() -> void:
	if _gs != null:
		money = int(_gs.get("money"))
	var cfg := ConfigFile.new()
	cfg.set_value("profile", "money", money)
	for track in tiers.keys():
		cfg.set_value("profile", "tier_" + track, int(tiers[track]))
	cfg.set_value("profile", "owned_weapons", owned_weapons)
	cfg.set_value("profile", "current_weapon", current_weapon)
	for wid in WEAPONS.keys():
		cfg.set_value("profile", "ammo_" + wid, ammo[wid])
	cfg.save(PROFILE_PATH)


## Probe helper: wipe the profile back to first-run defaults (money 0,
## no tiers, pistol only, 12/36) and push it into the live game. The
## live game never calls this — it exists so --progression starts from
## a deterministic state no matter what an earlier probe run saved.
func reset_profile() -> void:
	if _gs != null:
		_gs.set("money", 0)
		_gs.money_changed.emit(0)
	money = 0
	tiers = {"engine": 0, "armour": 0, "brakes": 0}
	owned_weapons = ["pistol"]
	current_weapon = "pistol"
	ammo = {
		"pistol": {"mag": 12, "reserve": 36},
		"smg": {"mag": 0, "reserve": 0},
		"shotgun": {"mag": 0, "reserve": 0},
	}
	impounded = []
	save_profile()
	apply_profile()


## After boot: push the profile into the live game (money, weapons,
## ammo, upgrades on the car). No-op on a first run (defaults already
## match the starting loadout).
func apply_profile() -> void:
	if _gs == null or _weapons == null:
		return
	_gs.set("money", money)
	_gs.money_changed.emit(money)
	# Current weapon + its ammo into GameState (mag size first, so the
	# clamp in set_ammo uses the right size).
	var st: Dictionary = ammo[current_weapon]
	_gs.set("mag_size", int(WEAPONS[current_weapon]["mag"]))
	_gs.call("set_ammo", int(st["mag"]), int(st["reserve"]))
	if _weapons.has_method("set_current_weapon"):
		_weapons.set_current_weapon(current_weapon)
	if _main != null and _main.get("car") != null:
		apply_upgrades_to_car(_main.get("car"))
	if _main != null and _main.has_method("_refresh_weapon_ui"):
		_main._refresh_weapon_ui()


## After Quit to Menu (_reset_run already zeroed the run): restore the
## profile's money / weapons / ammo on top of the fresh run, and clear
## the impound lot (fresh run = sedan back at the spawn, free).
func restore_after_reset() -> void:
	if _gs == null:
		return
	impounded = []
	apply_profile()
	save_profile()


# ------------------------------------------------------------------ shop

## Everything the shop screen needs, in one snapshot.
func shop_rows() -> Dictionary:
	var rows := {
		"money": money,
		"upgrades": {},
		"weapons": [],
		"ammo": [],
		"impounded": [],
	}
	for track in UPGRADES.keys():
		var tier: int = int(tiers[track])
		var prices: Array = UPGRADES[track]["prices"]
		rows["upgrades"][track] = {
			"name": String(UPGRADES[track]["name"]),
			"desc": String(UPGRADES[track]["desc"]),
			"effect": String(UPGRADES[track]["effect"]),
			"tier": tier,
			"next_price": int(prices[tier]) if tier < 3 else -1,
		}
	for wid in WEAPON_ORDER:
		if wid == "pistol":
			continue
		rows["weapons"].append({
			"id": wid,
			"name": String(WEAPONS[wid]["name"]),
			"price": int(WEAPONS[wid]["price"]),
			"owned": owned_weapons.has(wid),
			"desc": String(WEAPONS[wid]["desc"]),
		})
	for wid in owned_weapons:
		rows["ammo"].append({
			"id": String(wid),
			"name": String(WEAPONS[wid]["name"]),
			"box": int(WEAPONS[wid]["ammo_box"]),
			"price": int(WEAPONS[wid]["ammo_price"]),
			"reserve": int(ammo[wid]["reserve"]),
		})
	for rec in impounded:
		rows["impounded"].append({
			"label": String(rec.get("label", "?")),
			"fee": int(rec.get("fee", 0)),
		})
	return rows


func buy_upgrade(track: String) -> Dictionary:
	if not UPGRADES.has(track):
		return {"ok": false, "msg": "No such upgrade."}
	var tier: int = int(tiers[track])
	if tier >= 3:
		return {"ok": false, "msg": "%s is already MAX." % String(UPGRADES[track]["name"])}
	var price: int = int(UPGRADES[track]["prices"][tier])
	if _gs == null or not bool(_gs.call("spend_money", price)):
		return {"ok": false, "msg": "Not enough money — %s T%d costs $%d." % [String(UPGRADES[track]["name"]), tier + 1, price]}
	tiers[track] = tier + 1
	if _main != null and _main.get("car") != null:
		apply_upgrades_to_car(_main.get("car"))
	# The driven car (stolen / police / Repo wagon) gets them too —
	# upgrades belong to the player, not to one car.
	if _main != null and _main.has_method("_driven_car"):
		var dc: Node = _main._driven_car()
		if dc != null and dc != _main.get("car"):
			apply_upgrades_to_car(dc)
	money = int(_gs.get("money"))
	save_profile()
	return {"ok": true, "msg": "%s T%d bought — $%d." % [String(UPGRADES[track]["name"]), tier + 1, price]}


func buy_weapon(wid: String) -> Dictionary:
	if not WEAPONS.has(wid) or wid == "pistol":
		return {"ok": false, "msg": "No such weapon."}
	if owned_weapons.has(wid):
		return {"ok": false, "msg": "%s already owned." % String(WEAPONS[wid]["name"])}
	var price: int = int(WEAPONS[wid]["price"])
	if _gs == null or not bool(_gs.call("spend_money", price)):
		return {"ok": false, "msg": "Not enough money — %s costs $%d." % [String(WEAPONS[wid]["name"]), price]}
	owned_weapons.append(wid)
	ammo[wid] = {"mag": int(WEAPONS[wid]["mag"]), "reserve": 0}
	money = int(_gs.get("money"))
	select_weapon(wid)  # buying a weapon equips it
	save_profile()
	return {"ok": true, "msg": "%s bought — $%d. Ammo sold separately." % [String(WEAPONS[wid]["name"]), price]}


func buy_ammo(wid: String) -> Dictionary:
	if not WEAPONS.has(wid) or not owned_weapons.has(wid):
		return {"ok": false, "msg": "You do not own that weapon."}
	var price: int = int(WEAPONS[wid]["ammo_price"])
	if _gs == null or not bool(_gs.call("spend_money", price)):
		return {"ok": false, "msg": "Not enough money — ammo costs $%d." % price}
	ammo[wid]["reserve"] = int(ammo[wid]["reserve"]) + int(WEAPONS[wid]["ammo_box"])
	if wid == current_weapon and _gs != null:
		_gs.call("add_ammo", int(WEAPONS[wid]["ammo_box"]))
	money = int(_gs.get("money"))
	save_profile()
	return {"ok": true, "msg": "+%d %s rounds — $%d." % [int(WEAPONS[wid]["ammo_box"]), String(WEAPONS[wid]["name"]), price]}


# ------------------------------------------------------------------ weapons

func select_weapon(wid: String) -> bool:
	if not owned_weapons.has(wid) or _gs == null or _weapons == null:
		return false
	# Stash the outgoing weapon's live mag + reserve.
	ammo[current_weapon] = {"mag": int(_gs.get("ammo_mag")), "reserve": int(_gs.get("ammo_reserve"))}
	current_weapon = wid
	var st: Dictionary = ammo[wid]
	_gs.set("mag_size", int(WEAPONS[wid]["mag"]))
	_gs.call("set_ammo", int(st["mag"]), int(st["reserve"]))
	if _weapons.has_method("set_current_weapon"):
		_weapons.set_current_weapon(wid)
	if _main != null and _main.has_method("_refresh_weapon_ui"):
		_main._refresh_weapon_ui()
	save_profile()
	return true


## Q key / SWAP button: next owned weapon, wrapping around.
func cycle_weapon() -> String:
	if owned_weapons.size() <= 1:
		return current_weapon
	var idx: int = owned_weapons.find(current_weapon)
	var next_id: String = String(owned_weapons[(idx + 1) % owned_weapons.size()])
	select_weapon(next_id)
	return next_id


func apply_upgrades_to_car(car_node: Node) -> void:
	if car_node == null or not is_instance_valid(car_node):
		return
	if "top_speed_mult" in car_node:
		car_node.set("top_speed_mult", engine_speed_mult(int(tiers["engine"])))
	if "brake_mult" in car_node:
		car_node.set("brake_mult", brakes_mult(int(tiers["brakes"])))
	if "armour_tier" in car_node:
		car_node.set("armour_tier", int(tiers["armour"]))


# ------------------------------------------------------------------ impound

func is_impounded(car_node: Node) -> bool:
	return car_node != null and is_instance_valid(car_node) and bool(car_node.get_meta("impounded", false))


## Busted in `car_node` at `stars` wanted: park it in the lot, charge
## the fee on reclaim. Returns the record (or {} if nothing to impound
## — on foot, Repo wagon, jacked police car: those are not yours).
func impound_car(car_node: Node, stars: int) -> Dictionary:
	if car_node == null or not is_instance_valid(car_node):
		return {}
	if _main == null:
		return {}
	var kind := ""
	var label := ""
	var parked_index := -1
	if car_node == _main.get("car"):
		kind = "player"
		label = "YOUR SEDAN"
	elif _main.get("carjacking") != null and bool(_main.get("carjacking").call("is_parked_civilian", car_node)):
		kind = "parked"
		label = "STOLEN CAR"
		var cars: Array = _main.get("carjacking").call("parked_cars")
		parked_index = cars.find(car_node)
	else:
		return {}  # Repo wagon / jacked police car: not yours to impound
	var fee: int = impound_fee(stars)
	var rec := {"kind": kind, "label": label, "fee": fee, "parked_index": parked_index}
	impounded.append(rec)
	car_node.set_meta("impounded", true)
	if car_node.has_method("set_physics_process"):
		car_node.set_physics_process(false)
	if "speed" in car_node:
		car_node.set("speed", 0.0)
	car_node.global_position = Vector3(IMPOUND_LOT.x, float(_main.call("sample_height", IMPOUND_LOT.x, IMPOUND_LOT.z)) + 0.5, IMPOUND_LOT.z)
	save_profile()
	print("PROGRESSION impounded %s fee=$%d stars=%d" % [label, fee, stars])
	return rec


## Pay the fee and get the car back at the Papa Auto Parts garage.
func reclaim_impounded(index: int) -> Dictionary:
	if index < 0 or index >= impounded.size():
		return {"ok": false, "msg": "No such car."}
	var rec: Dictionary = impounded[index]
	var fee: int = int(rec.get("fee", 0))
	if _gs == null or not bool(_gs.call("spend_money", fee)):
		return {"ok": false, "msg": "Not enough money — reclaim costs $%d." % fee}
	var car_node: Node = null
	if String(rec.get("kind", "")) == "player":
		car_node = _main.get("car")
	elif int(rec.get("parked_index", -1)) >= 0 and _main.get("carjacking") != null:
		var cars: Array = _main.get("carjacking").call("parked_cars")
		var pi: int = int(rec.get("parked_index", -1))
		if pi < cars.size():
			car_node = cars[pi]
	if car_node != null and is_instance_valid(car_node):
		car_node.set_meta("impounded", false)
		var gy: float = float(_main.call("sample_height", SHOP_POS.x, SHOP_POS.z))
		car_node.global_position = Vector3(SHOP_POS.x, gy + 0.5, SHOP_POS.z)
		if car_node.has_method("set_physics_process"):
			car_node.set_physics_process(false)
		if "speed" in car_node:
			car_node.set("speed", 0.0)
	impounded.remove_at(index)
	money = int(_gs.get("money"))
	save_profile()
	return {"ok": true, "msg": "%s reclaimed — $%d. It is parked at Papa Auto Parts." % [String(rec.get("label", "Car")), fee]}


## Fresh run (quit to menu): the lot is emptied — the sedan is back at
## the spawn via car.respawn, parked cars via carjacking.reset().
func clear_impound() -> void:
	impounded = []


# ------------------------------------------------------------------ probe

func debug_state() -> Dictionary:
	return {
		"money": money,
		"tiers": tiers.duplicate(),
		"owned": owned_weapons.duplicate(),
		"current": current_weapon,
		"ammo": ammo.duplicate(true),
		"impounded": impounded.duplicate(true),
		"shop_pos": SHOP_POS,
		"shop_radius": SHOP_RADIUS,
		"lot": IMPOUND_LOT,
	}
