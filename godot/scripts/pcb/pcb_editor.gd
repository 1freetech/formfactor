extends Control
## FormFactor PCB: the application window. Builds the toolbar, footprint
## library, inspector, DRC panel and status bar around the board canvas, and
## owns file handling, undo/redo and fabrication export.

const Doc = preload("res://scripts/pcb/pcb_document.gd")
const Footprints = preload("res://scripts/pcb/pcb_footprints.gd")
const FabExport = preload("res://scripts/pcb/pcb_fab_export.gd")
const Canvas = preload("res://scripts/pcb/pcb_canvas.gd")
const AutoRoute = preload("res://scripts/pcb/pcb_autoroute.gd")
const Rules = preload("res://scripts/pcb/pcb_rules.gd")
const Lex = preload("res://scripts/pcb/pcb_lexicon.gd")
const LexPanel = preload("res://scripts/pcb/pcb_lexicon_panel.gd")

const APP_NAME := "FormFactor PCB"
const MAX_UNDO := 200

var doc = Doc.new()
var canvas
var file_path := ""
var dirty := false
var undo_stack: Array = []
var redo_stack: Array = []
var last_issues: Array = []

var _status: Label
var _library: ItemList
var _lib_ids: Array[String] = []
var _layer_btn: OptionButton
var _width_spin: SpinBox
var _grid_btn: OptionButton
var _board_w: SpinBox
var _board_h: SpinBox
var _tool_buttons := {}
var _inspector: VBoxContainer
var _drc_list: ItemList
var _drc_summary: Label
var _open_dialog: FileDialog
var _save_dialog: FileDialog
var _export_dialog: FileDialog
var _syncing := false
var _tabs: TabContainer
var _lexicon
var _preset_btn: OptionButton
var _drc_help: Button

func _ready() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	theme = _make_theme()
	_build_ui()
	load_example()
	await get_tree().process_frame
	canvas.fit_board()

# ===================================================================== UI ==

func _make_theme() -> Theme:
	var t := Theme.new()
	t.default_font_size = 14
	var panel := StyleBoxFlat.new()
	panel.bg_color = Color("1a1f25")
	t.set_stylebox("panel", "PanelContainer", panel)
	return t

func _button(parent: Node, text: String, tip: String, cb: Callable, toggle := false) -> Button:
	var b := Button.new()
	b.text = text
	b.tooltip_text = tip
	b.toggle_mode = toggle
	b.focus_mode = Control.FOCUS_NONE
	b.pressed.connect(cb)
	parent.add_child(b)
	return b

func _label(parent: Node, text: String) -> Label:
	var l := Label.new()
	l.text = text
	parent.add_child(l)
	return l

func _spin(parent: Node, lo: float, hi: float, step: float, value: float, suffix: String) -> SpinBox:
	var s := SpinBox.new()
	s.min_value = lo
	s.max_value = hi
	s.step = step
	s.value = value
	s.suffix = suffix
	s.custom_minimum_size.x = 92
	parent.add_child(s)
	return s

