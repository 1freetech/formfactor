extends RefCounted
## Plain-language PCB and CAD glossary. Each entry: id, term, category,
## short definition, a "so what" tip, and related ids. DRC issue types map to
## entries through ISSUE_TERMS so a check result can open its explanation.

const ISSUE_TERMS := {
	"clearance": "clearance", "width": "trace_width", "drill": "drill", "annular": "annular_ring",
	"short": "short", "edge": "edge_clearance", "unrouted": "ratsnest", "courtyard": "courtyard",
}

const ENTRIES := [
	{"id": "pcb", "term": "PCB", "cat": "Basics", "def": "Printed circuit board: a flat insulating sheet (usually FR-4 fibreglass) with copper paths that connect electronic parts.", "tip": "FormFactor designs a two-layer board: copper on the top (F.Cu) and bottom (B.Cu).", "see": ["layer", "trace", "pad"]},
	{"id": "footprint", "term": "Footprint", "cat": "Parts", "def": "The copper pad pattern, outline and silkscreen for one part. It must match the real part's pin spacing exactly.", "tip": "Pick a footprint that matches the package you will buy, for example 0805 for a 2.0 x 1.25 mm resistor.", "see": ["pad", "courtyard", "smd"]},
	{"id": "pad", "term": "Pad", "cat": "Parts", "def": "An exposed copper area a part pin is soldered to. Through-hole pads have a drilled hole, SMD pads sit on the surface.", "tip": "Click a pad with Connect to wire it to another pad.", "see": ["smd", "tht", "net"]},
	{"id": "smd", "term": "SMD", "cat": "Parts", "def": "Surface-mount device: a part soldered flat onto pads on one side, with no holes. Smaller and easier to assemble by machine.", "tip": "Only SMD parts appear in the pick-and-place (CPL) file.", "see": ["tht", "cpl"]},
	{"id": "tht", "term": "THT / through-hole", "cat": "Parts", "def": "Parts with leads that pass through drilled, plated holes and are soldered on the far side. Strong and easy to hand-solder.", "tip": "Good for connectors and anything that gets plugged in or pulled on.", "see": ["smd", "drill"]},
	{"id": "refdes", "term": "Reference designator", "cat": "Parts", "def": "The short label for a part on the board: R1, C3, U2, J1. The letter says the kind, the number tells parts of one kind apart.", "tip": "Select a part to rename it. Labels print on the silkscreen and appear in the BOM.", "see": ["silkscreen", "bom"]},
	{"id": "courtyard", "term": "Courtyard", "cat": "Parts", "def": "The keep-out rectangle around a part, leaving room for the part body and assembly tools.", "tip": "Two overlapping courtyards means two parts are too close. Move one.", "see": ["footprint"]},
	{"id": "net", "term": "Net", "cat": "Connections", "def": "A group of pads that must be electrically connected, such as every pad on GND.", "tip": "Connect pads by clicking them; FormFactor makes the net for you. Typing a name like GND also works.", "see": ["ratsnest", "trace"]},
	{"id": "ratsnest", "term": "Ratsnest", "cat": "Connections", "def": "Thin straight lines showing which pads still need copper. They disappear as you route.", "tip": "Press Auto-route to turn every ratsnest line into a trace.", "see": ["net", "trace"]},
	{"id": "trace", "term": "Trace (track)", "cat": "Connections", "def": "A strip of copper that carries current between pads. Its width sets how much current it can carry and how much it resists.", "tip": "Select a trace to see how many amps it can carry.", "see": ["trace_width", "ampacity"]},
	{"id": "trace_width", "term": "Trace width", "cat": "Rules", "def": "How wide a copper trace is. Too thin and the board house cannot make it reliably, or it overheats under load.", "tip": "Signals are fine at 0.25 mm. Power and ground use 0.4 mm or more; FormFactor widens them automatically.", "see": ["ampacity", "net_class"]},
	{"id": "ampacity", "term": "Current capacity", "cat": "Rules", "def": "How much current a trace can carry for a given temperature rise. FormFactor uses the IPC-2221 formula: I = k * dT^0.44 * A^0.725, with A the copper cross-section in square mils (k = 0.048 outer layers, 0.024 inner).", "tip": "Shown for 1 oz copper and a 10 C rise. Newer IPC-2152 data is less conservative; this is a safe estimate.", "see": ["copper_weight", "trace_width"]},
	{"id": "copper_weight", "term": "Copper weight", "cat": "Rules", "def": "Copper thickness in ounces per square foot. 1 oz is about 35 micrometres (1.378 mil) and is the common default.", "tip": "Thicker copper carries more current but costs more and needs wider spacing.", "see": ["ampacity"]},
	{"id": "net_class", "term": "Net class", "cat": "Rules", "def": "A group of nets that share design rules, such as 'power' with wider traces than 'signal'.", "tip": "Nets named GND, VCC, VIN, 5V, 3V3 and similar are treated as power by Auto-route.", "see": ["trace_width"]},
	{"id": "via", "term": "Via", "cat": "Connections", "def": "A plated hole that connects copper on the top layer to copper on the bottom layer.", "tip": "Press V while routing to drop a via and switch layer. Auto-route adds them when needed.", "see": ["annular_ring", "drill"]},
	{"id": "layer", "term": "Layer", "cat": "Basics", "def": "One level of copper. A two-layer board has F.Cu (top) and B.Cu (bottom), joined by vias and through-hole pads.", "tip": "Press L to switch the active routing layer. The inactive layer is drawn dimmer.", "see": ["via"]},
	{"id": "drill", "term": "Drill size", "cat": "Rules", "def": "The diameter of a hole. Board houses have a smallest drill they will make, and smaller holes cost more.", "tip": "0.3 mm is a safe via drill for ordinary two-layer boards.", "see": ["annular_ring", "via"]},
	{"id": "annular_ring", "term": "Annular ring", "cat": "Rules", "def": "The ring of copper left around a drilled hole: (pad diameter - drill) / 2. Too small and drill wander can break the connection.", "tip": "A 0.8 mm via with a 0.4 mm drill has a 0.2 mm ring.", "see": ["drill", "via"]},
	{"id": "clearance", "term": "Clearance", "cat": "Rules", "def": "The minimum air gap between copper of different nets. Closer than the board house can etch means a short, and higher voltages need more gap.", "tip": "Check flags any gap smaller than the rule. The Rules menu picks a preset.", "see": ["short", "creepage"]},
	{"id": "creepage", "term": "Creepage and voltage", "cat": "Rules", "def": "Higher voltages need bigger gaps. IPC-2221 asks roughly 0.1 mm below 30 V, about 0.6 mm for 50 to 150 V and about 1.25 mm for 150 to 300 V on outer layers.", "tip": "Mains voltage is dangerous; get a qualified review. Use the 'Higher voltage' preset as a starting point only.", "see": ["clearance"]},
	{"id": "edge_clearance", "term": "Edge clearance", "cat": "Rules", "def": "The distance copper must keep from the board edge so cutting and routing do not expose or damage it.", "tip": "0.3 mm is the default. Mounting holes can sit closer if they are only fixing screws.", "see": ["outline"]},
	{"id": "short", "term": "Short circuit", "cat": "Checks", "def": "Copper of two different nets touching, which joins them electrically.", "tip": "Check marks shorts first. Move or delete the trace that bridges them.", "see": ["clearance", "net"]},
	{"id": "drc", "term": "DRC", "cat": "Checks", "def": "Design rule check: software that compares your layout to the manufacturing limits and reports anything the board house could not build.", "tip": "Click a result to zoom to it. A board that passes DRC is ready to export.", "see": ["clearance", "annular_ring"]},
	{"id": "outline", "term": "Board outline", "cat": "Basics", "def": "The shape the board is cut to, drawn on its own layer (Edge.Cuts, the .gm1 file).", "tip": "Set the size with the Board boxes in the toolbar.", "see": ["edge_clearance"]},
	{"id": "silkscreen", "term": "Silkscreen", "cat": "Output", "def": "White ink printed on the board for labels and outlines. It never conducts.", "tip": "Reference designators and part outlines print on the top silk layer.", "see": ["refdes"]},
	{"id": "soldermask", "term": "Solder mask", "cat": "Output", "def": "The green coating over the copper with openings only where parts are soldered. It protects traces and stops solder bridges.", "tip": "Pads get a 0.05 mm bigger opening; vias are covered (tented).", "see": ["paste"]},
	{"id": "paste", "term": "Solder paste", "cat": "Output", "def": "Paste applied through a thin stencil to SMD pads before the parts are placed and oven-soldered (reflow).", "tip": "The paste layer is generated for SMD pads only.", "see": ["smd", "soldermask"]},
	{"id": "gerber", "term": "Gerber", "cat": "Output", "def": "The standard file format board houses read: one file per layer (copper, mask, silk, outline). FormFactor writes RS-274X with X2 attributes.", "tip": "Upload the exported zip. Preview it in any Gerber viewer first.", "see": ["excellon", "bom"]},
	{"id": "excellon", "term": "Excellon drill file", "cat": "Output", "def": "The text file listing every hole's position and size so the drill machine can make them.", "tip": "Exported as the -PTH.drl file inside the zip.", "see": ["gerber", "drill"]},
	{"id": "bom", "term": "BOM", "cat": "Output", "def": "Bill of materials: the list of every part, grouped by type, with quantities, for ordering components.", "tip": "Exported as -BOM.csv, grouped by value and footprint.", "see": ["cpl", "refdes"]},
	{"id": "cpl", "term": "CPL / pick-and-place", "cat": "Output", "def": "A file giving each SMD part's position, side and rotation so an assembly machine can place it.", "tip": "Exported as -CPL.csv. Only SMD parts are listed.", "see": ["smd", "bom"]},
	{"id": "fiducial", "term": "Fiducial", "cat": "Parts", "def": "A small bare-copper dot that assembly cameras use to line up the board.", "tip": "Not added automatically yet; place a small circular pad if your assembler needs them.", "see": ["cpl"]},
	{"id": "ground_plane", "term": "Ground plane / pour", "cat": "Basics", "def": "A large filled copper area, usually ground, that lowers noise and gives currents an easy return path.", "tip": "Not supported yet in FormFactor; route ground with wide traces for now.", "see": ["net_class"]},
	{"id": "stackup", "term": "Stackup", "cat": "Basics", "def": "The order and thickness of copper and insulating layers. A standard two-layer board is 1.6 mm thick with 1 oz copper.", "tip": "FormFactor assumes 1.6 mm FR-4 and 1 oz copper for its estimates.", "see": ["copper_weight"]},
]

static func by_id(id: String) -> Dictionary:
	for e in ENTRIES:
		if e["id"] == id:
			return e
	return {}

static func categories() -> Array:
	var out: Array = ["All"]
	for e in ENTRIES:
		if e["cat"] not in out:
			out.append(e["cat"])
	return out

## Entries whose term, definition or tip contain every word typed.
static func search(text: String, category := "All") -> Array:
	var words := text.strip_edges().to_lower().split(" ", false)
	var out := []
	for e in ENTRIES:
		if category != "All" and e["cat"] != category:
			continue
		var hay := ("%s %s %s %s" % [e["term"], e["cat"], e["def"], e["tip"]]).to_lower()
		var ok := true
		for w in words:
			if not hay.contains(w):
				ok = false
				break
		if ok:
			out.append(e)
	return out

static func for_issue(kind: String) -> Dictionary:
	return by_id(ISSUE_TERMS.get(kind, ""))
