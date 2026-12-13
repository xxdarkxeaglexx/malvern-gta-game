extends Control
## Touch controls — controls-fix chunk (Godot 4.3, gl_compatibility).
##
## ONE dispatcher owns every finger (Open Theft Auto touch_hud.gd pattern):
## a single _input tracks one touch index per job (move / look / fire /
## buttons) and publishes plain state. No per-Control _gui_input, no
## Buttons taking input — the Buttons below are VISUALS ONLY
## (mouse_filter IGNORE); the dispatcher hit-tests them by shape.
##
## Why: the old layout had the MOVE stick, LOOK stick and FIRE/RELOAD
## Buttons each owning their own input, so one control could swallow or
## fight another finger's touch — and shoot-while-moving was only ever
## proven by emitting a signal, never by a real second finger.
##
## Rules (OTA, adapted to Malvern's 720p portrait phone):
##   1. Buttons are hit-tested FIRST, by shape — a tap on FIRE can never
##      become a look-drag. FIRE's hit circle is 168 px diameter
##      (radius 84 x button-size scale), bigger than its 150 px visual.
##   2. Floating MOVE stick: any on-foot touch on the left half spawns
##      the stick at the thumb (joystick.gd is the visual + state holder,
##      driven via simulate_vector). No fixed circle to miss.
##   3. Drag-anywhere look: any touch on the right half is a look drag
##      (camera_stick.gd visual, driven via simulate_look). No fixed
##      LOOK circle at all.
##   4. Sprint needs no extra reach: pushing the stick past 0.85
##      magnitude sprints (OR'd with the RUN button, which stays).
##   5. Latch safety (OTA): clear_touches() forgets every live finger,
##      so a held FIRE / stick can never latch across pause or menu.
##      main.gd calls it on pause, quit-to-menu and drive-state change.
##   6. Touches in the top 140 px strip are left alone — that is the
##      HUD bar (pause "II" button, compass, counters), which must keep
##      receiving its own taps.
##   7. Mouse events are NEVER swallowed here. The old code swallowed
##      emulated mouse events near a live touch (Godot's
##      emulate_mouse_from_touch) so a tap could not reach main.gd as a
##      click — but that also ate the emulated mouse RELEASE, and Buttons
##      fire on release (the default action mode), so every HUD Button
##      (pause "II", MISSIONS) went dead the moment the dispatcher was
##      active: the press reached the Button, the release never did. The
##      tap-to-shoot risk the swallow was protecting against is handled
##      properly in main.gd instead (deferred click-to-shoot: a click only
##      fires if no touch landed near it just after), so the dispatcher
##      leaves mouse events alone entirely. A real desktop mouse is
##      untouched either way.
##
## The game never talks to Controls — it polls state: the MOVE/LOOK
## stick nodes (get_move_vector / get_look_vector, with the settings
## dead zone + response curve applied there) and the same signals this
## node always emitted (shoot_started/stopped, gas/brake, steer,
## interact, reload, run). main.gd wiring is unchanged.
##
## Keyboard is NOT handled here — car.gd already polls WASD/arrows, and
## the player controller owns E / R / Shift / Space.
##
## Layout (GTA 3 style): no control overlaps any other.
## Dec 12 UI reboot, step 2 (new button layout): the right thumb works
## an arc around the big corner button instead of a tall column.
##   bottom-left   floating MOVE stick (spawns at the thumb) + RUN above
##                 it on foot; big steer < > (120 px) in the same corner
##                 while driving
##   bottom-right  FIRE (big, corner). Arc around it, all within one
##                 thumb reach: RELOAD straight above, SWAP on the
##                 diagonal, ENTER to the left. Driving uses the same
##                 slots: GAS corner, BRAKE above, FIRE on the diagonal,
##                 EXIT to the left. Nothing sits higher than RELOAD /
##                 BRAKE any more, so no button runs into the top-right
##                 HUD (wanted pipes, FPS, speed) even at Large size —
##                 the old SWAP / car-FIRE slot at the top of the column
##                 did.
##   bottom row, right side: RADIO left of ENTER/EXIT (step 1 moved
##                 both out of the centre column, under the crosshair).
## Dec 12 UI reboot, step 3 (new button look): every button is a dark
## see-through panel with a bright colour-coded border, round corners
## (FIRE and GAS are full circles, matching their round hit circles)
## and big white text. Colours: FIRE red, GAS green,
## BRAKE orange, RELOAD gold, SWAP blue, ENTER/EXIT teal, RADIO pink,
## RUN and steering white. A held button (FIRE, GAS, BRAKE, RUN,
## steering) fills with its colour while the finger is down. Only
## StyleBoxFlat (no textures, no shaders, no lights): same one panel +
## one label per button as Godot's default grey style.

