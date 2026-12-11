extends Control
## The board view: draws copper, silkscreen and the board outline, and handles
## select / move / rotate / place / route / via editing with grid snapping.

const Footprints = preload("res://scripts/pcb/pcb_footprints.gd")
const PcbFont = preload("res://scripts/pcb/pcb_font.gd")
const Doc = preload("res://scripts/pcb/pcb_document.gd")

signal about_to_change
signal changed
signal selection_changed
signal status(text: String)

const COL_BG := Color("101418")
const COL_BOARD := Color("1d3b2a")
const COL_EDGE := Color("e8d44d")
const COL_GRID := Color(1, 1, 1, 0.10)
const COL_F := Color("c83434")
const COL_B := Color("4d6bd8")
const COL_PAD_THT := Color("c9a227")
const COL_SILK := Color("f2f0e6")
const COL_RATS := Color(1, 1, 1, 0.55)
const COL_SEL := Color("38e1ff")
const COL_DRC := Color("ff3b3b")

var doc
var tool := "select"           # select | place | connect | trace | via
var place_fp := "R_0805_2012Metric"
var place_rot := 0
var layer := "F"
var trace_width := 0.25
var via_size := 0.8
var via_drill := 0.4
var grid := 0.5
var zoom := 12.0               # pixels per mm
var pan := Vector2(60, 60)     # screen position of board origin
var selection := {}            # {type: comp|trace|via, index}
var drc_markers: Array = []
var show_ratsnest := true

var _route: Array[Vector2] = []
var _connect_from := {}        # {ref, pad, at} while the Connect tool is mid-wire
var _hover := Vector2.ZERO
var _drag_offset := Vector2.ZERO
var _dragging := false
var _drag_started := false
var _panning := false
var _pan_moved := false
var _cache_conn := {}

func _ready() -> void:
	focus_mode = Control.FOCUS_ALL
	mouse_filter = Control.MOUSE_FILTER_STOP
	clip_contents = true

# ----------------------------------------------------------- coordinates --

func to_screen(mm: Vector2) -> Vector2:
	return pan + mm * zoom

func to_board(px: Vector2) -> Vector2:
	return (px - pan) / zoom

func snap(mm: Vector2) -> Vector2:
	return Vector2(snappedf(mm.x, grid), snappedf(mm.y, grid))

func fit_board() -> void:
	if doc == null or size.x < 10:
		return
	var margin := 40.0
	zoom = minf((size.x - margin * 2) / doc.board_size.x, (size.y - margin * 2) / doc.board_size.y)
	pan = (size - doc.board_size * zoom) * 0.5
	queue_redraw()

## Screen pixels (in this control's units) per millimetre of real board, from
## the display's DPI and the window's content scaling.
func real_pixels_per_mm() -> float:
	var dpi := float(DisplayServer.screen_get_dpi())
	if dpi <= 0.0:
		dpi = 96.0
	var content := 1.0
	if is_inside_tree() and DisplayServer.get_name() != "headless":
		content = clampf(get_viewport().get_final_transform().get_scale().x, 0.25, 4.0)
	return dpi / 25.4 / content

## True 1:1 view: the board appears at its physical size on the screen.
func actual_size() -> void:
	if doc == null:
		return
	zoom = real_pixels_per_mm()
	pan = (size - doc.board_size * zoom) * 0.5
	queue_redraw()

const ZOOM_MIN := 1.5
const ZOOM_MAX := 400.0

## Zooms by `factor` keeping the board point under `around` (screen position,
## default the view centre) fixed.
func zoom_by(factor: float, around := Vector2(-1, -1)) -> void:
	if around.x < 0.0:
		around = size * 0.5
	var mm := to_board(around)
	zoom = clampf(zoom * factor, ZOOM_MIN, ZOOM_MAX)
	pan = around - mm * zoom
	queue_redraw()
	status.emit("Zoom %.1fx real size" % (zoom / real_pixels_per_mm()))

