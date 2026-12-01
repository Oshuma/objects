class_name Validate
extends RefCounted
## Sanity checks on a decomposed level, phrased so they can be sent back to Claude for correction.

const TOLERANCE := 0.05  # fraction of the parent's largest dimension


## `parent_size` is the item's bounding box in mm, or zero when unknown.
static func check(parent: ExplorerNode, parent_size: Vector3) -> PackedStringArray:
	var issues := PackedStringArray()
	var parts: Array[ExplorerNode] = []
	for c in parent.children:
		if c.kind in Shapes.SPATIAL_KINDS:
			parts.append(c)
	if parts.is_empty():
		return issues
	var boxes: Array[AABB] = []
	for c in parts:
		boxes.append(world_box(c))
	var scale := parent_size[parent_size.max_axis_index()] if parent_size.length() > 0.001 else _span(boxes)
	var tol := scale * TOLERANCE
	for i in parts.size():
		var c := parts[i]
		var b := boxes[i]
		if parent_size.length() > 0.001:
			var half := parent_size * 0.5
			for ax in 3:
				var over_hi := b.end[ax] - half[ax]
				var over_lo := -half[ax] - b.position[ax]
				var label := "XYZ"[ax]
				if over_hi > tol:
					issues.append("%s extends %.1f mm beyond the item's bounding box on the +%s side." % [c.name, over_hi, label])
				if over_lo > tol:
					issues.append("%s extends %.1f mm beyond the item's bounding box on the -%s side." % [c.name, over_lo, label])
		if parts.size() > 1:
			var touching := false
			for j in parts.size():
				if j != i and b.grow(tol).intersects(boxes[j]):
					touching = true
					break
			if not touching:
				issues.append("%s doesn't touch any other part (fine only if it is deliberately shown detached)." % c.name)
		issues.append_array(_shape_issues(c))
	return issues


## The part's bounding box in the parent's frame, after rotation.
static func world_box(c: ExplorerNode) -> AABB:
	var b := Shapes.rotation_basis(c.rotation_deg)
	var half := c.size * 0.5
	var ext := Vector3(
		absf(b.x.x) * half.x + absf(b.y.x) * half.y + absf(b.z.x) * half.z,
		absf(b.x.y) * half.x + absf(b.y.y) * half.y + absf(b.z.y) * half.z,
		absf(b.x.z) * half.x + absf(b.y.z) * half.y + absf(b.z.z) * half.z)
	return AABB(c.position - ext, ext * 2.0)


static func _span(boxes: Array[AABB]) -> float:
	var all := boxes[0]
	for b in boxes:
		all = all.merge(b)
	return all.size[all.size.max_axis_index()]


static func _shape_issues(c: ExplorerNode) -> PackedStringArray:
	var out := PackedStringArray()
	if c.data.has("script_error"):
		out.append("%s's script failed: %s" % [c.name, c.data.script_error])
	if c.data.has("cad_error"):
		out.append("%s's CadQuery script failed: %s" % [c.name, c.data.cad_error])
	if c.geo_script != "" or not c.data.has("source"):
		return out
	var g := c.geometry
	match c.shape:
		"lathe", "extrusion", "loft":
			if (g.get("profile", PackedVector3Array()) as PackedVector3Array).size() < 3:
				out.append("%s is a %s but its profile has fewer than 3 points." % [c.name, c.shape])
			elif c.shape != "lathe" and _self_intersects(g.profile):
				out.append("%s's profile crosses itself." % c.name)
		"sweep":
			if (g.get("path", PackedVector3Array()) as PackedVector3Array).size() < 2:
				out.append("%s is a sweep but path_mm has fewer than 2 points." % c.name)
	for f in c.features:
		var fb := AABB(f.solid.position - f.solid.size * 0.5, f.solid.size)
		var body := AABB(-c.size * 0.5, c.size)
		if not fb.grow(c.size[c.size.max_axis_index()] * TOLERANCE).intersects(body):
			out.append("A feature of %s (a %s %s) lies entirely outside the part, so it has no effect or floats." % [c.name, f.op, f.solid.shape])
	return out


static func _self_intersects(p: PackedVector3Array) -> bool:
	var n := p.size()
	for i in n:
		var a1 := Vector2(p[i].x, p[i].y)
		var a2 := Vector2(p[(i + 1) % n].x, p[(i + 1) % n].y)
		for j in range(i + 2, n):
			if i == 0 and j == n - 1:
				continue
			var b1 := Vector2(p[j].x, p[j].y)
			var b2 := Vector2(p[(j + 1) % n].x, p[(j + 1) % n].y)
			if Geometry2D.segment_intersects_segment(a1, a2, b1, b2) != null:
				return true
	return false
