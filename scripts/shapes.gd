class_name Shapes
extends RefCounted
## Procedural meshes for parts. A "solid" is a Dictionary from parse_solid():
## {shape, axis, size, position, rotation, profile, profile_end, path, wire_d, turns, revolve,
## corner_radius, edge_radius}, in mm. Meshes are centred on the solid in its axis orientation
## (rotation and position are applied by the caller). With `welded`, meshes carry positions only
## and share vertices, so CSG can combine them.

const SHAPES := ["lathe", "extrusion", "loft", "sweep", "helix", "rounded_box", "box", "sphere",
	"cylinder", "tube", "capsule", "cone", "torus"]
const SPATIAL_KINDS := ["assembly", "part"]
const SMOOTH_ANGLE := 35.0
const BAND_STEPS := 4
const MAX_POINTS := 64
const MAX_PATH_POINTS := 128
const MAX_FEATURES := 12
const MAX_COPIES := 64
const FILLET_STEPS := 6
const SWEEP_SIDES := 16


static func handles(node: ExplorerNode) -> bool:
	return node.kind in SPATIAL_KINDS or node.geo_script != "" or not node.cad_tris.is_empty()


# --- Parsing ------------------------------------------------------------------

## A vector from [x, y, z] or {x, y, z}.
static func vec(d) -> Vector3:
	if d is Array:
		return Vector3(float(d[0]) if d.size() > 0 else 0.0, float(d[1]) if d.size() > 1 else 0.0, float(d[2]) if d.size() > 2 else 0.0)
	if not d is Dictionary:
		return Vector3.ZERO
	return Vector3(float(d.get("x", 0.0)), float(d.get("y", 0.0)), float(d.get("z", 0.0)))


static func _points(arr) -> PackedVector3Array:
	var out := PackedVector3Array()
	if not arr is Array:
		return out
	for pt in arr.slice(0, MAX_POINTS):
		if pt is Dictionary:
			out.append(Vector3(float(pt.get("x", 0.0)), float(pt.get("y", 0.0)), maxf(0.0, float(pt.get("r", 0.0)))))
		elif pt is Array and pt.size() >= 2:
			out.append(Vector3(float(pt[0]), float(pt[1]), maxf(0.0, float(pt[2])) if pt.size() > 2 else 0.0))
	return out


## Normalizes a JSON solid (a part body or a feature).
static func parse_solid(c: Dictionary) -> Dictionary:
	var shape := str(c.get("shape", "box"))
	if not shape in SHAPES:
		shape = "box"
	var size := vec(c.get("size_mm", {})).abs()
	if size.length() < 0.001:
		size = Vector3.ONE * 10.0
	size = size.max(Vector3.ONE * size[size.max_axis_index()] * 0.02)
	var path := PackedVector3Array()
	var raw_path = c.get("path_mm", [])
	if raw_path is Array:
		for v in raw_path.slice(0, MAX_PATH_POINTS):
			path.append(vec(v))
	var revolve := float(c.get("revolve_deg", 360.0))
	return {
		"shape": shape,
		"axis": str(c.get("axis", "y")),
		"size": size,
		"position": vec(c.get("position_mm", {})),
		"rotation": vec(c.get("rotation_deg", {})),
		"profile": _points(c.get("profile", [])),
		"profile_end": _points(c.get("profile_end", [])),
		"path": path,
		"wire_d": maxf(0.0, float(c.get("wire_diameter_mm", 0.0))),
		"turns": maxf(0.0, float(c.get("turns", 0.0))),
		"revolve": 360.0 if revolve <= 0.0 or revolve > 360.0 else revolve,
		"corner_radius": maxf(0.0, float(c.get("corner_radius_mm", 0.0))),
		"edge_radius": maxf(0.0, float(c.get("edge_radius_mm", 0.0))),
	}


static func parse_feature(f: Dictionary) -> Dictionary:
	var pattern := {
		"type": str(f.get("pattern", "none")) if f.get("pattern") is String else "none",
		"count": clampi(int(f.get("pattern_count", 1)), 1, MAX_COPIES),
		"step": vec(f.get("pattern_vector_mm", [])),
		"axis": str(f.get("pattern_axis", "y")),
		"center": vec(f.get("pattern_vector_mm", [])),
		"angle": float(f.get("pattern_angle_deg", 360.0)),
	}
	# Earlier responses nested the pattern as an object.
	if f.get("pattern") is Dictionary:
		var p: Dictionary = f.pattern
		pattern = {
			"type": str(p.get("type", "none")),
			"count": clampi(int(p.get("count", 1)), 1, MAX_COPIES),
			"step": vec(p.get("step_mm", {})),
			"axis": str(p.get("axis", "y")),
			"center": vec(p.get("center_mm", {})),
			"angle": float(p.get("angle_deg", 360.0)),
		}
	return {"op": "subtract" if str(f.get("op", "add")) == "subtract" else "add", "solid": parse_solid(f), "pattern": pattern}