func invalidate() -> void:
	_cache_conn = {}
	queue_redraw()

func _conn() -> Dictionary:
	if _cache_conn.is_empty():
		_cache_conn = doc.connectivity()
	return _cache_conn

## Snaps to a pad centre, via or trace end within reach, otherwise the grid.
func snap_connect(mm: Vector2) -> Vector2:
	var reach := maxf(0.6, 8.0 / zoom)
	var best := reach
	var hit := Vector2.INF
	for c in doc.components:
		for pad in doc.component_pads(c):
			var d: float = mm.distance_to(pad["at"])
			if d < best:
				best = d
				hit = pad["at"]
	for v in doc.vias:
		var d: float = mm.distance_to(v["pos"])
		if d < best:
			best = d
			hit = v["pos"]
	for t in doc.traces:
		for p in [t["a"], t["b"]]:
			var d: float = mm.distance_to(p)
			if d < best:
				best = d
				hit = p
	return hit if hit != Vector2.INF else snap(mm)

# ------------------------------------------------------------- selection --

func hit_test(mm: Vector2) -> Dictionary:
	for i in range(doc.vias.size() - 1, -1, -1):
		if mm.distance_to(doc.vias[i]["pos"]) <= float(doc.vias[i]["size"]) * 0.5:
			return {"type": "via", "index": i}
	var best := {}
	var best_area := INF
	for i in range(doc.components.size()):
		var box: Rect2 = doc.courtyard(doc.components[i])
		if box.has_point(mm) and box.get_area() < best_area:
			best_area = box.get_area()
			best = {"type": "comp", "index": i}
	if not best.is_empty():
		return best
	for pass_layer in [layer, "F" if layer == "B" else "B"]:
		for i in range(doc.traces.size() - 1, -1, -1):
			var t: Dictionary = doc.traces[i]
			if t["layer"] == pass_layer and Doc.point_seg_dist(mm, t["a"], t["b"]) <= float(t["width"]) * 0.5 + 0.15:
				return {"type": "trace", "index": i}
	return {}

## The pad under the cursor: {ref, pad, at} or {}.
func pad_at(mm: Vector2) -> Dictionary:
	var probe := {"kind": "capsule", "a": mm, "b": mm, "r": 0.0}
	var reach := maxf(0.25, 4.0 / zoom)
	var best := reach
	var hit := {}
	for c in doc.components:
		for pad in doc.component_pads(c):
			var gap: float = Doc.shape_gap(Doc.pad_shape(pad), probe)
			if gap < best:
				best = gap
				hit = {"ref": c["ref"], "pad": pad["name"], "at": pad["at"]}
	return hit

func _connect_click(mm: Vector2) -> void:
	var hit := pad_at(mm)
	if hit.is_empty():
		_connect_from = {}
		status.emit("Connect: click a pad to start a connection.")
		queue_redraw()
		return
	if _connect_from.is_empty() or (_connect_from["ref"] == hit["ref"] and _connect_from["pad"] == hit["pad"]):
		_connect_from = hit
		status.emit("Connect: now click the pad to join %s.%s to. (Esc or click empty board to stop.)" % [hit["ref"], hit["pad"]])
		queue_redraw()
		return
	about_to_change.emit()
	var net: String = doc.connect_pads(_connect_from["ref"], _connect_from["pad"], hit["ref"], hit["pad"])
	status.emit("Connected %s.%s to %s.%s (net %s). Keep clicking pads to add more to this net, or press Auto-route." % [_connect_from["ref"], _connect_from["pad"], hit["ref"], hit["pad"], net])
	_connect_from = hit
	_emit_changed()

func select(sel: Dictionary) -> void:
	selection = sel
	selection_changed.emit()
	queue_redraw()

