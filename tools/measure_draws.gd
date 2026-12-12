extends SceneTree
## Draw-call meter + road pictures (measurement branch only, never merged).
## Boots main.tscn with the --artpass probe flag (so it skips the menu),
## stops the art-pass sequence, then puts the player at fixed vantages
## through main._artpass_setup_shot() and prints the rendered draw calls
## and primitives of one frame at each. Run with a real display (xvfb)
## and the gl_compatibility renderer, the same way for every build.

const SETTLE_FRAMES := 45

var _main: Node3D
var _frame := 0
var _stage := -1
var _shots: Array = []


func _initialize() -> void:
	_main = (load("res://main.tscn") as PackedScene).instantiate()
	root.add_child(_main)


func _build_shots() -> void:
	# [tag, x, z, yaw, hour]  Asphalt chunk: road views.
	_shots = [
		["main_st_day", -2.0, 5.0, PI, 12.0],
		["spawn_up_main_day", -3.5, 2.4, 0.61, 12.0],
		["page_ave_east_day", -34.8, -42.3, -PI * 0.5, 12.0],
		["library_day", -12.9, -234.6, -1.05, 10.0],
		["wide_road_day", -113.1, 14.3, -0.947, 12.0],
		["wide_road_evening", -113.1, 14.3, -0.947, 17.6],
		["wide_road_night", -113.1, 14.3, -0.947, 0.0],
		["country_road_day", -613.2, 239.4, -0.958, 12.0],
		["country_road_morning", -613.2, 239.4, -0.958 + PI, 8.0],
		["main_st_night", -2.0, 5.0, PI, 0.0],
	]


func _process(_delta: float) -> bool:
	_frame += 1
	if _stage == -1:
		if _frame >= 120:
			_main.set("artpass", false)
			_build_shots()
			_stage = 0
			_frame = 0
			_setup()
		return false
	if _stage >= _shots.size():
		return true
	if _frame >= SETTLE_FRAMES:
		var s: Array = _shots[_stage]
		var draws := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
		var prims := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME)
		var cam := root.get_viewport().get_camera_3d()
		print("DRAWS %s draws=%d prims=%d far=%.0f fog=%.4f" % [
			s[0], draws, prims, cam.far if cam != null else -1.0,
			_main.get("_env").fog_density])
		var shot_dir := OS.get_environment("SHOT_DIR")
		if shot_dir != "":
			var img := root.get_viewport().get_texture().get_image()
			img.save_png("%s/%s.png" % [shot_dir, s[0]])
		_stage += 1
		_frame = 0
		if _stage >= _shots.size():
			print("DRAWS DONE")
			return true
		_setup()
	return false


func _setup() -> void:
	var s: Array = _shots[_stage]
	_main.call("_artpass_setup_shot", Vector2(s[1], s[2]), float(s[3]), float(s[4]))
