class_name Decomposer
extends Node
## Expands a node into its children. Objects down to materials come from the LLM;
## substances, atoms, nuclei and nucleons are derived locally from physics.
## New layouts are shown at once; the render review and child prefetching run in the background.

const LLM_KINDS := ["object", "assembly", "part", "material"]
const SPATIAL_KINDS := ["assembly", "part"]
const QUARK_COLORS := ["#ff5a5a", "#5aff7a", "#5a8cff"]
const COLOR_NAMES := ["red", "green", "blue"]
const R0_FM := 1.2  # nuclear radius constant: R = r0·A^⅓
const NUCLEON_RADIUS_FM := 0.84  # proton charge radius
const PREFETCH_KINDS := ["assembly"]
const PREFETCH_WORKERS := 2

signal progress(text: String)
## A background review replaced `node`'s children.
signal refined(node: ExplorerNode)
## Background work changed; text is "" when idle.
signal background_changed(text: String)

var llm: LLMClient
var cad: CadClient
var snapshot: Snapshot

var _expanding := {}  # ExplorerNode -> true while expand() runs
var _reviewing := 0
var _prefetch_queue: Array[ExplorerNode] = []
var _prefetch_active := 0
var _generation := 0


## Returns "" on success, otherwise an error message.
func expand(node: ExplorerNode) -> String:
	if node.expanded:
		return ""
	_expanding[node] = true
	var err := await _expand(node)
	_expanding.erase(node)
	if err == "" and node.children.is_empty():
		err = "No components found for %s." % node.name
	if err == "":
		node.expanded = true
	return err


## Drops queued prefetches, e.g. when a new object is searched.
func cancel_background() -> void:
	_generation += 1
	_prefetch_queue.clear()
	_update_background()


func _expand(node: ExplorerNode) -> String:
	if node.kind in LLM_KINDS:
		var on_progress := func(thinking: bool, components: int, seconds: float):
			if thinking:
				progress.emit("Breaking down %s… thinking (%ds)" % [node.name, int(seconds)])
			else:
				progress.emit("Breaking down %s… %d component%s so far (%ds)" % [node.name, components, "" if components == 1 else "s", int(seconds)])
		var res: Dictionary = await llm.decompose(node, on_progress)
		if not res.ok:
			return res.error
		await _apply_checked(node, res.data, res.source)
		return ""
	match node.kind:
		"substance":
			return _expand_substance(node)
		"atom":
			_expand_atom(node)
		"nucleus":
			_expand_nucleus(node)
		"proton", "neutron":
			_expand_nucleon(node)
		_:
			return "%s has no known substructure." % node.name
	return ""


## Applies a decomposition and, for results not yet reviewed, starts a background review of renders.
func _apply_checked(node: ExplorerNode, data: Dictionary, source: String) -> void:
	var mode := llm.mode_for(node)
	_apply_llm(node, data, mode)
	await _prepare_meshes(node, mode)
	var spatial := node.children.any(func(c): return c.kind in SPATIAL_KINDS)
	var unreviewed: bool = source != "sample" and data.get("reviewed", true) == false
	if unreviewed and spatial and llm.settings.review_layout and DisplayServer.get_name() != "headless":
		_review(node, data, mode)
	else:
		_prefetch_children(node)


func _review(node: ExplorerNode, data: Dictionary, mode: String) -> void:
	var gen := _generation
	_reviewing += 1
	_update_background()
	var issues := Validate.check(node, _parent_size(node, data))
	_log("%d layout issue(s) found, reviewing in the background" % issues.size())
	var images: Array = await snapshot.capture(node)
	var rev: Dictionary = await llm.review(node, data, images, issues)
	if rev.ok:
		var merged := _merge_review(data, rev.data)
		llm.save_cache(node, merged)
		# Leave the layout alone once the user has gone deeper into it.
		var busy_below := node.children.any(func(c): return c.expanded or _expanding.has(c))
		if not busy_below:
			node.children.clear()
			_apply_llm(node, merged, mode)
			await _prepare_meshes(node, mode, false)
			_log("review applied (%d changed, %d removed), %d issue(s) remain" % [
				(rev.data.get("children", []) as Array).size(), (rev.data.get("removed", []) as Array).size(),
				Validate.check(node, _parent_size(node, merged)).size()])
			refined.emit(node)
		else:
			_log("review saved for next time; the level is already being explored")
	else:
		_log("review failed, keeping the first result: " + str(rev.error))
	_reviewing -= 1
	_update_background()
	if gen == _generation:
		_prefetch_children(node)