signal steer_changed(value: float)  # +1 = left, -1 = right (car.gd convention)
signal gas_changed(pressed: bool)
signal brake_changed(pressed: bool)
signal shoot_started
signal shoot_stopped
signal interact_pressed
signal reload_pressed
signal swap_pressed  # progression chunk: cycle the equipped weapon (tap-only, like RELOAD)
signal radio_pressed  # radio chunk: cycle the radio station (tap-only, like SWAP)
signal run_changed(running: bool)

const TOP_STRIP := 140.0       # px: HUD bar — dispatcher leaves it alone
const STICK_RADIUS := 90.0     # px of finger travel = full stick deflection
const FIRE_HIT_RADIUS := 84.0  # px: FIRE hit circle (168 px diameter)
const BUTTON_HIT_RADIUS := 55.0  # px: RELOAD / BRAKE hit circles (x scale)
const SPRINT_MAG := 0.85       # stick push past this sprints (OTA)

var fire_held := false  # polled by main.gd via shoot_started/stopped

var _left_down := false
var _right_down := false
var _driving := true
# Button-size scaling (menu + settings chunk): base geometry is recorded
# once at build; set_button_scale() re-derives every offset + font size
# from it, so Small / Medium / Large keep the GTA 3 layout proportions.
var _btn_scale := 1.0
var _btn_base := {}  # name -> {node, ox, oy, w, h, font}
# Step 3 look: button -> {"accent": Color, "round": bool, "idle":
# StyleBoxFlat, "held": StyleBoxFlat}. Re-built by _apply_look on
# every size change so borders and corners scale with the button.
var _btn_look := {}
const LOOK_BG := Color(0.04, 0.03, 0.06, 0.55)  # dark see-through panel
const LOOK_BORDER_PX := 4.0  # border width at Medium size
const LOOK_CORNER_PX := 22.0  # corner radius at Medium (round buttons: half size)
const LOOK_HELD_ALPHA := 0.55  # held fill: the accent colour at this alpha

# One touch index per job (-1 = free). A finger keeps its job until lift,
# whatever else happens on screen — that is the whole point.
var _move_finger := -1
var _move_origin := Vector2.ZERO
var _look_finger := -1
var _look_origin := Vector2.ZERO
var _fire_finger := -1
var _gas_finger := -1
var _brake_finger := -1
var _run_finger := -1
var _steer_l_finger := -1
var _steer_r_finger := -1
var _touch_pos := {}  # index -> last viewport pos (mouse-dedupe)
# Last touch PRESS (play-fix): main.gd's deferred click-to-shoot asks
# whether a touch landed near a mouse press just after it — an emulated
# mouse press arrives BEFORE its touch, so only a delayed check can
# tell a phone tap from a real desktop click.
var _last_touch_press_pos := Vector2.ZERO
var _last_touch_press_msec := -1000000
var _run_held := false
var _sprint_active := false
var _run_emitted := false

var _joy: Control = null   # joystick.gd: MOVE visual + state (bound by main)
var _cam: Control = null   # camera_stick.gd: LOOK visual + state

var _btn_steer_left: Button
var _btn_steer_right: Button
var _btn_gas: Button
var _btn_brake: Button
var _btn_shoot: Button
var _btn_reload: Button
var _btn_swap: Button  # progression chunk: cycle weapon (SWAP)
var _btn_radio: Button  # radio chunk: cycle station (RADIO, tap-only)
var _btn_enter: Button
var _btn_run: Button
var _swap_owned := false  # SWAP only exists once the player owns 2+ weapons


