extends Node3D
## KayKit street props for the Malvern crime game (graphics chunk 2).
## Merges KayKit prop models (shared citybits atlas, 1 material, 1 draw)
## into one ArrayMesh. Replaces the procedural street furniture from
## streetscape._street_props at the same Main/Page spots, adds dumpsters
## in the alleys, 4 decorative streetlights on the downtown sidewalks,
## traffic lights A/B/C at three real intersections, and the watertower
## as a skyline landmark on the hill east of downtown.
## All positions were checked against the OSM footprints + road ribbons
## (not inside a building, not on a vehicle road). Arm yaws point the
## streetlight / traffic-light arm over the road (the KayKit arm runs
## along local -X from the pole).
## Godot 4.3, gl_compatibility, no new lights (all props are unlit meshes).

const ATLAS_PATH := "res://assets/kaykit/citybits_texture.png"

# [model, x, z, yaw, scale]
# Street furniture at Main/Page (replaces streetscape._street_props).
const STREET_PROPS := [
	["firehydrant", -27.5, -37.5, 0.0, 4.0],
	["dumpster", -40.5, -44.5, 0.6, 2.0],   # bin (dumpster at bin size)
	["dumpster", -31.0, -35.0, -0.9, 2.0],  # bin
	["trash_A", -40.0, -44.0, 0.6, 4.0],    # litter by the bin
	["trash_B", -31.5, -35.5, -0.9, 4.0],   # litter by the bin
	["bench", -18.0, 1.5, 2.25, 5.0],
	["box_A", -26.3, -40.2, 1.63, 4.0],     # newspaper box (blue)
	["box_B", -25.7, -39.8, 1.63, 4.0],     # newspaper box (red)
]
# Dumpsters in the alleys behind the downtown storefronts.
const DUMPSTERS := [
	["dumpster", -60.0, -45.0, 0.5, 4.0],
	["dumpster", -25.0, -70.0, -0.8, 4.0],
]
# Decorative streetlights on the downtown sidewalks (no light — the
# art-pass cobra-heads carry the real lights).
const STREETLIGHTS := [
	["streetlight", 3.9, -60.4, 2.17, 4.0],    # Page Ave east
	["streetlight", -55.8, -18.3, 2.20, 4.0],  # Page Ave west
	["streetlight", 15.9, 17.9, 0.64, 4.0],    # Main St north
	["streetlight", -54.3, -80.2, 0.64, 4.0],  # Main St south
]
# Traffic lights at real intersections (pole on the corner, arm over Main).
const TRAFFIC_LIGHTS := [
	["trafficlight_C", 43.8, 59.9, 0.644, 4.0],   # Main x Pine Bluff
	["trafficlight_C", -92.5, -130.3, 0.630, 4.0],  # Main x 3rd
	["trafficlight_B", 130.4, 31.8, 0.055, 4.0],   # S Ash x Pine Bluff
	["trafficlight_A", -55.7, 115.9, 0.615, 4.0],  # Locust x W 5th
]
# Watertower on the hill east of downtown (437 m, 31.3 m ground).
const WATERTOWER := ["watertower", 435.0, -34.0, 0.0, 25.0]

var _sample_height: Callable


func setup(sample_height: Callable) -> void:
	_sample_height = sample_height
	_build()


func _build() -> void:
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var indices := PackedInt32Array()
	var count := 0
	for group in [STREET_PROPS, DUMPSTERS, STREETLIGHTS, TRAFFIC_LIGHTS]:
		for item in group:
			count += _add_prop(verts, normals, uvs, indices, item)
	count += _add_prop(verts, normals, uvs, indices, WATERTOWER)
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var mat := StandardMaterial3D.new()
	mat.albedo_texture = load(ATLAS_PATH)
	mat.roughness = 0.9
	var mi := MeshInstance3D.new()
	mi.name = "KayKitProps"
	mi.mesh = mesh
	mi.material_override = mat
	add_child(mi)
	print("KayKitProps: props=%d verts=%d tris=%d" % [count, verts.size(), indices.size() / 3])


## Append one KayKit prop model (transformed) to the merged arrays.
## Returns 1 on success, 0 if the model could not be loaded.
func _add_prop(verts: PackedVector3Array, normals: PackedVector3Array,
		uvs: PackedVector2Array, indices: PackedInt32Array,
		item: Array) -> int:
	var model_name: String = item[0]
	var x: float = item[1]
	var z: float = item[2]
	var yaw: float = item[3]
	var scale: float = item[4]
	var scene: PackedScene = load("res://assets/kaykit/" + model_name + ".gltf")
	if scene == null:
		push_error("KayKit prop missing: " + model_name)
		return 0
	var inst: Node = scene.instantiate()
	var mi: MeshInstance3D = null
	for child in inst.get_children():
		if child is MeshInstance3D:
			mi = child
			break
	if mi == null or mi.mesh == null:
		push_error("KayKit prop has no mesh: " + model_name)
		inst.queue_free()
		return 0
	var arrays: Array = mi.mesh.surface_get_arrays(0)
	inst.queue_free()
	if arrays[Mesh.ARRAY_VERTEX] == null:
		push_error("KayKit prop has no vertices: " + model_name)
		return 0
	var gy: float = _sample_height.call(x, z) if _sample_height.is_valid() else 0.0
	var base := verts.size()
	var c := cos(yaw)
	var s := sin(yaw)
	var src_verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var src_normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
	var src_uvs: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV]
	var src_idx: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
	for i in src_verts.size():
		var p: Vector3 = src_verts[i] * scale
		# Rotate around Y (Godot yaw): x' = x*c + z*s, z' = -x*s + z*c.
		verts.append(Vector3(x + p.x * c + p.z * s, gy + p.y, z - p.x * s + p.z * c))
		var n: Vector3 = src_normals[i]
		normals.append(Vector3(n.x * c + n.z * s, n.y, -n.x * s + n.z * c))
		uvs.append(src_uvs[i])
	for idx in src_idx:
		indices.append(base + idx)
	return 1
