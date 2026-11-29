extends CanvasLayer
## Main menu + pause menu + settings (Malvern menu + settings chunk).
##
## Godot 4.3 only, gl_compatibility. No textures, no new 3D lights.
## Everything is built in code: main menu (PLAY / SETTINGS / HOW TO
## PLAY / CREDITS), pause menu (RESUME / SETTINGS / QUIT TO MENU), and
## the settings screen (controls calibration, audio, graphics, gameplay).
##
## Big readable text throughout — Shane's eyesight is very bad (~30 px
## physical labels). Works in portrait AND landscape, touch + keyboard.
##
## The controls-chunk lesson, applied here too: a Control at size (0,0)
## puts every button offscreen. The root is sized from the viewport
## explicitly and re-sized on rotation/resize; the probe proves the
## buttons are visible and tappable in both orientations.
##
## process_mode is ALWAYS so the menu (and Esc) work while the tree is
## paused. The game itself pauses behind the menu.

const SettingsScript = preload("res://settings_manager.gd")

const TITLE := "MALVERN"
const SUBTITLE := "Open-world crime prototype"
const TITLE_NOTE := "Working title — the final name is still to be picked."

const FONT_TITLE := 64
const FONT_SECTION := 34
const FONT_LABEL := 30
const FONT_BUTTON := 36
const FONT_BODY := 30

const BTN_MIN := Vector2(520, 84)
const ROW_LABEL_W := 250.0
const ROW_VALUE_W := 110.0

var _main: Node = null
var _settings: RefCounted = null
var _probe := false

var _open := false
var _current := ""
var _settings_return := "main"

# Missions screen (missions chunk): where BACK goes ("main" | "pause" |
# "playing"), and the fail-mode state ("" = list mode).
var _missions_return := "main"
var _fail_id := ""
var _fail_reason := ""
var _mission_buttons := {}  # mission id -> row Button (START / CANCEL)
var _fail_retry_btn: Button = null
var _fail_close_btn: Button = null
var _missions_back_btn: Button = null

# Shop screen (progression chunk): where BACK goes ("pause" | "playing"),
# which tab is open, and the row buttons (keyed by action for the probe).
var _shop_return := "pause"
var _shop_tab := "upgrades"
var _shop_msg := ""
var _shop_buttons := {}  # action key -> row Button (BUY / RECLAIM ...)
var _shop_tab_btns := {}  # tab name -> tab Button
var _shop_back_btn: Button = null

var _root: Control = null
var _center: CenterContainer = null
var _settings_scroll: ScrollContainer = null
var _settings_rows: VBoxContainer = null
var _settings_back_btn: Button = null
var _settings_reset_btn: Button = null

# --menu probe state (driven from _process; menu runs while paused).
var _probe_frame := 0
var _probe_stage := 0
var _probe_failures := 0
var _probe_phys0 := 0
var _probe_ammo0 := -1
var _probe_wanted0 := -1

# --playfix probe state (driven from _process; menu runs while paused).
# The play-fix proved a direct start_game() call passes with a dead
# PLAY button, so every button here is driven by a REAL injected touch.
var _playfix := false
var _pf_frame := 0
var _pf_stage := 0
var _pf_failures := 0
var _pf_rect := Rect2()
var _pf_ammo0 := -1
var _pf_wanted0 := -1
var _pf_settings_opened := false  # stage 3 really opened settings (no vacuous BACK pass)
var _pf_missions_opened := false  # stage 5 really opened the list
var _pf_was_paused := false  # stage 7 really paused (no vacuous RESUME pass)


func setup(main_ref: Node, settings_ref: RefCounted, probe: bool, playfix_probe: bool = false) -> void:
	_main = main_ref
	_settings = settings_ref
	_probe = probe
	_playfix = playfix_probe


func _ready() -> void:
	layer = 20
	process_mode = Node.PROCESS_MODE_ALWAYS
	_build_root()
	visible = false


func is_open() -> bool:
	return _open


# ------------------------------------------------------------------ public API

func show_main_menu() -> void:
	_open = true
	visible = true
	show_screen("main")


func show_pause_menu() -> void:
	_open = true
	visible = true
	show_screen("pause")


## Open the mission list (missions chunk). return_to: "main" (from the
## main menu), "pause" (from the pause menu) or "playing" (from the HUD
## MISSIONS button — the game is paused for the list).
func show_missions(return_to: String) -> void:
	_missions_return = return_to
	_open = true
	visible = true
	show_screen("missions")


## Mission failed while playing: open the list in fail mode (paused,
## RETRY + CLOSE at the top). main.gd calls this from the
## mission_failed signal; the game is already paused by then.
func show_mission_failed(mission_id: String, reason: String) -> void:
	_fail_id = mission_id
	_fail_reason = reason
	show_missions("playing")


## Progression chunk: open the Papa Auto Parts shop. return_to: "pause"
## (from the pause menu) or "playing" (from the world — the game is
## already paused by main.open_shop by then). Tab defaults to upgrades.
func show_shop(return_to: String) -> void:
	_shop_return = return_to
	_shop_tab = "upgrades"
	_shop_msg = ""
	_open = true
	visible = true
	show_screen("shop")


func hide_menu() -> void:
	_open = false
	visible = false
	_current = ""


func show_screen(screen: String, settings_return: String = "") -> void:
	if screen == "settings" and settings_return != "":
		_settings_return = settings_return
	_current = screen
	# Detach the old screen immediately (remove_child), then queue_free:
	# queue_free alone leaves it in the tree until end of frame, so a
	# layout check in the same frame still sees its buttons (found in
	# probe: pause check tripped over the settings screen's controls).
	for child in _center.get_children():
		_center.remove_child(child)
		child.queue_free()
	match screen:
		"main":
			_build_main_screen()
		"pause":
			_build_pause_screen()
		"missions":
			_build_missions_screen()
		"shop":
			_build_shop_screen()
		"settings":
			_build_settings_screen()
		"howto":
			_build_text_screen("HOW TO PLAY", _howto_text(), "main")
		"credits":
			_build_text_screen("CREDITS", _credits_text(), "main")


## Debug: problems among the VISIBLE controls of the current screen
## ("X offscreen", "A overlaps B"); empty list = clean layout.
## The settings screen scrolls vertically by design, so its rows are
## only checked horizontally; BACK / RESET must be fully onscreen.
func debug_layout_check(vp: Vector2) -> Array:
	var problems: Array = []
	var screen := Rect2(Vector2.ZERO, vp)
	if _current == "settings":
		if _settings_rows != null:
			for row in _settings_rows.get_children():
				var rc := row as Control
				if rc == null:
					continue
				var rr: Rect2 = rc.get_global_rect()
				if rr.position.x < -1.0 or rr.end.x > vp.x + 1.0:
					problems.append("settings row horizontal overflow %s" % str(rr))
		for b in [_settings_back_btn, _settings_reset_btn]:
			if b != null and is_instance_valid(b):
				var br: Rect2 = (b as Control).get_global_rect()
				if not screen.encloses(br):
					problems.append("%s offscreen %s" % [(b as Button).text, str(br)])
		return problems
	var buttons: Array = []
	_collect_buttons(_center, buttons)
	for b in buttons:
		var r: Rect2 = (b as Control).get_global_rect()
		if not screen.encloses(r):
			problems.append("%s offscreen %s" % [(b as Button).text, str(r)])
	for i in buttons.size():
		for j in range(i + 1, buttons.size()):
			var ra: Rect2 = (buttons[i] as Control).get_global_rect()
			var rb: Rect2 = (buttons[j] as Control).get_global_rect()
			if ra.intersects(rb):
				problems.append("%s overlaps %s" % [
					(buttons[i] as Button).text, (buttons[j] as Button).text])
	return problems