func _build_ui() -> void:
	var bg := PanelContainer.new()
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(bg)
	var root := VBoxContainer.new()
	bg.add_child(root)

	# --- the five-step path: everything a first board needs ---------------
	var steps := HBoxContainer.new()
	steps.add_theme_constant_override("separation", 8)
	root.add_child(steps)
	var step_defs := [
		["1  Place parts", "Pick a part in the library on the left, then click the board", func(): set_tool("place")],
		["2  Connect pads", "Click a pad, then the pad it should be wired to. No net names to type (C)", func(): set_tool("connect")],
		["3  Auto-route", "Draw all the copper traces for you", autoroute],
		["4  Check", "Run the design-rule check", run_drc],
		["5  Export for ordering", "Gerbers + drill + BOM + pick-and-place in one zip for any board house", func(): _export_dialog.popup_centered_ratio(0.6)],
	]
	for d in step_defs:
		var b := _button(steps, d[0], d[1], d[2])
		b.custom_minimum_size = Vector2(0, 38)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.add_theme_font_size_override("font_size", 16)

	# --- toolbar -----------------------------------------------------------
	var bar := HFlowContainer.new()
	bar.add_theme_constant_override("h_separation", 6)
	root.add_child(bar)
	_button(bar, "New", "New board (Ctrl+N)", new_document)
	_button(bar, "Open", "Open a .ffpcb board (Ctrl+O)", func(): _open_dialog.popup_centered_ratio(0.6))
	_button(bar, "Save", "Save (Ctrl+S)", save)
	_button(bar, "Save As", "Save under a new name (Ctrl+Shift+S)", func(): _save_dialog.popup_centered_ratio(0.6))
	_button(bar, "Export Fab Files", "Gerbers, drill, BOM and pick-and-place in a zip ready to upload to a board house (Ctrl+E)", func(): _export_dialog.popup_centered_ratio(0.6))
	bar.add_child(VSeparator.new())
	for t in [["select", "Select", "Select / move (S)"], ["place", "Place", "Place the footprint chosen in the library"], ["connect", "Connect", "Click pad to pad to wire them (C)"], ["trace", "Route", "Draw copper traces by hand (T)"], ["via", "Via", "Place vias (V)"]]:
		_tool_buttons[t[0]] = _button(bar, t[1], t[2], set_tool.bind(t[0]), true)
	bar.add_child(VSeparator.new())
	_label(bar, "Layer")
	_layer_btn = OptionButton.new()
	_layer_btn.add_item("F.Cu (top)")
	_layer_btn.add_item("B.Cu (bottom)")
	_layer_btn.focus_mode = Control.FOCUS_NONE
	_layer_btn.item_selected.connect(func(i): canvas.layer = "F" if i == 0 else "B"; canvas.queue_redraw())
	bar.add_child(_layer_btn)
	_label(bar, "Width")
	_width_spin = _spin(bar, 0.1, 5.0, 0.05, 0.25, " mm")
	_width_spin.value_changed.connect(func(v): canvas.trace_width = v)
	_label(bar, "Grid")
	_grid_btn = OptionButton.new()
	for g in [0.1, 0.25, 0.5, 1.0, 1.27, 2.54]:
		_grid_btn.add_item("%s mm" % str(g))
		_grid_btn.set_item_metadata(_grid_btn.item_count - 1, g)
	_grid_btn.select(2)
	_grid_btn.focus_mode = Control.FOCUS_NONE
	_grid_btn.item_selected.connect(func(i): canvas.grid = float(_grid_btn.get_item_metadata(i)); canvas.queue_redraw())
	bar.add_child(_grid_btn)
	bar.add_child(VSeparator.new())
	_label(bar, "Board")
	_board_w = _spin(bar, 5, 500, 0.5, 50, " mm")
	_label(bar, "x")
	_board_h = _spin(bar, 5, 500, 0.5, 40, " mm")
	_board_w.value_changed.connect(_on_board_size)
	_board_h.value_changed.connect(_on_board_size)
	bar.add_child(VSeparator.new())
	var rules_box := HBoxContainer.new()
	bar.add_child(rules_box)
	_label(rules_box, "Rules")
	_preset_btn = OptionButton.new()
	for n in Rules.preset_names():
		_preset_btn.add_item(n)
	_preset_btn.tooltip_text = "Manufacturing limits used by Check and Auto-route. Confirm against your board house."
	_preset_btn.focus_mode = Control.FOCUS_NONE
	_preset_btn.item_selected.connect(func(i): _edit(func(): doc.apply_preset(_preset_btn.get_item_text(i))); _status.text = "Rules: %s (clearance %.3f mm, min trace %.3f mm)" % [doc.preset, doc.rules["clearance"], doc.rules["min_width"]])
	rules_box.add_child(_preset_btn)
	bar.add_child(VSeparator.new())
	_button(bar, "Undo", "Undo (Ctrl+Z)", undo)
	_button(bar, "Redo", "Redo (Ctrl+Y)", redo)
	_button(bar, "Fit", "Fit the board in view (F)", func(): canvas.fit_board())
	_button(bar, "Run DRC", "Check the design rules", run_drc)
	_button(bar, "Auto-route", "Draw every missing connection automatically", autoroute)
	_button(bar, "Unroute all", "Remove every trace and via (parts and connections stay)", unroute_all)

	# --- body: library | canvas | inspector + DRC --------------------------
	var body := HSplitContainer.new()
	body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root.add_child(body)

	var left := VBoxContainer.new()
	left.custom_minimum_size.x = 250
	body.add_child(left)
	_label(left, "Footprint library  (double-click to place)")
	_library = ItemList.new()
	_library.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_lib_ids = Footprints.ids()
	for id in _lib_ids:
		_library.add_item(Footprints.get_def(id)["name"])
		_library.set_item_tooltip(_library.item_count - 1, id)
	_library.item_activated.connect(_on_library_pick)
	_library.item_selected.connect(_on_library_pick)
	left.add_child(_library)

	var mid := HSplitContainer.new()
	mid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body.add_child(mid)
	canvas = Canvas.new()
	canvas.doc = doc
	canvas.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	canvas.size_flags_vertical = Control.SIZE_EXPAND_FILL
	canvas.about_to_change.connect(_snapshot)
	canvas.changed.connect(_on_changed)
	canvas.selection_changed.connect(_refresh_inspector)
	canvas.status.connect(func(s): _status.text = s; _refresh_tools())
	mid.add_child(canvas)

	var right := VBoxContainer.new()
	right.custom_minimum_size.x = 320
	mid.add_child(right)
	_tabs = TabContainer.new()
	_tabs.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right.add_child(_tabs)
	var scroll := ScrollContainer.new()
	scroll.name = "Inspector"
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_tabs.add_child(scroll)
	_inspector = VBoxContainer.new()
	_inspector.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(_inspector)
	_lexicon = LexPanel.new()
	_lexicon.name = "Lexicon"
	_tabs.add_child(_lexicon)
	right.add_child(HSeparator.new())
	var drc_row := HBoxContainer.new()
	right.add_child(drc_row)
	_drc_summary = _label(drc_row, "Design rule check: not run yet")
	_drc_summary.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_drc_summary.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_drc_help = _button(drc_row, "What's this?", "Explain the selected issue in the Lexicon", _explain_issue)
	_drc_help.disabled = true
	_drc_list = ItemList.new()
	_drc_list.custom_minimum_size.y = 170
	_drc_list.item_selected.connect(_on_drc_pick)
	right.add_child(_drc_list)

	_status = Label.new()
	_status.text = "Ready"
	root.add_child(_status)

	# --- file dialogs --------------------------------------------------------
	_open_dialog = _dialog(FileDialog.FILE_MODE_OPEN_FILE, "Open board", ["*.ffpcb ; FormFactor PCB"])
	_open_dialog.file_selected.connect(open_path)
	_save_dialog = _dialog(FileDialog.FILE_MODE_SAVE_FILE, "Save board", ["*.ffpcb ; FormFactor PCB"])
	_save_dialog.file_selected.connect(save_path)
	_export_dialog = _dialog(FileDialog.FILE_MODE_OPEN_DIR, "Choose a folder for the fabrication files", [])
	_export_dialog.dir_selected.connect(export_fab)
	_refresh_tools()
	_refresh_inspector()

