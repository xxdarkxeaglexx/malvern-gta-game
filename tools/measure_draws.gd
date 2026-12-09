extends SceneTree
## Draw-call meter (measurement branch only, never merged).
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
	# [tag, x, z, yaw, hour]
	_shots = [
		["main_st_day", -2.0, 5.0, PI, 12.0],
		["main_st_night", -2.0, 5.0, PI, 0.0],
		["spawn_up_main_day", -3.5, 2.4, 0.61, 12.0],
		["page_ave_east_day", -34.8, -42.3, -PI * 0.5, 12.0],
		["library_day", -12.9, -234.6, -1.05, 10.0],
		["museum_day", 10.8, -283.4, -2.31, 10.0],
	]
	# Cross-town views: from the highest ground within 1.5 km, facing
	# downtown; and from downtown out to the four compass points.
	var best := Vector2.ZERO
	var best_h := -1.0
	for ix in range(-30, 31):
		for iz in range(-30, 31):
			var p := Vector2(ix * 50.0, iz * 50.0)
			if p.length() > 1500.0:
				continue
			var h: float = _main.sample_height(p.x, p.y)
			if h > best_h:
				best_h = h
				best = p
	var to_town := -best
	var hill_yaw := atan2(-to_town.x, -to_town.y)
	_shots.append(["hill_over_town_day", best.x, best.y, hill_yaw, 12.0])
	_shots.append(["downtown_north_day", 0.0, 0.0, 0.0, 12.0])
	_shots.append(["downtown_east_day", 0.0, 0.0, -PI * 0.5, 12.0])
	_shots.append(["downtown_south_day", 0.0, 0.0, PI, 12.0])
	_shots.append(["downtown_west_day", 0.0, 0.0, PI * 0.5, 12.0])
	# Neon chunk: 15 m in front of three fake-name signs, facing them.
	for sg in [["walts", -102.2, -33.5, 0.625], ["mcdowells", 215.3, -114.0, -1.562], ["hellfire", 298.8, 366.6, 2.098]]:
		var syaw: float = sg[3]
		var px: float = float(sg[1]) + sin(syaw) * 15.0
		var pz: float = float(sg[2]) + cos(syaw) * 15.0
		_shots.append([str(sg[0]) + "_night", px, pz, syaw, 0.0])
		_shots.append([str(sg[0]) + "_day", px, pz, syaw, 12.0])
	_shots.append(["hill_over_town_dusk", best.x, best.y, hill_yaw, 18.5])
	_shots.append(["hill_over_town_night", best.x, best.y, hill_yaw, 0.0])
	print("DRAWS hill vantage at (%.0f, %.0f) h=%.1f m" % [best.x, best.y, best_h])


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