# ------------------------------------------------------------------ input

func _input(event: InputEvent) -> void:
	if event is InputEventKey:
		var k := event as InputEventKey
		if k.pressed and not k.echo and k.keycode == KEY_ESCAPE:
			if _current == "pause":
				_main.resume_game()
			elif _current == "missions":
				_on_missions_back()
			elif _current == "shop":
				_on_shop_back()
			elif _current == "settings":
				show_screen(_settings_return)
			elif _current == "howto" or _current == "credits":
				show_screen("main")
			elif not _open:
				_main.toggle_pause()
			get_viewport().set_input_as_handled()


func _process(_delta: float) -> void:
	if _probe:
		_probe_step()
	if _playfix:
		_playfix_step()
	# Missions probe / render: main._process freezes while the tree is
	# paused (the mission list / fail screen pauses the game), so the
	# menu — which runs PROCESS_MODE_ALWAYS — drives the probe while
	# paused. main drives it while playing; the per-frame guard in
	# _missions_step stops any double-step on the handoff frame.
	if _main != null and bool(_main.get("missions_probe")) and get_tree().paused:
		_main._missions_step(_delta)
	if _main != null and bool(_main.get("missions_render")) and get_tree().paused:
		_main._missions_render_step(_delta)
	# Progression probe: the shop stages run while paused (same shape as
	# the missions probe above — main._process is frozen, so the menu
	# drives the stage machine while the shop is open).
	if _main != null and bool(_main.get("progression_probe")) and get_tree().paused:
		_main._progression_step(_delta)


# ------------------------------------------------------------------ build

func _build_root() -> void:
	_root = Control.new()
	_root.name = "MenuRoot"
	_root.set_anchors_preset(Control.PRESET_FULL_RECT)
	_root.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(_root)
	_resize_to_viewport()
	get_viewport().size_changed.connect(_resize_to_viewport)

	var dim := ColorRect.new()
	dim.name = "Dim"
	dim.set_anchors_preset(Control.PRESET_FULL_RECT)
	dim.color = Color(0.03, 0.04, 0.06, 0.85)
	dim.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_root.add_child(dim)

	_center = CenterContainer.new()
	_center.name = "Center"
	_center.set_anchors_preset(Control.PRESET_FULL_RECT)
	_center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_root.add_child(_center)


## Keep the root sized to the viewport (see _ready comment): FULL_RECT
## anchors alone leave a CanvasLayer child at (0,0) on entry.
func _resize_to_viewport() -> void:
	if _root == null:
		return
	_root.position = Vector2.ZERO
	_root.size = get_viewport().get_visible_rect().size
	# A resize re-lays the open screen out (panel widths follow the vp).
	if _open and _current != "":
		show_screen(_current)


func _style_label(l: Label, font_size: int, col: Color = Color(1, 1, 1)) -> Label:
	l.add_theme_font_size_override("font_size", font_size)
	l.add_theme_color_override("font_color", col)
	l.add_theme_color_override("font_outline_color", Color(0, 0, 0))
	l.add_theme_constant_override("outline_size", 8)
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return l


func _make_button(text: String, height: float = BTN_MIN.y) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = Vector2(BTN_MIN.x, height)
	# SHRINK_CENTER: a wide sibling (e.g. the long title note) must not
	# stretch the buttons past the screen in portrait (found in probe).
	b.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	b.add_theme_font_size_override("font_size", FONT_BUTTON)
	return b


func _make_vbox(separation: int = 16) -> VBoxContainer:
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", separation)
	v.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return v


func _build_main_screen() -> void:
	# Separation 10 (not 18): 7 children must fit in a 720 px landscape
	# viewport — at 18 the CREDITS button fell offscreen (found by the
	# menu probe after the MISSIONS button was added).
	var v := _make_vbox(10)
	_center.add_child(v)
	var title := _style_label(Label.new(), FONT_TITLE)
	title.text = TITLE
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	v.add_child(title)
	var sub := _style_label(Label.new(), FONT_LABEL, Color(0.85, 0.85, 0.9))
	sub.text = SUBTITLE
	sub.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	v.add_child(sub)
	var note := _style_label(Label.new(), FONT_BODY, Color(0.7, 0.7, 0.75))
	note.text = TITLE_NOTE
	note.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	# The note is the longest line on the menu (~725 px at 30 px font):
	# wrap it to the viewport so it never widens the column (and the
	# buttons) past the screen in portrait.
	note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	note.custom_minimum_size = Vector2(minf(get_viewport().get_visible_rect().size.x - 64.0, 680.0), 0)
	v.add_child(note)
	var play := _make_button("PLAY")
	play.pressed.connect(func() -> void: _main.start_game())
	v.add_child(play)
	var missions_btn := _make_button("MISSIONS")
	missions_btn.pressed.connect(func() -> void: show_missions("main"))
	v.add_child(missions_btn)
	var settings_btn := _make_button("SETTINGS")
	settings_btn.pressed.connect(func() -> void: show_screen("settings", "main"))
	v.add_child(settings_btn)
	var howto := _make_button("HOW TO PLAY")
	howto.pressed.connect(func() -> void: show_screen("howto"))
	v.add_child(howto)
	var credits := _make_button("CREDITS")
	credits.pressed.connect(func() -> void: show_screen("credits"))
	v.add_child(credits)


func _build_pause_screen() -> void:
	var v := _make_vbox(18)
	_center.add_child(v)
	var title := _style_label(Label.new(), FONT_TITLE)
	title.text = "PAUSED"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	v.add_child(title)
	var resume := _make_button("RESUME")
	resume.pressed.connect(func() -> void: _main.resume_game())
	v.add_child(resume)
	var missions_btn := _make_button("MISSIONS")
	missions_btn.pressed.connect(func() -> void: show_missions("pause"))
	v.add_child(missions_btn)
	# Progression chunk: the shop is also reachable from the pause menu
	# (the world route is the E / TAP SHOP prompt at Papa Auto Parts).
	var shop_btn := _make_button("SHOP")
	shop_btn.pressed.connect(func() -> void: show_shop("pause"))
	v.add_child(shop_btn)
	var settings_btn := _make_button("SETTINGS")
	settings_btn.pressed.connect(func() -> void: show_screen("settings", "pause"))
	v.add_child(settings_btn)
	var quit := _make_button("QUIT TO MENU")
	quit.pressed.connect(func() -> void: _main.quit_to_menu())
	v.add_child(quit)