func delete_selection() -> void:
	if selection.is_empty():
		return
	about_to_change.emit()
	match String(selection["type"]):
		"comp": doc.components.remove_at(selection["index"])
		"trace": doc.traces.remove_at(selection["index"])
		"via": doc.vias.remove_at(selection["index"])
	selection = {}
	selection_changed.emit()
	_emit_changed()

func rotate_selection() -> void:
	if tool == "place":
		place_rot = (place_rot + 90) % 360
		queue_redraw()
		return
	if not selection.is_empty() and selection["type"] == "comp":
		about_to_change.emit()
		var c: Dictionary = doc.components[selection["index"]]
		c["rot"] = (int(c["rot"]) + 90) % 360
		_emit_changed()

func set_tool(t: String) -> void:
	cancel_route()
	_connect_from = {}
	tool = t
	status.emit(_tool_hint())
	queue_redraw()

func _tool_hint() -> String:
	match tool:
		"connect": return "Connect: click one pad, then another, to wire them together. Keep clicking pads to chain more onto the same net."
		"place": return "Place: click the board to drop %s. R rotates, Esc returns to Select." % Footprints.get_def(place_fp).get("name", place_fp)
		"trace": return "Route: click to start at a pad, click to add corners, click a pad or double-click to finish. V adds a via and switches layer. Shift = free angle."
		"via": return "Via: click to place a via (%.2f mm pad, %.2f mm drill)." % [via_size, via_drill]
	return "Select: click a part to select, drag to move, R rotates, Delete removes. Mouse wheel zooms; right- or middle-drag pans."

func _emit_changed() -> void:
	invalidate()
	changed.emit()

# --------------------------------------------------------------- routing --

func cancel_route() -> void:
	_route.clear()
	queue_redraw()

func _route_target(mm: Vector2, free_angle: bool) -> Vector2:
	var p := snap_connect(mm)
	if free_angle or _route.is_empty() or p != snap(mm):
		return p
	# Constrain to horizontal, vertical or 45 degrees from the last corner.
	var last: Vector2 = _route[-1]
	var d := p - last
	var ang := snappedf(d.angle(), PI / 4.0)
	var dir := Vector2.RIGHT.rotated(ang)
	return snap(last + dir * d.dot(dir)) if absf(dir.x) < 0.01 or absf(dir.y) < 0.01 else last + dir * d.dot(dir)

func _route_click(mm: Vector2, free_angle: bool) -> void:
	var p := _route_target(mm, free_angle)
	if _route.is_empty():
		_route.append(p)
		queue_redraw()
		return
	if p.distance_to(_route[-1]) < 0.001:
		return
	about_to_change.emit()
	doc.add_trace(_route[-1], p, trace_width, layer)
	_route.append(p)
	_emit_changed()
	if p != snap(mm) and _is_pad_or_via(p):
		cancel_route()

func _is_pad_or_via(p: Vector2) -> bool:
	for c in doc.components:
		for pad in doc.component_pads(c):
			if p.distance_to(pad["at"]) < 0.001:
				return true
	for v in doc.vias:
		if p.distance_to(v["pos"]) < 0.001:
			return true
	return false

func route_via() -> void:
	if _route.is_empty():
		return
	about_to_change.emit()
	doc.add_via(_route[-1], via_size, via_drill)
	layer = "B" if layer == "F" else "F"
	_emit_changed()
	status.emit("Via placed; now routing on %s.Cu" % layer)

# ------------------------------------------------------------------ input --

