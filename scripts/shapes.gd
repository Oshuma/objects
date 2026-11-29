class_name Shapes
extends RefCounted
## Procedural meshes for detailed parts: lathe (revolved profile), extrusion and rounded box.
## Meshes are built in placed orientation and fitted to the part's bounding box. With `welded`,
## they carry positions only and share vertices, so CSG can cut holes in them.

const SEGMENTS := 48
const SMOOTH_ANGLE := 35.0
const BAND_STEPS := 4
const MAX_POINTS := 64
const DETAILED := ["lathe", "extrusion", "rounded_box"]
const CUTTABLE := ["box", "cylinder", "cone", "tube", "lathe", "extrusion", "rounded_box"]


static func handles(node: ExplorerNode) -> bool:
	return node.shape in DETAILED or (not node.cutouts.is_empty() and node.shape in CUTTABLE)


static func build(node: ExplorerNode, s: float, welded := false) -> ArrayMesh:
	var size := node.size * s
	match node.shape:
		"extrusion":
			return extrusion(node.profile, size, node.axis, welded)
		"box", "rounded_box":
			var r := node.corner_radius * s if node.shape == "rounded_box" else 0.0
			return rounded_box(size, r, welded)
	var dir := Visuals.axis_vector(node.axis)
	var along := absf(size.dot(dir.abs()))
	var across := 0.0
	for i in 3:
		if absf(dir[i]) < 0.5:
			across = maxf(across, size[i])
	var profile := node.profile if node.shape == "lathe" else primitive_profile(node.shape)
	return lathe(profile, along, across, Visuals.axis_basis(node.axis), welded)


## (radius, height) outlines of the round primitives, so they can share the lathe path.
static func primitive_profile(shape: String) -> PackedVector2Array:
	match shape:
		"cone":
			return PackedVector2Array([Vector2(0, -0.5), Vector2(1, -0.5), Vector2(0, 0.5)])
		"tube":
			return PackedVector2Array([Vector2(0.78, -0.5), Vector2(1, -0.5), Vector2(1, 0.5), Vector2(0.78, 0.5)])
	return PackedVector2Array([Vector2(0, -0.5), Vector2(1, -0.5), Vector2(1, 0.5), Vector2(0, 0.5)])


## Revolves a closed (radius, height) outline around +Y, then rotates it onto the part's axis.
static func lathe(profile: PackedVector2Array, along: float, across: float, rot: Basis, welded: bool) -> ArrayMesh:
	var p := _clean(profile, true)
	if p.size() < 3:
		p = primitive_profile("cylinder")
	p = _ccw(_fit(p, Vector2(across * 0.5, along), true))
	var ring_cos := PackedFloat32Array()
	var ring_sin := PackedFloat32Array()
	for k in SEGMENTS:
		ring_cos.append(cos(TAU * k / SEGMENTS))
		ring_sin.append(sin(TAU * k / SEGMENTS))
	var corner := _corner_normals(p)
	var eps := across * 1e-4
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
		for k in SEGMENTS:
			var k1 := (k + 1) % SEGMENTS
			var c0 := Vector3(ring_cos[k], 0, ring_sin[k])
			var c1 := Vector3(ring_cos[k1], 0, ring_sin[k1])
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
	return _commit(st, welded)


