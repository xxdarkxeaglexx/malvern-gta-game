extends Node3D
## District props (graphics overhaul, step 2: districts and buildings).
##
## Gives each part of Malvern the street furniture it has in real life:
##   East (Perla side, "Brick Capital of the World"): brick pallets
##     stacked in yards next to the real east-side buildings, rows of
##     round beehive brick kilns, and tall brick smokestacks.
##   South / west foothills: loblolly pine woods on open ground (tall
##     straight trunks, crowns only at the top, like real pine stands).
##   North side: wooden utility poles with cross-arms along the roads.
##   Downtown: brick planters with shrubs on the sidewalks.
## Positions come from assets/district_props.json, made offline by
## tools/build_district_props.py from the real OSM road ribbon and
## building footprints: no prop sits on a road or inside a building.
## Heights are sampled from the terrain here.
##
## Cost: every prop is built from a few low-poly shapes with vertex
## colours, merged into ONE material. Props are cut into TILE x TILE
## tiles (one mesh each) so the camera's view cone and distance skip
## tiles you cannot see; each tile stops drawing past VIS_FAR (fog is
## ~83% there). Expect ~3-8 extra draws on screen, never more than the
## tile count. No new lights, no textures, no new audio.
## Collision: one StaticBody3D on layer 1, one small shape per prop
## (trunk / pole cylinders, boxes for pallets and planters), so cars and
## the player hit trees and kilns instead of passing through them.
## Godot 4.3, gl_compatibility.

const DATA_PATH := "res://assets/district_props.json"
const TILE := 350.0     # m per mesh tile
const VIS_FAR := 450.0  # m: tile stops drawing past this distance
const SINK := 0.4       # m pushed into the ground so slopes never float

# Colours (linear-ish albedo, tuned against the day/night sky).
const C_BARK := Color(0.33, 0.25, 0.19)
const C_NEEDLE_A := Color(0.13, 0.27, 0.12)
const C_NEEDLE_B := Color(0.18, 0.33, 0.14)
const C_BRICK := Color(0.62, 0.27, 0.19)
const C_BRICK_DARK := Color(0.45, 0.19, 0.14)
const C_SOOT := Color(0.16, 0.14, 0.13)
const C_PALLET := Color(0.62, 0.50, 0.34)
const C_POLE := Color(0.36, 0.30, 0.24)
const C_SHRUB := Color(0.20, 0.36, 0.17)
const C_DOOR := Color(0.08, 0.07, 0.07)

var _sample_height: Callable
var _tiles := {}  # Vector2i -> SurfaceTool
var _counts := {}
var _body: StaticBody3D
var _shapes := 0


func setup(sample_height: Callable) -> void:
	_sample_height = sample_height
	_build()


func _build() -> void:
	var t0 := Time.get_ticks_usec()
	var f := FileAccess.open(DATA_PATH, FileAccess.READ)
	if f == null:
		push_error("DistrictProps: missing " + DATA_PATH)
		return
	var data: Variant = JSON.parse_string(f.get_as_text())
	if not (data is Dictionary) or not data.has("props"):
		push_error("DistrictProps: bad data in " + DATA_PATH)
		return
	_body = StaticBody3D.new()
	_body.name = "DistrictPropsBody"
	_body.collision_layer = 1
	_body.collision_mask = 0
	add_child(_body)
	for p in data["props"]:
		var kind: String = p[0]
		var x: float = p[1]
		var z: float = p[2]
		var yaw: float = p[3]
		var s: float = p[4]
		var gy: float = _sample_height.call(x, z) if _sample_height.is_valid() else 0.0
		var xf := Transform3D(Basis(Vector3.UP, yaw).scaled(Vector3(s, s, s)), Vector3(x, gy, z))
		var st := _tile_for(x, z)
		match kind:
			"pine":
				_pine(st, xf, s)
			"pallet":
				_pallet(st, xf, s)
			"kiln":
				_kiln(st, xf)
			"stack":
				_stack(st, xf)
			"pole":
				_pole(st, xf)
			"planter":
				_planter(st, xf)
			_:
				continue
		_counts[kind] = int(_counts.get(kind, 0)) + 1
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.albedo_color = Color.WHITE
	mat.roughness = 0.92
	mat.specular_mode = BaseMaterial3D.SPECULAR_DISABLED
	var tris := 0
	for key in _tiles:
		var tst: SurfaceTool = _tiles[key]
		tst.generate_normals()
		var mesh := tst.commit()
		if mesh.get_surface_count() > 0:
			tris += int(mesh.surface_get_array_len(0) / 3.0)
		var mi := MeshInstance3D.new()
		mi.name = "DistrictProps_t%d_%d" % [key.x, key.y]
		mi.mesh = mesh
		mi.material_override = mat
		mi.visibility_range_end = VIS_FAR
		# Sun shadows are OFF in this game; never cast (no shadow pass).
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(mi)
	print("DistrictProps: %s tiles=%d tris=%d shapes=%d build_ms=%.0f" % [
		str(_counts), _tiles.size(), tris, _shapes,
		float(Time.get_ticks_usec() - t0) / 1000.0])


