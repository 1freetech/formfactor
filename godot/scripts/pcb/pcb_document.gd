extends RefCounted
## FormFactor PCB document: board outline, placed footprints, copper traces
## and vias, plus connectivity, design-rule checks and the .ffpcb file format.
## All coordinates are millimetres in board space (origin top-left, Y down).

const Footprints = preload("res://scripts/pcb/pcb_footprints.gd")
const Rules = preload("res://scripts/pcb/pcb_rules.gd")

const FILE_FORMAT := "formfactor-pcb"
const FILE_VERSION := 1
const LAYERS := ["F", "B"]

var board_size := Vector2(50.0, 40.0)
var components: Array = []   # {ref, fp, value, pos, rot, nets: {pad: net}}
var traces: Array = []       # {a, b, width, layer}
var vias: Array = []         # {pos, size, drill}
var rules := {
	"clearance": 0.2, "min_width": 0.15, "min_drill": 0.3,
	"min_annular": 0.13, "edge_clearance": 0.3,
}

var preset := Rules.DEFAULT_PRESET

func apply_preset(name: String) -> bool:
	if not Rules.PRESETS.has(name):
		return false
	for k in Rules.PRESETS[name]:
		rules[k] = Rules.PRESETS[name][k]
	preset = name
	return true

## Width Auto-route should use for a net: power nets run wider.
func net_trace_width(net: String, default_width: float) -> float:
	return maxf(Rules.net_width(net, default_width), float(rules["min_width"]))

## Summary numbers for the status panel.
func stats() -> Dictionary:
	var length := 0.0
	var f_len := 0.0
	for t in traces:
		var l: float = Vector2(t["a"]).distance_to(t["b"])
		length += l
		if t["layer"] == "F":
			f_len += l
	var conn := connectivity()
	var pads := 0
	var nets := {}
	for it in conn["items"]:
		if it["kind"] == "pad":
			pads += 1
			if it["net"] != "":
				nets[it["net"]] = true
	var missing := ratsnest(conn).size()
	return {"parts": components.size(), "pads": pads, "nets": nets.size(), "traces": traces.size(),
		"vias": vias.size(), "length_mm": length, "top_mm": f_len, "unrouted": missing,
		"area_cm2": board_size.x * board_size.y / 100.0}

# ---------------------------------------------------------------- editing --

func next_ref(prefix: String) -> String:
	var highest := 0
	for c in components:
		var ref := String(c["ref"])
		if ref.begins_with(prefix) and ref.substr(prefix.length()).is_valid_int():
			highest = maxi(highest, int(ref.substr(prefix.length())))
	return "%s%d" % [prefix, highest + 1]

func add_component(fp: String, pos: Vector2, rot := 0, ref := "", value := "") -> Dictionary:
	var def := Footprints.get_def(fp)
	if def.is_empty():
		return {}
	var c := {
		"ref": ref if ref != "" else next_ref(def["prefix"]),
		"fp": fp, "value": value if value != "" else String(def["value"]),
		"pos": pos, "rot": posmod(rot, 360), "nets": {},
	}
	components.append(c)
	return c

func add_trace(a: Vector2, b: Vector2, width: float, layer: String) -> void:
	if a.distance_to(b) > 0.0001:
		traces.append({"a": a, "b": b, "width": width, "layer": layer})

func add_via(pos: Vector2, size := 0.8, drill := 0.4) -> void:
	vias.append({"pos": pos, "size": size, "drill": drill})

func set_pad_net(ref: String, pad: String, net: String) -> void:
	for c in components:
		if c["ref"] == ref:
			if net.strip_edges() == "":
				c["nets"].erase(pad)
			else:
				c["nets"][pad] = net.strip_edges().to_upper()

func pad_net(ref: String, pad: String) -> String:
	for c in components:
		if c["ref"] == ref:
			return String(c["nets"].get(pad, ""))
	return ""

func next_net_name() -> String:
	var used := {}
	for c in components:
		for n in c["nets"].values():
			used[n] = true
	var i := 1
	while used.has("NET%d" % i):
		i += 1
	return "NET%d" % i

