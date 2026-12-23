var script_class = "tool"
# OBJECT SHAPES
# Places a chosen number of objects along a geometric shape, with the Object Tool or the Scatter Tool.
#
# How it works:
# - One panel, moved to the top of whichever of the two tools is open. With "Shape Mode" OFF nothing
#   else runs and the tools are untouched.
# - With it ON, a transparent layer over the map view (shape_overlay.gd) takes the left clicks. The
#   tool's own preview is made transparent.
# - The preview is made of plain sprites in the current level. They are not objects: Dungeondraft
#   never saves them, and they are hidden during exports.
# - "Place" creates the objects the way Dungeondraft loads them from a map, with one undo step.

const TOOLS := ["ObjectTool", "ScatterTool"]
const PANEL_NAME := "ObjectShapesPanel"
const OVERLAY_NAME := "ObjectShapesOverlay"
const PREVIEW_NAME := "ObjectShapesPreview"
const CONTENT_PATH := "VPartition/Panels/HSplit/Content"
# Rectangles where the Unofficial Patch must act as if the mouse were over the interface.
const UI_RECTS_KEY := "_extra_ui_rects"
const UI_RECT_NAME := "object_shapes"

const ORIENTATIONS := ["Towards the centre", "Outwards", "Along the shape", "Random", "One direction", "Tool's rotation"]
const TO_CENTRE := 0
const OUTWARDS := 1
const ALONG := 2
const RANDOM := 3
const ONE_DIRECTION := 4
const TOOL_ROTATION := 5

const MAX_COUNT := 500
const HANDLE_PX := 6.0
const GRAB_PX := 12.0
const ROTATE_PX := 32.0
const MIN_SHAPE_PX := 10.0
const MIN_HALF := 8.0
const POLL_FRAMES := 6  # the tool's settings are read this often
const LINE_COLOR := Color(0.35, 0.8, 1.0, 0.9)
const EDGE_COLOR := Color(0, 0, 0, 0.6)

var Geometry
var RecordScript

const DEFAULTS := {
	"shape": "Circle", "count": 12, "spacing": 0, "distance": 0, "orientation": TO_CENTRE, "angle": 0,
	"sides": 6, "points": 5, "inner": 50, "arc": 180, "turns": 3,
}

var _params := DEFAULTS.duplicate()

# Interface
var _panel: VBoxContainer
var _toggle: CheckButton
var _frame: PanelContainer
var _options: VBoxContainer
var _group: VBoxContainer  # where the next settings are added
var _rows := {}
var _angle_label: Label
var _place_button: Button
var _cancel_button: Button
var _overlay: Control

# The shape being edited. Rotation is in radians, `half` is half of its width and height.
var _pending := false
var _center := Vector2()
var _half := Vector2()
var _rotation := 0.0

# What the mouse is doing: "", "draw", "move", "resize", "rotate" or "end" (one end of a line)
var _drag := ""
var _press_taken := false
var _anchor := Vector2()
var _drag_corner := Vector2()
var _drag_center := Vector2()
var _drag_start := Vector2()

# Random numbers of each object. They only change with "Reroll" (or after "Place").
var _seed := 0
var _rolls := []

var _tool_state := {}
var _tool_hash := 0
var _dirty := false
var _poll := 0
var _preview_root: Node2D
var _colour_materials := {}  # texture path: material of the tool, or null if not colorable
var _tinted := {}            # texture path + colour: material ready to use
var _mirror_button = null


# ==================== START ====================

func start() -> void:
	Geometry = ResourceLoader.load(Global.Root + "scripts/shape_geometry.gd", "GDScript", true)
	RecordScript = ResourceLoader.load(Global.Root + "scripts/shape_record.gd", "GDScript", true)
	var overlay_script = ResourceLoader.load(Global.Root + "scripts/shape_overlay.gd", "GDScript", true)
	var content = Global.Editor.get_node_or_null(CONTENT_PATH)
	if Geometry == null or RecordScript == null or overlay_script == null or content == null:
		printerr("[ObjectShapes] Could not start: a script or the map view was not found.")
		return
	randomize()
	_seed = randi()
	_remove_child_named(content, OVERLAY_NAME)
	_overlay = Control.new()
	_overlay.set_script(overlay_script)
	_overlay.name = OVERLAY_NAME
	_overlay.main = self
	_overlay.mouse_filter = Control.MOUSE_FILTER_PASS
	_overlay.visible = false
	content.add_child(_overlay)
	content.move_child(_overlay, 0)
	_overlay.set_anchors_and_margins_preset(Control.PRESET_WIDE)
	_overlay.set_process(false)

	_build_panel()
	for tool_name in TOOLS:
		var tool_panel = Global.Editor.Toolset.GetToolPanel(tool_name)
		_remove_child_named(tool_panel.Align, PANEL_NAME)
		# Links left by the previous map, if any.
		for link in tool_panel.get_signal_connection_list("visibility_changed"):
			if link["method"] == "_on_tool_panel_shown":
				tool_panel.disconnect("visibility_changed", link["target"], link["method"])
		tool_panel.connect("visibility_changed", self, "_on_tool_panel_shown", [tool_name])
	_move_panel(TOOLS[1] if Global.Editor.ActiveToolName == TOOLS[1] else TOOLS[0])
	Global.WorldUI.connect("visibility_changed", self, "_show_preview")
	_set_ui_rect(false)
	print("[ObjectShapes] Ready.")


func _remove_child_named(parent: Node, child_name: String) -> void:
	var old = parent.get_node_or_null(child_name)
	if old != null:
		parent.remove_child(old)
		old.queue_free()


# ==================== PANEL ====================

func _build_panel() -> void:
	var reset_icon = _load_icon("icons/reset.png", 0.5)
	_panel = VBoxContainer.new()
	_panel.name = PANEL_NAME
	_toggle = CheckButton.new()
	_toggle.text = "Shape Mode"
	_toggle.hint_tooltip = "Place several objects along a shape.\nOFF: the tool works as usual."
	_toggle.focus_mode = Control.FOCUS_NONE
	_toggle.connect("toggled", self, "_on_mode_toggled")
	_frame = PanelContainer.new()
	_frame.add_stylebox_override("panel", _frame_style(false))
	_panel.add_child(_frame)
	var content = VBoxContainer.new()
	_frame.add_child(content)
	content.add_child(_toggle)
	_options = VBoxContainer.new()
	_options.visible = false
	content.add_child(_options)

	_add_group()
	_add_menu("shape", "Shape", Geometry.NAMES, "")
	_add_slider("sides", "Sides", 3, 12, 1, "", reset_icon)
	_add_slider("points", "Points", 3, 16, 1, "", reset_icon)
	_add_slider("inner", "Inner radius (%)", 10, 95, 1, "How deep the star goes in between its points.", reset_icon)
	_add_slider("arc", "Arc angle", 10, 350, 1, "", reset_icon)
	_add_slider("turns", "Turns", 1, 8, 0.5, "", reset_icon)
	_add_group()
	_add_slider("count", "Count", 1, MAX_COUNT, 1, "Total number of objects.", reset_icon)
	_add_slider("spacing", "Spacing randomness (%)", 0, 100, 1, "Objects get closer to or further from each other along the shape.", reset_icon)
	_add_slider("distance", "Distance randomness (%)", 0, 100, 1, "Objects drift away from the outline, on both sides.\n100%: up to half the radius of the shape.", reset_icon)
	_add_group()
	_add_menu("orientation", "Orientation", ORIENTATIONS, "Where the bottom of the image points to.\nTowards / Outwards on a line: its two sides.\nAlong the shape: parallel to each side.\nTool's rotation: the rotation set in this tool.")
	_angle_label = _add_slider("angle", "Angle offset", -180, 180, 1, "", reset_icon)

	var buttons = HBoxContainer.new()
	buttons.add_child(_button("Reroll", "_on_reroll", "Draw new random numbers."))
	_place_button = _button("Place", "place", "Turn the preview into normal objects (Enter).")
	_cancel_button = _button("Cancel", "cancel", "Remove the shape without placing anything (Escape).")
	buttons.add_child(_place_button)
	buttons.add_child(_cancel_button)
	_options.add_child(buttons)
	_refresh_panel()


func _button(text: String, method: String, tip: String) -> Button:
	var button = Button.new()
	button.text = text
	button.hint_tooltip = tip
	button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	button.focus_mode = Control.FOCUS_NONE
	button.connect("pressed", self, method)
	_outline_button(button)
	return button


# 1 px grey outline, corners rounded by 3 px. Same margins in every state, so nothing moves.
func _outline_button(button: Button) -> void:
	var backgrounds = {
		"normal": Color(0, 0, 0, 0.18), "hover": Color(1, 1, 1, 0.07),
		"pressed": Color(0.26, 0.42, 0.6, 0.55), "disabled": Color(0, 0, 0, 0.1),
	}
	for state in backgrounds:
		var grey = 0.3 if state == "disabled" else 0.5
		button.add_stylebox_override(state, _box_style(backgrounds[state], Color(grey, grey, grey), 3, 4))


