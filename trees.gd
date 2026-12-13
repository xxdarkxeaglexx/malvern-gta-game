extends Node3D
## Trees — AAA street trees for Hot Railed!!! (world graphics step 2).
##
## Replaces the old 30-triangle box trees that were baked into
## groundwork.glb. Same 267 spots (assets/tree_spots.json, made by
## tools/bake_tree_spots.py from the old trees), two kinds of tree:
##   - broadleaf street tree (oak / sweetgum look): flared trunk, three
##     limbs, a lumpy crown of nine leaf clumps; downtown and in town;
##   - loblolly pine: tall straight trunk, bare stubs, a crown of
##     drooping tufts high up; more of them the further out of town,
##     like the Hot Spring County woods.
## Every tree gets its own size, turn, leaf colour, shade and wind phase.
## Trees too close to a building wall are made smaller so the crown does
## not poke into the wall; a pine that would not fit becomes a broadleaf.
##
## Cost (one shared material, tree_foliage.gdshader, no lights, no
## shadows, no transparency, no collision — the old trees had none):
##   - far trees: a 50-70-triangle version, MultiMeshInstance3D, one per
##     cell of a 2 x 2 grid over the town (cells off screen or past the
##     450 m camera far plane are skipped): usually 2 to 4 draw calls;
##   - near trees: the closest trees (at most NEAR_MAX, within NEAR_IN_M)
##     switch to the full ~700-triangle version in one more
##     MultiMeshInstance3D: 1 draw call. Checked 4 times a second, with
##     a little slack (NEAR_OUT_M) so trees do not flicker between the two.
## Godot 4.3, gl_compatibility.

const SPOTS_PATH := "res://assets/tree_spots.json"
const SHADER_PATH := "res://tree_foliage.gdshader"
const DETAIL_TEX_PATH := "res://assets/textures/tree_detail.png"
const GRID := 2                 # far cells per side
const NEAR_MAX := 24            # detailed trees at once
const NEAR_IN_M := 75.0         # a tree turns detailed closer than this
const NEAR_OUT_M := 90.0        # ... and turns cheap again past this
const NEAR_CHECK_S := 0.25      # how often the near set is checked
const SINK_M := 0.12            # trunk foot sunk into the ground (slopes)

# Species codes in the mesh (UV2.x) and per tree (INSTANCE_CUSTOM.r).
const BROAD := 1
const PINE := 2
const PART_BARK := 0
const PART_LEAF := 1

# Crown sizes at scale 1, used for the wall clearance check.
const BROAD_CROWN_R := 3.0
const PINE_CROWN_R := 2.4
const MIN_SCALE := 0.5

const BARK_BROAD := Color(0.30, 0.25, 0.20)
const BARK_PINE := Color(0.38, 0.26, 0.19)
const LEAF_BROAD := Color(0.24, 0.42, 0.16)
const LEAF_PINE := Color(0.15, 0.31, 0.17)

var tree_count := 0
var broad_count := 0
var pine_count := 0
var shrunk_count := 0
var cell_count := 0
var near_count := 0
var tris_near_broad := 0
var tris_far_broad := 0
var tris_near_pine := 0
var tris_far_pine := 0

var _mat: ShaderMaterial = null
var _near_mm: MultiMesh = null
var _cell_mms: Array[MultiMesh] = []
# Per tree: position, transform, custom data, cell index, index in cell.
var _pos: PackedVector3Array = PackedVector3Array()
var _xf: Array[Transform3D] = []
var _custom: Array[Color] = []
var _cell_of: PackedInt32Array = PackedInt32Array()
var _slot_of: PackedInt32Array = PackedInt32Array()
var _is_near: PackedByteArray = PackedByteArray()
var _near_list: PackedInt32Array = PackedInt32Array()
var _check_t := 0.0

# Mesh builder state.
var _st: SurfaceTool = null
var _nv := 0
var _tri_count := 0
var _rng := RandomNumberGenerator.new()