# --- Parts --------------------------------------------------------------------

## Visual and collision for a spatial part: {visual: Node3D, shape: Shape3D, shape_offset: Vector3}.
## `s` converts mm to world units.
static func build_part(node: ExplorerNode, s: float, mat: Material) -> Dictionary:
	if not node.cad_tris.is_empty():
		var cad_mesh := mesh_from_triangles(node.cad_tris, s)
		var mi := MeshInstance3D.new()
		mi.mesh = cad_mesh
		mi.material_override = mat
		return {"visual": mi, "shape": cad_mesh.create_trimesh_shape()}
	if node.geo_script != "" and node.data.get("script_lang", "script") == "script":
		var res := GeoScript.new().build(node.geo_script, s, mat)
		if res.error == "":
			var box := BoxShape3D.new()
			box.size = (res.aabb as AABB).size.max(Vector3.ONE * 0.001)
			return {"visual": CsgSmoother.wrap(res.node, mat), "shape": box, "shape_offset": (res.aabb as AABB).get_center()}
		node.data["script_error"] = res.error
	var solid := node.solid()
	var mesh := mesh_for(solid, s, false)
	var col := mesh.create_trimesh_shape()
	if node.features.is_empty():
		var mi := MeshInstance3D.new()
		mi.mesh = mesh
		mi.material_override = mat
		return {"visual": mi, "shape": col}
	var csg := CSGMesh3D.new()
	csg.mesh = mesh_for(solid, s, true)
	csg.material = mat
	# Adds first, so holes also cut through added features.
	for pass_op in ["add", "subtract"]:
		for f in node.features.slice(0, MAX_FEATURES):
			if f.op != pass_op:
				continue
			var fmesh := mesh_for(f.solid, s, true)
			var local := solid_transform(f.solid, s)
			for t in pattern_transforms(f.pattern, s):
				var piece := CSGMesh3D.new()
				piece.mesh = fmesh
				piece.material = mat
				piece.transform = t * local
				piece.operation = CSGShape3D.OPERATION_SUBTRACTION if pass_op == "subtract" else CSGShape3D.OPERATION_UNION
				csg.add_child(piece)
	return {"visual": CsgSmoother.wrap(csg, mat), "shape": col}


static func rotation_basis(deg: Vector3) -> Basis:
	return Basis(Vector3.BACK, deg_to_rad(deg.z)) * Basis(Vector3.UP, deg_to_rad(deg.y)) * Basis(Vector3.RIGHT, deg_to_rad(deg.x))


static func solid_transform(solid: Dictionary, s: float) -> Transform3D:
	return Transform3D(rotation_basis(solid.rotation), solid.position * s)


## One transform per copy of a patterned feature (identity alone when there is no pattern).
static func pattern_transforms(p: Dictionary, s: float) -> Array[Transform3D]:
	var out: Array[Transform3D] = []
	var n: int = p.count
	match p.type:
		"linear":
			for i in n:
				out.append(Transform3D(Basis.IDENTITY, p.step * s * i))
		"circular":
			var full := absf(absf(p.angle) - 360.0) < 0.01
			var step := deg_to_rad(p.angle) / (n if full or n < 2 else n - 1)
			var c: Vector3 = p.center * s
			for i in n:
				var b := Basis(Visuals.axis_vector(p.axis), step * i)
				out.append(Transform3D(b, c - b * c))
	if out.is_empty():
		out.append(Transform3D.IDENTITY)
	return out


# --- Solids -------------------------------------------------------------------

