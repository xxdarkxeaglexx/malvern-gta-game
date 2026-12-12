extends Node3D
## Streetscape — South Main St at Page Ave: lane paint, curbs + curb ramps,
## overhead signals + span wires, storefront parapets / recessed entries /
## Art Deco trim, the library's columned entrance, the museum's steep roof +
## dormers + white porch, and selective neon + window glow.
## Everything opaque is merged into ONE vertex-colored ArrayMesh (1 draw
## call); the night-glow faces (signs, window glow, signal lamps) are a
## second unshaded mesh whose brightness ramps with darkness.
## All positions are OSM: road centrelines, building footprints and the
## authenticity class heights (everything 6 m, courthouse + hospital
## main 9 m). The church steeple is NOT built here — buildings_kaykit
## already puts a 2.4 m tower + 2.2 m spire on all 9 churches; the probe
## render checks it reads from the intersection.

const ArtMeshBuilder = preload("res://art_mesh.gd")

const ROAD_HALF := 5.0  # measured: road ribbons run 10 m wide (edges +-5 m)

# Road centrelines near the intersection (local x east, z south).
const MAIN_N := [Vector2(35.9, 58.4), Vector2(31.5, 52.2), Vector2(29.3, 49.3), Vector2(-29.9, -35.4), Vector2(-34.8, -42.3)]
const MAIN_S := [Vector2(-34.8, -42.3), Vector2(-41.1, -50.8), Vector2(-72.8, -93.4), Vector2(-84.6, -109.6), Vector2(-96.2, -125.2), Vector2(-100.9, -131.6), Vector2(-105.2, -137.4)]
const PAGE_E := [Vector2(-34.8, -42.3), Vector2(-25.0, -49.1), Vector2(12.1, -74.5), Vector2(50.1, -101.4), Vector2(57.0, -106.4), Vector2(63.9, -111.3)]
const PAGE_W := [Vector2(-34.8, -42.3), Vector2(-45.4, -34.6), Vector2(-82.2, -7.5), Vector2(-106.0, 9.2), Vector2(-127.4, 24.6), Vector2(-133.9, 29.2)]

# Measured ribbon (road surface) heights at centreline vertices, from the
# roads.glb probe. Unlisted vertices fall back to terrain + 0.20.
const RIBBON_Y := {
	"29.3,49.3": 27.66, "-29.9,-35.4": 25.98, "-41.1,-50.8": 26.07,
	"-72.8,-93.4": 26.47, "-25.0,-49.1": 26.30, "12.1,-74.5": 28.08,
	"50.1,-101.4": 29.53, "63.9,-111.3": 29.63, "-45.4,-34.6": 25.73,
	"-82.2,-7.5": 25.12, "-133.9,29.2": 24.63, "-34.8,-42.3": 26.00,
}

# Storefronts: [key, centroid, height, front_mid, front_len, front_yaw, deco]
# Heights are all 6.0 (authenticity chunk: 1-2 stories; the old 7.0/8.0
# heights belonged to the v2 rule and no longer match the 6 m boxes).
# corner_se: yaw 0.627 is the real Page Ave wall (OSM corners
# (-20.21, -42.86) to (-8.11, -51.62)); the old 1.630 pointed from the
# centroid to the wall middle, turning this front (and its KayKit tiles,
# see tools/fix_page_corner_tiles.py) 57 deg out over the sidewalk.
const STOREFRONTS := [
	["corner_se", Vector2(-1.4, -48.0), 6.0, Vector2(-14.16, -47.24), 14.9, 0.627, false],
	["corner_ne", Vector2(2.9, -34.9), 6.0, Vector2(-7.8, -26.1), 7.2, 2.254, true],
	["corner_nw", Vector2(-30.6, 9.0), 6.0, Vector2(-19.3, 0.1), 5.9, -0.901, false],
	["corner_ne2", Vector2(15.5, -30.4), 6.0, Vector2(24.8, -45.2), 5.9, -0.560, false],
	["retail_s1", Vector2(-26.6, -94.7), 6.0, Vector2(-47.0, -82.2), 17.0, 2.119, false],
	["retail_s2", Vector2(-42.6, -103.3), 6.0, Vector2(-56.2, -95.2), 15.0, 2.104, false],
	["walgreens", Vector2(-101.6, -47.2), 6.0, Vector2(-104.7, -32.4), 39.8, 2.939, false],
	["east_row1", Vector2(16.3, -16.1), 6.0, Vector2(5.7, -7.5), 8.0, 2.250, false],
	["east_row2", Vector2(24.7, -13.4), 6.0, Vector2(9.7, -1.5), 6.5, 2.241, false],
]
# Neon sign faces (selective — small town): [storefront key, color]
const NEON_SIGNS := {
	"corner_se": Color(1.0, 0.60, 0.15),
	"retail_s1": Color(0.15, 0.85, 0.75),
	"walgreens": Color(1.0, 0.15, 0.10),
}

