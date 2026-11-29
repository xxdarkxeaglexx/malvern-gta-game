extends RefCounted
## Settings manager — Malvern menu + settings chunk (Godot 4.3).
##
## One place for every tunable setting. Persisted with ConfigFile to
## user://settings.cfg, so a player's choices survive closing the tab.
## Defaults = the current live values, so nothing changes for Shane
## unless he moves a slider.
##
## Keys (all under section "settings"):
##   look_sens      float 1.0   (0.25..2.0)  camera/LOOK stick speed multiplier
##   move_sens      float 1.0   (0.5..1.5)   MOVE stick response multiplier
##   dead_zone      float 0.12  (0.0..0.30)  both sticks' dead zone
##   stick_curve    float 1.5   (1.0..2.0)   ease-in curve: 1.0 = linear,
##                                            higher = gentler small moves,
##                                            full deflection still 1.0
##   invert_x       bool  false              flip camera left/right
##   invert_y       bool  false              flip camera up/down
##   recenter_speed float 1.5   (0.0..3.0)   car camera drift-back, 0 = off
##   button_size    int   1     (0..2)       0 Small, 1 Medium, 2 Large
##   music_vol      float 0.8   (0.0..1.0)   music bus volume (no music yet)
##   sfx_vol        float 0.8   (0.0..1.0)   SFX bus volume (no SFX yet)
##   radio_station  int   0     (0..2)       car radio station (radio chunk):
##                                            0 = 98.5 Rock, 1 = 103.7 Talk,
##                                            2 = 106.1 Hip-Hop
##   muted          bool  false              master mute
##   quality        int   2     (0..2)       0 Low, 1 Medium, 2 High (= live)
##   show_fps       bool  true               FPS counter on the HUD
##   show_crosshair bool  true               centre crosshair on foot

const PATH := "user://settings.cfg"

const DEFAULTS := {
	"look_sens": 1.0,
	"move_sens": 1.0,
	"dead_zone": 0.12,
	"stick_curve": 1.5,
	"invert_x": false,
	"invert_y": false,
	"recenter_speed": 1.5,
	"button_size": 1,
	"music_vol": 0.8,
	"sfx_vol": 0.8,
	"radio_station": 0,
	"muted": false,
	"quality": 2,
	"show_fps": true,
	"show_crosshair": true,
}

## Touch-button size multipliers (Medium = the live layout, unchanged).
const BUTTON_SCALES := [0.8, 1.0, 1.25]
const BUTTON_NAMES := ["Small", "Medium", "Large"]
## 3D resolution scale per quality preset (High = full res, the live look).
const QUALITY_SCALES := [0.7, 0.85, 1.0]
const QUALITY_NAMES := ["Low", "Medium", "High"]

signal changed(key: String)

var _values := {}


func _init() -> void:
	_values = DEFAULTS.duplicate()
	load_from_disk()


func get_value(key: String):
	return _values.get(key, DEFAULTS.get(key))


func set_value(key: String, value) -> void:
	if not DEFAULTS.has(key):
		push_warning("settings_manager: unknown key " + key)
		return
	_values[key] = _clamp(key, value)
	save()
	changed.emit(key)


func button_scale() -> float:
	return BUTTON_SCALES[clampi(int(_values["button_size"]), 0, 2)]


func quality_scale() -> float:
	return QUALITY_SCALES[clampi(int(_values["quality"]), 0, 2)]


func reset_to_defaults() -> void:
	_values = DEFAULTS.duplicate()
	save()
	changed.emit("")


func load_from_disk() -> bool:
	var cfg := ConfigFile.new()
	var err := cfg.load(PATH)
	if err != OK:
		return false
	for key in DEFAULTS.keys():
		if cfg.has_section_key("settings", key):
			_values[key] = _clamp(key, cfg.get_value("settings", key))
	return true


func save() -> void:
	var cfg := ConfigFile.new()
	for key in _values.keys():
		cfg.set_value("settings", key, _values[key])
	cfg.save(PATH)


func _clamp(key: String, value):
	match key:
		"look_sens":
			return clampf(float(value), 0.25, 2.0)
		"move_sens":
			return clampf(float(value), 0.5, 1.5)
		"dead_zone":
			return clampf(float(value), 0.0, 0.30)
		"stick_curve":
			return clampf(float(value), 1.0, 2.0)
		"recenter_speed":
			return clampf(float(value), 0.0, 3.0)
		"button_size", "quality", "radio_station":
			return clampi(int(value), 0, 2)
		"music_vol", "sfx_vol":
			return clampf(float(value), 0.0, 1.0)
		"invert_x", "invert_y", "muted", "show_fps", "show_crosshair":
			return bool(value)
	return value
