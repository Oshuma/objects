class_name SampleCatalog
extends RefCounted
## Offline decomposition data in the same shape the LLM returns. Lets "ink pen" work without an API key.
## Keys are either a full lowercase path ("ink pen > ink refill") or "#" + item name.

static var _data := {}


static func lookup(path: PackedStringArray, item_name: String) -> Dictionary:
	if _data.is_empty():
		_build()
	var key := " > ".join(path).to_lower()
	if _data.has(key):
		return _data[key]
	if path.size() > 1 and _data.has("#" + item_name.to_lower()):
		return _data["#" + item_name.to_lower()]
	return {}


static func _part(name: String, kind: String, desc: String, shape: String, size: Vector3, pos: Vector3,
		axis: String, color: String, metallic := 0.0, roughness := 0.5, opacity := 1.0) -> Dictionary:
	return {
		"name": name, "kind": kind, "description": desc, "formula": "", "quantity": 1,
		"fraction_percent": 0.0, "shape": shape, "axis": axis,
		"size_mm": {"x": size.x, "y": size.y, "z": size.z},
		"position_mm": {"x": pos.x, "y": pos.y, "z": pos.z},
		"color_hex": color, "metallic": metallic, "roughness": roughness, "opacity": opacity,
		"rotation_deg": {"x": 0, "y": 0, "z": 0}, "profile": [], "profile_end": [], "path_mm": [],
		"wire_diameter_mm": 0.0, "turns": 0.0, "revolve_deg": 360.0, "corner_radius_mm": 0.0,
		"edge_radius_mm": 0.0, "features": [], "script": "",
	}


## Turns a part into a lathe or extrusion with the given [x, y] or [x, y, fillet] profile points.
static func _profiled(d: Dictionary, shape: String, points: Array) -> Dictionary:
	d["shape"] = shape
	d["profile"] = points.map(func(pt): return {"x": pt[0], "y": pt[1], "r": pt[2] if pt.size() > 2 else 0.0})
	return d


static func _with(d: Dictionary, key: String, value) -> Dictionary:
	d[key] = value
	return d


## Adds a feature solid ("add" or "subtract") positioned relative to the part's centre.
static func _feature(d: Dictionary, op: String, shape: String, axis: String, size: Vector3, pos: Vector3, edge_radius := 0.0) -> Dictionary:
	var f := _part("", "part", "", shape, size, pos, axis, "")
	f["op"] = op
	f["edge_radius_mm"] = edge_radius
	f.merge({"pattern": "none", "pattern_count": 1, "pattern_vector_mm": [0, 0, 0], "pattern_axis": "y", "pattern_angle_deg": 360}, true)
	d["features"].append(f)
	return d


static func _hexagon(r: float, fillet := 0.0) -> Array:
	var pts := []
	for i in 6:
		var a := TAU * i / 6.0
		pts.append([r * cos(a), r * sin(a), fillet])
	return pts


static func _mat(name: String, kind: String, desc: String, fraction: float, color: String,
		formula := "", metallic := 0.0, roughness := 0.5) -> Dictionary:
	var d := _part(name, kind, desc, "sphere", Vector3.ZERO, Vector3.ZERO, "y", color, metallic, roughness)
	d["fraction_percent"] = fraction
	d["formula"] = formula
	return d


static func _entry(summary: String, children: Array) -> Dictionary:
	return {"summary": summary, "size_mm": {"x": 0, "y": 0, "z": 0}, "children": children}


