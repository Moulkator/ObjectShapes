extends Reference
# Pure geometry: outlines of the shapes, and points spread evenly along them.
# Everything here is in the shape's own space: centre at (0, 0), not rotated.

const NAMES := ["Circle", "Ellipse", "Square", "Rectangle", "Polygon", "Star", "Line", "Arc", "Spiral"]
# Shapes that always keep the same width and height.
const REGULAR := ["Circle", "Square", "Polygon", "Star", "Arc", "Spiral"]
const OPEN := ["Line", "Arc", "Spiral"]
const CURVE_STEPS := 128
# The spiral starts a little away from the centre, or the first objects pile up there.
const SPIRAL_START := 0.1


static func is_open(shape: String) -> bool:
	return shape in OPEN


# Half width and half height really used, from the ones the user dragged.
static func effective_half(shape: String, half: Vector2) -> Vector2:
	if shape == "Line":
		return Vector2(half.x, 0)
	if shape in REGULAR:
		var side = max(half.x, half.y)
		return Vector2(side, side)
	return half


# Points of the outline. A closed outline ends on its first point.
static func outline(shape: String, half: Vector2, params: Dictionary) -> PoolVector2Array:
	var h = effective_half(shape, half)
	var points := PoolVector2Array()
	match shape:
		"Circle", "Ellipse":
			for i in range(CURVE_STEPS + 1):
				points.append(_on_ellipse(h, -PI / 2 + TAU * i / CURVE_STEPS))
		"Square", "Rectangle":
			points = PoolVector2Array([Vector2(-h.x, -h.y), Vector2(h.x, -h.y), h, Vector2(-h.x, h.y), Vector2(-h.x, -h.y)])
		"Polygon":
			var sides = int(params["sides"])
			for i in range(sides + 1):
				points.append(_on_ellipse(h, -PI / 2 + TAU * i / sides))
		"Star":
			var tips = int(params["points"])
			var inner = float(params["inner"]) / 100.0
			for i in range(tips * 2 + 1):
				points.append(_on_ellipse(h, -PI / 2 + PI * i / tips) * (inner if i % 2 == 1 else 1.0))
		"Line":
			points = PoolVector2Array([Vector2(-h.x, 0), Vector2(h.x, 0)])
		"Arc":
			var angle = deg2rad(float(params["arc"]))
			for i in range(CURVE_STEPS + 1):
				points.append(_on_ellipse(h, -PI / 2 - angle / 2 + angle * i / CURVE_STEPS))
		"Spiral":
			var turns = float(params["turns"])
			var steps = int(ceil(turns * 64))
			for i in range(steps + 1):
				var t = float(i) / steps
				points.append(_on_ellipse(h, -PI / 2 + TAU * turns * t) * lerp(SPIRAL_START, 1.0, t))
	return points


static func _on_ellipse(half: Vector2, angle: float) -> Vector2:
	return Vector2(cos(angle) * half.x, sin(angle) * half.y)


static func length_of(points: PoolVector2Array) -> float:
	var total := 0.0
	for i in range(points.size() - 1):
		total += points[i].distance_to(points[i + 1])
	return total


# Places of `count` objects. `rolls` holds one Dictionary of random numbers per object:
# "spacing" and "distance" from -1 to 1. The two randomness amounts go from 0 to 1.
# Returns an Array of {"position", "outward", "along"}: "outward" points away from the centre, "along" is
# the direction of the outline there (clockwise). On a corner, it is the one of the side that ends there.
static func spread(shape: String, half: Vector2, params: Dictionary, count: int,
		spacing_random: float, distance_random: float, rolls: Array) -> Array:
	var points = outline(shape, half, params)
	var total = length_of(points)
	var result := []
	if total <= 0.0 or count < 1:
		return result
	var open = is_open(shape)
	var step = total / (max(count - 1, 1) if open else count)
	var h = effective_half(shape, half)
	var drift = distance_random * 0.5 * (h.x if shape == "Line" else (h.x + h.y) * 0.5)
	# Distances along the outline.
	var stops := []
	for i in range(count):
		var at = step * i + rolls[i]["spacing"] * spacing_random * 0.5 * step
		if open:
			# An object pushed past an end comes back by the same distance.
			at = abs(at) if count > 1 else total * 0.5
			if at > total:
				at = 2.0 * total - at
			at = clamp(at, 0.0, total)
		else:
			at = fposmod(at, total)
		stops.append(at)
	for i in range(count):
		var place = _at_distance(points, stops[i])
		var pos: Vector2 = place[0]
		var normal: Vector2 = place[1]
		var along = Vector2(-normal.y, normal.x)
		var outward: Vector2
		if shape == "Line":
			outward = normal
		else:
			if normal.dot(pos) < 0:
				normal = -normal
			outward = pos.normalized() if pos.length() > 0.001 else normal
		result.append({"position": pos + normal * drift * rolls[i]["distance"], "outward": outward, "along": along})
	return result


# [point, unit normal] at a distance along the outline.
static func _at_distance(points: PoolVector2Array, distance: float) -> Array:
	var left = distance
	var last = points.size() - 2
	for i in range(last + 1):
		var a = points[i]
		var b = points[i + 1]
		var size = a.distance_to(b)
		if size > 0.0 and (left <= size + 0.01 or i == last):
			var along = (b - a) / size
			return [a + along * min(left, size), Vector2(along.y, -along.x)]
		left -= size
	return [points[last + 1], Vector2.UP]