func _ready() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	# Root sizing: FULL_RECT anchors alone leave this Control at (0,0)
	# (verified in a headless repro — Godot does not size a CanvasLayer
	# child from its anchors on entry), and a (0,0) parent puts every
	# button at its raw offset, i.e. offscreen. That is why v2's FIRE /
	# RELOAD / ENTER buttons were never visible or tappable. Size the root
	# from the viewport explicitly and keep it sized on rotation/resize.
	_resize_to_viewport()
	get_viewport().size_changed.connect(_resize_to_viewport)

	# --- bottom-left: steering (driving only — the floating MOVE stick
	# owns this corner on foot, the steer buttons sit here instead) ---
	# Step 2: 104x120 (was 90x90) so a thumb cannot miss while the
	# car moves; arrows drawn at 44 px.
	_btn_steer_left = _make_button("<", 0.0, 0.0, 24, -150, 104, 120, 44)
	_btn_steer_right = _make_button(">", 0.0, 0.0, 140, -150, 104, 120, 44)

	# --- bottom-left, above the stick corner: RUN (on foot only) ---
	_btn_run = _make_button("RUN", 0.0, 0.0, 24, -354, 200, 90, 30)

	# --- bottom-right corner: GAS / BRAKE (driving only; same slots as
	# FIRE / RELOAD, toggled by set_driving) ---
	_btn_gas = _make_button("GAS", 1.0, 1.0, -170, -170, 150, 150, 34)
	_btn_brake = _make_button("BRAKE", 1.0, 1.0, -165, -335, 140, 110, 30)

	# --- bottom-right corner: FIRE (big) + RELOAD above it. Step 2:
	# RELOAD / BRAKE are 140x110 (was 100x100) so the 30 px word fits
	# inside the button. ---
	_btn_shoot = _make_button("FIRE", 1.0, 1.0, -170, -170, 150, 150, 34)
	_btn_reload = _make_button("RELOAD", 1.0, 1.0, -165, -335, 140, 110, 30)

	# --- progression chunk: SWAP on foot. Step 2: on the diagonal of
	# the thumb arc, between RELOAD and ENTER (it used to sit at the top
	# of the right column, where Large size pushed it into the HUD).
	# Driving slot is still the RUN position, left side ---
	_btn_swap = _make_button("SWAP", 1.0, 1.0, -295, -290, 120, 110, 30)
	_btn_swap.visible = false

	# --- Dec 12 UI reboot, step 1: RADIO and ENTER / EXIT moved out of
	# the middle of the screen into the bottom row, right side, just left
	# of FIRE / GAS: [RADIO] [ENTER] [FIRE]. Same slots on foot and
	# driving. Both stay bottom-anchored to the right edge, so they keep
	# their place on any phone width. RADIO is still tap-only (no finger
	# captured); ENTER is still a rect hit-test. Gaps at every button
	# size: ENTER's right edge stays left of FIRE's 168 px hit circle,
	# and RADIO's hit circle stays left of ENTER (see _record_base).
	_btn_radio = _make_button("RADIO", 1.0, 1.0, -475, -110, 135, 90, 30)

	# --- bottom row, right side: ENTER / EXIT ---
	_btn_enter = _make_button("ENTER", 1.0, 1.0, -320, -110, 130, 90, 30)

	_record_base()
	set_driving(true)


## The stick nodes this dispatcher drives (visuals + polled state).
## main.gd calls this after creating them. They must run with
## external_control = true so their own _gui_input/_input stays out.
func bind_sticks(joy: Control, cam: Control) -> void:
	_joy = joy
	_cam = cam


## Forget every live finger (pause / menu / drive-state change). Emits
## the matching "released" signals so nothing latches: a held FIRE can
## never keep firing after resume, a held stick can never keep walking.
## No-op when nothing is active.
func clear_touches() -> void:
	if _move_finger == -1 and _look_finger == -1 and _fire_finger == -1 \
			and _gas_finger == -1 and _brake_finger == -1 and _run_finger == -1 \
			and _steer_l_finger == -1 and _steer_r_finger == -1:
		return
	_move_finger = -1
	_look_finger = -1
	_fire_finger = -1
	_gas_finger = -1
	_brake_finger = -1
	_run_finger = -1
	_steer_l_finger = -1
	_steer_r_finger = -1
	_touch_pos.clear()
	# Step 3 look: no button stays filled after pause / menu / drive change.
	for held_btn in [_btn_shoot, _btn_gas, _btn_brake, _btn_run, _btn_steer_left, _btn_steer_right]:
		_set_held(held_btn as Button, false)
	_left_down = false
	_right_down = false
	_run_held = false
	_sprint_active = false
	if fire_held:
		fire_held = false
		shoot_stopped.emit()
	gas_changed.emit(false)
	brake_changed.emit(false)
	_update_run()
	_emit_steer()
	if _joy != null:
		if _joy.has_method("simulate_vector"):
			_joy.simulate_vector(Vector2.ZERO)
		_joy.visible = false
	if _cam != null:
		if _cam.has_method("simulate_look"):
			_cam.simulate_look(Vector2.ZERO)
		_cam.visible = false


