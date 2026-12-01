extends RefCounted

const Plans = preload("res://game/systems/world/building_plan.gd")
const ROOT = "res://game/assets/project/world/"
const HOSPITAL = ["hospital_teal", "hospital_beige", "hospital_blue", "hospital_blue"]
const HOMES = ["parquet", "linoleum", "ceramic", "concrete"]
const COLD := Color("9aa9b5")
const DIM := Color("788895")
const WARM := Color("fff2d4")
static var textures := {}

static func texture(id: String) -> Texture2D:
	if not textures.has(id):
		textures[id] = load(ROOT + id + ".png")
	return textures[id]

static func tile(canvas: CanvasItem, id: String, rect: Rect2, tint: Color = Color.WHITE) -> void:
	canvas.draw_texture_rect(texture(id), rect, true, tint)

static func stamp(canvas: CanvasItem, id: String, rect: Rect2, tint: Color = Color.WHITE) -> void:
	canvas.draw_texture_rect(texture(id), rect, false, tint)

static func ground(canvas: CanvasItem, kind: String, variant: int, layout: Dictionary) -> void:
	var bounds: Rect2 = layout.get("bounds", Rect2(20, 85, 600, 260))
	if layout.has("floor_plan"):
		plan_ground(canvas, layout.floor_plan)
		draw_atmosphere(canvas, kind, layout)
		return
	if layout.has("roadways"):
		street_ground(canvas, bounds, layout.roadways, layout.aprons, variant)
		draw_atmosphere(canvas, kind, layout)
		return
	match kind:
		"hospital":
			tile(canvas, HOSPITAL[variant], bounds, DIM)
			stamp(canvas, "cracks", Rect2(328, 104 + 24 * variant, 86, 86), COLD)
		"house":
			tile(canvas, HOMES[variant], bounds, DIM)
		"outside":
			tile(canvas, "street_grass", bounds, DIM)
			tile(canvas, "pavement", Rect2(20, 215, 600, 120), COLD)
			tile(canvas, "asphalt_broken" if variant in [1, 2] else "asphalt", Rect2(20, 238, 600, 72), COLD)
			for y in [233, 305]:
				for x in range(20, 620, 60):
					stamp(canvas, "curb", Rect2(x, y - 9, 60, 18), COLD)
			if variant == 0:
				stamp(canvas, "crosswalk", Rect2(398, 239, 63, 69), COLD)
			elif variant == 3:
				for x in range(44, 576, 64):
					stamp(canvas, "road_dash", Rect2(x, 251, 52, 42), COLD)
			elif variant == 2:
				stamp(canvas, "weeds", Rect2(403, 159, 74, 74), COLD)
			stamp(canvas, "puddle", Rect2(167 + 38 * variant, 166, 56, 56), COLD)
		"shelter":
			tile(canvas, "grass", bounds, WARM)
			# Walkable texture paths only: no new colliders or false interaction zones.
			tile(canvas, "path", Rect2(20, 142, 600, 36), WARM)
			tile(canvas, "path", Rect2(103, 175, 36, 106), WARM)
			tile(canvas, "flowers", Rect2(448, 211, 157, 116), WARM)
		_:
			tile(canvas, "asphalt_broken", bounds, COLD)
			tile(canvas, "pavement", Rect2(117, 149, 411, 80), COLD)

	if layout.has("rooms"):
		room_ground(canvas, kind, layout.rooms, variant)
	draw_atmosphere(canvas, kind, layout)

