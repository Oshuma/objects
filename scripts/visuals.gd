class_name Visuals
extends RefCounted
## Builds pickable meshes and decorations for ExplorerNodes.

const HOVER_COLOR := Color(0.35, 0.6, 1.0)

static var label_scale := 1.0
static var light_background := false


## Pickable body for a node. `s` converts node units to world units.
static func build_body(node: ExplorerNode, s: float) -> StaticBody3D:
	var body := StaticBody3D.new()
	var mi := MeshInstance3D.new()
	var col := CollisionShape3D.new()
	var mat := make_material(node)
	var size := node.size * s
	var dir := axis_vector(node.axis)
	var along := absf(size.dot(dir.abs()))
	var across := 0.0
	for i in 3:
		if absf(dir[i]) < 0.5:
			across = maxf(across, size[i])
	var rot := axis_basis(node.axis)
	var visual: Node3D = mi

	if Shapes.handles(node):
		# Transparent shells cull back faces so nested parts blend cleanly.
		mat.cull_mode = BaseMaterial3D.CULL_BACK if node.opacity < 0.99 else BaseMaterial3D.CULL_DISABLED
		var built := Shapes.build_part(node, s, mat)
		visual = built.visual
		col.shape = built.shape
		col.position = built.get("shape_offset", Vector3.ZERO)
		rot = Shapes.rotation_basis(node.rotation_deg)
		mi.free()
		mi = null
	else:
		match node.shape:
			"box":
				var m := BoxMesh.new()
				m.size = size
				mi.mesh = m
				var sh := BoxShape3D.new()
				sh.size = size
				col.shape = sh
				rot = Basis.IDENTITY
			"cylinder", "cone", "tube":
				var r := across * 0.5
				if node.shape == "tube":
					mi.mesh = tube_mesh(r, r * 0.78, along)
					mat.cull_mode = BaseMaterial3D.CULL_DISABLED
				else:
					var m := CylinderMesh.new()
					m.bottom_radius = r
					m.top_radius = 0.0 if node.shape == "cone" else r
					m.height = along
					m.radial_segments = 40
					mi.mesh = m
				var sh := CylinderShape3D.new()
				sh.radius = r
				sh.height = along
				col.shape = sh
			"capsule":
				var m := CapsuleMesh.new()
				m.radius = across * 0.5
				m.height = maxf(along, across)
				mi.mesh = m
				var sh := CapsuleShape3D.new()
				sh.radius = m.radius
				sh.height = m.height
				col.shape = sh
			"torus":
				var outer := maxf(size.x, maxf(size.y, size.z)) * 0.5
				var m := TorusMesh.new()
				m.outer_radius = outer
				m.inner_radius = outer * 0.65
				mi.mesh = m
				var sh := CylinderShape3D.new()
				sh.radius = outer
				sh.height = outer * 0.35
				col.shape = sh
			_:
				var r := maxf(size.x, maxf(size.y, size.z)) * 0.5
				var m := SphereMesh.new()
				m.radius = r
				m.height = r * 2.0
				mi.mesh = m
				var sh := SphereShape3D.new()
				sh.radius = maxf(r, 0.12) if node.kind == "electron" else r
				col.shape = sh
				rot = Basis.IDENTITY

	if mi:
		mi.material_override = mat
	visual.basis = rot
	col.transform = Transform3D(rot, rot * col.position)
	body.add_child(visual)
	body.add_child(col)
	body.set_meta("node", node)
	body.set_meta("mat", mat)
	return body


static func make_material(node: ExplorerNode) -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.albedo_color = _display_color(node)
	mat.metallic = node.metallic
	mat.roughness = node.roughness
	if node.opacity < 0.99:
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.albedo_color.a = node.opacity
		# Nearly opaque parts write depth so their own far walls can't blend over their near walls.
		if node.opacity >= 0.75:
			mat.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_ALWAYS
		# Larger shells draw after the smaller parts nested inside them.
		var volume := maxf(node.size.x * node.size.y * node.size.z, 1e-9)
		mat.render_priority = clampi(int(log(volume) / log(10.0) * 4.0), -100, 100)
	elif node.kind in Shapes.SPATIAL_KINDS and node.metallic < 0.3 and node.roughness < 0.45:
		# Glossy plastics and paints get a clear lacquer layer.
		mat.clearcoat_enabled = true
		mat.clearcoat = 0.6
		mat.clearcoat_roughness = node.roughness * 0.5
	if node.emissive:
		mat.emission_enabled = true
		mat.emission = mat.albedo_color
		mat.emission_energy_multiplier = 1.2
	return mat


