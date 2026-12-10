extends SceneTree
## Headless check of FormFactor PCB: the editor scene loads, the example board
## passes DRC, editing/undo/save/open round-trips and fabrication export writes
## every Gerber, drill, BOM and CPL file into a zip.

const Doc = preload("res://scripts/pcb/pcb_document.gd")
const FabExport = preload("res://scripts/pcb/pcb_fab_export.gd")
const Footprints = preload("res://scripts/pcb/pcb_footprints.gd")

var failures := 0

func check(ok: bool, what: String) -> void:
	if ok:
		print("  ok   ", what)
	else:
		failures += 1
		push_error("FAIL " + what)
		print("  FAIL ", what)

func _initialize() -> void:
	_run.call_deferred()

func _run() -> void:
	print("FormFactor PCB validation")
	var out := OS.get_environment("PCB_OUT")
	if out == "":
		out = OS.get_user_data_dir().path_join("pcb_validate")
	DirAccess.make_dir_recursive_absolute(out)

	check(Footprints.ids().size() >= 18, "footprint library has %d footprints" % Footprints.ids().size())

	var editor = load("res://scenes/pcb_editor.tscn").instantiate()
	root.add_child(editor)
	await process_frame
	await process_frame
	check(editor.doc.components.size() == 8, "example board loads with 8 parts")
	var issues: Array = editor.run_drc()
	for i in issues:
		print("     drc: ", i["message"])
	check(issues.is_empty(), "example board passes DRC")
	check(editor.doc.ratsnest().is_empty(), "example board is fully routed")

	# Editing + undo/redo.
	var before: int = editor.doc.components.size()
	editor._snapshot()
	editor.doc.add_component("SOIC-8_3.9x4.9mm_P1.27mm", Vector2(35, 22))
	editor._on_changed()
	check(editor.doc.components.size() == before + 1, "place a part")
	check(String(editor.doc.components[-1]["ref"]) == "U1", "auto reference U1")
	editor.undo()
	check(editor.doc.components.size() == before, "undo removes it")
	editor.redo()
	check(editor.doc.components.size() == before + 1, "redo restores it")
	editor.undo()

	# DRC catches real faults.
	var bad = Doc.new()
	bad.from_dict(editor.doc.to_dict())
	bad.add_trace(Vector2(7.46, 15), Vector2(12.54, 15), 0.25, "F")   # VIN to GND
	check(_has(bad.run_drc(), "short"), "DRC flags a VIN-GND short")
	bad.from_dict(editor.doc.to_dict())
	bad.add_trace(Vector2(15, 26), Vector2(30, 26), 0.1, "F")
	check(_has(bad.run_drc(), "width"), "DRC flags a too-thin trace")
	bad.from_dict(editor.doc.to_dict())
	bad.add_component("R_0805_2012Metric", Vector2(22.5, 10.5))
	var bi := bad.run_drc()
	check(_has(bi, "courtyard"), "DRC flags overlapping parts")
	bad.from_dict(editor.doc.to_dict())
	bad.set_pad_net("D1", "2", "")
	bad.set_pad_net("D1", "1", "LED_K")
	check(_has(bad.run_drc(), "unrouted") or _has(bad.run_drc(), "short"), "DRC notices a net change")

	# Save / open round trip.
	var path := out.path_join("example.ffpcb")
	check(editor.save_path(path), "save .ffpcb")
	var snapshot := JSON.stringify(editor.doc.to_dict())
	editor.new_document()
	check(editor.doc.components.is_empty(), "new document is empty")
	check(editor.open_path(path), "open .ffpcb")
	check(JSON.stringify(editor.doc.to_dict()) == snapshot, "round trip is lossless")

	# Fabrication export.
	var zip: String = editor.export_fab(out)
	check(zip != "" and FileAccess.file_exists(zip), "export writes %s" % zip.get_file())
	var reader := ZIPReader.new()
	if reader.open(zip) == OK:
		var names := reader.get_files()
		check(names.size() == 10, "zip holds 10 files")
		for n in names:
			var text := reader.read_file(n).get_string_from_utf8()
			if n.ends_with(".drl"):
				check(text.begins_with("M48") and text.strip_edges().ends_with("M30"), "%s is Excellon" % n)
			elif n.ends_with(".csv"):
				check(text.count("\n") >= 2, "%s has rows" % n)
			else:
				check(text.contains("%FSLAX46Y46*%") and text.strip_edges().ends_with("M02*"), "%s is RS-274X" % n)
		reader.close()
	var fab := FabExport.new(editor.doc)
	check(fab.drill().count("T") >= 3, "drill file has several tool sizes")
	check(fab.bom().contains("J1") and fab.bom().contains("R1"), "BOM lists parts")
	check(fab.placement().contains("R1") and not fab.placement().contains("J1"), "CPL lists only SMD parts")

	var shot := OS.get_environment("PCB_SCREENSHOT")
	if shot != "" and DisplayServer.get_name() != "headless":
		editor.load_example()
		editor.canvas.select({"type": "comp", "index": 1})
		editor.run_drc()
		for _i in 6:
			await process_frame
		editor.canvas.fit_board()
		for _i in 4:
			await process_frame
		root.get_texture().get_image().save_png(shot)
		print("  screenshot ", shot)

	print("RESULT: %s (%d failure(s))" % ["PASS" if failures == 0 else "FAIL", failures])
	quit(1 if failures else 0)

func _has(issues: Array, kind: String) -> bool:
	for i in issues:
		if i["type"] == kind:
			return true
	return false
