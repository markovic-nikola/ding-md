package ding

// App state and everything that changes it: files, shortcuts, autosave and the unsaved-changes
// guard. Nothing here draws.

import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"

AUTOSAVE_AFTER :: 1.0 // seconds after the last edit
DISK_CHECK_EVERY :: 1.5
// In Split mode, the preview of a document longer than this (in bytes) waits for a pause in typing.
PREVIEW_WAITS_ABOVE :: 20_000
PREVIEW_PAUSE :: 0.3

Focus :: enum {
	Editor,
	Find,
	Replace,
	Preview, // where text was selected
	Control, // a button, which `ui.focus` names
}

Popup :: enum {
	None,
	File,
	View,
	Edit, // the text's own menu, where it was right-clicked
}

// Where the editor should scroll to.
Reveal :: enum {
	None,
	Caret, // just into view
	Match, // to the middle, unless it's in view already
	Heading, // near the top
}

// What to do once unsaved changes are saved or discarded.
Then_Kind :: enum {
	None,
	New,
	Open, // ask which file
	Open_File, // this one, as when it's dropped on the window
	Close,
}

Then :: struct {
	kind: Then_Kind,
	path: string, // Open_File's, owned
}

// What an editor layout was made from: when any of it changes, the layout is made again.
Layout_Key :: struct {
	serial, version: int,
	live:            bool,
	width, zoom:     f32,
	editing:         Range, // the lines showing their syntax, or -1
	lit:             Range, // the paragraph focus mode keeps bright, or -1
	pictures:        int,
}

Page_Key :: struct {
	serial, version: int,
	width, zoom:     f32,
	pictures:        int,
}

App :: struct {
	doc:             Document,
	serial:          int, // moves when another document takes this one's place
	settings:        Settings,
	focus:           Focus,
	resting:         Maybe(int), // a file just opened shows clean, with no caret, until this version is written in
	find:            Find,
	popup:           Popup,
	menu_at:         int, // the item the keyboard is on
	menu_place:      [2]f32, // where the text was right-clicked
	menu_word:       Range, // the misspelled word there, if any
	elsewhere:       bool, // another app opens Markdown files, as of the menus' last opening
	queued:          Command, // what a click asked for: done before the next frame is drawn
	pending:         Then, // waiting on the unsaved-changes question
	conflict:        bool, // the file changed on disk while it had unsaved changes here
	notice:          string,
	exporting:       ^Exporting, // on its thread
	exported:        string, // the file the last export wrote, while its notice shows
	dialog:          Maybe(Dialog),
	dialog_then:     Then, // to run after a save dialog
	seen_version:    int,
	autosave_due:    Maybe(f64),
	next_disk_check: f64,
	now:             f64, // as of the last tick
	preview_due:     f64, // when a waiting preview catches up
	preview_edit:    int, // the version of the document that set it
	preview_fresh:   bool, // no waiting: the mode or the document changed
	reveal:          Reveal,
	quit:            bool,
	dark:            bool,
	editor_scroll:   Scroll,
	preview_scroll:  Scroll,
	outline_scroll:  Scroll,
	text_w:          f32, // the editor's text column, set by the view
	page_h:          f32, // the editor pane's height, for Page Up and Down
	layout:          Layout,
	layout_key:      Layout_Key,
	layout_arena:    virtual.Arena,
	page:            Page,
	page_key:        Page_Key,
	page_arena:      virtual.Arena,
	page_selection:  [2]Page_Place, // where selecting in the preview began, and where it is now
	pictures:        Pictures,
	spelling:        []Range,
	spelling_key:    [3]int,
}

app_init :: proc(app: ^App, settings: Settings) {
	fonts_init()
	app.settings = settings
	for word in settings.words do spell_learn(word)
	app.doc = doc_make()
	app.find.query = doc_make()
	app.find.replacement = doc_make()
	app.seen_version = app.doc.version
	app.text_w = WIDTH_POINTS[settings.width]
	app.page_h = 600
}

app_title :: proc(app: ^App) -> string {
	return fmt.tprintf("%s%s — %s", "• " if app.doc.dirty else "", doc_name(&app.doc), APP_NAME)
}

set_doc :: proc(app: ^App, doc: Document) {
	doc_destroy(&app.doc)
	app.doc = doc
	app.serial += 1
	app.seen_version = doc.version
	app.autosave_due = nil
	app.conflict = false
	app.editor_scroll, app.preview_scroll = {}, {}
	set_notice(app, "")
	if app.find.open do find_close(app)
	app.focus = .Editor
	app.preview_fresh = true
}

set_notice :: proc(app: ^App, message: string) {
	fresh := strings.clone(message)
	delete(app.notice)
	app.notice = fresh
	delete(app.exported)
	app.exported = ""
}

set_mode :: proc(app: ^App, mode: Mode) {
	app.resting = nil
	app.settings.mode = mode
	app.focus = .Editor
	app.reveal = .Caret
	app.preview_fresh = true
}