## Shop (progression chunk): Papa Auto Parts — upgrades, weapons/ammo,
## impounded cars. Three tabs; each row is a label + one action button.
## Buying rebuilds the screen (money + tiers refresh). Rows come from
## progression.shop_rows() via _main.get_progression(); buys go through
## _main.shop_buy_* so the HUD / GameState stay in sync.
func _build_shop_screen() -> void:
	_shop_buttons.clear()
	_shop_tab_btns.clear()
	_shop_back_btn = null
	var prog = _main.get_progression()
	var rows: Dictionary = prog.shop_rows()
	var v := _make_vbox(8)
	_center.add_child(v)
	var title := _style_label(Label.new(), FONT_SECTION)
	title.text = "PAPA AUTO PARTS"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	v.add_child(title)
	var money_l := _style_label(Label.new(), FONT_BODY, Color(1.0, 0.85, 0.2))
	money_l.text = "MONEY $%d" % int(rows["money"])
	money_l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	v.add_child(money_l)
	var tabs := HBoxContainer.new()
	tabs.add_theme_constant_override("separation", 12)
	tabs.alignment = BoxContainer.ALIGNMENT_CENTER
	v.add_child(tabs)
	for tab in ["upgrades", "weapons", "impound"]:
		var tb := _make_tab_button(tab.to_upper())
		if tab == _shop_tab:
			tb.add_theme_color_override("font_color", Color(1.0, 0.85, 0.2))
		var t: String = tab
		tb.pressed.connect(func() -> void:
			_shop_tab = t
			show_screen("shop"))
		tabs.add_child(tb)
		_shop_tab_btns[tab] = tb
	if _shop_msg != "":
		var msg := _style_label(Label.new(), FONT_BODY, Color(0.6, 1.0, 0.6))
		msg.text = _shop_msg
		msg.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		v.add_child(msg)
	match _shop_tab:
		"upgrades":
			for track in (rows["upgrades"] as Dictionary).keys():
				var u: Dictionary = rows["upgrades"][track]
				var tier: int = int(u["tier"])
				var price: int = int(u["next_price"])
				var label_text := "%s — Tier %d/3\n%s" % [String(u["name"]), tier, String(u["effect"])]
				var btn_text := "MAX" if price < 0 else "BUY $%d" % price
				var tr: String = track
				_shop_buttons["up_" + tr] = _add_shop_row(v, label_text, btn_text, price >= 0,
					func() -> void: _on_shop_buy_upgrade(tr))
		"weapons":
			for w in rows["weapons"]:
				var wd: Dictionary = w as Dictionary
				var owned: bool = bool(wd["owned"])
				var label_text := "%s — $%d\n%s" % [String(wd["name"]), int(wd["price"]), String(wd["desc"])]
				var btn_text := "OWNED" if owned else "BUY $%d" % int(wd["price"])
				var wid := String(wd["id"])
				_shop_buttons["buy_" + wid] = _add_shop_row(v, label_text, btn_text, not owned,
					func() -> void: _on_shop_buy_weapon(wid))
			var ammo_title := _style_label(Label.new(), FONT_LABEL, Color(0.85, 0.85, 0.9))
			ammo_title.text = "AMMO"
			ammo_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			v.add_child(ammo_title)
			for a in rows["ammo"]:
				var ad: Dictionary = a as Dictionary
				var a_label := "%s — %d in reserve" % [String(ad["name"]), int(ad["reserve"])]
				var a_btn := "BUY %d / $%d" % [int(ad["box"]), int(ad["price"])]
				var awid := String(ad["id"])
				_shop_buttons["ammo_" + awid] = _add_shop_row(v, a_label, a_btn, true,
					func() -> void: _on_shop_buy_ammo(awid))
		"impound":
			var imp: Array = rows["impounded"] as Array
			if imp.is_empty():
				var none_l := _style_label(Label.new(), FONT_BODY)
				none_l.text = "No cars impounded."
				none_l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
				v.add_child(none_l)
			for i in imp.size():
				var rec: Dictionary = imp[i] as Dictionary
				var idx := i
				_shop_buttons["reclaim_%d" % idx] = _add_shop_row(v, String(rec["label"]),
					"RECLAIM $%d" % int(rec["fee"]), true,
					func() -> void: _on_shop_reclaim(idx))
	_shop_back_btn = _make_button("BACK")
	_shop_back_btn.pressed.connect(_on_shop_back)
	v.add_child(_shop_back_btn)


## One shop row: a wrapping label (left) + one action button (right).
## Returns the button so the caller can record it for the probe.
func _add_shop_row(v: VBoxContainer, label_text: String, btn_text: String, enabled: bool, action: Callable) -> Button:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 16)
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	v.add_child(row)
	var l := _style_label(Label.new(), FONT_LABEL)
	l.text = label_text
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.custom_minimum_size = Vector2(400, 0)
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(l)
	var b := Button.new()
	b.text = btn_text
	b.custom_minimum_size = Vector2(200, 64)
	b.add_theme_font_size_override("font_size", FONT_LABEL)
	b.disabled = not enabled
	b.pressed.connect(action)
	row.add_child(b)
	return b


## Narrow tab button (the full-width _make_button is 520 px — three of
## those would never fit side by side).
func _make_tab_button(text: String) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = Vector2(190, 64)
	b.add_theme_font_size_override("font_size", FONT_LABEL)
	return b


func _on_shop_buy_upgrade(track: String) -> void:
	var r: Dictionary = _main.shop_buy_upgrade(track)
	_shop_msg = String(r.get("msg", ""))
	show_screen("shop")


func _on_shop_buy_weapon(wid: String) -> void:
	var r: Dictionary = _main.shop_buy_weapon(wid)
	_shop_msg = String(r.get("msg", ""))
	show_screen("shop")


func _on_shop_buy_ammo(wid: String) -> void:
	var r: Dictionary = _main.shop_buy_ammo(wid)
	_shop_msg = String(r.get("msg", ""))
	show_screen("shop")


func _on_shop_reclaim(index: int) -> void:
	var r: Dictionary = _main.shop_reclaim_car(index)
	_shop_msg = String(r.get("msg", ""))
	show_screen("shop")


func _on_shop_back() -> void:
	if _shop_return == "pause":
		show_screen("pause")
	else:
		_main.resume_game()


## Debug: rect of a shop row button / tab button / BACK (empty if absent).
func debug_shop_button_rect(key: String) -> Rect2:
	var b: Button = _shop_buttons.get(key) as Button
	if b == null or not is_instance_valid(b):
		return Rect2()
	return b.get_global_rect()


func debug_shop_tab_rect(tab: String) -> Rect2:
	var b: Button = _shop_tab_btns.get(tab) as Button
	if b == null or not is_instance_valid(b):
		return Rect2()
	return b.get_global_rect()


func debug_shop_back_rect() -> Rect2:
	if _shop_back_btn == null or not is_instance_valid(_shop_back_btn):
		return Rect2()
	return _shop_back_btn.get_global_rect()


