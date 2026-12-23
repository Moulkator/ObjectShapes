extends Control
# Transparent layer over the map view, only visible while Shape Mode is used.
# It is a child of the map view, under every panel and popup: Godot itself decides whether
# the mouse is over the map or over the interface. What it does not use goes on to the map.

var main = null


func _process(_delta) -> void:
	if main != null:
		main.overlay_process()


func _gui_input(event) -> void:
	if main != null and main.overlay_input(event):
		accept_event()


func _unhandled_key_input(event) -> void:
	if main != null and is_visible_in_tree() and main.overlay_key(event):
		get_tree().set_input_as_handled()


func _draw() -> void:
	if main != null:
		main.overlay_draw(self)
