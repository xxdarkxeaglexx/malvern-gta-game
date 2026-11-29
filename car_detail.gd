extends RefCounted
## Car detail (cars graphics chunk) — dark glass, grille, bumpers,
## wheel hubs (ONE shaded vertex-coloured mesh, "CarDetail") +
## headlight / taillight quads (ONE unshaded vertex-coloured mesh,
## "CarLights") for every car in the game.
## Cost: +2 draws per car — but car.gd folds its two headlight lens
## quads into CarLights, so car.gd cars stay at 7 draws and police
## cars go 7 -> 9 (light bar untouched). No new lights, no new
## textures: the glass/trim/hubs share one shaded material, the lamps
## one unshaded material whose albedo set_headlights() scales
## (0.25 = housings by day, 1.25 = lit at night).
##
## Geometry is MEASURED from the KayKit GLTF bodies (not guessed):
## body X +/-0.94 m, cabin beltline y 0.905, roof y 1.58; the cabin
## sides taper inward as they rise (half-width 0.80 m at the beltline,
## 0.63 m at the roof), so the side glass is tilted 0.30 rad to follow
## the slope. Windshield (all kinds, one trapezoid facet): top edge
## (y 1.580, z -0.36, half-width 0.549) to bottom edge (y 0.896,
## z -0.707, half-width 0.752). Rear window per kind (trapezoids):
## sedan/taxi/police is a near-vertical rear panel, top (1.580,
## +1.067, 0.599) to bottom (0.905, +1.17, 0.847); hatchback top
## (1.577, +1.305, 0.549) to bottom (0.896, +1.634, 0.747); wagon
## top (1.577, +1.652, 0.549) to bottom (0.896, +1.98, 0.747).
## All glass sits proud of the atlas surfaces so it never z-fights
## (windshield 0.05 m — its frame sticks out 0.032 m past the facet;
## rear window and side glass 0.025 m). Front is -Z (the KayKit body
## is yawed 180 degrees in kaykit_car.gd).

const ArtMeshBuilder = preload("res://art_mesh.gd")

const GLASS := Color(0.03, 0.04, 0.05)   # near-black tinted glass
const TRIM := Color(0.15, 0.15, 0.16)    # charcoal grille / bumpers
const HUB := Color(0.62, 0.63, 0.65)     # silver wheel hubs
const HEADLIGHT := Color(0.98, 0.93, 0.78)  # pale warm white
const TAILLIGHT := Color(1.0, 0.08, 0.08)   # red

# Per kind: rear window top edge [y, z, half-width], bottom edge
# [y, z, half-width], and the side-glass rear panel end Z.
# (The windshield is the same trapezoid on every kind.)
const KINDS := {
	"sedan": {"rt": [1.580, 1.067, 0.599], "rb": [0.905, 1.17, 0.847], "sre": 1.01},
	"taxi": {"rt": [1.580, 1.067, 0.599], "rb": [0.905, 1.17, 0.847], "sre": 1.01},
	"police": {"rt": [1.580, 1.067, 0.599], "rb": [0.905, 1.17, 0.847], "sre": 1.01},
	"hatchback": {"rt": [1.577, 1.305, 0.549], "rb": [0.896, 1.634, 0.747], "sre": 1.24},
	"stationwagon": {"rt": [1.577, 1.652, 0.549], "rb": [0.896, 1.98, 0.747], "sre": 1.59},
}
# Windshield top / bottom edges [y, z, half-width] (shared front).
const WS_TOP := [1.580, -0.36, 0.549]
const WS_BOTTOM := [0.896, -0.707, 0.752]

const WHEEL_X := 0.792
const WHEEL_Y := 0.324
const WHEEL_Z_FRONT := -1.103
const WHEEL_Z_REAR := 1.152


static func kind_from_path(scene_path: String) -> String:
	if "police" in scene_path:
		return "police"
	if "taxi" in scene_path:
		return "taxi"
	if "stationwagon" in scene_path:
		return "stationwagon"
	if "hatchback" in scene_path:
		return "hatchback"
	return "sedan"


