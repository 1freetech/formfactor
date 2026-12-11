extends RefCounted
## FormFactor PCB footprint library.
##
## Pad sizes and positions follow the nominal land patterns used by the common
## open-source KiCad footprint library (IPC-7351 based) for the same package
## names. Units are millimetres, Y grows downward (board view), origin at the
## footprint centre. Always confirm a land pattern against your part's
## datasheet before ordering boards.

const SHAPE_RECT := "rect"
const SHAPE_CIRCLE := "circle"
const SHAPE_OVAL := "oval"

static var _cache: Dictionary = {}

static func ids() -> Array[String]:
	_build()
	var out: Array[String] = []
	for id in _cache:
		out.append(id)
	return out

static func get_def(id: String) -> Dictionary:
	_build()
	return _cache.get(id, {})

static func _pad(name: String, at: Vector2, size: Vector2, shape: String, drill := 0.0) -> Dictionary:
	return {"name": name, "at": at, "size": size, "shape": shape, "drill": drill}

static func _box(half: Vector2) -> Array:
	var a := Vector2(-half.x, -half.y)
	var b := Vector2(half.x, -half.y)
	var c := Vector2(half.x, half.y)
	var d := Vector2(-half.x, half.y)
	return [[a, b], [b, c], [c, d], [d, a]]

static func _add(id: String, name: String, prefix: String, value: String, pads: Array, silk: Array, courtyard: Vector2, smd: bool) -> void:
	_cache[id] = {
		"id": id, "name": name, "prefix": prefix, "value": value,
		"pads": pads, "silk": silk, "courtyard": courtyard, "smd": smd,
	}

static func _chip(id: String, name: String, prefix: String, value: String, x: float, pad: Vector2, body: Vector2) -> void:
	var half := body * 0.5
	# Silk only above and below the body so it never prints on the pads.
	var silk := [
		[Vector2(-half.x * 0.2, -half.y - 0.12), Vector2(half.x * 0.2, -half.y - 0.12)],
		[Vector2(-half.x * 0.2, half.y + 0.12), Vector2(half.x * 0.2, half.y + 0.12)],
	]
	_add(id, name, prefix, value,
		[_pad("1", Vector2(-x, 0), pad, SHAPE_RECT), _pad("2", Vector2(x, 0), pad, SHAPE_RECT)],
		silk, Vector2(x + pad.x * 0.5 + 0.25, maxf(half.y, pad.y * 0.5) + 0.25), true)

static func _header(count: int) -> void:
	var pads := []
	var top := -float(count - 1) * 2.54 * 0.5
	for i in range(count):
		pads.append(_pad(str(i + 1), Vector2(0, top + i * 2.54), Vector2(1.7, 1.7), SHAPE_RECT if i == 0 else SHAPE_CIRCLE, 1.0))
	var half := Vector2(1.33, float(count) * 1.27 + 0.06)
	_add("PinHeader_1x%02d_P2.54mm" % count, "Pin Header 1x%d (2.54 mm)" % count, "J", "Conn_01x%02d" % count,
		pads, _box(half), half + Vector2(0.25, 0.25), false)

