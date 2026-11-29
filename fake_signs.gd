extends Node3D
## Named-building signs for the Malvern crime game (authenticity chunk).
## 20 fake-name signs on the real named buildings: a coloured backing
## band per building (ONE merged ArrayMesh, 1 draw call) plus one
## Label3D per building with the fake name. No textures, no lights.
## Godot 4.3, gl_compatibility, decoration only.

const ArtMeshBuilder = preload("res://art_mesh.gd")

# [osm id, fake name, x, z, yaw, front_len, lines, pixel_size] — 20 signs.
const SIGNS := [
	[17601542, "Malvern City Police", 269.1, 734.3, 0.002, 78.1, ["MALVERN CITY POLICE"], 0.016],
	[542922405, "Malvern Get Railed Station", -157.4, -400.3, 0.553, 56.4, ["MALVERN GET", "RAILED STATION"], 0.016],
	[1002524464, "Malvern Museum", 40.9, -252.3, 0.641, 14.1, ["MALVERN MUSEUM"], 0.016],
	[1002529881, "Boys & Girls Hangout", -2198.7, -1718.4, -1.524, 68.9, ["BOYS & GIRLS HANGOUT"], 0.016],
	[1029112680, "Saint John the Second Catholic", 1210.4, 0.2, 1.561, 22.4, ["SAINT JOHN THE", "SECOND CATHOLIC"], 0.016],
	[1201884240, "WaltsGreens", -102.2, -33.5, 0.625, 45.5, ["WALTSGREENS"], 0.016],
	[1201884242, "McDowell's", 215.3, -114.0, -1.562, 29.9, ["MCDOWELL'S"], 0.016],
	[1201884243, "Tractor Depot", 188.3, -102.4, 1.567, 59.7, ["TRACTOR DEPOT"], 0.016],
	[1201884244, "Papa Auto Parts", -36.7, -189.6, 0.644, 32.8, ["PAPA AUTO PARTS"], 0.016],
	[1201884247, "Dollar Jeneral", -1522.1, -2177.5, -0.002, 41.1, ["DOLLAR JENERAL"], 0.016],
	[1338085906, "First Blessed", 128.2, 123.8, -2.516, 39.4, ["FIRST BLESSED"], 0.016],
	[1365850693, "Malvern Courthouse", -251.3, -90.0, 2.198, 33.1, ["MALVERN COURTHOUSE"], 0.016],
	[1423601990, "First Reformed Church", 1.3, -122.2, 0.593, 31.8, ["FIRST REFORMED", "CHURCH"], 0.016],
	[1475302286, "Sick People Store", 2414.6, 307.2, -2.854, 105.1, ["SICK PEOPLE STORE"], 0.016],
	[1475305956, "Malvern Library", 12.9, -224.9, 0.635, 45.8, ["MALVERN LIBRARY"], 0.016],
	[1475308797, "Hellfire Club", 298.8, 366.6, 2.098, 22.7, ["HELLFIRE CLUB"], 0.016],
	[1481456501, "Rejects Bank", -92.6, -232.0, -0.956, 24.7, ["REJECTS BANK"], 0.016],
	[1481540120, "United Atheists Church", 64.3, -76.4, 2.175, 35.5, ["UNITED", "ATHEISTS CHURCH"], 0.016],
	[1481540155, "Malvern Nosy Neighbors Association", 177.6, -370.5, -0.001, 49.9, ["MALVERN NOSY", "NEIGHBORS ASSOCIATION"], 0.016],
	[1481541753, "Malvern Post & Parcel", -1112.0, -1462.3, -3.138, 60.3, ["MALVERN POST", "& PARCEL"], 0.016]
]

