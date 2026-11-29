class_name Decomposer
extends Node
## Expands a node into its children. Objects down to materials come from the LLM;
## substances, atoms, nuclei and nucleons are derived locally from physics.

const LLM_KINDS := ["object", "assembly", "part", "material"]
const SPATIAL_KINDS := ["assembly", "part"]
const QUARK_COLORS := ["#ff5a5a", "#5aff7a", "#5a8cff"]
const COLOR_NAMES := ["red", "green", "blue"]

var llm: LLMClient


## Returns "" on success, otherwise an error message.
func expand(node: ExplorerNode) -> String:
	if node.expanded:
		return ""
	if node.kind in LLM_KINDS:
		var res: Dictionary = await llm.decompose(node)
		if not res.ok:
			return res.error
		_apply_llm(node, res.data)
	else:
		match node.kind:
			"substance":
				var err := _expand_substance(node)
				if err != "":
					return err
			"atom":
				_expand_atom(node)
			"nucleus":
				_expand_nucleus(node)
			"proton", "neutron":
				_expand_nucleon(node)
			_:
				return "%s has no known substructure." % node.name
	if node.children.is_empty():
		return "No components found for %s." % node.name
	node.expanded = true
	return ""


func _apply_llm(node: ExplorerNode, data: Dictionary) -> void:
	if node.description == "":
		node.description = str(data.get("summary", ""))
	if node.kind == "object":
		var s := _vec(data.get("size_mm", {}))
		if s.length() > 0.0:
			node.size = s
	var spatial: Array[ExplorerNode] = []
	var loose: Array[ExplorerNode] = []
	for c in data.get("children", []):
		if not c is Dictionary:
			continue
		var child := ExplorerNode.new()
		child.name = str(c.get("name", "Unnamed"))
		child.kind = str(c.get("kind", "part"))
		if not child.kind in ["assembly", "part", "material", "substance"]:
			child.kind = "part"
		child.description = str(c.get("description", ""))
		child.formula = str(c.get("formula", "")).strip_edges()
		child.quantity = maxi(1, int(c.get("quantity", 1)))
		child.fraction = float(c.get("fraction_percent", 0.0))
		child.shape = str(c.get("shape", "box"))
		child.axis = str(c.get("axis", "y"))
		var hex := str(c.get("color_hex", ""))
		if Color.html_is_valid(hex):
			child.color = Color.html(hex)
		child.metallic = clampf(float(c.get("metallic", 0.0)), 0.0, 1.0)
		child.roughness = clampf(float(c.get("roughness", 0.5)), 0.03, 1.0)
		child.opacity = clampf(float(c.get("opacity", 1.0)), 0.15, 1.0)
		if child.kind in SPATIAL_KINDS:
			child.size = _vec(c.get("size_mm", {})).abs()
			if child.size.length() < 0.001:
				child.size = Vector3.ONE * 10.0
			child.size = child.size.max(Vector3.ONE * child.size[child.size.max_axis_index()] * 0.02)
			child.position = _vec(c.get("position_mm", {}))
			for pt in c.get("profile", []):
				if pt is Dictionary:
					child.profile.append(Vector2(float(pt.get("x", 0.0)), float(pt.get("y", 0.0))))
			child.corner_radius = maxf(0.0, float(c.get("corner_radius_mm", 0.0)))
			for cut in c.get("cutouts", []).slice(0, 4):
				if cut is Dictionary:
					child.cutouts.append({
						"shape": "cylinder" if cut.get("shape") == "cylinder" else "box",
						"axis": str(cut.get("axis", "y")),
						"size": _vec(cut.get("size_mm", {})).abs(),
						"position": _vec(cut.get("position_mm", {})),
					})
			spatial.append(child)
		else:
			child.shape = "box" if child.kind == "material" else "sphere"
			loose.append(child)
		node.add_child_node(child)
	_spread_if_stacked(spatial)
	_layout_loose(loose, spatial)
	node.data["unit_m"] = 0.001 if not spatial.is_empty() else -1.0


func _vec(d) -> Vector3:
	if not d is Dictionary:
		return Vector3.ZERO
	return Vector3(float(d.get("x", 0.0)), float(d.get("y", 0.0)), float(d.get("z", 0.0)))