func _dialog(mode: FileDialog.FileMode, title: String, filters: Array) -> FileDialog:
	var d := FileDialog.new()
	d.file_mode = mode
	d.access = FileDialog.ACCESS_FILESYSTEM
	d.title = title
	d.use_native_dialog = true
	d.filters = PackedStringArray(filters)
	d.current_dir = OS.get_system_dir(OS.SYSTEM_DIR_DOCUMENTS)
	add_child(d)
	return d

# ============================================================ inspector ==

func _clear(node: Node) -> void:
	for c in node.get_children():
		node.remove_child(c)
		c.queue_free()

func _field(parent: Node, caption: String, value: String, on_commit: Callable) -> LineEdit:
	var row := HBoxContainer.new()
	parent.add_child(row)
	var l := _label(row, caption)
	l.custom_minimum_size.x = 90
	var e := LineEdit.new()
	e.text = value
	e.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	e.text_submitted.connect(func(_t): on_commit.call(e.text); e.release_focus())
	e.focus_exited.connect(func(): if e.text != value: on_commit.call(e.text))
	row.add_child(e)
	return e

func _refresh_inspector() -> void:
	if _inspector == null:
		return
	_clear(_inspector)
	var sel: Dictionary = canvas.selection
	if sel.is_empty():
		var st: Dictionary = doc.stats()
		var intro := _label(_inspector, "Follow the numbered steps across the top:\n1 Place parts   2 Connect pads   3 Auto-route\n4 Check   5 Export for ordering\n\nStuck on a word? Open the Lexicon tab.")
		intro.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_inspector.add_child(HSeparator.new())
		_label(_inspector, "Board  %.0f x %.0f mm  (%.1f cm2)" % [doc.board_size.x, doc.board_size.y, st["area_cm2"]])
		_label(_inspector, "%d parts, %d pads, %d nets" % [st["parts"], st["pads"], st["nets"]])
		_label(_inspector, "%d traces (%.1f mm), %d vias" % [st["traces"], st["length_mm"], st["vias"]])
		var done := _label(_inspector, "Routing: complete" if st["unrouted"] == 0 and st["nets"] > 0 else ("Routing: %d connection(s) left" % st["unrouted"] if st["nets"] > 0 else "Routing: no connections yet"))
		done.add_theme_color_override("font_color", Color("7fd6a8") if st["unrouted"] == 0 and st["nets"] > 0 else Color("e8c46a"))
		_label(_inspector, "Rules: %s" % doc.preset)
		return
	match String(sel["type"]):
		"comp":
			var c: Dictionary = doc.components[sel["index"]]
			var def := Footprints.get_def(c["fp"])
			_label(_inspector, "%s  -  %s" % [c["ref"], def.get("name", c["fp"])])
			_field(_inspector, "Reference", c["ref"], func(t): _edit(func(): c["ref"] = t.strip_edges().to_upper()))
			_field(_inspector, "Value", c["value"], func(t): _edit(func(): c["value"] = t.strip_edges()))
			var row := HBoxContainer.new()
			_inspector.add_child(row)
			_label(row, "Rotation %d deg" % int(c["rot"]))
			_button(row, "Rotate 90 (R)", "", func(): canvas.rotate_selection())
			_label(_inspector, "Position  X %.2f  Y %.2f mm" % [Vector2(c["pos"]).x, Vector2(c["pos"]).y])
			_inspector.add_child(HSeparator.new())
			_label(_inspector, "Pad nets  (type a name, e.g. GND, VCC)")
			for pad in Footprints.get_def(c["fp"])["pads"]:
				var pname := String(pad["name"])
				_field(_inspector, "Pad %s" % pname, String(c["nets"].get(pname, "")),
					func(t): _edit(func(): doc.set_pad_net(c["ref"], pname, t)))
			_button(_inspector, "Delete part", "", func(): canvas.delete_selection())
		"trace":
			var t: Dictionary = doc.traces[sel["index"]]
			var tlen := Vector2(t["a"]).distance_to(t["b"])
			_label(_inspector, "Trace on %s.Cu, %.2f mm long" % [t["layer"], tlen])
			var amps := Rules.trace_amps(float(t["width"]), 1.0, 10.0, true)
			var info := _label(_inspector, "Carries about %.2f A (1 oz, 10 C rise)\nResistance about %.1f milliohm" % [amps, Rules.trace_ohms(float(t["width"]), tlen) * 1000.0])
			info.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			_button(_inspector, "What's current capacity?", "", func(): open_lexicon("ampacity"))
			_field(_inspector, "Width (mm)", "%.2f" % float(t["width"]), func(v): if v.is_valid_float(): _edit(func(): t["width"] = maxf(0.05, v.to_float())))
			_button(_inspector, "Move to other layer", "", func(): _edit(func(): t["layer"] = "B" if t["layer"] == "F" else "F"))
			_button(_inspector, "Delete trace", "", func(): canvas.delete_selection())
		"via":
			var v: Dictionary = doc.vias[sel["index"]]
			_field(_inspector, "Pad (mm)", "%.2f" % float(v["size"]), func(s): if s.is_valid_float(): _edit(func(): v["size"] = s.to_float()))
			_field(_inspector, "Drill (mm)", "%.2f" % float(v["drill"]), func(s): if s.is_valid_float(): _edit(func(): v["drill"] = s.to_float()))
			_button(_inspector, "Delete via", "", func(): canvas.delete_selection())