# Library (civic, 6 m): columned entrance on the long north face.
const LIBRARY_CENTROID := Vector2(11.3, -234.8)
const LIBRARY_PORTICO_MID := Vector2(0.1, -242.1)
const LIBRARY_PORTICO_YAW := 0.99
# Museum (civic, 6 m): steep roof cap over the existing gable.
const MUSEUM_CENTROID := Vector2(37.7, -258.7)
const MUSEUM_PORCH_MID := Vector2(32.9, -263.1)
const MUSEUM_PORCH_YAW := 0.828
const MUSEUM_RIDGE_YAW := -2.497
const MUSEUM_HALF_LEN := 7.23
const MUSEUM_HALF_WIDTH := 6.65

# Signal poles at the four corners of the intersection.
const SIGNAL_CORNERS := [Vector2(-27.1, -41.5), Vector2(-35.7, -33.2), Vector2(-33.9, -51.4), Vector2(-42.5, -43.1)]

const C_PAINT_WHITE := Color(0.80, 0.80, 0.75)
const C_PAINT_YELLOW := Color(0.80, 0.65, 0.25)
const C_CURB := Color(0.22, 0.22, 0.23)
const C_BRICK := Color(0.55, 0.25, 0.18)
const C_BRICK_DARK := Color(0.45, 0.30, 0.22)
const C_TAN := Color(0.64, 0.57, 0.48)
const C_CREAM := Color(0.90, 0.85, 0.70)
const C_SLATE := Color(0.38, 0.42, 0.50)
const C_SLATE_BLUE := Color(0.48, 0.56, 0.66)
const C_WHITE := Color(0.92, 0.92, 0.88)
const C_DARK := Color(0.05, 0.05, 0.06)
const C_POLE := Color(0.28, 0.32, 0.30)
const C_WIRE := Color(0.08, 0.08, 0.08)
const C_HEAD := Color(0.10, 0.10, 0.11)
const C_SIGN_TEAL := Color(0.10, 0.45, 0.42)
const C_SIGN_RUST := Color(0.62, 0.22, 0.12)
const C_SIGN_MUSTARD := Color(0.75, 0.58, 0.15)
# (Street-prop colours retired in chunk 2: the hydrant / bins / bench /
# news boxes are KayKit models now — see kaykit_props.gd.)
const C_WINDOW_GLOW := Color(1.0, 0.65, 0.30)

var _sample_height: Callable
var _glow_mat: StandardMaterial3D


## Flat quad on a wall face: `centre` is the quad centre (world), `yaw`
## the wall's yaw, `offset` how proud of the wall it sits (0.05-0.08 m
## clears the GLB wall face without floating visibly). 2 tris.
## Winding: normal ends up along the wall's outward normal.
func _facade_quad(b: ArtMeshBuilder, centre: Vector3, yaw: float,
		w: float, h: float, offset: float, color: Color) -> void:
	var n := _front_normal(yaw)
	var along := _front_along(yaw)
	var up := Vector3.UP
	var c := centre + n * offset
	var a := c + along * (w * 0.5) - up * (h * 0.5)
	var b2 := c - along * (w * 0.5) - up * (h * 0.5)
	var c2 := c - along * (w * 0.5) + up * (h * 0.5)
	var d := c + along * (w * 0.5) + up * (h * 0.5)
	b.add_quad(a, b2, c2, d, color)


func setup(sample_height: Callable) -> void:
	_sample_height = sample_height
	_build()


func set_darkness(d: float) -> void:
	## Night-glow faces: dim sign faces by day, bright at night.
	if _glow_mat == null:
		return
	var glow := clampf((d - 0.30) / 0.70, 0.0, 1.0)
	var g := 0.22 + glow * 1.03
	_glow_mat.albedo_color = Color(g, g, g, 1.0)