## Pale glowing particles vanish against a light background, so deepen them there.
static func _display_color(node: ExplorerNode) -> Color:
	if light_background and node.kind == "electron":
		return Color(0.05, 0.3, 0.85)
	return node.color


static func highlight(body: StaticBody3D, level: int) -> void:
	var mat: StandardMaterial3D = body.get_meta("mat")
	var node: ExplorerNode = body.get_meta("node")
	if level == 0:
		mat.emission_enabled = node.emissive
		mat.emission = _display_color(node)
		mat.emission_energy_multiplier = 1.2
	else:
		mat.emission_enabled = true
		mat.emission = HOVER_COLOR
		mat.emission_energy_multiplier = 0.35 if level == 1 else 0.9


static func add_label(body: StaticBody3D, text: String, height: float) -> Label3D:
	var l := Label3D.new()
	l.text = text
	l.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	l.no_depth_test = true
	l.fixed_size = true
	l.pixel_size = 0.0007 * label_scale
	l.font_size = 30
	l.outline_size = 10
	# Above every part's priority (transparent parts go up to 100), so labels draw last.
	l.render_priority = 127
	l.outline_render_priority = 126
	l.position = Vector3(0, height, 0)
	body.add_child(l)
	return l


static func axis_vector(axis: String) -> Vector3:
	match axis:
		"x": return Vector3.RIGHT
		"-x": return Vector3.LEFT
		"z": return Vector3.BACK
		"-z": return Vector3.FORWARD
		"-y": return Vector3.DOWN
	return Vector3.UP


## Rotation that maps the mesh's +Y onto the given axis.
static func axis_basis(axis: String) -> Basis:
	var v := axis_vector(axis)
	if v == Vector3.UP:
		return Basis.IDENTITY
	if v == Vector3.DOWN:
		return Basis(Vector3.RIGHT, PI)
	return Basis(Quaternion(Vector3.UP, v))


static func tube_mesh(outer: float, inner: float, height: float, segs := 40) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var up := Vector3(0, height * 0.5, 0)
	for i in segs:
		var a0 := TAU * i / segs
		var a1 := TAU * (i + 1) / segs
		var c0 := Vector3(cos(a0), 0, sin(a0))
		var c1 := Vector3(cos(a1), 0, sin(a1))
		_quad(st, c0 * outer - up, c1 * outer - up, c1 * outer + up, c0 * outer + up)
		_quad(st, c1 * inner - up, c0 * inner - up, c0 * inner + up, c1 * inner + up)
		_quad(st, c0 * outer + up, c1 * outer + up, c1 * inner + up, c0 * inner + up)
		_quad(st, c1 * outer - up, c0 * outer - up, c0 * inner - up, c1 * inner - up)
	st.generate_normals()
	return st.commit()


static func _quad(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, d: Vector3) -> void:
	for v in [a, b, c, a, c, d]:
		st.add_vertex(v)


## A thin cylinder that main.gd stretches between two bodies every frame.
static func make_link(radius: float, color: Color, glow := false) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var m := CylinderMesh.new()
	m.top_radius = radius
	m.bottom_radius = radius
	m.height = 1.0
	m.radial_segments = 10
	m.rings = 1
	mi.mesh = m
	var mat := StandardMaterial3D.new()
	mat.albedo_color = color
	mat.roughness = 0.5
	if glow:
		mat.emission_enabled = true
		mat.emission = color
		mat.emission_energy_multiplier = 1.5
	mi.material_override = mat
	return mi


static func orient_link(mi: MeshInstance3D, a: Vector3, b: Vector3) -> void:
	var d := b - a
	var l := d.length()
	if l < 0.0001:
		mi.visible = false
		return
	mi.visible = true
	var y := d / l
	var x := y.cross(Vector3.UP)
	if x.length() < 0.01:
		x = y.cross(Vector3.RIGHT)
	x = x.normalized()
	var z := x.cross(y)
	mi.transform = Transform3D(Basis(x, y * l, z), (a + b) * 0.5)


static func make_ring(radius: float, thickness: float, basis: Basis) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var m := TorusMesh.new()
	m.inner_radius = radius - thickness
	m.outer_radius = radius + thickness
	m.rings = 96
	m.ring_segments = 8
	mi.mesh = m
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.1, 0.3, 0.7, 0.5) if light_background else Color(0.3, 0.7, 1.0, 0.35)
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mi.material_override = mat
	mi.basis = basis
	return mi