## Applies an inspector edit as one undoable step.
func _edit(change: Callable) -> void:
	_snapshot()
	change.call()
	_on_changed()
	_refresh_inspector.call_deferred()

# ============================================================== actions ==

func set_tool(t: String) -> void:
	canvas.set_tool(t)
	_refresh_tools()

func _refresh_tools() -> void:
	for k in _tool_buttons:
		_tool_buttons[k].set_pressed_no_signal(k == canvas.tool)

func _on_library_pick(i: int) -> void:
	canvas.place_fp = _lib_ids[i]
	set_tool("place")

func _on_board_size(_v: float) -> void:
	if _syncing:
		return
	_snapshot()
	doc.board_size = Vector2(_board_w.value, _board_h.value)
	_on_changed()

func _snapshot() -> void:
	undo_stack.append(doc.to_dict())
	if undo_stack.size() > MAX_UNDO:
		undo_stack.pop_front()
	redo_stack.clear()

func _restore(state: Dictionary) -> void:
	doc.from_dict(state)
	canvas.select({})
	_on_changed()

func undo() -> void:
	if undo_stack.is_empty():
		return
	redo_stack.append(doc.to_dict())
	_restore(undo_stack.pop_back())
	_status.text = "Undo"

func redo() -> void:
	if redo_stack.is_empty():
		return
	undo_stack.append(doc.to_dict())
	_restore(redo_stack.pop_back())
	_status.text = "Redo"