## Applies a review's corrections: changed or added children by name, removals, and the overall size.
static func _merge_review(data: Dictionary, rev: Dictionary) -> Dictionary:
	var out := data.duplicate(true)
	var removed := PackedStringArray()
	for n in rev.get("removed", []):
		removed.append(str(n).strip_edges().to_lower())
	var kids: Array = []
	for c in out.get("children", []):
		if c is Dictionary and not str(c.get("name", "")).strip_edges().to_lower() in removed:
			kids.append(c)
	for c in rev.get("children", []):
		if not c is Dictionary:
			continue
		var key := str(c.get("name", "")).strip_edges().to_lower()
		var replaced := false
		for i in kids.size():
			if str(kids[i].get("name", "")).strip_edges().to_lower() == key:
				kids[i] = c
				replaced = true
				break
		if not replaced:
			kids.append(c)
	out["children"] = kids
	if Shapes.vec(rev.get("size_mm", {})).length() > 0.0:
		out["size_mm"] = rev.size_mm
	out["reviewed"] = true
	return out


## Fetches decompositions of the likeliest next clicks so they open from the cache.
func _prefetch_children(node: ExplorerNode) -> void:
	if not llm.settings.prefetch:
		return
	for c in node.children:
		if c.kind in PREFETCH_KINDS and not c.expanded and not _prefetch_queue.has(c):
			_prefetch_queue.append(c)
	while _prefetch_active < PREFETCH_WORKERS and not _prefetch_queue.is_empty():
		_prefetch_worker()


func _prefetch_worker() -> void:
	_prefetch_active += 1
	while not _prefetch_queue.is_empty():
		var c: ExplorerNode = _prefetch_queue.pop_front()
		if c.expanded or _expanding.has(c) or llm.has_result(c):
			continue
		_update_background()
		var res: Dictionary = await llm.decompose(c)
		_log("prefetched %s: %s" % [c.kind, "ok" if res.ok else str(res.get("error", "failed"))])
	_prefetch_active -= 1
	_update_background()


func _update_background() -> void:
	var parts := PackedStringArray()
	if _reviewing > 0:
		parts.append("Refining layout…")
	var pending := _prefetch_queue.size() + _prefetch_active
	if _prefetch_active > 0 and pending > 0:
		parts.append("Preloading %d sub-assembl%s…" % [pending, "y" if pending == 1 else "ies"])
	background_changed.emit("  ·  ".join(parts))


## Fetches CadQuery meshes for parts described by CAD scripts.
func _prepare_meshes(node: ExplorerNode, mode: String, report := true) -> void:
	if mode != "cad":
		return
	for c in node.children:
		if c.geo_script == "" or not c.cad_tris.is_empty():
			continue
		if report:
			progress.emit("Building %s in CadQuery…" % c.name)
		var res: Dictionary = await cad.fetch(c.geo_script)
		if res.ok:
			c.cad_tris = res.tris
			c.data.erase("cad_error")
		else:
			c.data["cad_error"] = res.error
			_log("CAD build failed for a part: " + str(res.error).left(200))


func _parent_size(node: ExplorerNode, data: Dictionary) -> Vector3:
	return Shapes.vec(data.get("size_mm", {})) if node.kind == "object" else node.size


func _log(message: String) -> void:
	print("[%s] [Layout] %s" % [Time.get_datetime_string_from_system(), message])


