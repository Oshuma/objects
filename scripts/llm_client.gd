class_name LLMClient
extends Node
## Asks Claude (Messages API, structured outputs) to decompose an item one level.

const API_URL := "https://api.anthropic.com/v1/messages"
const CACHE_DIR := "user://cache"

const SYSTEM_PROMPT := """You are the decomposition engine of a 3D exploration tool that lets people break any object down into its parts, then its materials, then the chemical substances those materials are made of. The app itself handles everything below the substance level (molecules, atoms, nuclei, quarks), so you stop at substances with chemical formulas.

Each request names one item. Return its direct components only, exactly one level down.

Kinds:
- assembly: a component made of several distinct physical pieces that can be broken down further.
- part: a single physical piece (one moulding, one machined piece, one spring, a volume of fluid).
- material: a named engineering material or mixture (e.g. "ABS plastic", "304 stainless steel", "oil-based ink", "soda-lime glass").
- substance: a chemically defined substance with a formula (e.g. "Iron" Fe, "Water" H2O, "Polypropylene (repeat unit)" C3H6).

What to return depends on the item's kind:
- object or assembly: its sub-assemblies and parts (typically 3-12). Group numerous identical small pieces into one child with a quantity (e.g. "Screws", quantity 12).
- part: if the part is really several pieces, return those as parts; otherwise return the materials it is made of, with mass percentages summing to about 100.
- material: the substances it is made of, with mass percentages. Use the repeat-unit formula for polymers, the elements for alloys, and a single substance for a pure material. At most 8 substances; additives under 1% may be omitted.
If the searched object is itself a homogeneous material or substance (e.g. "water", "a diamond", "gold bar"), return materials or substances directly.

Geometry (assembly and part children only):
- Units are millimetres. The origin is the centre of the item being decomposed; +Y is up. Long objects lie along the X axis.
- size_mm is the child's bounding box along X, Y and Z in its placed orientation; position_mm is the centre of that box in the assembled item. Children may nest inside each other as in reality (e.g. a refill inside a barrel); the app offers an exploded view.
- shape describes the part's form. Prefer the detailed shapes whenever they look closer to the real part:
  - lathe: anything turned or rotationally symmetric (pen barrels, caps, nozzles, bottles, bolts, knobs, bulbs). profile is the closed outline of half the cross-section as points (x = radius, y = position along axis, mm), traced from the axis out, along the outside and back to the axis; for hollow parts go up the outside wall and back down the inside wall. Include chamfers, tapers, steps and grooves. axis is the symmetry axis; +y in the profile points toward the axis direction.
  - extrusion: flat-profiled parts (clips, brackets, gears, keys, plates, hexagonal barrels, phone bodies). profile is the closed outline (no self-intersections) in the plane of the two axes other than axis, in X, Y, Z order (axis "z": x->X, y->Y; axis "y": x->X, y->Z; axis "x": x->Y, y->Z); it is extruded through the full size along axis.
  - rounded_box: boxy parts with rounded edges (casings, keycaps, batteries); set corner_radius_mm.
  - box, sphere, cylinder, tube, capsule, cone, torus: simple primitives when nothing better fits. For cylinder, tube, capsule and cone, axis is the long axis, and a cone's tip points toward the axis direction (e.g. "-x"). For torus, axis is the ring's normal. Boxes and spheres ignore axis.
  Profiles use 4-24 points and are scaled to fit size_mm, so keep their proportions realistic. Use an empty profile for other shapes, and 0 for corner_radius_mm unless the shape is rounded_box.
- cutouts: up to 4 holes, bores or slots subtracted from a part (e.g. the bore through a barrel, a vent hole, a screw hole). Each is a box or cylinder with its own axis, size_mm and position_mm relative to the part's centre, in the same orientation as the placed part. Use an empty list when there are none.
- Use realistic dimensions, colours (hex like "#aabbcc"), metallic (0-1), roughness (0-1) and opacity (1 = opaque; lower for clear plastic or glass).
For material and substance children, set size_mm and position_mm to zero, profile and cutouts to empty lists; the app lays them out.

formula: element symbols with counts, parentheses allowed (e.g. "C8H8", "Ca(OH)2", "CuSO4·5H2O"); no charges and no "n". Use an empty string for anything that is not a substance.
summary: one to three sentences describing the item being decomposed. size_mm at the top level is that item's overall bounding box (zeros if not meaningful).
description: one or two informative sentences about what the component is and what it does, or why that material is used.
quantity: number of identical copies (1 if unique). fraction_percent: mass percentage for materials and substances, 0 for assemblies and parts."""