zoom_step :: proc(app: ^App, step: int) {
	at := 2
	for z, i in ZOOMS {
		if abs(z - app.settings.zoom) < 0.01 do at = i
	}
	app.settings.zoom = 1 if step == 0 else ZOOMS[clamp(at + step, 0, len(ZOOMS) - 1)]
	app.reveal = .Caret
}

palette :: proc(app: ^App) -> Palette {
	return DARK if app.dark else LIGHT
}

// ---- Layouts -------------------------------------------------------------------------------

// The editor's text as it is set now. While the mouse is selecting, the lines showing their syntax
// stay as they were, so the text doesn't move under it.
editor_layout :: proc(app: ^App) -> ^Layout {
	text := doc_text(&app.doc)
	key := Layout_Key {
		serial  = app.serial,
		version = app.doc.version,
		live    = app.settings.mode == .Live,
		width   = app.text_w,
		zoom    = app.settings.zoom,
		editing = {-1, -1},
		lit     = {-1, -1},
	}
	if key.live do key.pictures = app.pictures.revision
	if key.live && writing(app) {
		selecting := ui.down && ui.active == EDITOR && key.serial == app.layout_key.serial && key.version == app.layout_key.version
		lo, hi := doc_sel(&app.doc)
		key.editing = app.layout_key.editing if selecting else {line_start(text, lo), line_end(text, hi)}
	}
	if app.settings.focus && writing(app) do key.lit = paragraph(text, app.doc.focus)
	if key == app.layout_key && len(app.layout.lines) > 0 do return &app.layout

	app.layout_key = key
	virtual.arena_free_all(&app.layout_arena)
	styles: []Style
	pictures: []Placed_Picture
	if key.live {
		styles = page_styles(text, app.doc.marks, key.editing if key.editing.lo >= 0 else nil)
		pictures = place_pictures(app, styles, key.width, key.editing)
	} else {
		styles = source_styles(text, app.doc.marks)
	}
	if key.lit.lo >= 0 {
		set_tone(styles[:key.lit.lo], .Dim)
		set_tone(styles[key.lit.hi:], .Dim)
	}
	type := live_type(key.zoom) if key.live else source_type(key.zoom)
	app.layout = layout_make(text, styles, type, key.width, virtual.arena_allocator(&app.layout_arena), pictures)
	return &app.layout
}

// Whether the caret is out in the document, ready to write.
writing :: proc(app: ^App) -> bool {
	return app.focus == .Editor && app.resting != app.doc.version
}

// The pictures Live mode shows, whose markup gives way to them on lines that aren't being edited.
@(private = "file")
place_pictures :: proc(app: ^App, styles: []Style, width: f32, editing: Range) -> []Placed_Picture {
	text := doc_text(&app.doc)
	out := make([dynamic]Placed_Picture, virtual.arena_allocator(&app.layout_arena))
	for m in app.doc.marks {
		if m.kind != .Image do continue
		picture, size := picture_get(app, text[m.lo:m.hi], width)
		if picture == nil do continue
		append(&out, Placed_Picture{at = m.hi, picture = picture, size = size})
		if editing.lo >= 0 && m.lo <= editing.hi && m.hi >= editing.lo do continue
		// Alone on its line, the line break before it goes too, so the picture takes the line's place.
		alone := m.lo > 0 && text[m.lo - 1] == '\n' && (m.hi == len(text) || text[m.hi] == '\n')
		add_flags(styles[m.lo - 1 if alone else m.lo:m.hi], {.Hidden})
	}
	return out[:]
}

@(private = "file")
picture_source :: proc(app: rawptr, markup: string, width: f32) -> (^Picture, [2]f32) {
	return picture_get((^App)(app), markup, width)
}

preview_page :: proc(app: ^App, width: f32) -> ^Page {
	key := Page_Key{app.serial, app.doc.version, width, app.settings.zoom, app.pictures.revision}
	held := app.page_key
	held.version = key.version
	if app.settings.mode == .Split && len(app.doc.buf) > PREVIEW_WAITS_ABOVE && held == key && !app.preview_fresh {
		if app.preview_edit != key.version do app.preview_edit, app.preview_due = key.version, app.now + PREVIEW_PAUSE
		if app.now < app.preview_due do return &app.page
	}
	app.preview_fresh = false
	if key != app.page_key {
		if key.serial != app.page_key.serial || key.version != app.page_key.version || key.pictures != app.page_key.pictures do app.page_selection = {}
		app.page_key = key
		virtual.arena_free_all(&app.page_arena)
		context.allocator = virtual.arena_allocator(&app.page_arena)
		app.page = page_make(doc_text(&app.doc), width, key.zoom, {picture_source, app})
	}
	return &app.page
}