func _box_style(background: Color, border: Color, radius: int, margin: int) -> StyleBoxFlat:
	var style = StyleBoxFlat.new()
	style.bg_color = background
	style.border_color = border
	style.set_border_width_all(1)
	style.set_corner_radius_all(radius)
	for side in [MARGIN_LEFT, MARGIN_TOP, MARGIN_RIGHT, MARGIN_BOTTOM]:
		style.set_default_margin(side, margin)
	return style


# The frame around the switch and its settings, like Roof Builder's. OFF: no frame, same margins.
func _frame_style(on: bool) -> StyleBox:
	if on:
		return _box_style(Color(0, 0, 0, 0.12), Color(0.45, 0.65, 1, 0.5), 5, 4)
	var style = StyleBoxEmpty.new()
	for side in [MARGIN_LEFT, MARGIN_TOP, MARGIN_RIGHT, MARGIN_BOTTOM]:
		style.set_default_margin(side, 4)
	return style


# A block of related settings, with a blue accent on its left.
func _add_group() -> void:
	var style = _box_style(Color(1, 1, 1, 0.045), Color(0.45, 0.65, 1, 0.3), 4, 4)
	style.border_width_left = 3
	style.set_default_margin(MARGIN_LEFT, 6)
	var block = PanelContainer.new()
	block.add_stylebox_override("panel", style)
	_group = VBoxContainer.new()
	block.add_child(_group)
	_options.add_child(block)


func _load_icon(path: String, scale: float) -> ImageTexture:
	var image = Image.new()
	if image.load(Global.Root + path) != OK:
		return null
	image.resize(int(image.get_width() * scale), int(image.get_height() * scale), Image.INTERPOLATE_LANCZOS)
	var texture = ImageTexture.new()
	texture.create_from_image(image)
	return texture


func _add_row(key: String, text: String, tip: String) -> VBoxContainer:
	var row = VBoxContainer.new()
	var label = Label.new()
	label.text = text
	label.hint_tooltip = tip
	label.mouse_filter = Control.MOUSE_FILTER_PASS
	row.add_child(label)
	_group.add_child(row)
	_rows[key] = row
	return row


func _add_menu(key: String, text: String, names: Array, tip: String) -> void:
	var menu = OptionButton.new()
	for item in names:
		menu.add_item(item)
	menu.hint_tooltip = tip
	menu.focus_mode = Control.FOCUS_NONE
	menu.connect("item_selected", self, "_on_menu", [key, names])
	_add_row(key, text, tip).add_child(menu)


func _add_slider(key: String, text: String, low: float, high: float, step: float, tip: String, reset_icon: Texture) -> Label:
	var row = _add_row(key, text, tip)
	var line = HBoxContainer.new()
	var slider = HSlider.new()
	slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	slider.size_flags_vertical = Control.SIZE_FILL
	slider.focus_mode = Control.FOCUS_NONE
	slider.hint_tooltip = tip
	var box = SpinBox.new()
	box.align = LineEdit.ALIGN_CENTER
	box.min_value = low
	box.max_value = high
	box.step = step
	# A large range: small numbers stay easy to reach.
	box.exp_edit = key == "count"
	box.value = _params[key]
	box.share(slider)
	box.connect("value_changed", self, "_on_slider", [key])
	box.get_line_edit().connect("text_entered", self, "_on_text_entered", [box.get_line_edit()])
	line.add_child(slider)
	line.add_child(box)
	var reset = Button.new()
	reset.icon = reset_icon
	reset.hint_tooltip = "Reset to " + str(DEFAULTS[key])
	reset.focus_mode = Control.FOCUS_NONE
	reset.connect("pressed", self, "_on_reset", [box, key])
	line.add_child(reset)
	row.add_child(line)
	return row.get_child(0)


func _on_tool_panel_shown(tool_name: String) -> void:
	if is_instance_valid(_panel) and Global.Editor.Toolset.GetToolPanel(tool_name).visible:
		# Later: the tree cannot be changed while Dungeondraft is showing the panel.
		call_deferred("_move_panel", tool_name)


func _move_panel(tool_name: String) -> void:
	if not is_instance_valid(_panel):
		return
	var align = Global.Editor.Toolset.GetToolPanel(tool_name).Align
	if _panel.get_parent() == align:
		return
	if _panel.get_parent() != null:
		_panel.get_parent().remove_child(_panel)
	align.add_child(_panel)
	align.move_child(_panel, 0)