## Show the driving set (steer/GAS/BRAKE/FIRE) or the on-foot set
## (RUN/FIRE/RELOAD). GAS and FIRE used to share one slot, so FIRE was
## on-foot only — drive-by shooting (this chunk) gives FIRE its own
## slot while driving (step 2: the diagonal of the thumb arc). The
## FIRE hit circle (168 px) and the BRAKE hit circle (110 px) stay
## apart at every button size (centres 147 px apart at base, radii
## 84 + 55; everything scales together), so a BRAKE press can never
## become a shot. Geometry is re-applied here so the FIRE button jumps to its
## driving slot the moment the drive state changes.
func set_driving(driving: bool) -> void:
	_driving = driving
	var show_drive := driving
	_btn_steer_left.visible = show_drive
	_btn_steer_right.visible = show_drive
	_btn_gas.visible = show_drive
	_btn_brake.visible = show_drive
	_btn_run.visible = not show_drive
	_btn_shoot.visible = true
	_btn_reload.visible = not show_drive
	_btn_swap.visible = _swap_owned
	_btn_radio.visible = true  # radio chunk: always available, on foot + driving
	_btn_enter.visible = true
	_btn_enter.text = "EXIT" if driving else "ENTER"
	set_button_scale(_btn_scale)


## Progression chunk: SWAP appears once the player owns a second
## weapon, and stays until then (a button that does nothing is worse
## than no button). main calls this on ownership change.
func set_swap_visible(owned: bool) -> void:
	_swap_owned = owned
	if _btn_swap != null and is_instance_valid(_btn_swap):
		_btn_swap.visible = owned


func is_driving() -> bool:
	return _driving


## Record the as-built geometry of every button (called once in _ready).
func set_enter_label(text: String) -> void:
	## Carjacking chunk: the ENTER button reads STEAL / JACK / ENTER /
	## EXIT to match the prompt (main.gd applies it every frame from
	## player.get_interact_label()). set_driving still owns the
	## initial value; this only re-labels it.
	if _btn_enter != null and is_instance_valid(_btn_enter):
		_btn_enter.text = text


func _record_base() -> void:
	_btn_base = {
		# Step 2: bigger steer buttons, 104x120 (was 90x90), 12 px apart.
		# Right edge x=244 stays left of RADIO even on a 720 px wide screen.
		"STEER_L": {"node": _btn_steer_left, "ox": 24, "oy": -150, "w": 104, "h": 120, "font": 44},
		"STEER_R": {"node": _btn_steer_right, "ox": 140, "oy": -150, "w": 104, "h": 120, "font": 44},
		"RUN": {"node": _btn_run, "ox": 24, "oy": -354, "w": 200, "h": 90, "font": 30},
		"GAS": {"node": _btn_gas, "ox": -170, "oy": -170, "w": 150, "h": 150, "font": 34},
		"BRAKE": {"node": _btn_brake, "ox": -165, "oy": -335, "w": 140, "h": 110, "font": 30},
		"FIRE": {"node": _btn_shoot, "ox": -170, "oy": -170, "w": 150, "h": 150, "font": 34},
		# Drive-by: FIRE's slot while driving. Step 2: on the diagonal of
		# the thumb arc (centre W-235, H-235). Its 168 px hit circle is
		# 147 px from BRAKE's centre (needs > 84 + 55 = 139) and 198 px
		# from GAS's centre (needs > 168), and 125 px above EXIT's top
		# edge, so a BRAKE / GAS / EXIT press can never become a shot.
		# All of that scales with the button size, so it holds at Large.
		"FIRE_DRIVE": {"node": _btn_shoot, "ox": -295, "oy": -290, "w": 120, "h": 110, "font": 30},
		"RELOAD": {"node": _btn_reload, "ox": -165, "oy": -335, "w": 140, "h": 110, "font": 30},
		# Progression chunk: SWAP's slots — on foot on the arc diagonal
		# (same slot as FIRE while driving), driving in the RUN slot
		# (left side, like RUN).
		"SWAP": {"node": _btn_swap, "ox": -295, "oy": -290, "w": 120, "h": 110, "font": 30},
		"SWAP_DRIVE": {"node": _btn_swap, "ox": 24, "oy": -354, "w": 200, "h": 90, "font": 30},
		# Dec 12 UI reboot, step 1: bottom row, right side, left of FIRE.
		# At base scale: RADIO x = W-475..W-340, ENTER x = W-320..W-190,
		# FIRE hit circle reaches x = W-179. y = H-110..H-20 for both.
		"RADIO": {"node": _btn_radio, "ox": -475, "oy": -110, "w": 135, "h": 90, "font": 30},
		"ENTER": {"node": _btn_enter, "ox": -320, "oy": -110, "w": 130, "h": 90, "font": 30},
	}