# A5 selective port of #154: paint-only marks on existing ground geometry.
# Stable per-zone local RNG, no shared random state, scene nodes, physics or save writes.
static func atmosphere_marks(kind: String, layout: Dictionary) -> Array[Dictionary]:
	var marks: Array[Dictionary] = []
	if layout.has("floor_plan"):
		var plan: Dictionary = layout.floor_plan
		for room in plan.rooms.values():
			var rect: Rect2 = room.rect
			_append_atmosphere_marks(marks, rect, 4, 12.0,
				"hospital" if plan.kind == "hospital" else "house",
				str(layout.get("segment", "")) + ":" + str(room.id))
	elif layout.has("roadways"):
		for road in layout.roadways:
			_append_atmosphere_marks(marks, road, 12, 24.0, "road", str(layout.get("segment", "")))
	elif kind == "shelter":
		# The existing decorative flower bed, never the construction or farm grid.
		var bounds: Rect2 = layout.get("bounds", Rect2(20, 85, 600, 260))
		var flowers := Rect2(448, 211, 157, 116).intersection(bounds)
		_append_atmosphere_marks(marks, flowers, 28, 6.0, "flower", str(layout.get("segment", "")))
	return marks


static func _append_atmosphere_marks(marks: Array[Dictionary], area: Rect2, count: int, inset: float, style: String, identity: String) -> void:
	if area.size.x <= 2.0 * inset + 2.0 or area.size.y <= 2.0 * inset + 2.0:
		return
	var inside := area.grow(-inset)
	var rng := RandomNumberGenerator.new()
	rng.seed = int(abs((identity + ":" + str(area) + ":" + style).hash())) + 1
	for index in range(count):
		var point := Vector2(rng.randf_range(inside.position.x, inside.end.x),
			rng.randf_range(inside.position.y, inside.end.y))
		var offset := Vector2(rng.randf_range(5.0, 17.0), rng.randf_range(-3.0, 3.0))
		var endpoint := (point + offset).clamp(inside.position, inside.end)
		var mark_style := "puddle" if style == "road" and index % 3 == 0 else style
		marks.append({"area": area, "point": point, "end": endpoint, "style": mark_style})


static func draw_atmosphere(canvas: CanvasItem, kind: String, layout: Dictionary) -> void:
	for mark in atmosphere_marks(kind, layout):
		var point: Vector2 = mark.point
		match str(mark.style):
			"puddle":
				canvas.draw_circle(point, 6.0, Color(0.10, 0.18, 0.21, 0.39))
				canvas.draw_line(point + Vector2(-4, 1), point + Vector2(4, 1), Color(0.53, 0.65, 0.69, 0.23), 1.0)
			"flower":
				canvas.draw_line(point + Vector2(0, 1), point + Vector2(0, 3), Color(0.26, 0.40, 0.23, 0.43), 1.0)
				canvas.draw_circle(point, 1.2, Color(0.96, 0.85, 0.52, 0.57))
			_:
				var tint := Color(0.24, 0.18, 0.12, 0.28) if mark.style == "house" else Color(0.11, 0.18, 0.21, 0.32)
				canvas.draw_line(point, mark.end, tint, 1.0)


static func plan_ground(canvas: CanvasItem, plan: Dictionary) -> void:
	for room in plan.rooms.values():
		var surface := "parquet"
		if plan.kind == "hospital":
			surface = "hospital_blue" if room.kind in ["surgery", "lab", "prep"] else "hospital_teal"
		elif room.kind in ["lobby", "corridor", "storage"]:
			surface = "concrete"
		elif room.kind in ["living", "studio"]:
			surface = "linoleum"
		if room.kind == "bath":
			surface = "ceramic"
		tile(canvas, surface, room.rect, DIM)

