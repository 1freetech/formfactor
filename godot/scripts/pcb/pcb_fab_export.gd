extends RefCounted
## Manufacturing output for FormFactor PCB documents.
##
## Writes RS-274X (extended) Gerber layers with X2 file attributes, an Excellon
## drill file, a grouped bill of materials and a pick-and-place (CPL) file,
## then packs them into one zip that board houses accept as an upload.
## Gerber Y grows upward, so board Y (down) is flipped about the board height.

const Footprints = preload("res://scripts/pcb/pcb_footprints.gd")
const PcbFont = preload("res://scripts/pcb/pcb_font.gd")

const MASK_EXPANSION := 0.05
const SILK_WIDTH := 0.15
const EDGE_WIDTH := 0.1
const REF_HEIGHT := 1.0

var doc
var app_version := "2.0.0"

func _init(document, version := "2.0.0") -> void:
	doc = document
	app_version = version

# ------------------------------------------------------------- formatting --

static func _n(mm: float) -> String:
	return str(int(round(mm * 1000000.0)))

func _xy(p: Vector2) -> String:
	return "X%sY%s" % [_n(p.x), _n(doc.board_size.y - p.y)]

static func _mm(v: float) -> String:
	return "%.6f" % v

class GerberWriter:
	var lines: Array[String] = []
	var apertures := {}   # key -> D code
	var body: Array[String] = []
	var current := ""
	var next_code := 10

	func aperture(kind: String, a: float, b := 0.0) -> String:
		var key := "%s,%s" % [kind, "%.6f" % a] if kind == "C" else "%s,%sX%s" % [kind, "%.6f" % a, "%.6f" % b]
		if not apertures.has(key):
			apertures[key] = "D%d" % next_code
			next_code += 1
		return apertures[key]

	func select(code: String) -> void:
		if code != current:
			body.append("%s*" % code)
			current = code

	func text(header: Array[String]) -> String:
		var out: Array[String] = header.duplicate()
		var keys := apertures.keys()
		keys.sort_custom(func(x, y): return int(String(apertures[x]).substr(1)) < int(String(apertures[y]).substr(1)))
		for k in keys:
			out.append("%%AD%s%s*%%" % [apertures[k], k])
		out.append("G01*")
		out.append_array(body)
		out.append("M02*")
		return "\n".join(out) + "\n"

func _header(function: String, polarity := "Positive") -> Array[String]:
	return [
		"G04 FormFactor PCB %s*" % app_version,
		"%%TF.GenerationSoftware,FormFactor,FormFactor PCB,%s*%%" % app_version,
		"%%TF.FileFunction,%s*%%" % function,
		"%%TF.FilePolarity,%s*%%" % polarity,
		"%FSLAX46Y46*%",
		"%MOMM*%",
		"%LPD*%",
	]

func _flash_pad(w: GerberWriter, pad: Dictionary, grow: float) -> void:
	var size: Vector2 = Vector2(pad["size"]) + Vector2.ONE * grow * 2.0
	var code := ""
	match String(pad["shape"]):
		"circle": code = w.aperture("C", size.x)
		"oval": code = w.aperture("O", size.x, size.y)
		_: code = w.aperture("R", size.x, size.y)
	w.select(code)
	w.body.append("%sD03*" % _xy(pad["at"]))

func _stroke(w: GerberWriter, a: Vector2, b: Vector2, width: float) -> void:
	w.select(w.aperture("C", width))
	w.body.append("%sD02*" % _xy(a))
	w.body.append("%sD01*" % _xy(b))

func _region(w: GerberWriter, r: Rect2) -> void:
	w.body.append("G36*")
	w.body.append("%sD02*" % _xy(r.position))
	w.body.append("%sD01*" % _xy(Vector2(r.end.x, r.position.y)))
	w.body.append("%sD01*" % _xy(r.end))
	w.body.append("%sD01*" % _xy(Vector2(r.position.x, r.end.y)))
	w.body.append("%sD01*" % _xy(r.position))
	w.body.append("G37*")

# ------------------------------------------------------------------ layers --

func copper(layer: String) -> String:
	var w := GerberWriter.new()
	for c in doc.components:
		for pad in doc.component_pads(c):
			if layer == "F" or float(pad["drill"]) > 0.0:
				_flash_pad(w, pad, 0.0)
	for v in doc.vias:
		w.select(w.aperture("C", v["size"]))
		w.body.append("%sD03*" % _xy(v["pos"]))
	for t in doc.traces:
		if t["layer"] == layer:
			_stroke(w, t["a"], t["b"], t["width"])
	var fn := "Copper,L1,Top" if layer == "F" else "Copper,L2,Bot"
	return w.text(_header(fn))

func mask(layer: String) -> String:
	var w := GerberWriter.new()
	for c in doc.components:
		for pad in doc.component_pads(c):
			if layer == "F" or float(pad["drill"]) > 0.0:
				_flash_pad(w, pad, MASK_EXPANSION)
	return w.text(_header("Soldermask,Top" if layer == "F" else "Soldermask,Bot", "Negative"))

func paste() -> String:
	var w := GerberWriter.new()
	for c in doc.components:
		for pad in doc.component_pads(c):
			if float(pad["drill"]) == 0.0:
				_flash_pad(w, pad, 0.0)
	return w.text(_header("Paste,Top"))