func _ribbon_h(p: Vector2) -> float:
	var key := "%.1f,%.1f" % [p.x, p.y]
	if RIBBON_Y.has(key):
		return float(RIBBON_Y[key])
	return _sample_height.call(p.x, p.y) + 0.20


func _build() -> void:
	var opaque := ArtMeshBuilder.new()
	var glow := ArtMeshBuilder.new()
	_paint_roads(opaque)
	_curbs(opaque)
	_signals(opaque, glow)
	_storefronts(opaque, glow)
	# (No _street_props: the hydrant / bins / bench / news boxes are
	# KayKit models now — see kaykit_props.gd, chunk 2.)
	_library(opaque)
	_museum(opaque)
	var opaque_mat := StandardMaterial3D.new()
	opaque_mat.vertex_color_use_as_albedo = true
	opaque_mat.roughness = 0.9
	var mi := MeshInstance3D.new()
	mi.name = "Streetscape"
	mi.mesh = opaque.build()
	mi.material_override = opaque_mat
	add_child(mi)
	print("Streetscape: opaque_tris=%d glow_tris=%d" % [opaque.tri_count(), glow.tri_count()])
	_glow_mat = StandardMaterial3D.new()
	_glow_mat.vertex_color_use_as_albedo = true
	_glow_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_glow_mat.albedo_color = Color(0.22, 0.22, 0.22, 1.0)
	var gi := MeshInstance3D.new()
	gi.name = "NightGlow"
	gi.mesh = glow.build()
	gi.material_override = _glow_mat
	add_child(gi)
	set_darkness(0.0)


# ---------------------------------------------------------------- roads

func _paint_roads(b: ArtMeshBuilder) -> void:
	for poly in [MAIN_N, MAIN_S, PAGE_E, PAGE_W]:
		for i in range(poly.size() - 1):
			var a: Vector2 = poly[i]
			var c: Vector2 = poly[i + 1]
			var seg := c - a
			var length := seg.length()
			if length < 0.5:
				continue
			var dir := seg / length
			var perp := Vector2(-dir.y, dir.x)
			var yaw := atan2(-dir.x, -dir.y)
			var ha := _ribbon_h(a)
			var hc := _ribbon_h(c)
			var mid_y := lerpf(ha, hc, 0.5) + 0.03
			var mid := (a + c) * 0.5
			# Edge lines (solid white, 0.12 m wide) at +-4.6 m.
			for side in [-1.0, 1.0]:
				var off: Vector2 = perp * 4.6 * side
				b.add_box(Vector3(mid.x + off.x, mid_y, mid.y + off.y),
					Vector3(0.12, 0.02, length), yaw, C_PAINT_WHITE)
			# Centre dashes: 3 m dash every 9 m, faded yellow.
			var d := 4.5
			while d < length - 1.5:
				var t := d / length
				var p := a.lerp(c, t)
				var y := lerpf(ha, hc, t) + 0.03
				b.add_box(Vector3(p.x, y, p.y), Vector3(0.15, 0.02, 3.0), yaw, C_PAINT_YELLOW)
				d += 9.0
	# Crosswalks + stop lines at the four approaches (8 m out).
	var ix := Vector2(-34.8, -42.3)
	_crosswalk(b, ix, Vector2(0.58, 0.82))   # Main, north approach
	_crosswalk(b, ix, Vector2(-0.59, -0.80))  # Main, south approach
	_crosswalk(b, ix, Vector2(0.72, -0.69))   # Page, east approach
	_crosswalk(b, ix, Vector2(-0.75, 0.66))   # Page, west approach


func _crosswalk(b: ArtMeshBuilder, ix: Vector2, outward: Vector2) -> void:
	## Zebra bars run ALONG the road, spaced across its 10 m width.
	## `outward` points from the intersection out along the approach.
	var centre := ix + outward * 8.0
	var yaw := atan2(-outward.x, -outward.y)
	var y := _ribbon_h(centre) + 0.03
	var perp := Vector2(-outward.y, outward.x)
	for i in 8:
		var off := perp * (-4.4 + float(i) * 1.26)
		b.add_box(Vector3(centre.x + off.x, y, centre.y + off.y),
			Vector3(0.55, 0.02, 3.0), yaw, C_PAINT_WHITE)
	# Stop line 2 m before the crosswalk (toward the intersection).
	var stop := ix + outward * 5.5
	var sy := _ribbon_h(stop) + 0.03
	b.add_box(Vector3(stop.x, sy, stop.y), Vector3(9.0, 0.02, 0.5), yaw, C_PAINT_WHITE)


