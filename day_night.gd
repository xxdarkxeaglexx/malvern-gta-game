extends Node
## DayNightCycle — drives the sun/moon DirectionalLight3D, the procedural
## sky and the ambient light for the Malvern crime game. Godot 4.3,
## gl_compatibility, shadowless (no real-time shadow maps on the phone).
## Full cycle = CYCLE_MINUTES (tunable, 40 min for playtesting).
## Sunrise 06:00, sunset 18:00. The same light is the sun by day and the
## moon by night (dim blue, low) so unlit streets get dark but stay faintly
## readable. `darkness` 0 = full day, 1 = full night; streetlights, car
## headlights and window glow read it.

const CYCLE_MINUTES := 40.0
const SUNRISE_H := 6.0
const SUNSET_H := 18.0
const MAX_SUN_ELEV_DEG := 65.0
const MOON_ELEV_DEG := 38.0
const MOON_ENERGY := 0.26
# Haze chunk (graphics plan change 2): dusty-tan summer haze by day,
# Shane's pick. Fades out with `darkness`, so nights keep their colours.
const HAZE_COLOR := Color(0.78, 0.70, 0.56)
const HAZE_FOG_MIX := 0.6  # how far the day fog colour moves to the haze
const HAZE_SKY_MIX := 0.5  # how far the sky horizon moves to the haze

var time_hours := 10.0  # start: mid-morning, daylight for the first look
var paused := false
var darkness := 0.0  # 0 = day, 1 = night

var _env: Environment
var _sun: DirectionalLight3D
var _sky: ProceduralSkyMaterial

# Keyframes: [hour, sky_top, horizon, ground, sun_color, sun_energy,
#             ambient_color, ambient_energy]
const KEYS := [
	[0.0,  Color(0.012, 0.018, 0.045), Color(0.050, 0.055, 0.085), Color(0.015, 0.015, 0.025), Color(0.55, 0.65, 0.90), 0.22, Color(0.17, 0.19, 0.27), 0.48],
	[5.0,  Color(0.030, 0.040, 0.090), Color(0.070, 0.060, 0.120), Color(0.020, 0.020, 0.030), Color(0.55, 0.65, 0.90), 0.22, Color(0.17, 0.19, 0.27), 0.48],
	[6.5,  Color(0.220, 0.280, 0.480), Color(0.850, 0.450, 0.220), Color(0.100, 0.080, 0.070), Color(1.00, 0.60, 0.35), 0.45, Color(0.42, 0.33, 0.30), 0.48],
	[9.0,  Color(0.240, 0.470, 0.880), Color(0.660, 0.740, 0.860), Color(0.300, 0.320, 0.280), Color(1.00, 0.95, 0.85), 1.05, Color(0.75, 0.78, 0.82), 0.70],
	[12.0, Color(0.210, 0.450, 0.880), Color(0.680, 0.780, 0.900), Color(0.320, 0.340, 0.300), Color(1.00, 0.98, 0.92), 1.15, Color(0.78, 0.80, 0.85), 0.72],
	[16.0, Color(0.240, 0.460, 0.860), Color(0.650, 0.720, 0.850), Color(0.320, 0.320, 0.280), Color(1.00, 0.92, 0.78), 1.05, Color(0.74, 0.76, 0.80), 0.70],
	[18.0, Color(0.180, 0.200, 0.420), Color(0.950, 0.450, 0.180), Color(0.140, 0.100, 0.080), Color(1.00, 0.55, 0.30), 0.45, Color(0.40, 0.32, 0.30), 0.48],
	[19.5, Color(0.040, 0.050, 0.140), Color(0.130, 0.100, 0.150), Color(0.030, 0.030, 0.040), Color(0.55, 0.65, 0.90), 0.22, Color(0.20, 0.20, 0.26), 0.48],
	[21.0, Color(0.012, 0.018, 0.045), Color(0.050, 0.055, 0.085), Color(0.015, 0.015, 0.025), Color(0.55, 0.65, 0.90), 0.22, Color(0.17, 0.19, 0.27), 0.48],
	[24.0, Color(0.012, 0.018, 0.045), Color(0.050, 0.055, 0.085), Color(0.015, 0.015, 0.025), Color(0.55, 0.65, 0.90), 0.22, Color(0.17, 0.19, 0.27), 0.48],
]


func setup(env: Environment, sun: DirectionalLight3D, sky: ProceduralSkyMaterial) -> void:
	_env = env
	_sun = sun
	_sky = sky
	_apply(time_hours)


func set_time_of_day(hours: float) -> void:
	time_hours = fposmod(hours, 24.0)
	_apply(time_hours)


func set_paused(p: bool) -> void:
	paused = p


func is_night() -> bool:
	return darkness > 0.55


func time_string() -> String:
	var h := int(time_hours)
	var m := int((time_hours - h) * 60.0)
	return "%02d:%02d" % [h, m]


func _process(delta: float) -> void:
	if paused:
		return
	time_hours = fposmod(time_hours + delta * 24.0 / (CYCLE_MINUTES * 60.0), 24.0)
	_apply(time_hours)


