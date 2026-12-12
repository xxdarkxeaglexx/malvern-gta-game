extends CanvasLayer
## Crime-game HUD controller (Malvern v2, Chunk 5).
##
## Godot 4.3 only, gl_compatibility. No textures, no new 3D lights.
## The coordinator adds this as a child of Main (Node3D):
##     var hud = load("res://ui/hud.gd").new()
##     hud.name = "HUD"
##     add_child(hud)
## Then drives it every frame / on events via the set_* API below.
## The compass (compass.gd) and touch controls (touch_controls.gd) are
## separate nodes; this HUD does NOT own them, but it reserves the top
## centre for the compass (see _apply_layout / COMPASS_HEIGHT_PX).
##
## Layout (landscape 1280x720, the v1 viewport):
##   top-left     health bar + HP number, money, ammo
##   top-right    wanted stars, FPS, speed (driving only)
##   top-centre   RESERVED for the compass strip (600x44) — HUD clusters
##                sit beside it in landscape and move below it in portrait
##   centre-bottom (above the touch buttons)  interaction prompt
##   full screen  damage vignette (red ColorRect, fades out)
## All fonts 28-34 px, black outline on every label for phone readability.
## Wanted level (Dec 8): the "wanted stars" are now five golden pipe icons
## sharing one texture (res://assets/ui/meth_pipe.png), so they batch.

const COMPASS_HEIGHT_PX := 44.0  # compass.gd default height (thin strip, Dec 8)
const BAR_WIDTH := 300.0
const BAR_HEIGHT := 34.0
const FONT_BIG := 32
const FONT_MED := 30
const FONT_SMALL := 28
const PIPE_TEX: Texture2D = preload("res://assets/ui/meth_pipe.png")
const PIPE_SIZE := 56.0  # each wanted pipe icon, px (the old stars were 34 px text)
const PIPE_GAP := 4
const PIPE_LIT := Color(1, 1, 1, 1)           # reached heat level: full gold
const PIPE_DIM := Color(0.30, 0.30, 0.30, 0.55)  # not reached yet: dark ghost

var _health := 100
var _money := 0
var _mag := 0
var _reserve := 0
var _has_gun := false
var _weapon_name := ""  # progression chunk: equipped weapon display name
var _wanted := 0
var _driving := false
var _flash := 0.0  # damage-flash alpha, decays in _process
var _time := 0.0

var _health_fill: ColorRect
var _health_label: Label
var _money_label: Label
var _ammo_label: Label
var _wanted_row: HBoxContainer  # wanted level: the row of 5 golden pipes
var _pipes: Array[TextureRect] = []
var _heat_label: Label  # police chunk: "LOSING THEM... Ns" cooldown hint
var _heli_label: Label  # helicopter chunk: big "HELICOPTER" warning
var _heat_hint := ""
var _fps_label: Label
var _speed_label: Label
var _prompt_label: Label
var _mission_label: Label  # missions chunk: objective + timer line
var _radio_label: Label  # radio chunk: current station readout
var _news_label: Label  # radio chunk: talk-station headline banner
var _missions_btn: Button  # missions chunk: HUD MISSIONS button
var _pause_btn: Button  # menu + settings chunk: HUD pause ("II") button
var _vignette: ColorRect
var _wasted_bg: ColorRect  # police-shoot chunk: WASTED screen dim
var _wasted_label: Label   # police-shoot chunk: big WASTED text
var _left_box: VBoxContainer
var _right_box: VBoxContainer


func _ready() -> void:
	layer = 10
	_build_vignette()
	_build_left_box()
	_build_right_box()
	_build_prompt()
	_build_mission_status()
	_build_radio_status()
	_build_wasted()
	_apply_layout()
	# The compass is added by main.gd AFTER this _ready runs, so the
	# layout pass above cannot place it yet — re-run once the frame
	# settles (the compass is in the tree by then).
	_apply_layout.call_deferred()
	get_viewport().size_changed.connect(_apply_layout)
	set_health(100)
	set_money(0)
	set_ammo(0, 0, false)
	set_wanted(0)
	set_speed(0, false)
	set_fps(0)
	set_prompt("")


