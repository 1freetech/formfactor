extends RefCounted
## Two-layer grid autorouter for FormFactor PCB documents.
##
## Routes every ratsnest connection, shortest first, with an A* search over a
## 0.25 mm grid on F.Cu and B.Cu. Copper belonging to other nets (and the board
## edge) is inflated by the clearance rule plus half the trace width, so every
## route it lays down is clear by construction. Turns and vias cost extra, which
## keeps routes straight and on one layer where possible. Results are ordinary
## traces and vias the user can edit or delete.

const STEP := 0.25
const MARGIN := 0.06          # extra clearance so diagonal grid moves stay legal
const TURN_COST := 0.6
const VIA_COST := 10.0
const MAX_CONNECTIONS := 400
const DIRS := [Vector2i(1, 0), Vector2i(1, 1), Vector2i(0, 1), Vector2i(-1, 1),
	Vector2i(-1, 0), Vector2i(-1, -1), Vector2i(0, -1), Vector2i(1, -1)]

var doc
var width := 0.25
var via_size := 0.8
var via_drill := 0.4
var nx := 0
var ny := 0

func _init(document, trace_width := 0.25, via_pad := 0.8, via_hole := 0.4) -> void:
	doc = document
	width = trace_width
	via_size = via_pad
	via_drill = via_hole

## Routes all unrouted connections. Returns {routed, failed, failed_nets}.
func route_all() -> Dictionary:
	nx = int(floor(doc.board_size.x / STEP)) + 1
	ny = int(floor(doc.board_size.y / STEP)) + 1
	var routed := 0
	var failed := {}
	var failed_nets := []
	for _n in range(MAX_CONNECTIONS):
		var conn: Dictionary = doc.connectivity()
		var best := {}
		var best_len := INF
		for line in doc.ratsnest(conn):
			var key := _key(line)
			var length: float = Vector2(line["a"]).distance_to(line["b"])
			if not failed.has(key) and length < best_len:
				best_len = length
				best = line
		if best.is_empty():
			break
		if route_connection(best, conn):
			routed += 1
		else:
			failed[_key(best)] = true
			if String(best["net"]) not in failed_nets:
				failed_nets.append(String(best["net"]))
	return {"routed": routed, "failed": failed.size(), "failed_nets": failed_nets}

static func _key(line: Dictionary) -> String:
	return "%s|%s|%s" % [line["net"], line["a"], line["b"]]

# ---------------------------------------------------------------- grid --

func _cell(p: Vector2) -> Vector2i:
	return Vector2i(clampi(roundi(p.x / STEP), 0, nx - 1), clampi(roundi(p.y / STEP), 0, ny - 1))

func _pos(c: Vector2i) -> Vector2:
	return Vector2(c.x * STEP, c.y * STEP)

## Marks every cell where copper of radius `r` would violate clearance.
func _blocked(obstacles: Array, layer: String, r: float) -> PackedByteArray:
	var grid := PackedByteArray()
	grid.resize(nx * ny)
	var clear: float = float(doc.rules["clearance"]) + MARGIN
	var edge: float = float(doc.rules["edge_clearance"]) + r + MARGIN * 0.5
	for j in range(ny):
		for i in range(nx):
			var p := _pos(Vector2i(i, j))
			if p.x < edge or p.y < edge or p.x > doc.board_size.x - edge or p.y > doc.board_size.y - edge:
				grid[j * nx + i] = 1
	for item in obstacles:
		if layer != "" and layer not in item["layers"]:
			continue
		var box: Rect2 = doc.shape_bounds(item["shape"]).grow(clear + r + STEP)
		var c0 := _cell(box.position)
		var c1 := _cell(box.end)
		for j in range(c0.y, c1.y + 1):
			for i in range(c0.x, c1.x + 1):
				if grid[j * nx + i] == 1:
					continue
				var p := _pos(Vector2i(i, j))
				var probe := {"kind": "capsule", "a": p, "b": p, "r": r}
				if doc.shape_gap(item["shape"], probe) < clear:
					grid[j * nx + i] = 1
	return grid

func _item_at(items: Array, p: Vector2) -> Dictionary:
	for it in items:
		if it["kind"] == "pad" and Vector2(it["at"]).distance_to(p) < 1e-4:
			return it
	return {}

# --------------------------------------------------------------- search --

