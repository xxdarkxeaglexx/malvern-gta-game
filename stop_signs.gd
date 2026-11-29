extends Node3D
## Stop signs for the Malvern crime game (authenticity chunk).
## 76 stop signs at real intersections: a grey pole, a red octagon
## (flat top edge) and a white bar suggesting the STOP text — all
## merged into ONE ArrayMesh, 1 draw call. No textures, no lights.
## Godot 4.3, gl_compatibility, decoration only.

const ArtMeshBuilder = preload("res://art_mesh.gd")

const POLE_COLOR := Color(0.48, 0.51, 0.55)  # #7A828C grey pole
const RED_COLOR := Color(0.78, 0.12, 0.12)  # #C81E1E octagon
const BAR_COLOR := Color(0.97, 0.98, 0.99)  # #F8FAFC white bar

# [x, z, yaw] — 76 signs.
const SIGNS := [
	[-357.3, -95.4, -2.507],
	[-337.0, -88.0, 0.635],
	[-343.5, -101.9, 2.21],
	[-350.8, -81.5, -0.931],
	[-317.3, 149.3, -2.513],
	[-297.0, 156.8, 0.629],
	[-303.4, 142.9, 2.194],
	[-311.0, 163.1, -0.948],
	[-292.3, -4.8, -2.508],
	[-272.0, 2.6, 0.634],
	[-278.5, -11.3, 2.205],
	[-285.8, 9.0, -0.936],
	[-268.2, -158.2, -2.499],
	[-247.8, -151.0, 0.643],
	[-254.1, -164.7, 2.185],
	[-261.9, -144.5, -0.956],
	[-226.4, 84.9, -2.508],
	[-206.0, 92.3, 0.634],
	[-212.5, 78.4, 2.204],
	[-219.9, 98.7, -0.938],
	[-203.1, -69.1, -2.508],
	[-182.8, -61.7, 0.634],
	[-189.3, -75.6, 2.207],
	[-196.6, -55.2, -0.934],
	[-160.5, -230.4, 2.194],
	[-168.1, -210.1, -0.948],
	[-174.3, -224.4, -2.552],
	[-154.3, -216.1, 0.59],
	[-162.5, 173.4, -2.517],
	[-142.2, 181.0, 0.624],
	[-148.5, 167.1, 2.195],
	[-156.1, 187.3, -0.946],
	[-137.6, 20.9, -2.512],
	[-117.3, 28.3, 0.63],
	[-123.6, 14.5, 2.194],
	[-131.2, 34.7, -0.947],
	[-96.9, 265.0, -2.518],
	[-76.7, 272.6, 0.624],
	[-82.7, 258.8, 2.168],
	[-90.8, 278.8, -0.973],
	[-68.4, -297.3, 2.202],
	[-75.8, -277.0, -0.94],
	[-82.2, -291.0, -2.525],
	[-62.0, -283.3, 0.617],
	[-5.1, -208.3, 2.196],
	[-12.7, -188.0, -0.945],
	[-18.8, -202.3, -2.558],
	[1.1, -193.9, 0.583],
	[-15.1, 214.8, 3.137],
	[1.4, 232.9, -0.004],
	[3.2, 218.4, 1.512],
	[-15.4, 229.3, -1.63],
	[22.2, -355.1, 1.707],
	[6.4, -337.8, -1.435],
	[-0.2, -348.7, -2.055],
	[24.8, -349.1, 1.087],
	[60.9, -116.5, 2.192],
	[53.2, -96.3, -0.95],
	[46.8, -109.9, -2.49],
	[67.3, -102.9, 0.652],
	[82.6, -272.6, 2.199],
	[73.5, -251.2, -0.943],
	[68.7, -266.2, -2.506],
	[89.0, -258.8, 0.636],
	[112.4, 177.8, -1.252],
	[125.7, 160.7, 1.89],
	[108.8, 165.6, -2.499],
	[129.2, 172.9, 0.643],
	[114.3, 238.8, -3.141],
	[126.3, 256.8, 0.0],
	[129.5, 242.2, 1.531],
	[111.1, 253.4, -1.611],
	[202.6, -162.1, 1.585],
	[184.8, -149.9, -1.556],
	[188.2, -165.3, 3.093],
	[199.3, -146.7, -0.048]
]

var _sample_height: Callable


func setup(sample_height: Callable) -> void:
	_sample_height = sample_height
	_build()


func _ground_y(x: float, z: float) -> float:
	if _sample_height.is_valid():
		return float(_sample_height.call(x, z))
	return 0.0


func _build() -> void:
	var b := ArtMeshBuilder.new()
	for s in SIGNS:
		_add_sign(b, float(s[0]), float(s[1]), float(s[2]))
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.roughness = 0.9
	var mi := MeshInstance3D.new()
	mi.name = "StopSigns"
	mi.mesh = b.build()
	mi.material_override = mat
	add_child(mi)
	print("StopSigns: signs=%d tris=%d" % [SIGNS.size(), b.tri_count()])


func _add_sign(b: ArtMeshBuilder, x: float, z: float, yaw: float) -> void:
	var gy := _ground_y(x, z)
	var facing := Vector3(sin(yaw), 0.0, cos(yaw))
	# Grey pole: 0.12 x 2.6 x 0.12, base at terrain.
	b.add_box(Vector3(x, gy + 1.3, z), Vector3(0.12, 2.6, 0.12), yaw, POLE_COLOR)
	# Red octagon, centre at terrain + 2.9, facing `yaw`.
	_add_octagon(b, Vector3(x, gy + 2.9, z), yaw, RED_COLOR)
	# White bar on the front face, suggesting the STOP text.
	var bar_centre := Vector3(x, gy + 2.9, z) + facing * 0.05
	b.add_box(bar_centre, Vector3(0.5, 0.08, 0.02), yaw, BAR_COLOR)


func _add_octagon(b: ArtMeshBuilder, centre: Vector3, yaw: float, color: Color) -> void:
	# Octagon in the local XY plane, flat top edge: ring points at
	# 22.5 + i * 45 degrees, radius 0.45 m, thickness 0.08 m
	# (front face at local z = +0.04, back at -0.04).
	var radius := 0.45
	var half_thick := 0.04
	var c := cos(yaw)
	var s := sin(yaw)
	var front: Array[Vector3] = []
	var back: Array[Vector3] = []
	for i in 8:
		var a := deg_to_rad(22.5 + float(i) * 45.0)
		var px := cos(a) * radius
		var py := sin(a) * radius
		# Rotate around Y (Godot yaw): x' = x*c + z*s, z' = -x*s + z*c.
		front.append(centre + Vector3(px * c + half_thick * s, py, -px * s + half_thick * c))
		back.append(centre + Vector3(px * c - half_thick * s, py, -px * s - half_thick * c))
	var centre_f := centre + Vector3(half_thick * s, 0.0, half_thick * c)
	var centre_b := centre + Vector3(-half_thick * s, 0.0, -half_thick * c)
	for i in 8:
		var j := (i + 1) % 8
		# Front fan (centre, P_i, P_{i+1}): winding gives a +Z normal.
		b.add_triangle(centre_f, front[i], front[j], color)
		# Back fan (centre, P_{i+1}, P_i): winding gives a -Z normal.
		b.add_triangle(centre_b, back[j], back[i], color)
		# Side quad per edge: (F_i, B_i, B_{i+1}, F_{i+1}) — outward normals.
		b.add_quad(front[i], back[i], back[j], front[j], color)