func build(building_boxes: Array) -> void:
	var spots := _load_spots()
	if spots.is_empty():
		push_error("Trees: no tree spots in %s" % SPOTS_PATH)
		return
	var shader: Shader = load(SHADER_PATH)
	var tex: Texture2D = load(DETAIL_TEX_PATH)
	_mat = ShaderMaterial.new()
	if shader != null:
		_mat.shader = shader
		if tex != null:
			_mat.set_shader_parameter("detail_tex", tex)
		else:
			push_error("Trees: tree_detail.png missing")
	else:
		push_error("Trees: tree shader missing")
	var near_mesh := _build_mesh(true)
	var far_mesh := _build_mesh(false)
	near_mesh.surface_set_material(0, _mat)
	far_mesh.surface_set_material(0, _mat)
	# Bounds of all spots -> GRID x GRID cells.
	var lo := Vector2(INF, INF)
	var hi := Vector2(-INF, -INF)
	for s in spots:
		lo = Vector2(minf(lo.x, s[0]), minf(lo.y, s[2]))
		hi = Vector2(maxf(hi.x, s[0]), maxf(hi.y, s[2]))
	var span := (hi - lo) / float(GRID)
	var cell_lists: Array = []
	for i in GRID * GRID:
		cell_lists.append(PackedInt32Array())
	for s in spots:
		var x: float = s[0]
		var y: float = s[1]
		var z: float = s[2]
		var green: int = int(s[3])
		var h := _hash3(x, z)
		var r := Vector2(x, z).length()
		var pine_chance := clampf((r - 180.0) / 260.0, 0.0, 0.72)
		var species := PINE if h.x < pine_chance else BROAD
		var scale := lerpf(0.85, 1.15, h.y) if species == BROAD else lerpf(0.82, 1.12, h.y)
		var clear := _wall_clearance(Vector2(x, z), building_boxes)
		if species == PINE and clear < PINE_CROWN_R * 0.9:
			species = BROAD
			scale = lerpf(0.85, 1.15, h.y)
		var crown := BROAD_CROWN_R if species == BROAD else PINE_CROWN_R
		if clear < crown * scale:
			scale = maxf(MIN_SCALE, clear / crown)
			shrunk_count += 1
		var yaw := h.z * TAU
		var squash := lerpf(0.92, 1.08, fposmod(h.x * 7.3, 1.0))
		var basis := Basis(Vector3.UP, yaw).scaled(Vector3(scale * squash, scale, scale / squash))
		var xf := Transform3D(basis, Vector3(x, y - SINK_M, z))
		var leaf_col := clampf(float(green) / 3.0 + fposmod(h.y * 5.1, 1.0) * 0.33, 0.0, 1.0)
		var custom := Color(0.25 if species == BROAD else 0.75, leaf_col,
			fposmod(h.z * 3.7, 1.0), fposmod(h.x * 11.3 + h.y, 1.0))
		var cx := clampi(int((x - lo.x) / maxf(span.x, 0.001)), 0, GRID - 1)
		var cz := clampi(int((z - lo.y) / maxf(span.y, 0.001)), 0, GRID - 1)
		var cell := cz * GRID + cx
		var id := _pos.size()
		var lst: PackedInt32Array = cell_lists[cell]
		_pos.append(Vector3(x, y, z))
		_xf.append(xf)
		_custom.append(custom)
		_cell_of.append(cell)
		_slot_of.append(lst.size())
		_is_near.append(0)
		lst.append(id)
		cell_lists[cell] = lst
		tree_count += 1
		if species == BROAD:
			broad_count += 1
		else:
			pine_count += 1
	# Far cells.
	for i in cell_lists.size():
		var list: PackedInt32Array = cell_lists[i]
		if list.is_empty():
			_cell_mms.append(null)
			continue
		var mm := _new_multimesh(far_mesh, list.size())
		for k in list.size():
			mm.set_instance_transform(k, _xf[list[k]])
			mm.set_instance_custom_data(k, _custom[list[k]])
		_cell_mms.append(mm)
		var mmi := MultiMeshInstance3D.new()
		mmi.name = "TreeCell%d" % i
		mmi.multimesh = mm
		mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(mmi)
		cell_count += 1
	# Near trees (filled by update_near).
	_near_mm = _new_multimesh(near_mesh, NEAR_MAX)
	_near_mm.visible_instance_count = 0
	var nmi := MultiMeshInstance3D.new()
	nmi.name = "TreesNear"
	nmi.multimesh = _near_mm
	nmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(nmi)
	print("Trees: trees=%d broadleaf=%d pine=%d shrunk_near_walls=%d far_cells=%d near_max=%d tris near broadleaf=%d pine=%d far broadleaf=%d pine=%d" % [
		tree_count, broad_count, pine_count, shrunk_count, cell_count, NEAR_MAX,
		tris_near_broad, tris_near_pine, tris_far_broad, tris_far_pine])


