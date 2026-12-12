extends Node3D
## witnesses.gd — witness chunk (Hot Railed!!!, Dec 12).
##
## Process copied from how open-world crime games now handle heat: a
## crime is not reported by magic. Somebody has to see it, and somebody
## has to call it in.
##
##   - Police already see you, or you already have stars: the stars land
##     at once (the old behaviour).
##   - Otherwise the nearest walker who can see the crime (within
##     WITNESS_RANGE m, no building in between) phones the cops. After
##     CALL_TIME seconds the stars land.
##   - Reach the caller on foot (CATCH_RADIUS m) before then and the
##     call is cut off: no stars.
##   - Nobody sees it: no stars.
##
## Star amounts per crime are NOT changed (+1 shot, +1 kill, +1 car
## theft). Crimes during one call add up on that call (cap 5), so the
## total heat is the same as before once the call lands.
##
## Phone cost: 0 draw calls while nobody is calling. While a call runs:
## one red "!" Label3D over the caller (about 2 draws: text + outline).
## Building rays only when a crime happens (one per walker in range);
## during a call, one distance check per frame and one police sight
## check every POLICE_CHECK_EVERY s. No lights, no audio, no physics
## bodies.
##
## enabled = false gives the exact old instant heat. main.gd sets that
## for every older probe (--smoke, --driveby, --carjack ...), because
## their checks were written for instant stars. The --witness probe
## (bottom of this file) proves the new rules.

const WITNESS_RANGE := 30.0  # m a walker can see a crime from
const CALL_TIME := 5.0  # s from the crime until the stars land
const CATCH_RADIUS := 3.0  # m: reach the caller on foot to cut the call
const MAX_STARS := 5
const MARK_HEIGHT := 2.3  # m above the caller's feet for the "!"
const POLICE_CHECK_EVERY := 0.25  # s between police sight checks mid-call

var enabled := true

var _gs: Node = null
var _peds: Node = null
var _player: Node3D = null
var _police_sees: Callable = Callable()

var _caller_id := -1  # stable pedestrian id of the walker on the phone
var _caller_pos := Vector3.ZERO
var _timer := 0.0
var _pending := 0  # stars that land when the call goes through
var _reason := ""
var _police_clock := 0.0
var _mark: Label3D = null

# Probe counters (--witness).
var debug_calls_started := 0
var debug_calls_landed := 0
var debug_calls_cut := 0
var debug_unseen := 0


func setup(gs: Node, peds: Node, player: Node3D, police_sees: Callable) -> void:
	_gs = gs
	_peds = peds
	_player = player
	_police_sees = police_sees


func _ready() -> void:
	_mark = Label3D.new()
	_mark.name = "WitnessMark"
	_mark.text = "!"
	_mark.font_size = 160
	_mark.pixel_size = 0.005  # ~0.8 m tall: easy to spot on a phone
	_mark.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	_mark.modulate = Color(1.0, 0.15, 0.1)
	_mark.outline_size = 32
	_mark.outline_modulate = Color(0, 0, 0, 1)
	_mark.visible = false
	add_child(_mark)


## A crime worth `stars` happened at `origin`. Weapons (shots, kills)
## and main.gd (car theft nobody in uniform saw) call this.
func report(stars: int, reason: String, origin: Vector3) -> void:
	if stars <= 0 or _gs == null:
		return
	if not enabled:
		_gs.add_wanted(stars, reason)
		return
	if int(_gs.wanted) > 0 or _sees():
		_gs.add_wanted(stars, reason)
		return
	if _caller_id >= 0:
		# Same caller is still on the phone: this crime goes on the
		# same call (heat adds up, exactly like the old instant stars).
		_pending = mini(MAX_STARS, _pending + stars)
		return
	var id := -1
	if _peds != null and _peds.has_method("find_witness"):
		id = int(_peds.find_witness(origin, WITNESS_RANGE))
	if id < 0:
		debug_unseen += 1
		print("WITNESS none: %s unseen, no heat" % reason)
		return
	_caller_id = id
	_timer = CALL_TIME
	_pending = mini(MAX_STARS, stars)
	_reason = reason
	_police_clock = 0.0
	var pos: Vector3 = _peds.witness_position(id)
	_caller_pos = pos if pos.is_finite() else origin
	debug_calls_started += 1
	_place_mark()
	print("WITNESS call started: ped %d saw %s (+%d in %.0f s)" % [id, reason, _pending, CALL_TIME])


