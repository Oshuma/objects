class_name LLMClient
extends Node
## Asks Claude (Messages API, structured outputs, streamed) to decompose an item one level, to review
## renders of the result, and to describe an item on request.

const API_HOST := "api.anthropic.com"
const API_PATH := "/v1/messages"
const TIMEOUT_S := 900.0
const CACHE_DIR := "user://cache"
const CACHE_VERSION := "v2"
const MAX_TOKENS := 32000

const BASE_PROMPT := """You are the decomposition engine of a 3D exploration tool that lets people break any object down into its parts, then its materials, then the chemical substances those materials are made of. The app itself handles everything below the substance level (molecules, atoms, nuclei, quarks), so you stop at substances with chemical formulas.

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

formula: element symbols with counts, parentheses allowed (e.g. "C8H8", "Ca(OH)2", "CuSO4·5H2O"); no charges and no "n". Use an empty string for anything that is not a substance.
removed: names of components to delete; only used when correcting an earlier decomposition, otherwise an empty list.
quantity: number of identical copies (1 if unique). fraction_percent: mass percentage for materials and substances, 0 for assemblies and parts.
Colours are hex like "#aabbcc"; metallic and roughness are 0-1; opacity is 1 for opaque and lower for clear plastic or glass."""

const GEOMETRY_PROMPT := """

Geometry (assembly and part children only):
- Units are millimetres. Vectors (size_mm, position_mm, rotation_deg and the like) are [x, y, z] arrays. The origin is the centre of the item being decomposed; +Y is up. Long objects lie along the X axis. size_mm at the top level is that item's overall bounding box (zeros if not meaningful).
- size_mm is the child's bounding box along X, Y and Z in its own frame; position_mm is the centre of that box in the assembled item. rotation_deg turns the child about its centre: about X first, then Y, then Z (degrees). Use it for angled or tilted parts; leave it at zero when the shape's axis already orients the part.
- Children may nest inside each other as in reality (e.g. a refill inside a barrel); the app offers an exploded view.
- When the item's own geometry is given, the children must fit it: inside its outline, bores and cavities, not merely its bounding box.
- Model what a person would see at realistic dimensions: the characteristic silhouette, steps, tapers, chamfers, rounded edges, holes, slots, ribs, teeth, grooves and buttons.
For material and substance children, set size_mm, position_mm and rotation_deg to [0, 0, 0] and leave the geometry fields empty; the app lays them out."""

const SHAPES_PROMPT := """
- shape describes the child's body. Prefer the detailed shapes whenever they look closer to the real part:
  - lathe: turned or rotationally symmetric parts (pen barrels, caps, nozzles, bottles, bolts, knobs, bulbs). profile is the closed outline of half the cross-section as [x, y, r] points (x = radius, y = position along axis, mm), traced from the axis out, along the outside and back to the axis; for hollow parts go up the outside wall and back down the inside wall. axis is the symmetry axis; +y in the profile points toward the axis direction. revolve_deg below 360 sweeps only part of the way round (e.g. 180 for a half shell); orient the opening with rotation_deg.
  - extrusion: flat-profiled parts (clips, brackets, gears, keys, plates, hexagonal barrels, phone bodies). profile is the closed outline (no self-intersections) in the plane of the two axes other than axis, in X, Y, Z order (axis "z": x->X, y->Y; axis "y": x->X, y->Z; axis "x": x->Y, y->Z); it is extruded through the full size along axis.
  - loft: a body that blends one outline into another along axis (nozzles, square-to-round transitions, tapered handles). profile is the outline at the -axis end and profile_end the outline at the +axis end, mapped like an extrusion.
  - sweep: a round wire, cable, hose or bent rod following path_mm ([x, y, z] points relative to the child's centre, smoothed into a curve); wire_diameter_mm is its thickness.
  - helix: a coil spring along axis filling size_mm; set turns and wire_diameter_mm.
  - box: boxy parts; with edge_radius_mm it becomes a rounded box (casings, keycaps, batteries).
  - sphere, cylinder, tube, capsule, cone, torus: simple primitives when nothing better fits. For cylinder, tube, capsule and cone, axis is the long axis, and a cone's tip points toward the axis direction. For torus, axis is the ring's normal and the size along it is the tube thickness.
- Profile points are [x, y, r]; profiles use up to 48 points and are scaled to fit size_mm, so keep their proportions realistic. A point's r rounds that corner with a fillet of that radius in mm (0 = sharp); fillets give smooth curves with few points.
- edge_radius_mm rounds edges: the outer rims of lathes, cylinders, cones and tubes, the edges where an extrusion's walls meet its end faces, and every edge of a box.
- features: up to 12 extra solids added to the body (op "add": clips, bosses, ribs, tabs, buttons, knurls) or cut from it (op "subtract": bores, holes, slots, grooves, pockets, vents). Features use the same shape, axis, profile and edge_radius_mm rules as children; their size_mm, position_mm and rotation_deg are relative to the child's centre, in the child's own frame. Adds are applied before cuts.
- pattern repeats a feature pattern_count times: "linear" offsets each copy by pattern_vector_mm from the previous; "circular" spreads the copies around the line through pattern_vector_mm (a centre point) along pattern_axis, over pattern_angle_deg (360 = evenly around a full circle). Use patterns for gear teeth, vent slots, knurling, screw holes, ribs, keys and fins; otherwise use "none" with pattern_count 1.
- Unused fields: empty lists, 0 for numbers, [0, 0, 0] for vectors, 360 for revolve_deg."""