## Resize every touch button by `scale` (0.8 Small / 1.0 Medium /
## 1.25 Large), re-derived from the recorded base geometry so the
## layout stays proportional and the overlap check still passes.
## The FIRE hit circle scales with it (see _in_circle).
func set_button_scale(scale: float) -> void:
	_btn_scale = scale
	for key in _btn_base.keys():
		if key == "FIRE_DRIVE" or key == "SWAP_DRIVE":
			continue  # applied below, as FIRE's / SWAP's driving geometry
		var d: Dictionary = _btn_base[key] as Dictionary
		if key == "FIRE" and _driving:
			# FIRE has two slots: the big on-foot one and the smaller
			# driving one above BRAKE. Re-derive from the right entry
			# so the button jumps slots with the drive state.
			d = _btn_base["FIRE_DRIVE"] as Dictionary
		var b: Button = d["node"] as Button
		if b == null or not is_instance_valid(b):
			continue
		if key == "SWAP":
			# SWAP's driving slot is the RUN slot (left side), but the
			# button was built right-anchored for its on-foot slot.
			# Flip its anchors so ox=24 lands on the left edge:
			# without this it sat at viewport_width+24, offscreen, and
			# the player could never swap weapons while driving
			# (found by the --radio probe's driving layout check —
			# no earlier probe checked the driving slot).
			if _driving:
				d = _btn_base["SWAP_DRIVE"] as Dictionary
				b.anchor_left = 0.0
				b.anchor_right = 0.0
			else:
				b.anchor_left = 1.0
				b.anchor_right = 1.0
		var ox: float = float(d["ox"]) * scale
		var oy: float = float(d["oy"]) * scale
		var w: float = float(d["w"]) * scale
		var h: float = float(d["h"]) * scale
		b.offset_left = ox
		b.offset_top = oy
		b.offset_right = ox + w
		b.offset_bottom = oy + h
		b.add_theme_font_size_override("font_size", maxi(16, int(roundf(float(d["font"]) * scale))))
		_apply_look(b, w, h, scale)  # step 3: borders + corners scale too


## Keep the root sized to the viewport (see _ready).
func _resize_to_viewport() -> void:
	position = Vector2.ZERO
	size = get_viewport().get_visible_rect().size


## Debug: rects of every touch button (global canvas coords) + visibility.
func get_button_rects() -> Dictionary:
	var out := {}
	var pairs: Array = [
		["STEER_L", _btn_steer_left], ["STEER_R", _btn_steer_right],
		["RUN", _btn_run], ["GAS", _btn_gas], ["BRAKE", _btn_brake],
		["FIRE", _btn_shoot], ["RELOAD", _btn_reload], ["SWAP", _btn_swap], ["RADIO", _btn_radio], ["ENTER", _btn_enter],
	]
	for pair in pairs:
		var b: Button = pair[1] as Button
		out[pair[0]] = {"rect": b.get_global_rect(), "visible": b.visible}
	return out


## Debug: the hit circles the dispatcher tests (name -> {centre, radius,
## visible}). FIRE's hit circle is bigger than its visual rect — that is
## the point (168 px diameter target).
func get_hit_circles() -> Dictionary:
	var out := {}
	var pairs: Array = [
		["FIRE", _btn_shoot, FIRE_HIT_RADIUS],
		["GAS", _btn_gas, FIRE_HIT_RADIUS],
		["RELOAD", _btn_reload, BUTTON_HIT_RADIUS],
		["BRAKE", _btn_brake, BUTTON_HIT_RADIUS],
	]
	for pair in pairs:
		var b: Button = pair[1] as Button
		out[pair[0]] = {
			"centre": b.get_global_rect().get_center(),
			"radius": float(pair[2]) * _btn_scale,
			"visible": b.visible,
		}
	return out


## Debug: problems among the VISIBLE buttons ("A overlaps B",
## "X offscreen"); empty list = clean layout. vp = viewport size.
func debug_layout_check(vp: Vector2) -> Array:
	var rects := get_button_rects()
	var problems: Array = []
	var names: Array = rects.keys()
	var screen := Rect2(Vector2.ZERO, vp)
	for i in names.size():
		var a: Dictionary = rects[names[i]] as Dictionary
		if not bool(a["visible"]):
			continue
		var ra: Rect2 = a["rect"] as Rect2
		if not screen.encloses(ra):
			problems.append("%s offscreen %s" % [str(names[i]), str(ra)])
		for j in range(i + 1, names.size()):
			var b: Dictionary = rects[names[j]] as Dictionary
			if not bool(b["visible"]):
				continue
			var rb: Rect2 = b["rect"] as Rect2
			if ra.intersects(rb):
				problems.append("%s overlaps %s" % [str(names[i]), str(names[j])])
	return problems


