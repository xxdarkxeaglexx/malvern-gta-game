extends RefCounted
## MeshBuilder — merges flat-color art-pass geometry into ONE triangle-soup
## ArrayMesh with per-face normals and vertex colors, so the whole
## streetscape / streetlight / landmark set costs ~1 draw call instead of
## hundreds of MeshInstance3Ds. Phone budget first.
## Loaded by preload (project pattern — see character_rig.gd), NOT by
## class_name, so headless runs pick it up without an editor rescan.


var _verts := PackedVector3Array()
var _normals := PackedVector3Array()
var _colors := PackedColorArray()


func tri_count() -> int:
	return _verts.size() / 3


func clear() -> void:
	_verts.clear()
	_normals.clear()
	_colors.clear()


func add_triangle(a: Vector3, b: Vector3, c: Vector3, color: Color) -> void:
	var n := (b - a).cross(c - a).normalized()
	if n.length_squared() < 0.5:
		return
	_verts.append_array([a, b, c])
	_normals.append_array([n, n, n])
	_colors.append_array([color, color, color])


func add_quad(a: Vector3, b: Vector3, c: Vector3, d: Vector3, color: Color) -> void:
	# Quad a-b-c-d, counter-clockwise seen from the front.
	add_triangle(a, b, c, color)
	add_triangle(a, c, d, color)


func add_box(center: Vector3, size: Vector3, yaw: float, color: Color) -> void:
	var basis := Basis(Vector3.UP, yaw)
	var hx := size.x * 0.5
	var hy := size.y * 0.5
	var hz := size.z * 0.5
	var c := [
		basis * Vector3(-hx, -hy, -hz), basis * Vector3(hx, -hy, -hz),
		basis * Vector3(hx, -hy, hz), basis * Vector3(-hx, -hy, hz),
		basis * Vector3(-hx, hy, -hz), basis * Vector3(hx, hy, -hz),
		basis * Vector3(hx, hy, hz), basis * Vector3(-hx, hy, hz),
	]
	for i in c.size():
		c[i] += center
	# Winding checked by cross product: each face's (b-a)x(c-a) must point
	# OUTWARD (Godot front faces are counter-clockwise from outside).
	add_quad(c[4], c[7], c[6], c[5], color)  # top (+Y)
	add_quad(c[0], c[1], c[2], c[3], color)  # bottom (-Y)
	add_quad(c[1], c[0], c[4], c[5], color)  # front (-Z)
	add_quad(c[3], c[2], c[6], c[7], color)  # back (+Z)
	add_quad(c[0], c[3], c[7], c[4], color)  # left (-X)
	add_quad(c[2], c[1], c[5], c[6], color)  # right (+X)


func add_box_dark_under(center: Vector3, size: Vector3, yaw: float, color: Color, dark: Color) -> void:
	## Box whose UNDERSIDE reads dark (porch ceilings, awning undersides):
	## the box itself in `color`, plus a dark quad just below its bottom
	## face so the ceiling reads shaded even in flat daylight.
	add_box(center, size, yaw, color)
	var basis := Basis(Vector3.UP, yaw)
	var hx := size.x * 0.5
	var hy := size.y * 0.5
	var hz := size.z * 0.5
	var y := center.y - hy - 0.015
	var c := [
		basis * Vector3(-hx, 0, -hz) + Vector3(center.x, y, center.z),
		basis * Vector3(hx, 0, -hz) + Vector3(center.x, y, center.z),
		basis * Vector3(hx, 0, hz) + Vector3(center.x, y, center.z),
		basis * Vector3(-hx, 0, hz) + Vector3(center.x, y, center.z),
	]
	# Wound so the normal points down (-Y): visible from underneath.
	add_quad(c[0], c[1], c[2], c[3], dark)


func add_prism(center: Vector3, radius: float, height: float, sides: int, yaw: float, color: Color) -> void:
	## Vertical prism (column / pole). Base at center.y, top at center.y + height.
	var pts: Array[Vector3] = []
	for i in sides:
		var a := TAU * float(i) / float(sides) + yaw
		pts.append(center + Vector3(cos(a) * radius, 0.0, sin(a) * radius))
	var top := center + Vector3(0, height, 0)
	var bottom := center
	for i in sides:
		var j := (i + 1) % sides
		var p0 := pts[i]
		var p1 := pts[j]
		var t0 := p0 + Vector3(0, height, 0)
		var t1 := p1 + Vector3(0, height, 0)
		add_quad(p0, t0, t1, p1, color)
		add_triangle(top, t1, t0, color)
		add_triangle(bottom, p0, p1, color)


func add_beam(p0: Vector3, p1: Vector3, radius: float, color: Color) -> void:
	## Thin cylinder between two points (wires, mast arms). 6-sided.
	var dir := p1 - p0
	var length := dir.length()
	if length < 0.01:
		return
	dir /= length
	var up := Vector3.UP
	if absf(dir.dot(up)) > 0.9:
		up = Vector3.RIGHT
	var side := dir.cross(up).normalized()
	var side2 := dir.cross(side).normalized()
	var ring0: Array[Vector3] = []
	var ring1: Array[Vector3] = []
	for i in 6:
		var a := TAU * float(i) / 6.0
		var off := side * cos(a) * radius + side2 * sin(a) * radius
		ring0.append(p0 + off)
		ring1.append(p1 + off)
	for i in 6:
		var j := (i + 1) % 6
		add_quad(ring0[i], ring1[i], ring1[j], ring0[j], color)


