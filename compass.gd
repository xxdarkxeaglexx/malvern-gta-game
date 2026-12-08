extends Control
## Top-centre compass strip (Malvern v2, Chunk 5; thin redesign Dec 8).
##
## Godot 4.3 only, gl_compatibility. No textures: everything is drawn in
## _draw() with the fallback font (ticks, heading letters, marker icons).
##
## THIN STRIP (Dec 8, Shane: "it's totally in the way of my view"):
## one row only, 600x44 (was 600x124, about a third of the old height),
## anchored to the middle of the very top of the screen (y 0..44).
## Everything sits in that one row:
##   - heading letters N NE E SE S SW W NW at 30 px (N in red), with a
##     black outline so they read over any sky or building
##   - small tick marks every 15 deg along the bottom edge
##   - a gold caret above and below the centre = the way you face
##   - POI markers as a 30 px coloured letter on a dark chip (P + F G $ C
##     and the gold M mission marker), drawn on top of the heading letters
## The old 16 px "LABEL 123m" text and the "123° NE" chip were dropped:
## they made the strip three rows tall and 16 px was too small to read.
## The coordinator may override the offsets after add_child() if a
## different width is wanted; 600 px still leaves the HUD clusters
## (top-left / top-right) clear in 1280x720 landscape and on the
## 1604x720 phone screen.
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
const STRIP_HEIGHT := 44.0
const DEFAULT_WIDTH := 600.0
const LETTER_SIZE := 30  # heading letters + marker icons (big for eyesight)
const LETTER_BASELINE := 32.0  # text baseline inside the 44 px strip
const OUTLINE_SIZE := 6  # black outline around the heading letters

var _camera_yaw := 0.0
var _player_pos := Vector3.ZERO
var _markers: Array = []


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	# Default placement: top-centre, 600x44. Coordinator may override.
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
	var h: float = size.y
	var cx: float = w * 0.5
	var heading: float = heading_degrees()

	# Background: one see-through strip, no border box.
	draw_rect(Rect2(Vector2.ZERO, size), Color(0, 0, 0, 0.35))

	# Every 15 deg, aligned to absolute headings: a heading letter on the
	# 45 deg steps (N NE E ...), a small tick on the rest.
	var start_deg: float = floor((heading - HALF_WINDOW_DEG) / 15.0) * 15.0
	var deg := start_deg
	while deg <= heading + HALF_WINDOW_DEG:
		var wrapped: float = _wrap_deg(deg)
		var rel: float = relative_bearing(wrapped)
		if absf(rel) <= HALF_WINDOW_DEG:
			var x: float = marker_screen_x(rel)
			var is_inter: bool = int(roundf(wrapped)) % 45 == 0
			if is_inter:
				var label := _heading_name(wrapped)
				var col := Color(1, 1, 1)
				if label == "N":
					col = Color(1.0, 0.3, 0.25)
				_draw_centred_outlined(font, label, LETTER_BASELINE, LETTER_SIZE, col, x)
			else:
				draw_line(Vector2(x, h - 9.0), Vector2(x, h - 2.0), Color(1, 1, 1, 0.7), 2.0)
		deg += 15.0

	# Centre carets (gold), one pointing down from the top edge and one
	# pointing up from the bottom edge, marking the way you face.
	var gold := Color(1.0, 0.84, 0.0)
	draw_colored_polygon(PackedVector2Array([
		Vector2(cx - 8, 0), Vector2(cx + 8, 0), Vector2(cx, 8)]), gold)
	draw_colored_polygon(PackedVector2Array([
		Vector2(cx - 8, h), Vector2(cx + 8, h), Vector2(cx, h - 8)]), gold)

	# POI markers: coloured letter on a dark chip with a coloured edge,
	# drawn last so it sits on top of any heading letter it crosses.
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
		var chip := Rect2(x - 16.0, 5.0, 32.0, h - 10.0)
		draw_rect(chip, Color(0, 0, 0, 0.8))
		draw_rect(chip, col, false, 2.0)
		_draw_centred(font, icon, LETTER_BASELINE, LETTER_SIZE, col, x)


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


## Draw text centred on x, with baseline at y.
func _draw_centred(font: Font, text: String, y: float, font_size: int, col: Color, x: float) -> void:
	var tw: float = font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size).x
	draw_string(font, Vector2(x - tw * 0.5, y), text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size, col)


## Same as _draw_centred, with a black outline first so the letter reads
## over bright sky or pale buildings through the see-through strip.
func _draw_centred_outlined(font: Font, text: String, y: float, font_size: int, col: Color, x: float) -> void:
	var tw: float = font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size).x
	var pos := Vector2(x - tw * 0.5, y)
	draw_string_outline(font, pos, text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size, OUTLINE_SIZE, Color(0, 0, 0, 0.9))
	draw_string(font, pos, text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size, col)
