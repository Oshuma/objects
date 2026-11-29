class_name Settings
extends RefCounted

const PATH := "user://settings.cfg"
const MODELS := ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5", "claude-fable-5-1"]
const EFFORTS := ["low", "medium", "high", "xhigh", "max"]

var api_key := ""
var model := "claude-opus-5-5"
var effort := "medium"
var use_cache := true
var ui_scale := 0.0  # 0 = automatic
var show_labels := true
var animate := true
var background := "dark"  # dark | light
var recent: Array = []


func load_settings() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(PATH) != OK:
		return
	api_key = cfg.get_value("llm", "api_key", api_key)
	model = cfg.get_value("llm", "model", model)
	effort = cfg.get_value("llm", "effort", effort)
	use_cache = cfg.get_value("llm", "use_cache", use_cache)
	ui_scale = cfg.get_value("ui", "scale", ui_scale)
	show_labels = cfg.get_value("ui", "show_labels", show_labels)
	animate = cfg.get_value("ui", "animate", animate)
	background = cfg.get_value("ui", "background", background)
	recent = cfg.get_value("ui", "recent", recent)


func save_settings() -> void:
	var cfg := ConfigFile.new()
	cfg.set_value("llm", "api_key", api_key)
	cfg.set_value("llm", "model", model)
	cfg.set_value("llm", "effort", effort)
	cfg.set_value("llm", "use_cache", use_cache)
	cfg.set_value("ui", "scale", ui_scale)
	cfg.set_value("ui", "show_labels", show_labels)
	cfg.set_value("ui", "animate", animate)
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