const SCRIPT_PROMPT := """
- script describes the child's geometry in the geometry script language below, in the child's own frame; the app centres it, places it at position_mm and applies rotation_deg. Keep size_mm equal to the script's bounding box. Model real detail: filleted profiles, holes and slots with difference(), repeated features with for loops. Keep each script under 80 lines.

"""

const CAD_PROMPT := """
- script is CadQuery (Python) code that builds the child in its own frame, in millimetres. cq and math are already imported; no other imports, file access or printing. Assign the final solid (a Workplane or Shape) to result.
- The app uses +Y up and reads CadQuery coordinates directly (X->X, Y->Y, Z->Z). If you model in CadQuery's usual Z-up orientation, finish with result = result.rotate((0, 0, 0), (1, 0, 0), -90).
- The app centres the part on its bounding box, places it at position_mm and applies rotation_deg. Keep size_mm equal to the part's bounding box.
- Use real CAD operations: revolve, extrude, loft, sweep, shell, fillet, chamfer, hole, cboreHole, polarArray, rarray, cut and union. Keep each script under 80 lines and avoid fragile operations such as fillets larger than the faces they touch."""

const REVIEW_PROMPT := """These renders show your decomposition of %s as the app draws it: %s. Each part is labelled with its name.%s

Compare them with the real object and correct whatever is wrong: proportions and sizes, positions (floating, misaligned, poking through other parts, or the wrong way round), missing visible parts or details, and shapes that don't look like the real part. Return only the corrections, in the same format: in children, the complete corrected entry for each component that changes (keep its exact name) and any component to add; in removed, the names of components to delete; size_mm, the item's overall bounding box. Leave out components that are already right. If nothing needs fixing, return empty children and removed lists."""
const DESCRIBE_PROMPT := """You write the info panel of a 3D exploration tool that breaks objects down into parts, materials and chemical substances. Describe the item you are given in two to four informative sentences: what it is, what it does in the object, and what it is made of or why that material is used. Plain text only, no headings, lists or markdown."""

const BODY_SHAPES := ["lathe", "extrusion", "loft", "sweep", "helix", "box", "sphere", "cylinder", "tube", "capsule", "cone", "torus"]
const FEATURE_SHAPES := ["lathe", "extrusion", "box", "sphere", "cylinder", "tube", "capsule", "cone", "torus"]
const VIEW_NAMES := ["front (orthographic, looking along -Z)", "right side (orthographic, looking along -X)", "top (orthographic, looking down)", "perspective"]

var settings: Settings

## Emitted when an API decomposition finishes, so callers waiting on the same item share one request.
signal _finished(cache_path: String, res: Dictionary)
var _inflight := {}


