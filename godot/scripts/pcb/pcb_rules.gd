extends RefCounted
## Manufacturing rule presets, net classes and trace current capacity.
##
## Preset numbers are conservative readings of published two-layer limits from
## board houses (for example JLCPCB lists 5 mil / 0.127 mm minimum trace and
## space, 0.13 mm annular ring at 1 oz, 0.2 mm minimum PTH drill) with margin
## added; always confirm against your fabricator's current capability page.

const PRESETS := {
	"Safe default": {"clearance": 0.2, "min_width": 0.15, "min_drill": 0.3, "min_annular": 0.13, "edge_clearance": 0.3},
	"Fab 2-layer standard": {"clearance": 0.15, "min_width": 0.15, "min_drill": 0.3, "min_annular": 0.15, "edge_clearance": 0.3},
	"Fine (5 mil / 0.127 mm)": {"clearance": 0.127, "min_width": 0.127, "min_drill": 0.2, "min_annular": 0.13, "edge_clearance": 0.3},
	"Higher voltage (~50-150 V)": {"clearance": 0.6, "min_width": 0.2, "min_drill": 0.3, "min_annular": 0.15, "edge_clearance": 0.5},
}
const DEFAULT_PRESET := "Safe default"

const COPPER_MIL_PER_OZ := 1.378
const MM_PER_MIL := 0.0254
const POWER_NAMES := ["GND", "AGND", "DGND", "VSS", "VCC", "VDD", "VIN", "VBUS", "VBAT", "VOUT", "3V3", "5V", "12V", "+5V", "+3V3", "+12V"]
const POWER_WIDTH := 0.4

static func preset_names() -> Array:
	return PRESETS.keys()

static func is_power_net(net: String) -> bool:
	var n := net.strip_edges().to_upper()
	return n in POWER_NAMES or n.begins_with("+") or n.begins_with("V+") or n.begins_with("-")

## Wider copper for power and ground, the width the user picked otherwise.
static func net_width(net: String, default_width: float) -> float:
	return maxf(default_width, POWER_WIDTH) if is_power_net(net) else default_width

## IPC-2221 current capacity, I = k * dT^0.44 * A^0.725 with A in square mils.
## k = 0.048 for outer layers, 0.024 for inner layers. Returns amps.
static func trace_amps(width_mm: float, copper_oz := 1.0, rise_c := 10.0, external := true) -> float:
	var area_mil2 := (width_mm / MM_PER_MIL) * copper_oz * COPPER_MIL_PER_OZ
	var k := 0.048 if external else 0.024
	return k * pow(rise_c, 0.44) * pow(area_mil2, 0.725)

## The inverse: width in mm needed to carry `amps` at the given rise.
static func width_for_amps(amps: float, copper_oz := 1.0, rise_c := 10.0, external := true) -> float:
	var k := 0.048 if external else 0.024
	var area_mil2 := pow(amps / (k * pow(rise_c, 0.44)), 1.0 / 0.725)
	return area_mil2 / (copper_oz * COPPER_MIL_PER_OZ) * MM_PER_MIL

## Copper resistance of a trace in ohms (1 oz copper, 20 C: 0.017 ohm mm^2/m).
static func trace_ohms(width_mm: float, length_mm: float, copper_oz := 1.0) -> float:
	var thickness_mm := copper_oz * COPPER_MIL_PER_OZ * MM_PER_MIL
	return 0.0172e-3 * length_mm / (width_mm * thickness_mm) * 1.0