func _gui_input(event: InputEvent) -> void:
	if doc == null:
		return
	if event is InputEventMouseMotion:
		var mm := to_board(event.position)
		_hover = mm
		if _panning:
			pan += event.relative
			_pan_moved = _pan_moved or event.relative.length() > 0.5
		elif _dragging and not selection.is_empty() and selection["type"] == "comp":
			var target := snap(mm - _drag_offset)
			var c: Dictionary = doc.components[selection["index"]]
			if target != Vector2(c["pos"]):
				if not _drag_started:
					about_to_change.emit()
					_drag_started = true
				c["pos"] = target
				invalidate()
		var shown: Vector2 = _route_target(mm, Input.is_key_pressed(KEY_SHIFT)) if tool == "trace" else snap(mm)
		status.emit("X %.2f  Y %.2f mm   |   %s.Cu   |   grid %.2f mm" % [shown.x, shown.y, layer, grid])
		queue_redraw()
	elif event is InputEventMouseButton:
		var mm := to_board(event.position)
		if event.button_index == MOUSE_BUTTON_WHEEL_UP or event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			if event.pressed:
				zoom_by(1.15 if event.button_index == MOUSE_BUTTON_WHEEL_UP else 1.0 / 1.15, event.position)
			accept_event()
			return
		if event.button_index == MOUSE_BUTTON_MIDDLE or event.button_index == MOUSE_BUTTON_RIGHT:
			if event.pressed:
				_panning = true
				_pan_moved = false
			else:
				_panning = false
				if event.button_index == MOUSE_BUTTON_RIGHT and not _pan_moved:
					cancel_route()
					_connect_from = {}
			accept_event()
			return
		if event.button_index != MOUSE_BUTTON_LEFT:
			return
		grab_focus()
		if not event.pressed:
			if _dragging and _drag_started:
				_emit_changed()
			_dragging = false
			_drag_started = false
			return
		match tool:
			"select":
				var hit := hit_test(mm)
				select(hit)
				if not hit.is_empty() and hit["type"] == "comp":
					_dragging = true
					_drag_started = false
					_drag_offset = mm - Vector2(doc.components[hit["index"]]["pos"])
			"place":
				about_to_change.emit()
				var c: Dictionary = doc.add_component(place_fp, snap(mm), place_rot)
				_emit_changed()
				status.emit("Placed %s" % c.get("ref", ""))
			"connect":
				_connect_click(mm)
			"trace":
				if event.double_click:
					cancel_route()
				else:
					_route_click(mm, event.shift_pressed)
			"via":
				about_to_change.emit()
				doc.add_via(snap_connect(mm), via_size, via_drill)
				_emit_changed()
		accept_event()
	elif event is InputEventMagnifyGesture:
		zoom_by(event.factor, event.position)
		accept_event()
	elif event is InputEventPanGesture:
		pan -= event.delta * 8.0
		queue_redraw()
		accept_event()
	elif event is InputEventKey and event.pressed and not event.echo:
		if event.ctrl_pressed or event.meta_pressed:
			return
		match event.keycode:
			KEY_R:
				rotate_selection()
			KEY_DELETE, KEY_BACKSPACE:
				delete_selection()
			KEY_ESCAPE:
				if not _route.is_empty() or not _connect_from.is_empty():
					cancel_route()
					_connect_from = {}
				else:
					set_tool("select")
			KEY_ENTER, KEY_KP_ENTER:
				cancel_route()
			KEY_V:
				if tool == "trace":
					route_via()
				else:
					set_tool("via")
			KEY_T:
				set_tool("trace")
			KEY_C:
				set_tool("connect")
			KEY_S:
				set_tool("select")
			KEY_L:
				layer = "B" if layer == "F" else "F"
				status.emit("Active layer: %s.Cu" % layer)
				queue_redraw()
			KEY_F:
				fit_board()
			KEY_1:
				actual_size()
			KEY_EQUAL, KEY_PLUS, KEY_KP_ADD:
				zoom_by(1.25)
			KEY_MINUS, KEY_KP_SUBTRACT:
				zoom_by(0.8)
			_:
				return
		accept_event()

# ---------------------------------------------------------------- drawing --