static func mesh_for(solid: Dictionary, s: float, welded: bool) -> ArrayMesh:
	var size: Vector3 = solid.size * s
	var axis: String = solid.axis
	var dir := Visuals.axis_vector(axis)
	var ai := dir.abs().max_axis_index()
	var along := size[ai]
	var across := 0.0
	for i in 3:
		if i != ai:
			across = maxf(across, size[i])
	var plane := _plane_extent(size, ai)
	var segs := clampi(int(24 + 18 * size[size.max_axis_index()]), 24, 96)
	var er: float = solid.edge_radius * s
	match solid.shape:
		"extrusion":
			var outline := _fit(_clean(solid.profile, false), plane, false)
			if outline.size() < 3:
				outline = _fit(PackedVector3Array([Vector3(-1, -1, 0), Vector3(1, -1, 0), Vector3(1, 1, 0), Vector3(-1, 1, 0)]), plane, false)
			return extrusion(outline, along, axis, er, welded)
		"loft":
			var a := _clean(solid.profile, false)
			var b := _clean(solid.profile_end, false)
			if a.size() < 3:
				a = _circle(1.0, 1.0, 24)
			if b.size() < 3:
				b = a
			var fitted := _fit_pair(a, b, plane)
			return loft(fitted[0], fitted[1], along, axis, welded)
		"box", "rounded_box":
			return rounded_box(size, maxf(solid.corner_radius * s, er), welded)
		"sweep":
			var path := PackedVector3Array()
			for p in solid.path:
				path.append(p * s)
			var d: float = solid.wire_d * s if solid.wire_d > 0.0 else minf(size.x, minf(size.y, size.z))
			return sweep(path, d * 0.5, true, welded)
		"helix":
			var wire: float = solid.wire_d * s if solid.wire_d > 0.0 else across * 0.1
			return helix(along, across, solid.turns if solid.turns > 0.0 else 5.0, wire, axis, welded)
	var prof := PackedVector3Array()
	var h := along * 0.5
	var r := across * 0.5
	match solid.shape:
		"lathe":
			prof = _fit(_clean(solid.profile, true), Vector2(r, along), true)
			if prof.size() < 3:
				prof = PackedVector3Array([Vector3(0, -h, 0), Vector3(r, -h, er), Vector3(r, h, er), Vector3(0, h, 0)])
			elif er > 0.0:
				for i in prof.size():
					if prof[i].x > r * 1e-3 and prof[i].z == 0.0:
						prof[i].z = er
		"cone":
			prof = PackedVector3Array([Vector3(0, -h, 0), Vector3(r, -h, er), Vector3(0, h, 0)])
		"tube":
			var ri := r * 0.78
			prof = PackedVector3Array([Vector3(ri, -h, er), Vector3(r, -h, er), Vector3(r, h, er), Vector3(ri, h, er)])
		"sphere":
			for i in 17:
				var a := deg_to_rad(-90.0 + 180.0 * i / 16.0)
				prof.append(Vector3(r * cos(a), h * sin(a), 0))
		"capsule":
			var cr := minf(r, h)
			for i in 9:
				var a := deg_to_rad(-90.0 + 90.0 * i / 8.0)
				prof.append(Vector3(cr * cos(a), -(h - cr) + cr * sin(a), 0))
			for i in 9:
				var a := deg_to_rad(90.0 * i / 8.0)
				prof.append(Vector3(cr * cos(a), (h - cr) + cr * sin(a), 0))
		"torus":
			var rt := minf(h, r * 0.5)
			for i in 20:
				var a := TAU * i / 20.0
				prof.append(Vector3(r - rt + rt * cos(a), rt * sin(a), 0))
		_:  # cylinder
			prof = PackedVector3Array([Vector3(0, -h, 0), Vector3(r, -h, er), Vector3(r, h, er), Vector3(0, h, 0)])
	var revolve: float = solid.revolve if solid.shape == "lathe" else 360.0
	return lathe(prof, Visuals.axis_basis(axis), revolve, segs, welded)


## Revolves a closed (radius, height[, fillet]) outline around +Y, then rotates it onto `rot`.
## A partial revolve gets flat end caps.
static func lathe(profile: PackedVector3Array, rot: Basis, revolve_deg: float, segs: int, welded: bool) -> ArrayMesh:
	var p := _ccw(_fillet(profile, true))
	if p.size() < 3:
		p = PackedVector2Array([Vector2(0, -0.5), Vector2(0.5, -0.5), Vector2(0.5, 0.5), Vector2(0, 0.5)])
	var full := revolve_deg >= 359.99
	var span := deg_to_rad(revolve_deg)
	var rings := segs if full else maxi(2, ceili(segs * revolve_deg / 360.0))
	var dirs: Array[Vector3] = []
	for k in rings + (0 if full else 1):
		var a := span * k / rings
		dirs.append(Vector3(cos(a), 0, sin(a)))
	var corner := _corner_normals(p)
	var extent := 0.0
	for pt in p:
		extent = maxf(extent, absf(pt.x))
	var eps := extent * 1e-4
	var st := _begin()
	var n := p.size()
	for i in n:
		var a := p[i]
		var b := p[(i + 1) % n]
		if a.x < eps and b.x < eps:
			continue
		var na: Vector2 = corner[i][0]
		var nb: Vector2 = corner[i][1]
		var edge_n := _edge_normal(a, b)
		for k in rings:
			var c0 := dirs[k]
			var c1 := dirs[(k + 1) % dirs.size()]
			var a0 := rot * _rev(a, c0)
			var a1 := rot * _rev(a, c1)
			var b0 := rot * _rev(b, c0)
			var b1 := rot * _rev(b, c1)
			var hint := rot * _rev_n(edge_n, (c0 + c1).normalized())
			var n_a0 := rot * _rev_n(na, c0)
			var n_a1 := rot * _rev_n(na, c1)
			var n_b0 := rot * _rev_n(nb, c0)
			var n_b1 := rot * _rev_n(nb, c1)
			if a.x >= eps:
				_tri(st, [a0, a1, b1], [n_a0, n_a1, n_b1], hint, welded)
			if b.x >= eps:
				_tri(st, [a0, b1, b0], [n_a0, n_b1, n_b0], hint, welded)
	if not full:
		var tris := Geometry2D.triangulate_polygon(p)
		var ends := [[dirs[0], Vector3(0, 0, -1)], [dirs[-1], Vector3(-sin(span), 0, cos(span))]]
		for e in ends:
			var c: Vector3 = e[0]
			var cap_n: Vector3 = rot * e[1]
			for t in range(0, tris.size(), 3):
				var v: Array = []
				for j in 3:
					v.append(rot * _rev(p[tris[t + j]], c))
				_tri(st, v, [cap_n, cap_n, cap_n], cap_n, welded)
	return _commit(st, welded)