func _process(delta: float) -> void:
	_time += delta
	if _flash > 0.0:
		_flash = maxf(0.0, _flash - delta * 1.4)
	var alpha := _flash
	if _health <= 25 and _health > 0:
		# Low-health pulse so the player notices without a sound cue.
		alpha = maxf(alpha, 0.10 + 0.07 * sin(_time * 4.0))
	if _vignette:
		var c: Color = _vignette.color
		c.a = alpha
		_vignette.color = c
	# Police chunk: while the cooldown hint shows, the wanted pipes
	# blink so the player sees the heat is about to drop.
	if _wanted_row != null:
		if _heat_hint.is_empty():
			_wanted_row.modulate = Color(1, 1, 1, 1)
		else:
			_wanted_row.modulate = Color(1, 1, 1, 0.55 + 0.45 * sin(_time * 6.0))


# ------------------------------------------------------------------ API

signal pause_requested
signal missions_requested  # missions chunk: HUD MISSIONS button tapped

## Health 0-100. Bar fill + "HP n" text; bar goes green -> yellow -> red.
func set_health(hp: int) -> void:
	_health = clampi(hp, 0, 100)
	if _health_fill:
		_health_fill.size.x = BAR_WIDTH * float(_health) / 100.0
		if _health > 50:
			_health_fill.color = Color(0.15, 0.75, 0.25)
		elif _health > 25:
			_health_fill.color = Color(0.95, 0.75, 0.10)
		else:
			_health_fill.color = Color(0.90, 0.15, 0.10)
	if _health_label:
		_health_label.text = "HP %d" % _health


## Money in dollars; formatted with thousands separators: 1250 -> "$1,250".
func set_money(n: int) -> void:
	_money = n
	if _money_label:
		_money_label.text = "$" + _format_number(n)


## Ammo. has_gun=false shows the "NO GUN" state. mag==0 shows red.
## Progression chunk: weapon_name ("SMG", "SHOTGUN") prefixes the
## label so the player always knows what is equipped; "" keeps the
## old bare "AMMO 12 / 48" form (pistol).
func set_ammo(mag: int, reserve: int, has_gun: bool, weapon_name: String = "") -> void:
	_mag = maxi(mag, 0)
	_reserve = maxi(reserve, 0)
	_has_gun = has_gun
	_weapon_name = weapon_name
	if _ammo_label == null:
		return
	var prefix := "AMMO"
	if weapon_name != "":
		prefix = "AMMO " + weapon_name.to_upper()
	if not _has_gun:
		_ammo_label.text = "AMMO — NO GUN"
		_ammo_label.add_theme_color_override("font_color", Color(0.75, 0.75, 0.75))
	elif _mag == 0:
		_ammo_label.text = "%s %d / %d — RELOAD!" % [prefix, _mag, _reserve]
		_ammo_label.add_theme_color_override("font_color", Color(1.0, 0.30, 0.25))
	elif _mag <= 4:
		_ammo_label.text = "%s %d / %d" % [prefix, _mag, _reserve]
		_ammo_label.add_theme_color_override("font_color", Color(1.0, 0.85, 0.20))
	else:
		_ammo_label.text = "%s %d / %d" % [prefix, _mag, _reserve]
		_ammo_label.add_theme_color_override("font_color", Color(1, 1, 1))


## Wanted level 0-5. One golden pipe per level: reached pipes are full
## gold, the rest are dark ghosts. The whole row is hidden at 0.
func set_wanted(stars: int) -> void:
	_wanted = clampi(stars, 0, 5)
	if _wanted_row == null:
		return
	_wanted_row.visible = _wanted > 0
	for i in _pipes.size():
		_pipes[i].self_modulate = PIPE_LIT if i < _wanted else PIPE_DIM


## Debug: how many wanted pipes are lit (0 when the row is hidden).
## Used by the pipe test to prove each heat level 0-5.
func debug_wanted_pipes_lit() -> int:
	if _wanted_row == null or not _wanted_row.visible:
		return 0
	var lit := 0
	for p in _pipes:
		if p.self_modulate == PIPE_LIT:
			lit += 1
	return lit


## Police chunk: cooldown hint under the wanted pipes ("LOSING
## THEM... 4s"). Empty string hides it. Only shows while wanted > 0,
## unless `always` is true (witness chunk: "WITNESS CALLING COPS... 4s"
## shows at 0 stars, before the star lands).
func set_heat_hint(text: String, always: bool = false) -> void:
	_heat_hint = text
	if _heat_label:
		_heat_label.text = text
		_heat_label.visible = not text.is_empty() and (_wanted > 0 or always)


