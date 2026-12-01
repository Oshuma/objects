extends Node3D
## Object Explorer: search for any object and break it down, level by level, to quarks.

const VERSION := "0.1.0"
const VIEW_EXTENT := 4.0
const SPATIAL_KINDS := ["object", "assembly", "part"]
const UNLABELED_KINDS := ["electron", "proton", "neutron"]
const UI_SCALES := [0.0, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5]
const BASE_FONT_SIZE := 16

enum MenuId {
	NEW_SEARCH, CLEAR_RECENT, SETTINGS, QUIT,
	RESET_CAMERA, SHOW_LABELS, EXPLODED, ANIMATE, HQ_LIGHTING, FULLSCREEN, BG_DARK, BG_LIGHT,
	BREAK_DOWN, UP, TOP,
	CONTROLS, ABOUT,
	SCALE_BASE = 100, RECENT_BASE = 200,
}

var settings := Settings.new()
var llm: LLMClient
var decomposer: Decomposer
var camera: OrbitCamera
var viewport: SubViewport
var level_root: Node3D

var root_node: ExplorerNode
var focus: ExplorerNode
var selected: ExplorerNode
var hovered: StaticBody3D
var bodies: Array[StaticBody3D] = []
var labels: Array[Label3D] = []
var links: Array = []  # [MeshInstance3D, StaticBody3D, StaticBody3D]
var level_center := Vector3.ZERO
var level_scale := 1.0
var explode := 0.0
var busy := false
var _time := 0.0
var _mouse_pos := Vector2.ZERO
var _mouse_in_view := false
var _press_pos := Vector2.ZERO

var ui_root: Control
var view_rect: TextureRect
var view_menu: PopupMenu
var nav_menu: PopupMenu
var recent_menu: PopupMenu
var scale_menu: PopupMenu
var search_box: LineEdit
var up_tool: Button
var top_tool: Button
var breadcrumb: HFlowContainer
var info_title: Label
var info_kind: Label
var info_scale: Label
var info_desc: RichTextLabel
var info_toggle: Button
var info_text: RichTextLabel
var dive_button: Button
var explode_slider: HSlider
var explode_box: HBoxContainer
var child_list: ItemList
var status_label: Label
var background_label: Label
var level_label: Label
var welcome: Label
var progress_overlay: CenterContainer
var progress_label: Label
var background_menu: PopupMenu
var env: Environment
var sky_mat: ProceduralSkyMaterial
var settings_dialog: AcceptDialog
var key_edit: LineEdit
var model_option: OptionButton
var effort_option: OptionButton
var material_model_option: OptionButton
var material_effort_option: OptionButton
var geometry_option: OptionButton
var cad_url_edit: LineEdit
var review_check: CheckBox
var prefetch_check: CheckBox
var cache_check: CheckBox
var cache_info: Label
var clear_cache_button: Button
var message_dialog: AcceptDialog
var key_dialog: ConfirmationDialog
var key_prompt_edit: LineEdit


func _ready() -> void:
	get_window().title = "Object Explorer"
	get_window().min_size = Vector2i(960, 600)
	settings.load_settings()
	llm = LLMClient.new()
	llm.settings = settings
	add_child(llm)
	var cad := CadClient.new()
	cad.settings = settings
	add_child(cad)
	var snapshot := Snapshot.new()
	add_child(snapshot)
	decomposer = Decomposer.new()
	decomposer.llm = llm
	decomposer.cad = cad
	decomposer.snapshot = snapshot
	decomposer.progress.connect(_show_progress)
	decomposer.refined.connect(_on_refined)
	decomposer.background_changed.connect(func(t): background_label.text = t)
	add_child(decomposer)
	_setup_world()
	camera.smooth = settings.animate
	_build_ui()
	_apply_background()
	_apply_lighting()
	_apply_ui_scale()
	_update_ui()
	if settings.effective_api_key() == "":
		_prompt_for_key.call_deferred()


func _setup_world() -> void:
	# The 3D scene renders into its own viewport, shown in the central panel at native resolution.
	viewport = SubViewport.new()
	viewport.own_world_3d = true
	viewport.msaa_3d = Viewport.MSAA_2X
	viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	add_child(viewport)

	sky_mat = ProceduralSkyMaterial.new()
	var sky := Sky.new()
	sky.sky_material = sky_mat
	env = Environment.new()
	env.background_mode = Environment.BG_SKY
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.tonemap_mode = Environment.TONE_MAPPER_ACES
	env.glow_enabled = true
	env.glow_intensity = 0.6
	var we := WorldEnvironment.new()
	we.environment = env
	viewport.add_child(we)

	var key := DirectionalLight3D.new()
	key.rotation = Vector3(deg_to_rad(-50), deg_to_rad(35), 0)
	key.light_energy = 1.3
	key.shadow_enabled = true
	# Levels fit in a few world units; the default 100 m range makes shadows blocky and streaky.
	key.directional_shadow_max_distance = 20.0
	viewport.add_child(key)
	var fill := DirectionalLight3D.new()
	fill.rotation = Vector3(deg_to_rad(-20), deg_to_rad(-140), 0)
	fill.light_energy = 0.45
	fill.light_color = Color(0.7, 0.8, 1.0)
	viewport.add_child(fill)

	camera = OrbitCamera.new()
	viewport.add_child(camera)
	camera.make_current()
	level_root = Node3D.new()
	viewport.add_child(level_root)