func is_calling() -> bool:
	return _caller_id >= 0


## Whole seconds until the call lands (for the HUD hint).
func seconds_left() -> int:
	return int(ceil(maxf(0.0, _timer)))


## Drop the call with no stars (fresh run, death, quit to menu).
func cancel(reason: String = "") -> void:
	if _caller_id < 0:
		return
	_caller_id = -1
	_pending = 0
	_mark.visible = false
	if reason != "":
		print("WITNESS call dropped: %s" % reason)


func _physics_process(delta: float) -> void:
	if _probe_main != null:
		_probe_step(delta)
	if _caller_id < 0 or _gs == null:
		return
	if int(_gs.get("health")) <= 0:
		cancel("player down")
		return
	# Police saw you while the call ran, or other heat came in: the call
	# no longer matters — its stars land now.
	_police_clock += delta
	var police_now := false
	if _police_clock >= POLICE_CHECK_EVERY:
		_police_clock = 0.0
		police_now = _sees()
	if int(_gs.wanted) > 0 or police_now:
		_land("police already on it")
		return
	if _peds != null:
		var pos: Vector3 = _peds.witness_position(_caller_id)
		if pos.is_finite():
			_caller_pos = pos
	# Catch the caller on foot: the call is cut off, no stars.
	if _player != null and is_instance_valid(_player) and not bool(_player.get("is_in_car")):
		var dx := _player.global_position.x - _caller_pos.x
		var dz := _player.global_position.z - _caller_pos.z
		if dx * dx + dz * dz <= CATCH_RADIUS * CATCH_RADIUS:
			debug_calls_cut += 1
			cancel("caller caught, call cut off (no heat)")
			return
	_timer -= delta
	if _timer <= 0.0:
		_land("witness called it in")
		return
	_place_mark()


func _land(why: String) -> void:
	var stars := _pending
	var reason := _reason
	_caller_id = -1
	_pending = 0
	_mark.visible = false
	debug_calls_landed += 1
	_gs.add_wanted(stars, "%s (%s)" % [reason, why])


func _place_mark() -> void:
	_mark.global_position = _caller_pos + Vector3.UP * MARK_HEIGHT
	_mark.visible = true


func _sees() -> bool:
	if _police_sees.is_valid():
		return bool(_police_sees.call())
	return false


# ---------------------------------------------------------------- --witness probe
## Headless proof of the rules above. main.gd calls start_probe(self)
## when the game is run with -- --witness. Each check prints
## "WITNESS CHECK <name> PASS|FAIL <detail>", then one RESULT line, then
## the game quits. Spots are quiet streets far from the police loop and
## the police station, so no officer sees the player.

const PROBE_SPOTS := [
	Vector3(896.3, 0.0, -198.0),
	Vector3(1303.1, 0.0, -205.0),
	Vector3(909.6, 0.0, 1499.7),
	Vector3(-1403.7, 0.0, -1596.3),
]
const PROBE_NEAR := 8.0  # m: the planted witness stands this close
const PROBE_FAR := 70.0  # m: every other walker is parked this far away

var _probe_main: Node = null
var _probe_stage := 0
var _probe_time := 0.0
var _probe_spot := 0
var _probe_failures := 0
var _probe_landed0 := 0
var _probe_cut0 := 0
var _probe_hint_ok := false
var _probe_mark_ok := false


func start_probe(main: Node) -> void:
	_probe_main = main
	_probe_stage = 0
	_probe_time = 0.0
	print("WITNESS PROBE start")


func _check(check_name: String, ok: bool, detail: String) -> void:
	if not ok:
		_probe_failures += 1
	print("WITNESS CHECK %s %s %s" % [check_name, "PASS" if ok else "FAIL", detail])


func _next(stage: int) -> void:
	_probe_stage = stage
	_probe_time = 0.0


func _probe_finish() -> void:
	print("WITNESS RESULT failures=%d calls_started=%d landed=%d cut=%d unseen=%d" % [
		_probe_failures, debug_calls_started, debug_calls_landed, debug_calls_cut, debug_unseen])
	_probe_main = null
	get_tree().quit()


func _probe_ground(x: float, z: float) -> float:
	if _probe_main != null and _probe_main.has_method("sample_height"):
		return float(_probe_main.sample_height(x, z))
	return 0.0


func _probe_teleport(pos: Vector3) -> void:
	if _player == null:
		return
	if bool(_player.get("is_in_car")) and _player.has_method("exit_car"):
		_player.exit_car()
	var y := _probe_ground(pos.x, pos.z) + 1.0
	_player.global_position = Vector3(pos.x, y, pos.z)
	if _player is CharacterBody3D:
		(_player as CharacterBody3D).velocity = Vector3.ZERO


## Park walker 0 PROBE_NEAR m from the player (first direction with no
## building in the way) and every other walker PROBE_FAR m away.
## Returns the planted walker's stable id, or -1.
func _probe_plant(near: bool) -> int:
	if _peds == null or _player == null:
		return -1
	var count := int(_peds.crowd_count())
	var p := _player.global_position
	for i in range(1, count):
		var a := TAU * float(i) / float(maxi(1, count))
		var fx := p.x + cos(a) * PROBE_FAR
		var fz := p.z + sin(a) * PROBE_FAR
		_peds.debug_place_pedestrian(i, Vector3(fx, _probe_ground(fx, fz) + 0.05, fz), 0.0)
	if count == 0:
		return -1
	if not near:
		_peds.debug_place_pedestrian(0, Vector3(p.x + PROBE_FAR, _probe_ground(p.x + PROBE_FAR, p.z) + 0.05, p.z), 0.0)
		return -1
	var dirs := [Vector2(1, 0), Vector2(0, 1), Vector2(-1, 0), Vector2(0, -1)]
	for d in dirs:
		var x: float = p.x + d.x * PROBE_NEAR
		var z: float = p.z + d.y * PROBE_NEAR
		_peds.debug_place_pedestrian(0, Vector3(x, _probe_ground(x, z) + 0.05, z), 0.0)
		var id := int(_peds.find_witness(p, WITNESS_RANGE))
		if id >= 0:
			return id
	return -1


func _probe_step(delta: float) -> void:
	_probe_time += delta
	match _probe_stage:
		0:  # go to a quiet spot and let the crowd stream in
			if _probe_spot >= PROBE_SPOTS.size():
				_check("setup", false, "no spot had walkers and no police in sight")
				_probe_finish()
				return
			_probe_teleport(PROBE_SPOTS[_probe_spot])
			_gs.clear_wanted("witness probe")
			_next(1)
		1:
			if _probe_time < 4.0:
				return
			var crowd := int(_peds.crowd_count())
			var seen := _sees()
			if crowd < 2 or seen:
				print("WITNESS spot %d skipped: crowd=%d police_sees=%s" % [_probe_spot, crowd, str(seen)])
				_probe_spot += 1
				_next(0)
				return
			_check("setup", true, "spot=%s crowd=%d police_sees=false" % [str(PROBE_SPOTS[_probe_spot]), crowd])
			_next(2)
		2:  # call_lands: a seen crime gives NO star at once ...
			var id := _probe_plant(true)
			if id < 0:
				_check("plant_witness", false, "no direction had a clear line of sight")
				_probe_spot += 1
				_next(0)
				return
			_probe_landed0 = debug_calls_landed
			_probe_hint_ok = false
			_probe_mark_ok = false
			report(1, "probe shot", _player.global_position)
			_check("seen_no_instant_star", int(_gs.wanted) == 0 and is_calling(),
				"wanted=%d calling=%s caller=%d" % [int(_gs.wanted), str(is_calling()), _caller_id])
			_next(3)
		3:  # ... the HUD hint and the "!" show during the call ...
			if _probe_time >= 1.0 and _probe_time < 1.1:
				var hud: Node = _probe_main.get("hud")
				var hint := ""
				if hud != null and hud.has_method("debug_heat_hint"):
					hint = String(hud.debug_heat_hint())
				_probe_hint_ok = hint.begins_with("WITNESS")
				_probe_mark_ok = _mark.visible
			if _probe_time < CALL_TIME + 0.5:
				return
			_check("hud_hint_during_call", _probe_hint_ok, "hint started with WITNESS=%s" % str(_probe_hint_ok))
			_check("mark_during_call", _probe_mark_ok and not _mark.visible,
				"mark shown mid-call=%s hidden after=%s" % [str(_probe_mark_ok), str(not _mark.visible)])
			# ... and the star lands when the call goes through.
			_check("call_lands", int(_gs.wanted) == 1 and debug_calls_landed == _probe_landed0 + 1,
				"wanted=%d landed %d -> %d" % [int(_gs.wanted), _probe_landed0, debug_calls_landed])
			_gs.clear_wanted("witness probe")
			_next(4)
		4:  # catch_cuts: run to the caller and the call is cut off
			if _probe_time < 0.5:
				return
			var id2 := _probe_plant(true)
			if id2 < 0:
				_check("catch_cuts", false, "could not plant a witness")
				_next(6)
				return
			_probe_cut0 = debug_calls_cut
			report(1, "probe shot", _player.global_position)
			var cp: Vector3 = _peds.witness_position(_caller_id) if is_calling() else Vector3.INF
			if cp.is_finite():
				_probe_teleport(cp + Vector3(1.0, 0.0, 0.0))
			_next(5)
		5:
			if _probe_time < CALL_TIME + 0.5:
				return
			_check("catch_cuts", int(_gs.wanted) == 0 and debug_calls_cut == _probe_cut0 + 1 and not is_calling(),
				"wanted=%d cut %d -> %d calling=%s" % [int(_gs.wanted), _probe_cut0, debug_calls_cut, str(is_calling())])
			_gs.clear_wanted("witness probe")
			_probe_teleport(PROBE_SPOTS[_probe_spot])
			_next(6)
		6:  # unseen_no_heat: nobody within range sees it
			if _probe_time < 0.5:
				return
			var unseen0 := debug_unseen
			_probe_plant(false)
			report(1, "probe shot", _player.global_position)
			_check("unseen_no_heat", int(_gs.wanted) == 0 and not is_calling() and debug_unseen == unseen0 + 1,
				"wanted=%d calling=%s unseen %d -> %d" % [int(_gs.wanted), str(is_calling()), unseen0, debug_unseen])
			_next(7)
		7:  # already_wanted_instant: with stars, more heat lands at once
			_gs.set_wanted(1)
			report(1, "probe shot", _player.global_position)
			_check("already_wanted_instant", int(_gs.wanted) == 2 and not is_calling(),
				"wanted=%d calling=%s (need 2, no call)" % [int(_gs.wanted), str(is_calling())])
			_gs.clear_wanted("witness probe")
			_next(8)
		8:  # legacy_off: enabled = false is the exact old instant star
			enabled = false
			report(1, "probe shot", _player.global_position)
			_check("legacy_off_instant", int(_gs.wanted) == 1 and not is_calling(),
				"wanted=%d calling=%s (need 1, no call)" % [int(_gs.wanted), str(is_calling())])
			enabled = true
			_gs.clear_wanted("witness probe")
			_next(9)
		9:  # real_shot: the real FIRE path goes through the witness
			if _probe_time < 0.5:
				return
			var id3 := _probe_plant(true)
			if id3 < 0:
				_check("real_shot", false, "could not plant a witness")
				_probe_finish()
				return
			_gs.reload_ammo()
			var fired := false
			if _probe_main.has_method("_shoot_from_camera"):
				fired = bool(_probe_main._shoot_from_camera())
			_check("real_shot_no_instant_star", fired and int(_gs.wanted) == 0 and is_calling(),
				"fired=%s wanted=%d calling=%s" % [str(fired), int(_gs.wanted), str(is_calling())])
			_next(10)
		10:
			if _probe_time < CALL_TIME + 0.5:
				return
			_check("real_shot_star_lands", int(_gs.wanted) >= 1 and not is_calling(),
				"wanted=%d calling=%s" % [int(_gs.wanted), str(is_calling())])
			_probe_finish()