static func _build() -> void:
	if not _cache.is_empty():
		return
	_chip("R_0603_1608Metric", "Resistor 0603", "R", "10k", 0.825, Vector2(0.8, 0.95), Vector2(1.6, 0.8))
	_chip("R_0805_2012Metric", "Resistor 0805", "R", "10k", 0.9125, Vector2(1.025, 1.4), Vector2(2.0, 1.25))
	_chip("R_1206_3216Metric", "Resistor 1206", "R", "1k", 1.4625, Vector2(1.125, 1.75), Vector2(3.2, 1.6))
	_chip("C_0603_1608Metric", "Capacitor 0603", "C", "100n", 0.775, Vector2(0.9, 0.95), Vector2(1.6, 0.8))
	_chip("C_0805_2012Metric", "Capacitor 0805", "C", "1u", 0.95, Vector2(1.0, 1.45), Vector2(2.0, 1.25))
	_chip("LED_0805_2012Metric", "LED 0805", "D", "LED", 0.9375, Vector2(0.975, 1.4), Vector2(2.0, 1.25))

	# SOT-23: pin 1 and 2 on the left, pin 3 on the right.
	_add("SOT-23", "SOT-23 (transistor / regulator)", "Q", "SOT-23", [
		_pad("1", Vector2(-0.9375, -0.95), Vector2(1.475, 0.6), SHAPE_RECT),
		_pad("2", Vector2(-0.9375, 0.95), Vector2(1.475, 0.6), SHAPE_RECT),
		_pad("3", Vector2(0.9375, 0.0), Vector2(1.475, 0.6), SHAPE_RECT),
	], [[Vector2(-0.76, -1.56), Vector2(0.76, -1.56)], [Vector2(-0.76, 1.56), Vector2(0.76, 1.56)],
		[Vector2(0.76, -1.56), Vector2(0.76, -0.65)], [Vector2(0.76, 0.65), Vector2(0.76, 1.56)]],
		Vector2(1.93, 1.75), true)

	# SOIC-8, 3.9 mm body, 1.27 mm pitch. Pins 1-4 down the left, 5-8 up the right.
	var soic := []
	for i in range(4):
		soic.append(_pad(str(i + 1), Vector2(-2.475, -1.905 + i * 1.27), Vector2(1.95, 0.6), SHAPE_RECT))
	for i in range(4):
		soic.append(_pad(str(i + 5), Vector2(2.475, 1.905 - i * 1.27), Vector2(1.95, 0.6), SHAPE_RECT))
	_add("SOIC-8_3.9x4.9mm_P1.27mm", "SOIC-8 (IC)", "U", "SOIC-8", soic,
		[[Vector2(-1.95, -2.56), Vector2(1.95, -2.56)], [Vector2(-1.95, 2.56), Vector2(1.95, 2.56)],
		 [Vector2(-3.45, -2.6), Vector2(-3.0, -2.6)]], Vector2(3.7, 2.7), true)

	# DIP-8, 7.62 mm row spacing.
	var dip := []
	for i in range(4):
		dip.append(_pad(str(i + 1), Vector2(-3.81, -3.81 + i * 2.54), Vector2(1.6, 1.6), SHAPE_RECT if i == 0 else SHAPE_CIRCLE, 0.8))
	for i in range(4):
		dip.append(_pad(str(i + 5), Vector2(3.81, 3.81 - i * 2.54), Vector2(1.6, 1.6), SHAPE_CIRCLE, 0.8))
	_add("DIP-8_W7.62mm", "DIP-8 (through-hole IC)", "U", "DIP-8", dip,
		_box(Vector2(2.6, 5.08)) + [[Vector2(-0.6, -5.08), Vector2(0.0, -4.4)], [Vector2(0.0, -4.4), Vector2(0.6, -5.08)]],
		Vector2(4.9, 5.4), false)

	for count in [2, 3, 4, 6, 8]:
		_header(count)

	_add("LED_D5.0mm", "LED 5 mm (through-hole)", "D", "LED", [
		_pad("1", Vector2(-1.27, 0), Vector2(1.8, 1.8), SHAPE_RECT, 0.9),
		_pad("2", Vector2(1.27, 0), Vector2(1.8, 1.8), SHAPE_CIRCLE, 0.9),
	], _box(Vector2(2.9, 2.9)), Vector2(3.15, 3.15), false)

	_add("CP_Radial_D5.0mm_P2.00mm", "Electrolytic Cap 5 mm (radial)", "C", "10u", [
		_pad("1", Vector2(-1.0, 0), Vector2(1.6, 1.6), SHAPE_RECT, 0.8),
		_pad("2", Vector2(1.0, 0), Vector2(1.6, 1.6), SHAPE_CIRCLE, 0.8),
	], _box(Vector2(2.62, 2.62)) + [[Vector2(-2.2, -1.8), Vector2(-1.6, -1.8)], [Vector2(-1.9, -2.1), Vector2(-1.9, -1.5)]],
		Vector2(2.9, 2.9), false)

	_add("TO-220-3_Vertical", "TO-220 (vertical)", "Q", "TO-220", [
		_pad("1", Vector2(-2.54, 0), Vector2(1.905, 2.0), SHAPE_RECT, 1.1),
		_pad("2", Vector2(0, 0), Vector2(1.905, 2.0), SHAPE_OVAL, 1.1),
		_pad("3", Vector2(2.54, 0), Vector2(1.905, 2.0), SHAPE_OVAL, 1.1),
	], _box(Vector2(5.2, 1.6)) + [[Vector2(-5.2, -0.5), Vector2(5.2, -0.5)]], Vector2(5.45, 1.85), false)

	_add("TerminalBlock_1x02_P5.08mm", "Screw Terminal 2-pin (5.08 mm)", "J", "Screw_Terminal_01x02", [
		_pad("1", Vector2(-2.54, 0), Vector2(2.6, 2.6), SHAPE_RECT, 1.3),
		_pad("2", Vector2(2.54, 0), Vector2(2.6, 2.6), SHAPE_CIRCLE, 1.3),
	], _box(Vector2(5.1, 4.1)), Vector2(5.35, 4.35), false)

	_add("MountingHole_2.2mm_M2_Pad", "Mounting Hole M2 (small)", "H", "MountingHole", [
		_pad("1", Vector2.ZERO, Vector2(3.8, 3.8), SHAPE_CIRCLE, 2.2),
	], [], Vector2(2.0, 2.0), false)

	_add("MountingHole_3.2mm_M3_Pad", "Mounting Hole M3 (large)", "H", "MountingHole", [
		_pad("1", Vector2.ZERO, Vector2(6.0, 6.0), SHAPE_CIRCLE, 3.2),
	], [], Vector2(3.25, 3.25), false)

## Pads of a placed footprint in board coordinates. Rotation is limited to
## multiples of 90 degrees so every pad stays axis-aligned for Gerber output.
static func world_pads(def: Dictionary, pos: Vector2, rot: int) -> Array:
	var out := []
	for raw in def.get("pads", []):
		var p: Dictionary = raw
		var size: Vector2 = p["size"]
		if rot % 180 != 0:
			size = Vector2(size.y, size.x)
		out.append({
			"name": p["name"], "at": pos + rotate(p["at"], rot), "size": size,
			"shape": p["shape"], "drill": p["drill"],
		})
	return out

static func rotate(v: Vector2, rot: int) -> Vector2:
	match posmod(rot, 360):
		90: return Vector2(-v.y, v.x)
		180: return Vector2(-v.x, -v.y)
		270: return Vector2(v.y, -v.x)
	return v