func _tile_for(x: float, z: float) -> SurfaceTool:
	var key := Vector2i(floori(x / TILE), floori(z / TILE))
	if not _tiles.has(key):
		var st := SurfaceTool.new()
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
		_tiles[key] = st
	return _tiles[key]


# ---------------------------------------------------------------- shapes

## Loblolly pine: tall bare trunk, two stacked needle crowns at the top.
func _pine(st: SurfaceTool, xf: Transform3D, s: float) -> void:
	var h := 15.0
	_cyl(st, xf, Vector3(0, -SINK, 0), 0.32, 0.18, h * 0.82 + SINK, 6, C_BARK)
	var green := C_NEEDLE_A.lerp(C_NEEDLE_B, fposmod(xf.origin.x * 0.37 + xf.origin.z * 0.11, 1.0))
	_cone(st, xf, Vector3(0, h * 0.52, 0), 3.0, h * 0.30, 7, green)
	_cone(st, xf, Vector3(0.3, h * 0.70, -0.2), 2.3, h * 0.30, 7, green.lightened(0.06))
	_add_cylinder_shape(xf.origin + Vector3(0, h * 0.4 * s, 0), 0.35 * s, h * 0.8 * s)


## Brick pallet: wooden skid with a cube of stacked red brick on it.
func _pallet(st: SurfaceTool, xf: Transform3D, s: float) -> void:
	_box(st, xf, Vector3(0, 0.08 - SINK * 0.5, 0), Vector3(1.25, 0.16 + SINK, 1.05), C_PALLET)
	_box(st, xf, Vector3(0, 0.16 + 0.5, 0), Vector3(1.15, 1.0, 0.95), C_BRICK)
	_box(st, xf, Vector3(0, 1.16 + 0.03, 0), Vector3(1.16, 0.06, 0.96), C_BRICK_DARK)
	_add_box_shape(xf, Vector3(0, 0.6, 0), Vector3(1.25, 1.2, 1.05) * s)


## Beehive kiln: round brick wall, low dome, dark fire door.
func _kiln(st: SurfaceTool, xf: Transform3D) -> void:
	var r := 5.0
	_cyl(st, xf, Vector3(0, -SINK, 0), r, r, 2.6 + SINK, 12, C_BRICK)
	_cone(st, xf, Vector3(0, 2.6, 0), r, 1.8, 12, C_BRICK_DARK)  # dome shoulder
	_cone(st, xf, Vector3(0, 4.0, 0), r * 0.55, 1.2, 12, C_BRICK_DARK.darkened(0.1))
	_box(st, xf, Vector3(0, 1.0, r - 0.05), Vector3(1.4, 2.0, 0.3), C_DOOR)
	_add_cylinder_shape(xf.origin + Vector3(0, 2.0, 0), r, 4.0)


## Brick smokestack: tall tapered round chimney, sooty top band.
func _stack(st: SurfaceTool, xf: Transform3D) -> void:
	var h := 32.0
	_cyl(st, xf, Vector3(0, -SINK, 0), 1.8, 1.05, h * 0.9 + SINK, 10, C_BRICK)
	_cyl(st, xf, Vector3(0, h * 0.9, 0), 1.05, 1.0, h * 0.1, 10, C_SOOT)
	_box(st, xf, Vector3(0, 1.0, 0), Vector3(4.2, 2.0, 4.2), C_BRICK_DARK)  # base plinth
	_add_cylinder_shape(xf.origin + Vector3(0, h * 0.5, 0), 2.1, h)


## Wooden utility pole with a cross-arm.
func _pole(st: SurfaceTool, xf: Transform3D) -> void:
	var h := 10.5
	_cyl(st, xf, Vector3(0, -SINK, 0), 0.16, 0.12, h + SINK, 6, C_POLE)
	_box(st, xf, Vector3(0, h - 0.6, 0), Vector3(2.4, 0.14, 0.14), C_POLE.darkened(0.15))
	_add_cylinder_shape(xf.origin + Vector3(0, h * 0.5, 0), 0.2, h)


