extends CanvasLayer
## Rockstar-style colour grade for Hot Railed!!! (graphics option B1).
##
## One full-screen ColorRect with a canvas shader that re-colours the 3D
## picture the way GTA's look does it:
##   - warm golden highlights, cool teal shadows (split tone)
##   - a soft S-curve for more contrast
##   - a little more colour (saturation)
##   - darker screen edges (vignette)
## At night the shadows go bluer and the edges darker, so the neon and
## the amber street lamps pop.
##
## It sits on layer -1: under the HUD (layer 1), the touch buttons and the
## menu (layer 20), so text and buttons keep their exact colours and stay
## easy to read. It never takes input (MOUSE_FILTER_IGNORE).
## Cost: 1 draw call + 1 screen copy. No lights, no shadows, no textures.
## Quality Low turns it off (0 cost). Godot 4.3, gl_compatibility.

const GRADE_LAYER := -1

# Day look. Shane can ask for any of these to be stronger or weaker.
const CONTRAST := 0.38  # 0 = none, 1 = full S-curve
const SATURATION := 1.18  # 1.0 = unchanged
const WARM_HIGHLIGHT := Color(1.10, 1.01, 0.84)  # multiplied into bright parts
const COOL_SHADOW := Color(0.90, 0.99, 1.06)  # multiplied into dark parts
const VIGNETTE := 0.30  # how dark the corners get (0..1)
const EXPOSURE := 1.0  # overall brightness multiplier

# Night look (blended in by darkness 0..1 from the day/night cycle).
# Nights are already dark, so the grade does NOT crush them further:
# less contrast, a lighter vignette and a small brightness lift keep
# the player and the road readable (Shane's eyesight comes first).
const NIGHT_CONTRAST := 0.10
const NIGHT_COOL_SHADOW := Color(0.84, 0.95, 1.12)
const NIGHT_VIGNETTE := 0.22
const NIGHT_EXPOSURE := 1.15

const GRADE_SHADER := """
shader_type canvas_item;
render_mode unshaded;

uniform sampler2D screen_tex : hint_screen_texture, filter_linear;
uniform float contrast = 0.38;
uniform float saturation = 1.18;
uniform vec3 warm_highlight = vec3(1.10, 1.01, 0.84);
uniform vec3 cool_shadow = vec3(0.90, 0.99, 1.06);
uniform float vignette = 0.30;
uniform float exposure = 1.0;

void fragment() {
	vec3 c = clamp(texture(screen_tex, SCREEN_UV).rgb * exposure, 0.0, 1.0);
	// Soft S-curve: blacks a touch deeper, whites a touch brighter.
	vec3 s = c * c * (3.0 - 2.0 * c);
	c = mix(c, s, contrast);
	// Split tone: cool in the shadows, warm gold in the highlights.
	float l = dot(c, vec3(0.299, 0.587, 0.114));
	vec3 tint = mix(cool_shadow, warm_highlight, smoothstep(0.12, 0.78, l));
	c *= tint;
	// A little more colour.
	l = dot(c, vec3(0.299, 0.587, 0.114));
	c = mix(vec3(l), c, saturation);
	// Vignette: darker towards the edges, strongest in the corners.
	vec2 d = (SCREEN_UV - vec2(0.5)) * 2.0;
	float v = smoothstep(0.55, 1.45, length(d));
	c *= 1.0 - vignette * v;
	COLOR = vec4(clamp(c, 0.0, 1.0), 1.0);
}
"""

var _rect: ColorRect = null
var _mat: ShaderMaterial = null
var _darkness := -1.0
var _enabled := true


func _ready() -> void:
	layer = GRADE_LAYER
	var shader := Shader.new()
	shader.code = GRADE_SHADER
	_mat = ShaderMaterial.new()
	_mat.shader = shader
	_rect = ColorRect.new()
	_rect.name = "GradeRect"
	_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_rect.color = Color(1, 1, 1, 1)
	_rect.material = _mat
	add_child(_rect)
	# Size from the viewport: anchors set in _ready do not size a
	# CanvasLayer child (same reason as crosshair.gd).
	get_viewport().size_changed.connect(_fit_to_screen)
	_fit_to_screen()
	_mat.set_shader_parameter("saturation", SATURATION)
	_mat.set_shader_parameter("warm_highlight", _rgb(WARM_HIGHLIGHT))
	set_darkness(0.0)
	print("ColorGrade: layer=%d contrast=%.2f saturation=%.2f vignette=%.2f (1 draw + 1 screen copy)" % [
		GRADE_LAYER, CONTRAST, SATURATION, VIGNETTE])


## Fed every frame by main.gd from the day/night cycle (0 = noon, 1 = night).
func set_darkness(d: float) -> void:
	var dd: float = clampf(d, 0.0, 1.0)
	if _mat == null or absf(dd - _darkness) < 0.01:
		return
	_darkness = dd
	var shadow: Color = COOL_SHADOW.lerp(NIGHT_COOL_SHADOW, dd)
	_mat.set_shader_parameter("cool_shadow", _rgb(shadow))
	_mat.set_shader_parameter("vignette", lerpf(VIGNETTE, NIGHT_VIGNETTE, dd))
	_mat.set_shader_parameter("contrast", lerpf(CONTRAST, NIGHT_CONTRAST, dd))
	_mat.set_shader_parameter("exposure", lerpf(EXPOSURE, NIGHT_EXPOSURE, dd))


## Quality Low = off (no draw, no screen copy). Medium and High = on.
func set_enabled(on: bool) -> void:
	_enabled = on
	visible = on


func is_enabled() -> bool:
	return _enabled


func _fit_to_screen() -> void:
	if _rect == null:
		return
	var size: Vector2 = get_viewport().get_visible_rect().size
	_rect.position = Vector2.ZERO
	_rect.size = size


func _rgb(c: Color) -> Vector3:
	return Vector3(c.r, c.g, c.b)