# Fake name -> [band colour, text colour].
const COLORS := {
	"Malvern Courthouse": [Color(0.169, 0.165, 0.161), Color(0.847, 0.800, 0.722)],
	"Malvern Library": [Color(0.835, 0.796, 0.722), Color(0.141, 0.141, 0.141)],
	"Malvern Museum": [Color(0.227, 0.208, 0.196), Color(0.918, 0.886, 0.827)],
	"Malvern Post & Parcel": [Color(0.173, 0.298, 0.494), Color(1.000, 1.000, 1.000)],
	"Malvern City Police": [Color(0.122, 0.161, 0.216), Color(0.953, 0.957, 0.965)],
	"Sick People Store": [Color(0.847, 0.863, 0.878), Color(0.118, 0.161, 0.231)],
	"Hellfire Club": [Color(0.137, 0.137, 0.137), Color(0.961, 0.902, 0.784)],
	"Malvern Get Railed Station": [Color(0.200, 0.220, 0.243), Color(0.957, 0.945, 0.918)],
	"Malvern Nosy Neighbors Association": [Color(0.937, 0.925, 0.902), Color(0.122, 0.141, 0.129)],
	"McDowell's": [Color(0.651, 0.149, 0.149), Color(1.000, 0.973, 0.906)],
	"WaltsGreens": [Color(0.118, 0.420, 0.231), Color(1.000, 1.000, 1.000)],
	"Dollar Jeneral": [Color(0.902, 0.722, 0.000), Color(0.067, 0.067, 0.067)],
	"Tractor Depot": [Color(0.549, 0.137, 0.137), Color(0.969, 0.957, 0.922)],
	"Papa Auto Parts": [Color(0.114, 0.306, 0.847), Color(1.000, 1.000, 1.000)],
	"Rejects Bank": [Color(0.137, 0.224, 0.365), Color(0.973, 0.980, 0.988)],
	"First Blessed": [Color(0.490, 0.235, 0.188), Color(1.000, 1.000, 1.000)],
	"First Reformed Church": [Color(0.290, 0.333, 0.408), Color(0.937, 0.925, 0.902)],
	"United Atheists Church": [Color(0.839, 0.812, 0.761), Color(0.094, 0.094, 0.106)],
	"Saint John the Second Catholic": [Color(0.227, 0.290, 0.247), Color(1.000, 0.992, 0.969)],
	"Boys & Girls Hangout": [Color(0.169, 0.424, 0.690), Color(1.000, 1.000, 1.000)],
}

# Capped building heights: courthouse + hospital are 9 m, all others 6 m.
const TALL_OSM := [1365850693, 1475302286]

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
	for i in SIGNS.size():
		_add_sign(b, SIGNS[i], i)
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.roughness = 0.9
	var mi := MeshInstance3D.new()
	mi.name = "FakeSignBands"
	mi.mesh = b.build()
	mi.material_override = mat
	add_child(mi)
	print("FakeSigns: signs=%d labels=%d tris=%d" % [SIGNS.size(), SIGNS.size(), b.tri_count()])


func _add_sign(b: ArtMeshBuilder, entry: Array, index: int) -> void:
	var osm: int = entry[0]
	var fake: String = entry[1]
	var x: float = entry[2]
	var z: float = entry[3]
	var yaw: float = entry[4]
	var lines: Array = entry[6]
	var pixel_size: float = entry[7]
	var gy := _ground_y(x, z)
	var height := 9.0 if osm in TALL_OSM else 6.0
	var sign_y := height - 1.4  # 7.6 m for 9 m buildings, 4.6 m for 6 m ones
	var max_line_len := 0
	for line in lines:
		max_line_len = maxi(max_line_len, String(line).length())
	var text_w := 0.55 * 64.0 * float(max_line_len) * pixel_size
	var text_h := float(lines.size()) * 64.0 * pixel_size * 1.2
	var band_w := text_w + 1.0
	var band_h := text_h + 0.5
	var band_color: Color = COLORS[fake][0]
	var text_color: Color = COLORS[fake][1]
	var centre := Vector3(x, gy + sign_y, z)
	b.add_box(centre, Vector3(band_w, band_h, 0.1), yaw, band_color)
	var facing := Vector3(sin(yaw), 0.0, cos(yaw))
	var label := Label3D.new()
	label.name = "FakeSignLabel_%d" % index
	label.text = "\n".join(lines)
	label.font_size = 64
	label.pixel_size = pixel_size
	label.shaded = false
	label.no_depth_test = false
	label.billboard = BaseMaterial3D.BILLBOARD_DISABLED
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.modulate = text_color
	label.outline_size = 8
	label.outline_modulate = Color(0, 0, 0)
	label.position = centre + facing * 0.15
	label.rotation.y = yaw
	add_child(label)
