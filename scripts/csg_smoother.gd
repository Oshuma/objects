class_name CsgSmoother
extends Node3D
## Holds a CSG tree and, once Godot has computed it, swaps it for a mesh with smoothed normals.
## CSG output is flat-shaded, which shows every lathe segment as a stripe.

signal smoothed

var material: Material
var done := false


static func wrap(csg: CSGShape3D, mat: Material) -> CsgSmoother:
	var w := CsgSmoother.new()
	w.material = mat
	w.add_child(csg)
	return w


func _ready() -> void:
	await get_tree().process_frame
	var csg := get_child(0) as CSGShape3D
	if csg == null:
		return
	var baked := csg.bake_static_mesh()
	if baked == null or baked.get_surface_count() == 0:
		return
	var tris := PackedVector3Array()
	for i in baked.get_surface_count():
		var arrays := baked.surface_get_arrays(i)
		var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var idx = arrays[Mesh.ARRAY_INDEX]
		if idx != null and idx.size() > 0:
			for j in idx:
				tris.append(verts[j])
		else:
			tris.append_array(verts)
	var mi := MeshInstance3D.new()
	mi.mesh = Shapes.mesh_from_triangles(_flip(tris), 1.0)
	mi.material_override = material
	add_child(mi)
	csg.queue_free()
	done = true
	smoothed.emit()


## CSG output winds the other way from mesh_from_triangles' normal convention.
func _flip(tris: PackedVector3Array) -> PackedVector3Array:
	for t in range(0, tris.size() - 2, 3):
		var tmp := tris[t + 1]
		tris[t + 1] = tris[t + 2]
		tris[t + 2] = tmp
	return tris
