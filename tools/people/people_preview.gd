extends SceneTree
## Test-picture tool for the PS2-style people (not used by the game).
## Run: godot --path . --rendering-driver opengl3 -s res://tools/people/people_preview.gd -- <out_dir> [mode]
## mode: "one" (one test person, front + side + face), "line" (every outfit).

const Rig = preload("res://character_rig.gd")
const PersonModel = preload("res://person_model.gd")

var _out := "/tmp"
var _mode := "one"
var _frames := 0
var _shots: Array = []
var _cam: Camera3D
var _people: Array = []


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() > 0:
		_out = args[0]
	if args.size() > 1:
		_mode = args[1]
	root.size = Vector2i(1604, 720)
	var world := Node3D.new()
	root.add_child(world)
	var env := WorldEnvironment.new()
	var e := Environment.new()
	e.background_mode = Environment.BG_COLOR
	e.background_color = Color("#8db3d9")
	e.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	e.ambient_light_color = Color("#c9c4b8")
	e.ambient_light_energy = 0.55
	e.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	env.environment = e
	world.add_child(env)
	var sun := DirectionalLight3D.new()
	sun.rotation = Vector3(deg_to_rad(-50), deg_to_rad(30), 0)
	sun.light_energy = 1.1
	sun.shadow_enabled = false
	world.add_child(sun)
	var ground := MeshInstance3D.new()
	var pm := PlaneMesh.new()
	pm.size = Vector2(60, 60)
	var gm := StandardMaterial3D.new()
	gm.albedo_color = Color("#7d8a6a")
	pm.material = gm
	ground.mesh = pm
	world.add_child(ground)
	_cam = Camera3D.new()
	_cam.fov = 40
	world.add_child(_cam)
	var outfits: Array = []
	if _mode == "one":
		outfits = ["townie_tee"]
	elif _mode == "cops":
		outfits = ["hero", "patrol", "deputy"]
	else:
		outfits = ["hero", "townie_tee", "flannel", "hivis", "polo", "old_timer",
			"woman_casual", "woman_cardigan", "woman_red", "patrol", "deputy"]
	var n := outfits.size()
	for i in n:
		var m := PersonModel.new()
		world.add_child(m)
		m.set_outfit(outfits[i])
		var rig := Rig.new()
		rig.height = 1.8
		rig.phase = 0.6 + float(i) * 1.3
		rig.stride = 0.0 if _mode == "one" else (0.0 if i % 3 == 0 else 0.8)
		var x := (float(i) - float(n - 1) * 0.5) * 1.05
		var base := Transform3D(Basis(Vector3.UP, 0.0), Vector3(x, 0, 0))
		var armed: bool = (outfits[i] == "hero" and _mode == "cops") or (outfits[i] == "patrol" and _mode == "cops")
		rig.pose_model(m, base, armed, 0.0, outfits[i] != "hero")
		_people.append(m)
	if _mode == "one":
		_shots = [
			[Vector3(0, 1.05, -3.6), Vector3(0, 0.95, 0), "1_test_person_front.png"],
			[Vector3(2.6, 1.15, -2.4), Vector3(0, 0.95, 0), "2_test_person_side.png"],
			[Vector3(0, 1.62, -0.75), Vector3(0, 1.58, 0), "3_test_person_face.png"],
			[Vector3(0.0, 0.5, -1.6), Vector3(0, 0.25, 0), "4_test_person_shoes.png"],
		]
	elif _mode == "cops":
		_shots = [[Vector3(0, 1.3, -4.6), Vector3(0, 0.95, 0), "5_player_and_cops.png"]]
	else:
		_shots = [[Vector3(0, 1.6, -9.5), Vector3(0, 0.9, 0), "6_every_outfit.png"]]


func _process(_delta: float) -> bool:
	_frames += 1
	if _frames < 4:
		return false
	if _shots.is_empty():
		return true
	if _frames % 3 == 1:
		var s: Array = _shots[0]
		_cam.position = s[0]
		_cam.look_at(s[1], Vector3.UP)
	elif _frames % 3 == 0:
		var s: Array = _shots.pop_front()
		var img := root.get_texture().get_image()
		img.save_png(_out.path_join(s[2]))
		print("saved ", s[2])
	return false