## Mission list (missions chunk): one row per mission (START button +
## blurb + status), plus the fail header (RETRY + CLOSE) when a mission
## has just failed. The game is paused while this screen is open, so
## the statuses are a snapshot — the timer does not tick behind it.
## Layout: compact rows (64 px buttons, section-size title) so all three
## missions + BACK fit in a 720 px landscape viewport without scrolling.
## In fail mode the rows are hidden — the screen is just the fail message
## + RETRY + CLOSE (+ BACK); CLOSE returns to the full list.
func _build_missions_screen() -> void:
	_mission_buttons.clear()
	_fail_retry_btn = null
	_fail_close_btn = null
	_missions_back_btn = null
	var v := _make_vbox(4)
	_center.add_child(v)
	var title := _style_label(Label.new(), FONT_SECTION)
	title.text = "MISSIONS"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	v.add_child(title)
	if _fail_id != "":
		var fail := _style_label(Label.new(), FONT_SECTION, Color(1.0, 0.35, 0.25))
		fail.text = "MISSION FAILED"
		fail.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		v.add_child(fail)
		var reason := _style_label(Label.new(), FONT_BODY)
		reason.text = _fail_reason
		reason.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		reason.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		reason.custom_minimum_size = Vector2(minf(get_viewport().get_visible_rect().size.x - 64.0, 680.0), 0)
		v.add_child(reason)
		var retry := _make_button("RETRY", 56.0)
		_fail_retry_btn = retry
		var retry_id := _fail_id
		retry.pressed.connect(func() -> void:
			_fail_id = ""
			_main.start_mission(retry_id))
		v.add_child(retry)
		var close := _make_button("CLOSE", 56.0)
		_fail_close_btn = close
		close.pressed.connect(func() -> void: _on_missions_back())
		v.add_child(close)
	else:
		var list: Array = []
		if _main != null and _main.get("missions") != null:
			var mm = _main.get("missions")
			if mm.has_method("get_mission_list"):
				list = mm.get_mission_list()
		for row in list:
			var id := str(row.get("id", ""))
			var b := _make_button("%s — $%d" % [str(row.get("title", "")).to_upper(), int(row.get("payout", 0))], 56.0)
			_mission_buttons[id] = b
			var row_id := id
			var row_active := bool(row.get("active", false))
			b.pressed.connect(func() -> void: _on_mission_row_pressed(row_id, row_active))
			v.add_child(b)
			var blurb := _style_label(Label.new(), FONT_BODY, Color(0.85, 0.85, 0.9))
			blurb.text = str(row.get("blurb", ""))
			blurb.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			blurb.custom_minimum_size = Vector2(minf(get_viewport().get_visible_rect().size.x - 64.0, 680.0), 0)
			v.add_child(blurb)
			var status := _style_label(Label.new(), FONT_LABEL, Color(1.0, 0.84, 0.0))
			status.text = "%s  •  %s" % [str(row.get("status", "")), str(row.get("timer", ""))]
			status.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			v.add_child(status)
		if list.is_empty():
			var none := _style_label(Label.new(), FONT_BODY)
			none.text = "No missions available."
			none.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			v.add_child(none)
	var back := _make_button("BACK", 56.0)
	_missions_back_btn = back
	back.pressed.connect(func() -> void: _on_missions_back())
	v.add_child(back)


## A mission row's button: START it (abandoning any other active one
## first — one mission at a time), or CANCEL it if it is the active one.
func _on_mission_row_pressed(mission_id: String, was_active: bool) -> void:
	if was_active:
		if _main != null and _main.has_method("cancel_mission"):
			_main.cancel_mission()
		_fail_id = ""
		show_screen("missions")
		return
	_fail_id = ""
	_main.start_mission(mission_id)


## BACK / CLOSE from the missions screen: back to where it was opened
## from (main menu, pause menu, or resume the game).
func _on_missions_back() -> void:
	_fail_id = ""
	match _missions_return:
		"main":
			show_screen("main")
		"pause":
			show_screen("pause")
		_:
			_main.resume_game()


## Debug: rects of the missions screen's buttons, for the --missions
## probe's real touch injection.
## Debug: rect of a main/pause-screen button by its text, for the
## --playfix probe's real touch injection on PLAY / SETTINGS / RESUME.
func debug_main_button_rect(text: String) -> Rect2:
	var buttons: Array = []
	_collect_buttons(_center, buttons)
	for b in buttons:
		if (b as Button).text == text:
			return (b as Control).get_global_rect()
	return Rect2()


func debug_mission_button_rect(mission_id: String) -> Rect2:
	if _mission_buttons.has(mission_id):
		var b: Button = _mission_buttons[mission_id] as Button
		if b != null and is_instance_valid(b):
			return b.get_global_rect()
	return Rect2()


func debug_fail_retry_rect() -> Rect2:
	if _fail_retry_btn != null and is_instance_valid(_fail_retry_btn):
		return _fail_retry_btn.get_global_rect()
	return Rect2()


func debug_missions_back_rect() -> Rect2:
	if _missions_back_btn != null and is_instance_valid(_missions_back_btn):
		return _missions_back_btn.get_global_rect()
	return Rect2()


func _build_text_screen(heading: String, body: String, back_to: String) -> void:
	var v := _make_vbox(18)
	_center.add_child(v)
	var title := _style_label(Label.new(), FONT_SECTION)
	title.text = heading
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	v.add_child(title)
	var text := _style_label(Label.new(), FONT_BODY)
	text.text = body
	text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	text.custom_minimum_size = Vector2(minf(get_viewport().get_visible_rect().size.x - 64.0, 680.0), 0)
	v.add_child(text)
	var back := _make_button("BACK")
	back.pressed.connect(func() -> void: show_screen(back_to))
	v.add_child(back)


func _howto_text() -> String:
	return "MOVE stick (left thumb) — walk. RUN button — run.\nLOOK stick (right thumb) — turn the camera.\nFIRE — shoot (on foot). RELOAD — reload.\nENTER / EXIT — get in and out of the car.\nGAS / BRAKE — drive.\n\nKeyboard: WASD move, E enter/exit, R reload,\nShift run, Esc pause.\n\nWanted stars rise when you shoot.\nThe hospital heals you.\nCash and guns are marked on the compass."


func _credits_text() -> String:
	return "KayKit City Builder Bits 1.0 — Kay Lousberg\n(www.kaylousberg.com), CC0.\n\nMap data © OpenStreetMap contributors.\n\nMade with Godot 4.3."


# ------------------------------------------------------------------ settings screen