func _apply_background() -> void:
	var light := settings.background == "light"
	Visuals.light_background = light
	if light:
		sky_mat.sky_top_color = Color(0.56, 0.6, 0.67)
		sky_mat.sky_horizon_color = Color(0.74, 0.76, 0.8)
		sky_mat.ground_bottom_color = Color(0.6, 0.62, 0.66)
		sky_mat.ground_horizon_color = Color(0.74, 0.76, 0.8)
	else:
		sky_mat.sky_top_color = Color(0.04, 0.06, 0.11)
		sky_mat.sky_horizon_color = Color(0.13, 0.16, 0.23)
		sky_mat.ground_bottom_color = Color(0.02, 0.02, 0.03)
		sky_mat.ground_horizon_color = Color(0.13, 0.16, 0.23)
	# A bright sky would flood the scene with ambient light, so tone it down in light mode.
	env.ambient_light_energy = 0.45 if light else 1.4
	env.glow_intensity = 0.25 if light else 0.6
	welcome.add_theme_color_override("font_color", Color(0.18, 0.22, 0.3) if light else Color(0.78, 0.82, 0.9))


## Ambient occlusion and screen-space reflections, so parts sit together and metals reflect.
func _apply_lighting() -> void:
	env.ssao_enabled = settings.hq_lighting
	env.ssao_radius = 0.6
	env.ssao_intensity = 1.6
	env.ssr_enabled = settings.hq_lighting
	env.ssr_max_steps = 48
	sky_mat.sun_angle_max = 30.0
	sky_mat.sky_curve = 0.12


# --- UI layout ----------------------------------------------------------------

func _build_ui() -> void:
	var layer := CanvasLayer.new()
	add_child(layer)
	ui_root = Control.new()
	ui_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	ui_root.theme = _make_theme()
	layer.add_child(ui_root)
	var bg := Panel.new()
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	ui_root.add_child(bg)

	var main_box := VBoxContainer.new()
	main_box.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	main_box.add_theme_constant_override("separation", 0)
	ui_root.add_child(main_box)

	main_box.add_child(_build_menu_bar())
	main_box.add_child(_build_toolbar())

	var split := HSplitContainer.new()
	split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	main_box.add_child(split)
	split.add_child(_build_view())
	split.add_child(_build_side_panel())

	main_box.add_child(_build_status_bar())
	_build_dialogs()


func _make_theme() -> Theme:
	var t := Theme.new()
	t.default_font_size = BASE_FONT_SIZE
	var bar := StyleBoxFlat.new()
	bar.bg_color = Color(0.13, 0.15, 0.19)
	bar.set_content_margin_all(6)
	bar.content_margin_left = 10
	bar.content_margin_right = 10
	t.set_stylebox("panel", "PanelContainer", bar)
	t.set_constant("separation", "HBoxContainer", 6)
	t.set_constant("separation", "VBoxContainer", 6)
	return t


func _build_menu_bar() -> Control:
	var holder := PanelContainer.new()
	var menu_bar := MenuBar.new()
	holder.add_child(menu_bar)

	var file := PopupMenu.new()
	file.name = "File"
	file.add_item("New Search", MenuId.NEW_SEARCH, KEY_MASK_CTRL | KEY_L)
	recent_menu = PopupMenu.new()
	recent_menu.id_pressed.connect(_on_menu)
	file.add_submenu_node_item("Open Recent", recent_menu)
	file.add_separator()
	file.add_item("Settings…", MenuId.SETTINGS, KEY_MASK_CTRL | KEY_COMMA)
	file.add_separator()
	file.add_item("Quit", MenuId.QUIT, KEY_MASK_CTRL | KEY_Q)
	file.id_pressed.connect(_on_menu)
	menu_bar.add_child(file)

	view_menu = PopupMenu.new()
	view_menu.name = "View"
	view_menu.add_item("Reset Camera", MenuId.RESET_CAMERA, KEY_F)
	view_menu.add_check_item("Show Labels", MenuId.SHOW_LABELS, KEY_MASK_CTRL | KEY_B)
	view_menu.add_check_item("Exploded View", MenuId.EXPLODED, KEY_MASK_CTRL | KEY_E)
	view_menu.add_check_item("Animation", MenuId.ANIMATE, KEY_MASK_CTRL | KEY_M)
	view_menu.add_check_item("High-Quality Lighting", MenuId.HQ_LIGHTING)
	view_menu.add_separator()
	background_menu = PopupMenu.new()
	background_menu.add_radio_check_item("Dark", MenuId.BG_DARK)
	background_menu.add_radio_check_item("Light", MenuId.BG_LIGHT)
	background_menu.id_pressed.connect(_on_menu)
	view_menu.add_submenu_node_item("Background", background_menu)
	scale_menu = PopupMenu.new()
	for i in UI_SCALES.size():
		var s: float = UI_SCALES[i]
		scale_menu.add_radio_check_item("Automatic" if s == 0.0 else "%d%%" % roundi(s * 100), MenuId.SCALE_BASE + i)
	scale_menu.id_pressed.connect(_on_menu)
	view_menu.add_submenu_node_item("Interface Size", scale_menu)
	view_menu.add_item("Toggle Full Screen", MenuId.FULLSCREEN, KEY_F11)
	view_menu.id_pressed.connect(_on_menu)
	menu_bar.add_child(view_menu)

	nav_menu = PopupMenu.new()
	nav_menu.name = "Navigate"
	nav_menu.add_item("Break Down Selected", MenuId.BREAK_DOWN, KEY_ENTER)
	nav_menu.add_item("Up One Level", MenuId.UP, KEY_BACKSPACE)
	nav_menu.add_item("Back to Top", MenuId.TOP, KEY_MASK_ALT | KEY_HOME)
	nav_menu.id_pressed.connect(_on_menu)
	menu_bar.add_child(nav_menu)

	var help := PopupMenu.new()
	help.name = "Help"
	help.add_item("Controls", MenuId.CONTROLS, KEY_F1)
	help.add_separator()
	help.add_item("About Object Explorer", MenuId.ABOUT)
	help.id_pressed.connect(_on_menu)
	menu_bar.add_child(help)
	return holder


