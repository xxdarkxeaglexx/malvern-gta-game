extends Control
## Top-centre compass strip (Malvern v2, Chunk 5).
##
## Godot 4.3 only, gl_compatibility. No textures: everything is drawn in
## _draw() with the fallback font (ticks, cardinal labels, marker diamonds
## and text). Default size 600x124, anchored top-centre; the coordinator
## may override the offsets after add_child() if a different width is
## wanted, but 600 px is the widest that still leaves the HUD clusters
## (top-left / top-right) clear in 1280x720 landscape, and it fits a
## 720 px-wide portrait screen with 60 px margins.
##
## Coordinate frame (same as main.gd): north = -Z, east = +X.
## Heading 0 = North, clockwise: 90 = East, 180 = South, 270 = West.
## A camera yaw of 0 faces north, so heading_degrees() = -yaw in degrees,
## wrapped to 0..360. (Check: yaw -90 deg faces +X = East = heading 90.)
##
## Usage (coordinator, every frame or when the camera moves):
##     compass.set_camera_yaw(camera.global_rotation.y)
##     compass.set_player_pos(player.global_position)
##     compass.set_markers([...])   # once, or when POIs change
##
## Marker dict: {"label": "POLICE", "world_pos": Vector3(...),
##               "colour": Color.BLUE, "icon_char": "P"}
## "color" is accepted as a spelling of "colour". Missing icon_char
## defaults to the first letter of the label; missing colour defaults
## to white. Required markers: POLICE (blue), HOSPITAL (red "+"),
## FIRE (red), GUN (grey), CASH (green).

const HALF_WINDOW_DEG := 60.0  # strip shows heading +/- 60 deg
const STRIP_HEIGHT := 124.0
const DEFAULT_WIDTH := 600.0

var _camera_yaw := 0.0
var _player_pos := Vector3.ZERO
var _markers: Array = []


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	# Default placement: top-centre, 600x120. Coordinator may override.
	anchor_left = 0.5
	anchor_right = 0.5
	anchor_top = 0.0
	anchor_bottom = 0.0
	offset_left = -DEFAULT_WIDTH * 0.5
	offset_right = DEFAULT_WIDTH * 0.5
	offset_top = 0.0
	offset_bottom = STRIP_HEIGHT
	custom_minimum_size = Vector2(DEFAULT_WIDTH, STRIP_HEIGHT)


# ------------------------------------------------------------------ API

## Camera yaw in radians (camera.global_rotation.y). Triggers a redraw.
func set_camera_yaw(yaw: float) -> void:
	_camera_yaw = yaw
	queue_redraw()


func set_player_pos(p: Vector3) -> void:
	_player_pos = p
	queue_redraw()


## Array of marker dicts (see header). Stored by value; triggers a redraw.
func set_markers(markers: Array) -> void:
	_markers = markers.duplicate()
	queue_redraw()


## Current heading in degrees, 0 = North, clockwise, wrapped 0..360.
func heading_degrees() -> float:
	return _wrap_deg(-rad_to_deg(_camera_yaw))


## Bearing from the player to a world position, same convention as heading.
func bearing_to(target: Vector3) -> float:
	var d: Vector3 = target - _player_pos
	return _wrap_deg(rad_to_deg(atan2(d.x, -d.z)))


## Relative bearing: how far a bearing sits from the current heading,
## wrapped to -180..+180. |rel| <= HALF_WINDOW_DEG means on the strip.
func relative_bearing(bearing: float) -> float:
	var r: float = fmod(bearing - heading_degrees() + 540.0, 360.0) - 180.0
	return r


## Strip x (in this Control's local coords) for a relative bearing.
## Centre of the strip = current heading. Outside the window the value
## falls outside 0..size.x, so callers should check visibility first.
func marker_screen_x(rel_deg: float) -> float:
	var half_w: float = size.x * 0.5 - 8.0
	return size.x * 0.5 + (rel_deg / HALF_WINDOW_DEG) * half_w


## True when a marker at this relative bearing is drawn on the strip.
func is_on_strip(rel_deg: float) -> bool:
	return absf(rel_deg) <= HALF_WINDOW_DEG - 5.0


# ------------------------------------------------------------------ draw