func _process(delta: float) -> void:
	_check_t -= delta
	if _check_t > 0.0 or _near_mm == null:
		return
	_check_t = NEAR_CHECK_S
	var cam := get_viewport().get_camera_3d()
	if cam != null:
		update_near(cam.global_position)


func update_near(cam_pos: Vector3) -> void:
	## Pick the detailed trees: within NEAR_IN_M (or still within
	## NEAR_OUT_M if already detailed), closest first, at most NEAR_MAX.
	## Detailed trees are hidden in their far cell (zero-size transform)
	## and drawn by the near MultiMesh instead.
	var cand: Array = []
	for i in _pos.size():
		var d := _pos[i].distance_to(cam_pos)
		var limit := NEAR_OUT_M if _is_near[i] == 1 else NEAR_IN_M
		if d < limit:
			cand.append([d, i])
	cand.sort_custom(func(a: Array, b: Array) -> bool: return float(a[0]) < float(b[0]))
	if cand.size() > NEAR_MAX:
		cand.resize(NEAR_MAX)
	var want := PackedByteArray()
	want.resize(_pos.size())
	want.fill(0)
	var new_list := PackedInt32Array()
	for c in cand:
		want[int(c[1])] = 1
		new_list.append(int(c[1]))
	new_list.sort()
	if new_list == _near_list:
		return
	var hidden := Transform3D(Basis(Vector3.ZERO, Vector3.ZERO, Vector3.ZERO), Vector3.ZERO)
	for i in _pos.size():
		if want[i] == _is_near[i]:
			continue
		_is_near[i] = want[i]
		var mm: MultiMesh = _cell_mms[_cell_of[i]]
		if want[i] == 1:
			hidden.origin = _xf[i].origin
			mm.set_instance_transform(_slot_of[i], hidden)
		else:
			mm.set_instance_transform(_slot_of[i], _xf[i])
	for k in new_list.size():
		_near_mm.set_instance_transform(k, _xf[new_list[k]])
		_near_mm.set_instance_custom_data(k, _custom[new_list[k]])
	_near_mm.visible_instance_count = new_list.size()
	_near_list = new_list
	near_count = new_list.size()


func set_wind(strength: float) -> void:
	if _mat != null:
		_mat.set_shader_parameter("wind", strength)


func _new_multimesh(mesh: Mesh, count: int) -> MultiMesh:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	# Instance colours stay white: without them the gl_compatibility
	# renderer does not hand the mesh's own vertex colours (COLOR)
	# through cleanly on MultiMesh (measured: COLOR came out dark grey).
	mm.use_colors = true
	mm.mesh = mesh
	mm.instance_count = count
	for k in count:
		mm.set_instance_color(k, Color.WHITE)
	return mm


# ------------------------------------------------------------------ spots