func _build_settings_screen() -> void:
	var vp: Vector2 = get_viewport().get_visible_rect().size
	var panel := PanelContainer.new()
	panel.custom_minimum_size = Vector2(minf(vp.x - 48.0, 760.0), 0)
	_center.add_child(panel)
	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 24)
	margin.add_theme_constant_override("margin_right", 24)
	margin.add_theme_constant_override("margin_top", 20)
	margin.add_theme_constant_override("margin_bottom", 20)
	panel.add_child(margin)
	var v := _make_vbox(14)
	margin.add_child(v)
	var title := _style_label(Label.new(), FONT_SECTION)
	title.text = "SETTINGS"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	v.add_child(title)

	_settings_scroll = ScrollContainer.new()
	_settings_scroll.custom_minimum_size = Vector2(0, vp.y * 0.72)
	_settings_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	v.add_child(_settings_scroll)
	_settings_rows = _make_vbox(12)
	# The ScrollContainer does NOT stretch its child to the panel width
	# (found in render probe: sliders rendered ~60 px wide), so pin the
	# rows' width to the panel content width explicitly; the sliders
	# inside the rows then expand to fill it.
	_settings_rows.custom_minimum_size = Vector2(minf(vp.x - 96.0, 712.0), 0)
	_settings_scroll.add_child(_settings_rows)

	_add_section("CONTROLS")
	_add_slider_row("Camera sensitivity", "look_sens", 0.25, 2.0, 0.05, "%.2fx")
	_add_slider_row("MOVE stick sensitivity", "move_sens", 0.5, 1.5, 0.05, "%.2fx")
	_add_slider_row("Stick dead zone", "dead_zone", 0.0, 0.30, 0.01, "%.2f")
	_add_slider_row("Stick response curve", "stick_curve", 1.0, 2.0, 0.05, "%.2fx")
	_add_toggle_row("Invert camera left / right", "invert_x")
	_add_toggle_row("Invert camera up / down", "invert_y")
	_add_slider_row("Car camera re-centre", "recenter_speed", 0.0, 3.0, 0.1, "%.1f")
	_add_option_row("Touch button size", "button_size", SettingsScript.BUTTON_NAMES)
	_add_section("AUDIO")
	_add_slider_row("Music volume", "music_vol", 0.0, 1.0, 0.05, "%d%%")
	_add_slider_row("SFX volume", "sfx_vol", 0.0, 1.0, 0.05, "%d%%")
	_add_toggle_row("Mute all sound", "muted")
	_add_section("GRAPHICS")
	_add_option_row("Quality", "quality", SettingsScript.QUALITY_NAMES)
	_add_toggle_row("Show FPS counter", "show_fps")
	_add_section("GAMEPLAY")
	_add_toggle_row("Show crosshair", "show_crosshair")

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 16)
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	v.add_child(row)
	_settings_reset_btn = Button.new()
	_settings_reset_btn.text = "RESET TO DEFAULTS"
	_settings_reset_btn.custom_minimum_size = Vector2(300, 72)
	_settings_reset_btn.add_theme_font_size_override("font_size", FONT_LABEL)
	_settings_reset_btn.pressed.connect(_on_reset_defaults)
	row.add_child(_settings_reset_btn)
	_settings_back_btn = _make_button("BACK")
	_settings_back_btn.custom_minimum_size = Vector2(220, 72)
	_settings_back_btn.pressed.connect(func() -> void: show_screen(_settings_return))
	row.add_child(_settings_back_btn)


func _on_reset_defaults() -> void:
	_settings.reset_to_defaults()
	show_screen("settings")


func _add_section(text: String) -> void:
	var h := _style_label(Label.new(), FONT_SECTION, Color(0.65, 0.8, 1.0))
	h.text = text
	_settings_rows.add_child(h)


func _add_slider_row(label_text: String, key: String, lo: float, hi: float, step: float, fmt: String) -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	_settings_rows.add_child(row)
	var label := _style_label(Label.new(), FONT_LABEL)
	label.text = label_text
	label.custom_minimum_size = Vector2(ROW_LABEL_W, 0)
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	row.add_child(label)
	var slider := HSlider.new()
	slider.min_value = lo
	slider.max_value = hi
	slider.step = step
	slider.value = float(_settings.get_value(key))
	slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	slider.custom_minimum_size = Vector2(0, 64)
	row.add_child(slider)
	var val := _style_label(Label.new(), FONT_LABEL)
	val.custom_minimum_size = Vector2(ROW_VALUE_W, 0)
	val.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	val.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	row.add_child(val)
	var update := func(v: float) -> void:
		if fmt == "%d%%":
			val.text = "%d%%" % int(roundf(v * 100.0))
		else:
			val.text = fmt % v
	update.call(slider.value)
	slider.value_changed.connect(func(v: float) -> void:
		update.call(v)
		_settings.set_value(key, v))


func _add_toggle_row(label_text: String, key: String) -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	_settings_rows.add_child(row)
	var label := _style_label(Label.new(), FONT_LABEL)
	label.text = label_text
	label.custom_minimum_size = Vector2(ROW_LABEL_W, 0)
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(label)
	var check := CheckButton.new()
	check.button_pressed = bool(_settings.get_value(key))
	check.custom_minimum_size = Vector2(64, 64)
	check.add_theme_font_size_override("font_size", FONT_LABEL)
	check.toggled.connect(func(on: bool) -> void: _settings.set_value(key, on))
	row.add_child(check)


func _add_option_row(label_text: String, key: String, items: Array) -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	_settings_rows.add_child(row)
	var label := _style_label(Label.new(), FONT_LABEL)
	label.text = label_text
	label.custom_minimum_size = Vector2(ROW_LABEL_W, 0)
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	row.add_child(label)
	var opt := OptionButton.new()
	for item in items:
		opt.add_item(str(item))
	opt.selected = clampi(int(_settings.get_value(key)), 0, items.size() - 1)
	opt.custom_minimum_size = Vector2(200, 64)
	opt.add_theme_font_size_override("font_size", FONT_LABEL)
	opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	opt.item_selected.connect(func(idx: int) -> void: _settings.set_value(key, idx))
	row.add_child(opt)


func _collect_buttons(node: Node, out: Array) -> void:
	for child in node.get_children():
		if child is Button:
			out.append(child)
		_collect_buttons(child, out)


# ------------------------------------------------------------------ --menu probe

func _pcheck(name: String, cond: bool) -> void:
	print("MENU check %s: %s" % [name, "PASS" if cond else "FAIL"])
	if not cond:
		_probe_failures += 1


func _pcapture(tag: String) -> void:
	var tex := get_viewport().get_texture()
	if tex == null:
		# Headless (dummy renderer) has no viewport texture to save;
		# the renders come from the Xvfb run instead.
		print("MENU %s: no viewport texture (headless), skipped" % tag)
		return
	var img := tex.get_image()
	if img == null:
		print("MENU %s: viewport image null, skipped" % tag)
		return
	var path := "/home/hatch/workspace/tmp/malvern-menu-test/renders/menu_%s.png" % tag
	var err := img.save_png(path)
	var draws := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
	print("MENU %s: saved=%s err=%s draws=%d vp=%s" % [
		tag, path, str(err), draws, str(get_viewport().get_visible_rect().size)])