func _draw() -> void:
	var font: Font = ThemeDB.fallback_font
	if font == null:
		return
	var w: float = size.x
	var cx: float = w * 0.5
	var heading: float = heading_degrees()

	# Background + border.
	draw_rect(Rect2(Vector2.ZERO, size), Color(0, 0, 0, 0.45))
	draw_rect(Rect2(Vector2.ZERO, size), Color(1, 1, 1, 0.25), false, 2.0)

	# Heading readout chip, top-right (own pill, so it never collides
	# with tick labels or marker text; it may cover a tick label at the
	# far right edge for a moment — acceptable, the chip is the readout).
	var chip := Rect2(w - 118.0, 4.0, 112.0, 28.0)
	draw_rect(chip, Color(0, 0, 0, 0.6))
	draw_rect(chip, Color(1.0, 0.84, 0.0, 0.6), false, 1.0)
	_draw_centred(font, "%d° %s" % [int(roundf(heading)), _heading_name(heading)], 26.0, 20, Color(1.0, 0.84, 0.0), w - 62.0)

	# Degree ticks every 15 deg, aligned to absolute headings.
	var start_deg: float = floor((heading - HALF_WINDOW_DEG) / 15.0) * 15.0
	var deg := start_deg
	while deg <= heading + HALF_WINDOW_DEG:
		var rel: float = relative_bearing(_wrap_deg(deg))
		if absf(rel) <= HALF_WINDOW_DEG:
			var x: float = marker_screen_x(rel)
			var is_cardinal: bool = int(deg) % 90 == 0
			var is_inter: bool = int(deg) % 45 == 0
			var top_y := 30.0
			var bot_y := 42.0
			if is_cardinal:
				top_y = 26.0
				bot_y = 48.0
			elif is_inter:
				top_y = 28.0
				bot_y = 46.0
			draw_line(Vector2(x, top_y), Vector2(x, bot_y), Color(1, 1, 1, 0.85), 2.0)
			if is_inter:
				var label := _heading_name(_wrap_deg(deg))
				_draw_centred(font, label, 22.0, 22, Color(1, 1, 1), x)
		deg += 15.0

	# Centre caret (gold triangle) marking the current heading.
	var caret := PackedVector2Array([
		Vector2(cx - 8, 46), Vector2(cx + 8, 46), Vector2(cx, 56)])
	draw_colored_polygon(caret, Color(1.0, 0.84, 0.0))

	# POI markers.
	for m in _markers:
		if not (m is Dictionary):
			continue
		var target: Vector3 = m.get("world_pos", Vector3.ZERO)
		var bearing: float = bearing_to(target)
		var rel: float = relative_bearing(bearing)
		if not is_on_strip(rel):
			continue
		var x: float = marker_screen_x(rel)
		var col: Color = m.get("colour", m.get("color", Color(1, 1, 1)))
		var label: String = str(m.get("label", "?"))
		var icon: String = str(m.get("icon_char", label.substr(0, 1)))
		var dist: float = _player_pos.distance_to(target)
		# Diamond marker.
		var diamond := PackedVector2Array([
			Vector2(x, 58), Vector2(x + 8, 66),
			Vector2(x, 74), Vector2(x - 8, 66)])
		draw_colored_polygon(diamond, col)
		# Icon letter + "LABEL 123m" underneath (separate rows, no overlap
		# with the diamond above or each other).
		_draw_centred(font, icon, 104.0, 24, col, x)
		_draw_centred(font, "%s %s" % [label, _format_distance(dist)], 121.0, 16, col, x)

	# (Heading readout lives in the top-right chip drawn above.)


# ------------------------------------------------------------------ helpers

func _wrap_deg(d: float) -> float:
	var r: float = fmod(d, 360.0)
	if r < 0.0:
		r += 360.0
	return r


## 8-point compass name for a heading in degrees.
func _heading_name(deg: float) -> String:
	var names: Array[String] = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
	var idx: int = int(roundf(_wrap_deg(deg) / 45.0)) % 8
	return names[idx]


func _format_distance(d: float) -> String:
	if d >= 1000.0:
		return "%.1fkm" % (d / 1000.0)
	return "%dm" % int(roundf(d))


## Draw text centred on x, with baseline at y.
func _draw_centred(font: Font, text: String, y: float, font_size: int, col: Color, x: float) -> void:
	var tw: float = font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size).x
	draw_string(font, Vector2(x - tw * 0.5, y), text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size, col)