func add_gable(center: Vector3, yaw: float, half_len: float, half_width: float,
		eave_y: float, ridge_y: float, slope_color: Color, end_color: Color) -> void:
	## Open-bottom gable prism (roof cap). Ridge runs along local +X.
	## center is the ridge midpoint at eave height is NOT used: pass the
	## footprint center; eave_y/ridge_y are absolute world heights.
	var basis := Basis(Vector3.UP, yaw)
	var ridge_a := center + basis * Vector3(-half_len, ridge_y - center.y, 0)
	var ridge_b := center + basis * Vector3(half_len, ridge_y - center.y, 0)
	var e_nw := center + basis * Vector3(-half_len, eave_y - center.y, -half_width)
	var e_ne := center + basis * Vector3(half_len, eave_y - center.y, -half_width)
	var e_sw := center + basis * Vector3(-half_len, eave_y - center.y, half_width)
	var e_se := center + basis * Vector3(half_len, eave_y - center.y, half_width)
	# North slope (toward -Z) and south slope (+Z). Winding checked: the
	# slope normals must point up-and-outward.
	add_quad(e_nw, ridge_a, ridge_b, e_ne, slope_color)
	add_quad(e_se, ridge_b, ridge_a, e_sw, slope_color)
	# Gable end triangles (west at -X, east at +X).
	add_triangle(e_nw, e_sw, ridge_a, end_color)
	add_triangle(e_se, e_ne, ridge_b, end_color)


func _tri_up(a: Vector3, b: Vector3, c: Vector3, ca: Color, cb: Color, cc: Color) -> void:
	## Raw triangle with per-vertex colors and a forced +Y normal
	## (flat ground patch — the sampled heights make the cross product
	## noisy, so the normal is set explicitly).
	_verts.append_array([a, b, c])
	_normals.append_array([Vector3.UP, Vector3.UP, Vector3.UP])
	_colors.append_array([ca, cb, cc])


func add_grid_patch(center: Vector3, size: Vector2, subdiv: int,
		heights: PackedFloat32Array, color_center: Color, color_edge: Color) -> void:
	## Flat patch whose vertices sit at the given heights (row-major,
	## (subdiv+1)^2 values, x across, z down). Alpha fades center -> edge.
	var n := subdiv + 1
	var step_x := size.x / float(subdiv)
	var step_z := size.y / float(subdiv)
	for iz in subdiv:
		for ix in subdiv:
			var i00 := iz * n + ix
			var i10 := i00 + 1
			var i01 := i00 + n
			var i11 := i01 + 1
			var p00 := center + Vector3(-size.x * 0.5 + ix * step_x, heights[i00], -size.y * 0.5 + iz * step_z)
			var p10 := center + Vector3(-size.x * 0.5 + (ix + 1) * step_x, heights[i10], -size.y * 0.5 + iz * step_z)
			var p01 := center + Vector3(-size.x * 0.5 + ix * step_x, heights[i01], -size.y * 0.5 + (iz + 1) * step_z)
			var p11 := center + Vector3(-size.x * 0.5 + (ix + 1) * step_x, heights[i11], -size.y * 0.5 + (iz + 1) * step_z)
			var c00 := color_center.lerp(color_edge, _fade(ix, iz, subdiv))
			var c10 := color_center.lerp(color_edge, _fade(ix + 1, iz, subdiv))
			var c01 := color_center.lerp(color_edge, _fade(ix, iz + 1, subdiv))
			var c11 := color_center.lerp(color_edge, _fade(ix + 1, iz + 1, subdiv))
			# Wound counter-clockwise seen from above (+Y normal).
			_tri_up(p00, p01, p11, c00, c01, c11)
			_tri_up(p00, p11, p10, c00, c11, c10)


func _fade(ix: int, iz: int, subdiv: int) -> float:
	var fx := absf(float(ix) / float(subdiv) * 2.0 - 1.0)
	var fz := absf(float(iz) / float(subdiv) * 2.0 - 1.0)
	return clampf(maxf(fx, fz), 0.0, 1.0)


func build() -> ArrayMesh:
	## Indexed output: identical vertices (position + normal + colour)
	## are emitted once and referenced by an index buffer. The old
	## non-indexed soup repeated every shared corner 2-6x; indexing
	## cuts VRAM and vertex shading on the merged streetscape / lamp /
	## car-body meshes. Valid in 4.3 Compatibility (ARRAY_INDEX).
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	var index := PackedInt32Array()
	var seen := {}
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var colors := PackedColorArray()
	for i in _verts.size():
		var v: Vector3 = _verts[i]
		var n: Vector3 = _normals[i]
		var c: Color = _colors[i]
		var key := "%d|%d|%d|%d|%d|%d|%d|%d|%d|%d" % [
			int(roundf(v.x * 1000.0)), int(roundf(v.y * 1000.0)), int(roundf(v.z * 1000.0)),
			int(roundf(n.x * 1000.0)), int(roundf(n.y * 1000.0)), int(roundf(n.z * 1000.0)),
			int(roundf(c.r * 255.0)), int(roundf(c.g * 255.0)), int(roundf(c.b * 255.0)),
			int(roundf(c.a * 255.0))]
		if seen.has(key):
			index.append(int(seen[key]))
		else:
			var idx := verts.size()
			seen[key] = idx
			verts.append(v)
			normals.append(n)
			colors.append(c)
			index.append(idx)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_COLOR] = colors
	arrays[Mesh.ARRAY_INDEX] = index
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh
