class_name Settings
extends RefCounted

const PATH := "user://settings.cfg"
const MODELS := ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5", "claude-fable-5-1"]
const EFFORTS := ["low", "medium", "high", "xhigh", "max"]
const GEOMETRY_MODES := ["shapes", "script", "cad"]
const GEOMETRY_MODE_LABELS := ["Shape descriptions", "Geometry script (built-in)", "CadQuery service"]

var api_key := ""
# Objects, assemblies and parts need spatial reasoning; materials only need a composition list.
var model := "claude-opus-5-5"
var effort := "medium"
var material_model := "claude-haiku-5-5"
var material_effort := "medium"
var geometry_mode := "shapes"
var review_layout := true
var prefetch := true
var cad_url := "http://127.0.0.1:8765"
var use_cache := true
var ui_scale := 0.0  # 0 = automatic
var show_labels := true
var show_info := false
var animate := true
var hq_lighting := true
var background := "dark"  # dark | light
var recent: Array = []


func load_settings() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(PATH) != OK:
		return
	api_key = cfg.get_value("llm", "api_key", api_key)
	model = cfg.get_value("llm", "model", model)
	effort = cfg.get_value("llm", "effort", effort)
	material_model = cfg.get_value("llm", "material_model", material_model)
	material_effort = cfg.get_value("llm", "material_effort", material_effort)
	geometry_mode = cfg.get_value("llm", "geometry_mode", geometry_mode)
	review_layout = cfg.get_value("llm", "review_layout", review_layout)
	prefetch = cfg.get_value("llm", "prefetch", prefetch)
	cad_url = cfg.get_value("llm", "cad_url", cad_url)
	use_cache = cfg.get_value("llm", "use_cache", use_cache)
	ui_scale = cfg.get_value("ui", "scale", ui_scale)
	show_labels = cfg.get_value("ui", "show_labels", show_labels)
	show_info = cfg.get_value("ui", "show_info", show_info)
	animate = cfg.get_value("ui", "animate", animate)
	hq_lighting = cfg.get_value("ui", "hq_lighting", hq_lighting)
	background = cfg.get_value("ui", "background", background)
	recent = cfg.get_value("ui", "recent", recent)
	if not model in MODELS:
		model = MODELS[0]
	if not material_model in MODELS:
		material_model = "claude-haiku-5-5"
	if not geometry_mode in GEOMETRY_MODES:
		geometry_mode = GEOMETRY_MODES[0]


func save_settings() -> void:
	var cfg := ConfigFile.new()
	cfg.set_value("llm", "api_key", api_key)
	cfg.set_value("llm", "model", model)
	cfg.set_value("llm", "effort", effort)
	cfg.set_value("llm", "material_model", material_model)
	cfg.set_value("llm", "material_effort", material_effort)
	cfg.set_value("llm", "geometry_mode", geometry_mode)
	cfg.set_value("llm", "review_layout", review_layout)
	cfg.set_value("llm", "prefetch", prefetch)
	cfg.set_value("llm", "cad_url", cad_url)
	cfg.set_value("llm", "use_cache", use_cache)
	cfg.set_value("ui", "scale", ui_scale)
	cfg.set_value("ui", "show_labels", show_labels)
	cfg.set_value("ui", "show_info", show_info)
	cfg.set_value("ui", "animate", animate)
	cfg.set_value("ui", "hq_lighting", hq_lighting)
	cfg.set_value("ui", "background", background)
	cfg.set_value("ui", "recent", recent)
	cfg.save(PATH)


func effective_api_key() -> String:
	return api_key if api_key != "" else OS.get_environment("ANTHROPIC_API_KEY")


func add_recent(query: String) -> void:
	recent.erase(query)
	recent.push_front(query)
	recent.resize(mini(recent.size(), 10))
	save_settings()
