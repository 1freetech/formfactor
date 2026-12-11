extends VBoxContainer
## Searchable glossary widget. Embed it anywhere; call show_term(id) to jump
## to an entry (the editor does this from DRC results and from "See also").

const Lex = preload("res://scripts/pcb/pcb_lexicon.gd")

var _search: LineEdit
var _cat: OptionButton
var _list: ItemList
var _detail: RichTextLabel
var _shown: Array = []
var current_id := ""

func _ready() -> void:
	add_theme_constant_override("separation", 4)
	_search = LineEdit.new()
	_search.placeholder_text = "Search terms: via, clearance, gerber..."
	_search.clear_button_enabled = true
	_search.text_changed.connect(func(_t): refresh())
	add_child(_search)
	_cat = OptionButton.new()
	for c in Lex.categories():
		_cat.add_item(c)
	_cat.focus_mode = Control.FOCUS_NONE
	_cat.item_selected.connect(func(_i): refresh())
	add_child(_cat)
	_list = ItemList.new()
	_list.custom_minimum_size.y = 120
	_list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_list.item_selected.connect(func(i): _show(_shown[i]["id"], false))
	add_child(_list)
	_detail = RichTextLabel.new()
	_detail.bbcode_enabled = true
	_detail.fit_content = false
	_detail.custom_minimum_size.y = 190
	_detail.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_detail.meta_clicked.connect(func(meta): show_term(String(meta)))
	add_child(_detail)
	refresh()
	_show("pcb", false)

func refresh() -> void:
	_shown = Lex.search(_search.text, _cat.get_item_text(_cat.selected))
	_list.clear()
	for e in _shown:
		_list.add_item(e["term"])
	if _shown.is_empty():
		_detail.text = "No matching term. Try a shorter word."

## Jumps to an entry, clearing any filter that would hide it.
func show_term(id: String) -> void:
	if Lex.by_id(id).is_empty():
		return
	_search.text = ""
	_cat.select(0)
	refresh()
	_show(id, true)

func _show(id: String, select_row: bool) -> void:
	var e := Lex.by_id(id)
	if e.is_empty():
		return
	current_id = id
	if select_row:
		for i in range(_shown.size()):
			if _shown[i]["id"] == id:
				_list.select(i)
				_list.ensure_current_is_visible()
	var see := []
	for s in e.get("see", []):
		var related := Lex.by_id(s)
		if not related.is_empty():
			see.append("[url=%s]%s[/url]" % [s, related["term"]])
	_detail.text = "[b][font_size=17]%s[/font_size][/b]  [color=#8a9aa8]%s[/color]\n\n%s\n\n[color=#7fd6a8][b]In FormFactor:[/b] %s[/color]\n\n[color=#8a9aa8]See also:[/color] %s" % [
		e["term"], e["cat"], e["def"], e["tip"], ", ".join(see)]