func _curbs(b: ArtMeshBuilder) -> void:
	for poly in [MAIN_N, MAIN_S, PAGE_E, PAGE_W]:
		for i in range(poly.size() - 1):
			var a: Vector2 = poly[i]
			var c: Vector2 = poly[i + 1]
			var seg := c - a
			var length := seg.length()
			if length < 0.5:
				continue
			var dir := seg / length
			var perp := Vector2(-dir.y, dir.x)
			var yaw := atan2(-dir.x, -dir.y)
			var mid := (a + c) * 0.5
			var mid_y := lerpf(_ribbon_h(a), _ribbon_h(c), 0.5)
			for side in [-1.0, 1.0]:
				var off: Vector2 = perp * 5.15 * side
				b.add_box(Vector3(mid.x + off.x, mid_y + 0.05, mid.y + off.y),
					Vector3(0.18, 0.16, length), yaw, C_CURB)
	# Curb ramps at the four corners: flat pads where the crosswalks meet
	# the sidewalk.
	for corner in SIGNAL_CORNERS:
		var gy: float = _sample_height.call(corner.x, corner.y)
		var yaw := atan2(-(corner.x + 34.8), -(corner.y + 42.3))
		b.add_box(Vector3(corner.x, gy + 0.05, corner.y),
			Vector3(1.6, 0.08, 2.2), yaw, C_CURB)


# ---------------------------------------------------------------- signals

func _signals(opaque: ArtMeshBuilder, glow: ArtMeshBuilder) -> void:
	var tops: Array[Vector3] = []
	for corner in SIGNAL_CORNERS:
		var gy: float = _sample_height.call(corner.x, corner.y)
		var base := Vector3(corner.x, gy, corner.y)
		opaque.add_prism(base, 0.14, 7.5, 8, 0.0, C_POLE)
		tops.append(base + Vector3(0, 7.5, 0))
	# Span wires across the intersection (NE-SW and NW-SE), with a sag.
	var centre := Vector3(-34.8, _ribbon_h(Vector2(-34.8, -42.3)) + 6.4, -42.3)
	_wire(opaque, tops[0], tops[3], centre)
	_wire(opaque, tops[1], tops[2], centre)
	# Signal heads hang from the wires, offset from the centre so they do
	# not overlap: one over Main (red, facing north), one over Page
	# (green, facing east).
	_signal_head(opaque, glow, centre + Vector3(-2.5, -0.9, 1.5), 0.0, Color(1.0, 0.12, 0.08), 0)
	_signal_head(opaque, glow, centre + Vector3(2.0, -0.9, -2.0), -PI * 0.5, Color(0.15, 0.85, 0.25), 2)


func _wire(b: ArtMeshBuilder, p0: Vector3, p1: Vector3, sag_point: Vector3) -> void:
	var mid := (p0 + p1) * 0.5
	mid.y = sag_point.y
	b.add_beam(p0, mid, 0.03, C_WIRE)
	b.add_beam(mid, p1, 0.03, C_WIRE)


func _signal_head(opaque: ArtMeshBuilder, glow: ArtMeshBuilder, top: Vector3, yaw: float, lit_color: Color, lit_index: int) -> void:
	## Vertical head box, 3 lamps on the face the yaw turns toward
	## traffic; `lit_index` is the one lit (0 = red, 2 = green).
	opaque.add_box(top + Vector3(0, -0.55, 0), Vector3(0.45, 1.1, 0.4), yaw, C_HEAD)
	var n := Vector3(-sin(yaw), 0, -cos(yaw))
	for i in 3:
		var lamp_y := top.y - 0.25 - float(i) * 0.32
		var col := lit_color if i == lit_index else Color(0.25, 0.08, 0.08) if i == 0 else Color(0.08, 0.08, 0.08)
		var face := Vector3(top.x, lamp_y, top.z) + n * 0.21
		glow.add_box(face, Vector3(0.28, 0.28, 0.04), yaw, col)


# ---------------------------------------------------------------- buildings

func _front_normal(yaw: float) -> Vector3:
	return Vector3(-sin(yaw), 0, -cos(yaw))


func _front_along(yaw: float) -> Vector3:
	return Vector3(cos(yaw), 0, -sin(yaw))