## Joins two pads into one net without the user typing a name. Existing names
## win over generated NETx names; joining two named nets merges them.
func connect_pads(ref_a: String, pad_a: String, ref_b: String, pad_b: String) -> String:
	var na := pad_net(ref_a, pad_a)
	var nb := pad_net(ref_b, pad_b)
	var net := na
	if na == "" and nb == "":
		net = next_net_name()
	elif na == "":
		net = nb
	elif nb != "" and nb != na:
		var keep := nb if na.begins_with("NET") and not nb.begins_with("NET") else na
		var drop := na if keep == nb else nb
		for c in components:
			for k in c["nets"].keys():
				if c["nets"][k] == drop:
					c["nets"][k] = keep
		net = keep
	set_pad_net(ref_a, pad_a, net)
	set_pad_net(ref_b, pad_b, net)
	return net

## Removes every trace and via (the parts and their nets stay).
func clear_routing() -> void:
	traces.clear()
	vias.clear()

func component_pads(c: Dictionary) -> Array:
	return Footprints.world_pads(Footprints.get_def(c["fp"]), c["pos"], int(c["rot"]))

## Where the reference designator is printed: just above the courtyard, or
## below it when above would run off the board.
func ref_position(c: Dictionary, height := 1.0) -> Vector2:
	var box := courtyard(c)
	var gap := height * 0.5 + 0.3
	if box.position.y - gap - height * 0.5 < 0.3:
		return Vector2(box.get_center().x, box.end.y + gap)
	return Vector2(box.get_center().x, box.position.y - gap)

func courtyard(c: Dictionary) -> Rect2:
	var half: Vector2 = Footprints.get_def(c["fp"]).get("courtyard", Vector2.ONE)
	if int(c["rot"]) % 180 != 0:
		half = Vector2(half.y, half.x)
	return Rect2(Vector2(c["pos"]) - half, half * 2.0)

# --------------------------------------------------------------- geometry --

static func point_seg_dist(p: Vector2, a: Vector2, b: Vector2) -> float:
	var ab := b - a
	var len2 := ab.length_squared()
	if len2 < 1e-12:
		return p.distance_to(a)
	var t := clampf((p - a).dot(ab) / len2, 0.0, 1.0)
	return p.distance_to(a + ab * t)

static func _segments_cross(a: Vector2, b: Vector2, c: Vector2, d: Vector2) -> bool:
	var d1 := (b - a).cross(c - a)
	var d2 := (b - a).cross(d - a)
	var d3 := (d - c).cross(a - c)
	var d4 := (d - c).cross(b - c)
	return ((d1 > 0) != (d2 > 0)) and ((d3 > 0) != (d4 > 0)) and absf(d1) > 1e-12 and absf(d2) > 1e-12

static func seg_seg_dist(a: Vector2, b: Vector2, c: Vector2, d: Vector2) -> float:
	if _segments_cross(a, b, c, d):
		return 0.0
	return minf(minf(point_seg_dist(a, c, d), point_seg_dist(b, c, d)), minf(point_seg_dist(c, a, b), point_seg_dist(d, a, b)))

static func point_rect_dist(p: Vector2, center: Vector2, half: Vector2) -> float:
	var dx := maxf(absf(p.x - center.x) - half.x, 0.0)
	var dy := maxf(absf(p.y - center.y) - half.y, 0.0)
	return sqrt(dx * dx + dy * dy)

static func seg_rect_dist(a: Vector2, b: Vector2, center: Vector2, half: Vector2) -> float:
	if point_rect_dist(a, center, half) == 0.0 or point_rect_dist(b, center, half) == 0.0:
		return 0.0
	var corners := [center + Vector2(-half.x, -half.y), center + Vector2(half.x, -half.y), center + Vector2(half.x, half.y), center + Vector2(-half.x, half.y)]
	var best := minf(point_rect_dist(a, center, half), point_rect_dist(b, center, half))
	for i in range(4):
		var c: Vector2 = corners[i]
		var d: Vector2 = corners[(i + 1) % 4]
		if _segments_cross(a, b, c, d):
			return 0.0
		best = minf(best, point_seg_dist(c, a, b))
	return best