func _refresh_panel() -> void:
	var shape = _params["shape"]
	_rows["sides"].visible = shape == "Polygon"
	_rows["points"].visible = shape == "Star"
	_rows["inner"].visible = shape == "Star"
	_rows["arc"].visible = shape == "Arc"
	_rows["turns"].visible = shape == "Spiral"
	var orientation = _params["orientation"]
	_rows["angle"].visible = orientation in [TO_CENTRE, OUTWARDS, ALONG, ONE_DIRECTION]
	_angle_label.text = "Direction (angle)" if orientation == ONE_DIRECTION else "Angle offset"
	_place_button.disabled = not _pending
	_cancel_button.disabled = not _pending


func _on_menu(index: int, key: String, names: Array) -> void:
	_params[key] = names[index] if key == "shape" else index
	_dirty = true
	_refresh_panel()


func _on_slider(value: float, key: String) -> void:
	_params[key] = value
	_dirty = true


func _on_reset(box: SpinBox, key: String) -> void:
	box.value = DEFAULTS[key]


func _on_text_entered(_text: String, line_edit: LineEdit) -> void:
	# So that the next Enter places the shape.
	line_edit.release_focus()


func _on_reroll() -> void:
	_seed = randi()
	_rolls = []
	_dirty = true


func _on_mode_toggled(on: bool) -> void:
	_options.visible = on
	_frame.add_stylebox_override("panel", _frame_style(on))
	if on:
		_overlay.set_process(true)
	else:
		cancel()
		_overlay.set_process(false)
		_overlay.visible = false
		_set_ui_rect(false)
		_fade_tool_preview(false)


# ==================== EVERY FRAME (Shape Mode ON only) ====================

func _active_tool() -> String:
	if not _toggle.pressed or Global.Editor.SuppressTool:
		return ""
	var tool_name = Global.Editor.ActiveToolName
	return tool_name if tool_name in TOOLS else ""


func overlay_process() -> void:
	if not is_instance_valid(Global.World):
		return
	var tool_name = _active_tool()
	var active = tool_name != ""
	if _overlay.visible != active:
		_overlay.visible = active
		_poll = 0
	_show_preview()
	_set_ui_rect(active)
	if not active:
		_drag = ""
		return
	_fade_tool_preview(true)
	# The button was released where Godot could not tell (another window...).
	if _drag != "" and not Input.is_mouse_button_pressed(BUTTON_LEFT):
		_end_drag()
	if not _pending:
		return
	_poll -= 1
	if _poll <= 0:
		_poll = POLL_FRAMES
		_read_tool(tool_name)
	if not is_instance_valid(_preview_root) or _preview_root.get_parent() != Global.World.Level:
		_dirty = true
	if _dirty:
		_dirty = false
		_rebuild_preview()
	_overlay.update()  # the camera may have moved


# The Unofficial Patch's scatter features take the clicks before the interface gets them, except over
# these rectangles. Its zoom (Ctrl + wheel) and scale (Alt + wheel) must keep working over the map.
# The rectangle is only there while the mouse is over the map: this data goes into the saved map.
func _set_ui_rect(on: bool) -> void:
	var rect = _overlay.get_global_rect()
	on = on and rect.has_point(_overlay.get_global_mouse_position())
	if on and (Input.is_key_pressed(KEY_CONTROL) or (Input.is_key_pressed(KEY_ALT) and Global.Editor.ActiveToolName == "ObjectTool")):
		on = false
	var rects = Global.ModMapData.get(UI_RECTS_KEY)
	if on:
		if not (rects is Dictionary):
			rects = {}
			Global.ModMapData[UI_RECTS_KEY] = rects
		rects[UI_RECT_NAME] = rect
	elif rects is Dictionary:
		rects.erase(UI_RECT_NAME)
		if rects.empty():
			Global.ModMapData.erase(UI_RECTS_KEY)


# Dungeondraft sets the visibility of the tool's preview itself on every frame: only its opacity is free.
func _fade_tool_preview(hide: bool) -> void:
	for tool_name in TOOLS:
		var preview = Global.Editor.Tools[tool_name].Preview
		if preview != null and is_instance_valid(preview):
			preview.modulate.a = 0.0 if hide else 1.0


# ==================== TOOL SETTINGS ====================

func _read_tool(tool_name: String) -> void:
	var tool_ = Global.Editor.Tools[tool_name]
	var state := {
		"tool": tool_name, "layer": tool_.ActiveLayer, "shadow": tool_.Shadow, "under": int(tool_.Sorting) == 1,
		"block_light": false, "mirror": false, "textures": [],
	}
	if tool_name == "ObjectTool":
		state["textures"] = [tool_.get("texture")]
		state["block_light"] = tool_.BlockLight
		state["rotation"] = [tool_.Rotation.value, tool_.Rotation.value]
		state["scale"] = [tool_.Scale.value, tool_.Scale.value]
		state["colours"] = [tool_.get("customColor")]
	else:
		var textures = tool_.get("textures")
		if textures != null:
			state["textures"] = Array(textures)
		state["rotation"] = [tool_.MinRotation.value, tool_.MaxRotation.value]
		state["scale"] = [tool_.MinScale.value, tool_.MaxScale.value]
		var colours = tool_.Colors
		state["colours"] = Array(colours) if colours != null and colours.size() > 0 else [tool_.get("customColor")]
		state["mirror"] = _random_mirror()
	while state["textures"].has(null):
		state["textures"].erase(null)
	var state_hash = state.hash()
	if state_hash != _tool_hash:
		_tool_hash = state_hash
		_tool_state = state
		_dirty = true


# "Random Mirror" of the mod Minor Utils, which only sees the strokes of the Scatter Tool itself.
func _random_mirror() -> bool:
	if _mirror_button == null or not is_instance_valid(_mirror_button):
		_mirror_button = null
		for child in Global.Editor.Toolset.GetToolPanel("ScatterTool").Align.get_children():
			if child is CheckButton and child.text == "Random Mirror":
				_mirror_button = child
	return _mirror_button != null and _mirror_button.pressed


# Material of a colorable texture, null for the others. Only Dungeondraft knows which is which: its own
# tool is asked, with an object that exists just for the question.
func _colour_material(texture: Texture):
	var path = texture.resource_path
	if _colour_materials.has(path):
		return _colour_materials[path]
	var tool_ = Global.Editor.Tools[_tool_state["tool"]]
	var real_preview = tool_.Preview
	var probe = Global.World.Level.Objects.CreateObject(0)
	probe.set_meta("preview", true)
	probe.Texture = texture
	tool_.Preview = probe
	tool_.PromoteCustomColor()
	tool_.Preview = real_preview
	var material = probe.Sprite.material if probe.HasCustomColor() else null
	probe.free()
	# The question also changed the material of the large preview of the library.
	var shown = null
	if real_preview != null and real_preview.HasCustomColor():
		shown = real_preview.Sprite.material
	Global.Editor.Preview.SetPreviewMaterial(shown)
	_colour_materials[path] = material
	return material


# ==================== OBJECTS OF THE SHAPE ====================

func _make_rolls(count: int) -> void:
	var rng = RandomNumberGenerator.new()
	# One seed per object: changing the count does not change the first ones.
	for i in range(_rolls.size(), count):
		rng.seed = hash([_seed, i])
		_rolls.append({
			"spacing": rng.randf_range(-1, 1), "distance": rng.randf_range(-1, 1), "rotation": rng.randf(),
			"scale": rng.randf(), "texture": rng.randf(), "colour": rng.randf(), "mirror": rng.randf() < 0.5,
		})


func _pick(list: Array, roll: float):
	return list[int(min(roll * list.size(), list.size() - 1))]


# The objects of the shape, used by both the preview and the real ones.
func _compute_items() -> Array:
	var items := []
	var state = _tool_state
	if state.empty() or state["textures"].empty():
		return items
	var count = int(_params["count"])
	_make_rolls(count)
	var spots = Geometry.spread(_params["shape"], _half, _params, count,
			_params["spacing"] / 100.0, _params["distance"] / 100.0, _rolls)
	for i in range(spots.size()):
		var roll = _rolls[i]
		var texture = _pick(state["textures"], roll["texture"])
		var angle := 0.0
		# The bottom of an image at rotation 0 points down, which is 90 degrees.
		var outwards = spots[i]["outward"].rotated(_rotation).angle() - PI / 2
		match int(_params["orientation"]):
			TO_CENTRE:
				angle = outwards + PI + deg2rad(_params["angle"])
			OUTWARDS:
				angle = outwards + deg2rad(_params["angle"])
			ALONG:
				angle = spots[i]["along"].rotated(_rotation).angle() + deg2rad(_params["angle"])
			RANDOM:
				angle = roll["rotation"] * TAU
			ONE_DIRECTION:
				angle = deg2rad(_params["angle"])
			TOOL_ROTATION:
				angle = deg2rad(lerp(state["rotation"][0], state["rotation"][1], roll["rotation"]))
		items.append({
			"position": _center + spots[i]["position"].rotated(_rotation),
			"rotation": wrapf(angle, -PI, PI),
			"scale": lerp(state["scale"][0], state["scale"][1], roll["scale"]),
			"texture": texture,
			"colour": _pick(state["colours"], roll["colour"]) if _colour_material(texture) != null else null,
			"mirror": state["mirror"] and roll["mirror"],
		})
	return items