## If the LLM put every part at the same spot, line them up instead.
func _spread_if_stacked(spatial: Array[ExplorerNode]) -> void:
	if spatial.size() < 2:
		return
	for c in spatial:
		if c.position.distance_to(spatial[0].position) > 0.01:
			return
	var x := 0.0
	for c in spatial:
		c.position = Vector3(x + c.size.x * 0.5, 0, 0)
		x += c.size.x * 1.3
	for c in spatial:
		c.position.x -= x * 0.5


## Materials and substances have no real placement; show them as a row of samples sized by fraction.
func _layout_loose(loose: Array[ExplorerNode], spatial: Array[ExplorerNode]) -> void:
	if loose.is_empty():
		return
	var base := 1.0
	var y := 0.0
	if not spatial.is_empty():
		var lo := Vector3.INF
		var hi := -Vector3.INF
		for c in spatial:
			lo = lo.min(c.position - c.size * 0.5)
			hi = hi.max(c.position + c.size * 0.5)
		base = maxf((hi - lo)[(hi - lo).max_axis_index()] / 6.0, 0.001)
		y = lo.y - base * 1.5
	var x := 0.0
	for c in loose:
		var f := c.fraction if c.fraction > 0.0 else 50.0
		var d := base * (0.6 + 0.9 * pow(f / 100.0, 1.0 / 3.0))
		c.size = Vector3.ONE * d
		c.position = Vector3(x + d * 0.5, y, 0)
		x += d + base * 0.5
	var width := x - base * 0.5
	for c in loose:
		c.position.x -= width * 0.5


func _expand_substance(node: ExplorerNode) -> String:
	var counts := Chemistry.parse_formula(node.formula)
	if counts.is_empty():
		return "Could not parse the formula \"%s\"." % node.formula
	var s := Chemistry.build_structure(counts, node.formula.hash())
	var symbols: Array[String] = s.symbols
	var positions: Array[Vector3] = s.positions
	for i in symbols.size():
		var el := Chemistry.element(symbols[i])
		var atom := ExplorerNode.new()
		atom.kind = "atom"
		atom.name = "%s atom" % el.name
		atom.label = symbols[i]
		atom.data = {"symbol": symbols[i], "z": el.z, "a": el.a}
		atom.position = positions[i]
		var period := Chemistry.shell_occupancy(el.z).size()
		atom.size = Vector3.ONE * (0.42 if symbols[i] == "H" else 0.55 + 0.05 * period)
		atom.color = Chemistry.element_color(symbols[i])
		atom.roughness = 0.35
		atom.metallic = 0.6 if s.lattice and not symbols[i] in Chemistry.NOBLE else 0.0
		var shells := Chemistry.shell_occupancy(el.z)
		atom.description = "%s (Z = %d). Most common isotope: %s-%d, with %d protons and %d neutrons. Electron shells: %s." % [
			el.name, el.z, symbols[i], el.a, el.z, el.a - el.z, ", ".join(shells.map(func(e): return str(e)))]
		node.add_child_node(atom)
	node.data["bonds"] = s.bonds
	node.data["unit_m"] = 1.4e-10
	var note := ""
	if s.lattice:
		note = "Shown as a small schematic crystal lattice of %s atoms." % symbols[0]
	elif s.truncated:
		note = "Large formula: showing a reduced, representative fragment."
	else:
		note = "Schematic structure: bonds are approximated, not exact geometry."
	if not node.description.contains(note):
		node.description = (node.description + "\n\n" + note).strip_edges()
	return ""


func _expand_atom(node: ExplorerNode) -> void:
	var z: int = node.data.z
	var a: int = node.data.a
	var sym: String = node.data.symbol
	var nucleus := ExplorerNode.new()
	nucleus.kind = "nucleus"
	nucleus.name = "Nucleus (%s-%d)" % [sym, a]
	nucleus.data = node.data.duplicate()
	nucleus.size = Vector3.ONE * 0.9
	nucleus.color = Color(1.0, 0.55, 0.3)
	nucleus.emissive = true
	var radius_fm := 1.2 * pow(a, 1.0 / 3.0)
	nucleus.description = "%d protons and %d neutrons bound by the residual strong force. Real radius ≈ %.1f fm, tens of thousands of times smaller than the atom; enlarged here so you can see it." % [z, a - z, radius_fm]
	node.add_child_node(nucleus)

	var shells := Chemistry.shell_occupancy(z)
	var shell_data: Array = []
	for k in shells.size():
		var r := 1.3 + 0.75 * k
		var basis := Basis.from_euler(Vector3(0.35 + k * 0.9, k * 1.7, 0.2 * k))
		shell_data.append({"radius": r, "basis": basis})
		var count := shells[k]
		for e in count:
			var phase := TAU * e / count
			var electron := ExplorerNode.new()
			electron.kind = "electron"
			electron.name = "Electron (shell %s)" % "KLMNOPQ"[k]
			electron.size = Vector3.ONE * 0.16
			electron.color = Color(0.3, 0.85, 1.0)
			electron.emissive = true
			electron.position = basis * Vector3(cos(phase), 0, sin(phase)) * r
			electron.data = {"orbit": {"radius": r, "basis": basis, "phase": phase, "speed": 1.2 / (k + 1)}}
			electron.description = "Fundamental lepton: charge −1 e, mass 0.511 MeV/c², spin ½. No known substructure. Real electrons occupy fuzzy orbitals; the circular Bohr orbits here are a simplification."
			node.add_child_node(electron)
	node.data["shells"] = shell_data
	node.data["unit_m"] = 5.29e-11