func _sun_elevation_deg(t: float) -> float:
	## Signed sun elevation: >0 day, <0 night (mirrored for the moon).
	if t >= SUNRISE_H and t <= SUNSET_H:
		var f := (t - SUNRISE_H) / (SUNSET_H - SUNRISE_H)
		return sin(f * PI) * MAX_SUN_ELEV_DEG
	# Night: mirror the day curve so the moon rises/sets opposite the sun.
	var night_t := fposmod(t - SUNSET_H, 24.0)  # 0..12 after sunset
	var f := night_t / 12.0
	return -sin(f * PI) * MAX_SUN_ELEV_DEG


func _sun_azimuth_yaw_deg(t: float) -> float:
	## Yaw of the light: +90 sunrise (sun east, light travels west),
	## 180 noon (sun south), 270/-90 sunset (sun west). At night the moon
	## follows the same arc, offset half a cycle.
	if t >= SUNRISE_H and t <= SUNSET_H:
		var f := (t - SUNRISE_H) / (SUNSET_H - SUNRISE_H)
		return lerpf(90.0, 270.0, f)
	var night_t := fposmod(t - SUNSET_H, 24.0)
	var f := night_t / 12.0
	return lerpf(270.0, 450.0, f)


func _sample_keys(t: float) -> Array:
	var prev: Array = KEYS[0]
	var next: Array = KEYS[KEYS.size() - 1]
	for k in KEYS:
		if float(k[0]) <= t:
			prev = k
		if float(k[0]) >= t:
			next = k
			break
	var span: float = float(next[0]) - float(prev[0])
	var f := 0.0
	if span > 0.001:
		f = clampf((t - float(prev[0])) / span, 0.0, 1.0)
	# Smooth the blend so dawn/dusk don't snap.
	f = f * f * (3.0 - 2.0 * f)
	return [prev, next, f]


func _lerp_key(prev: Array, next: Array, f: float, idx: int) -> Variant:
	var a: Variant = prev[idx]
	var b: Variant = next[idx]
	if a is Color:
		return (a as Color).lerp(b as Color, f)
	return lerpf(float(a), float(b), f)


func _apply(t: float) -> void:
	if _env == null or _sun == null:
		return
	var sample := _sample_keys(t)
	var prev: Array = sample[0]
	var next: Array = sample[1]
	var f: float = sample[2]
	var sky_top: Color = _lerp_key(prev, next, f, 1)
	var horizon: Color = _lerp_key(prev, next, f, 2)
	var ground: Color = _lerp_key(prev, next, f, 3)
	var sun_col: Color = _lerp_key(prev, next, f, 4)
	var sun_energy: float = _lerp_key(prev, next, f, 5)
	var amb_col: Color = _lerp_key(prev, next, f, 6)
	var amb_energy: float = _lerp_key(prev, next, f, 7)

	var elev := _sun_elevation_deg(t)
	var yaw := _sun_azimuth_yaw_deg(t)
	if elev >= 0.0:
		_sun.rotation_degrees = Vector3(-elev, yaw, 0)
		_sun.light_color = sun_col
		_sun.light_energy = sun_energy
	else:
		# Moon: same light, dim blue, low in the sky.
		var moon_elev := clampf(-elev * 0.6, 5.0, MOON_ELEV_DEG)
		_sun.rotation_degrees = Vector3(-moon_elev, yaw, 0)
		_sun.light_color = Color(0.55, 0.65, 0.90)
		_sun.light_energy = MOON_ENERGY

	# Darkness: 0 while the sun is 25+ deg up, 1 once it is set.
	darkness = clampf(1.0 - elev / 25.0, 0.0, 1.0)

	# Haze chunk: the horizon and the fog share the same dusty tan by day,
	# so the fog edge at the 450 m far plane blends into the sky.
	var day := 1.0 - darkness
	var hazy_horizon := horizon.lerp(HAZE_COLOR, HAZE_SKY_MIX * day)
	if _sky != null:
		_sky.sky_top_color = sky_top
		_sky.sky_horizon_color = hazy_horizon
		_sky.ground_bottom_color = ground
		_sky.ground_horizon_color = hazy_horizon.lerp(ground, 0.5)
		_sky.sun_angle_max = 30.0
		_sky.sun_curve = 0.08
	_env.ambient_light_color = amb_col
	_env.ambient_light_energy = amb_energy
	# Distance fog follows the sky: thin haze by day, thicker murk at
	# night. Sky itself is NOT fogged (fog_sky_affect = 0 in main.gd),
	# so the procedural sky keeps its gradient.
	if _env.fog_enabled:
		_env.fog_light_color = horizon.lerp(ground, 0.35).lerp(HAZE_COLOR, HAZE_FOG_MIX * day)
		# View-distance chunk: was 0.0012 -> 0.0020 -> 0.0040/0.0045 (700 m).
		# Haze chunk: the chase cameras now stop at 450 m; this fog
		# (~94% day, ~96% night at 450 m) hides that edge.
		_env.fog_density = lerpf(0.0062, 0.0070, darkness)
