extends Node
## pickups.gd — Chunk 3 (Malvern crime-game v2)
##
## Pickup definitions + spawner. Two kinds:
##   - gun:  grey low-poly pistol shape; gives the gun (see weapons.gd
##     give_gun: reserve 48 start, mag filled) + 24 bonus reserve ammo.
##     One-time only, never respawns. If the player already has the gun,
##     a gun pickup just grants +24 reserve ammo and is consumed.
##   - cash: green low-poly box; $25–$100 each, respawns 60 s after
##     collection so downtown stays worth revisiting.
##
## Each pickup is a spinning, gently bobbing low-poly box + an Area3D
## (SphereShape3D r = 2 m, layer 0 / mask 0 — a tag/marker only, it never
## collides with anything). Collection is a plain distance check
## (< PICKUP_RADIUS of the player) in _process(), so it works with no
## physics-layer setup and no audio assets (collection is silent).
##
## Heights: spawn_pickups() takes main.gd's sample_height as a Callable
## and places every pickup at terrain height + PICKUP_HOVER. The layout
## table below lists x/z only; y is always sampled at runtime (the
## "terrain_y" column in SYSTEMS_README.md is an offline estimate from
## the 16-bit PNG and may differ ~0.3 m from the in-game 8-bit sample).

const CASH_RESPAWN_SECONDS := 60.0
const PICKUP_RADIUS := 2.0  # metres from the player to collect
const PICKUP_HOVER := 0.9  # metres above sampled terrain
const GUN_AMMO_BONUS := 24
const SPIN_SPEED := 1.5  # rad/s
const BOB_AMPLITUDE := 0.1  # metres
const FREEZE_DIST_SQ := 80.0 * 80.0  # beyond this, skip spin/bob/distance

## Layout: local coords, origin UTM E 517288.1 / N 3802311.35, x = E-origin,
## z = -(N-origin). Spawn is (-3.5, 2.4) on South Main St; every entry is
## within ~150 m of spawn (downtown Malvern). Amount is $ for cash.
const LAYOUT: Array = [
	{"kind": "gun", "x": 8.0, "z": -18.0, "amount": 0},
	{"kind": "gun", "x": -40.0, "z": 120.0, "amount": 0},
	{"kind": "cash", "x": 15.0, "z": -40.0, "amount": 50},
	{"kind": "cash", "x": -25.0, "z": -60.0, "amount": 75},
	{"kind": "cash", "x": 30.0, "z": 25.0, "amount": 25},
	{"kind": "cash", "x": -60.0, "z": 40.0, "amount": 40},
	{"kind": "cash", "x": 60.0, "z": -90.0, "amount": 100},
	{"kind": "cash", "x": -90.0, "z": -20.0, "amount": 30},
	{"kind": "cash", "x": 100.0, "z": 60.0, "amount": 65},
	{"kind": "cash", "x": -120.0, "z": 90.0, "amount": 85},
	{"kind": "cash", "x": 45.0, "z": 130.0, "amount": 45},
	{"kind": "cash", "x": -15.0, "z": -120.0, "amount": 60},
]

var game_state: Node = null  # set via setup(); receives add_money()
var weapons: Node = null  # set via setup(); receives give_gun()/give_ammo()
var player: Node3D = null  # set via set_player(); distance-checked each frame

var _pickups: Array = []  # Array of {node, kind, amount, base_y, active, respawn_timer}
var _spin: float = 0.0


func setup(gs: Node, wpn: Node) -> void:
	game_state = gs
	weapons = wpn


func set_player(p: Node3D) -> void:
	player = p