func _build_toolbar() -> Control:
	var holder := PanelContainer.new()
	var bar := HBoxContainer.new()
	holder.add_child(bar)
	up_tool = Button.new()
	up_tool.text = "⬆ Up"
	up_tool.tooltip_text = "Up one level (Backspace)"
	up_tool.pressed.connect(_go_up)
	bar.add_child(up_tool)
	top_tool = Button.new()
	top_tool.text = "⌂ Top"
	top_tool.tooltip_text = "Back to the whole object (Alt+Home)"
	top_tool.pressed.connect(func(): _jump_to(root_node))
	bar.add_child(top_tool)
	bar.add_child(VSeparator.new())
	breadcrumb = HFlowContainer.new()
	breadcrumb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	breadcrumb.size_flags_stretch_ratio = 1.4
	bar.add_child(breadcrumb)
	search_box = LineEdit.new()
	search_box.placeholder_text = "Search any object (e.g. ink pen, bicycle, smartphone)"
	search_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	search_box.clear_button_enabled = true
	search_box.text_submitted.connect(func(t): _search(t))
	bar.add_child(search_box)
	var go := Button.new()
	go.text = "Explore"
	go.pressed.connect(func(): _search(search_box.text))
	bar.add_child(go)
	return holder


func _build_view() -> Control:
	var holder := Control.new()
	holder.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	holder.size_flags_stretch_ratio = 3.0
	holder.clip_contents = true
	view_rect = TextureRect.new()
	view_rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	view_rect.texture = viewport.get_texture()
	view_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	view_rect.stretch_mode = TextureRect.STRETCH_SCALE
	view_rect.mouse_filter = Control.MOUSE_FILTER_STOP
	view_rect.focus_mode = Control.FOCUS_CLICK
	view_rect.gui_input.connect(_on_view_input)
	view_rect.resized.connect(_resize_viewport)
	view_rect.mouse_entered.connect(func(): _mouse_in_view = true)
	view_rect.mouse_exited.connect(func(): _mouse_in_view = false)
	holder.add_child(view_rect)

	welcome = Label.new()
	welcome.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	welcome.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	welcome.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	welcome.add_theme_font_size_override("font_size", 22)
	welcome.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	welcome.mouse_filter = Control.MOUSE_FILTER_IGNORE
	holder.add_child(welcome)

	progress_overlay = CenterContainer.new()
	progress_overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	progress_overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	progress_overlay.visible = false
	var panel := PanelContainer.new()
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.1, 0.12, 0.16, 0.9)
	style.set_corner_radius_all(8)
	style.set_content_margin_all(20)
	panel.add_theme_stylebox_override("panel", style)
	progress_overlay.add_child(panel)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 12)
	panel.add_child(vb)
	progress_label = Label.new()
	progress_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	progress_label.add_theme_font_size_override("font_size", 20)
	progress_label.add_theme_color_override("font_color", Color(0.85, 0.88, 0.94))
	vb.add_child(progress_label)
	var bar := ProgressBar.new()
	bar.indeterminate = true
	bar.show_percentage = false
	bar.custom_minimum_size = Vector2(320, 8)
	vb.add_child(bar)
	holder.add_child(progress_overlay)
	return holder


func _build_side_panel() -> Control:
	var panel := PanelContainer.new()
	panel.custom_minimum_size = Vector2(340, 0)
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var split := VSplitContainer.new()
	panel.add_child(split)

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	split.add_child(scroll)
	var vb := VBoxContainer.new()
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(vb)
	info_title = Label.new()
	info_title.add_theme_font_size_override("font_size", 24)
	info_title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	vb.add_child(info_title)
	info_kind = Label.new()
	info_kind.add_theme_color_override("font_color", Color(0.55, 0.75, 1.0))
	info_kind.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	vb.add_child(info_kind)
	info_scale = Label.new()
	info_scale.add_theme_color_override("font_color", Color(0.72, 0.74, 0.8))
	info_scale.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	vb.add_child(info_scale)
	info_desc = RichTextLabel.new()
	info_desc.bbcode_enabled = true
	info_desc.fit_content = true
	info_desc.scroll_active = false
	info_desc.selection_enabled = true
	info_desc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_child(info_desc)
	info_toggle = Button.new()
	info_toggle.flat = true
	info_toggle.alignment = HORIZONTAL_ALIGNMENT_LEFT
	info_toggle.pressed.connect(func():
		settings.show_info = not settings.show_info
		settings.save_settings()
		var shown := selected if selected else focus
		if shown:
			shown.data.erase("info_error")
		_update_ui())
	vb.add_child(info_toggle)
	info_text = RichTextLabel.new()
	info_text.fit_content = true
	info_text.scroll_active = false
	info_text.selection_enabled = true
	info_text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_child(info_text)
	dive_button = Button.new()
	dive_button.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	dive_button.pressed.connect(func(): _on_menu(MenuId.BREAK_DOWN))
	vb.add_child(dive_button)
	explode_box = HBoxContainer.new()
	vb.add_child(explode_box)
	var el := Label.new()
	el.text = "Exploded view"
	explode_box.add_child(el)
	explode_slider = HSlider.new()
	explode_slider.max_value = 1.0
	explode_slider.step = 0.01
	explode_slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	explode_slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	explode_slider.value_changed.connect(func(v):
		explode = v
		view_menu.set_item_checked(view_menu.get_item_index(MenuId.EXPLODED), v > 0.0)
		_apply_explode())
	explode_box.add_child(explode_slider)

	var lower := VBoxContainer.new()
	lower.size_flags_vertical = Control.SIZE_EXPAND_FILL
	split.add_child(lower)
	var comp := Label.new()
	comp.text = "Components"
	comp.add_theme_font_size_override("font_size", 18)
	lower.add_child(comp)
	child_list = ItemList.new()
	child_list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	child_list.item_selected.connect(func(i): _select(focus.children[i]))
	child_list.item_activated.connect(func(i): _enter(focus.children[i], _body_for(focus.children[i])))
	lower.add_child(child_list)
	return panel


func _build_status_bar() -> Control:
	var holder := PanelContainer.new()
	var bar := HBoxContainer.new()
	holder.add_child(bar)
	status_label = Label.new()
	status_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	status_label.clip_text = true
	bar.add_child(status_label)
	background_label = Label.new()
	background_label.add_theme_color_override("font_color", Color(0.55, 0.75, 1.0))
	bar.add_child(background_label)
	level_label = Label.new()
	level_label.add_theme_color_override("font_color", Color(0.65, 0.68, 0.75))
	bar.add_child(level_label)
	return holder


func _build_dialogs() -> void:
	settings_dialog = AcceptDialog.new()
	settings_dialog.title = "Settings"
	settings_dialog.ok_button_text = "Save"
	settings_dialog.add_cancel_button("Cancel")
	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 12)
	grid.add_theme_constant_override("v_separation", 10)
	grid.custom_minimum_size = Vector2(520, 0)
	settings_dialog.add_child(grid)
	key_edit = LineEdit.new()
	key_edit.secret = true
	key_edit.placeholder_text = "sk-ant-…  (or set ANTHROPIC_API_KEY)"
	key_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	model_option = OptionButton.new()
	for m in Settings.MODELS:
		model_option.add_item(m)
	effort_option = _effort_picker()
	material_model_option = OptionButton.new()
	for m in Settings.MODELS:
		material_model_option.add_item(m)
	material_effort_option = _effort_picker()
	geometry_option = OptionButton.new()
	for label in Settings.GEOMETRY_MODE_LABELS:
		geometry_option.add_item(label)
	cad_url_edit = LineEdit.new()
	cad_url_edit.placeholder_text = "http://127.0.0.1:8765"
	geometry_option.item_selected.connect(func(i): cad_url_edit.editable = Settings.GEOMETRY_MODES[i] == "cad")
	review_check = CheckBox.new()
	review_check.text = "Review each new layout with rendered snapshots"
	prefetch_check = CheckBox.new()
	prefetch_check.text = "Preload sub-assemblies in the background (uses more tokens)"
	cache_check = CheckBox.new()
	cache_check.text = "Cache responses on disk"
	var cache_row := HBoxContainer.new()
	cache_row.add_theme_constant_override("separation", 10)
	cache_row.add_child(cache_check)
	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	cache_row.add_child(spacer)
	cache_info = Label.new()
	cache_info.modulate = Color(1, 1, 1, 0.7)
	cache_row.add_child(cache_info)
	clear_cache_button = Button.new()
	clear_cache_button.text = "Clear Cache"
	clear_cache_button.pressed.connect(_clear_cache)
	cache_row.add_child(clear_cache_button)
	var rows := [
		["Anthropic API key", key_edit],
		["Objects & parts model", model_option], ["Objects & parts effort", effort_option],
		["Materials model", material_model_option], ["Materials effort", material_effort_option],
		["Geometry engine", geometry_option], ["CAD service URL", cad_url_edit],
		["", review_check], ["", prefetch_check], ["", cache_row],
	]
	for row in rows:
		var l := Label.new()
		l.text = row[0]
		grid.add_child(l)
		grid.add_child(row[1])
	settings_dialog.confirmed.connect(_save_settings)
	ui_root.add_child(settings_dialog)

	message_dialog = AcceptDialog.new()
	ui_root.add_child(message_dialog)

	key_dialog = ConfirmationDialog.new()
	key_dialog.title = "Anthropic API Key"
	key_dialog.ok_button_text = "Save"
	key_dialog.cancel_button_text = "Not Now"
	var kb := VBoxContainer.new()
	key_dialog.add_child(kb)
	var kl := Label.new()
	kl.text = "Object Explorer uses Claude to break objects down. Enter an Anthropic API key to get started.\nYou can change it later in File ▸ Settings, or skip this and try the offline demo: \"ink pen\"."
	kl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	# A wrapping label needs a fixed width, or the dialog sizes itself to the unwrapped height.
	kl.custom_minimum_size = Vector2(480, 0)
	kb.add_child(kl)
	key_prompt_edit = LineEdit.new()
	key_prompt_edit.secret = true
	key_prompt_edit.placeholder_text = "sk-ant-…"
	kb.add_child(key_prompt_edit)
	key_dialog.register_text_enter(key_prompt_edit)
	key_dialog.confirmed.connect(_save_prompted_key)
	ui_root.add_child(key_dialog)


func _prompt_for_key() -> void:
	key_prompt_edit.text = ""
	key_dialog.reset_size()
	key_dialog.popup_centered()
	key_prompt_edit.grab_focus()


func _save_prompted_key() -> void:
	var key := key_prompt_edit.text.strip_edges()
	if key == "":
		return
	settings.api_key = key
	settings.save_settings()
	_set_status("API key saved.")
	_update_ui()


func _effort_picker() -> OptionButton:
	var o := OptionButton.new()
	for e in Settings.EFFORTS:
		o.add_item("Extra high" if e == "xhigh" else e.capitalize())
	return o


func _show_message(title: String, text: String) -> void:
	message_dialog.title = title
	message_dialog.dialog_text = text
	message_dialog.popup_centered()


# --- Scaling ------------------------------------------------------------------

func _auto_ui_scale() -> float:
	var screen := DisplayServer.window_get_current_screen()
	var by_os := DisplayServer.screen_get_scale(screen)
	var by_dpi := floorf(DisplayServer.screen_get_dpi(screen) / 96.0 * 4.0) / 4.0
	var screen_h := DisplayServer.screen_get_size(screen).y
	var by_height := floorf(screen_h / 1080.0 * 4.0) / 4.0
	# Keep at least ~800 logical pixels of height so the layout never gets cramped.
	var cap := floorf(screen_h / 800.0 * 4.0) / 4.0
	return clampf(minf(maxf(by_os, maxf(by_dpi, by_height)), cap), 1.0, 3.0)


func _apply_ui_scale() -> void:
	var s := settings.ui_scale if settings.ui_scale > 0.0 else _auto_ui_scale()
	get_window().content_scale_factor = s
	Visuals.label_scale = s
	for l in labels:
		l.pixel_size = 0.0007 * s
	_resize_viewport.call_deferred()
	for i in UI_SCALES.size():
		scale_menu.set_item_checked(i, is_equal_approx(UI_SCALES[i], settings.ui_scale))
	scale_menu.set_item_text(0, "Automatic (%d%%)" % roundi(_auto_ui_scale() * 100))


func _resize_viewport() -> void:
	if viewport and view_rect:
		var px := view_rect.size * get_window().content_scale_factor
		viewport.size = Vector2i(maxi(1, int(px.x)), maxi(1, int(px.y)))


# --- Menus --------------------------------------------------------------------

func _on_menu(id: int) -> void:
	if id >= MenuId.RECENT_BASE:
		var q: String = settings.recent[id - MenuId.RECENT_BASE]
		search_box.text = q
		_search(q)
		return
	if id >= MenuId.SCALE_BASE:
		settings.ui_scale = UI_SCALES[id - MenuId.SCALE_BASE]
		settings.save_settings()
		_apply_ui_scale()
		return
	match id:
		MenuId.NEW_SEARCH:
			_new_search()
		MenuId.BG_DARK, MenuId.BG_LIGHT:
			settings.background = "light" if id == MenuId.BG_LIGHT else "dark"
			settings.save_settings()
			_apply_background()
			if focus:
				_build_level()
				_refresh_highlight()
			_update_menus()
		MenuId.CLEAR_RECENT:
			settings.recent.clear()
			settings.save_settings()
			_update_menus()
		MenuId.SETTINGS:
			_open_settings()
		MenuId.QUIT:
			get_tree().quit()
		MenuId.RESET_CAMERA:
			camera.home()
		MenuId.SHOW_LABELS:
			settings.show_labels = not settings.show_labels
			settings.save_settings()
			_refresh_highlight()
			_update_menus()
		MenuId.EXPLODED:
			if explode_box.visible:
				explode_slider.value = 0.0 if explode > 0.0 else 0.8
		MenuId.HQ_LIGHTING:
			settings.hq_lighting = not settings.hq_lighting
			settings.save_settings()
			_apply_lighting()
			_update_menus()
		MenuId.ANIMATE:
			settings.animate = not settings.animate
			settings.save_settings()
			camera.smooth = settings.animate
			_update_menus()
			_set_status("Animation %s." % ("on" if settings.animate else "off"))
		MenuId.FULLSCREEN:
			var fs := DisplayServer.window_get_mode() == DisplayServer.WINDOW_MODE_FULLSCREEN
			DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_MAXIMIZED if fs else DisplayServer.WINDOW_MODE_FULLSCREEN)
		MenuId.BREAK_DOWN:
			if selected:
				_enter(selected, _body_for(selected))
		MenuId.UP:
			_go_up()
		MenuId.TOP:
			_jump_to(root_node)
		MenuId.CONTROLS:
			_show_message("Controls", "Mouse (in the 3D view)\n    Left-drag: orbit\n    Right- or middle-drag: pan\n    Wheel: zoom\n    Click: select a component\n    Double-click: break it down\n\nKeyboard\n    Enter: break down the selection\n    Backspace: up one level\n    Alt+Home: back to the whole object\n    Esc: clear selection\n    F: reset camera\n    Ctrl+L: new search\n    Ctrl+E: exploded view\n    Ctrl+B: show or hide labels\n    Ctrl+M: animation on/off\n    F11: full screen")
		MenuId.ABOUT:
			_show_message("About Object Explorer", "Object Explorer %s\n\nSearch any object and break it down into parts, materials,\nchemical substances, atoms, nuclei, nucleons and quarks.\n\nObject-to-substance breakdowns come from %s.\nEverything from molecules down is computed in the app." % [VERSION, settings.model])


func _update_menus() -> void:
	view_menu.set_item_checked(view_menu.get_item_index(MenuId.SHOW_LABELS), settings.show_labels)
	view_menu.set_item_checked(view_menu.get_item_index(MenuId.EXPLODED), explode > 0.0)
	view_menu.set_item_checked(view_menu.get_item_index(MenuId.ANIMATE), settings.animate)
	view_menu.set_item_checked(view_menu.get_item_index(MenuId.HQ_LIGHTING), settings.hq_lighting)
	background_menu.set_item_checked(background_menu.get_item_index(MenuId.BG_DARK), settings.background != "light")
	background_menu.set_item_checked(background_menu.get_item_index(MenuId.BG_LIGHT), settings.background == "light")
	view_menu.set_item_disabled(view_menu.get_item_index(MenuId.EXPLODED), not explode_box.visible)
	var can_up := focus != null and focus.get_parent_node() != null
	nav_menu.set_item_disabled(nav_menu.get_item_index(MenuId.UP), not can_up)
	nav_menu.set_item_disabled(nav_menu.get_item_index(MenuId.TOP), not can_up)
	nav_menu.set_item_disabled(nav_menu.get_item_index(MenuId.BREAK_DOWN), selected == null or selected.is_leaf())
	recent_menu.clear()
	for i in settings.recent.size():
		recent_menu.add_item(settings.recent[i], MenuId.RECENT_BASE + i)
	if settings.recent.is_empty():
		recent_menu.add_item("(none)")
		recent_menu.set_item_disabled(0, true)
	recent_menu.add_separator()
	recent_menu.add_item("Clear Recent", MenuId.CLEAR_RECENT)
	recent_menu.set_item_disabled(recent_menu.get_item_index(MenuId.CLEAR_RECENT), settings.recent.is_empty())


func _open_settings() -> void:
	key_edit.text = settings.api_key
	model_option.select(maxi(0, Settings.MODELS.find(settings.model)))
	effort_option.select(maxi(0, Settings.EFFORTS.find(settings.effort)))
	material_model_option.select(maxi(0, Settings.MODELS.find(settings.material_model)))
	material_effort_option.select(maxi(0, Settings.EFFORTS.find(settings.material_effort)))
	geometry_option.select(maxi(0, Settings.GEOMETRY_MODES.find(settings.geometry_mode)))
	cad_url_edit.text = settings.cad_url
	cad_url_edit.editable = settings.geometry_mode == "cad"
	review_check.button_pressed = settings.review_layout
	prefetch_check.button_pressed = settings.prefetch
	cache_check.button_pressed = settings.use_cache
	_update_cache_info()
	settings_dialog.popup_centered()


## Cached responses and CAD meshes, as paths.
func _cache_files() -> PackedStringArray:
	var out := PackedStringArray()
	for dir in [LLMClient.CACHE_DIR, CadClient.CACHE_DIR]:
		if DirAccess.dir_exists_absolute(dir):
			for f in DirAccess.get_files_at(dir):
				out.append(dir.path_join(f))
	return out


func _update_cache_info() -> void:
	var n := _cache_files().size()
	cache_info.text = "%d cached" % n
	clear_cache_button.disabled = n == 0


## Takes effect immediately, independent of Save/Cancel.
func _clear_cache() -> void:
	var n := 0
	for f in _cache_files():
		if DirAccess.remove_absolute(f) == OK:
			n += 1
	_update_cache_info()
	_set_status("Cleared %d cached files." % n)


func _save_settings() -> void:
	settings.api_key = key_edit.text.strip_edges()
	settings.model = Settings.MODELS[model_option.selected]
	settings.effort = Settings.EFFORTS[effort_option.selected]
	settings.material_model = Settings.MODELS[material_model_option.selected]
	settings.material_effort = Settings.EFFORTS[material_effort_option.selected]
	settings.geometry_mode = Settings.GEOMETRY_MODES[geometry_option.selected]
	settings.cad_url = cad_url_edit.text.strip_edges() if cad_url_edit.text.strip_edges() != "" else "http://127.0.0.1:8765"
	settings.review_layout = review_check.button_pressed
	settings.prefetch = prefetch_check.button_pressed
	settings.use_cache = cache_check.button_pressed
	settings.save_settings()
	_set_status("Settings saved.")
	_update_ui()


# --- Navigation ---------------------------------------------------------------

## Clears the current object and returns to the empty start view, ready to type.
func _new_search() -> void:
	search_box.grab_focus()
	search_box.select_all()
	if busy:
		return
	root_node = null
	focus = null
	selected = null
	hovered = null
	for c in level_root.get_children():
		c.queue_free()
	bodies.clear()
	labels.clear()
	links.clear()
	explode = 0.0
	explode_slider.set_value_no_signal(0.0)
	search_box.clear()
	camera.home()
	_set_status("")
	_update_ui()


func _search(text: String) -> void:
	text = text.strip_edges()
	if text == "" or busy:
		return
	search_box.release_focus()
	decomposer.cancel_background()
	var node := ExplorerNode.new()
	node.name = text
	node.kind = "object"
	if await _enter(node, null):
		root_node = node
		settings.add_recent(text)
		_update_menus()


## Expands (if needed) and focuses a node. Returns true on success.
func _enter(node: ExplorerNode, from_body: StaticBody3D) -> bool:
	if busy or node == null:
		return false
	if node.is_leaf():
		_select(node)
		_set_status("%s is a fundamental particle: no known substructure." % node.name)
		return false
	busy = true
	if from_body and settings.animate:
		await camera.zoom_into(from_body.global_position)
	if not node.expanded:
		_show_progress("Breaking down %s…" % node.name)
		var err: String = await decomposer.expand(node)
		_show_progress("")
		if err != "":
			busy = false
			_set_status("⚠ " + err)
			camera.home()
			return false
	busy = false
	_show_level(node, 0.6)
	_set_status("")
	return true


func _go_up() -> void:
	if busy or focus == null or focus.get_parent_node() == null:
		return
	var previous := focus
	_show_level(focus.get_parent_node(), 25.0)
	_select(previous)


func _jump_to(node: ExplorerNode) -> void:
	if busy or node == null or node == focus:
		return
	_show_level(node, 25.0 if focus.path().has(node) else 0.6)


func _show_level(node: ExplorerNode, camera_start: float) -> void:
	focus = node
	selected = null
	hovered = null
	_build_level()
	camera.reveal(camera_start)
	_update_ui()


func _build_level() -> void:
	for c in level_root.get_children():
		c.queue_free()
	bodies.clear()
	labels.clear()
	links.clear()
	var kids := focus.children
	if kids.is_empty():
		return
	var lo := Vector3.INF
	var hi := -Vector3.INF
	for c in kids:
		var r := c.radius()
		if c.data.has("orbit"):
			r = c.data.orbit.radius
			lo = lo.min(-Vector3.ONE * r)
			hi = hi.max(Vector3.ONE * r)
		else:
			lo = lo.min(c.position - Vector3.ONE * r)
			hi = hi.max(c.position + Vector3.ONE * r)
	level_center = (lo + hi) * 0.5
	var extent := hi - lo
	level_scale = VIEW_EXTENT / maxf(extent[extent.max_axis_index()], 1e-9)

	var show_labels := kids.size() <= 40
	for c in kids:
		var body := Visuals.build_body(c, level_scale)
		body.position = (c.position - level_center) * level_scale
		body.set_meta("base_pos", body.position)
		level_root.add_child(body)
		bodies.append(body)
		if c.kind == "nucleus" or (show_labels and not c.kind in UNLABELED_KINDS):
			var h := c.size.y * 0.5 if c.kind in ["assembly", "part"] else c.radius()
			var l := Visuals.add_label(body, c.display_label(), h * level_scale + 0.1)
			body.set_meta("label", l)
			labels.append(l)
	_build_decor()
	explode = 0.0
	explode_slider.set_value_no_signal(0.0)
	_apply_explode()


func _build_decor() -> void:
	var s := level_scale
	if focus.data.has("bonds"):
		for b in focus.data.bonds:
			var mi := Visuals.make_link(0.07 * s, Color(0.75, 0.77, 0.82))
			level_root.add_child(mi)
			links.append([mi, bodies[b[0]], bodies[b[1]]])
	if focus.data.has("shells"):
		for sh in focus.data.shells:
			var ring := Visuals.make_ring(sh.radius * s, 0.012 * s, sh.basis)
			ring.position = -level_center * s
			level_root.add_child(ring)
	if focus.data.get("gluons", false):
		for i in bodies.size():
			for j in range(i + 1, bodies.size()):
				var mi := Visuals.make_link(0.05 * s, Color(1.0, 0.85, 0.3), true)
				level_root.add_child(mi)
				links.append([mi, bodies[i], bodies[j]])


func _apply_explode() -> void:
	if bodies.is_empty():
		return
	# Spread parts outward and stack them vertically (ordered by height) like an exploded diagram.
	var order := range(bodies.size())
	order.sort_custom(func(a, b): return bodies[a].get_meta("base_pos").y < bodies[b].get_meta("base_pos").y)
	var n := bodies.size()
	var spacing := clampf(6.0 / n, 0.35, 1.2)
	for rank in n:
		var body := bodies[order[rank]]
		var node: ExplorerNode = body.get_meta("node")
		if node.data.has("orbit") or node.data.has("jitter"):
			continue
		var base: Vector3 = body.get_meta("base_pos")
		var radial := Vector3(base.x, 0, base.z) * 0.5
		var lift := Vector3.UP * (rank - (n - 1) * 0.5) * spacing
		body.position = base + (radial + lift) * explode
	_refresh_highlight()


func _body_for(node: ExplorerNode) -> StaticBody3D:
	for b in bodies:
		if b.get_meta("node") == node:
			return b
	return null


func _select(node: ExplorerNode) -> void:
	selected = node if node != focus else null
	_refresh_highlight()
	_update_ui()
	if selected:
		var idx := focus.children.find(selected) if focus else -1
		if idx >= 0:
			child_list.select(idx)
			child_list.ensure_current_is_visible()
	else:
		child_list.deselect_all()


# --- Input & per-frame --------------------------------------------------------

func _on_view_input(event: InputEvent) -> void:
	camera.handle_input(event)
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		if event.pressed:
			search_box.release_focus()
			_press_pos = event.position
			if event.double_click and hovered:
				_enter(hovered.get_meta("node"), hovered)
		elif event.position.distance_to(_press_pos) < 6.0:
			_select(hovered.get_meta("node") if hovered else null)
	elif event is InputEventMouseMotion:
		_mouse_pos = event.position


func _unhandled_key_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel"):
		_select(null)


func _physics_process(_delta: float) -> void:
	var body: StaticBody3D = null
	if not busy and _mouse_in_view:
		body = _pick(_mouse_pos * get_window().content_scale_factor)
	if body != hovered:
		hovered = body
		_refresh_highlight()
		if not busy:
			if hovered:
				var n: ExplorerNode = hovered.get_meta("node")
				_set_status("%s  ·  %s  ·  double-click to break down" % [n.display_label() if n.label == "" else n.name, n.kind_label()])
			else:
				_set_status("")


func _pick(screen_pos: Vector2) -> StaticBody3D:
	var from := camera.project_ray_origin(screen_pos)
	var dir := camera.project_ray_normal(screen_pos)
	var space := camera.get_world_3d().direct_space_state
	var exclude: Array[RID] = []
	var first: StaticBody3D = null
	# Look through mostly-transparent parts (e.g. a clear barrel) to what's inside.
	for i in 6:
		var q := PhysicsRayQueryParameters3D.create(from, from + dir * 500.0)
		q.exclude = exclude
		var hit := space.intersect_ray(q)
		if hit.is_empty():
			break
		var body := hit.collider as StaticBody3D
		if body == null or not body.has_meta("node"):
			break
		if first == null:
			first = body
		if (body.get_meta("node") as ExplorerNode).opacity >= 0.6:
			return body
		exclude.append(body.get_rid())
	return first


func _process(delta: float) -> void:
	if settings.animate:
		_time += delta
	for b in bodies:
		var n: ExplorerNode = b.get_meta("node")
		if n.data.has("orbit"):
			var o: Dictionary = n.data.orbit
			var a: float = o.phase + _time * o.speed
			var local: Vector3 = o.basis * Vector3(cos(a), 0, sin(a)) * o.radius
			b.position = (local - level_center) * level_scale
		elif n.data.has("jitter"):
			var base: Vector3 = b.get_meta("base_pos")
			var sd: float = n.data.seed
			var wobble := Vector3(sin(_time * 3.1 + sd), sin(_time * 2.7 + sd * 2.0), sin(_time * 3.7 + sd * 3.0))
			b.position = base + wobble * n.data.jitter * level_scale
	for l in links:
		Visuals.orient_link(l[0], l[1].position, l[2].position)


func _refresh_highlight() -> void:
	# Assembled parts overlap, so their labels only show when exploded or pointed at.
	var crowded := focus != null and focus.kind in SPATIAL_KINDS and explode < 0.25
	for b in bodies:
		var lvl := 0
		if b.get_meta("node") == selected:
			lvl = 2
		elif b == hovered:
			lvl = 1
		Visuals.highlight(b, lvl)
		if b.has_meta("label"):
			(b.get_meta("label") as Label3D).visible = settings.show_labels and (lvl > 0 or not crowded)