func _load_spots() -> Array:
	var f := FileAccess.open(SPOTS_PATH, FileAccess.READ)
	if f == null:
		return []
	var data: Variant = JSON.parse_string(f.get_as_text())
	if typeof(data) != TYPE_DICTIONARY or not (data as Dictionary).has("trees"):
		return []
	return (data as Dictionary)["trees"]


static func _hash3(x: float, z: float) -> Vector3:
	## Three steady 0..1 numbers from a spot (same tree every run).
	var a := sin(x * 12.9898 + z * 78.233) * 43758.5453
	var b := sin(x * 39.3468 + z * 11.135) * 24634.6345
	var c := sin(x * 73.156 + z * 52.235) * 12345.6789
	return Vector3(a - floorf(a), b - floorf(b), c - floorf(c))


static func _wall_clearance(p: Vector2, boxes: Array) -> float:
	## Metres from the spot to the nearest building wall (0 if inside).
	var best := INF
	for b in boxes:
		var c: Vector2 = b["c"]
		if c.distance_squared_to(p) > 2500.0:  # 50 m: far buildings cannot matter
			continue
		var poly: PackedVector2Array = b["poly"]
		if poly.size() < 3:
			continue
		if Geometry2D.is_point_in_polygon(p, poly):
			return 0.0
		for i in poly.size():
			var q := Geometry2D.get_closest_point_to_segment(p, poly[i], poly[(i + 1) % poly.size()])
			best = minf(best, q.distance_to(p))
	return best


# ------------------------------------------------------------------ mesh

func _build_mesh(near: bool) -> ArrayMesh:
	## One mesh with both kinds of tree (the shader keeps the right one
	## per tree): near = full detail, far = the cheap version.
	_st = SurfaceTool.new()
	_st.begin(Mesh.PRIMITIVE_TRIANGLES)
	_nv = 0
	_rng.seed = 1213
	_tri_count = 0
	_broadleaf(near)
	if near:
		tris_near_broad = _tri_count
	else:
		tris_far_broad = _tri_count
	_tri_count = 0
	_rng.seed = 4021
	_pine(near)
	if near:
		tris_near_pine = _tri_count
	else:
		tris_far_pine = _tri_count
	var mesh := _st.commit()
	_st = null
	return mesh


func _broadleaf(near: bool) -> void:
	var crown := Vector3(0.08, 5.3, 0.0)
	# Trunk with a root flare and a slight lean, up into the crown.
	if not near:
		# Far: 4-sided trunk, two 20-triangle clumps (~50 triangles).
		_tube([Vector3(0, -0.1, 0), Vector3(0.1, 4.4, 0.04)], [0.26, 0.1], 4, BROAD, BARK_BROAD, 0.55)
		_blob(Vector3(0.35, 5.0, 0.2), Vector3(2.5, 1.75, 2.5), 0, 0.12, BROAD, LEAF_BROAD, crown, 3.5, 7.7)
		_blob(Vector3(-0.25, 6.1, -0.15), Vector3(2.0, 1.5, 2.0), 0, 0.12, BROAD, LEAF_BROAD, crown, 3.5, 7.7)
		return
	_tube([Vector3(0, -0.1, 0), Vector3(0.02, 0.45, 0), Vector3(0.06, 2.3, 0.02), Vector3(0.1, 4.4, 0.04)],
		[0.34, 0.21, 0.165, 0.1], 7, BROAD, BARK_BROAD, 0.55)
	# Three limbs from the fork out into the crown.
	for i in 3:
		var a := float(i) / 3.0 * TAU + 0.4
		var tip := Vector3(cos(a) * 1.45, 4.9 + 0.3 * float(i % 2), sin(a) * 1.45)
		_tube([Vector3(0.07, 2.5 + 0.25 * float(i), 0.02), tip.lerp(Vector3(0.07, 2.6, 0), 0.45), tip],
			[0.11, 0.075, 0.045], 5, BROAD, BARK_BROAD, 0.7)
	# Nine overlapping leaf clumps: a ring of six, two higher up, a cap.
	var clumps: Array = []
	for i in 6:
		var a := float(i) / 6.0 * TAU + _rng.randf_range(-0.22, 0.22)
		var d := _rng.randf_range(1.45, 1.8)
		clumps.append([Vector3(cos(a) * d, 4.75 + _rng.randf_range(-0.3, 0.35), sin(a) * d),
			Vector3.ONE * _rng.randf_range(1.15, 1.4)])
	for i in 2:
		var a := float(i) * PI + _rng.randf_range(0.0, 1.0)
		clumps.append([Vector3(cos(a) * 0.75, 5.95 + 0.2 * float(i), sin(a) * 0.75),
			Vector3.ONE * _rng.randf_range(1.3, 1.45)])
	clumps.append([Vector3(0.1, 6.75, 0.05), Vector3(1.15, 0.95, 1.15)])
	for c in clumps:
		var r: Vector3 = c[1]
		_blob(c[0], Vector3(r.x, r.y * 0.84, r.z), 1, 0.16, BROAD, LEAF_BROAD, crown, 3.5, 7.7)