func _on_changed() -> void:
	dirty = true
	if not canvas.drc_markers.is_empty():
		canvas.drc_markers = []
		_drc_list.clear()
		_drc_summary.text = "Design rule check: board changed, run again"
	_sync_controls()
	canvas.invalidate()
	_update_title()

func _sync_controls() -> void:
	_syncing = true
	_board_w.value = doc.board_size.x
	_board_h.value = doc.board_size.y
	_syncing = false
	for i in range(_preset_btn.item_count):
		if _preset_btn.get_item_text(i) == doc.preset:
			_preset_btn.select(i)
	if canvas.selection.get("type", "") != "comp" or _inspector.get_child_count() == 0:
		_refresh_inspector()

func _update_title() -> void:
	var name := file_path.get_file() if file_path != "" else "untitled.ffpcb"
	var title := "%s%s - %s %s" % ["*" if dirty else "", name, APP_NAME, ProjectSettings.get_setting("application/config/version", "")]
	if is_inside_tree() and DisplayServer.get_name() != "headless":
		get_window().title = title

func _reset(clear_history := true) -> void:
	if clear_history:
		undo_stack.clear()
		redo_stack.clear()
	canvas.select({})
	canvas.drc_markers = []
	_drc_list.clear()
	_drc_summary.text = "Design rule check: not run yet"
	_sync_controls()
	canvas.invalidate()
	canvas.fit_board()
	_update_title()

func new_document() -> void:
	doc.from_dict({"format": Doc.FILE_FORMAT, "board": [50, 40]})
	file_path = ""
	dirty = false
	_reset()
	_status.text = "New board. Pick a footprint from the library to start."

func open_path(path: String) -> bool:
	var fresh = Doc.new()
	if not fresh.load_file(path):
		_status.text = "Could not open %s (not a FormFactor PCB file)" % path
		return false
	doc.from_dict(fresh.to_dict())
	file_path = path
	dirty = false
	_reset()
	_status.text = "Opened %s" % path
	return true

func save() -> void:
	if file_path == "":
		_save_dialog.popup_centered_ratio(0.6)
	else:
		save_path(file_path)

func save_path(path: String) -> bool:
	if path.get_extension() != "ffpcb":
		path += ".ffpcb"
	var err: Error = doc.save(path)
	if err != OK:
		_status.text = "Save failed (%s)" % error_string(err)
		return false
	file_path = path
	dirty = false
	_update_title()
	_status.text = "Saved %s" % path
	return true

func export_fab(folder: String) -> String:
	var issues := run_drc()
	var base := file_path.get_file().get_basename() if file_path != "" else "board"
	var zip: String = FabExport.new(doc, str(ProjectSettings.get_setting("application/config/version", "2.0.0"))).export_to(folder, base)
	if zip == "":
		_status.text = "Export failed: could not write to %s" % folder
	else:
		var warn := "" if issues.is_empty() else "  (warning: %d DRC issue(s) - check before ordering)" % issues.size()
		_status.text = "Exported Gerbers, drill, BOM and CPL to %s%s" % [zip, warn]
		if DisplayServer.get_name() != "headless":
			OS.shell_show_in_file_manager(zip)
	return zip

func autoroute() -> Dictionary:
	if doc.ratsnest().is_empty():
		_status.text = "Nothing to route: every connection already has copper. Use Connect (step 2) to wire pads together first." if doc.traces.is_empty() else "Everything is already routed."
		return {"routed": 0, "failed": 0, "failed_nets": []}
	_snapshot()
	var result: Dictionary = AutoRoute.new(doc, maxf(canvas.trace_width, doc.rules["min_width"]), canvas.via_size, canvas.via_drill).route_all()
	_on_changed()
	if result["failed"] == 0:
		_status.text = "Auto-route finished: %d connection(s) routed. Next: 4 Check." % result["routed"]
	else:
		_status.text = "Auto-route: %d routed, %d could not fit (%s). Move parts apart or use a thinner width, then try again." % [result["routed"], result["failed"], ", ".join(result["failed_nets"])]
	return result

func unroute_all() -> void:
	if doc.traces.is_empty() and doc.vias.is_empty():
		return
	_snapshot()
	doc.clear_routing()
	_on_changed()
	_status.text = "Removed all traces and vias. Connections are kept as ratsnest lines; press Auto-route to redo them."

