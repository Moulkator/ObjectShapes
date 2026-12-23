extends Reference
# One undo step for one placed shape. Dungeondraft calls undo() and redo().

var main = null
var level_id := 0
var entries := []  # {"id", "data", "under", "child_index"}


func undo() -> void:
	main.undo_placement(self)


func redo() -> void:
	main.redo_placement(self)