## Extrudes a closed outline (u, v[, fillet]) along `axis`; (u, v) map to the other two axes in
## X, Y, Z order. `edge_r` rounds the edges where the walls meet the end faces.
static func extrusion(outline: PackedVector3Array, height: float, axis: String, edge_r: float, welded: bool) -> ArrayMesh:
	var ai := Visuals.axis_vector(axis).abs().max_axis_index()
	var p := _ccw(_fillet(outline, false))
	var tris := Geometry2D.triangulate_polygon(p)
	if tris.is_empty():
		p = _ccw(Geometry2D.convex_hull(p).slice(0, -1))
		tris = Geometry2D.triangulate_polygon(p)
	var half := height * 0.5
	var lo := p[0]
	var hi := p[0]
	for pt in p:
		lo = lo.min(pt)
		hi = hi.max(pt)
	var r := clampf(edge_r, 0.0, minf(half * 0.95, minf(hi.x - lo.x, hi.y - lo.y) * 0.25))
	# Rings from the top face down to the bottom face: [inset, height, axial normal component].
	var rings: Array = []
	if r > 0.0:
		for k in BAND_STEPS + 1:
			var phi := PI * 0.5 * k / BAND_STEPS
			rings.append([r * (1.0 - sin(phi)), half - r + r * cos(phi), cos(phi)])
		for k in range(BAND_STEPS, -1, -1):
			var phi := PI * 0.5 * k / BAND_STEPS
			rings.append([r * (1.0 - sin(phi)), -(half - r) - r * cos(phi), -cos(phi)])
	else:
		rings = [[0.0, half, 0.0], [0.0, -half, 0.0]]
	var corner := _corner_normals(p)
	var outlines: Array[PackedVector2Array] = []
	for ring in rings:
		outlines.append(_inset(p, ring[0]))
	var st := _begin()
	var n := p.size()
	for k in rings.size() - 1:
		var r0: Array = rings[k]
		var r1: Array = rings[k + 1]
		var o0 := outlines[k]
		var o1 := outlines[k + 1]
		for i in n:
			var j := (i + 1) % n
			var na: Vector2 = corner[i][0]
			var nb: Vector2 = corner[i][1]
			var hint := _to3(_edge_normal(p[i], p[j]), 0.0, ai)
			var n_a0 := _side_normal(na, r0[2], ai)
			var n_b0 := _side_normal(nb, r0[2], ai)
			var n_a1 := _side_normal(na, r1[2], ai)
			var n_b1 := _side_normal(nb, r1[2], ai)
			var a0 := _to3(o0[i], r0[1], ai)
			var b0 := _to3(o0[j], r0[1], ai)
			var a1 := _to3(o1[i], r1[1], ai)
			var b1 := _to3(o1[j], r1[1], ai)
			_tri(st, [a0, b0, b1], [n_a0, n_b0, n_b1], hint, welded)
			_tri(st, [a0, b1, a1], [n_a0, n_b1, n_a1], hint, welded)
	for cap in [[outlines[0], rings[0][1], 1.0], [outlines[-1], rings[-1][1], -1.0]]:
		var o: PackedVector2Array = cap[0]
		var cap_n := _to3(Vector2.ZERO, cap[2], ai)
		for t in range(0, tris.size(), 3):
			var v: Array = [_to3(o[tris[t]], cap[1], ai), _to3(o[tris[t + 1]], cap[1], ai), _to3(o[tris[t + 2]], cap[1], ai)]
			_tri(st, v, [cap_n, cap_n, cap_n], cap_n, welded)
	return _commit(st, welded)