## Helicopter chunk: show / hide the HELICOPTER warning.
func set_heli_warning(on: bool) -> void:
	if _heli_label != null and _heli_label.visible != on:
		_heli_label.visible = on


## Debug: is the HELICOPTER warning showing? (--heli probe)
func is_heli_warning_visible() -> bool:
	return _heli_label != null and _heli_label.visible


## Debug: the current cooldown hint text (empty when not counting).
func debug_heat_hint() -> String:
	return _heat_hint


## Speed in km/h. Hidden when on foot (driving=false).
func set_speed(kmh: float, driving: bool) -> void:
	_driving = driving
	if _speed_label:
		_speed_label.text = "%d km/h" % int(roundf(kmh))
		_speed_label.visible = driving


## FPS counter. Coordinator calls this ~twice a second from _process.
func set_fps(fps: int) -> void:
	if _fps_label:
		_fps_label.text = "FPS: %d" % maxi(fps, 0)


## FPS counter visibility (menu + settings chunk: "Show FPS counter").
func set_fps_visible(v: bool) -> void:
	if _fps_label:
		_fps_label.visible = v


## Centre-bottom interaction prompt. Empty string hides it.
## Examples: "Press E / TAP to enter car", "Press R to reload", "Hold to heal".
func set_prompt(text: String) -> void:
	if _prompt_label:
		_prompt_label.text = text
		_prompt_label.visible = not text.is_empty()


## Mission status line (objective + timer). Empty text hides it.
## urgency: 0 = normal (gold), 1 = urgent (red), 2 = complete (green).
func set_mission_status(text: String, urgency: int = 0) -> void:
	if _mission_label == null:
		return
	_mission_label.text = text
	_mission_label.visible = not text.is_empty()
	if urgency == 1:
		_mission_label.add_theme_color_override("font_color", Color(1.0, 0.35, 0.25))
	elif urgency == 2:
		_mission_label.add_theme_color_override("font_color", Color(0.35, 0.95, 0.35))
	else:
		_mission_label.add_theme_color_override("font_color", Color(1.0, 0.84, 0.0))


## Radio station readout (radio chunk): "RADIO 98.5 - PINEY WOODS
## ROCK", top-centre below the mission status line. Empty text hides it.
func set_radio_station(text: String) -> void:
	if _radio_label == null:
		return
	_radio_label.text = text
	_radio_label.visible = not text.is_empty()


## Talk-station news banner (radio chunk): the current fake headline,
## one row below the station readout. Empty text hides it.
func set_news_banner(text: String) -> void:
	if _news_label == null:
		return
	_news_label.text = text
	_news_label.visible = not text.is_empty()


## Debug: the station readout text (--radio probe proves the label).
func debug_radio_text() -> String:
	return _radio_label.text if _radio_label != null else ""


## Debug: the news banner text (--radio probe proves the headline).
func debug_news_text() -> String:
	return _news_label.text if _news_label != null else ""


## Debug: the HUD MISSIONS button rect (global canvas coords), for the
## --missions probe's real touch injection.
func get_missions_button_rect() -> Rect2:
	if _missions_btn == null or not is_instance_valid(_missions_btn):
		return Rect2()
	return _missions_btn.get_global_rect()


## Debug: the HUD pause ("II") button rect, for the --playfix probe.
func get_pause_button_rect() -> Rect2:
	if _pause_btn == null or not is_instance_valid(_pause_btn):
		return Rect2()
	return _pause_btn.get_global_rect()
func flash_damage() -> void:
	_flash = 0.45


## Police-shoot chunk: the WASTED screen (death at 0 HP). main.gd shows
## it for the hold, then hides it after the hospital respawn. Both nodes
## ignore the mouse, so a tap during the hold is never swallowed.
func show_wasted(on: bool) -> void:
	if _wasted_bg != null:
		_wasted_bg.visible = on
	if _wasted_label != null:
		_wasted_label.visible = on


## Debug: is the WASTED screen up? (--copshoot probe)
func is_wasted_visible() -> bool:
	return _wasted_label != null and _wasted_label.visible


## Debug: the WASTED label text (--copshoot probe proves the string).
func debug_wasted_text() -> String:
	return _wasted_label.text if _wasted_label != null else ""


# ------------------------------------------------------------------ build

func _build_vignette() -> void:
	_vignette = ColorRect.new()
	_vignette.name = "DamageVignette"
	_vignette.set_anchors_preset(Control.PRESET_FULL_RECT)
	_vignette.color = Color(0.85, 0.0, 0.0, 0.0)
	_vignette.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_vignette)


func _style_label(l: Label, font_size: int) -> Label:
	l.add_theme_font_size_override("font_size", font_size)
	l.add_theme_color_override("font_color", Color(1, 1, 1))
	l.add_theme_color_override("font_outline_color", Color(0, 0, 0))
	l.add_theme_constant_override("outline_size", 8)
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return l


func _build_left_box() -> void:
	_left_box = VBoxContainer.new()
	_left_box.name = "LeftCluster"
	_left_box.anchor_left = 0.0
	_left_box.anchor_right = 0.0
	_left_box.anchor_top = 0.0
	_left_box.anchor_bottom = 0.0
	_left_box.offset_left = 16.0
	_left_box.offset_right = 16.0 + BAR_WIDTH + 16.0
	_left_box.offset_top = 16.0
	_left_box.offset_bottom = 16.0 + 150.0
	_left_box.add_theme_constant_override("separation", 8)
	_left_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_left_box)

	# MISSIONS button (missions chunk): first row of the left cluster,
	# so it sits at y 16..72 in BOTH orientations — inside the touch
	# dispatcher's safe top strip (y < 140), tappable without ever
	# becoming a look-drag or a shot. A real Button (mouse_filter STOP).
	_missions_btn = Button.new()
	_missions_btn.text = "MISSIONS"
	_missions_btn.custom_minimum_size = Vector2(BAR_WIDTH, 56)
	_missions_btn.focus_mode = Control.FOCUS_NONE
	_missions_btn.add_theme_font_size_override("font_size", FONT_MED)
	_missions_btn.pressed.connect(func() -> void: missions_requested.emit())
	_left_box.add_child(_missions_btn)

	# Health bar: dark backing rect, coloured fill rect, HP label on top.
	var bar_bg := ColorRect.new()
	bar_bg.color = Color(0, 0, 0, 0.55)
	bar_bg.custom_minimum_size = Vector2(BAR_WIDTH, BAR_HEIGHT)
	bar_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_left_box.add_child(bar_bg)
	_health_fill = ColorRect.new()
	_health_fill.color = Color(0.15, 0.75, 0.25)
	_health_fill.set_anchors_preset(Control.PRESET_TOP_LEFT)
	_health_fill.offset_right = BAR_WIDTH
	_health_fill.offset_bottom = BAR_HEIGHT
	_health_fill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bar_bg.add_child(_health_fill)
	_health_label = _style_label(Label.new(), FONT_MED)
	_health_label.text = "HP 100"
	_health_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_health_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_health_label.set_anchors_preset(Control.PRESET_FULL_RECT)
	bar_bg.add_child(_health_label)

	_money_label = _style_label(Label.new(), FONT_MED)
	_money_label.text = "$0"
	_left_box.add_child(_money_label)

	_ammo_label = _style_label(Label.new(), FONT_MED)
	_ammo_label.text = "AMMO — NO GUN"
	_left_box.add_child(_ammo_label)