func silkscreen() -> String:
	var w := GerberWriter.new()
	for c in doc.components:
		var def := Footprints.get_def(c["fp"])
		for seg in def.get("silk", []):
			_stroke(w, Vector2(c["pos"]) + Footprints.rotate(seg[0], c["rot"]), Vector2(c["pos"]) + Footprints.rotate(seg[1], c["rot"]), SILK_WIDTH)
	for c in doc.components:
		for r in PcbFont.rects(String(c["ref"]), ref_position(c), REF_HEIGHT):
			_region(w, r)
	return w.text(_header("Legend,Top"))

func ref_position(c: Dictionary) -> Vector2:
	return doc.ref_position(c, REF_HEIGHT)

func outline() -> String:
	var w := GerberWriter.new()
	var s: Vector2 = doc.board_size
	var corners := [Vector2.ZERO, Vector2(s.x, 0), s, Vector2(0, s.y)]
	w.select(w.aperture("C", EDGE_WIDTH))
	w.body.append("%sD02*" % _xy(corners[0]))
	for i in range(1, 5):
		w.body.append("%sD01*" % _xy(corners[i % 4]))
	return w.text(_header("Profile,NP"))

func drill() -> String:
	var holes := {}   # drill diameter -> Array[Vector2]
	for c in doc.components:
		for pad in doc.component_pads(c):
			var d := float(pad["drill"])
			if d > 0.0:
				var key := _mm(d)
				if not holes.has(key):
					holes[key] = []
				holes[key].append(pad["at"])
	for v in doc.vias:
		var key := _mm(v["drill"])
		if not holes.has(key):
			holes[key] = []
		holes[key].append(v["pos"])
	var sizes := holes.keys()
	sizes.sort_custom(func(a, b): return float(a) < float(b))
	var out: Array[String] = ["M48", "; FormFactor PCB %s" % app_version, "; #@! TF.FileFunction,Plated,1,2,PTH", "FMAT,2", "METRIC,TZ"]
	for i in range(sizes.size()):
		out.append("T%dC%s" % [i + 1, "%.3f" % float(sizes[i])])
	out.append("%")
	out.append("G90")
	out.append("G05")
	for i in range(sizes.size()):
		out.append("T%d" % (i + 1))
		for p in holes[sizes[i]]:
			out.append("X%sY%s" % ["%.4f" % p.x, "%.4f" % (doc.board_size.y - p.y)])
	out.append("T0")
	out.append("M30")
	return "\n".join(out) + "\n"

func bom() -> String:
	var groups := {}
	for c in doc.components:
		var key := "%s|%s" % [c["value"], c["fp"]]
		if not groups.has(key):
			groups[key] = []
		groups[key].append(String(c["ref"]))
	var out: Array[String] = ["Comment,Designator,Footprint,Quantity"]
	var keys := groups.keys()
	keys.sort()
	for k in keys:
		var refs: Array = groups[k]
		refs.sort_custom(func(a, b): return a.naturalnocasecmp_to(b) < 0)
		var parts := String(k).split("|")
		out.append("%s,\"%s\",%s,%d" % [_csv(parts[0]), ",".join(refs), _csv(parts[1]), refs.size()])
	return "\n".join(out) + "\n"

func placement() -> String:
	var out: Array[String] = ["Designator,Mid X,Mid Y,Layer,Rotation"]
	for c in doc.components:
		if not bool(Footprints.get_def(c["fp"]).get("smd", false)):
			continue
		var p: Vector2 = c["pos"]
		# Pick-and-place rotation is counter-clockwise; board rotation is clockwise on screen.
		out.append("%s,%.4fmm,%.4fmm,Top,%d" % [c["ref"], p.x, doc.board_size.y - p.y, posmod(-int(c["rot"]), 360)])
	return "\n".join(out) + "\n"

static func _csv(s: String) -> String:
	return "\"%s\"" % s.replace("\"", "\"\"") if s.contains(",") or s.contains("\"") else s

# ------------------------------------------------------------------ output --

## Every manufacturing file, keyed by file name.
func files(base: String) -> Dictionary:
	return {
		"%s-F_Cu.gtl" % base: copper("F"),
		"%s-B_Cu.gbl" % base: copper("B"),
		"%s-F_Mask.gts" % base: mask("F"),
		"%s-B_Mask.gbs" % base: mask("B"),
		"%s-F_Paste.gtp" % base: paste(),
		"%s-F_Silkscreen.gto" % base: silkscreen(),
		"%s-Edge_Cuts.gm1" % base: outline(),
		"%s-PTH.drl" % base: drill(),
		"%s-BOM.csv" % base: bom(),
		"%s-CPL.csv" % base: placement(),
	}

## Writes all files into `folder` plus `<base>-fabrication.zip`. Returns the
## zip path, or "" on failure.
func export_to(folder: String, base: String) -> String:
	DirAccess.make_dir_recursive_absolute(folder)
	var all := files(base)
	for name in all:
		var f := FileAccess.open(folder.path_join(name), FileAccess.WRITE)
		if f == null:
			return ""
		f.store_string(all[name])
		f.close()
	var zip_path := folder.path_join("%s-fabrication.zip" % base)
	var zip := ZIPPacker.new()
	if zip.open(zip_path) != OK:
		return ""
	for name in all:
		zip.start_file(name)
		zip.write_file(String(all[name]).to_utf8_buffer())
		zip.close_file()
	zip.close()
	return zip_path