func _pine(near: bool) -> void:
	var crown := Vector3(0.05, 11.6, 0.0)
	# Tall straight loblolly trunk.
	if not near:
		# Far: 4-sided trunk, three 20-triangle tufts (~70 triangles).
		_tube([Vector3(0, -0.1, 0), Vector3(0.03, 6.0, 0.01), Vector3(0.06, 14.6, 0.03)],
			[0.3, 0.18, 0.04], 4, PINE, BARK_PINE, 0.6)
		_blob(Vector3(0.55, 9.7, 0.3), Vector3(2.0, 1.15, 2.0), 0, 0.15, PINE, LEAF_PINE, crown, 8.3, 14.8)
		_blob(Vector3(-0.4, 11.3, -0.3), Vector3(1.7, 1.05, 1.7), 0, 0.15, PINE, LEAF_PINE, crown, 8.3, 14.8)
		_blob(Vector3(0.1, 13.0, 0.1), Vector3(1.2, 0.95, 1.2), 0, 0.15, PINE, LEAF_PINE, crown, 8.3, 14.8)
		return
	_tube([Vector3(0, -0.1, 0), Vector3(0, 0.6, 0), Vector3(0.03, 6.0, 0.01), Vector3(0.05, 11.0, 0.02), Vector3(0.06, 14.6, 0.03)],
		[0.33, 0.24, 0.18, 0.115, 0.04], 6, PINE, BARK_PINE, 0.6)
	# Bare dead-branch stubs low on the trunk (loblolly drops its low limbs).
	for i in 3:
		var a := float(i) * 2.3 + 0.7
		var y := 6.2 + float(i) * 0.9
		_tube([Vector3(0.03, y, 0.0), Vector3(cos(a) * 0.9, y + 0.35, sin(a) * 0.9)],
			[0.045, 0.015], 4, PINE, BARK_PINE, 0.6)
	# Drooping tufts on limbs, irregular, high up: [height, angle, reach, size].
	var tufts := [
		[9.0, 0.3, 1.3, 1.6],
		[9.3, 2.5, 1.2, 1.5],
		[9.6, 4.6, 1.15, 1.4],
		[10.7, 1.5, 1.05, 1.45],
		[11.0, 3.7, 1.0, 1.4],
		[12.2, 0.4, 0.75, 1.25],
		[12.5, 2.9, 0.7, 1.15],
		[13.7, 1.9, 0.25, 1.0],
	]
	for t in tufts:
		var y: float = t[0]
		var a: float = float(t[1]) + _rng.randf_range(-0.2, 0.2)
		var d: float = t[2]
		var r: float = t[3]
		var center := Vector3(cos(a) * d, y, sin(a) * d)
		if d > 0.5:
			_tube([Vector3(0.04, y - 0.55, 0.0), center + Vector3(0, -0.15, 0)],
				[0.07, 0.035], 4, PINE, BARK_PINE, 0.65)
		_blob(center, Vector3(r, r * 0.62, r), 1, 0.2, PINE, LEAF_PINE, crown, 8.3, 14.8)