func _probe_step() -> void:
	_probe_frame += 1
	match _probe_stage:
		0:  # boot: menu must be open, tree paused, HUD hidden
			if _probe_frame >= 30:
				_pcheck("boot_menu_open", _open and _current == "main")
				_pcheck("boot_tree_paused", get_tree().paused)
				_pcheck("boot_hud_hidden", _main.hud == null or not _main.hud.visible)
				get_window().size = Vector2(720, 1280)  # portrait
				_probe_stage = 1
				_probe_frame = 0
		1:  # portrait main menu: layout + capture
			if _probe_frame == 12:
				var vp: Vector2 = get_viewport().get_visible_rect().size
				var problems: Array = debug_layout_check(vp)
				print("MENU layout portrait vp=%s problems=%s" % [str(vp), str(problems)])
				_pcheck("portrait_layout_clean", problems.is_empty())
				# Headless has no window to resize: the viewport stays
				# 1280x720, so portrait geometry is proven in the Xvfb
				# run, not here. The layout check above still ran.
				if DisplayServer.get_name() != "headless":
					_pcheck("portrait_is_portrait", vp.y > vp.x)
				_pcheck("menu_root_sized", _root != null and _root.size == vp)
				_pcapture("portrait")
				_probe_stage = 2
				_probe_frame = 0
				get_window().size = Vector2(1280, 720)  # landscape
		2:  # landscape main menu: layout + capture
			if _probe_frame == 12:
				var vp: Vector2 = get_viewport().get_visible_rect().size
				var problems: Array = debug_layout_check(vp)
				print("MENU layout landscape vp=%s problems=%s" % [str(vp), str(problems)])
				_pcheck("landscape_layout_clean", problems.is_empty())
				_pcheck("landscape_is_landscape", vp.x > vp.y)
				_pcapture("landscape")
				_probe_stage = 3
				_probe_frame = 0
				show_screen("settings", "main")
		3:  # settings screen, landscape: layout + capture
			if _probe_frame == 12:
				var vp: Vector2 = get_viewport().get_visible_rect().size
				var problems: Array = debug_layout_check(vp)
				print("MENU layout settings vp=%s problems=%s" % [str(vp), str(problems)])
				_pcheck("settings_layout_clean", problems.is_empty())
				_pcapture("settings_landscape")
				_probe_stage = 4
				_probe_frame = 0
		4:  # settings round-trip: save, reload fresh, check live apply
			_settings.set_value("look_sens", 1.5)
			_settings.set_value("dead_zone", 0.25)
			_settings.set_value("button_size", 2)
			_settings.set_value("stick_curve", 2.0)
			var fresh = SettingsScript.new()
			_pcheck("save_reload_look", is_equal_approx(float(fresh.get_value("look_sens")), 1.5))
			_pcheck("save_reload_deadzone", is_equal_approx(float(fresh.get_value("dead_zone")), 0.25))
			_pcheck("save_reload_buttonsize", int(fresh.get_value("button_size")) == 2)
			_pcheck("save_reload_curve", is_equal_approx(float(fresh.get_value("stick_curve")), 2.0))
			_pcheck("apply_deadzone", _main.joystick != null and is_equal_approx(float(_main.joystick.get("dead_zone")), 0.25))
			_pcheck("apply_look_rate", _main.player != null and is_equal_approx(float(_main.player.get("look_yaw_rate")), 3.3))
			_pcheck("apply_car_look_rate", _main.car != null and is_equal_approx(float(_main.car.get("look_yaw_rate")), 3.3))
			_pcheck("apply_button_scale", _main.touch != null and is_equal_approx(float(_main.touch.get("_btn_scale")), 1.25))
			_pcheck("apply_curve_look", _main.cam_stick != null and is_equal_approx(float(_main.cam_stick.get("response_curve")), 2.0))
			_pcheck("apply_curve_move", _main.joystick != null and is_equal_approx(float(_main.joystick.get("response_curve")), 2.0))
			# Ease-in shape (curve 2.0, dead zone 0.25): half deflection
			# answers well under half, full deflection still answers 1.0.
			if _main.cam_stick != null and _main.cam_stick.has_method("simulate_look"):
				_main.cam_stick.simulate_look(Vector2(0.5, 0))
				var half_look: float = _main.cam_stick.get_look_vector().length()
				_main.cam_stick.simulate_look(Vector2(1, 0))
				var full_look: float = _main.cam_stick.get_look_vector().length()
				_main.cam_stick.simulate_look(Vector2.ZERO)
				print("MENU curve look: half=%.3f (expect ~0.12) full=%.3f (expect 1.0)" % [half_look, full_look])
				_pcheck("curve_look_half_eased", half_look > 0.05 and half_look < 0.30)
				_pcheck("curve_look_full_1", is_equal_approx(full_look, 1.0))
			if _main.joystick != null and _main.joystick.has_method("simulate_vector"):
				_main.joystick.simulate_vector(Vector2(0, 0.5))
				var half_move: float = _main.joystick.get_move_vector().length()
				_main.joystick.simulate_vector(Vector2(0, 1))
				var full_move: float = _main.joystick.get_move_vector().length()
				_main.joystick.simulate_vector(Vector2.ZERO)
				print("MENU curve move: half=%.3f (expect ~0.12) full=%.3f (expect 1.0)" % [half_move, full_move])
				_pcheck("curve_move_half_eased", half_move > 0.05 and half_move < 0.30)
				_pcheck("curve_move_full_1", is_equal_approx(full_move, 1.0))
			# Large buttons must still fit: landscape first, then portrait.
			var vp: Vector2 = get_viewport().get_visible_rect().size
			var probs: Array = _main.touch.debug_layout_check(vp) if _main.touch != null else ["no touch"]
			print("MENU large_buttons landscape problems=%s" % str(probs))
			_pcheck("large_buttons_landscape", probs.is_empty())
			_probe_stage = 5
			_probe_frame = 0
			get_window().size = Vector2(720, 1280)  # portrait
		5:  # large buttons, portrait
			if _probe_frame == 12:
				var vp: Vector2 = get_viewport().get_visible_rect().size
				var probs: Array = _main.touch.debug_layout_check(vp) if _main.touch != null else ["no touch"]
				print("MENU large_buttons portrait problems=%s" % str(probs))
				# Same headless caveat as stage 1: the viewport never
				# became portrait, so this re-checks landscape here.
				_pcheck("large_buttons_portrait", probs.is_empty())
				# Restore the live defaults.
				_settings.set_value("look_sens", 1.0)
				_settings.set_value("dead_zone", 0.12)
				_settings.set_value("button_size", 1)
				_settings.set_value("stick_curve", 1.5)
				_probe_stage = 6
				_probe_frame = 0
				get_window().size = Vector2(1280, 720)  # landscape
		6:  # PLAY — REAL TOUCH on the PLAY button. Never again a direct
			# start_game() call: the play-fix proved a direct call passes
			# with a dead PLAY button (touch never reaches a Button).
			# The settings screen is showing (stages 3-5), so go back to
			# the main screen first; containers sort next frame, so the
			# rect is read a few frames later. (Frame 1 is the first
			# frame of the stage — _probe_frame is incremented before
			# the match, so frame 0 never fires.)
			if _probe_frame == 1:
				show_screen("main")
			elif _probe_frame == 12:
				var pr: Rect2 = debug_main_button_rect("PLAY")
				_pcheck("play_rect_found", pr.size.x > 0.0 and pr.size.y > 0.0)
				_main._inject_touch(0, pr.get_center(), true)
				_probe_stage = 11
				_probe_frame = 0
		11:  # PLAY touch: release, then check the game started.
			if _probe_frame == 3:
				_main._inject_touch(0, debug_main_button_rect("PLAY").get_center(), false)
			elif _probe_frame >= 12:
				_pcheck("play_unpaused", not get_tree().paused)
				_pcheck("play_menu_hidden", not _open)
				_pcheck("play_hud_visible", _main.hud != null and _main.hud.visible)
				_probe_stage = 12
				_probe_frame = 0
		12:  # Tap-outside regression (real touch, emulation as shipped):
			# a tap on empty screen must not fire a shot.
			if _probe_frame == 1:
				_probe_ammo0 = _main.gs.ammo_mag if _main.gs != null else -1
				_probe_wanted0 = _main.gs.wanted if _main.gs != null else -1
				_main._inject_touch(0, Vector2(700, 360), true)
			elif _probe_frame == 4:
				_main._inject_touch(0, Vector2(700, 360), false)
			elif _probe_frame >= 16:
				var a1: int = _main.gs.ammo_mag if _main.gs != null else -1
				var w1: int = _main.gs.wanted if _main.gs != null else -1
				print("MENU tap_outside touch: ammo %d -> %d wanted %d -> %d" % [_probe_ammo0, a1, _probe_wanted0, w1])
				_pcheck("tap_outside_no_shot", a1 == _probe_ammo0 and w1 == _probe_wanted0)
				_probe_stage = 7
				_probe_frame = 0
		7:  # pause via toggle, then WAIT: a screen built this frame has
			# not been laid out yet (containers sort next frame), so a
			# layout check in the same frame sees all buttons at (0,0).
			if _probe_frame >= 30:
				_main.toggle_pause()
				_probe_stage = 8
				_probe_frame = 0
		8:  # pause menu, laid out: check + capture, then resume
			if _probe_frame >= 5:
				_pcheck("pause_tree_paused", get_tree().paused)
				_pcheck("pause_screen_shown", _open and _current == "pause")
				var vp: Vector2 = get_viewport().get_visible_rect().size
				var problems: Array = debug_layout_check(vp)
				print("MENU layout pause vp=%s problems=%s" % [str(vp), str(problems)])
				_pcheck("pause_layout_clean", problems.is_empty())
				_pcapture("pause_landscape")
				_main.resume_game()
				_pcheck("resume_unpaused", not get_tree().paused)
				_pcheck("resume_menu_hidden", not _open)
				_probe_stage = 9
				_probe_frame = 0
		9:  # quit to menu: fresh run at spawn, menu open, paused
			if _probe_frame >= 12:
				_main.toggle_pause()
				_main.quit_to_menu()
				_pcheck("quit_menu_open", _open and _current == "main")
				_pcheck("quit_tree_paused", get_tree().paused)
				_pcheck("quit_hud_hidden", _main.hud == null or not _main.hud.visible)
				var spawn := Vector2(-3.5, 2.4)
				var ppos := Vector2(_main.player.global_position.x, _main.player.global_position.z)
				_pcheck("quit_player_at_spawn", ppos.distance_to(spawn) < 2.0)
				_pcheck("quit_on_foot", not _main.player.is_in_car)
				_pcheck("quit_health_100", _main.gs.health == 100)
				_pcheck("quit_money_0", _main.gs.money == 0)
				_pcheck("quit_wanted_0", _main.gs.wanted == 0)
				_pcheck("quit_ammo_12_36", _main.gs.ammo_mag == 12 and _main.gs.ammo_reserve == 36)
				_probe_stage = 10
				_probe_frame = 0
		10:
			if _probe_frame >= 5:
				print("MENU DONE failures=%d" % _probe_failures)
				get_tree().quit()