# ==================== PREVIEW ====================

func _rebuild_preview() -> void:
	var level = Global.World.Level
	if not is_instance_valid(_preview_root) or _preview_root.get_parent() != level:
		_free_preview()
		_preview_root = Node2D.new()
		_preview_root.name = PREVIEW_NAME
		level.add_child(_preview_root)
	var items = _compute_items()
	var shadow_material = null
	var light_mask = 2
	if not items.empty():
		var under = _tool_state["under"]
		if under != (_preview_root.get_index() < level.Objects.get_index()):
			level.move_child(_preview_root, level.Objects.get_index() + (0 if under else 1))
		var preview = Global.Editor.Tools[_tool_state["tool"]].Preview
		if preview != null and is_instance_valid(preview):
			shadow_material = preview.get_child(0).material
			light_mask = preview.Sprite.light_mask
	while _preview_root.get_child_count() > items.size():
		_preview_root.get_child(_preview_root.get_child_count() - 1).free()
	while _preview_root.get_child_count() < items.size():
		var sprite = Sprite.new()
		var new_shadow = Sprite.new()
		new_shadow.show_behind_parent = true
		sprite.add_child(new_shadow)
		_preview_root.add_child(sprite)
	for i in range(items.size()):
		var item = items[i]
		var sprite: Sprite = _preview_root.get_child(i)
		sprite.texture = item["texture"]
		sprite.position = item["position"]
		sprite.rotation = item["rotation"]
		sprite.scale = Vector2(-item["scale"] if item["mirror"] else item["scale"], item["scale"])
		sprite.z_index = _tool_state["layer"]
		sprite.light_mask = light_mask
		sprite.material = _tinted_material(item)
		var shadow: Sprite = sprite.get_child(0)
		shadow.visible = _tool_state["shadow"] and shadow_material != null
		shadow.texture = item["texture"]
		shadow.material = shadow_material
		shadow.light_mask = light_mask
		# Dungeondraft's object shadow sticks out by 16 pixels on each side.
		var size = item["texture"].get_size()
		shadow.scale = (size + Vector2(32, 32)) / size
	_show_preview()


func _tinted_material(item: Dictionary):
	if item["colour"] == null:
		return null
	var key = item["texture"].resource_path + item["colour"].to_html()
	if not _tinted.has(key):
		var material = _colour_material(item["texture"]).duplicate()
		material.set_shader_param("tint_r", item["colour"])
		_tinted[key] = material
	return _tinted[key]


# Also called when Dungeondraft hides its map interface, which is the first thing an export does.
func _show_preview() -> void:
	if is_instance_valid(_preview_root):
		_preview_root.visible = _pending and _active_tool() != "" and Global.WorldUI.visible


func _free_preview() -> void:
	if is_instance_valid(_preview_root):
		_preview_root.get_parent().remove_child(_preview_root)
		_preview_root.queue_free()
	_preview_root = null


# ==================== PLACE / CANCEL ====================

func cancel() -> void:
	_pending = false
	_drag = ""
	_free_preview()
	_tinted.clear()
	_refresh_panel()
	_overlay.update()


func place() -> void:
	var tool_name = _active_tool()
	if not _pending or tool_name == "":
		return
	_read_tool(tool_name)
	var items = _compute_items()
	if items.empty():
		Global.Editor.Warn("Object Shapes", "Choose at least one object in the library first.")
		return
	var level = Global.World.Level
	var objects = level.Objects
	var under = _tool_state["under"]
	var props := []
	for item in items:
		var data := {
			"position": var2str(item["position"]), "rotation": item["rotation"],
			"scale": var2str(Vector2(item["scale"], item["scale"])), "mirror": item["mirror"],
			"texture": item["texture"].resource_path, "layer": _tool_state["layer"],
			"shadow": _tool_state["shadow"], "block_light": _tool_state["block_light"],
		}
		if item["colour"] != null:
			data["custom_color"] = item["colour"].to_html()
		# No "node_id": Dungeondraft gives a new one, and tells the other mods about the new object.
		var prop = objects.LoadObject(data)
		if prop == null:
			continue
		if under:
			objects.move_child(prop, 0)
			objects.RemoveFromSearchTable(prop)
			objects.AddToSearchTable(prop, true)
		props.append(prop)
	if props.size() < items.size():
		printerr("[ObjectShapes] %d objects could not be placed." % (items.size() - props.size()))
	if not props.empty():
		var record = RecordScript.new()
		record.main = self
		record.level_id = level.ID
		for prop in props:
			record.entries.append({
				"id": prop.get_meta("node_id"), "data": prop.Save(false), "under": under, "child_index": prop.get_index(),
			})
		Global.Editor.History.CreateCustomRecord(record)
	# The next shape gets other random numbers.
	_on_reroll()
	cancel()