static func plan_details(canvas: CanvasItem, plan: Dictionary) -> void:
	for item in plan.furniture:
		for layer in furniture_layers(str(item.kind), item.rect, plan.kind == "hospital"):
			canvas.draw_rect(layer.rect, layer.color)
	for door in plan.doors:
		var point: Vector2 = door.position
		var size := Vector2(door.width, 10) if door.horizontal else Vector2(10, door.width)
		canvas.draw_rect(Rect2(point - size * 0.5, size), Color("686159"))
		if door.from == "corridor" and plan.rooms[door.to].kind == "foyer":
			var unit: Dictionary = plan.units[plan.rooms[door.to].unit]
			canvas.draw_string(ThemeDB.fallback_font, point + Vector2(-17, 4), "Кв. %d" % unit.number, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Color("eee0bb"))
	for room in plan.rooms.values():
		if room.kind == "foyer":
			continue
		var rect: Rect2 = room.rect
		var label: String = Plans.LABELS[room.kind]
		canvas.draw_string(ThemeDB.fallback_font, rect.position + Vector2(9, 15), label, HORIZONTAL_ALIGNMENT_LEFT, rect.size.x - 14, 10, Color("d9d7c5"))

# S6: top-down furniture paint layers; normalized geometry prevents
# decorative pixels from escaping the existing physical footprint.
static func furniture_layers(kind: String, rect: Rect2, medical: bool) -> Array[Dictionary]:
	var layers: Array[Dictionary] = []
	if not rect.position.is_finite() or not rect.size.is_finite() or not rect.end.is_finite() or rect.size.x <= 0.0 or rect.size.y <= 0.0:
		return layers
	_prop_layer(layers, rect, Rect2(0, 0, 1, 1), Color("151d21"))
	if rect.size.x < 4.0 or rect.size.y < 4.0:
		return layers
	var body := Color("56636b") if medical else Color("765a43")
	var highlight := Color("a4afb0") if medical else Color("aa8359")
	_prop_layer(layers, rect, Rect2(0.08, 0.08, 0.84, 0.84), body)
	_prop_layer(layers, rect, Rect2(0.12, 0.12, 0.76, 0.08), highlight)
	match kind:
		"ward", "recovery", "bedroom":
			_prop_layer(layers, rect, Rect2(0.18, 0.22, 0.64, 0.65), Color("9caaa8") if medical else Color("ad9380"))
			_prop_layer(layers, rect, Rect2(0.25, 0.26, 0.50, 0.18), Color("e4dfce"))
			_prop_layer(layers, rect, Rect2(0.22, 0.48, 0.56, 0.34), Color("657e84") if medical else Color("805b58"))
			_prop_layer(layers, rect, Rect2(0.22, 0.48, 0.56, 0.06), Color("91a5a2") if medical else Color("b18c7d"))
		"bath":
			_prop_layer(layers, rect, Rect2(0.18, 0.22, 0.64, 0.60), Color("c2d0ca"))
			_prop_layer(layers, rect, Rect2(0.26, 0.32, 0.48, 0.40), Color("364e56"))
			_prop_layer(layers, rect, Rect2(0.69, 0.24, 0.10, 0.13), Color("e5e1d1"))
		"storage":
			for index in range(3):
				var x := 0.18 + float(index) * 0.22
				_prop_layer(layers, rect, Rect2(x, 0.28, 0.15, 0.40), Color("8c7b67") if medical else Color("ad8250"))
				_prop_layer(layers, rect, Rect2(x + 0.02, 0.34, 0.06, 0.13), Color("b5c8bb") if medical else Color("ddbc83"))
			_prop_layer(layers, rect, Rect2(0.12, 0.76, 0.76, 0.08), highlight)
		"reception", "office":
			_prop_layer(layers, rect, Rect2(0.20, 0.25, 0.40, 0.42), Color("172a30"))
			_prop_layer(layers, rect, Rect2(0.25, 0.30, 0.30, 0.25), Color("5a9b9d"))
			_prop_layer(layers, rect, Rect2(0.65, 0.38, 0.16, 0.35), Color("dfdbbc"))
		"lab", "surgery", "triage", "prep":
			_prop_layer(layers, rect, Rect2(0.18, 0.26, 0.64, 0.50), Color("859c9d"))
			_prop_layer(layers, rect, Rect2(0.25, 0.33, 0.30, 0.30), Color("c3d8d2"))
			_prop_layer(layers, rect, Rect2(0.64, 0.32, 0.13, 0.30), Color("4c8994"))
		"living", "studio":
			_prop_layer(layers, rect, Rect2(0.18, 0.25, 0.64, 0.55), Color("98725f"))
			_prop_layer(layers, rect, Rect2(0.22, 0.30, 0.56, 0.18), Color("ad8c71"))
			_prop_layer(layers, rect, Rect2(0.22, 0.62, 0.56, 0.11), Color("58423d"))
		_:
			_prop_layer(layers, rect, Rect2(0.18, 0.25, 0.64, 0.55), Color("829498") if medical else Color("ba9069"))
	return layers