## {ok, data, source: "sample" | "cache" | "api"} or {ok: false, error}. API results are cached right
## away with "reviewed": false; the caller reviews them and saves the corrected version.
## on_progress(thinking: bool, components: int, seconds: float) reports a streaming request.
func decompose(node: ExplorerNode, on_progress := Callable()) -> Dictionary:
	var path := node.path_names()
	var sample := SampleCatalog.lookup(path, node.name)
	if not sample.is_empty():
		return {"ok": true, "data": sample, "source": "sample"}
	var cache_path := _cache_path(node)
	if settings.use_cache and FileAccess.file_exists(cache_path):
		var cached = JSON.parse_string(FileAccess.get_file_as_string(cache_path))
		if cached is Dictionary:
			return {"ok": true, "data": cached, "source": "cache"}
	if _inflight.has(cache_path):
		while true:
			var r: Array = await _finished
			if r[0] == cache_path:
				return r[1]
	_inflight[cache_path] = true
	var res := await _send_json(node, "decompose", [{"role": "user", "content": _user_content(node)}], on_progress)
	res["source"] = "api"
	if res.ok:
		res.data["reviewed"] = false
		save_cache(node, res.data)
	_inflight.erase(cache_path)
	_finished.emit(cache_path, res)
	return res


## True when decompose() would return without a new API request.
func has_result(node: ExplorerNode) -> bool:
	if not SampleCatalog.lookup(node.path_names(), node.name).is_empty():
		return true
	var p := _cache_path(node)
	return _inflight.has(p) or (settings.use_cache and FileAccess.file_exists(p))


## Sends renders of a decomposition back for correction. Returns {ok, data} where data holds only
## the changed or added children, the removed names and the overall size.
func review(node: ExplorerNode, data: Dictionary, images: Array, issues: PackedStringArray) -> Dictionary:
	var content: Array = []
	for png in images:
		content.append({"type": "image", "source": {"type": "base64", "media_type": "image/png", "data": Marshalls.raw_to_base64(png)}})
	var checks := ""
	if not issues.is_empty():
		checks = "\n\nAutomatic checks found:\n- " + "\n- ".join(issues)
	var views := ", ".join(VIEW_NAMES.slice(0, images.size()))
	content.append({"type": "text", "text": REVIEW_PROMPT % [node.name, views, checks]})
	var shown := data.duplicate()
	shown.erase("reviewed")
	var messages := [
		{"role": "user", "content": _user_content(node)},
		{"role": "assistant", "content": JSON.stringify(shown)},
		{"role": "user", "content": content},
	]
	return await _send_json(node, "review", messages)


## {ok, text} or {ok: false, error}: a short description of the item, cached on disk.
func describe(node: ExplorerNode) -> Dictionary:
	var key := "describe|%s|%s" % [" > ".join(node.path_names()).to_lower(), CACHE_VERSION]
	var cache_path := "%s/%s.json" % [CACHE_DIR, key.md5_text()]
	if settings.use_cache and FileAccess.file_exists(cache_path):
		var cached = JSON.parse_string(FileAccess.get_file_as_string(cache_path))
		if cached is Dictionary and str(cached.get("text", "")) != "":
			return {"ok": true, "text": cached.text}
	var lines := PackedStringArray()
	lines.append("Item: %s (%s)" % [node.name, node.kind_label()])
	if node.path().size() > 1:
		lines.append("Where it sits: " + " > ".join(node.path_names()))
	if node.formula != "":
		lines.append("Formula: " + node.formula)
	if node.quantity > 1:
		lines.append("Quantity in its parent: %d" % node.quantity)
	if node.fraction > 0.0:
		lines.append("Share of its parent by mass: about %s%%" % str(snappedf(node.fraction, 0.1)))
	var res := await _request("describe", settings.material_model, "low", DESCRIBE_PROMPT,
		[{"role": "user", "content": "\n".join(lines)}], {}, 2048)
	if not res.ok:
		return res
	var text := "\n\n".join(res.texts).strip_edges()
	if text == "":
		return {"ok": false, "error": "No description in response."}
	if settings.use_cache:
		DirAccess.make_dir_recursive_absolute(CACHE_DIR)
		var f := FileAccess.open(cache_path, FileAccess.WRITE)
		if f:
			f.store_string(JSON.stringify({"text": text}))
	return {"ok": true, "text": text}


func save_cache(node: ExplorerNode, data: Dictionary) -> void:
	if not settings.use_cache:
		return
	DirAccess.make_dir_recursive_absolute(CACHE_DIR)
	var f := FileAccess.open(_cache_path(node), FileAccess.WRITE)
	if f:
		f.store_string(JSON.stringify(data))


## "materials" for material items, otherwise the configured geometry mode.
func mode_for(node: ExplorerNode) -> String:
	return "materials" if node.kind == "material" else settings.geometry_mode