func undo_placement(record) -> void:
	for entry in record.entries:
		if Global.World.HasNodeID(entry["id"]):
			Global.World.DeleteNodeByID(entry["id"])


# Not LoadObject: it would count the objects a second time in the "Used" list of the library, because an
# undo made by a mod cannot take them off that list.
func redo_placement(record) -> void:
	var level = Global.World.GetLevelByID(record.level_id)
	if level == null:
		return
	var objects = level.Objects
	var restored := []
	for entry in record.entries:
		if Global.World.HasNodeID(entry["id"]):
			continue
		var prop = objects.CreateObject(0)
		prop.Load(entry["data"])
		objects.AddToSearchTable(prop, entry["under"])
		restored.append([entry["child_index"], prop])
	# From the lowest place to the highest, so that each one ends where it was.
	restored.sort_custom(self, "_by_index")
	for pair in restored:
		objects.move_child(pair[1], int(min(pair[0], objects.get_child_count() - 1)))


func _by_index(a: Array, b: Array) -> bool:
	return a[0] < b[0]


# ==================== MAP <-> SCREEN ====================

# From the map to the overlay.
func _view() -> Transform2D:
	var viewport = Global.World.get_viewport()
	var container = viewport.get_parent()
	var shrink = 1.0
	var origin = Vector2()
	if container is ViewportContainer:
		shrink = float(container.stretch_shrink) if container.stretch else 1.0
		origin = container.get_global_rect().position
	var to_screen = Transform2D(0, origin) * Transform2D.IDENTITY.scaled(Vector2(shrink, shrink)) * viewport.canvas_transform
	return _overlay.get_global_transform().affine_inverse() * to_screen


# Size on the map of one pixel of the screen.
func _pixel() -> float:
	return 1.0 / _view().get_scale().x


func _snapped(point: Vector2) -> Vector2:
	return Global.WorldUI.GetSnappedPosition(point) if Global.Editor.IsSnapping else point


# ==================== MOUSE AND KEYS ====================

# True when the event is used here and must not reach the map.
func overlay_input(event) -> bool:
	if event is InputEventMouseButton and event.button_index == BUTTON_LEFT:
		if event.pressed:
			# The ruler and the guides of Dungeondraft come first.
			_press_taken = not (Global.Editor.get("isMeasuring") or Global.Editor.get("isSettingGuide"))
			if _press_taken:
				var focus = _overlay.get_focus_owner()
				if focus != null:
					focus.release_focus()
				_begin_drag(_view().affine_inverse() * event.position)
			return _press_taken
		var taken = _press_taken
		_press_taken = false
		_end_drag()
		return taken
	if event is InputEventMouseMotion:
		var point = _view().affine_inverse() * event.position
		if _drag != "":
			_continue_drag(point, event.shift)
			return true
		_overlay.mouse_default_cursor_shape = _cursor_for(_hit(point) if _pending else "")
	return false


func overlay_key(event) -> bool:
	if not _pending or not event.pressed or event.echo:
		return false
	var focus = _overlay.get_focus_owner()
	if focus is LineEdit or focus is TextEdit:
		return false
	if event.scancode in [KEY_ENTER, KEY_KP_ENTER]:
		if _drag == "":
			place()
		return true
	if event.scancode == KEY_ESCAPE:
		# Dungeondraft closes the current tool with Escape, and reads the key by itself: this one is used here.
		Input.action_release("ui_cancel")
		cancel()
		return true
	return false


func _corners() -> Array:
	var h = Geometry.effective_half(_params["shape"], _half)
	if _params["shape"] == "Line":
		return [Vector2(-h.x, 0), Vector2(h.x, 0)]
	return [Vector2(-h.x, -h.y), Vector2(h.x, -h.y), h, Vector2(-h.x, h.y)]


func _to_map(local: Vector2) -> Vector2:
	return _center + local.rotated(_rotation)


func _rotate_handle() -> Vector2:
	return Vector2(0, -Geometry.effective_half(_params["shape"], _half).y - ROTATE_PX * _pixel())