# ------------------------------------------------------------------ dispatcher

## The single input entry point. _input runs before GUI dispatch, so
## claiming a touch here (set_input_as_handled) is what stops it reaching
## the Buttons, the sticks, or main.gd's _unhandled_input — a tap on
## empty screen now does nothing at all. Mouse events are deliberately
## NOT touched here (see rule 7): Buttons need their emulated release.
func _input(event: InputEvent) -> void:
	if not is_visible_in_tree():
		clear_touches()
		return
	if event is InputEventScreenTouch:
		var t := event as InputEventScreenTouch
		if t.pressed:
			_on_press(t.index, t.position)
		else:
			_on_release(t.index, t.position)
	elif event is InputEventScreenDrag:
		var d := event as InputEventScreenDrag
		_on_drag(d.index, d.position)


func _on_press(index: int, pos: Vector2) -> void:
	_touch_pos[index] = pos
	_last_touch_press_pos = pos
	_last_touch_press_msec = Time.get_ticks_msec()
	# Top strip belongs to the HUD bar — do not claim it.
	if pos.y < TOP_STRIP:
		return
	# Buttons first, by shape: a tap on FIRE can never become a look-drag.
	if _try_button_press(index, pos):
		get_viewport().set_input_as_handled()
		return
	var vp := get_viewport().get_visible_rect().size
	if pos.x < vp.x * 0.5:
		if not _driving:
			_start_move(index, pos)
			get_viewport().set_input_as_handled()
		# Driving + left half + no button: nothing to do (steer is the
		# < > buttons). Do not claim it; it reaches nothing that shoots.
	else:
		_start_look(index, pos)
		get_viewport().set_input_as_handled()


func _on_drag(index: int, pos: Vector2) -> void:
	_touch_pos[index] = pos
	if index == _move_finger:
		var off := pos - _move_origin
		if off.length() > STICK_RADIUS:
			off = off.normalized() * STICK_RADIUS
		if _joy != null and _joy.has_method("simulate_vector"):
			_joy.simulate_vector(Vector2(off.x / STICK_RADIUS, -off.y / STICK_RADIUS))
		_sprint_active = off.length() / STICK_RADIUS > SPRINT_MAG
		_update_run()
		get_viewport().set_input_as_handled()
	elif index == _look_finger:
		var off2 := pos - _look_origin
		if off2.length() > STICK_RADIUS:
			off2 = off2.normalized() * STICK_RADIUS
		if _cam != null and _cam.has_method("simulate_look"):
			_cam.simulate_look(Vector2(off2.x / STICK_RADIUS, -off2.y / STICK_RADIUS))
		get_viewport().set_input_as_handled()
	elif index == _fire_finger or index == _gas_finger or index == _brake_finger \
			or index == _run_finger or index == _steer_l_finger or index == _steer_r_finger:
		# Held button: the finger may wander off the visual; the job
		# stays held until lift.
		get_viewport().set_input_as_handled()


func _on_release(index: int, _pos: Vector2) -> void:
	_touch_pos.erase(index)
	if index == _move_finger:
		_move_finger = -1
		_sprint_active = false
		_update_run()
		if _joy != null:
			if _joy.has_method("simulate_vector"):
				_joy.simulate_vector(Vector2.ZERO)
			_joy.visible = false
		get_viewport().set_input_as_handled()
	elif index == _look_finger:
		_look_finger = -1
		if _cam != null:
			if _cam.has_method("simulate_look"):
				_cam.simulate_look(Vector2.ZERO)
			_cam.visible = false
		get_viewport().set_input_as_handled()
	elif index == _fire_finger:
		_fire_finger = -1
		fire_held = false
		_set_held(_btn_shoot, false)
		shoot_stopped.emit()
		get_viewport().set_input_as_handled()
	elif index == _gas_finger:
		_gas_finger = -1
		_set_held(_btn_gas, false)
		gas_changed.emit(false)
		get_viewport().set_input_as_handled()
	elif index == _brake_finger:
		_brake_finger = -1
		_set_held(_btn_brake, false)
		brake_changed.emit(false)
		get_viewport().set_input_as_handled()
	elif index == _run_finger:
		_run_finger = -1
		_run_held = false
		_set_held(_btn_run, false)
		_update_run()
		get_viewport().set_input_as_handled()
	elif index == _steer_l_finger:
		_steer_l_finger = -1
		_left_down = false
		_set_held(_btn_steer_left, false)
		_emit_steer()
		get_viewport().set_input_as_handled()
	elif index == _steer_r_finger:
		_steer_r_finger = -1
		_right_down = false
		_set_held(_btn_steer_right, false)
		_emit_steer()
		get_viewport().set_input_as_handled()