## Shows a progress overlay over the 3D view; an empty text hides it.
func _show_progress(text: String) -> void:
	progress_label.text = text
	progress_overlay.visible = text != ""
	welcome.visible = focus == null and text == ""
	if text != "":
		status_label.text = ""


func _set_status(text: String) -> void:
	if text == "":
		text = "Ready" if focus == null else "Click a component to select it, double-click to break it down"
	status_label.text = text


# --- Info panel ---------------------------------------------------------------

func _update_ui() -> void:
	welcome.visible = focus == null and not progress_overlay.visible
	welcome.text = "Search for any object to start exploring.\nBreak it into parts, materials, molecules, atoms, nuclei… all the way down to quarks."
	if settings.effective_api_key() == "":
		welcome.text += "\n\nNo API key yet? Try the offline demo: \"ink pen\""
	for c in breadcrumb.get_children():
		c.queue_free()
	up_tool.disabled = focus == null or focus.get_parent_node() == null
	top_tool.disabled = up_tool.disabled
	if focus == null:
		get_window().title = "Object Explorer"
		info_title.text = "Nothing loaded"
		info_kind.text = ""
		info_scale.text = ""
		info_desc.text = "Search for an object in the toolbar, or use File ▸ Open Recent."
		info_desc.visible = true
		info_toggle.visible = false
		info_text.visible = false
		dive_button.text = "Break Down"
		dive_button.disabled = true
		child_list.clear()
		explode_box.visible = false
		level_label.text = ""
		_update_menus()
		if status_label.text == "":
			_set_status("")
		return

	get_window().title = "%s — Object Explorer" % focus.name
	var path := focus.path()
	for i in path.size():
		if i > 0:
			var sep := Label.new()
			sep.text = "›"
			breadcrumb.add_child(sep)
		var b := Button.new()
		b.text = path[i].name
		b.flat = i != path.size() - 1
		var target := path[i]
		b.pressed.connect(func(): _jump_to(target))
		breadcrumb.add_child(b)

	var shown := selected if selected else focus
	info_title.text = shown.display_label() if shown.label == "" else "%s (%s)" % [shown.name, shown.label]
	info_kind.text = shown.kind_label() + ("" if shown == focus else "  ·  in %s" % focus.name)
	info_scale.text = _scale_text(shown)
	var facts := PackedStringArray()
	if shown.fraction > 0.0:
		facts.append("[b]Share:[/b] ≈ %s%% by mass" % str(snappedf(shown.fraction, 0.1)))
	if shown.formula != "":
		facts.append("[b]Formula:[/b] " + shown.formula)
	if shown.data.has("note"):
		facts.append(str(shown.data.note))
	info_desc.text = "\n".join(facts)
	info_desc.visible = not facts.is_empty()
	_update_info_section(shown)
	dive_button.disabled = selected == null or selected.is_leaf()
	if selected == null:
		dive_button.text = "Select a component to break down"
	elif selected.is_leaf():
		dive_button.text = "Fundamental particle"
	else:
		dive_button.text = "Break Down %s" % selected.name

	child_list.clear()
	for c in focus.children:
		var line := c.display_label()
		if c.label != "":
			line = "%s  (%s)" % [c.name, c.label]
		if c.fraction > 0.0:
			line += "  ·  %s%%" % str(snappedf(c.fraction, 0.1))
		child_list.add_item(line)
	explode_box.visible = focus.kind in SPATIAL_KINDS and focus.children.any(func(c): return c.kind in ["assembly", "part"])
	level_label.text = "%s  ·  %d components  ·  %s" % [focus.kind_label(), focus.children.size(), _scale_text(focus)]
	_update_menus()


## The optional "Show Info" section: the description loads only when the section is open.
func _update_info_section(shown: ExplorerNode) -> void:
	info_toggle.visible = true
	info_toggle.text = "▾ Hide Info" if settings.show_info else "▸ Show Info"
	info_text.visible = settings.show_info
	if not settings.show_info:
		return
	if shown.description != "":
		info_text.text = shown.description
	elif shown.data.has("info_error"):
		info_text.text = "⚠ " + str(shown.data.info_error)
	else:
		info_text.text = "Loading description…"
		_load_info(shown)


func _load_info(node: ExplorerNode) -> void:
	if node.data.get("describing", false):
		return
	node.data["describing"] = true
	var res: Dictionary = await llm.describe(node)
	node.data.erase("describing")
	if res.ok:
		node.description = res.text
		node.data.erase("info_error")
	else:
		node.data["info_error"] = res.error
	if focus and node == (selected if selected else focus):
		_update_info_section(node)


## A background review replaced the children of `node`; redraw it if it's on screen.
func _on_refined(node: ExplorerNode) -> void:
	if node != focus or busy:
		return
	var selected_name := selected.name if selected else ""
	selected = null
	hovered = null
	_build_level()
	for c in focus.children:
		if c.name == selected_name:
			selected = c
			break
	_refresh_highlight()
	_update_ui()
	if selected:
		child_list.select(focus.children.find(selected))
	_set_status("Layout of %s refined." % node.name)


func _scale_text(n: ExplorerNode) -> String:
	var unit: float = focus.data.get("unit_m", -1.0)
	if unit <= 0.0:
		return "Samples side by side (not to scale)"
	if n == focus:
		return "Field of view ≈ " + _si(VIEW_EXTENT / level_scale * unit)
	return "Size ≈ " + _si(n.radius() * 2.0 * unit) + ("  (enlarged for visibility)" if n.kind == "nucleus" else "")


func _si(meters: float) -> String:
	var units := [[1.0, "m"], [1e-3, "mm"], [1e-6, "µm"], [1e-9, "nm"], [1e-12, "pm"], [1e-15, "fm"], [1e-18, "am"]]
	for u in units:
		if meters >= u[0] * 0.999:
			return "%s %s" % [str(snappedf(meters / u[0], 0.01)), u[1]]
	return "%.2e m" % meters