# ---------------------------------------------------------- mesh helpers

func _add_vertex(p: Vector3, n: Vector3, col: Color, uv: Vector2, species: int, part: int) -> int:
	_st.set_color(col)
	_st.set_normal(n)
	_st.set_uv(uv)
	_st.set_uv2(Vector2(float(species + 4 * part), 0.0))
	_st.add_vertex(p)
	_nv += 1
	return _nv - 1


func _tri(a: int, b: int, c: int) -> void:
	## a, b, c counter-clockwise seen from outside (checked in renders:
	## this is the side Godot draws with cull_back).
	_st.add_index(a)
	_st.add_index(b)
	_st.add_index(c)
	_tri_count += 1


func _tube(points: Array, radii: Array, sides: int, species: int, col: Color, foot_shade: float) -> void:
	## An open tapered tube along points (bark). UV = metres around /
	## metres along, so the bark texture keeps its size. Darker at the
	## very foot (contact shade).
	var rings: Array = []
	var along := 0.0
	for i in points.size():
		var p: Vector3 = points[i]
		var dir: Vector3
		if i == 0:
			dir = (points[1] as Vector3) - p
		elif i == points.size() - 1:
			dir = p - (points[i - 1] as Vector3)
		else:
			dir = (points[i + 1] as Vector3) - (points[i - 1] as Vector3)
		dir = dir.normalized()
		if i > 0:
			along += p.distance_to(points[i - 1])
		var side := Vector3.RIGHT if absf(dir.dot(Vector3.UP)) > 0.9 else Vector3.UP
		var ax := dir.cross(side).normalized()
		var az := dir.cross(ax).normalized()
		var rad: float = radii[i]
		var circ := TAU * rad
		var shade := lerpf(foot_shade, 1.0, clampf(p.y / 1.5, 0.0, 1.0))
		var ring := PackedInt32Array()
		for k in sides + 1:
			var a := float(k) / float(sides) * TAU
			var n := (ax * cos(a) + az * sin(a)).normalized()
			var c := Color(col.r, col.g, col.b, shade)
			ring.append(_add_vertex(p + n * rad, n, c, Vector2(float(k) / float(sides) * maxf(circ, 0.25), along), species, PART_BARK))
		rings.append(ring)
	for i in rings.size() - 1:
		var r0: PackedInt32Array = rings[i]
		var r1: PackedInt32Array = rings[i + 1]
		for k in sides:
			# Counter-clockwise seen from outside (the ring angle turns
			# from ax toward az, the other way round the tube axis).
			_tri(r0[k], r1[k + 1], r1[k])
			_tri(r0[k], r0[k + 1], r1[k + 1])