## A copper shape is either a capsule {a, b, r} or an axis-aligned rect {c, h}.
static func pad_shape(pad: Dictionary) -> Dictionary:
	var at: Vector2 = pad["at"]
	var size: Vector2 = pad["size"]
	match String(pad["shape"]):
		"circle":
			return {"kind": "capsule", "a": at, "b": at, "r": size.x * 0.5}
		"oval":
			if size.x >= size.y:
				var dx := Vector2((size.x - size.y) * 0.5, 0)
				return {"kind": "capsule", "a": at - dx, "b": at + dx, "r": size.y * 0.5}
			var dy := Vector2(0, (size.y - size.x) * 0.5)
			return {"kind": "capsule", "a": at - dy, "b": at + dy, "r": size.x * 0.5}
	return {"kind": "rect", "c": at, "h": size * 0.5}

static func shape_gap(s: Dictionary, t: Dictionary) -> float:
	if s["kind"] == "rect" and t["kind"] == "rect":
		var dx := maxf(absf(s["c"].x - t["c"].x) - s["h"].x - t["h"].x, 0.0)
		var dy := maxf(absf(s["c"].y - t["c"].y) - s["h"].y - t["h"].y, 0.0)
		if dx == 0.0 and dy == 0.0:
			return -1.0
		return sqrt(dx * dx + dy * dy)
	if s["kind"] == "rect":
		return shape_gap(t, s)
	if t["kind"] == "rect":
		return seg_rect_dist(s["a"], s["b"], t["c"], t["h"]) - s["r"]
	return seg_seg_dist(s["a"], s["b"], t["a"], t["b"]) - s["r"] - t["r"]

static func shape_bounds(s: Dictionary) -> Rect2:
	if s["kind"] == "rect":
		return Rect2(s["c"] - s["h"], s["h"] * 2.0)
	var r: float = s["r"]
	var lo := Vector2(minf(s["a"].x, s["b"].x), minf(s["a"].y, s["b"].y)) - Vector2(r, r)
	var hi := Vector2(maxf(s["a"].x, s["b"].x), maxf(s["a"].y, s["b"].y)) + Vector2(r, r)
	return Rect2(lo, hi - lo)

# ----------------------------------------------------------- connectivity --

## Every piece of copper with its shape, layers and (for pads) assigned net.
func copper_items() -> Array:
	var items := []
	for ci in range(components.size()):
		var c: Dictionary = components[ci]
		for pad in component_pads(c):
			var tht := float(pad["drill"]) > 0.0
			items.append({
				"kind": "pad", "comp": ci, "ref": c["ref"], "pad": pad["name"],
				"shape": pad_shape(pad), "layers": LAYERS if tht else ["F"],
				"net": String(c["nets"].get(pad["name"], "")), "at": pad["at"],
			})
	for ti in range(traces.size()):
		var t: Dictionary = traces[ti]
		items.append({
			"kind": "trace", "index": ti, "layers": [t["layer"]], "net": "",
			"shape": {"kind": "capsule", "a": t["a"], "b": t["b"], "r": float(t["width"]) * 0.5},
			"at": (Vector2(t["a"]) + Vector2(t["b"])) * 0.5,
		})
	for vi in range(vias.size()):
		var v: Dictionary = vias[vi]
		items.append({
			"kind": "via", "index": vi, "layers": LAYERS, "net": "",
			"shape": {"kind": "capsule", "a": v["pos"], "b": v["pos"], "r": float(v["size"]) * 0.5},
			"at": v["pos"],
		})
	return items

static func _share_layer(a: Dictionary, b: Dictionary) -> bool:
	for l in a["layers"]:
		if l in b["layers"]:
			return true
	return false

static func _find(parent: Array, i: int) -> int:
	while parent[i] != i:
		parent[i] = parent[parent[i]]
		i = parent[i]
	return i