func route_connection(line: Dictionary, conn: Dictionary) -> bool:
	var items: Array = conn["items"]
	var net := String(line["net"])
	var obstacles := []
	for i in range(items.size()):
		if doc.item_net(conn, i) != net:
			obstacles.append(items[i])
	var start_item := _item_at(items, line["a"])
	var goal_item := _item_at(items, line["b"])
	if start_item.is_empty() or goal_item.is_empty():
		return false
	var w: float = doc.net_trace_width(net, width)
	var hw := w * 0.5
	var block_f := _blocked(obstacles, "F", hw)
	var block_b := _blocked(obstacles, "B", hw)
	# Vias also keep off every SMD pad, our own net included: a via inside a
	# solder pad wicks solder away from the joint during reflow.
	var via_obstacles := obstacles.duplicate()
	for it in items:
		if it["kind"] == "pad" and it["layers"].size() == 1 and it not in obstacles:
			via_obstacles.append(it)
	var via_blocked := _blocked(via_obstacles, "", via_size * 0.5)
	var layer_names := ["F", "B"]
	var start := _cell(line["a"])
	var goal := _cell(line["b"])
	var start_layers: Array[int] = []
	var goal_layers: Array[int] = []
	for l in range(2):
		if layer_names[l] in start_item["layers"]:
			start_layers.append(l)
		if layer_names[l] in goal_item["layers"]:
			goal_layers.append(l)
	# The pads themselves are ours: never block the cells we start or end on.
	for idx in [start.y * nx + start.x, goal.y * nx + goal.x]:
		block_f[idx] = 0
		block_b[idx] = 0
	var blocked := [block_f, block_b]

	# State = ((layer * ny + y) * nx + x) * 8 + dir.  dir 8 slots + "none".
	var cells := nx * ny
	var states := cells * 2 * 8
	var g := PackedFloat32Array()
	g.resize(states)
	g.fill(INF)
	var parent := PackedInt32Array()
	parent.resize(states)
	parent.fill(-1)
	var heap_f := PackedFloat32Array()
	var heap_s := PackedInt32Array()
	for l in start_layers:
		for d in range(8):
			var s: int = ((l * cells) + start.y * nx + start.x) * 8 + d
			g[s] = 0.0
			parent[s] = -2
			_push(heap_f, heap_s, _h(start, goal), s)
	var found := -1
	var expanded := 0
	while heap_s.size() > 0:
		var top := _pop(heap_f, heap_s)
		var s: int = top[1]
		var d := s % 8
		var cell_index := (s / 8) % cells
		var l := (s / 8) / cells
		var cx := cell_index % nx
		var cy := cell_index / nx
		var gs := g[s]
		if top[0] > gs + _h(Vector2i(cx, cy), goal) + 1e-3:
			continue
		expanded += 1
		if expanded > 400000:
			break
		if cx == goal.x and cy == goal.y and l in goal_layers:
			found = s
			break
		for nd in range(8):
			var dir: Vector2i = DIRS[nd]
			var x := cx + dir.x
			var y := cy + dir.y
			if x < 0 or y < 0 or x >= nx or y >= ny or blocked[l][y * nx + x] == 1:
				continue
			var cost := 1.4142 if nd % 2 == 1 else 1.0
			if parent[s] != -2 and nd != d:
				var turn := absi(nd - d)
				turn = mini(turn, 8 - turn)
				if turn > 1:
					continue        # no sharp corners: at most 45 degrees per step
				cost += TURN_COST
			var ns := ((l * cells) + y * nx + x) * 8 + nd
			var ng := gs + cost
			if ng < g[ns]:
				g[ns] = ng
				parent[ns] = s
				_push(heap_f, heap_s, ng + _h(Vector2i(x, y), goal), ns)
		# Change layer through a via at this cell.
		if via_blocked[cell_index] == 0 and blocked[1 - l][cell_index] == 0:
			var vs := (((1 - l) * cells) + cell_index) * 8 + d
			var vg := gs + VIA_COST
			if vg < g[vs]:
				g[vs] = vg
				parent[vs] = s
				_push(heap_f, heap_s, vg + _h(Vector2i(cx, cy), goal), vs)
	if found < 0:
		return false
	_commit(found, parent, cells, line["a"], line["b"], w)
	return true

func _h(a: Vector2i, b: Vector2i) -> float:
	var dx := absi(a.x - b.x)
	var dy := absi(a.y - b.y)
	return float(maxi(dx, dy)) + 0.4142 * float(mini(dx, dy))

## Turns the found state chain into merged straight traces plus vias.
func _commit(found: int, parent: PackedInt32Array, cells: int, a: Vector2, b: Vector2, trace_w: float) -> void:
	var chain := []
	var s := found
	while s >= 0:
		var cell_index := (s / 8) % cells
		chain.push_front({"p": _pos(Vector2i(cell_index % nx, cell_index / nx)), "l": "F" if (s / 8) / cells == 0 else "B"})
		s = parent[s]
	var layer: String = chain[0]["l"]
	var run_start: Vector2 = a
	var prev: Vector2 = chain[0]["p"]
	var dir := Vector2.ZERO
	if a.distance_to(prev) > 1e-4:
		doc.add_trace(a, prev, trace_w, layer)
	run_start = prev
	for k in range(1, chain.size()):
		var p: Vector2 = chain[k]["p"]
		var l: String = chain[k]["l"]
		if l != layer:
			doc.add_trace(run_start, prev, trace_w, layer)
			doc.add_via(prev, via_size, via_drill)
			layer = l
			run_start = prev
			dir = Vector2.ZERO
			continue
		var nd := (p - prev).normalized()
		if dir != Vector2.ZERO and nd.distance_to(dir) > 1e-3:
			doc.add_trace(run_start, prev, trace_w, layer)
			run_start = prev
		dir = nd
		prev = p
	doc.add_trace(run_start, prev, trace_w, layer)
	if prev.distance_to(b) > 1e-4:
		doc.add_trace(prev, b, trace_w, layer)

# ----------------------------------------------------------------- heap --

static func _push(hf: PackedFloat32Array, hs: PackedInt32Array, f: float, s: int) -> void:
	hf.append(f)
	hs.append(s)
	var i := hf.size() - 1
	while i > 0:
		var p := (i - 1) >> 1
		if hf[p] <= hf[i]:
			break
		var tf := hf[p]; hf[p] = hf[i]; hf[i] = tf
		var ts := hs[p]; hs[p] = hs[i]; hs[i] = ts
		i = p

static func _pop(hf: PackedFloat32Array, hs: PackedInt32Array) -> Array:
	var out := [hf[0], hs[0]]
	var last := hf.size() - 1
	hf[0] = hf[last]
	hs[0] = hs[last]
	hf.resize(last)
	hs.resize(last)
	var i := 0
	while true:
		var l := i * 2 + 1
		var r := l + 1
		var m := i
		if l < last and hf[l] < hf[m]:
			m = l
		if r < last and hf[r] < hf[m]:
			m = r
		if m == i:
			break
		var tf := hf[m]; hf[m] = hf[i]; hf[i] = tf
		var ts := hs[m]; hs[m] = hs[i]; hs[i] = ts
		i = m
	return out