static func _prop_layer(layers: Array[Dictionary], footprint: Rect2, relative: Rect2, tint: Color) -> void:
	var shape := Rect2(footprint.position + relative.position * footprint.size, relative.size * footprint.size).intersection(footprint)
	if shape.has_area():
		layers.append({"rect": shape, "color": tint})


static func room_ground(canvas: CanvasItem, kind: String, rooms: Array, variant: int) -> void:
	var materials: Array = []
	var tint := DIM
	match kind:
		"hospital":
			materials = [HOSPITAL[variant], "hospital_teal", "hospital_beige"]
		"house":
			materials = [HOMES[variant], "parquet", "ceramic"]
		"shelter":
			materials = ["wood", "path"]
			tint = WARM
		_:
			materials = ["pavement", "asphalt"]
	for index in range(rooms.size()):
		tile(canvas, materials[index], rooms[index], tint)

static func street_ground(canvas: CanvasItem, bounds: Rect2, roads: Array, aprons: Array, variant: int) -> void:
	tile(canvas, "street_grass", bounds, DIM)
	for rect in aprons:
		tile(canvas, "pavement", rect, COLD)
	for rect in roads:
		tile(canvas, "pavement", rect.grow(15).intersection(bounds), COLD)
	for rect in roads:
		tile(canvas, "asphalt_broken" if variant in [1, 2] else "asphalt", rect, COLD)
	for x in [576, 825, 1480, 1765]:
		stamp(canvas, "crosswalk", Rect2(x, 230, 44, 84), COLD)
	for x in [249, 967, 1888, 2248]:
		stamp(canvas, "road_dash", Rect2(x, 245, 72, 50), COLD)
	stamp(canvas, "weeds", Rect2(995, 600, 92, 92), COLD)
	stamp(canvas, "puddle", Rect2(1750 + 38 * variant, 455, 66, 66), COLD)

static func obstacle(canvas: CanvasItem, kind: String, rect: Rect2) -> void:
	var surface := "concrete"
	if kind == "hospital":
		surface = "hospital_wall"
	elif kind == "house":
		surface = "wallpaper"
	canvas.draw_rect(rect, Color("141a1d"))
	if rect.size.x > 4 and rect.size.y > 4:
		tile(canvas, surface, rect.grow(-2), DIM)
	canvas.draw_line(rect.position, Vector2(rect.end.x, rect.position.y), Color("98a2a1"), 1)


static func facade(canvas: CanvasItem, rect: Rect2, kind: String) -> void:
	var front := Rect2(rect.position.x, rect.end.y - 22, rect.size.x, 22)
	tile(canvas, "hospital_wall" if kind == "hospital" else "concrete", front, COLD)
	canvas.draw_line(front.position, Vector2(front.end.x, front.position.y), Color("999487"), 2)
	var center := Vector2(rect.get_center().x, rect.end.y - 34)
	for offset in [-58, 58]:
		var window := Rect2(center + Vector2(offset - 11, 20), Vector2(22, 10))
		canvas.draw_rect(window, Color("1f2d32"))
		canvas.draw_rect(window, Color("718080"), false)
		canvas.draw_line(window.get_center() - Vector2(0, 4), window.get_center() + Vector2(0, 4), Color("586966"))
	if kind == "hospital":
		canvas.draw_rect(Rect2(center - Vector2(12, 10), Vector2(24, 20)), Color("525d61"))
		canvas.draw_rect(Rect2(center - Vector2(7, 2), Vector2(14, 4)), Color("e0c5b3"))
		canvas.draw_rect(Rect2(center - Vector2(2, 7), Vector2(4, 14)), Color("e0c5b3"))