func _apply_llm(node: ExplorerNode, data: Dictionary, mode: String) -> void:
	if node.description == "":
		node.description = str(data.get("summary", ""))
	if node.kind == "object":
		var s := Shapes.vec(data.get("size_mm", {}))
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
			var solid := Shapes.parse_solid(c)
			child.shape = solid.shape
			child.axis = solid.axis
			child.size = solid.size
			child.position = solid.position
			child.rotation_deg = solid.rotation
			child.geometry = solid
			var features: Array = (c.features as Array).duplicate() if c.get("features") is Array else []
			# Older cached results describe holes as "cutouts".
			if c.get("cutouts") is Array:
				for cut in c.cutouts:
					if cut is Dictionary:
						var f: Dictionary = cut.duplicate()
						f["op"] = "subtract"
						features.append(f)
			for f in features.slice(0, Shapes.MAX_FEATURES):
				if f is Dictionary:
					child.features.append(Shapes.parse_feature(f))
			child.geo_script = str(c.get("script", "")).strip_edges()
			if child.geo_script != "":
				child.data["script_lang"] = mode
			child.data["source"] = c
			spatial.append(child)
		else:
			child.shape = "box" if child.kind == "material" else "sphere"
			loose.append(child)
		node.add_child_node(child)
	_spread_if_stacked(spatial)
	_layout_loose(loose, spatial)
	node.data["unit_m"] = 0.001 if not spatial.is_empty() else -1.0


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
	node.data["note"] = note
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
	var points := _pack_nucleons(a, rng)
	for i in a:
		var n := ExplorerNode.new()
		n.kind = "proton" if is_proton[i] else "neutron"
		n.name = "Proton" if is_proton[i] else "Neutron"
		n.label = "p⁺" if is_proton[i] else "n⁰"
		n.position = points[i]
		n.size = Vector3.ONE * NUCLEON_RADIUS_FM * 2.0
		n.color = Color(0.92, 0.28, 0.24) if is_proton[i] else Color(0.55, 0.65, 0.8)
		n.roughness = 0.45
		if is_proton[i]:
			n.description = "Baryon made of two up quarks and one down quark held together by gluons. Charge +1 e, mass 938.27 MeV/c², radius ≈ 0.84 fm. Only ~1% of its mass comes from the quarks' rest mass; the rest is gluon field energy."
		else:
			n.description = "Baryon made of one up quark and two down quarks held together by gluons. Charge 0, mass 939.57 MeV/c², about the size of a proton. A free neutron decays in about 15 minutes; inside a stable nucleus it lasts indefinitely."
		node.add_child_node(n)
	node.data["note"] = "Liquid-drop picture: nucleons fill a sphere of radius ≈ 1.2·A^⅓ = %.1f fm at a nearly constant density (≈ 0.16 nucleons per fm³ in the interior), protons and neutrons mixed throughout. They have no fixed positions; this is one snapshot of a quantum liquid." % (R0_FM * pow(a, 1.0 / 3.0))
	node.data["unit_m"] = 1e-15


## Nucleon centres (fm) spread through a sphere of radius R = r0·A^⅓ without overlapping,
## by relaxing random points.
static func _pack_nucleons(a: int, rng: RandomNumberGenerator) -> Array[Vector3]:
	var points: Array[Vector3] = []
	if a == 1:
		points.append(Vector3.ZERO)
		return points
	var limit := R0_FM * pow(a, 1.0 / 3.0) - NUCLEON_RADIUS_FM * 0.5
	var min_d := NUCLEON_RADIUS_FM * 2.0
	for i in a:
		var p := Vector3.ONE
		while p.length_squared() > 1.0:
			p = Vector3(rng.randf_range(-1, 1), rng.randf_range(-1, 1), rng.randf_range(-1, 1))
		points.append(p * limit)
	for iteration in 120:
		var moved := false
		for i in a:
			for j in range(i + 1, a):
				var d := points[j] - points[i]
				var l2 := d.length_squared()
				if l2 >= min_d * min_d:
					continue
				var l := sqrt(l2)
				var dir := d / l if l > 1e-6 else Vector3(rng.randf_range(-1, 1), rng.randf_range(-1, 1), rng.randf_range(-1, 1)).normalized()
				var push := dir * (min_d - l) * 0.5
				points[i] -= push
				points[j] += push
				moved = true
		for i in a:
			if points[i].length() > limit:
				points[i] = points[i].normalized() * limit
		if not moved:
			break
	return points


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
	node.data["note"] = "Shown: the three valence quarks and the gluon flux tubes binding them. Real nucleons also seethe with short-lived virtual quark–antiquark pairs (\"sea quarks\")."