## Build both detail meshes under `parent` (a car root, front = -Z)
## and return {"detail": MeshInstance3D, "lights": MeshInstance3D,
## "lights_mat": StandardMaterial3D, "kind": String}.
static func add_car_detail(parent: Node3D, scene_path: String) -> Dictionary:
	var kind: String = kind_from_path(scene_path)
	var k: Dictionary = KINDS.get(kind, KINDS["sedan"])
	var rt: Array = k["rt"]
	var rb: Array = k["rb"]
	var side_rear_end: float = k["sre"]

	var detail := ArtMeshBuilder.new()
	var lights := ArtMeshBuilder.new()

	# --- glass: windshield + rear window as trapezoids (the facets
	# taper — wider at the bottom — so a rectangle would either poke
	# past the roof or leave the corners bare), then side windows
	# (2 per side, with a pillar gap between them).
	# The windshield sits 0.05 proud: the A-pillar / roof-lip frame
	# around it sticks out 0.032 m past the main facet, so 0.025
	# (which clears the rear window fine) leaves the windshield
	# buried behind the frame — proven by a magenta test, where the
	# prism only showed at 0.15. 0.05 clears the frame and still
	# reads flush at game distance.
	_add_trap_prism(detail, [
		Vector3(WS_TOP[2], WS_TOP[0], WS_TOP[1]),
		Vector3(-WS_TOP[2], WS_TOP[0], WS_TOP[1]),
		Vector3(-WS_BOTTOM[2], WS_BOTTOM[0], WS_BOTTOM[1]),
		Vector3(WS_BOTTOM[2], WS_BOTTOM[0], WS_BOTTOM[1]),
	], 0.03, GLASS, 0.05)
	_add_trap_prism(detail, [
		Vector3(rt[2], rt[0], rt[1]),
		Vector3(-rt[2], rt[0], rt[1]),
		Vector3(-rb[2], rb[0], rb[1]),
		Vector3(rb[2], rb[0], rb[1]),
	], 0.03, GLASS, 0.025)
	for sx in [-1.0, 1.0]:
		var tilt := Basis(Vector3(0, 0, 1), 0.30 * sx)
		# Front door window, then rear door window, with a pillar
		# gap between them (the B-pillar reads as body colour).
		_add_oriented_box(detail, Vector3(0.745 * sx, 1.22, -0.01),
			Vector3(0.03, 0.55, 0.58), tilt, GLASS)
		var rear_len: float = side_rear_end - 0.40
		_add_oriented_box(detail, Vector3(0.745 * sx, 1.22, 0.40 + rear_len * 0.5),
			Vector3(0.03, 0.55, rear_len), tilt, GLASS)

	# --- trim: grille + bumpers.
	_add_box(detail, Vector3(0, 0.62, -2.135), Vector3(0.9, 0.22, 0.04), TRIM)
	_add_box(detail, Vector3(0, 0.30, -2.145), Vector3(1.75, 0.18, 0.05), TRIM)
	_add_box(detail, Vector3(0, 0.30, 2.145), Vector3(1.75, 0.18, 0.05), TRIM)

	# --- wheel hubs: flat discs on the spin axis, so they read the
	# same spinning or not — they stay static children of the car
	# root instead of riding the wheel pivots (no extra draws).
	for wx in [-WHEEL_X, WHEEL_X]:
		for wz in [WHEEL_Z_FRONT, WHEEL_Z_REAR]:
			var side: float = signf(wx)
			_add_disc_x(detail, Vector3(side * 0.945, WHEEL_Y, wz), 0.16, 0.03, HUB)

	# --- lamps: headlight quads face -Z, taillight quads face +Z.
	# Winding verified by cross product (see _add_lamp_quad).
	for hx in [-0.6, 0.6]:
		_add_lamp_quad(lights, Vector3(hx, 0.75, -2.16), 0.30, 0.16, -1.0, HEADLIGHT)
		_add_lamp_quad(lights, Vector3(hx, 0.75, 2.16), 0.30, 0.14, 1.0, TAILLIGHT)

	var det_mat := StandardMaterial3D.new()
	det_mat.vertex_color_use_as_albedo = true
	det_mat.albedo_color = Color(1, 1, 1, 1)
	det_mat.roughness = 0.45
	det_mat.metallic = 0.25
	var det_mi := MeshInstance3D.new()
	det_mi.name = "CarDetail"
	det_mi.mesh = detail.build()
	det_mi.material_override = det_mat
	parent.add_child(det_mi)

	var lig_mat := StandardMaterial3D.new()
	lig_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	lig_mat.vertex_color_use_as_albedo = true
	lig_mat.albedo_color = Color(0.25, 0.25, 0.25, 1.0)  # day: housings
	var lig_mi := MeshInstance3D.new()
	lig_mi.name = "CarLights"
	lig_mi.mesh = lights.build()
	lig_mi.material_override = lig_mat
	parent.add_child(lig_mi)

	return {"detail": det_mi, "lights": lig_mi, "lights_mat": lig_mat, "kind": kind}