## Groups copper that touches on a shared layer. Returns
## {items, group (item -> root), nets (root -> Array of net names)}.
func connectivity() -> Dictionary:
	var items := copper_items()
	var parent := []
	for i in range(items.size()):
		parent.append(i)
	for i in range(items.size()):
		for j in range(i + 1, items.size()):
			if _share_layer(items[i], items[j]) and shape_gap(items[i]["shape"], items[j]["shape"]) <= 1e-6:
				var ri := _find(parent, i)
				var rj := _find(parent, j)
				if ri != rj:
					parent[ri] = rj
	var group := []
	var nets := {}
	for i in range(items.size()):
		var root := _find(parent, i)
		group.append(root)
		var net := String(items[i]["net"])
		if net != "":
			if not nets.has(root):
				nets[root] = []
			if net not in nets[root]:
				nets[root].append(net)
	return {"items": items, "group": group, "nets": nets}

## The net name each item carries (inherited from the pads it touches).
func item_net(conn: Dictionary, i: int) -> String:
	var names: Array = conn["nets"].get(conn["group"][i], [])
	return String(names[0]) if names.size() == 1 else ""

## Thin "ratsnest" lines between pads that share a net but are not yet joined
## by copper, nearest pad pair per missing connection.
func ratsnest(conn := {}) -> Array:
	if conn.is_empty():
		conn = connectivity()
	var items: Array = conn["items"]
	var by_net := {}
	for i in range(items.size()):
		var net := String(items[i]["net"])
		if items[i]["kind"] != "pad" or net == "":
			continue
		if not by_net.has(net):
			by_net[net] = {}
		var g: int = conn["group"][i]
		if not by_net[net].has(g):
			by_net[net][g] = []
		by_net[net][g].append(items[i]["at"])
	var lines := []
	for net in by_net:
		var groups: Array = by_net[net].values()
		if groups.size() < 2:
			continue
		# Prim's algorithm over groups, using the nearest pad pair as the edge.
		var joined: Array = [groups[0]]
		var rest: Array = groups.slice(1)
		while not rest.is_empty():
			var best := INF
			var best_line := []
			var best_k := 0
			for k in range(rest.size()):
				for p in rest[k]:
					for g in joined:
						for q in g:
							var d: float = Vector2(p).distance_to(q)
							if d < best:
								best = d
								best_line = [q, p]
								best_k = k
			lines.append({"net": net, "a": best_line[0], "b": best_line[1]})
			joined.append(rest[best_k])
			rest.remove_at(best_k)
	return lines

# -------------------------------------------------------------------- DRC --

func run_drc() -> Array:
	var issues := []
	var conn := connectivity()
	var items: Array = conn["items"]
	for t in traces:
		if float(t["width"]) < rules["min_width"] - 1e-9:
			issues.append(_issue("width", "Trace %.2f mm is thinner than the %.2f mm minimum" % [t["width"], rules["min_width"]], (Vector2(t["a"]) + Vector2(t["b"])) * 0.5))
	for v in vias:
		if float(v["drill"]) < rules["min_drill"] - 1e-9:
			issues.append(_issue("drill", "Via drill %.2f mm is below the %.2f mm minimum" % [v["drill"], rules["min_drill"]], v["pos"]))
		if (float(v["size"]) - float(v["drill"])) * 0.5 < rules["min_annular"] - 1e-9:
			issues.append(_issue("annular", "Via annular ring is below %.2f mm" % rules["min_annular"], v["pos"]))
	var root_issues := {}
	for root in conn["nets"]:
		var names: Array = conn["nets"][root]
		if names.size() > 1:
			for i in range(items.size()):
				if conn["group"][i] == root and items[i]["kind"] == "pad" and not root_issues.has(root):
					root_issues[root] = true
					issues.append(_issue("short", "Short circuit: nets %s are connected together" % ", ".join(names), items[i]["at"]))
	for i in range(items.size()):
		for j in range(i + 1, items.size()):
			if conn["group"][i] == conn["group"][j] or not _share_layer(items[i], items[j]):
				continue
			var gap := shape_gap(items[i]["shape"], items[j]["shape"])
			if gap < rules["clearance"] - 1e-6:
				issues.append(_issue("clearance", "Clearance %.2f mm between %s and %s (minimum %.2f mm)" % [maxf(gap, 0.0), _label(items[i]), _label(items[j]), rules["clearance"]],
					(Vector2(items[i]["at"]) + Vector2(items[j]["at"])) * 0.5))
	var inner := Rect2(Vector2.ONE * rules["edge_clearance"], board_size - Vector2.ONE * rules["edge_clearance"] * 2.0)
	for item in items:
		if not inner.encloses(shape_bounds(item["shape"])):
			issues.append(_issue("edge", "%s is too close to or outside the board edge" % _label(item), item["at"]))
	for line in ratsnest(conn):
		issues.append(_issue("unrouted", "Net %s is not fully routed" % line["net"], (Vector2(line["a"]) + Vector2(line["b"])) * 0.5))
	for i in range(components.size()):
		for j in range(i + 1, components.size()):
			if courtyard(components[i]).intersects(courtyard(components[j])):
				issues.append(_issue("courtyard", "%s and %s overlap" % [components[i]["ref"], components[j]["ref"]], (Vector2(components[i]["pos"]) + Vector2(components[j]["pos"])) * 0.5))
	return issues