static func exit_fixture(canvas: CanvasItem, portal: Dictionary, floor: Rect2, scene_kind: String, active: bool) -> void:
	var position: Vector2 = portal.position
	var inward: Vector2 = portal.get("inward", Vector2.UP)
	var form: String = portal.get("form", "door")
	var warm := scene_kind == "shelter"
	var edge := Color("ac8a5d") if warm else Color("829497")
	match form:
		"road":
			# Continue the same asphalt to the edge and mark the route with a roadside sign.
			var sign := Rect2(position + Vector2(18 if inward.x > 0 else -106, -35), Vector2(88, 17))
			canvas.draw_rect(sign, Color("35494b"))
			canvas.draw_rect(sign, edge, false)
			canvas.draw_string(ThemeDB.fallback_font, sign.position + Vector2(5, 12), portal.label, HORIZONTAL_ALIGNMENT_LEFT, 78, 10, Color("e4e6cf"))
		"gate":
			for y in [-32, 18]:
				canvas.draw_rect(Rect2(position + Vector2(-10, y), Vector2(20, 14)), Color("3e4546"))
				canvas.draw_line(position + Vector2(-10, y), position + Vector2(10, y), edge, 2)
		"stairs_up", "stairs_down":
			tile(canvas, "concrete", Rect2(position - Vector2(27, 24), Vector2(54, 48)), DIM)
			stamp(canvas, "stairs", Rect2(position - Vector2(21, 21), Vector2(42, 42)), COLD)
			var sign := "↑" if form == "stairs_up" else "↓"
			canvas.draw_string(ThemeDB.fallback_font, position + Vector2(25, -4), sign, HORIZONTAL_ALIGNMENT_LEFT, -1, 16, Color("eee5c6"))
		_:
			var door: Vector2 = portal.get("threshold", position - inward * 17)
			var rect := Rect2(door - Vector2(18, 13), Vector2(36, 26))
			canvas.draw_rect(rect.grow(3), Color("292626"))
			canvas.draw_rect(rect, edge)
			canvas.draw_rect(rect.grow(-3), Color("3f352c") if warm else Color("293638"))
			canvas.draw_rect(Rect2(door + Vector2(9, 0), Vector2(4, 3)), Color("ceb173"))
			stamp(canvas, "threshold", Rect2(position - Vector2(25, 12), Vector2(50, 24)), WARM if warm else COLD)
	if active:
		var text: String = "[E] " + portal.label
		var font := ThemeDB.fallback_font
		var width := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, 12).x
		var x := clampf(position.x - width / 2, floor.position.x + 6, floor.end.x - width - 6)
		var label := Vector2(x, position.y - 30)
		canvas.draw_rect(Rect2(label + Vector2(-4, -12), Vector2(width + 8, 17)), Color("202828"))
		canvas.draw_string(font, label, text, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, Color("f7e8bb"))


# R1 shelter: all three helpers render EXISTING, live functional zones.
# They create no gameplay objects or colliders; World owns E/reachability.
# Source art: original project world textures + vector primitives (no imports).
static func shelter_rest(canvas: CanvasItem) -> void:
	# Top-down tent roof centred on the existing rest interaction (400, 180).
	var roof := Rect2(364, 141, 72, 68)
	canvas.draw_rect(roof.grow(3), Color("695a3c"))
	canvas.draw_rect(roof, Color("c9af80"))
	canvas.draw_rect(roof.grow(-4), Color("aa916b"))
	canvas.draw_line(Vector2(400, 145), Vector2(400, 204), Color("7a6040"), 2)
	for x in [371, 428]:
		canvas.draw_rect(Rect2(x, 151, 2, 46), Color("e0c895"))
	canvas.draw_rect(Rect2(389, 193, 22, 13), Color("473b2d"))
	canvas.draw_rect(Rect2(393, 195, 14, 9), Color("9d7951"))
	canvas.draw_string(ThemeDB.fallback_font, Vector2(371, 227), "Отдых [E]", HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color("fff0cc"))