// The misspelled words, checked again when the text or the dictionary changes.
misspelled :: proc(app: ^App) -> []Range {
	if !app.settings.spellcheck do return nil
	spell_start()
	key := [3]int{app.serial, app.doc.version, spell_revision()}
	if key[2] < 0 {
		wake(ui.now + 0.1) // still loading
		return nil
	}
	if key != app.spelling_key {
		app.spelling_key = key
		delete(app.spelling)
		text := doc_text(&app.doc)
		app.spelling = spell_check(text, unspelled(text, app.doc.marks), context.allocator)
	}
	return app.spelling
}

// ---- Actions: what menus and shortcuts share -----------------------------------------------

Action :: enum {
	None,
	New,
	Open,
	Open_Recent, // arg: its place in the recent list
	File_Menu,
	View_Menu,
	Save,
	Save_As,
	Export, // arg: an Export
	Make_Default,
	Close,
	Find,
	Replace,
	Find_Next,
	Find_Previous,
	Find_Close,
	Match_Case,
	Whole_Word,
	Replace_One,
	Replace_All,
	Outline,
	Jump, // arg: a heading's place in the outline
	Focus_Mode,
	Spelling,
	Zoom_In,
	Zoom_Out,
	Zoom_Reset,
	Set_Mode, // arg: a Mode
	Set_Width, // arg: a Width
	Format, // arg: a Format
	Save_Pending, // the answers to the questions in the bar
	Discard_Pending,
	Cancel_Pending,
	Keep_Mine,
	Take_Theirs,
	Open_Export,
	Dismiss_Notice,
	Cut, // the text's own menu
	Copy,
	Paste,
	Select_All,
	Suggestion, // arg: its place among the suggestions
	Add_Word,
}

Command :: struct {
	action: Action,
	arg:    int,
}

// Runs an action once this frame is drawn, so that nothing changes halfway through it.
later :: proc(app: ^App, action: Action, arg := 0) {
	app.queued = {action, arg}
}

Shift :: enum {
	No,
	Yes,
	Either,
}

Shortcut :: struct {
	letter: u8, // what the key types, or 0 to go by `key`
	key:    rl_Key,
	plain:  bool, // without Ctrl
	shift:  Shift,
	action: Action,
	arg:    int,
	label:  string,
}

SHORTCUTS := [?]Shortcut {
	{letter = 'n', action = .New, label = "Ctrl+N"},
	{letter = 'o', action = .Open, label = "Ctrl+O"},
	{letter = 'r', action = .File_Menu, label = "Ctrl+R"},
	{letter = 's', action = .Save, label = "Ctrl+S"},
	{letter = 's', shift = .Yes, action = .Save_As, label = "Ctrl+Shift+S"},
	{letter = 'w', action = .Close, label = "Ctrl+W"},
	{letter = 'q', action = .Close, label = "Ctrl+Q"},
	{letter = 'f', action = .Find, label = "Ctrl+F"},
	{letter = 'h', action = .Replace, label = "Ctrl+H"},
	{letter = 'g', action = .Find_Next, label = "Ctrl+G"},
	{letter = 'g', shift = .Yes, action = .Find_Previous, label = "Ctrl+Shift+G"},
	{letter = 'l', shift = .Yes, action = .Outline, label = "Ctrl+Shift+L"},
	{letter = 'f', shift = .Yes, action = .Focus_Mode, label = "Ctrl+Shift+F"},
	{key = .F7, plain = true, shift = .Either, action = .Spelling, label = "F7"},
	{key = .EQUAL, shift = .Either, action = .Zoom_In, label = "Ctrl+="},
	{key = .KP_ADD, shift = .Either, action = .Zoom_In, label = "Ctrl++"},
	{key = .MINUS, shift = .Either, action = .Zoom_Out, label = "Ctrl+-"},
	{key = .KP_SUBTRACT, shift = .Either, action = .Zoom_Out, label = "Ctrl+-"},
	{letter = '0', action = .Zoom_Reset, label = "Ctrl+0"},
	{letter = '1', action = .Set_Mode, arg = int(Mode.Write), label = "Ctrl+1"},
	{letter = '2', action = .Set_Mode, arg = int(Mode.Live), label = "Ctrl+2"},
	{letter = '3', action = .Set_Mode, arg = int(Mode.Split), label = "Ctrl+3"},
	{letter = '4', action = .Set_Mode, arg = int(Mode.Read), label = "Ctrl+4"},
}

shortcut_label :: proc(action: Action) -> string {
	for s in SHORTCUTS {
		if s.action == action do return s.label
	}
	return ""
}