func _storefronts(opaque: ArtMeshBuilder, glow: ArtMeshBuilder) -> void:
	for row in STOREFRONTS:
		var key: String = row[0]
		var centroid: Vector2 = row[1]
		var height: float = row[2]
		var front_mid: Vector2 = row[3]
		var front_len: float = row[4]
		var yaw: float = row[5]
		var deco: bool = row[6]
		var base_y: float = _sample_height.call(centroid.x, centroid.y) - 0.4
		var roof_y := base_y + height
		var n := _front_normal(yaw)
		var along := _front_along(yaw)
		var mid := Vector3(front_mid.x, 0, front_mid.y)
		var ground: float = _sample_height.call(front_mid.x, front_mid.y)
		var wall_col := C_BRICK if height >= 6.0 else C_TAN
		# Stepped parapet: tall centre, lower sides, sunk 0.08 into the roof.
		var centre_len := front_len * 0.4
		var side_len := front_len * 0.3
		opaque.add_box(mid + n * 0.0 + Vector3(0, roof_y + 0.47, 0),
			Vector3(centre_len, 1.1, 0.45), yaw, wall_col)
		opaque.add_box(mid + along * (centre_len * 0.5 + side_len * 0.5) + Vector3(0, roof_y + 0.25, 0),
			Vector3(side_len, 0.65, 0.45), yaw, wall_col)
		opaque.add_box(mid - along * (centre_len * 0.5 + side_len * 0.5) + Vector3(0, roof_y + 0.25, 0),
			Vector3(side_len, 0.65, 0.45), yaw, wall_col)
		# (No recessed entry: the KayKit tile has its own door, and the tile
		# front sits 0.12 m proud of the plain box, so an entry at 0.10 m
		# would be buried inside the tile.)
		# Art Deco crown on the corner building (kept: it sits on the roof,
		# above the KayKit tile). The vertical fins are dropped — the middle
		# fin would cover the tile's own door.
		if deco:
			for si in 3:
				var sw := 3.0 - float(si) * 0.8
				opaque.add_box(mid + Vector3(0, roof_y + 1.15 + float(si) * 0.32, 0),
					Vector3(sw, 0.32, 0.5), yaw, C_CREAM)
		# Window glow: two warm ground-floor windows, 0.20 m proud so they
		# sit in front of the KayKit tile face (0.12 m).
		for wi in [-1.0, 1.0]:
			var wpos: Vector3 = mid + along * (front_len * 0.28 * wi) + n * 0.20
			glow.add_box(wpos + Vector3(0, ground + 1.7, 0),
				Vector3(1.3, 1.6, 0.06), yaw, C_WINDOW_GLOW)
		# Selective neon sign face, 0.20 m proud (in front of the tile).
		if NEON_SIGNS.has(key):
			glow.add_box(mid + n * 0.20 + Vector3(0, ground + 3.8, 0),
				Vector3(2.0, 0.55, 0.12), yaw, NEON_SIGNS[key])
		# (No upper-floor window grid: the KayKit tile has its own windows.)
		# Painted sign band for storefronts without a neon face: a flat
		# coloured rectangle only — no legible text without textures.
		# 0.20 m proud, in front of the KayKit tile face (0.12 m).
		if not NEON_SIGNS.has(key):
			var sign_cols := [C_SIGN_TEAL, C_SIGN_RUST, C_SIGN_MUSTARD, C_CREAM, C_BRICK_DARK]
			var sign_col: Color = sign_cols[absi(hash(key)) % sign_cols.size()]
			_facade_quad(opaque, mid + Vector3(0, ground + 3.8, 0), yaw, 2.4, 0.55, 0.20, sign_col)