static func shelter_farm(canvas: CanvasItem, plots: Array) -> void:
	# Plots and status positions are exactly those used by the running farm UI.
	# The state is read-only; empty, growing, ripe and spoiled are not confused.
	for i in range(plots.size()):
		var origin := Vector2(170 + i * 65, 175)
		var bed := Rect2(origin, Vector2(55, 50))
		tile(canvas, "soil", bed, WARM)
		canvas.draw_rect(bed, Color("93724a"), false, 2.0)
		for y in [187, 200, 213]:
			canvas.draw_line(Vector2(origin.x + 5, y), Vector2(origin.x + 50, y), Color("5d4632"), 1)
		var status: String = str(plots[i].get("status", "empty"))
		if status in ["growing", "ripe", "spoiled"]:
			var leaf := Color("7b9e4f")
			if status == "ripe":
				leaf = Color("c9c46a")
			elif status == "spoiled":
				leaf = Color("8b7351")
			for dx in [12, 28, 44]:
				canvas.draw_rect(Rect2(origin + Vector2(dx - 1, 17), Vector2(3, 17)), Color("536a3b"))
				canvas.draw_rect(Rect2(origin + Vector2(dx - 6, 14), Vector2(8, 5)), leaf)
				canvas.draw_rect(Rect2(origin + Vector2(dx + 1, 18), Vector2(7, 5)), leaf)
				if status == "ripe":
					canvas.draw_rect(Rect2(origin + Vector2(dx - 1, 28), Vector2(5, 5)), Color("d9aa52"))
	canvas.draw_string(ThemeDB.fallback_font, Vector2(181, 230), "Грядки [E]", HORIZONTAL_ALIGNMENT_LEFT, -1, 12, Color("f5e9c7"))


static func shelter_structure(canvas: CanvasItem, kind: String, rect: Rect2) -> void:
	# The corresponding StaticBody2D is still Construction.cell_rect(cell).
	# Never draw a structure outside its real 24x22 physical footprint.
	match kind:
		"bench":
			canvas.draw_rect(rect, Color("5d4633"))
			canvas.draw_rect(rect.grow(-2), Color("a7774c"))
			for y in [6, 12, 18]:
				canvas.draw_line(rect.position + Vector2(3, y), rect.position + Vector2(21, y), Color("d4a06e"), 1)
		"lamp":
			canvas.draw_circle(rect.get_center(), 22, Color(1.0, 0.78, 0.38, 0.14))
			canvas.draw_rect(rect.grow(-4), Color("4c4438"))
			canvas.draw_rect(rect.grow(-8), Color("ffe2a1"))
		"cabinet":
			canvas.draw_rect(rect, Color("5f4331"))
			canvas.draw_rect(rect.grow(-2), Color("9f744b"))
			canvas.draw_line(rect.get_center() + Vector2(0, -8), rect.get_center() + Vector2(0, 8), Color("4d382b"), 2)
			canvas.draw_rect(Rect2(rect.get_center() + Vector2(2, -1), Vector2(2, 3)), Color("e8d19c"))
		"bed":
			canvas.draw_rect(rect, Color("6b503a"))
			canvas.draw_rect(rect.grow(-2), Color("d3bb91"))
			canvas.draw_rect(Rect2(rect.position + Vector2(4, 4), Vector2(7, 14)), Color("f0e2c1"))
			canvas.draw_line(rect.position + Vector2(14, 4), rect.position + Vector2(14, 18), Color("af9977"), 1)
