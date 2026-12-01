class_name ExplorerNode
extends RefCounted
## One item in the decomposition tree (an object, part, material, atom, quark...).

const LEAF_KINDS := ["quark", "electron"]
const KIND_LABELS := {
	"object": "Object",
	"assembly": "Assembly",
	"part": "Part",
	"material": "Material",
	"substance": "Chemical substance",
	"atom": "Atom",
	"nucleus": "Atomic nucleus",
	"proton": "Proton (baryon)",
	"neutron": "Neutron (baryon)",
	"electron": "Electron (lepton)",
	"quark": "Quark",
}

var name := ""
var kind := "object"
var description := ""
var formula := ""
var quantity := 1
var fraction := 0.0
var shape := "sphere"
var size := Vector3.ONE
var position := Vector3.ZERO
var axis := "y"
var rotation_deg := Vector3.ZERO  # applied about X, then Y, then Z
var geometry := {}  # extra solid fields from Shapes.parse_solid (profile, path, radii...)
var features: Array = []  # [{op, solid, pattern}] added to or cut from the body, part frame
var geo_script := ""  # geometry script (built-in language or CadQuery), part frame, mm
var cad_tris := PackedVector3Array()  # triangles from the CAD service, mm
var color := Color(0.7, 0.72, 0.78)
var metallic := 0.0
var roughness := 0.5
var opacity := 1.0
var emissive := false
var label := ""
var data := {}
var children: Array[ExplorerNode] = []
var expanded := false
var _parent: WeakRef


## The node's body as a Shapes solid, centred on the origin in its own frame.
func solid() -> Dictionary:
	var d := Shapes.parse_solid({})
	d.merge(geometry, true)
	d["shape"] = shape
	d["axis"] = axis
	d["size"] = size
	d["position"] = Vector3.ZERO
	d["rotation"] = Vector3.ZERO
	return d


func get_parent_node() -> ExplorerNode:
	return _parent.get_ref() if _parent else null


func add_child_node(child: ExplorerNode) -> void:
	child._parent = weakref(self)
	children.append(child)


func path() -> Array[ExplorerNode]:
	var result: Array[ExplorerNode] = []
	var n: ExplorerNode = self
	while n:
		result.push_front(n)
		n = n.get_parent_node()
	return result


func path_names() -> PackedStringArray:
	var names := PackedStringArray()
	for n in path():
		names.append(n.name)
	return names


func is_leaf() -> bool:
	return kind in LEAF_KINDS or (kind == "substance" and formula.strip_edges() == "")


func radius() -> float:
	return maxf(size.x, maxf(size.y, size.z)) * 0.5


func kind_label() -> String:
	return KIND_LABELS.get(kind, kind.capitalize())


func display_label() -> String:
	if label != "":
		return label
	return name + (" ×%d" % quantity if quantity > 1 else "")