func _build_right_box() -> void:
	_right_box = VBoxContainer.new()
	_right_box.name = "RightCluster"
	_right_box.anchor_left = 1.0
	_right_box.anchor_right = 1.0
	_right_box.anchor_top = 0.0
	_right_box.anchor_bottom = 0.0
	_right_box.offset_left = -BAR_WIDTH - 32.0
	_right_box.offset_right = -16.0
	_right_box.offset_top = 16.0
	_right_box.offset_bottom = 16.0 + 150.0
	_right_box.add_theme_constant_override("separation", 8)
	_right_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_right_box)

	# Pause button (menu + settings chunk): top-right, right-aligned,
	# above the wanted pipes. Opens the pause menu (Esc does the same).
	var pause_btn := Button.new()
	pause_btn.text = "II"
	_pause_btn = pause_btn
	pause_btn.custom_minimum_size = Vector2(96, 56)
	pause_btn.size_flags_horizontal = Control.SIZE_SHRINK_END
	pause_btn.focus_mode = Control.FOCUS_NONE
	pause_btn.add_theme_font_size_override("font_size", 32)
	pause_btn.pressed.connect(func() -> void: pause_requested.emit())
	_right_box.add_child(pause_btn)

	# Wanted level (Dec 8): 5 golden pipes in one right-aligned row
	# (5 x 56 px + 4 gaps = 296 px, fits the 316 px cluster). All five
	# share one texture, so the row batches into a single 2D draw.
	# Icons only (mouse_filter IGNORE): they never take a tap.
	_wanted_row = HBoxContainer.new()
	_wanted_row.name = "WantedPipes"
	_wanted_row.alignment = BoxContainer.ALIGNMENT_END
	_wanted_row.add_theme_constant_override("separation", PIPE_GAP)
	_wanted_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_wanted_row.visible = false
	_right_box.add_child(_wanted_row)
	_pipes.clear()
	for i in 5:
		var pipe := TextureRect.new()
		pipe.name = "Pipe%d" % (i + 1)
		pipe.texture = PIPE_TEX
		pipe.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		pipe.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		pipe.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
		pipe.custom_minimum_size = Vector2(PIPE_SIZE, PIPE_SIZE)
		pipe.mouse_filter = Control.MOUSE_FILTER_IGNORE
		pipe.self_modulate = PIPE_DIM
		_wanted_row.add_child(pipe)
		_pipes.append(pipe)

	# Police chunk: cooldown hint under the pipes (gold, same size as
	# the ammo text). Hidden unless the cooldown is counting.
	_heat_label = _style_label(Label.new(), FONT_MED)
	_heat_label.text = ""
	_heat_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_heat_label.add_theme_color_override("font_color", Color(1.0, 0.84, 0.0))
	_heat_label.visible = false
	_right_box.add_child(_heat_label)

	# Helicopter chunk: big red warning while the police helicopter is
	# hunting (4-5 stars). Same 32 px as the speed text, readable at a
	# glance. A label only — it never takes a tap.
	_heli_label = _style_label(Label.new(), FONT_BIG)
	_heli_label.name = "HeliWarning"
	_heli_label.text = "HELICOPTER"
	_heli_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_heli_label.add_theme_color_override("font_color", Color(1.0, 0.25, 0.2))
	_heli_label.visible = false
	_right_box.add_child(_heli_label)

	_fps_label = _style_label(Label.new(), FONT_SMALL)
	_fps_label.text = "FPS: --"
	_fps_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_right_box.add_child(_fps_label)

	_speed_label = _style_label(Label.new(), FONT_BIG)
	_speed_label.text = "0 km/h"
	_speed_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_speed_label.visible = false
	_right_box.add_child(_speed_label)


func _build_prompt() -> void:
	_prompt_label = _style_label(Label.new(), FONT_MED)
	_prompt_label.name = "Prompt"
	_prompt_label.anchor_left = 0.5
	_prompt_label.anchor_right = 0.5
	_prompt_label.anchor_top = 1.0
	_prompt_label.anchor_bottom = 1.0
	_prompt_label.offset_left = -400.0
	_prompt_label.offset_right = 400.0
	# Sits above ALL touch buttons (tallest button top is -374).
	_prompt_label.offset_top = -440.0
	_prompt_label.offset_bottom = -395.0
	_prompt_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_prompt_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_prompt_label.visible = false
	add_child(_prompt_label)


## Mission status line (missions chunk): objective + timer, top-centre
## below the compass. A label only (mouse_filter IGNORE) — it never
## needs a tap, so the touch zones do not matter for it.
func _build_mission_status() -> void:
	_mission_label = _style_label(Label.new(), FONT_MED)
	_mission_label.name = "MissionStatus"
	_mission_label.anchor_left = 0.5
	_mission_label.anchor_right = 0.5
	_mission_label.anchor_top = 0.0
	_mission_label.anchor_bottom = 0.0
	_mission_label.offset_left = -280.0
	_mission_label.offset_right = 280.0
	_mission_label.offset_top = 130.0
	_mission_label.offset_bottom = 168.0
	_mission_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_mission_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_mission_label.visible = false
	add_child(_mission_label)