func _blob(center: Vector3, radii: Vector3, subdiv: int, lump: float, species: int,
		col: Color, crown: Vector3, crown_bottom: float, crown_top: float) -> void:
	## A lumpy leaf clump: an icosphere (subdiv 1 = 80 triangles, 0 = 20)
	## pushed in and out by five random waves. Normals lean toward "away
	## from the crown middle" so the whole crown shades like one soft
	## volume. Colour: tips lighter and a touch yellower, the inside and
	## the underside of the crown darker (COLOR.a).
	var verts: Array = []
	var faces: Array = []
	_icosphere(subdiv, verts, faces)
	var waves: Array = []
	for i in 5:
		waves.append([Vector3(_rng.randf_range(-1, 1), _rng.randf_range(-1, 1), _rng.randf_range(-1, 1)).normalized(),
			_rng.randf_range(2.5, 5.5), _rng.randf_range(0.0, TAU)])
	# Each clump a little lighter or darker, warmer or cooler.
	var clump_tint := _rng.randf_range(0.9, 1.1)
	var clump_warm := _rng.randf_range(-0.04, 0.04)
	var ids := PackedInt32Array()
	for v in verts:
		var d: Vector3 = v
		var bump := 0.0
		for w in waves:
			bump += sin(d.dot(w[0]) * float(w[1]) + float(w[2]))
		bump /= 2.6
		var p := center + Vector3(d.x * radii.x, d.y * radii.y, d.z * radii.z) * (1.0 + lump * bump)
		var n_clump := Vector3(d.x / radii.x, d.y / radii.y, d.z / radii.z).normalized()
		var out := p - crown
		out.y *= 1.3
		var n_vol := out.normalized() if out.length() > 0.05 else n_clump
		var n := n_clump.lerp(n_vol, 0.55).normalized()
		var outward := clampf(0.5 + 0.5 * n_clump.dot(n_vol), 0.0, 1.0)
		var height := clampf((p.y - crown_bottom) / maxf(crown_top - crown_bottom, 0.1), 0.0, 1.0)
		var shade := clampf((0.42 + 0.58 * outward) * lerpf(0.62, 1.0, height) * (0.87 + 0.22 * bump), 0.3, 1.0)
		var tip := clampf(n.y * 0.5 + 0.5, 0.0, 1.0) * outward
		var c := Color(col.r * (0.88 + 0.4 * tip + clump_warm) * clump_tint, col.g * (0.92 + 0.24 * tip) * clump_tint,
			col.b * (0.95 + 0.05 * tip - clump_warm) * clump_tint, shade)
		ids.append(_add_vertex(p, n, c, Vector2.ZERO, species, PART_LEAF))
	for f in faces:
		_tri(ids[f[0]], ids[f[1]], ids[f[2]])


static func _icosphere(subdiv: int, verts: Array, faces: Array) -> void:
	## Unit icosphere: 12 corners / 20 faces, each face split in 4 per
	## level. Faces are counter-clockwise seen from outside.
	var t := (1.0 + sqrt(5.0)) / 2.0
	var base := [
		Vector3(-1, t, 0), Vector3(1, t, 0), Vector3(-1, -t, 0), Vector3(1, -t, 0),
		Vector3(0, -1, t), Vector3(0, 1, t), Vector3(0, -1, -t), Vector3(0, 1, -t),
		Vector3(t, 0, -1), Vector3(t, 0, 1), Vector3(-t, 0, -1), Vector3(-t, 0, 1),
	]
	for v in base:
		verts.append((v as Vector3).normalized())
	var f := [
		[0, 11, 5], [0, 5, 1], [0, 1, 7], [0, 7, 10], [0, 10, 11],
		[1, 5, 9], [5, 11, 4], [11, 10, 2], [10, 7, 6], [7, 1, 8],
		[3, 9, 4], [3, 4, 2], [3, 2, 6], [3, 6, 8], [3, 8, 9],
		[4, 9, 5], [2, 4, 11], [6, 2, 10], [8, 6, 7], [9, 8, 1],
	]
	for level in subdiv:
		var mid := {}
		var nf: Array = []
		for tri in f:
			var m: Array = []
			for e in 3:
				var a: int = tri[e]
				var b: int = tri[(e + 1) % 3]
				var key := Vector2i(mini(a, b), maxi(a, b))
				if not mid.has(key):
					verts.append(((verts[a] as Vector3) + (verts[b] as Vector3)).normalized())
					mid[key] = verts.size() - 1
				m.append(mid[key])
			nf.append([tri[0], m[0], m[2]])
			nf.append([tri[1], m[1], m[0]])
			nf.append([tri[2], m[2], m[1]])
			nf.append([m[0], m[1], m[2]])
		f = nf
	for tri in f:
		faces.append(tri)