## Buttons first. Returns true if the press belongs to a button (and the
## finger is now owned by that job). Priority: FIRE, GAS, RELOAD, BRAKE
## (hit circles), then ENTER, RUN, steer (rects). A button already held
## by another finger ignores a second press.
func _try_button_press(index: int, pos: Vector2) -> bool:
	if _btn_shoot.visible and _fire_finger == -1 \
			and _in_circle(pos, _btn_shoot, FIRE_HIT_RADIUS * _btn_scale):
		_fire_finger = index
		fire_held = true
		_set_held(_btn_shoot, true)
		shoot_started.emit()
		return true
	if _btn_gas.visible and _gas_finger == -1 \
			and _in_circle(pos, _btn_gas, FIRE_HIT_RADIUS * _btn_scale):
		_gas_finger = index
		_set_held(_btn_gas, true)
		gas_changed.emit(true)
		return true
	if _btn_reload.visible and _in_circle(pos, _btn_reload, BUTTON_HIT_RADIUS * _btn_scale):
		reload_pressed.emit()
		return true
	# SWAP (progression chunk): tap-only, no finger is captured.
	if _btn_swap.visible and _in_circle(pos, _btn_swap, BUTTON_HIT_RADIUS * _btn_scale):
		swap_pressed.emit()
		return true
	# RADIO (radio chunk): tap-only, no finger is captured.
	if _btn_radio.visible and _in_circle(pos, _btn_radio, BUTTON_HIT_RADIUS * _btn_scale):
		radio_pressed.emit()
		return true
	if _btn_brake.visible and _brake_finger == -1 \
			and _in_circle(pos, _btn_brake, BUTTON_HIT_RADIUS * _btn_scale):
		_brake_finger = index
		_set_held(_btn_brake, true)
		brake_changed.emit(true)
		return true
	if _btn_enter.visible and _btn_enter.get_global_rect().has_point(pos):
		interact_pressed.emit()
		return true
	if _btn_run.visible and _run_finger == -1 \
			and _btn_run.get_global_rect().has_point(pos):
		_run_finger = index
		_run_held = true
		_set_held(_btn_run, true)
		_update_run()
		return true
	if _btn_steer_left.visible and _steer_l_finger == -1 \
			and _btn_steer_left.get_global_rect().has_point(pos):
		_steer_l_finger = index
		_left_down = true
		_set_held(_btn_steer_left, true)
		_emit_steer()
		return true
	if _btn_steer_right.visible and _steer_r_finger == -1 \
			and _btn_steer_right.get_global_rect().has_point(pos):
		_steer_r_finger = index
		_right_down = true
		_set_held(_btn_steer_right, true)
		_emit_steer()
		return true
	return false


func _start_move(index: int, pos: Vector2) -> void:
	_move_finger = index
	_move_origin = pos
	if _joy != null:
		# Floating stick: the 220x220 visual centres on the thumb.
		_joy.position = pos - Vector2(110, 110)
		_joy.visible = true
		if _joy.has_method("simulate_vector"):
			_joy.simulate_vector(Vector2.ZERO)


func _start_look(index: int, pos: Vector2) -> void:
	_look_finger = index
	_look_origin = pos
	if _cam != null:
		_cam.position = pos - Vector2(110, 110)
		_cam.visible = true
		if _cam.has_method("simulate_look"):
			_cam.simulate_look(Vector2.ZERO)


func _in_circle(pos: Vector2, b: Button, radius: float) -> bool:
	return pos.distance_to(b.get_global_rect().get_center()) <= radius


## Was there a touch press near `pos` within the last `within_msec` ms?
## main.gd's deferred click-to-shoot asks this: an emulated mouse press
## arrives BEFORE its touch, so only a delayed check can tell a phone tap
## from a real desktop click.
func has_recent_touch_near(pos: Vector2, radius: float, within_msec: int) -> bool:
	return Time.get_ticks_msec() - _last_touch_press_msec <= within_msec \
		and pos.distance_to(_last_touch_press_pos) <= radius


## RUN = RUN button held OR stick pushed past SPRINT_MAG. Emit on change only.
func _update_run() -> void:
	var want := _run_held or _sprint_active
	if want != _run_emitted:
		_run_emitted = want
		run_changed.emit(want)


# ------------------------------------------------------------------ internals

