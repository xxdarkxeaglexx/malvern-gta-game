extends Control
## Right virtual stick — camera look (Godot 4.3). Twin of joystick.gd but
## outputs a look RATE vector instead of a move vector: x = yaw rate
## (stick right +), y = pitch rate (stick up +), each -1..1, with a dead
## zone. The player (on foot) and the car (driving) both read it; the
## active camera consumes it.
##
## Multi-touch safe: tracks ONE touch index and ignores every other index
## while dragging (same pattern as joystick.gd), so the left stick and
## this stick work at the same time with two thumbs.
##
## API: get_look_vector() -> Vector2 (x right, y up, -1..1).
## Test hook: simulate_look(v) sets the same state as a drag.

const RADIUS := 90.0       # knob travel, px from centre
const BASE_RADIUS := 108.0 # drawn base circle radius, px
const KNOB_RADIUS := 42.0
var dead_zone := 0.12  # stick deflection below this reads as zero (settings)
var response_curve := 1.5  # ease-in exponent (settings, 1.0 linear .. 2.0)

var _knob_offset := Vector2.ZERO  # px from centre, length <= RADIUS
var _dragging := false
var _drag_index := -1  # touch index, or -1 for mouse drag
var external_control := false  # controls-fix chunk: the touch dispatcher
	# drives this node via simulate_look()/cancel_drag(); when true the
	# node's own _gui_input/_input stay out so one finger is never
	# handled twice.


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	queue_redraw()


## Look vector: x right, y up (screen-up). Zero at rest / inside the dead zone.
## The response eases in (same curve as the MOVE stick): deflection is
## remapped from [dead_zone, 1] to [0, 1] and raised to `response_curve`,
## so small looks are gentle and full deflection still reaches 1.0 —
## the 2.2 / 1.6 rad/s top-end rates are unchanged.
func get_look_vector() -> Vector2:
	var v := Vector2(_knob_offset.x / RADIUS, -_knob_offset.y / RADIUS)
	if v.length() < dead_zone:
		return Vector2.ZERO
	if v.length() > 1.0:
		v = v.normalized()
	var t := clampf((v.length() - dead_zone) / (1.0 - dead_zone), 0.0, 1.0)
	return v.normalized() * pow(t, response_curve)


## Test/headless hook: pretend the knob was dragged to this vector
## (x right, y up, -1..1).
func simulate_look(v: Vector2) -> void:
	var c := v
	if c.length() > 1.0:
		c = c.normalized()
	_knob_offset = Vector2(c.x, -c.y) * RADIUS
	_dragging = c != Vector2.ZERO
	queue_redraw()


## Drop a drag in progress (e.g. the control was hidden mid-drag).
func cancel_drag() -> void:
	_dragging = false
	_drag_index = -1
	_knob_offset = Vector2.ZERO
	queue_redraw()


func _center() -> Vector2:
	return size * 0.5


## pos is in this control's LOCAL coordinates (_gui_input already delivers
## local coords). Use _update_knob_viewport() for raw _input events.
func _update_knob(local_pos: Vector2) -> void:
	var offset: Vector2 = local_pos - _center()
	if offset.length() > RADIUS:
		offset = offset.normalized() * RADIUS
	_knob_offset = offset
	queue_redraw()


func _update_knob_viewport(screen_pos: Vector2) -> void:
	var local: Vector2 = get_global_transform_with_canvas().affine_inverse() * screen_pos
	_update_knob(local)


func _gui_input(event: InputEvent) -> void:
	if external_control:
		return
	if event is InputEventScreenTouch:
		var t := event as InputEventScreenTouch
		if t.pressed and not _dragging:
			_dragging = true
			_drag_index = t.index
			_update_knob(t.position)
		elif not t.pressed and _dragging and t.index == _drag_index:
			_dragging = false
			_drag_index = -1
			_knob_offset = Vector2.ZERO
			queue_redraw()
	elif event is InputEventScreenDrag:
		var d := event as InputEventScreenDrag
		if _dragging and d.index == _drag_index:
			_update_knob(d.position)
	elif event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT:
			if mb.pressed and not _dragging:
				_dragging = true
				_drag_index = -1
				_update_knob(mb.position)
			elif not mb.pressed and _dragging and _drag_index == -1:
				_dragging = false
				_knob_offset = Vector2.ZERO
				queue_redraw()
	elif event is InputEventMouseMotion:
		if _dragging and _drag_index == -1:
			_update_knob((event as InputEventMouseMotion).position)


## Keep tracking the drag if the finger/mouse leaves the control rect.
func _input(event: InputEvent) -> void:
	if external_control:
		return
	if not _dragging:
		return
	if event is InputEventScreenDrag:
		var d := event as InputEventScreenDrag
		if d.index == _drag_index:
			_update_knob_viewport(d.position)
	elif event is InputEventScreenTouch:
		var t := event as InputEventScreenTouch
		if not t.pressed and t.index == _drag_index:
			_dragging = false
			_drag_index = -1
			_knob_offset = Vector2.ZERO
			queue_redraw()
	elif event is InputEventMouseMotion:
		if _drag_index == -1:
			_update_knob_viewport((event as InputEventMouseMotion).position)
	elif event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT and not mb.pressed and _drag_index == -1:
			_dragging = false
			_knob_offset = Vector2.ZERO
			queue_redraw()


func _draw() -> void:
	var c := _center()
	# Blue-tinted so the two sticks read apart at a glance (move = white).
	draw_circle(c, BASE_RADIUS, Color(0.55, 0.75, 1.0, 0.12))
	draw_arc(c, BASE_RADIUS, 0.0, TAU, 48, Color(0.55, 0.75, 1.0, 0.4), 3.0)
	draw_circle(c + _knob_offset, KNOB_RADIUS, Color(0.55, 0.75, 1.0, 0.35))
	draw_arc(c + _knob_offset, KNOB_RADIUS, 0.0, TAU, 32, Color(0.55, 0.75, 1.0, 0.65), 3.0)
	var font := ThemeDB.fallback_font
	if font != null:
		draw_string(font, Vector2(0, 34), "LOOK", HORIZONTAL_ALIGNMENT_CENTER, size.x, 26, Color(1, 1, 1, 0.55))