func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), COL_BG)
	if doc == null:
		return
	var board := Rect2(to_screen(Vector2.ZERO), doc.board_size * zoom)
	draw_rect(board, COL_BOARD)
	_draw_grid(board)
	var other := "B" if layer == "F" else "F"
	_draw_layer(other, true)
	_draw_layer(layer, false)
	_draw_pads()
	_draw_vias()
	_draw_silk()
	draw_rect(board, COL_EDGE, false, maxf(1.0, 0.1 * zoom))
	if show_ratsnest:
		for line in doc.ratsnest(_conn()):
			draw_line(to_screen(line["a"]), to_screen(line["b"]), COL_RATS, 1.0)
	_draw_selection()
	_draw_scale_bar()
	_draw_tool_preview()
	for m in drc_markers:
		var p := to_screen(m["at"])
		draw_arc(p, maxf(6.0, 0.8 * zoom), 0, TAU, 24, COL_DRC, 2.0)
		draw_line(p + Vector2(-4, -4), p + Vector2(4, 4), COL_DRC, 2.0)
		draw_line(p + Vector2(-4, 4), p + Vector2(4, -4), COL_DRC, 2.0)

func _draw_grid(board: Rect2) -> void:
	var step := grid
	while step * zoom < 8.0:
		step *= 2.0
	if step * zoom > 200.0:
		return
	var x := 0.0
	while x <= doc.board_size.x + 0.0001:
		var y := 0.0
		while y <= doc.board_size.y + 0.0001:
			draw_rect(Rect2(to_screen(Vector2(x, y)) - Vector2.ONE, Vector2(2, 2)), COL_GRID)
			y += step
		x += step

func _layer_color(l: String, dim: bool) -> Color:
	var c := COL_F if l == "F" else COL_B
	return c.darkened(0.45) if dim else c

func _draw_capsule(a: Vector2, b: Vector2, r: float, col: Color) -> void:
	var sa := to_screen(a)
	var sb := to_screen(b)
	var rp := r * zoom
	if sa.distance_to(sb) > 0.01:
		draw_line(sa, sb, col, rp * 2.0)
	draw_circle(sa, rp, col)
	draw_circle(sb, rp, col)

func _draw_layer(l: String, dim: bool) -> void:
	var col := _layer_color(l, dim)
	for t in doc.traces:
		if t["layer"] == l:
			_draw_capsule(t["a"], t["b"], float(t["width"]) * 0.5, col)

func _draw_pad(pad: Dictionary, col: Color) -> void:
	var s := Doc.pad_shape(pad)
	if s["kind"] == "rect":
		draw_rect(Rect2(to_screen(s["c"] - s["h"]), s["h"] * 2.0 * zoom), col)
	else:
		_draw_capsule(s["a"], s["b"], s["r"], col)
	if float(pad["drill"]) > 0.0:
		var hole_r := float(pad["drill"]) * 0.5 * zoom
		draw_circle(to_screen(pad["at"]), hole_r + 1.0, Color("8a7418"))
		draw_circle(to_screen(pad["at"]), hole_r, COL_BG)

func _draw_pads() -> void:
	var conn := _conn()
	var items: Array = conn["items"]
	for c in doc.components:
		for pad in doc.component_pads(c):
			var tht := float(pad["drill"]) > 0.0
			var col := COL_PAD_THT if tht else (COL_F if layer == "F" else COL_F.darkened(0.3))
			_draw_pad(pad, col)
	# Net names on pads when zoomed in far enough to read them.
	if zoom >= 14.0:
		var font := get_theme_default_font()
		for i in range(items.size()):
			var it: Dictionary = items[i]
			if it["kind"] != "pad":
				continue
			var net: String = doc.item_net(conn, i)
			if net != "":
				var p := to_screen(it["at"])
				draw_string(font, p + Vector2(-20, 4), net, HORIZONTAL_ALIGNMENT_CENTER, 40, 10, Color(1, 1, 1, 0.9))

func _draw_vias() -> void:
	for v in doc.vias:
		var p := to_screen(v["pos"])
		draw_circle(p, float(v["size"]) * 0.5 * zoom, Color("b8b8b8"))
		draw_circle(p, float(v["drill"]) * 0.5 * zoom, COL_BG)