static func _build() -> void:
	_data["ink pen"] = _entry(
		"A disposable capped ballpoint pen. A clear barrel holds a replaceable ink refill whose brass tip carries a tiny tungsten-carbide ball that rolls ink onto paper.",
		[
			_feature(_feature(_with(_profiled(_part("Barrel", "part", "Clear hexagonal body that holds the refill and is gripped while writing. A small side hole equalises air pressure as ink is used.",
				"extrusion", Vector3(118, 8, 6.93), Vector3(-1, 0, 0), "x", "#dbe7f0", 0.0, 0.1, 0.35), "extrusion", _hexagon(4.0, 0.6)), "edge_radius_mm", 0.5),
				"subtract", "cylinder", "x", Vector3(120, 3.6, 3.6), Vector3.ZERO),
				"subtract", "cylinder", "y", Vector3(1, 3, 1), Vector3(10, 2.5, 0)),
			_profiled(_part("Ink refill", "assembly", "Replaceable cartridge: ink reservoir tube, ink column, follower plug and writing tip.",
				"lathe", Vector3(125, 3.2, 3.2), Vector3(-7.5, 0, 0), "x", "#f2f2f2", 0.0, 0.3, 0.9), "lathe",
				[[0, -62.5], [0.25, -62.5], [0.6, -61.8], [1.3, -51], [1.5, -48.5], [1.6, -48.5], [1.6, 62.5], [0, 62.5]]),
			_profiled(_part("End plug", "part", "Push-fit plug that seals the back of the barrel and holds the refill in place.",
				"lathe", Vector3(8, 6.5, 6.5), Vector3(61, 0, 0), "x", "#1f4fbf", 0.0, 0.4), "lathe",
				[[0, -4], [1.7, -4], [1.8, -3], [3.0, -3], [3.25, -2.6], [3.25, 2.8], [2.6, 4], [0, 4]]),
			_feature(_feature(_feature(_feature(_profiled(_part("Cap", "part", "Protective cap with an integrated pocket clip. Shown removed; its vent hole is a safety feature against choking.",
				"lathe", Vector3(52, 10, 10), Vector3(-30, 0, 18), "x", "#1f4fbf", 0.0, 0.35, 0.92), "lathe",
				[[0, -26], [2.5, -26, 0.8], [4.6, -23.5, 1.5], [4.8, -20], [4.8, 24], [5.0, 25], [5.0, 26], [4.2, 26], [4.2, -23], [0, -23]]),
				"add", "box", "x", Vector3(5, 1.8, 3), Vector3(-20.5, 5.1, 0), 0.4),
				"add", "box", "x", Vector3(38, 0.9, 3), Vector3(-3, 6.2, 0), 0.3),
				"add", "sphere", "x", Vector3(2.6, 1.8, 3), Vector3(15.5, 5.6, 0)),
				"subtract", "cylinder", "x", Vector3(6, 1.4, 1.4), Vector3(-25, 0, 0)),
		])

	_data["ink pen > ink refill"] = _entry(
		"The refill is the working heart of the pen: a narrow tube of viscous oil-based ink capped by a precision tip.",
		[
			_profiled(_part("Writing tip", "assembly", "Brass socket holding the rolling ball. Capillary channels inside feed ink to the ball.",
				"lathe", Vector3(14, 3, 3), Vector3(-55.5, 0, 0), "-x", "#c8a548", 0.9, 0.25), "lathe",
				[[0, -7], [1.5, -7], [1.5, -3], [1.3, 0], [0.6, 6.4], [0.45, 7], [0, 7]]),
			_part("Ink reservoir tube", "part", "Thin extruded plastic tube that stores the ink.",
				"tube", Vector3(111, 3.2, 3.2), Vector3(7, 0, 0), "x", "#eef3f6", 0.0, 0.2, 0.4),
			_part("Ink column", "part", "Thick, oil-based paste ink. Its high viscosity stops it leaking but lets the ball drag it out.",
				"cylinder", Vector3(70, 2.2, 2.2), Vector3(-12.5, 0, 0), "x", "#1b2a8f", 0.0, 0.3),
			_part("Follower plug", "part", "Grease plug that rides behind the ink, preventing it from drying or flowing backwards.",
				"cylinder", Vector3(5, 2.2, 2.2), Vector3(25, 0, 0), "x", "#e9e2c4", 0.0, 0.6, 0.85),
		])

	_data["ink pen > ink refill > writing tip"] = _entry(
		"A ballpoint tip is a precision bearing: a hard ball held by a crimped brass rim, wetted by ink from behind.",
		[
			_part("Ball", "part", "1.0 mm sphere that rolls in the socket, picking up ink on its back side and depositing it on paper.",
				"sphere", Vector3(1, 1, 1), Vector3(-6.8, 0, 0), "y", "#a7adb3", 1.0, 0.1),
			_profiled(_part("Socket", "part", "Precision-machined brass housing. Its rim is crimped around the ball to retain it while letting it spin freely.",
				"lathe", Vector3(13.5, 3, 3), Vector3(0.25, 0, 0), "-x", "#c8a548", 0.9, 0.25), "lathe",
				[[0, -6.75], [1.5, -6.75], [1.5, -2.5], [1.25, 0.5], [0.62, 6.45], [0.52, 6.75], [0.4, 6.75], [0.3, 6.6], [0, 6.5]]),
		])

	var polypropylene := _mat("Polypropylene", "material", "Tough, cheap, chemically resistant thermoplastic, ideal for injection-moulded parts.", 98, "#1f4fbf")
	var pigment := _mat("Copper phthalocyanine blue", "material", "Intense, lightfast blue pigment used to colour plastics.", 2, "#0f3a9c")
	_data["#barrel"] = _entry("Injection-moulded clear plastic.", [
		_mat("Polystyrene (GPPS)", "material", "General-purpose polystyrene: rigid and glass-clear, so you can see the ink level.", 100, "#e4eef5")])
	_data["#cap"] = _entry("Coloured polypropylene moulding.", [polypropylene, pigment])
	_data["#end plug"] = _data["#cap"]
	var pp_tube := polypropylene.duplicate()
	pp_tube["fraction_percent"] = 100.0
	pp_tube["color_hex"] = "#eef3f6"
	_data["#ink reservoir tube"] = _entry("Extruded polypropylene tube.", [pp_tube])
	_data["#ink column"] = _entry("A column of ballpoint ink paste.", [
		_mat("Oil-based ballpoint ink", "material", "Dye dissolved in glycol-ether and alcohol solvents, thickened with resins.", 100, "#1b2a8f")])
	_data["#follower plug"] = _entry("A plug of follower grease.", [
		_mat("Follower grease", "material", "Non-drying gel that seals the back of the ink column.", 100, "#e9e2c4")])
	_data["#ball"] = _entry("A sintered, polished ball.", [
		_mat("Cemented tungsten carbide", "material", "Extremely hard ceramic grains bound in cobalt; resists wear from rolling on paper.", 100, "#a7adb3", "", 0.9, 0.15)])
	_data["#socket"] = _entry("Machined from brass wire.", [
		_mat("Free-cutting brass (CW614N)", "material", "Copper-zinc alloy with a little lead so it machines cleanly into tiny precise parts.", 100, "#c8a548", "", 0.9, 0.3)])

	_data["#polystyrene (gpps)"] = _entry("A polymer of styrene.", [
		_mat("Polystyrene (repeat unit)", "substance", "Long chains of -CH2-CH(C6H5)- units; the benzene rings make it rigid and clear.", 100, "#e4eef5", "C8H8")])
	_data["#polypropylene"] = _entry("A polymer of propylene.", [
		_mat("Polypropylene (repeat unit)", "substance", "Chains of -CH2-CH(CH3)- units.", 100, "#d9dde6", "C3H6")])
	_data["#copper phthalocyanine blue"] = _entry("A synthetic organometallic pigment.", [
		_mat("Copper phthalocyanine", "substance", "A flat ring of four linked isoindole units around a central copper atom.", 100, "#0f3a9c", "C32H16CuN8")])
	_data["#oil-based ballpoint ink"] = _entry("Typical ballpoint ink composition.", [
		_mat("2-Phenoxyethanol", "substance", "Main solvent: dissolves the dye and evaporates slowly.", 40, "#d8e6ff", "C8H10O2"),
		_mat("Benzyl alcohol", "substance", "Co-solvent that adjusts drying and flow.", 15, "#e6f0ff", "C7H8O"),
		_mat("Crystal violet", "substance", "Triarylmethane dye that gives the ink its blue-violet colour.", 20, "#5b2a9c", "C25H30ClN3"),
		_mat("Oleic acid", "substance", "Fatty acid lubricant that helps the ball roll smoothly.", 15, "#f2e6b0", "C18H34O2"),
		_mat("Polyvinylpyrrolidone (repeat unit)", "substance", "Resin that thickens the ink and helps it bind to paper.", 10, "#f5f0e0", "C6H9NO"),
	])
	_data["#follower grease"] = _entry("A thickened polymer oil.", [
		_mat("Polybutene (repeat unit)", "substance", "Sticky, non-drying synthetic oil.", 85, "#efe6c0", "C4H8"),
		_mat("Fumed silica", "substance", "Nano-sized silica particles that turn the oil into a gel.", 15, "#f7f7f7", "SiO2"),
	])
	_data["#cemented tungsten carbide"] = _entry("Tungsten carbide grains sintered with a cobalt binder.", [
		_mat("Tungsten carbide", "substance", "One of the hardest known compounds (Mohs ~9).", 94, "#8d939a", "WC", 0.8, 0.2),
		_mat("Cobalt", "substance", "Metallic binder that holds the carbide grains together and adds toughness.", 6, "#9fa8b8", "Co", 1.0, 0.25),
	])
	_data["#free-cutting brass (cw614n)"] = _entry("CuZn39Pb3 alloy.", [
		_mat("Copper", "substance", "Base metal of the alloy; ductile and corrosion resistant.", 58, "#c88033", "Cu", 1.0, 0.25),
		_mat("Zinc", "substance", "Strengthens copper and lowers its cost.", 39, "#9da3b0", "Zn", 1.0, 0.3),
		_mat("Lead", "substance", "Insoluble droplets that break chips during machining.", 3, "#6b6e78", "Pb", 1.0, 0.4),
	])
