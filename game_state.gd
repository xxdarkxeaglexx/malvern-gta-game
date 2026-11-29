extends Node
## game_state.gd — Chunk 3 (Malvern crime-game v2)
##
## Single source of truth for the run's numbers: health, money, ammo,
## wanted level. Autoload-READY but NOT registered here — the coordinator
## wires it (add as autoload "GameState" in project.godot, or add the node
## as a child of Main and pass the reference around; see SYSTEMS_README.md).
##
## No class_name on purpose: the autoload name and a global class name
## would collide. Other scripts take this node as a plain `Node` reference
## and call its methods / connect its signals (duck-typed).
##
## Wanted rules (full table in SYSTEMS_README.md):
##   - Shooting in public: +1 star. Killing someone: +1 star. Max 5.
##   - Wanted decays 1 star per WANTED_DECAY_SECONDS (25 s) while the
##     player is out of police sight AND commits no new crime.
##   - Any new crime (add_wanted) restarts the decay clock.
##   - Being seen (player_hidden == false) pauses decay entirely.

signal wanted_changed(stars: int)
signal money_changed(amount: int)
signal ammo_changed(mag: int, reserve: int)
signal health_changed(hp: int)

const MAX_HEALTH := 100
const MAX_WANTED := 5
const MAG_SIZE := 12  # starting pistol; progression chunk: the live mag
	# size follows the current weapon (see mag_size below).
const WANTED_DECAY_SECONDS := 25.0

var health: int = MAX_HEALTH
var money: int = 0
var ammo_mag: int = 0
var ammo_reserve: int = 0
var wanted: int = 0
# Progression chunk: the current weapon's magazine size (pistol 12,
# SMG 30, shotgun 6). progression.gd sets this on weapon switch; the
# pistol default keeps every old caller working unchanged.
var mag_size: int = MAG_SIZE

var _decay_timer: float = 0.0


# ------------------------------------------------------------------ money

func add_money(n: int) -> void:
	if n == 0:
		return
	money = maxi(0, money + n)
	money_changed.emit(money)


func can_afford(n: int) -> bool:
	return n <= 0 or money >= n


## Returns true and deducts if affordable, false (no change) otherwise.
func spend_money(n: int) -> bool:
	if n <= 0:
		return true
	if money < n:
		return false
	money -= n
	money_changed.emit(money)
	return true


# ------------------------------------------------------------------ wanted

## Raises wanted by n (clamped 0..5). Any crime restarts the decay clock.
## `reason` is only for the debug log (e.g. "shots fired", "kill").
func add_wanted(n: int, reason: String = "") -> void:
	if n <= 0:
		return
	_decay_timer = 0.0
	var before: int = wanted
	wanted = mini(MAX_WANTED, wanted + n)
	if wanted != before:
		wanted_changed.emit(wanted)
	if reason != "":
		print("WANTED %d (+%d: %s)" % [wanted, n, reason])


## Call every physics frame from Main. `player_hidden` is true when no
## police can see the player (chunk 4 police supplies this; until then the
## coordinator may pass `wanted == 0 or <no police nearby>` logic, or
## simply `true` once the player stops committing crimes — see README).
## Decays 1 star per WANTED_DECAY_SECONDS while hidden; being seen
## (player_hidden == false) resets the timer, it does not just pause it.
func decay_wanted(delta: float, player_hidden: bool) -> void:
	if wanted <= 0:
		_decay_timer = 0.0
		return
	if not player_hidden:
		_decay_timer = 0.0
		return
	_decay_timer += delta
	while _decay_timer >= WANTED_DECAY_SECONDS and wanted > 0:
		_decay_timer -= WANTED_DECAY_SECONDS
		wanted -= 1
		wanted_changed.emit(wanted)


## Full clear (e.g. busted/escape payoff in a later chunk). Emits if changed.
func clear_wanted(reason: String = "") -> void:
	if wanted == 0:
		return
	wanted = 0
	_decay_timer = 0.0
	wanted_changed.emit(wanted)
	if reason != "":
		print("WANTED cleared: %s" % reason)


# ------------------------------------------------------------------ health

## Returns true if this damage killed the player (hp reached 0).
func take_damage(n: int) -> bool:
	if n <= 0 or health <= 0:
		return health <= 0
	health = maxi(0, health - n)
	health_changed.emit(health)
	return health <= 0


func heal(n: int) -> void:
	if n <= 0 or health >= MAX_HEALTH:
		return
	health = mini(MAX_HEALTH, health + n)
	health_changed.emit(health)


# ------------------------------------------------------------------ ammo

## Consumes one round from the magazine. False if the mag is empty.
func spend_round() -> bool:
	if ammo_mag <= 0:
		return false
	ammo_mag -= 1
	ammo_changed.emit(ammo_mag, ammo_reserve)
	return true


## Moves rounds from reserve into the magazine (up to the current
## weapon's mag size). Returns the number of rounds moved (0 if mag
## full or reserve empty).
func reload_ammo() -> int:
	if ammo_mag >= mag_size or ammo_reserve <= 0:
		return 0
	var moved: int = mini(mag_size - ammo_mag, ammo_reserve)
	ammo_mag += moved
	ammo_reserve -= moved
	ammo_changed.emit(ammo_mag, ammo_reserve)
	return moved


func add_ammo(n: int) -> void:
	if n <= 0:
		return
	ammo_reserve += n
	ammo_changed.emit(ammo_mag, ammo_reserve)


## Direct set (loading a save, debug, giving the starting loadout).
func set_ammo(mag: int, reserve: int) -> void:
	ammo_mag = clampi(mag, 0, mag_size)
	ammo_reserve = maxi(0, reserve)
	ammo_changed.emit(ammo_mag, ammo_reserve)



## Integration aliases (added by coordinator): the police + emergency
## chunks call these names. set_wanted keeps GameState the single source
## of truth for wanted; heal_player/add_health are float-tolerant heal().
func set_wanted(stars: int) -> void:
	stars = clampi(stars, 0, MAX_WANTED)
	if stars == wanted:
		return
	wanted = stars
	_decay_timer = 0.0
	wanted_changed.emit(wanted)


var _heal_frac := 0.0  # fractional healing accumulator (see heal_player)


func heal_player(amount: float) -> void:
	# Accumulate fractions: healing 10 HP/s means ~0.17 HP/frame, and
	# ceil()ing every frame would heal ~60 HP/s instead (found in smoke).
	_heal_frac += amount
	var whole: int = int(_heal_frac)
	if whole > 0:
		_heal_frac -= float(whole)
		heal(whole)


func add_health(amount: float) -> void:
	heal_player(amount)

# ------------------------------------------------------------------ reset

## Fresh run: full health, no money, no ammo, no heat. Emits all signals.
func reset_all() -> void:
	health = MAX_HEALTH
	money = 0
	ammo_mag = 0
	ammo_reserve = 0
	wanted = 0
	_decay_timer = 0.0
	health_changed.emit(health)
	money_changed.emit(money)
	ammo_changed.emit(ammo_mag, ammo_reserve)
	wanted_changed.emit(wanted)
