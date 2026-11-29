extends Control
## Centre-screen crosshair (Godot 4.3). Drawn, no textures: a white dot +
## four ticks over a black underlay so it reads on any background.
## Main toggles `visible`: on foot + armed only (drive-by aiming is a
## later chunk). Never takes input (MOUSE_FILTER_IGNORE) and adds no 3D
## draw calls — it is a canvas item.

const ARM := 14.0   # tick length, px
const GAP := 6.0    # gap between centre dot and each tick, px
const DOT_R := 3.0


func _ready() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	# Centre from the viewport, not from this control's own size: anchors
	# set in _ready do not size a CanvasLayer child (verified: the root
	# stayed (0,0)), which would pin the crosshair to the top-left corner.
	get_viewport().size_changed.connect(queue_redraw)
	queue_redraw()


func _draw() -> void:
	var c := get_viewport_rect().size * 0.5
	# Black underlay first, then the white core: dot + 4 ticks.
	draw_circle(c, DOT_R + 1.5, Color(0, 0, 0, 0.8))
	draw_line(c + Vector2(0, -GAP - ARM), c + Vector2(0, -GAP), Color(0, 0, 0, 0.8), 3.0)
	draw_line(c + Vector2(0, GAP), c + Vector2(0, GAP + ARM), Color(0, 0, 0, 0.8), 3.0)
	draw_line(c + Vector2(-GAP - ARM, 0), c + Vector2(-GAP, 0), Color(0, 0, 0, 0.8), 3.0)
	draw_line(c + Vector2(GAP, 0), c + Vector2(GAP + ARM, 0), Color(0, 0, 0, 0.8), 3.0)
	draw_circle(c, DOT_R, Color(1, 1, 1, 0.95))
	draw_line(c + Vector2(0, -GAP - ARM), c + Vector2(0, -GAP), Color(1, 1, 1, 0.95), 1.5)
	draw_line(c + Vector2(0, GAP), c + Vector2(0, GAP + ARM), Color(1, 1, 1, 0.95), 1.5)
	draw_line(c + Vector2(-GAP - ARM, 0), c + Vector2(-GAP, 0), Color(1, 1, 1, 0.95), 1.5)
	draw_line(c + Vector2(GAP, 0), c + Vector2(GAP + ARM, 0), Color(1, 1, 1, 0.95), 1.5)