## Blends outline `a` (at -axis end) into outline `b` (at +axis end).
static func loft(a: PackedVector3Array, b: PackedVector3Array, height: float, axis: String, welded: bool) -> ArrayMesh:
	var ai := Visuals.axis_vector(axis).abs().max_axis_index()
	var count := 64
	var pa := _resample(_ccw(_fillet(a, false)), count)
	var pb := _resample(_ccw(_fillet(b, false)), count)
	# Align the start points so the surface doesn't twist.
	var best := 0
	var best_d := INF
	for shift in count:
		var d := 0.0
		for i in count:
			d += pa[i].distance_squared_to(pb[(i + shift) % count])
		if d < best_d:
			best_d = d
			best = shift
	var aligned := PackedVector2Array()
	for i in count:
		aligned.append(pb[(i + best) % count])
	pb = aligned
	var half := height * 0.5
	var centre := Vector3.ZERO
	for i in count:
		centre += _to3(pa[i], -half, ai) + _to3(pb[i], half, ai)
	centre /= count * 2.0
	var st := _begin()
	for i in count:
		var j := (i + 1) % count
		var a0 := _to3(pa[i], -half, ai)
		var a1 := _to3(pa[j], -half, ai)
		var b0 := _to3(pb[i], half, ai)
		var b1 := _to3(pb[j], half, ai)
		var hint := ((a0 + a1 + b0 + b1) * 0.25 - centre)
		hint[ai] = 0.0
		var na := _loft_normal(pa, pb, i, half, ai, centre)
		var nb := _loft_normal(pa, pb, j, half, ai, centre)
		_tri(st, [a0, a1, b1], [na, nb, nb], hint, welded)
		_tri(st, [a0, b1, b0], [na, nb, na], hint, welded)
	for cap in [[pa, -half, -1.0], [pb, half, 1.0]]:
		var o: PackedVector2Array = cap[0]
		var tris := Geometry2D.triangulate_polygon(o)
		var cap_n := _to3(Vector2.ZERO, cap[2], ai)
		for t in range(0, tris.size(), 3):
			var v: Array = [_to3(o[tris[t]], cap[1], ai), _to3(o[tris[t + 1]], cap[1], ai), _to3(o[tris[t + 2]], cap[1], ai)]
			_tri(st, v, [cap_n, cap_n, cap_n], cap_n, welded)
	return _commit(st, welded)


## A round wire of `radius` following `path` (smoothed into a curve when `smooth`).
static func sweep(path: PackedVector3Array, radius: float, smooth: bool, welded: bool) -> ArrayMesh:
	var pts := PackedVector3Array()
	for p in path:
		if pts.is_empty() or pts[-1].distance_to(p) > radius * 0.05:
			pts.append(p)
	if pts.size() < 2:
		pts = PackedVector3Array([Vector3(-radius * 4.0, 0, 0), Vector3(radius * 4.0, 0, 0)])
	if smooth and pts.size() > 2:
		pts = _catmull_rom(pts, 6)
	radius = maxf(radius, 1e-6)
	var m := pts.size()
	var tangents: Array[Vector3] = []
	for i in m:
		tangents.append((pts[mini(i + 1, m - 1)] - pts[maxi(i - 1, 0)]).normalized())
	var normal := tangents[0].cross(Vector3.UP)
	if normal.length() < 0.1:
		normal = tangents[0].cross(Vector3.RIGHT)
	normal = normal.normalized()
	var rings: Array = []
	for i in m:
		var t := tangents[i]
		normal = (normal - t * normal.dot(t)).normalized()
		var binormal := t.cross(normal)
		var ring_n: Array[Vector3] = []
		for k in SWEEP_SIDES:
			var a := TAU * k / SWEEP_SIDES
			ring_n.append(normal * cos(a) + binormal * sin(a))
		rings.append(ring_n)
	var st := _begin()
	for i in m - 1:
		for k in SWEEP_SIDES:
			var k1 := (k + 1) % SWEEP_SIDES
			var na: Vector3 = rings[i][k]
			var nb: Vector3 = rings[i][k1]
			var nc: Vector3 = rings[i + 1][k1]
			var nd: Vector3 = rings[i + 1][k]
			var va := pts[i] + na * radius
			var vb := pts[i] + nb * radius
			var vc := pts[i + 1] + nc * radius
			var vd := pts[i + 1] + nd * radius
			var hint := (na + nb + nc + nd)
			_tri(st, [va, vb, vc], [na, nb, nc], hint, welded)
			_tri(st, [va, vc, vd], [na, nc, nd], hint, welded)
	for end in [[0, -tangents[0]], [m - 1, tangents[m - 1]]]:
		var i: int = end[0]
		var cap_n: Vector3 = end[1]
		for k in SWEEP_SIDES:
			var v: Array = [pts[i], pts[i] + rings[i][k] * radius, pts[i] + rings[i][(k + 1) % SWEEP_SIDES] * radius]
			_tri(st, v, [cap_n, cap_n, cap_n], cap_n, welded)
	return _commit(st, welded)