## Builds all LAYOUT pickups under `parent` (normally Main), sampling the
## terrain height with `sample_height` (a Callable(x, z) -> float, i.e.
## main.gd's sample_height). Safe to call once at startup.
func spawn_pickups(parent: Node3D, sample_height: Callable) -> void:
	for entry in LAYOUT:
		var kind: String = entry["kind"]
		var x: float = entry["x"]
		var z: float = entry["z"]
		var ground_y: float = sample_height.call(x, z)
		var root := Node3D.new()
		root.name = "Pickup_%s_%d_%d" % [kind, int(x), int(z)]
		root.position = Vector3(x, ground_y + PICKUP_HOVER, z)
		parent.add_child(root)

		var visual := MeshInstance3D.new()
		visual.name = "Visual"
		if kind == "cash":
			var box := BoxMesh.new()
			box.size = Vector3(0.5, 0.15, 0.35)
			visual.mesh = box
			var mat := StandardMaterial3D.new()
			mat.albedo_color = Color(0.1, 0.7, 0.25)  # cash green
			mat.roughness = 0.6
			visual.material_override = mat
		else:  # gun: the SAME pistol as the hero's hand (slide + grip,
			# same proportions and gunmetal colours as character_rig
			# draw_pose) — not a floating grey box.
			var slide := BoxMesh.new()
			slide.size = Vector3(0.16, 0.13, 0.40)
			visual.mesh = slide
			var mat := StandardMaterial3D.new()
			mat.albedo_color = Color("#8a919a")  # gunmetal, hero slide
			mat.roughness = 0.5
			mat.metallic = 0.4
			visual.material_override = mat
			var grip := MeshInstance3D.new()
			grip.name = "Grip"
			var gmesh := BoxMesh.new()
			gmesh.size = Vector3(0.10, 0.18, 0.11)
			grip.mesh = gmesh
			var gmat := StandardMaterial3D.new()
			gmat.albedo_color = Color("#a08050")  # gunmetal, hero grip
			gmat.roughness = 0.5
			gmat.metallic = 0.4
			grip.material_override = gmat
			grip.position = Vector3(0, -0.10, 0.12)
			root.add_child(grip)
		root.add_child(visual)

		var area := Area3D.new()
		area.name = "PickupArea"
		area.collision_layer = 0
		area.collision_mask = 0
		area.monitoring = false
		area.monitorable = true
		var shape := CollisionShape3D.new()
		var sphere := SphereShape3D.new()
		sphere.radius = PICKUP_RADIUS
		shape.shape = sphere
		area.add_child(shape)
		root.add_child(area)

		_pickups.append({
			"node": root,
			"kind": kind,
			"amount": int(entry["amount"]),
			"base_y": ground_y + PICKUP_HOVER,
			"active": true,
			"respawn_timer": 0.0,
		})


func _process(delta: float) -> void:
	_spin += delta
	for p in _pickups:
		var node: Node3D = p["node"]
		if not is_instance_valid(node):
			continue
		if bool(p["active"]):
			# Freeze off-screen pickups: no spin, no bob, no distance
			# check beyond 80 m (the respawn timer still ticks below).
			if player != null and node.global_position.distance_squared_to(player.global_position) > FREEZE_DIST_SQ:
				continue
			node.rotate_y(SPIN_SPEED * delta)
			node.position.y = float(p["base_y"]) + sin(_spin * 2.0) * BOB_AMPLITUDE
			if player != null and node.global_position.distance_to(player.global_position) < PICKUP_RADIUS:
				_collect(p)
		elif String(p["kind"]) == "cash":
			p["respawn_timer"] = float(p["respawn_timer"]) - delta
			if float(p["respawn_timer"]) <= 0.0:
				p["active"] = true
				node.visible = true


func _collect(p: Dictionary) -> void:
	var kind: String = p["kind"]
	if kind == "cash":
		if game_state != null:
			game_state.add_money(int(p["amount"]))
		print("PICKUP cash $%d at %s" % [int(p["amount"]), str((p["node"] as Node3D).position)])
		p["active"] = false
		p["respawn_timer"] = CASH_RESPAWN_SECONDS
		(p["node"] as Node3D).visible = false
	else:  # gun: one-time, never respawns. Hidden, NOT freed: the entry
		# stays in _pickups and _process touches p["node"] every frame,
		# so queue_free() here would spam freed-instance errors.
		if weapons != null:
			if not bool(weapons.get("has_gun")):
				weapons.call("give_gun")
			weapons.call("give_ammo", GUN_AMMO_BONUS)
		print("PICKUP gun at %s" % str((p["node"] as Node3D).position))
		p["active"] = false
		(p["node"] as Node3D).visible = false


## Helpers for HUD / tests.
func active_count() -> int:
	var n := 0
	for p in _pickups:
		if bool(p["active"]):
			n += 1
	return n


func total_count() -> int:
	return _pickups.size()


func cash_on_ground() -> int:
	var n := 0
	for p in _pickups:
		if bool(p["active"]) and String(p["kind"]) == "cash":
			n += 1
	return n