func _library(opaque: ArtMeshBuilder) -> void:
	## Columned entrance on the long north face: brick steps + platform,
	## four cream columns, flat slab with a dark underside, pediment.
	var yaw := LIBRARY_PORTICO_YAW
	var mid := Vector3(LIBRARY_PORTICO_MID.x, 0, LIBRARY_PORTICO_MID.y)
	var n := _front_normal(yaw)
	var along := _front_along(yaw)
	var ground: float = _sample_height.call(mid.x, mid.z)
	# Steps: three, each set back 0.35 m.
	for i in 3:
		var step_y := ground + 0.11 + float(i) * 0.22
		opaque.add_box(mid + n * (1.55 - float(i) * 0.35) + Vector3(0, step_y, 0),
			Vector3(5.0, 0.22, 0.55), yaw, C_BRICK)
	# Platform + columns + slab + pediment.
	var plat_y := ground + 0.68
	opaque.add_box(mid + n * 0.8 + Vector3(0, plat_y, 0),
		Vector3(5.0, 0.25, 1.9), yaw, C_BRICK)
	for sx in [-1.0, 1.0]:
		for sz in [0.25, 1.55]:
			var col_pos: Vector3 = mid + along * (sx * 2.1) + n * sz + Vector3(0, plat_y + 0.12, 0)
			opaque.add_prism(col_pos, 0.16, 3.4, 8, 0.0, C_CREAM)
	var slab_y := plat_y + 0.12 + 3.4 + 0.12
	opaque.add_box_dark_under(mid + n * 0.9 + Vector3(0, slab_y, 0),
		Vector3(5.6, 0.25, 2.3), yaw, C_CREAM, C_DARK)
	opaque.add_gable(mid + n * 0.9 + Vector3(0, slab_y + 0.12, 0), yaw,
		2.8, 1.15, slab_y + 0.25, slab_y + 1.25, C_CREAM, C_CREAM)


func _museum(opaque: ArtMeshBuilder) -> void:
	## Steep slate-blue roof cap over the existing gable (same OBB, steeper
	## pitch, higher ridge — it fully encloses the old roof), two dormers
	## on the north slope, white porch + brick steps on the north face.
	var base_y: float = _sample_height.call(MUSEUM_CENTROID.x, MUSEUM_CENTROID.y) - 0.4
	var centre := Vector3(MUSEUM_CENTROID.x, base_y, MUSEUM_CENTROID.y)
	opaque.add_gable(centre, MUSEUM_RIDGE_YAW, MUSEUM_HALF_LEN, MUSEUM_HALF_WIDTH,
		base_y + 6.03, base_y + 10.0, C_SLATE, C_SLATE_BLUE)
	# Dormers on the north slope (slope normal (-0.60, -0.80) in xz).
	var ridge_dir := Vector3(-0.80, 0, 0.60)
	var slope_n := Vector3(-0.60, 0, -0.80)
	for s in [-1.0, 1.0]:
		var dpos: Vector3 = centre + ridge_dir * (s * 3.0) + slope_n * 2.9
		var dy := base_y + 6.0 + 4.0 * (1.0 - 2.9 / MUSEUM_HALF_WIDTH)
		# Dormer ridge runs DOWN the slope, perpendicular to the main ridge.
		var dorm_yaw := MUSEUM_RIDGE_YAW + PI * 0.5
		opaque.add_box(Vector3(dpos.x, dy + 0.4, dpos.z),
			Vector3(1.5, 1.2, 1.3), dorm_yaw, C_WHITE)
		opaque.add_gable(Vector3(dpos.x, dy + 1.0, dpos.z), dorm_yaw,
			0.85, 0.75, dy + 1.0, dy + 1.55, C_SLATE, C_SLATE_BLUE)
	# White porch on the north face + brick steps.
	var yaw := MUSEUM_PORCH_YAW
	var mid := Vector3(MUSEUM_PORCH_MID.x, 0, MUSEUM_PORCH_MID.y)
	var n := _front_normal(yaw)
	var along := _front_along(yaw)
	var ground: float = _sample_height.call(mid.x, mid.z)
	opaque.add_box(mid + n * 1.0 + Vector3(0, ground + 0.12, 0),
		Vector3(3.6, 0.25, 2.0), yaw, C_WHITE)
	for sx in [-1.0, 1.0]:
		for sz in [0.25, 1.75]:
			var col_pos: Vector3 = mid + along * (sx * 1.55) + n * sz + Vector3(0, ground + 0.25, 0)
			opaque.add_prism(col_pos, 0.13, 2.7, 8, 0.0, C_WHITE)
	var slab_y := ground + 0.25 + 2.7 + 0.10
	opaque.add_box_dark_under(mid + n * 1.0 + Vector3(0, slab_y, 0),
		Vector3(4.0, 0.20, 2.4), yaw, C_WHITE, C_DARK)
	for i in 3:
		var step_y := ground + 0.09 + float(i) * 0.18
		opaque.add_box(mid + n * (2.35 - float(i) * 0.30) + Vector3(0, step_y, 0),
			Vector3(3.0, 0.18, 0.45), yaw, C_BRICK)