run_action :: proc(app: ^App, action: Action, arg := 0) {
	if action == .None do return
	was_open := app.popup
	app.popup = .None
	switch action {
	case .None:
	case .New:
		request(app, {kind = .New})
	case .Open:
		request(app, {kind = .Open})
	case .Open_Recent:
		if arg < len(app.settings.recent) do request(app, {.Open_File, strings.clone(app.settings.recent[arg])})
	case .File_Menu:
		open_popup(app, .File)
	case .View_Menu:
		open_popup(app, .View)
	case .Save:
		save(app, {})
	case .Save_As:
		save_dialog(app, {})
	case .Export:
		format := Export(arg)
		start_dialog(app, .Export, fmt.tprintf("%s%s", doc_stem(&app.doc), EXPORT_EXTENSIONS[format]), format)
	case .Make_Default:
		if problem := make_default(); problem == "" {
			app.elsewhere = false
			set_notice(app, "Markdown files now open in " + APP_NAME + ".")
		} else {
			set_notice(app, fmt.tprintf("Couldn't make %s the default for Markdown: %s", APP_NAME, problem))
		}
	case .Close:
		request(app, {kind = .Close})
	case .Find:
		find_open(app, false)
	case .Replace:
		find_open(app, true)
	case .Find_Next:
		if app.find.open do find_step(app, 1)
	case .Find_Previous:
		if app.find.open do find_step(app, -1)
	case .Find_Close:
		find_close(app)
	case .Match_Case, .Whole_Word:
		if !app.find.open do return
		if action == .Match_Case do app.settings.match_case = !app.settings.match_case
		else do app.settings.whole_word = !app.settings.whole_word
		app.focus = .Find
		find_changed(app)
	case .Replace_One:
		replace_current(app)
	case .Replace_All:
		replace_all(app)
	case .Outline:
		app.settings.outline = !app.settings.outline
	case .Jump:
		jump_to_heading(app, arg)
	case .Focus_Mode:
		app.settings.focus = !app.settings.focus
	case .Spelling:
		app.settings.spellcheck = !app.settings.spellcheck
	case .Zoom_In:
		zoom_step(app, 1)
	case .Zoom_Out:
		zoom_step(app, -1)
	case .Zoom_Reset:
		zoom_step(app, 0)
	case .Set_Mode:
		set_mode(app, Mode(arg))
	case .Set_Width:
		app.settings.width = Width(arg)
	case .Format:
		apply_format(app, Format(arg))
	case .Save_Pending:
		save_and_continue(app)
	case .Discard_Pending:
		discard_and_continue(app)
	case .Cancel_Pending:
		cancel_pending(app)
	case .Keep_Mine:
		keep_mine(app)
	case .Take_Theirs:
		take_theirs(app)
	case .Open_Export:
		problem := open_with_desktop(app.exported)
		set_notice(app, "" if problem == "" else fmt.tprintf("Couldn't open %s: %s", app.exported, problem))
	case .Dismiss_Notice:
		set_notice(app, "")
	case .Cut:
		menu_edit(app, 'x')
	case .Copy:
		menu_edit(app, 'c')
	case .Paste:
		if app.focus != .Editor || !paste(app) do menu_edit(app, 'v')
	case .Select_All:
		menu_edit(app, 'a')
	case .Suggestion:
		suggestions := spell_suggest(doc_text(&app.doc)[app.menu_word.lo:app.menu_word.hi])
		if arg >= len(suggestions) do return
		end := app.menu_word.lo + len(suggestions[arg])
		doc_replace(&app.doc, app.menu_word.lo, app.menu_word.hi, suggestions[arg], {end, end})
	case .Add_Word:
		word := doc_text(&app.doc)[app.menu_word.lo:app.menu_word.hi]
		settings_add_word(&app.settings, word)
		spell_learn(word)
	}
	if was_open == .Edit && action != .Copy do app.reveal = .Caret
	#partial switch action {
	case .Outline, .Focus_Mode, .Spelling, .Zoom_In, .Zoom_Out, .Zoom_Reset, .Set_Width, .Match_Case, .Whole_Word, .Add_Word:
		settings_save(app.settings)
	}

	open_popup :: proc(app: ^App, popup: Popup) {
		app.popup, app.menu_at = popup, -1
		// Asked each time: another app may have taken Markdown over since.
		app.elsewhere = another_app_opens_markdown()
	}

	menu_edit :: proc(app: ^App, letter: u8) {
		d := focused_text(app)
		version := d.version
		edit_key(d, {letter = letter, ctrl = true}, single_line = d != &app.doc)
		if app.focus == .Find && d.version != version do find_changed(app)
	}
}

// The text box the keyboard is on; the document when it's on a button.
focused_text :: proc(app: ^App) -> ^Document {
	#partial switch app.focus {
	case .Find:
		return &app.find.query
	case .Replace:
		return &app.find.replacement
	}
	return &app.doc
}

apply_format :: proc(app: ^App, format: Format) {
	doc_apply(&app.doc, format_change(&app.doc, format))
	app.focus = .Editor
	app.reveal = .Caret
}