# What is under a point of the map. Also remembers the corner.
func _hit(point: Vector2) -> String:
	var local = (point - _center).rotated(-_rotation)
	var reach = GRAB_PX * _pixel()
	var is_line = _params["shape"] == "Line"
	if not is_line and local.distance_to(_rotate_handle()) <= reach:
		return "rotate"
	for corner in _corners():
		if local.distance_to(corner) <= reach:
			_drag_corner = corner
			return "end" if is_line else "resize"
	var h = Geometry.effective_half(_params["shape"], _half)
	if abs(local.x) <= h.x and abs(local.y) <= max(h.y, reach):
		return "move"
	return ""


func _cursor_for(hit: String) -> int:
	match hit:
		"move":
			return Control.CURSOR_MOVE
		"rotate", "resize", "end":
			return Control.CURSOR_POINTING_HAND
	return Control.CURSOR_ARROW


func _begin_drag(point: Vector2) -> void:
	if not _pending:
		_drag = "draw"
		_anchor = _snapped(point)
		_center = _anchor
		_half = Vector2()
		_rotation = 0.0
		return
	# Outside of the shape: nothing, so that a stray click never loses it.
	_drag = _hit(point)
	_drag_center = _center
	_drag_start = _snapped(point)
	_anchor = _to_map(-_drag_corner)


func _continue_drag(point: Vector2, shift: bool) -> void:
	var target = _snapped(point)
	match _drag:
		"draw":
			if _params["shape"] == "Line":
				_set_line(_anchor, target)
			else:
				_set_box(target, Vector2(1, 1))
			if not _pending and _half != Vector2():
				_pending = true
				_poll = 0
				_refresh_panel()
		"move":
			_center = _drag_center + target - _drag_start
		"resize":
			_set_box(target, _drag_corner)
		"end":
			if _drag_corner.x > 0:
				_set_line(_anchor, target)
			else:
				_set_line(target, _anchor)
		"rotate":
			_rotation = wrapf((point - _center).angle() + PI / 2, -PI, PI)
			if shift:
				_rotation = stepify(_rotation, PI / 12)
	_dirty = true


func _set_line(from: Vector2, to: Vector2) -> void:
	if from.distance_to(to) < MIN_HALF:
		return
	_center = (from + to) / 2
	_rotation = (to - from).angle()
	_half = Vector2(1, 1) * from.distance_to(to) / 2


# A box from the corner that stays in place to the mouse. `side` tells where the mouse is when it is
# exactly above or beside the fixed corner.
func _set_box(target: Vector2, side: Vector2) -> void:
	var size = (target - _anchor).rotated(-_rotation)
	if size.length() < 0.001:
		return
	var direction = Vector2(sign(size.x) if abs(size.x) > 0.001 else sign(side.x), sign(size.y) if abs(size.y) > 0.001 else sign(side.y))
	_half = size.abs() / 2
	if _params["shape"] in Geometry.REGULAR:
		_half = Vector2(1, 1) * max(_half.x, _half.y)
	_half = Vector2(max(_half.x, MIN_HALF), max(_half.y, MIN_HALF))
	_center = _anchor + (_half * direction).rotated(_rotation)


func _end_drag() -> void:
	var was = _drag
	_drag = ""
	# A simple click is not a shape.
	if was == "draw" and _pending and max(_half.x, _half.y) * 2 < MIN_SHAPE_PX * _pixel():
		cancel()


# ==================== DRAWING ====================

func overlay_draw(canvas: Control) -> void:
	if not _pending:
		return
	var view = _view() * Transform2D(_rotation, _center)
	var outline = view.xform(Geometry.outline(_params["shape"], _half, _params))
	if outline.size() > 1:
		canvas.draw_polyline(outline, EDGE_COLOR, 3.0, true)
		canvas.draw_polyline(outline, LINE_COLOR, 1.5, true)
	var corners = _corners()
	if corners.size() == 4:
		var box = PoolVector2Array(corners + [corners[0]])
		canvas.draw_polyline(view.xform(box), Color(LINE_COLOR.r, LINE_COLOR.g, LINE_COLOR.b, 0.4), 1.0)
		var top = view * ((corners[0] + corners[1]) / 2)
		var knob = view * _rotate_handle()
		canvas.draw_line(top, knob, LINE_COLOR, 1.0)
		canvas.draw_circle(knob, HANDLE_PX + 1, EDGE_COLOR)
		canvas.draw_circle(knob, HANDLE_PX, Color.white)
	for corner in corners:
		var spot = view * corner
		var square = Rect2(spot - Vector2(HANDLE_PX, HANDLE_PX), Vector2(HANDLE_PX, HANDLE_PX) * 2)
		canvas.draw_rect(square.grow(1), EDGE_COLOR)
		canvas.draw_rect(square, Color.white)