## anchor_x: 0.0 = left edge, 0.5 = centre, 1.0 = right edge.
## ox/oy are offsets from the bottom edge (oy negative = above bottom).
## Buttons are VISUALS ONLY: mouse_filter IGNORE, so they never take
## input — the dispatcher hit-tests them (see _try_button_press).
func _make_button(text: String, anchor_x: float, _anchor_y: float, ox: int, oy: int, w: int, h: int, font_size: int) -> Button:
	var b := Button.new()
	b.text = text
	b.focus_mode = Control.FOCUS_NONE
	b.mouse_filter = Control.MOUSE_FILTER_IGNORE
	b.add_theme_font_size_override("font_size", font_size)
	b.anchor_left = anchor_x
	b.anchor_right = anchor_x
	b.anchor_top = 1.0
	b.anchor_bottom = 1.0
	b.offset_left = ox
	b.offset_right = ox + w
	b.offset_top = oy
	b.offset_bottom = oy + h
	add_child(b)
	_style_button(b, text)
	return b


## Step 3 look: colour-code a button by its label and give it the dark
## panel + bright border style. Labels that change later (ENTER ->
## EXIT / STEAL / JACK) keep the colour picked here.
func _style_button(b: Button, text: String) -> void:
	var accent := Color(0.92, 0.92, 0.92)  # RUN, steering
	var round_btn := false
	match text:
		"FIRE":
			accent = Color(1.0, 0.22, 0.25)
			round_btn = true
		"GAS":
			accent = Color(0.25, 0.95, 0.45)
			round_btn = true
		"BRAKE":
			accent = Color(1.0, 0.55, 0.12)
		"RELOAD":
			accent = Color(1.0, 0.82, 0.15)
		"SWAP":
			accent = Color(0.35, 0.75, 1.0)
		"ENTER":
			accent = Color(0.15, 0.95, 0.90)
		"RADIO":
			accent = Color(0.98, 0.40, 0.92)
	b.add_theme_color_override("font_color", Color(1, 1, 1))
	b.add_theme_color_override("font_pressed_color", Color(1, 1, 1))
	b.add_theme_color_override("font_hover_color", Color(1, 1, 1))
	# No text outline: in this renderer an outlined label costs one extra
	# draw call per button (measured +8 with the car set showing). White
	# on the dark panel reads clearly without it.
	_btn_look[b] = {"accent": accent, "round": round_btn}
	_apply_look(b, b.offset_right - b.offset_left, b.offset_bottom - b.offset_top, 1.0)


## Step 3 look: (re)build the idle + held styles for a button of size
## w x h at button scale `scale`, and show the idle one (or the held
## one if a finger is on it right now).
func _apply_look(b: Button, w: float, h: float, scale: float) -> void:
	if not _btn_look.has(b):
		return
	var look: Dictionary = _btn_look[b] as Dictionary
	var accent: Color = look["accent"] as Color
	# Round buttons: corners one pixel short of half the size — at exactly
	# half, Godot draws a thin seam down the middle of the circle.
	var radius := int(floorf(minf(w, h) * 0.5)) - 1 if bool(look["round"]) \
			else int(roundf(LOOK_CORNER_PX * scale))
	var border := maxi(2, int(roundf(LOOK_BORDER_PX * scale)))
	var idle := StyleBoxFlat.new()
	idle.bg_color = LOOK_BG
	idle.border_color = accent
	idle.set_border_width_all(border)
	idle.set_corner_radius_all(radius)
	idle.anti_aliasing = true
	var held := idle.duplicate() as StyleBoxFlat
	held.bg_color = Color(accent.r, accent.g, accent.b, LOOK_HELD_ALPHA)
	held.border_color = Color(1, 1, 1)
	look["idle"] = idle
	look["held"] = held
	var is_held := bool(look.get("is_held", false))
	_set_style(b, held if is_held else idle)


func _set_style(b: Button, sb: StyleBoxFlat) -> void:
	for state in ["normal", "hover", "pressed", "disabled", "focus"]:
		b.add_theme_stylebox_override(state, sb)


## Step 3 look: fill a held button with its colour while a finger is on
## it (visual only — the dispatcher's finger jobs are unchanged).
func _set_held(b: Button, on: bool) -> void:
	if b == null or not _btn_look.has(b):
		return
	var look: Dictionary = _btn_look[b] as Dictionary
	if bool(look.get("is_held", false)) == on:
		return
	look["is_held"] = on
	if look.has("idle"):
		_set_style(b, (look["held"] if on else look["idle"]) as StyleBoxFlat)


func _emit_steer() -> void:
	var v := 0.0
	if _left_down:
		v += 1.0
	if _right_down:
		v -= 1.0
	steer_changed.emit(v)
