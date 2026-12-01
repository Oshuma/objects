class_name Snapshot
extends Node
## Renders a decomposed level offscreen from fixed viewpoints, for Claude to review.

const SIZE := Vector2i(640, 640)
const EXTENT := 4.0


## PNG bytes for the front, right, top and perspective views of `parent`'s children.
func capture(parent: ExplorerNode) -> Array:
	var vp := SubViewport.new()
	vp.size = SIZE
	vp.own_world_3d = true
	vp.msaa_3d = Viewport.MSAA_4X
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	add_child(vp)

	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	# Mid grey, so both white or clear parts and dark parts stand out.
	env.background_color = Color(0.55, 0.58, 0.63)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(1, 1, 1)
	env.ambient_light_energy = 0.55
	env.tonemap_mode = Environment.TONE_MAPPER_ACES
	var we := WorldEnvironment.new()
	we.environment = env
	vp.add_child(we)
	var key := DirectionalLight3D.new()
	key.rotation = Vector3(deg_to_rad(-50), deg_to_rad(35), 0)
	key.light_energy = 1.2
	key.shadow_enabled = true
	key.directional_shadow_max_distance = 25.0
	vp.add_child(key)
	var fill := DirectionalLight3D.new()
	fill.rotation = Vector3(deg_to_rad(-25), deg_to_rad(-140), 0)
	fill.light_energy = 0.5
	vp.add_child(fill)

	var spatial: Array[ExplorerNode] = []
	for c in parent.children:
		if c.kind in Shapes.SPATIAL_KINDS:
			spatial.append(c)
	var box := AABB()
	for i in spatial.size():
		var b := Validate.world_box(spatial[i])
		box = b if i == 0 else box.merge(b)
	var scale := EXTENT / maxf(box.size[box.size.max_axis_index()], 1e-9)
	var centre := box.get_center()
	for i in spatial.size():
		var c := spatial[i]
		var body := Visuals.build_body(c, scale)
		body.position = (c.position - centre) * scale
		# Nested parts share a centre, so stagger their labels.
		var l := Visuals.add_label(body, c.display_label(), (i % 3) * 0.12 - 0.12)
		l.fixed_size = false
		l.pixel_size = 0.0035
		l.font_size = 28
		vp.add_child(body)

	var cam := Camera3D.new()
	cam.near = 0.01
	cam.far = 100.0
	vp.add_child(cam)
	cam.make_current()
	# Let CSG parts compute and swap in their smoothed meshes.
	for i in 3:
		await get_tree().process_frame
	var world := box.size * scale
	var views := [
		[Vector3(0, 0, 1), Vector3.UP, maxf(world.x, world.y)],
		[Vector3(1, 0, 0), Vector3.UP, maxf(world.z, world.y)],
		[Vector3(0, 1, 0), Vector3(0, 0, -1), maxf(world.x, world.z)],
		[Vector3(1, 0.8, 1.2).normalized(), Vector3.UP, 0.0],
	]
	var images := []
	for v in views:
		var dir: Vector3 = v[0]
		if v[2] > 0.0:
			cam.projection = Camera3D.PROJECTION_ORTHOGONAL
			cam.size = v[2] * 1.15
			cam.look_at_from_position(dir * 20.0, Vector3.ZERO, v[1])
		else:
			cam.projection = Camera3D.PROJECTION_PERSPECTIVE
			cam.fov = 35.0
			var radius := world.length() * 0.5
			cam.look_at_from_position(dir * radius / sin(deg_to_rad(17.5)) * 1.05, Vector3.ZERO, v[1])
		await RenderingServer.frame_post_draw
		await RenderingServer.frame_post_draw
		images.append(vp.get_texture().get_image().save_png_to_buffer())
	vp.queue_free()
	return images