// Puts the caret at heading `i` and scrolls the editor and the preview to it.
jump_to_heading :: proc(app: ^App, i: int) {
	hs := headings(doc_text(&app.doc), app.doc.marks)
	if i >= len(hs) do return
	// The caret moves in every mode, so the outline marks the section and editing resumes there.
	doc_select(&app.doc, hs[i].words, hs[i].words)
	app.resting = nil
	if app.settings.mode != .Read {
		app.focus = .Editor
		app.reveal = .Heading
	}
	if i < len(app.page.headings) do app.preview_scroll.to = max(app.page.headings[i] + PANE_PAD_TOP + 2 - HEADING_MARGIN, 0)
}

// How far below the pane's top a heading jumped to comes to rest.
HEADING_MARGIN :: f32(24)

// ---- Keys ----------------------------------------------------------------------------------

app_key :: proc(app: ^App, k: Key_Press) {
	if k.key == .ESCAPE {
		if app.popup != .None do app.popup = .None
		else if app.find.open do find_close(app)
		else if app.focus == .Control || app.focus == .Preview do app.focus = .Editor
		return
	}
	for s in SHORTCUTS {
		if k.alt || s.plain == k.ctrl || s.shift != .Either && (s.shift == .Yes) != k.shift do continue
		if s.letter != 0 ? s.letter == k.letter : s.key == k.key {
			if s.action == .File_Menu && app.popup == .File do app.popup = .None
			else do run_action(app, s.action, s.arg)
			return
		}
	}
	if app.popup != .None do return // the menu reads its own keys
	if k.ctrl && !k.alt && app.settings.mode != .Read {
		for tool, format in TOOLS {
			if tool.letter == 0 || tool.letter != k.letter || tool.shift != k.shift do continue
			apply_format(app, format)
			return
		}
	}
	if k.alt && !k.ctrl && app.find.open && (k.letter == 'c' || k.letter == 'w') {
		run_action(app, .Match_Case if k.letter == 'c' else .Whole_Word)
		return
	}
	if k.key == .TAB && !k.ctrl && !k.alt {
		if app.focus == .Editor && app.settings.mode != .Read {
			if c, ok := tab_change(&app.doc, k.shift); ok {
				doc_apply(&app.doc, c)
				app.reveal = .Caret
				return
			}
		}
		move_focus(app, -1 if k.shift else 1)
		return
	}
	switch app.focus {
	case .Find, .Replace:
		if app.find.open {
			find_key(app, k)
			return
		}
	case .Control:
		control_key(app, k)
		return
	case .Preview:
		read_key(app, k)
		return
	case .Editor:
	}
	if app.settings.mode == .Read {
		read_key(app, k)
		return
	}
	editor_key(app, k)
}

app_type :: proc(app: ^App, typed: string) {
	if typed == "" || app.popup != .None do return
	switch app.focus {
	case .Control, .Preview:
	case .Editor:
		if app.settings.mode == .Read do return
		doc_insert(&app.doc, typed, .Typing)
		app.reveal = .Caret
	case .Find:
		doc_insert(&app.find.query, typed, .Typing)
		find_changed(app)
	case .Replace:
		doc_insert(&app.find.replacement, typed, .Typing)
	}
}

// Tab steps through the text boxes and buttons, in the order the window shows them.
@(private = "file")
move_focus :: proc(app: ^App, by: int) {
	if len(ui.order) == 0 do return
	here: Id
	switch app.focus {
	case .Editor, .Preview:
		here = EDITOR
	case .Find:
		here = FIND_FIELD
	case .Replace:
		here = REPLACE_FIELD
	case .Control:
		here = ui.focus
	}
	at, _ := slice.linear_search(ui.order[:], here)
	set_focus(app, ui.order[(at + by + len(ui.order)) %% len(ui.order)])
}

set_focus :: proc(app: ^App, to: Id) {
	switch to {
	case EDITOR:
		app.focus = .Editor
	case FIND_FIELD:
		app.focus = .Find
	case REPLACE_FIELD:
		app.focus = .Replace
	case:
		app.focus = .Control
		ui.focus = to
	}
}

// Return and Space press the button the keyboard is on; the arrows, Home and End move through the
// outline.
@(private = "file")
control_key :: proc(app: ^App, k: Key_Press) {
	if k.ctrl || k.alt || k.shift do return
	if k.key == .ENTER || k.key == .KP_ENTER || k.key == .SPACE {
		ui.fired = ui.focus
		return
	}
	last := len(headings(doc_text(&app.doc), app.doc.marks)) - 1
	for i in 0 ..= last {
		if outline_id(i) != ui.focus do continue
		#partial switch k.key {
		case .UP:
			ui.focus = outline_id(max(i - 1, 0))
		case .DOWN:
			ui.focus = outline_id(min(i + 1, last))
		case .HOME:
			ui.focus = outline_id(0)
		case .END:
			ui.focus = outline_id(last)
		}
		return
	}
}