# ------------------------------------------------------------------ --playfix probe

func _pfcheck(name: String, cond: bool) -> void:
	print("PLAYFIX check %s: %s" % [name, "PASS" if cond else "FAIL"])
	if not cond:
		_pf_failures += 1


## Decisive test for the play-fix: every menu/HUD button is driven by a
## REAL injected InputEventScreenTouch on its real rect — the exact event
## a phone tap produces in the web export. A mouse click on the same
## rect is the control (the button -> signal -> menu flow). Stages run
## in order; stages 1/2 leave the game at the main menu again so the
## later stages can test the other buttons from there.
func _playfix_step() -> void:
	_pf_frame += 1
	match _pf_stage:
		0:  # settle: report the emulation state, find PLAY
			if _pf_frame >= 30:
				var emu: bool = bool(ProjectSettings.get_setting("input_devices/pointing/emulate_mouse_from_touch"))
				print("PLAYFIX boot emulate_mouse_from_touch=%s touchscreen=%s vp=%s paused=%s" % [
					str(emu), str(DisplayServer.is_touchscreen_available()),
					str(get_viewport().get_visible_rect().size), str(get_tree().paused)])
				_pf_rect = debug_main_button_rect("PLAY")
				var vp: Vector2 = get_viewport().get_visible_rect().size
				print("PLAYFIX play rect=%s vp=%s" % [str(_pf_rect), str(vp)])
				_pfcheck("play_rect_found", _pf_rect.size.x > 0.0 and _pf_rect.size.y > 0.0)
				_pfcheck("play_rect_inside_vp", Rect2(Vector2.ZERO, vp).encloses(_pf_rect))
				_pf_stage = 1
				_pf_frame = 0
		1:  # REAL TOUCH on PLAY (the decisive test)
			if _pf_frame == 1:
				_main._inject_touch(0, _pf_rect.get_center(), true)
			elif _pf_frame == 4:
				_main._inject_touch(0, _pf_rect.get_center(), false)
			elif _pf_frame >= 14:
				var started: bool = not get_tree().paused and not _open and _main.hud != null and _main.hud.visible
				print("PLAYFIX touch PLAY: paused=%s menu_open=%s hud_visible=%s" % [
					str(get_tree().paused), str(_open), str(_main.hud.visible if _main.hud != null else false)])
				_pfcheck("play_touch_starts_game", started)
				# Back to the menu (test setup, not the thing under test)
				# so the later stages can test the other buttons.
				_main.quit_to_menu()
				_pf_stage = 3 if started else 2
				_pf_frame = 0
		2:  # control: MOUSE CLICK on PLAY (same button, other event type)
			if _pf_frame == 1:
				_main._m_click_press(_pf_rect.get_center())
			elif _pf_frame == 4:
				_main._m_click_release(_pf_rect.get_center())
			elif _pf_frame >= 14:
				var started2: bool = not get_tree().paused and not _open and _main.hud != null and _main.hud.visible
				print("PLAYFIX click PLAY: paused=%s menu_open=%s hud_visible=%s" % [
					str(get_tree().paused), str(_open), str(_main.hud.visible if _main.hud != null else false)])
				_pfcheck("play_click_starts_game", started2)
				_main.quit_to_menu()
				_pf_stage = 3
				_pf_frame = 0
		3:  # REAL TOUCH on SETTINGS
			if _pf_frame == 1:
				_pf_rect = debug_main_button_rect("SETTINGS")
				_main._inject_touch(0, _pf_rect.get_center(), true)
			elif _pf_frame == 4:
				_main._inject_touch(0, _pf_rect.get_center(), false)
			elif _pf_frame >= 14:
				_pf_settings_opened = _current == "settings"
				_pfcheck("settings_touch_opens", _pf_settings_opened)
				_pf_stage = 4
				_pf_frame = 0
		4:  # REAL TOUCH on settings BACK
			if _pf_frame == 1:
				_pf_rect = _settings_back_btn.get_global_rect() if _settings_back_btn != null else Rect2()
				_main._inject_touch(0, _pf_rect.get_center(), true)
			elif _pf_frame == 4:
				_main._inject_touch(0, _pf_rect.get_center(), false)
			elif _pf_frame >= 14:
				# Only a real pass if settings was actually open (else we
				# are still on "main" and the check would pass vacuously).
				_pfcheck("settings_back_touch", _pf_settings_opened and _current == "main")
				_pf_stage = 5
				_pf_frame = 0
		5:  # REAL TOUCH on MISSIONS (main menu)
			if _pf_frame == 1:
				_pf_rect = debug_main_button_rect("MISSIONS")
				_main._inject_touch(0, _pf_rect.get_center(), true)
			elif _pf_frame == 4:
				_main._inject_touch(0, _pf_rect.get_center(), false)
			elif _pf_frame >= 14:
				_pf_missions_opened = _current == "missions"
				_pfcheck("missions_touch_opens", _pf_missions_opened)
				_pf_stage = 6
				_pf_frame = 0
		6:  # REAL TOUCH on missions BACK
			if _pf_frame == 1:
				_pf_rect = debug_missions_back_rect()
				_main._inject_touch(0, _pf_rect.get_center(), true)
			elif _pf_frame == 4:
				_main._inject_touch(0, _pf_rect.get_center(), false)
			elif _pf_frame >= 14:
				_pfcheck("missions_back_touch", _pf_missions_opened and _current == "main")
				_pf_stage = 7
				_pf_frame = 0
		7:  # Start the game (mouse click = setup), then REAL TOUCH on the
			# HUD pause "II" — it must pause EXACTLY once (a double fire
			# would toggle pause straight back off).
			if _pf_frame == 1:
				_pf_rect = debug_main_button_rect("PLAY")
				_main._m_click_press(_pf_rect.get_center())
			elif _pf_frame == 4:
				_main._m_click_release(_pf_rect.get_center())
			elif _pf_frame == 7:
				# Diagnostic: is the game actually playing, and where is
				# the pause button, before the tap lands?
				print("PLAYFIX pause tap pre: paused=%s ui_state=%s hud_visible=%s pause_rect=%s" % [
					str(get_tree().paused), str(_main.get("_ui_state")),
					str(_main.hud.visible if _main.hud != null else false),
					str(_main.hud.get_pause_button_rect())])
			elif _pf_frame == 8:
				_pf_rect = _main.hud.get_pause_button_rect()
				_main._inject_touch(0, _pf_rect.get_center(), true)
			elif _pf_frame == 11:
				_main._inject_touch(0, _pf_rect.get_center(), false)
			elif _pf_frame == 12:
				print("PLAYFIX pause tap post-release: paused=%s current=%s" % [str(get_tree().paused), _current])
			elif _pf_frame >= 20:
				print("PLAYFIX pause tap: paused=%s current=%s" % [str(get_tree().paused), _current])
				_pf_was_paused = get_tree().paused and _current == "pause"
				_pfcheck("pause_touch_once", _pf_was_paused)
				_pf_stage = 8
				_pf_frame = 0
		8:  # REAL TOUCH on RESUME
			if _pf_frame == 1:
				_pf_rect = debug_main_button_rect("RESUME")
				if _pf_rect.size.x > 0.0:
					_main._inject_touch(0, _pf_rect.get_center(), true)
				else:
					print("PLAYFIX resume tap: no RESUME button (pause never opened), skipping tap")
			elif _pf_frame == 4:
				if _pf_rect.size.x > 0.0:
					_main._inject_touch(0, _pf_rect.get_center(), false)
			elif _pf_frame >= 14:
				_pfcheck("resume_touch", _pf_was_paused and not get_tree().paused and not _open)
				_pf_stage = 9
				_pf_frame = 0
		9:  # REAL TOUCH tap-outside (empty screen, right half): no shot
			if _pf_frame == 1:
				_pf_ammo0 = _main.gs.ammo_mag if _main.gs != null else -1
				_pf_wanted0 = _main.gs.wanted if _main.gs != null else -1
				_main._inject_touch(0, Vector2(700, 360), true)
			elif _pf_frame == 4:
				_main._inject_touch(0, Vector2(700, 360), false)
			elif _pf_frame >= 20:
				var a1: int = _main.gs.ammo_mag if _main.gs != null else -1
				var w1: int = _main.gs.wanted if _main.gs != null else -1
				print("PLAYFIX tap_outside touch: ammo %d -> %d wanted %d -> %d" % [_pf_ammo0, a1, _pf_wanted0, w1])
				_pfcheck("tap_outside_touch_no_shot", a1 == _pf_ammo0 and w1 == _pf_wanted0)
				_pf_stage = 10
				_pf_frame = 0
		10:  # DESKTOP mouse click on empty screen: the shot must still fire.
			# Different spot from stage 9's touch (left half, (300,500)):
			# the deferred shot cancels only clicks a recent touch
			# landed near, so a click elsewhere must fire.
			if _pf_frame == 1:
				_pf_ammo0 = _main.gs.ammo_mag if _main.gs != null else -1
				_main._m_click_press(Vector2(300, 500))
			elif _pf_frame == 4:
				_main._m_click_release(Vector2(300, 500))
			elif _pf_frame >= 20:
				var a2: int = _main.gs.ammo_mag if _main.gs != null else -1
				print("PLAYFIX click empty screen: ammo %d -> %d" % [_pf_ammo0, a2])
				_pfcheck("click_empty_screen_shoots", a2 == _pf_ammo0 - 1)
				_pf_stage = 11
				_pf_frame = 0
		11:  # portrait 720x1604 (Shane's moto g): PLAY inside the viewport
			if _pf_frame == 1:
				_main.quit_to_menu()
				get_window().size = Vector2(720, 1604)
			elif _pf_frame >= 14:
				var vp2: Vector2 = get_viewport().get_visible_rect().size
				_pf_rect = debug_main_button_rect("PLAY")
				print("PLAYFIX portrait vp=%s play rect=%s" % [str(vp2), str(_pf_rect)])
				_pfcheck("play_rect_portrait_inside", Rect2(Vector2.ZERO, vp2).encloses(_pf_rect))
				_pf_stage = 12
				_pf_frame = 0
		12:  # REAL TOUCH on PLAY in portrait
			if _pf_frame == 1:
				_main._inject_touch(0, _pf_rect.get_center(), true)
			elif _pf_frame == 4:
				_main._inject_touch(0, _pf_rect.get_center(), false)
			elif _pf_frame >= 14:
				var started3: bool = not get_tree().paused and not _open and _main.hud != null and _main.hud.visible
				_pfcheck("play_touch_portrait", started3)
				_pf_stage = 13
				_pf_frame = 0
		13:
			if _pf_frame >= 5:
				print("PLAYFIX DONE failures=%d" % _pf_failures)
				get_tree().quit()