## Extrudes a closed 2D outline along the axis. Outline (u, v) maps to the two remaining axes in X, Y, Z order.
static func extrusion(outline: PackedVector2Array, size: Vector3, axis: String, welded: bool) -> ArrayMesh:
	var ai := Visuals.axis_vector(axis).abs().max_axis_index()
	var others := [0, 1, 2]
	others.erase(ai)
	var i0: int = others[0]
	var i1: int = others[1]
	var p := _clean(outline, false)
	if p.size() < 3:
		p = PackedVector2Array([Vector2(-1, -1), Vector2(1, -1), Vector2(1, 1), Vector2(-1, 1)])
	p = _ccw(_fit(p, Vector2(size[i0], size[i1]), false))
	var tris := Geometry2D.triangulate_polygon(p)
	if tris.is_empty():
		p = _ccw(Geometry2D.convex_hull(p).slice(0, -1))
		tris = Geometry2D.triangulate_polygon(p)
	var half := size[ai] * 0.5
	var to3 := func(v: Vector2, h: float) -> Vector3:
		var r := Vector3.ZERO
		r[i0] = v.x
		r[i1] = v.y
		r[ai] = h
		return r
	var corner := _corner_normals(p)
	var st := _begin()
	var n := p.size()
	for i in n:
		var a := p[i]
		var b := p[(i + 1) % n]
		var na: Vector3 = to3.call(corner[i][0], 0.0)
		var nb: Vector3 = to3.call(corner[i][1], 0.0)
		var hint: Vector3 = to3.call(_edge_normal(a, b), 0.0)
		var a0: Vector3 = to3.call(a, -half)
		var a1: Vector3 = to3.call(a, half)
		var b0: Vector3 = to3.call(b, -half)
		var b1: Vector3 = to3.call(b, half)
		_tri(st, [a0, b0, b1], [na, nb, nb], hint, welded)
		_tri(st, [a0, b1, a1], [na, nb, na], hint, welded)
	for sgn in [-1.0, 1.0]:
		var cap_n: Vector3 = to3.call(Vector2.ZERO, sgn)
		for t in range(0, tris.size(), 3):
			var v: Array = [to3.call(p[tris[t]], half * sgn), to3.call(p[tris[t + 1]], half * sgn), to3.call(p[tris[t + 2]], half * sgn)]
			_tri(st, v, [cap_n, cap_n, cap_n], cap_n, welded)
	return _commit(st, welded)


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


## CSG node for a cut part: the welded body with box/cylinder cutouts subtracted.
static func build_cut(node: ExplorerNode, s: float, mat: Material) -> CSGMesh3D:
	var csg := CSGMesh3D.new()
	csg.mesh = build(node, s, true)
	csg.material = mat
	for c in node.cutouts:
		var size: Vector3 = c.size * s
		var cutter: CSGPrimitive3D
		if c.shape == "cylinder":
			var dir := Visuals.axis_vector(c.axis)
			var cyl := CSGCylinder3D.new()
			var across := 0.0
			for i in 3:
				if absf(dir[i]) < 0.5:
					across = maxf(across, size[i])
			cyl.radius = across * 0.5
			cyl.height = absf(size.dot(dir.abs()))
			cyl.sides = 32
			cyl.basis = Visuals.axis_basis(c.axis)
			cutter = cyl
		else:
			var box := CSGBox3D.new()
			box.size = size
			cutter = box
		cutter.operation = CSGShape3D.OPERATION_SUBTRACTION
		cutter.material = mat
		cutter.position = c.position * s
		csg.add_child(cutter)
	return csg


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


## Drops repeated points and caps the point count; lathe radii are made non-negative.
static func _clean(points: PackedVector2Array, lathe_profile: bool) -> PackedVector2Array:
	var out := PackedVector2Array()
	for pt in points.slice(0, MAX_POINTS):
		if lathe_profile:
			pt.x = absf(pt.x)
		if out.is_empty() or not out[-1].is_equal_approx(pt):
			out.append(pt)
	if out.size() > 1 and out[0].is_equal_approx(out[-1]):
		out.remove_at(out.size() - 1)
	return out


## Scales points to fill `extent`. Lathe profiles keep radius 0 on the axis and centre the height.
static func _fit(p: PackedVector2Array, extent: Vector2, lathe_profile: bool) -> PackedVector2Array:
	var lo := p[0]
	var hi := p[0]
	for pt in p:
		lo = lo.min(pt)
		hi = hi.max(pt)
	if lathe_profile:
		lo.x = 0.0
	var span := (hi - lo).max(Vector2.ONE * 1e-9)
	var out := PackedVector2Array()
	for pt in p:
		var t := (pt - lo) / span
		out.append(Vector2(t.x * extent.x, (t.y - 0.5) * extent.y) if lathe_profile else (t - Vector2(0.5, 0.5)) * extent)
	return out


static func _ccw(p: PackedVector2Array) -> PackedVector2Array:
	var area := 0.0
	for i in p.size():
		area += p[i].cross(p[(i + 1) % p.size()])
	if area < 0.0:
		p.reverse()
	return p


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