func run_drc() -> Array:
	last_issues = doc.run_drc()
	canvas.drc_markers = last_issues
	_drc_list.clear()
	for issue in last_issues:
		_drc_list.add_item("[%s] %s" % [issue["type"], issue["message"]])
	_drc_help.disabled = true
	_drc_summary.text = "Design rule check: %s" % ("passed - ready to export" if last_issues.is_empty() else "%d issue(s)" % last_issues.size())
	_status.text = "Check passed. Next: 5 Export for ordering." if last_issues.is_empty() else "Check found %d issue(s); click one in the list to jump to it." % last_issues.size()
	canvas.queue_redraw()
	return last_issues

func open_lexicon(id: String) -> void:
	_tabs.current_tab = 1
	_lexicon.show_term(id)

func _explain_issue() -> void:
	var sel := _drc_list.get_selected_items()
	if sel.is_empty() or sel[0] >= last_issues.size():
		return
	var term: Dictionary = Lex.for_issue(String(last_issues[sel[0]]["type"]))
	if not term.is_empty():
		open_lexicon(term["id"])

func _on_drc_pick(i: int) -> void:
	_drc_help.disabled = false
	var at: Vector2 = last_issues[i]["at"]
	canvas.pan = canvas.size * 0.5 - at * canvas.zoom
	canvas.queue_redraw()

func _shortcut_input(event: InputEvent) -> void:
	if not (event is InputEventKey and event.pressed and not event.echo):
		return
	if not (event.ctrl_pressed or event.meta_pressed):
		return
	match event.keycode:
		KEY_Z:
			if event.shift_pressed: redo()
			else: undo()
		KEY_Y: redo()
		KEY_S:
			if event.shift_pressed: _save_dialog.popup_centered_ratio(0.6)
			else: save()
		KEY_O: _open_dialog.popup_centered_ratio(0.6)
		KEY_N: new_document()
		KEY_E: _export_dialog.popup_centered_ratio(0.6)
		_: return
	get_viewport().set_input_as_handled()

# ============================================================== example ==

## A small, fully routed LED board so the first launch shows a real design.
func load_example() -> void:
	doc.from_dict(example_dict())
	file_path = ""
	dirty = false
	_reset()
	_status.text = "Example board loaded: a 5 mm-terminal LED indicator. Press New to start your own."

static func example_dict() -> Dictionary:
	var d = Doc.new()
	d.board_size = Vector2(45, 30)
	d.add_component("TerminalBlock_1x02_P5.08mm", Vector2(10, 15), 0, "J1", "Power In")
	d.add_component("R_0805_2012Metric", Vector2(22, 10), 0, "R1", "1k")
	d.add_component("LED_0805_2012Metric", Vector2(30, 10), 0, "D1", "Red")
	d.add_component("CP_Radial_D5.0mm_P2.00mm", Vector2(22, 22), 0, "C1", "10u")
	for p in [Vector2(4, 4), Vector2(41, 4), Vector2(4, 26), Vector2(41, 26)]:
		d.add_component("MountingHole_3.2mm_M3_Pad", p)
	for n in [["J1", "1", "VIN"], ["J1", "2", "GND"], ["R1", "1", "VIN"], ["R1", "2", "LED_A"],
			["D1", "1", "LED_A"], ["D1", "2", "GND"], ["C1", "1", "VIN"], ["C1", "2", "GND"]]:
		d.set_pad_net(n[0], n[1], n[2])
	var path := func(points: Array, width: float, layer: String):
		for i in range(points.size() - 1):
			d.add_trace(points[i], points[i + 1], width, layer)
	path.call([Vector2(7.46, 15), Vector2(7.46, 8), Vector2(21.0875, 8), Vector2(21.0875, 10)], 0.4, "F")
	path.call([Vector2(7.46, 15), Vector2(7.46, 22), Vector2(21, 22)], 0.4, "F")
	path.call([Vector2(22.9125, 10), Vector2(29.0625, 10)], 0.25, "F")
	path.call([Vector2(12.54, 15), Vector2(23, 15), Vector2(23, 22)], 0.4, "B")
	path.call([Vector2(23, 15), Vector2(30.9375, 15), Vector2(30.9375, 13)], 0.4, "B")
	d.add_via(Vector2(30.9375, 13))
	path.call([Vector2(30.9375, 13), Vector2(30.9375, 10)], 0.4, "F")
	return d.to_dict()