## Radio status lines (radio chunk): station readout + talk-station
## news banner, top-centre below the mission status line. Labels only
## (mouse_filter IGNORE) — the RADIO switch button lives in the touch
## controls (dispatcher hit-test), so these never need a tap.
## Landscape: mission 130..168, radio 174..212, news 218..294 (two
## lines, word-wrapped). Portrait: mission 346..384, radio 390..428,
## news 434..510. Both rows are clear of the compass in either
## orientation (see _apply_layout).
func _build_radio_status() -> void:
	_radio_label = _style_label(Label.new(), FONT_MED)
	_radio_label.name = "RadioStatus"
	_radio_label.anchor_left = 0.5
	_radio_label.anchor_right = 0.5
	_radio_label.anchor_top = 0.0
	_radio_label.anchor_bottom = 0.0
	_radio_label.offset_left = -280.0
	_radio_label.offset_right = 280.0
	_radio_label.offset_top = 174.0
	_radio_label.offset_bottom = 212.0
	_radio_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_radio_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_radio_label.add_theme_color_override("font_color", Color(1.0, 0.84, 0.0))
	_radio_label.visible = false
	add_child(_radio_label)

	_news_label = _style_label(Label.new(), FONT_SMALL)
	_news_label.name = "NewsBanner"
	_news_label.anchor_left = 0.5
	_news_label.anchor_right = 0.5
	_news_label.anchor_top = 0.0
	_news_label.anchor_bottom = 0.0
	_news_label.offset_left = -340.0
	_news_label.offset_right = 340.0
	_news_label.offset_top = 218.0
	_news_label.offset_bottom = 294.0
	_news_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_news_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_news_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_news_label.visible = false
	add_child(_news_label)


## WASTED screen (police-shoot chunk): a dark full-screen dim + one big
## red label, centred. Hidden (0 draw calls) except during the death
## hold; while shown it costs 2 canvas draws. No textures, no fonts
## beyond the default theme font.
func _build_wasted() -> void:
	_wasted_bg = ColorRect.new()
	_wasted_bg.name = "WastedDim"
	_wasted_bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	_wasted_bg.color = Color(0.0, 0.0, 0.0, 0.55)
	_wasted_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_wasted_bg.visible = false
	add_child(_wasted_bg)
	_wasted_label = _style_label(Label.new(), 120)
	_wasted_label.name = "Wasted"
	_wasted_label.text = "WASTED"
	_wasted_label.add_theme_color_override("font_color", Color(0.85, 0.08, 0.06))
	_wasted_label.add_theme_constant_override("outline_size", 16)
	_wasted_label.set_anchors_preset(Control.PRESET_FULL_RECT)
	_wasted_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_wasted_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_wasted_label.visible = false
	add_child(_wasted_label)


# ------------------------------------------------------------------ layout

## Layout (missions chunk — the portrait rule changed).
## Landscape: clusters at the very top, beside the top-centre compass
## (as before); the mission status line sits below the compass.
## Portrait: the clusters STAY at the very top (they used to drop below
## the compass) — that keeps the MISSIONS button AND the pause button
## inside the touch dispatcher's safe top strip (y < 140) in portrait
## too, where they were previously unreachable (a tap there became a
## look-drag). The compass drops below the clusters instead (y 216..260,
## thin strip) and the mission status line keeps its row (y 346..384).
func _apply_layout() -> void:
	var vp: Vector2 = get_viewport().get_visible_rect().size
	var portrait := vp.y > vp.x
	var top := 16.0
	if _left_box:
		_left_box.offset_top = top
		_left_box.offset_bottom = top + 190.0
	if _right_box:
		_right_box.offset_top = top
		_right_box.offset_bottom = top + 190.0
	var compass := get_node_or_null("Compass") as Control
	if portrait:
		if compass != null:
			compass.offset_top = 216.0
			compass.offset_bottom = 216.0 + COMPASS_HEIGHT_PX
		if _mission_label != null:
			_mission_label.offset_top = 346.0
			_mission_label.offset_bottom = 384.0
		if _radio_label != null:
			_radio_label.offset_top = 390.0
			_radio_label.offset_bottom = 428.0
		if _news_label != null:
			_news_label.offset_top = 434.0
			_news_label.offset_bottom = 510.0
	else:
		if compass != null:
			compass.offset_top = 0.0
			compass.offset_bottom = COMPASS_HEIGHT_PX
		if _mission_label != null:
			_mission_label.offset_top = 130.0
			_mission_label.offset_bottom = 168.0
		if _radio_label != null:
			_radio_label.offset_top = 174.0
			_radio_label.offset_bottom = 212.0
		if _news_label != null:
			_news_label.offset_top = 218.0
			_news_label.offset_bottom = 294.0


func _format_number(n: int) -> String:
	var neg := n < 0
	var s := str(absi(n))
	var out := ""
	while s.length() > 3:
		out = "," + s.substr(s.length() - 3, 3) + out
		s = s.substr(0, s.length() - 3)
	out = s + out
	return ("-" + out) if neg else out