## Brick sidewalk planter with a shrub.
func _planter(st: SurfaceTool, xf: Transform3D) -> void:
	_box(st, xf, Vector3(0, 0.3 - SINK * 0.5, 0), Vector3(1.6, 0.6 + SINK, 1.6), C_BRICK)
	_box(st, xf, Vector3(0, 0.62, 0), Vector3(1.7, 0.08, 1.7), C_BRICK_DARK)
	_cone(st, xf, Vector3(0, 0.62, 0), 0.75, 1.1, 6, C_SHRUB)
	_add_box_shape(xf, Vector3(0, 0.4, 0), Vector3(1.7, 0.8, 1.7))


# ------------------------------------------------------- mesh primitives

func _tri(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, col: Color) -> void:
	st.set_color(col)
	st.add_vertex(a)
	st.set_color(col)
	st.add_vertex(b)
	st.set_color(col)
	st.add_vertex(c)


## Box centred at `c` (local), size `sz`, transformed by xf.
func _box(st: SurfaceTool, xf: Transform3D, c: Vector3, sz: Vector3, col: Color) -> void:
	var h := sz * 0.5
	var p: Array[Vector3] = []
	for i in 8:
		var v := Vector3(
			h.x if (i & 1) else -h.x,
			h.y if (i & 2) else -h.y,
			h.z if (i & 4) else -h.z)
		p.append(xf * (c + v))
	# faces: (a, b, c, d) counter-clockwise seen from outside
	var faces: Array[Array] = [[0, 1, 3, 2], [4, 6, 7, 5], [0, 4, 5, 1], [2, 3, 7, 6], [0, 2, 6, 4], [1, 5, 7, 3]]
	var shade: Array[float] = [0.85, 0.85, 0.7, 1.0, 0.8, 0.9]  # baked side shading
	for fi in faces.size():
		var f: Array = faces[fi]
		var fc: Color = col * shade[fi]
		fc.a = 1.0
		_tri(st, p[f[0]], p[f[2]], p[f[1]], fc)
		_tri(st, p[f[0]], p[f[3]], p[f[2]], fc)


## Open-ended tapered cylinder from `base` up `h`, with a top cap.
func _cyl(st: SurfaceTool, xf: Transform3D, base: Vector3, r0: float, r1: float,
		h: float, sides: int, col: Color) -> void:
	var top := base + Vector3(0, h, 0)
	for i in sides:
		var a0 := TAU * float(i) / sides
		var a1 := TAU * float(i + 1) / sides
		var d0 := Vector3(cos(a0), 0, sin(a0))
		var d1 := Vector3(cos(a1), 0, sin(a1))
		var b0: Vector3 = xf * (base + d0 * r0)
		var b1: Vector3 = xf * (base + d1 * r0)
		var t0: Vector3 = xf * (top + d0 * r1)
		var t1: Vector3 = xf * (top + d1 * r1)
		_tri(st, b0, t0, b1, col)
		_tri(st, b1, t0, t1, col)
		_tri(st, xf * top, t1, t0, col.darkened(0.08))


## Cone (closed at the bottom) from `base` up `h`.
func _cone(st: SurfaceTool, xf: Transform3D, base: Vector3, r: float, h: float,
		sides: int, col: Color) -> void:
	var apex: Vector3 = xf * (base + Vector3(0, h, 0))
	var centre: Vector3 = xf * base
	for i in sides:
		var a0 := TAU * float(i) / sides
		var a1 := TAU * float(i + 1) / sides
		var b0: Vector3 = xf * (base + Vector3(cos(a0), 0, sin(a0)) * r)
		var b1: Vector3 = xf * (base + Vector3(cos(a1), 0, sin(a1)) * r)
		_tri(st, b0, apex, b1, col)
		_tri(st, centre, b0, b1, col.darkened(0.25))


# ------------------------------------------------------------ collision

func _add_cylinder_shape(world_centre: Vector3, r: float, h: float) -> void:
	var sh := CylinderShape3D.new()
	sh.radius = r
	sh.height = h
	var owner_id := _body.create_shape_owner(_body)
	_body.shape_owner_add_shape(owner_id, sh)
	_body.shape_owner_set_transform(owner_id, Transform3D(Basis(), world_centre))
	_shapes += 1


func _add_box_shape(xf: Transform3D, local_centre: Vector3, sz: Vector3) -> void:
	var sh := BoxShape3D.new()
	sh.size = sz
	var owner_id := _body.create_shape_owner(_body)
	_body.shape_owner_add_shape(owner_id, sh)
	_body.shape_owner_set_transform(owner_id,
		Transform3D(xf.basis.orthonormalized(), xf * local_centre))
	_shapes += 1