@(private = "file")
find_key :: proc(app: ^App, k: Key_Press) {
	field := &app.find.query if app.focus == .Find else &app.find.replacement
	#partial switch k.key {
	case .ENTER, .KP_ENTER:
		if app.focus == .Find do find_step(app, -1 if k.shift else 1)
		else do replace_current(app)
		return
	case .HOME:
		doc_select(field, field.anchor if k.shift else 0, 0)
		return
	case .END:
		doc_select(field, field.anchor if k.shift else len(field.buf), len(field.buf))
		return
	}
	version := field.version
	edit_key(field, k, single_line = true)
	if app.focus == .Find && field.version != version do find_changed(app)
}

@(private = "file")
read_key :: proc(app: ^App, k: Key_Press) {
	if k.ctrl && k.letter == 'a' do app.page_selection = page_all(&app.page)
	if k.ctrl && k.letter == 'c' do copy_preview(app)
	s := &app.preview_scroll
	#partial switch k.key {
	case .UP:
		s.to -= 40
	case .DOWN:
		s.to += 40
	case .PAGE_UP:
		s.to -= app.page_h - 60
	case .PAGE_DOWN, .SPACE:
		s.to += app.page_h - 60
	case .HOME:
		s.to = 0
	case .END:
		s.to = max(f32) / 4 // the view stops it at the end
	}
}

copy_preview :: proc(app: ^App) {
	if copied := page_copy(&app.page, app.page_selection); copied != "" do clipboard_set(copied)
}

@(private = "file")
editor_key :: proc(app: ^App, k: Key_Press) {
	d := &app.doc
	app.resting = nil
	app.reveal = .Caret
	#partial switch k.key {
	case .ENTER, .KP_ENTER:
		if c, ok := return_change(d); ok && !k.shift && !k.ctrl do doc_apply(d, c)
		else do doc_insert(d, "\n")
		return
	case .UP:
		move_lines(app, -1, k.shift)
		return
	case .DOWN:
		move_lines(app, 1, k.shift)
		return
	case .PAGE_UP, .PAGE_DOWN:
		l := editor_layout(app)
		step := max(int(app.page_h / l.lines[0].h) - 2, 1)
		move_lines(app, -step if k.key == .PAGE_UP else step, k.shift)
		return
	case .HOME, .END:
		to: int
		if k.ctrl {
			to = 0 if k.key == .HOME else len(d.buf)
		} else {
			l := editor_layout(app)
			line := l.lines[layout_line(l, d.focus)]
			to = line.start if k.key == .HOME else prev_char(doc_text(d), line.end) if line.soft else line.end
		}
		doc_select(d, d.anchor if k.shift else to, to)
		return
	}
	if k.ctrl && k.letter == 'v' && paste(app) do return
	if (k.key == .LEFT || k.key == .RIGHT) && !k.ctrl && step_across(app, k) do return
	if !edit_key(d, k) do app.reveal = .None
}

// Left and Right go by what is drawn where words run both ways; false where they don't.
@(private = "file")
step_across :: proc(app: ^App, k: Key_Press) -> bool {
	d := &app.doc
	l := editor_layout(app)
	line := l.lines[layout_line(l, d.focus)]
	if !line.mixed do return false
	right := k.key == .RIGHT
	lo, hi := doc_sel(d)
	to: int
	if lo != hi && !k.shift && hi <= line.end && lo >= line.start {
		to = lo if (line_x(l, line, lo) > line_x(l, line, hi)) == right else hi
	} else {
		to = layout_step(l, d.focus, right)
	}
	doc_select(d, d.anchor if k.shift else to, to)
	return true
}

// Up and Down keep to the column they started from.
@(private = "file")
move_lines :: proc(app: ^App, by: int, extend: bool) {
	d := &app.doc
	l := editor_layout(app)
	here := layout_line(l, d.focus)
	x := d.goal_x.? or_else line_x(l, l.lines[here], d.focus)
	target := here + by
	to: int
	switch {
	case target < 0 && here == 0:
		to = 0
	case target >= len(l.lines) && here == len(l.lines) - 1:
		to = len(d.buf)
	case:
		to = line_byte(l, l.lines[clamp(target, 0, len(l.lines) - 1)], x)
	}
	doc_select(d, d.anchor if extend else to, to)
	d.goal_x = x
}

// ---- Pictures ------------------------------------------------------------------------------

// A paste into the editor: a picture or picture files go in as Markdown, and a web address pasted
// over words links them. False leaves the paste to the text box.
@(private = "file")
paste :: proc(app: ^App) -> bool {
	// Text comes first when a program offers both, as office programs do.
	pasted := clipboard_get()
	if pasted == "" {
		if png := clipboard_picture(); png != nil {
			paste_picture(app, png)
			return true
		}
	}
	if files := clipboard_files(pasted); len(files) > 0 {
		insert_pictures(app, files)
		return true
	}
	c := paste_link_change(&app.doc, pasted) or_return
	doc_apply(&app.doc, c)
	return true
}