func _label(item: Dictionary) -> String:
	match String(item["kind"]):
		"pad": return "%s pad %s" % [item["ref"], item["pad"]]
		"via": return "via"
	return "trace"

static func _issue(kind: String, message: String, at: Vector2) -> Dictionary:
	return {"type": kind, "message": message, "at": at}

# ---------------------------------------------------------------- files --

static func _v(v: Vector2) -> Array:
	return [snappedf(v.x, 0.0001), snappedf(v.y, 0.0001)]

static func _vec(a) -> Vector2:
	return Vector2(float(a[0]), float(a[1]))

func to_dict() -> Dictionary:
	var comps := []
	for c in components:
		comps.append({"ref": c["ref"], "fp": c["fp"], "value": c["value"], "pos": _v(c["pos"]), "rot": c["rot"], "nets": c["nets"].duplicate()})
	var tr := []
	for t in traces:
		tr.append({"a": _v(t["a"]), "b": _v(t["b"]), "width": t["width"], "layer": t["layer"]})
	var vi := []
	for v in vias:
		vi.append({"pos": _v(v["pos"]), "size": v["size"], "drill": v["drill"]})
	return {"format": FILE_FORMAT, "version": FILE_VERSION, "board": _v(board_size),
		"rules": rules.duplicate(), "preset": preset, "components": comps, "traces": tr, "vias": vi}

func from_dict(d: Dictionary) -> bool:
	if String(d.get("format", "")) != FILE_FORMAT:
		return false
	board_size = _vec(d.get("board", [50, 40]))
	apply_preset(Rules.DEFAULT_PRESET)
	for k in d.get("rules", {}):
		rules[k] = float(d["rules"][k])
	preset = String(d.get("preset", Rules.DEFAULT_PRESET))
	components.clear()
	for c in d.get("components", []):
		if Footprints.get_def(String(c["fp"])).is_empty():
			continue
		components.append({"ref": String(c["ref"]), "fp": String(c["fp"]), "value": String(c["value"]),
			"pos": _vec(c["pos"]), "rot": int(c["rot"]), "nets": Dictionary(c.get("nets", {})).duplicate()})
	traces.clear()
	for t in d.get("traces", []):
		traces.append({"a": _vec(t["a"]), "b": _vec(t["b"]), "width": float(t["width"]), "layer": String(t["layer"])})
	vias.clear()
	for v in d.get("vias", []):
		vias.append({"pos": _vec(v["pos"]), "size": float(v["size"]), "drill": float(v["drill"])})
	return true

func save(path: String) -> Error:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return FileAccess.get_open_error()
	f.store_string(JSON.stringify(to_dict(), "  "))
	return OK

func load_file(path: String) -> bool:
	var text := FileAccess.get_file_as_string(path)
	var parsed = JSON.parse_string(text)
	return parsed is Dictionary and from_dict(parsed)