## Axis-aligned box (yaw 0) — thin wrapper over the builder.
static func _add_box(builder, center: Vector3, size: Vector3, color: Color) -> void:
	builder.add_box(center, size, 0.0, color)


## Box with an arbitrary Basis (rotation). Same face winding as
## art_mesh.add_box (verified outward there).
static func _add_oriented_box(builder, center: Vector3, size: Vector3, basis: Basis, color: Color) -> void:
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
	builder.add_quad(c[4], c[7], c[6], c[5], color)
	builder.add_quad(c[0], c[1], c[2], c[3], color)
	builder.add_quad(c[1], c[0], c[4], c[5], color)
	builder.add_quad(c[3], c[2], c[6], c[7], color)
	builder.add_quad(c[0], c[3], c[7], c[4], color)
	builder.add_quad(c[2], c[1], c[5], c[6], color)


## Thin trapezoid prism (a tapered glass panel): `corners` are the
## four corners in perimeter order (top +X, top -X, bottom -X,
## bottom +X), lying on the atlas surface. The front face sits
## `proud` metres out from the surface along the outward normal
## (the normal is found from the corners and flipped to face away
## from the car's centre, so the caller never has to get the winding
## right); the prism is `thickness` deep, its back just inside the
## body. The side faces read as the glass edge / rubber seal.
static func _add_trap_prism(builder, corners: Array, thickness: float, color: Color, proud: float = 0.025) -> void:
	var c: Array = corners.duplicate()
	var center: Vector3 = (c[0] + c[1] + c[2] + c[3]) * 0.25
	var n: Vector3 = ((c[1] - c[0]).cross(c[3] - c[0])).normalized()
	if n.dot(center - Vector3(0, 0.8, 0)) < 0.0:
		c = [c[0], c[3], c[2], c[1]]
		n = -n
	var front: Array = []
	var back: Array = []
	for i in 4:
		front.append(c[i] + n * proud)
		back.append(c[i] + n * (proud - thickness))
	builder.add_quad(front[0], front[1], front[2], front[3], color)
	builder.add_quad(back[3], back[2], back[1], back[0], color)
	for i in 4:
		var j := (i + 1) % 4
		builder.add_quad(front[j], front[i], back[i], back[j], color)


## Flat lamp quad at `center`, facing -Z (facing = -1, headlights) or
## +Z (facing = +1, taillights). Winding checked: (b-a)x(c-a) is
## (0,0,-w*h) for facing -1 and (0,0,+w*h) for facing +1.
static func _add_lamp_quad(builder, center: Vector3, w: float, h: float, facing: float, color: Color) -> void:
	var hw := w * 0.5
	var hh := h * 0.5
	var cx: float = center.x
	var cy: float = center.y
	var cz: float = center.z
	if facing < 0.0:
		builder.add_quad(
			Vector3(cx + hw, cy - hh, cz), Vector3(cx - hw, cy - hh, cz),
			Vector3(cx - hw, cy + hh, cz), Vector3(cx + hw, cy + hh, cz), color)
	else:
		builder.add_quad(
			Vector3(cx - hw, cy - hh, cz), Vector3(cx + hw, cy - hh, cz),
			Vector3(cx + hw, cy + hh, cz), Vector3(cx - hw, cy + hh, cz), color)


## Flat disc whose axis is X (a wheel hub), centred on the wheel spin
## axis. 12 segments; cap + side windings checked by cross product
## (right cap normal +X, left cap -X, sides radial-out).
static func _add_disc_x(builder, center: Vector3, radius: float, thickness: float, color: Color) -> void:
	var hx := thickness * 0.5
	var n := 12
	var ring_l: Array[Vector3] = []
	var ring_r: Array[Vector3] = []
	for i in n:
		var a := TAU * float(i) / float(n)
		var y := cos(a) * radius
		var z := sin(a) * radius
		ring_l.append(center + Vector3(-hx, y, z))
		ring_r.append(center + Vector3(hx, y, z))
	var cl := center + Vector3(-hx, 0, 0)
	var cr := center + Vector3(hx, 0, 0)
	for i in n:
		var j := (i + 1) % n
		builder.add_quad(ring_l[i], ring_l[j], ring_r[j], ring_r[i], color)
		builder.add_triangle(cl, ring_l[j], ring_l[i], color)
		builder.add_triangle(cr, ring_r[i], ring_r[j], color)