## A coil spring filling `along` x `across`, around `axis`.
static func helix(along: float, across: float, turns: float, wire: float, axis: String, welded: bool) -> ArrayMesh:
	wire = clampf(wire, across * 0.01, across * 0.45)
	var coil_r := (across - wire) * 0.5
	var rot := Visuals.axis_basis(axis)
	var n := clampi(int(turns * 24.0), 12, 2000) + 1
	var path := PackedVector3Array()
	for i in n:
		var t := float(i) / (n - 1)
		var a := TAU * turns * t
		path.append(rot * Vector3(coil_r * cos(a), -along * 0.5 + wire * 0.5 + (along - wire) * t, coil_r * sin(a)))
	return sweep(path, wire * 0.5, false, welded)


## Box with all edges rounded by `radius` (a plain box when radius is 0).
static func rounded_box(size: Vector3, radius: float, welded: bool) -> ArrayMesh:
	var h := size * 0.5
	var r := clampf(radius, 0.0, minf(h.x, minf(h.y, h.z)) * 0.999)
	var inner := h - Vector3.ONE * r
	var coords: Array[PackedFloat32Array] = []
	for i in 3:
		var c := PackedFloat32Array([-h[i]])
		if r > 0.0:
			for j in range(1, BAND_STEPS + 1):
				c.append(-h[i] + r * j / BAND_STEPS)
			for j in range(0, BAND_STEPS):
				c.append(h[i] - r + r * j / BAND_STEPS)
		c.append(h[i])
		coords.append(c)
	var st := _begin()
	for ax in 3:
		var u := (ax + 1) % 3
		var v := (ax + 2) % 3
		for sgn in [-1.0, 1.0]:
			var face_n := Vector3.ZERO
			face_n[ax] = sgn
			var cu := coords[u]
			var cv := coords[v]
			for iu in cu.size() - 1:
				for iv in cv.size() - 1:
					var q: Array = []
					var qn: Array = []
					for corner in [Vector2i(iu, iv), Vector2i(iu + 1, iv), Vector2i(iu + 1, iv + 1), Vector2i(iu, iv + 1)]:
						var pt := Vector3.ZERO
						pt[ax] = h[ax] * sgn
						pt[u] = cu[corner.x]
						pt[v] = cv[corner.y]
						var core := pt.clamp(-inner, inner)
						var d := pt - core
						var nrm := d.normalized() if d.length() > 1e-9 else face_n
						q.append(core + nrm * r if r > 0.0 else pt)
						qn.append(nrm if r > 0.0 else face_n)
					_tri(st, [q[0], q[1], q[2]], [qn[0], qn[1], qn[2]], face_n, welded)
					_tri(st, [q[0], q[2], q[3]], [qn[0], qn[2], qn[3]], face_n, welded)
	return _commit(st, welded)


## Mesh from a flat triangle list (counter-clockwise seen from outside, as in STL), smoothing
## normals across gentle edges only.
static func mesh_from_triangles(tris: PackedVector3Array, s: float) -> ArrayMesh:
	var face_n := PackedVector3Array()
	var by_pos := {}
	for t in range(0, tris.size() - 2, 3):
		var fn := (tris[t + 1] - tris[t]).cross(tris[t + 2] - tris[t]).normalized()
		face_n.append(fn)
		for j in 3:
			var key := tris[t + j].snappedf(1e-4)
			if not by_pos.has(key):
				by_pos[key] = []
			(by_pos[key] as Array).append(fn)
	var limit := cos(deg_to_rad(SMOOTH_ANGLE))
	var st := _begin()
	for t in range(0, tris.size() - 2, 3):
		var fn := face_n[t / 3]
		# Godot's front faces are clockwise.
		for j in [0, 2, 1]:
			var acc := Vector3.ZERO
			for other in by_pos[tris[t + j].snappedf(1e-4)]:
				if other.dot(fn) >= limit:
					acc += other
			st.set_normal(acc.normalized() if acc.length() > 1e-6 else fn)
			st.add_vertex(tris[t + j] * s)
	return st.commit()


# --- Helpers ------------------------------------------------------------------

static func _begin() -> SurfaceTool:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	return st


static func _commit(st: SurfaceTool, welded: bool) -> ArrayMesh:
	if welded:
		st.index()
	return st.commit()


## Adds a triangle facing `outward` (Godot treats clockwise as the front face).
static func _tri(st: SurfaceTool, v: Array, n: Array, outward: Vector3, welded: bool) -> void:
	var order := [0, 1, 2]
	if (v[1] - v[0]).cross(v[2] - v[0]).dot(outward) > 0.0:
		order = [0, 2, 1]
	for i in order:
		if not welded:
			st.set_normal(n[i])
		st.add_vertex(v[i])