var settings: Settings


func decompose(node: ExplorerNode) -> Dictionary:
	var path := node.path_names()
	var sample := SampleCatalog.lookup(path, node.name)
	if not sample.is_empty():
		return {"ok": true, "data": sample}

	var cache_path := "%s/%s.json" % [CACHE_DIR, " > ".join(path).to_lower().md5_text()]
	if settings.use_cache and FileAccess.file_exists(cache_path):
		var cached = JSON.parse_string(FileAccess.get_file_as_string(cache_path))
		if cached is Dictionary:
			return {"ok": true, "data": cached}

	var key := settings.effective_api_key()
	if key == "":
		return {"ok": false, "error": "No API key. Add an Anthropic API key in Settings, or try the offline demo: \"ink pen\"."}

	var body := {
		"model": settings.model,
		"max_tokens": 16000,
		"system": SYSTEM_PROMPT,
		"output_config": {"effort": settings.effort, "format": {"type": "json_schema", "schema": _schema()}},
		"messages": [{"role": "user", "content": _prompt(node, path)}],
	}
	var headers := PackedStringArray([
		"content-type: application/json",
		"x-api-key: " + key,
		"anthropic-version: 2026-10-21",
	])
	# Haiku has no server-side refusal fallback.
	if not settings.model.begins_with("claude-haiku"):
		body["fallbacks"] = "default"
		headers.append("anthropic-beta: server-side-fallback-2026-07-01")

	var http := HTTPRequest.new()
	http.timeout = 300.0
	add_child(http)
	_log("request provider=anthropic model=%s effort=%s fallbacks=%s" % [settings.model, settings.effort, body.has("fallbacks")])
	var started := Time.get_ticks_msec()
	var err := http.request(API_URL, headers, HTTPClient.METHOD_POST, JSON.stringify(body))
	if err != OK:
		http.queue_free()
		_log("failed to start request (error %d)" % err)
		return {"ok": false, "error": "Could not start request (error %d)." % err}
	var res: Array = await http.request_completed
	http.queue_free()

	var result: int = res[0]
	var code: int = res[1]
	var text: String = (res[3] as PackedByteArray).get_string_from_utf8()
	var elapsed := (Time.get_ticks_msec() - started) / 1000.0
	if result != HTTPRequest.RESULT_SUCCESS:
		_log("network error (%d) after %.1fs" % [result, elapsed])
		return {"ok": false, "error": "Network error (%d)." % result}
	var json = JSON.parse_string(text)
	if not json is Dictionary:
		_log("unreadable response HTTP %d after %.1fs" % [code, elapsed])
		return {"ok": false, "error": "Unreadable response (HTTP %d)." % code}
	var usage: Dictionary = json.get("usage", {}) if json.get("usage") is Dictionary else {}
	_log("response HTTP %d in %.1fs model=%s stop_reason=%s input_tokens=%s output_tokens=%s%s" % [
		code, elapsed, json.get("model", "-"), json.get("stop_reason", "-"),
		usage.get("input_tokens", "-"), usage.get("output_tokens", "-"),
		(" error=%s" % json.get("error", {}).get("type", "?")) if code != 200 else ""])
	if code != 200:
		var msg: String = json.get("error", {}).get("message", text.left(200))
		return {"ok": false, "error": "API error %d: %s" % [code, msg]}

	match str(json.get("stop_reason", "")):
		"refusal":
			var details = json.get("stop_details")
			var category := str(details.get("category", "")) if details is Dictionary and details.get("category") != null else ""
			return {"ok": false, "error": "The model declined to decompose this item%s." % (" (%s)" % category if category != "" else "")}
		"max_tokens":
			return {"ok": false, "error": "Response was cut off (max_tokens)."}

	for block in json.get("content", []):
		if block.get("type", "") == "text":
			var data = JSON.parse_string(block.get("text", ""))
			if data is Dictionary:
				if settings.use_cache:
					DirAccess.make_dir_recursive_absolute(CACHE_DIR)
					var f := FileAccess.open(cache_path, FileAccess.WRITE)
					if f:
						f.store_string(JSON.stringify(data))
				return {"ok": true, "data": data}
	return {"ok": false, "error": "No structured result in response."}


