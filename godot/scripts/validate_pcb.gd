extends SceneTree
## Headless check of FormFactor PCB: the editor scene loads, the example board
## passes DRC, editing/undo/save/open round-trips and fabrication export writes
## every Gerber, drill, BOM and CPL file into a zip.

const Doc = preload("res://scripts/pcb/pcb_document.gd")
const FabExport = preload("res://scripts/pcb/pcb_fab_export.gd")
const Footprints = preload("res://scripts/pcb/pcb_footprints.gd")
const Rules = preload("res://scripts/pcb/pcb_rules.gd")
const Lex = preload("res://scripts/pcb/pcb_lexicon.gd")

var failures := 0

func check(ok: bool, what: String) -> void:
	if ok:
		print("  ok   ", what)
	else:
		failures += 1
		push_error("FAIL " + what)
		print("  FAIL ", what)

func _initialize() -> void:
	# A script error inside an await chain would otherwise leave Godot idling.
	create_timer(240.0).timeout.connect(func(): print("RESULT: FAIL (timed out)"); quit(2))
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

	# The easy path: connect by clicking pads, then auto-route.
	editor.unroute_all()
	check(editor.doc.traces.is_empty() and editor.doc.ratsnest().size() == 5, "unroute leaves 5 ratsnest connections")
	var t0 := Time.get_ticks_msec()
	var res: Dictionary = editor.autoroute()
	print("     autoroute example: ", res, " in ", Time.get_ticks_msec() - t0, " ms")
	check(res["failed"] == 0 and editor.doc.ratsnest().is_empty(), "auto-route completes the example board")
	var ar_issues: Array = editor.run_drc()
	for i in ar_issues:
		print("     drc: ", i["message"])
	check(ar_issues.is_empty(), "auto-routed example passes DRC")
	editor.undo()
	check(editor.doc.traces.is_empty(), "undo reverts the auto-route")
	editor.load_example()

	editor.new_document()
	var d = editor.doc
	d.board_size = Vector2(40, 30)
	d.add_component("SOIC-8_3.9x4.9mm_P1.27mm", Vector2(20, 15))
	d.add_component("PinHeader_1x04_P2.54mm", Vector2(5, 15))
	d.add_component("C_0805_2012Metric", Vector2(20, 7))
	d.add_component("R_0805_2012Metric", Vector2(31, 12))
	d.add_component("R_0805_2012Metric", Vector2(31, 18))
	d.add_component("LED_0805_2012Metric", Vector2(31, 24))
	var joins := [["J1", "1", "U1", "8"], ["U1", "8", "C1", "1"], ["J1", "2", "U1", "4"], ["U1", "4", "C1", "2"],
		["J1", "3", "U1", "2"], ["J1", "4", "U1", "3"], ["U1", "5", "R1", "1"], ["R1", "2", "U1", "8"],
		["U1", "6", "R2", "1"], ["R2", "2", "D1", "1"], ["D1", "2", "J1", "2"]]
	for jn in joins:
		d.connect_pads(jn[0], jn[1], jn[2], jn[3])
	check(d.pad_net("C1", "2") == d.pad_net("D1", "2") and d.pad_net("J1", "1") != d.pad_net("J1", "2"), "connect tool builds nets without typing")
	d.set_pad_net("J1", "2", "GND")
	d.connect_pads("J1", "2", "U1", "4")
	check(d.pad_net("D1", "2") == "GND", "named net wins when nets merge")
	editor._on_changed()
	t0 = Time.get_ticks_msec()
	res = editor.autoroute()
	print("     autoroute SOIC board: ", res, " in ", Time.get_ticks_msec() - t0, " ms")
	check(res["failed"] == 0 and d.ratsnest().is_empty(), "auto-route completes an SOIC-8 board")
	ar_issues = editor.run_drc()
	for i in ar_issues:
		print("     drc: ", i["message"])
	check(ar_issues.is_empty(), "auto-routed SOIC board passes DRC")
	d.save(out.path_join("autorouted.ffpcb"))
	FabExport.new(d).export_to(out.path_join("autorouted"), "autorouted")
	editor.load_example()

	# Engineering helpers: IPC-2221 capacity, presets, net classes, lexicon.
	var amps := Rules.trace_amps(0.25)
	check(amps > 0.8 and amps < 0.95, "IPC-2221: 0.25 mm 1 oz outer trace carries %.2f A" % amps)
	check(absf(Rules.trace_amps(Rules.width_for_amps(2.0)) - 2.0) < 0.001, "width_for_amps inverts trace_amps")
	check(Rules.trace_amps(0.25, 1.0, 10.0, false) < amps * 0.55, "inner layers carry about half")
	check(Rules.is_power_net("GND") and Rules.is_power_net("+5V") and not Rules.is_power_net("LED_A"), "power net names recognised")
	var pd = Doc.new()
	check(pd.apply_preset("Fine (5 mil / 0.127 mm)") and absf(pd.rules["clearance"] - 0.127) < 1e-6, "rule preset applies")
	check(not pd.apply_preset("nonsense"), "unknown preset rejected")
	pd.from_dict(JSON.parse_string(JSON.stringify(pd.to_dict())))
	check(pd.preset == "Fine (5 mil / 0.127 mm)", "preset survives save/load")
	var st: Dictionary = editor.doc.stats()
	check(st["parts"] == 8 and st["nets"] == 3 and st["unrouted"] == 0, "board stats: %s" % str(st))
	check(Lex.search("annular").size() >= 1 and Lex.search("annular")[0]["id"] == "annular_ring", "lexicon search finds annular ring")
	check(Lex.search("zzzz-nothing").is_empty(), "lexicon search can come up empty")
	var broken_links := 0
	for e in Lex.ENTRIES:
		for sid in e["see"]:
			if Lex.by_id(sid).is_empty():
				broken_links += 1
				print("     broken see-also: ", e["id"], " -> ", sid)
	check(broken_links == 0, "every lexicon cross-reference resolves (%d entries)" % Lex.ENTRIES.size())
	for kind in Lex.ISSUE_TERMS:
		check(not Lex.for_issue(kind).is_empty(), "DRC issue '%s' links to a lexicon entry" % kind)
	editor.open_lexicon("via")
	check(editor._lexicon.current_id == "via" and editor._tabs.current_tab == 1, "editor opens the Lexicon tab at a term")
	# Power nets route wider than signals.
	editor.unroute_all()
	editor.autoroute()
	var gnd_w := 0.0
	var sig_w := 99.0
	for t in editor.doc.traces:
		sig_w = minf(sig_w, float(t["width"]))
		gnd_w = maxf(gnd_w, float(t["width"]))
	check(gnd_w >= 0.4 - 1e-6 and sig_w <= 0.26, "auto-route widens power nets (%.2f) but keeps signals (%.2f)" % [gnd_w, sig_w])
	check(editor.run_drc().is_empty(), "power-width routing still passes DRC")
	editor.load_example()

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
		editor.canvas.select({"type": "trace", "index": 0})
		editor.open_lexicon("annular_ring")
		for _i in 6:
			await process_frame
		root.get_texture().get_image().save_png(shot.replace(".png", "-lexicon.png"))

	print("RESULT: %s (%d failure(s))" % ["PASS" if failures == 0 else "FAIL", failures])
	quit(1 if failures else 0)

func _has(issues: Array, kind: String) -> bool:
	for i in issues:
		if i["type"] == kind:
			return true
	return false