func _cache_path(node: ExplorerNode) -> String:
	var key := "%s|%s|%s" % [" > ".join(node.path_names()).to_lower(), mode_for(node), CACHE_VERSION]
	return "%s/%s.json" % [CACHE_DIR, key.md5_text()]


## The decomposition request as a cache breakpoint, so the review call reuses it.
func _user_content(node: ExplorerNode) -> Array:
	return [{"type": "text", "text": _prompt(node, node.path_names()), "cache_control": {"type": "ephemeral"}}]


func _send_json(node: ExplorerNode, purpose: String, messages: Array, on_progress := Callable()) -> Dictionary:
	var mode := mode_for(node)
	var model := settings.material_model if mode == "materials" else settings.model
	var effort := settings.material_effort if mode == "materials" else settings.effort
	var system := [{"type": "text", "text": _system_prompt(mode), "cache_control": {"type": "ephemeral"}}]
	var res := await _request(purpose, model, effort, system, messages, _schema(mode), MAX_TOKENS, on_progress)
	if not res.ok:
		return res
	# After a mid-stream fallback the JSON may continue in a later text block.
	var texts: PackedStringArray = res.texts
	var candidates := PackedStringArray()
	for i in range(texts.size() - 1, -1, -1):
		candidates.append(texts[i])
	candidates.append("".join(texts))
	for t in candidates:
		var data = JSON.parse_string(t)
		if data is Dictionary:
			return {"ok": true, "data": data}
	return {"ok": false, "error": "No structured result in response."}