static func _rev(p: Vector2, c: Vector3) -> Vector3:
	# Exact zeros on the axis (cos * 0 can be -0.0) so welded apex vertices merge.
	return Vector3(0, p.y, 0) if p.x == 0.0 else Vector3(c.x * p.x, p.y, c.z * p.x)


static func _rev_n(n: Vector2, c: Vector3) -> Vector3:
	return Vector3(c.x * n.x, n.y, c.z * n.x).normalized()


static func _edge_normal(a: Vector2, b: Vector2) -> Vector2:
	var d := (b - a).normalized()
	return Vector2(d.y, -d.x)


## Outline point (u, v) at height h along axis index `ai`.
static func _to3(p: Vector2, h: float, ai: int) -> Vector3:
	var r := Vector3.ZERO
	var others := [0, 1, 2]
	others.erase(ai)
	r[others[0]] = p.x
	r[others[1]] = p.y
	r[ai] = h
	return r


static func _side_normal(n2: Vector2, axial: float, ai: int) -> Vector3:
	return (_to3(n2, 0.0, ai) * sqrt(maxf(0.0, 1.0 - axial * axial)) + _to3(Vector2.ZERO, axial, ai)).normalized()


static func _plane_extent(size: Vector3, ai: int) -> Vector2:
	var others := [0, 1, 2]
	others.erase(ai)
	return Vector2(size[others[0]], size[others[1]])


static func _loft_normal(pa: PackedVector2Array, pb: PackedVector2Array, i: int, half: float, ai: int, centre: Vector3) -> Vector3:
	var m := pa.size()
	var a := _to3(pa[i], -half, ai)
	var b := _to3(pb[i], half, ai)
	var ta := _to3(pa[(i + 1) % m] - pa[(i - 1 + m) % m], 0.0, ai)
	var n := ta.cross(b - a).normalized()
	var radial := (a + b) * 0.5 - centre
	radial[ai] = 0.0
	return -n if n.dot(radial) < 0.0 else n


static func _circle(rx: float, ry: float, n: int) -> PackedVector3Array:
	var out := PackedVector3Array()
	for i in n:
		var a := TAU * i / n
		out.append(Vector3(rx * cos(a), ry * sin(a), 0))
	return out


## Drops repeated points and caps the point count; lathe radii are made non-negative.
static func _clean(points: PackedVector3Array, lathe_profile: bool) -> PackedVector3Array:
	var out := PackedVector3Array()
	for pt in points.slice(0, MAX_POINTS):
		if lathe_profile:
			pt.x = absf(pt.x)
		if out.is_empty() or not Vector2(out[-1].x, out[-1].y).is_equal_approx(Vector2(pt.x, pt.y)):
			out.append(pt)
	if out.size() > 1 and Vector2(out[0].x, out[0].y).is_equal_approx(Vector2(out[-1].x, out[-1].y)):
		out.remove_at(out.size() - 1)
	return out


## Scales points to fill `extent` (fillet radii scale with them). Lathe profiles keep radius 0 on
## the axis and centre the height.
static func _fit(p: PackedVector3Array, extent: Vector2, lathe_profile: bool) -> PackedVector3Array:
	if p.is_empty():
		return p
	var lo := Vector2(p[0].x, p[0].y)
	var hi := lo
	for pt in p:
		lo = lo.min(Vector2(pt.x, pt.y))
		hi = hi.max(Vector2(pt.x, pt.y))
	if lathe_profile:
		lo.x = 0.0
	return _fit_box(p, lo, hi, extent, lathe_profile)


static func _fit_box(p: PackedVector3Array, lo: Vector2, hi: Vector2, extent: Vector2, lathe_profile: bool) -> PackedVector3Array:
	var span := (hi - lo).max(Vector2.ONE * 1e-9)
	var k := extent / span
	var rk := sqrt(absf(k.x * k.y))
	var out := PackedVector3Array()
	for pt in p:
		var t := (Vector2(pt.x, pt.y) - lo) / span
		var q := Vector2(t.x * extent.x, (t.y - 0.5) * extent.y) if lathe_profile else (t - Vector2(0.5, 0.5)) * extent
		out.append(Vector3(q.x, q.y, pt.z * rk))
	return out


## Fits two outlines into `extent` together, so their relative sizes are kept.
static func _fit_pair(a: PackedVector3Array, b: PackedVector3Array, extent: Vector2) -> Array:
	var lo := Vector2(a[0].x, a[0].y)
	var hi := lo
	for pt in a + b:
		lo = lo.min(Vector2(pt.x, pt.y))
		hi = hi.max(Vector2(pt.x, pt.y))
	return [_fit_box(a, lo, hi, extent, false), _fit_box(b, lo, hi, extent, false)]