func _prompt(node: ExplorerNode, path: PackedStringArray) -> String:
	var lines := PackedStringArray()
	if node.kind == "object":
		lines.append("The user searched for: \"%s\"." % node.name)
		lines.append("Decompose this whole object one level into its major components, with an assembled 3D layout.")
	else:
		lines.append("Hierarchy path: " + " > ".join(path))
		lines.append("Item to decompose: %s (kind: %s)" % [node.name, node.kind])
		if node.description != "":
			lines.append("Item description: " + node.description)
		if node.kind in ["assembly", "part"]:
			lines.append("Item bounding box (mm): %.2f x %.2f x %.2f" % [node.size.x, node.size.y, node.size.z])
		lines.append("Decompose this item exactly one level.")
	return "\n".join(lines)


static func _schema() -> Dictionary:
	var vec := {
		"type": "object",
		"properties": {"x": {"type": "number"}, "y": {"type": "number"}, "z": {"type": "number"}},
		"required": ["x", "y", "z"],
		"additionalProperties": false,
	}
	var point := {
		"type": "object",
		"properties": {"x": {"type": "number"}, "y": {"type": "number"}},
		"required": ["x", "y"],
		"additionalProperties": false,
	}
	var axis_enum := {"type": "string", "enum": ["x", "y", "z", "-x", "-y", "-z"]}
	var cutout := {
		"type": "object",
		"properties": {
			"shape": {"type": "string", "enum": ["box", "cylinder"]},
			"axis": axis_enum,
			"size_mm": vec,
			"position_mm": vec,
		},
		"required": ["shape", "axis", "size_mm", "position_mm"],
		"additionalProperties": false,
	}
	var child := {
		"type": "object",
		"properties": {
			"name": {"type": "string"},
			"kind": {"type": "string", "enum": ["assembly", "part", "material", "substance"]},
			"description": {"type": "string"},
			"formula": {"type": "string"},
			"quantity": {"type": "integer"},
			"fraction_percent": {"type": "number"},
			"shape": {"type": "string", "enum": ["lathe", "extrusion", "rounded_box", "box", "sphere", "cylinder", "tube", "capsule", "cone", "torus"]},
			"axis": axis_enum,
			"profile": {"type": "array", "items": point},
			"corner_radius_mm": {"type": "number"},
			"cutouts": {"type": "array", "items": cutout},
			"size_mm": vec,
			"position_mm": vec,
			"color_hex": {"type": "string"},
			"metallic": {"type": "number"},
			"roughness": {"type": "number"},
			"opacity": {"type": "number"},
		},
		"additionalProperties": false,
	}
	child["required"] = child["properties"].keys()
	return {
		"type": "object",
		"properties": {
			"summary": {"type": "string"},
			"size_mm": vec,
			"children": {"type": "array", "items": child},
		},
		"required": ["summary", "size_mm", "children"],
		"additionalProperties": false,
	}


## Writes to stdout and the Godot log. Never include prompt text or the API key.
func _log(message: String) -> void:
	print("[%s] [LLM] %s" % [Time.get_datetime_string_from_system(), message])