## Streams one Messages API request. {ok, texts: PackedStringArray} or {ok: false, error}.
func _request(purpose: String, model: String, effort: String, system, messages: Array, schema: Dictionary,
		max_tokens: int, on_progress := Callable()) -> Dictionary:
	var key := settings.effective_api_key()
	if key == "":
		return {"ok": false, "error": "No API key. Add an Anthropic API key in Settings, or try the offline demo: \"ink pen\"."}
	var output_config := {"effort": effort}
	if not schema.is_empty():
		output_config["format"] = {"type": "json_schema", "schema": schema}
	var body := {
		"model": model,
		"max_tokens": max_tokens,
		"stream": true,
		"system": system,
		"output_config": output_config,
		"messages": messages,
	}
	var headers := PackedStringArray([
		"content-type: application/json",
		"accept: text/event-stream",
		"x-api-key: " + key,
		"anthropic-version: 2026-10-21",
	])
	# Haiku has no server-side refusal fallback.
	if not model.begins_with("claude-haiku"):
		body["fallbacks"] = "default"
		headers.append("anthropic-beta: server-side-fallback-2026-07-01")
	_log("request purpose=%s provider=anthropic model=%s effort=%s fallbacks=%s" % [purpose, model, effort, body.has("fallbacks")])
	var started := Time.get_ticks_msec()
	var elapsed := func() -> float: return (Time.get_ticks_msec() - started) / 1000.0

	var client := HTTPClient.new()
	var err := client.connect_to_host(API_HOST, 443, TLSOptions.client())
	if err != OK:
		return {"ok": false, "error": "Could not start request (error %d)." % err}
	while client.get_status() in [HTTPClient.STATUS_RESOLVING, HTTPClient.STATUS_CONNECTING]:
		client.poll()
		await get_tree().process_frame
	if client.get_status() != HTTPClient.STATUS_CONNECTED:
		_log("connection failed (status %d) after %.1fs" % [client.get_status(), elapsed.call()])
		return {"ok": false, "error": "Network error (could not connect, status %d)." % client.get_status()}
	err = client.request(HTTPClient.METHOD_POST, API_PATH, headers, JSON.stringify(body))
	if err != OK:
		client.close()
		return {"ok": false, "error": "Could not start request (error %d)." % err}
	while client.get_status() == HTTPClient.STATUS_REQUESTING:
		client.poll()
		await get_tree().process_frame
	if not client.has_response():
		client.close()
		_log("no response (status %d) after %.1fs" % [client.get_status(), elapsed.call()])
		return {"ok": false, "error": "Network error (no response, status %d)." % client.get_status()}
	var code := client.get_response_code()

	var raw := PackedByteArray()
	var scanned := 0
	var texts := PackedStringArray()
	var current_text := -1
	var thinking := true
	var components := 0
	var last_tick := -1
	var stop_reason := ""
	var stop_details = null
	var model_used := model
	var usage := {}
	var stream_error := ""
	while client.get_status() == HTTPClient.STATUS_BODY:
		client.poll()
		var chunk := client.read_response_body_chunk()
		if chunk.is_empty():
			if elapsed.call() > TIMEOUT_S:
				client.close()
				_log("timed out after %.1fs" % elapsed.call())
				return {"ok": false, "error": "Request timed out."}
			var tick := int(elapsed.call())
			if on_progress.is_valid() and tick != last_tick:
				last_tick = tick
				on_progress.call(thinking, components, elapsed.call())
			await get_tree().process_frame
			continue
		raw.append_array(chunk)
		if code != 200:
			continue
		# Handle each complete SSE event ("\n\n"-terminated); keep the remainder for the next chunk.
		var start := 0
		var i := maxi(scanned, 1)
		while i < raw.size():
			if raw[i] == 10 and raw[i - 1] == 10:
				var ev := _parse_sse(raw.slice(start, i).get_string_from_utf8())
				start = i + 1
				i += 2
				if ev.is_empty():
					continue
				match str(ev.get("type", "")):
					"message_start":
						var msg: Dictionary = ev.get("message", {})
						model_used = str(msg.get("model", model_used))
						if msg.get("usage") is Dictionary:
							usage.merge(msg.usage, true)
					"content_block_start":
						var block: Dictionary = ev.get("content_block", {})
						if block.get("type", "") == "text":
							thinking = false
							texts.append(str(block.get("text", "")))
							current_text = texts.size() - 1
						else:
							current_text = -1
					"content_block_delta":
						var delta: Dictionary = ev.get("delta", {})
						if delta.get("type", "") == "text_delta" and current_text >= 0:
							var piece := str(delta.get("text", ""))
							texts[current_text] += piece
							components += piece.count("\"kind\"")
							if on_progress.is_valid():
								on_progress.call(false, components, elapsed.call())
					"message_delta":
						var d: Dictionary = ev.get("delta", {})
						if d.get("stop_reason") != null:
							stop_reason = str(d.stop_reason)
						if d.get("stop_details") != null:
							stop_details = d.stop_details
						if ev.get("usage") is Dictionary:
							usage.merge(ev.usage, true)
					"error":
						stream_error = str(ev.get("error", {}).get("message", "stream error"))
			else:
				i += 1
		raw = raw.slice(start)
		scanned = raw.size()
	client.close()

	if code != 200:
		var json = JSON.parse_string(raw.get_string_from_utf8())
		var msg: String = str(json.get("error", {}).get("message", "")) if json is Dictionary else raw.get_string_from_utf8().left(200)
		_log("response HTTP %d in %.1fs error=%s" % [code, elapsed.call(), json.get("error", {}).get("type", "?") if json is Dictionary else "?"])
		return {"ok": false, "error": "API error %d: %s" % [code, msg]}
	_log("response HTTP 200 in %.1fs model=%s stop_reason=%s input_tokens=%s cache_read=%s cache_write=%s output_tokens=%s" % [
		elapsed.call(), model_used, stop_reason if stop_reason != "" else "-",
		usage.get("input_tokens", "-"), usage.get("cache_read_input_tokens", "-"),
		usage.get("cache_creation_input_tokens", "-"), usage.get("output_tokens", "-")])
	if stream_error != "":
		return {"ok": false, "error": "API error: " + stream_error}
	match stop_reason:
		"refusal":
			var category := str(stop_details.get("category", "")) if stop_details is Dictionary and stop_details.get("category") != null else ""
			return {"ok": false, "error": "The model declined this item%s." % (" (%s)" % category if category != "" else "")}
		"max_tokens":
			return {"ok": false, "error": "Response was cut off (max_tokens)."}
		"":
			return {"ok": false, "error": "The response stream ended early."}
	return {"ok": true, "texts": texts}


## The JSON payload of one SSE event, or {} for pings and comments.
static func _parse_sse(event: String) -> Dictionary:
	var payload := ""
	for line in event.split("\n"):
		line = line.strip_edges(false, true)
		if line.begins_with("data:"):
			payload += line.substr(5).strip_edges()
	if payload == "":
		return {}
	var json = JSON.parse_string(payload)
	return json if json is Dictionary else {}


func _system_prompt(mode: String) -> String:
	match mode:
		"materials":
			return BASE_PROMPT
		"script":
			return BASE_PROMPT + GEOMETRY_PROMPT + SCRIPT_PROMPT + GeoScript.REFERENCE
		"cad":
			return BASE_PROMPT + GEOMETRY_PROMPT + CAD_PROMPT
	return BASE_PROMPT + GEOMETRY_PROMPT + SHAPES_PROMPT