// Saves a pasted picture beside the document and puts it in.
paste_picture :: proc(app: ^App, png: []u8) {
	if app.doc.path == "" {
		set_notice(app, "Save the document first: pasted pictures are saved in a folder beside it.")
		return
	}
	dir := pictures_dir(app)
	path := free_name(dir, "pasted", ".png")
	os.make_directory_all(dir)
	if err := os.write_entire_file(path, png); err != nil {
		set_notice(app, fmt.tprintf("Couldn't save the pasted picture: %s", os.error_string(err)))
		return
	}
	insert_pictures(app, {path})
}

// The folder pictures for this document go in.
@(private = "file")
pictures_dir :: proc(app: ^App) -> string {
	return fmt.tprintf("%s/images", filepath.dir(app.doc.path))
}

// Puts pictures in at the caret, each on its own line. One already inside the document's folder is
// linked where it is; others are copied into its `images` folder first, so the document keeps
// working when the folder moves. An untitled document links them in place.
insert_pictures :: proc(app: ^App, paths: []string) {
	folder := filepath.dir(app.doc.path) if app.doc.path != "" else ""
	lines := make([dynamic]string, context.temp_allocator)
	for path in paths {
		placed, err := filepath.abs(path, context.temp_allocator)
		if err != nil do placed = path
		if folder != "" && link_path(folder, placed) == placed {
			dir := pictures_dir(app)
			copied := free_name(dir, file_stem(placed), filepath.ext(placed))
			os.make_directory_all(dir)
			data, problem := os.read_entire_file(placed, context.temp_allocator)
			if problem == nil do problem = os.write_entire_file(copied, data)
			if problem != nil {
				set_notice(app, fmt.tprintf("Couldn't copy %s: %s", placed, os.error_string(problem)))
				continue
			}
			placed = copied
		}
		append(&lines, image_markup(file_stem(placed), link_path(folder, placed)))
	}
	if len(lines) == 0 do return
	doc_apply(&app.doc, insert_block(&app.doc, strings.join(lines[:], "\n", context.temp_allocator)))
	app.reveal = .Caret
	if app.settings.mode == .Read do set_mode(app, .Live)
}

// Files dropped on the window: pictures go in at the caret; otherwise the first Markdown file opens.
drop_files :: proc(app: ^App, paths: []string) {
	pictures := make([dynamic]string, context.temp_allocator)
	for path in paths do if is_image(path) do append(&pictures, path)
	if len(pictures) > 0 {
		insert_pictures(app, pictures[:])
		return
	}
	for path in paths {
		if !is_markdown(path) do continue
		request(app, {.Open_File, strings.clone(path)})
		return
	}
}

// ---- Files ---------------------------------------------------------------------------------

open_file :: proc(app: ^App, path: string) {
	full, err := filepath.abs(path, context.temp_allocator)
	if err != nil do full = path
	doc, problem := doc_load(full)
	if problem != "" {
		set_notice(app, fmt.tprintf("Couldn't open %s: %s", full, problem))
		return
	}
	set_doc(app, doc)
	app.resting = app.doc.version
	settings_add_recent(&app.settings, full)
	settings_save(app.settings)
}

// What a launch shows: `file`, else a draft a crash left behind, else the file open last time.
open_first :: proc(app: ^App, file: string) {
	last := strings.clone(app.settings.file, context.temp_allocator)
	if file != "" {
		open_file(app, file)
	} else if draft := draft_load(); draft != "" {
		set_doc(app, doc_make())
		doc_insert(&app.doc, draft)
		doc_forget_edits(&app.doc)
		doc_select(&app.doc, 0, 0)
		app.seen_version = app.doc.version
		set_notice(app, "Recovered the untitled document Ding had open when it last stopped unexpectedly.")
	} else if last != "" && os.is_file(last) {
		open_file(app, last)
	}
}

// Files opened or saved lately that still exist, except the one open now, by their place in the list.
recent_files :: proc(app: ^App) -> []int {
	out := make([dynamic]int, context.temp_allocator)
	for path, i in app.settings.recent do if path != app.doc.path && os.is_file(path) do append(&out, i)
	return out[:]
}

// Runs `then` now, or first asks about unsaved changes a named file can't save itself.
request :: proc(app: ^App, then: Then) {
	autosave(app)
	if app.doc.dirty do set_pending(app, then)
	else do run_then(app, then)
}

@(private = "file")
set_pending :: proc(app: ^App, then: Then) {
	delete(app.pending.path)
	app.pending = then
}

cancel_pending :: proc(app: ^App) {
	set_pending(app, {})
}

@(private = "file")
take_pending :: proc(app: ^App) -> Then {
	then := app.pending
	app.pending = {}
	return then
}