func _draw_silk() -> void:
	var w := maxf(1.0, 0.15 * zoom)
	for c in doc.components:
		var def := Footprints.get_def(c["fp"])
		for seg in def.get("silk", []):
			draw_line(to_screen(Vector2(c["pos"]) + Footprints.rotate(seg[0], c["rot"])), to_screen(Vector2(c["pos"]) + Footprints.rotate(seg[1], c["rot"])), COL_SILK, w)
		for r in PcbFont.rects(String(c["ref"]), doc.ref_position(c), 1.0):
			draw_rect(Rect2(to_screen(r.position), r.size * zoom), COL_SILK)

func _draw_scale_bar() -> void:
	var font := get_theme_default_font()
	var nice := [0.5, 1.0, 2.0, 5.0, 10.0, 20.0, 50.0, 100.0]
	var len_mm: float = nice[0]
	for n in nice:
		if n * zoom <= 160.0:
			len_mm = n
	var y := size.y - 22.0
	var x0 := 16.0
	var x1 := x0 + len_mm * zoom
	draw_line(Vector2(x0, y), Vector2(x1, y), Color.WHITE, 2.0)
	draw_line(Vector2(x0, y - 5), Vector2(x0, y + 5), Color.WHITE, 2.0)
	draw_line(Vector2(x1, y - 5), Vector2(x1, y + 5), Color.WHITE, 2.0)
	var real := zoom / real_pixels_per_mm()
	var label := "%s mm   |   view %.1fx real size%s" % [("%d" % len_mm) if len_mm >= 1.0 else str(len_mm), real, "  (1:1)" if absf(real - 1.0) < 0.03 else ""]
	draw_string(font, Vector2(x0, y - 10), label, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, Color(1, 1, 1, 0.85))

func _draw_selection() -> void:
	if selection.is_empty():
		return
	match String(selection["type"]):
		"comp":
			var box: Rect2 = doc.courtyard(doc.components[selection["index"]])
			draw_rect(Rect2(to_screen(box.position), box.size * zoom), COL_SEL, false, 2.0)
		"trace":
			var t: Dictionary = doc.traces[selection["index"]]
			draw_line(to_screen(t["a"]), to_screen(t["b"]), COL_SEL, 2.0)
		"via":
			var v: Dictionary = doc.vias[selection["index"]]
			draw_arc(to_screen(v["pos"]), float(v["size"]) * 0.5 * zoom + 3.0, 0, TAU, 24, COL_SEL, 2.0)

func _draw_tool_preview() -> void:
	match tool:
		"place":
			var def := Footprints.get_def(place_fp)
			var at := snap(_hover)
			for pad in Footprints.world_pads(def, at, place_rot):
				_draw_pad(pad, Color(COL_SEL, 0.55))
		"trace":
			var target := _route_target(_hover, Input.is_key_pressed(KEY_SHIFT))
			if not _route.is_empty():
				_draw_capsule(_route[-1], target, trace_width * 0.5, Color(_layer_color(layer, false), 0.6))
			draw_arc(to_screen(target), 5.0, 0, TAU, 16, COL_SEL, 1.5)
		"connect":
			var hover := pad_at(_hover)
			if not hover.is_empty():
				draw_arc(to_screen(hover["at"]), maxf(6.0, 0.9 * zoom), 0, TAU, 24, COL_SEL, 2.0)
			if not _connect_from.is_empty():
				var end: Vector2 = hover["at"] if not hover.is_empty() else _hover
				draw_dashed_line(to_screen(_connect_from["at"]), to_screen(end), COL_SEL, 2.0, 8.0)
		"via":
			var at := snap_connect(_hover)
			draw_arc(to_screen(at), via_size * 0.5 * zoom, 0, TAU, 24, COL_SEL, 1.5)