## Replaces each corner that has a fillet radius (z) with a tangent arc. Lathe profiles never
## round points on the axis.
static func _fillet(p: PackedVector3Array, lathe_profile: bool) -> PackedVector2Array:
	var out := PackedVector2Array()
	var n := p.size()
	for i in n:
		var b := Vector2(p[i].x, p[i].y)
		var r := p[i].z
		if r <= 0.0 or n < 3 or (lathe_profile and b.x <= 1e-9):
			out.append(b)
			continue
		var a := Vector2(p[(i - 1 + n) % n].x, p[(i - 1 + n) % n].y)
		var c := Vector2(p[(i + 1) % n].x, p[(i + 1) % n].y)
		var u := (a - b)
		var v := (c - b)
		if u.length() < 1e-9 or v.length() < 1e-9:
			out.append(b)
			continue
		var lu := u.length()
		var lv := v.length()
		u /= lu
		v /= lv
		var theta := acos(clampf(u.dot(v), -1.0, 1.0))
		if theta < 0.01 or theta > PI - 0.01:
			out.append(b)
			continue
		var t := minf(r / tan(theta * 0.5), minf(lu, lv) * 0.5)
		r = t * tan(theta * 0.5)
		var centre := b + (u + v).normalized() * (r / sin(theta * 0.5))
		var p1 := b + u * t
		var p2 := b + v * t
		var a1 := (p1 - centre).angle()
		var delta := wrapf((p2 - centre).angle() - a1, -PI, PI)
		for k in FILLET_STEPS + 1:
			var q := centre + Vector2.from_angle(a1 + delta * k / FILLET_STEPS) * r
			if lathe_profile:
				q.x = maxf(q.x, 0.0)
			out.append(q)
	return out


static func _ccw(p: PackedVector2Array) -> PackedVector2Array:
	var area := 0.0
	for i in p.size():
		area += p[i].cross(p[(i + 1) % p.size()])
	if area < 0.0:
		p.reverse()
	return p


## Moves each point inward by `d` along its corner bisector (keeps the point count).
static func _inset(p: PackedVector2Array, d: float) -> PackedVector2Array:
	if d <= 0.0:
		return p
	var out := PackedVector2Array()
	var n := p.size()
	for i in n:
		var n0 := _edge_normal(p[(i - 1 + n) % n], p[i])
		var n1 := _edge_normal(p[i], p[(i + 1) % n])
		var bis := (n0 + n1).normalized()
		var c := maxf(bis.dot(n0), 0.35)
		out.append(p[i] - bis * d / c)
	return out


## Resamples a closed outline to `count` points evenly spaced along its perimeter.
static func _resample(p: PackedVector2Array, count: int) -> PackedVector2Array:
	var n := p.size()
	var lengths := PackedFloat32Array([0.0])
	for i in n:
		lengths.append(lengths[-1] + p[i].distance_to(p[(i + 1) % n]))
	var total := lengths[-1]
	var out := PackedVector2Array()
	var seg := 0
	for k in count:
		var target := total * k / count
		while seg < n - 1 and lengths[seg + 1] < target:
			seg += 1
		var l := maxf(lengths[seg + 1] - lengths[seg], 1e-9)
		out.append(p[seg].lerp(p[(seg + 1) % n], (target - lengths[seg]) / l))
	return out


static func _catmull_rom(p: PackedVector3Array, steps: int) -> PackedVector3Array:
	var out := PackedVector3Array()
	var m := p.size()
	for i in m - 1:
		var p0 := p[maxi(i - 1, 0)]
		var p1 := p[i]
		var p2 := p[i + 1]
		var p3 := p[mini(i + 2, m - 1)]
		for k in steps:
			out.append(p1.cubic_interpolate(p2, p0, p3, float(k) / steps))
	out.append(p[m - 1])
	return out


## Per edge: [start normal, end normal], averaged with the neighbouring edge where the corner is gentle.
static func _corner_normals(p: PackedVector2Array) -> Array:
	var m := p.size()
	var edge: Array[Vector2] = []
	for i in m:
		edge.append(_edge_normal(p[i], p[(i + 1) % m]))
	var limit := deg_to_rad(SMOOTH_ANGLE)
	var out := []
	for i in m:
		var prev := edge[(i - 1 + m) % m]
		var next := edge[(i + 1) % m]
		var cur := edge[i]
		var s := (cur + prev).normalized() if absf(cur.angle_to(prev)) < limit else cur
		var e := (cur + next).normalized() if absf(cur.angle_to(next)) < limit else cur
		out.append([s, e])
	return out