func _prompt(node: ExplorerNode, path: PackedStringArray) -> String:
	var lines := PackedStringArray()
	if node.kind == "object":
		lines.append("The user searched for: \"%s\"." % node.name)
		lines.append("Decompose this whole object one level into its major components, with an assembled 3D layout.")
	else:
		lines.append("Hierarchy path: " + " > ".join(path))
		lines.append("Item to decompose: %s (kind: %s)" % [node.name, node.kind])
		if node.kind in Shapes.SPATIAL_KINDS:
			lines.append("Item bounding box (mm): %.2f x %.2f x %.2f" % [node.size.x, node.size.y, node.size.z])
			var geometry := _geometry_context(node)
			if geometry != "":
				lines.append("Item geometry in its own frame (mm), which the components must fit: " + geometry)
		lines.append("Decompose this item exactly one level.")
	return "\n".join(lines)


## The item's own geometry as Claude described it, so its children can fit inside it.
func _geometry_context(node: ExplorerNode) -> String:
	var src = node.data.get("source")
	if not src is Dictionary:
		return ""
	if str(src.get("script", "")) != "":
		return "script:\n" + str(src.script)
	var keep := {}
	for k in ["shape", "axis", "profile", "profile_end", "path_mm", "wire_diameter_mm", "turns", "revolve_deg", "edge_radius_mm", "features"]:
		if src.has(k):
			keep[k] = src[k]
	return JSON.stringify(keep) if not keep.is_empty() else ""


## Vectors and points are plain number arrays: nested objects make the compiled grammar too large.
static func _schema(mode: String) -> Dictionary:
	var vec := {"type": "array", "items": {"type": "number"}}
	var points := {"type": "array", "items": vec}
	var axis := {"type": "string", "enum": ["x", "y", "z", "-x", "-y", "-z"]}
	var child_props := {
		"name": {"type": "string"},
		"kind": {"type": "string", "enum": ["assembly", "part", "material", "substance"]},
		"formula": {"type": "string"},
		"quantity": {"type": "integer"},
		"fraction_percent": {"type": "number"},
		"color_hex": {"type": "string"},
		"metallic": {"type": "number"},
		"roughness": {"type": "number"},
		"opacity": {"type": "number"},
	}
	if mode == "materials":
		return _object({"children": {"type": "array", "items": _object(child_props)}, "removed": {"type": "array", "items": {"type": "string"}}})
	child_props["size_mm"] = vec
	child_props["position_mm"] = vec
	child_props["rotation_deg"] = vec
	if mode == "script" or mode == "cad":
		child_props["script"] = {"type": "string"}
	else:
		child_props.merge({
			"shape": {"type": "string", "enum": BODY_SHAPES},
			"axis": axis,
			"profile": points,
			"profile_end": points,
			"path_mm": points,
			"wire_diameter_mm": {"type": "number"},
			"turns": {"type": "number"},
			"revolve_deg": {"type": "number"},
			"edge_radius_mm": {"type": "number"},
		})
		var feature := _object({
			"op": {"type": "string", "enum": ["add", "subtract"]},
			"shape": {"type": "string", "enum": FEATURE_SHAPES},
			"axis": axis,
			"size_mm": vec,
			"position_mm": vec,
			"rotation_deg": vec,
			"profile": points,
			"edge_radius_mm": {"type": "number"},
			"pattern": {"type": "string", "enum": ["none", "linear", "circular"]},
			"pattern_count": {"type": "integer"},
			"pattern_vector_mm": vec,
			"pattern_axis": axis,
			"pattern_angle_deg": {"type": "number"},
		})
		child_props["features"] = {"type": "array", "items": feature}
	return _object({
		"size_mm": vec,
		"children": {"type": "array", "items": _object(child_props)},
		"removed": {"type": "array", "items": {"type": "string"}},
	})


## A strict object schema: every property required, nothing extra.
static func _object(props: Dictionary) -> Dictionary:
	return {"type": "object", "properties": props, "required": props.keys(), "additionalProperties": false}


## Writes to stdout and the Godot log. Never include prompt text or the API key.
func _log(message: String) -> void:
	print("[%s] [LLM] %s" % [Time.get_datetime_string_from_system(), message])