func _expand_nucleus(node: ExplorerNode) -> void:
	var z: int = node.data.z
	var a: int = node.data.a
	var rng := RandomNumberGenerator.new()
	rng.seed = a * 1000 + z
	var is_proton: Array[bool] = []
	for i in a:
		is_proton.append(i < z)
	for i in range(a - 1, 0, -1):
		var j := rng.randi_range(0, i)
		var t := is_proton[i]
		is_proton[i] = is_proton[j]
		is_proton[j] = t
	var big_r := 0.55 * pow(a, 1.0 / 3.0)
	var golden := PI * (3.0 - sqrt(5.0))
	for i in a:
		var r := big_r * pow((i + 0.5) / a, 1.0 / 3.0)
		var yy := 1.0 - 2.0 * (i + 0.5) / a
		var ring := sqrt(maxf(0.0, 1.0 - yy * yy))
		var dir := Vector3(cos(golden * i * 7.0) * ring, yy, sin(golden * i * 7.0) * ring)
		var n := ExplorerNode.new()
		n.kind = "proton" if is_proton[i] else "neutron"
		n.name = "Proton" if is_proton[i] else "Neutron"
		n.label = "p⁺" if is_proton[i] else "n⁰"
		n.position = dir * r if a > 1 else Vector3.ZERO
		n.size = Vector3.ONE * 0.95
		n.color = Color(0.92, 0.28, 0.24) if is_proton[i] else Color(0.55, 0.65, 0.8)
		n.roughness = 0.45
		if is_proton[i]:
			n.description = "Baryon made of two up quarks and one down quark held together by gluons. Charge +1 e, mass 938.27 MeV/c², radius ≈ 0.84 fm. Only ~1% of its mass comes from the quarks' rest mass; the rest is gluon field energy."
		else:
			n.description = "Baryon made of one up quark and two down quarks held together by gluons. Charge 0, mass 939.57 MeV/c². A free neutron decays in about 15 minutes; inside a stable nucleus it lasts indefinitely."
		node.add_child_node(n)
	node.data["unit_m"] = 1.7e-15


func _expand_nucleon(node: ExplorerNode) -> void:
	var flavors := ["u", "u", "d"] if node.kind == "proton" else ["u", "d", "d"]
	for i in 3:
		var f: String = flavors[i]
		var angle := TAU * i / 3.0 + PI / 2.0
		var q := ExplorerNode.new()
		q.kind = "quark"
		q.name = "Up quark" if f == "u" else "Down quark"
		q.label = f
		q.position = Vector3(cos(angle), sin(angle), 0) * 1.0
		q.size = Vector3.ONE * 0.5
		q.color = Color.html(QUARK_COLORS[i])
		q.emissive = true
		q.data = {"jitter": 0.12, "seed": i * 2.1}
		var props := "charge +⅔ e, mass ≈ 2.2 MeV/c²" if f == "u" else "charge −⅓ e, mass ≈ 4.7 MeV/c²"
		q.description = "Fundamental fermion: %s, spin ½. Colour charge shown as %s (the three quarks always combine to colour-neutral). No known substructure: this is the bottom of the Standard Model." % [props, COLOR_NAMES[i]]
		node.add_child_node(q)
	node.data["gluons"] = true
	node.data["unit_m"] = 0.6e-15
	node.description += "\n\nShown: the three valence quarks and the gluon flux tubes binding them. Real nucleons also seethe with short-lived virtual quark–antiquark pairs (\"sea quarks\")."