@(private = "file")
run_then :: proc(app: ^App, then: Then) {
	defer delete(then.path)
	switch then.kind {
	case .None:
	case .New:
		set_doc(app, doc_make())
		if app.settings.mode == .Read do set_mode(app, .Live)
	case .Open:
		start_dialog(app, .Open, fmt.tprintf("%s/", filepath.dir(app.doc.path)) if app.doc.path != "" else "")
	case .Open_File:
		open_file(app, then.path)
	case .Close:
		app.quit = true
	}
}

discard_and_continue :: proc(app: ^App) {
	if app.doc.path == "" do draft_keep("")
	run_then(app, take_pending(app))
}

save_and_continue :: proc(app: ^App) {
	save(app, take_pending(app))
}

// Saves a named file with unsaved changes, unless another program changed it too, and keeps an
// untitled one's text as a draft to recover.
autosave :: proc(app: ^App) {
	app.autosave_due = nil
	if app.doc.path == "" do draft_keep(doc_text(&app.doc) if app.doc.dirty else "")
	if app.doc.path != "" && app.doc.dirty && !found_conflict(app) do write(app, app.doc.path, {})
}

// Saves to the current file (or asks where), then runs `then` if that worked.
save :: proc(app: ^App, then: Then) {
	switch {
	case app.doc.path == "":
		save_dialog(app, then)
	case found_conflict(app):
		set_pending(app, then)
	case:
		write(app, app.doc.path, then)
	}
}

// Whether writing now would overwrite another program's changes; then the user chooses.
@(private = "file")
found_conflict :: proc(app: ^App) -> bool {
	app.conflict ||= doc_changed_on_disk(&app.doc)
	return app.conflict
}

keep_mine :: proc(app: ^App) {
	app.conflict = false
	write(app, app.doc.path, take_pending(app))
}

// Takes the file's version; undo brings this one back.
take_theirs :: proc(app: ^App) {
	reload(app)
	if !app.conflict do run_then(app, take_pending(app))
}

@(private = "file")
reload :: proc(app: ^App) {
	if problem := doc_reload(&app.doc); problem != "" {
		set_notice(app, fmt.tprintf("Couldn't reload %s: %s", doc_name(&app.doc), problem))
		return
	}
	app.conflict = false
	app.seen_version = app.doc.version
	app.preview_fresh = true
}

write :: proc(app: ^App, path: string, then: Then) {
	moved, was_untitled := path != app.doc.path, app.doc.path == ""
	if problem := doc_save(&app.doc, path); problem != "" {
		set_notice(app, fmt.tprintf("Couldn't save %s: %s", path, problem))
		delete(then.path)
		return
	}
	app.conflict = false
	set_notice(app, "")
	if was_untitled do draft_keep("")
	if moved {
		settings_add_recent(&app.settings, app.doc.path)
		settings_save(app.settings)
	}
	run_then(app, then)
}

save_dialog :: proc(app: ^App, then: Then) {
	if start_dialog(app, .Save, app.doc.path if app.doc.path != "" else "Untitled.md") {
		delete(app.dialog_then.path)
		app.dialog_then = then
	} else {
		delete(then.path)
	}
}

@(private = "file")
start_dialog :: proc(app: ^App, kind: Dialog_Kind, suggested: string, format := Export.HTML) -> bool {
	if app.dialog != nil do return false
	d, ok := dialog_start(kind, suggested, format)
	if ok do app.dialog = d
	else do set_notice(app, "The file dialog needs zenity. Install it, or start Ding with a file's name.")
	return ok
}

@(private = "file")
follow_dialog :: proc(app: ^App) -> bool {
	d, open := &app.dialog.?
	if !open do return false
	path, done := dialog_poll(d)
	if !done do return false
	kind := d.kind
	app.dialog = nil
	then := app.dialog_then
	app.dialog_then = {}
	if path == "" {
		delete(then.path)
		return true
	}
	switch kind {
	case .Open:
		request(app, {.Open_File, strings.clone(path)}) // the document may have changed meanwhile
	case .Save:
		write(app, path, then)
	case .Export:
		export_start(app, d.format, path)
	}
	return true
}

// Runs on every turn of the main loop: follows dialogs, saves after a pause in typing, and looks
// for changes other programs made. True when something changed on screen.
app_tick :: proc(app: ^App, now: f64) -> (changed: bool) {
	app.now = now
	if composing() do return // what stands in the text isn't settled yet
	changed = follow_dialog(app)
	changed |= export_follow(app)
	if app.settings.mode == .Split && app.page_key.version != app.doc.version && now >= app.preview_due do changed = true
	if app.doc.version != app.seen_version {
		app.seen_version = app.doc.version
		app.autosave_due = now + AUTOSAVE_AFTER
	}
	if due, waiting := app.autosave_due.?; waiting && now >= due {
		autosave(app)
		changed = true
	}
	if now >= app.next_disk_check {
		app.next_disk_check = now + DISK_CHECK_EVERY
		if !app.conflict && doc_changed_on_disk(&app.doc) {
			if app.doc.dirty do app.conflict = true
			else do reload(app)
			changed = true
		}
	}
	return
}
