package ding

// App state and everything that changes it: files, shortcuts, autosave and the unsaved-changes
// guard. Nothing here draws.

import "core:fmt"
import "core:mem/virtual"
import "core:path/filepath"
import "core:strings"

AUTOSAVE_AFTER :: 1.0 // seconds after the last edit
DISK_CHECK_EVERY :: 1.5

Focus :: enum {
	Editor,
	Find,
	Replace,
}

Popup :: enum {
	None,
	File,
	View,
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
}

Page_Key :: struct {
	serial, version: int,
	width, zoom:     f32,
}

App :: struct {
	doc:             Document,
	serial:          int, // moves when another document takes this one's place
	settings:        Settings,
	focus:           Focus,
	find:            Find,
	popup:           Popup,
	menu_at:         int, // the item the keyboard is on
	pending:         Then, // waiting on the unsaved-changes question
	conflict:        bool, // the file changed on disk while it had unsaved changes here
	notice:          string,
	dialog:          Maybe(Dialog),
	dialog_then:     Then, // to run after a save dialog
	seen_version:    int,
	autosave_due:    Maybe(f64),
	next_disk_check: f64,
	reveal:          bool, // scroll the caret into view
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
}

app_init :: proc(app: ^App, settings: Settings) {
	fonts_init()
	app.settings = settings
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
}

set_notice :: proc(app: ^App, message: string) {
	fresh := strings.clone(message)
	delete(app.notice)
	app.notice = fresh
}

set_mode :: proc(app: ^App, mode: Mode) {
	app.settings.mode = mode
	app.reveal = true
}

zoom_step :: proc(app: ^App, step: int) {
	at := 2
	for z, i in ZOOMS {
		if abs(z - app.settings.zoom) < 0.01 do at = i
	}
	app.settings.zoom = 1 if step == 0 else ZOOMS[clamp(at + step, 0, len(ZOOMS) - 1)]
	app.reveal = true
}

palette :: proc(app: ^App) -> Palette {
	switch app.settings.theme {
	case .Dark:
		return DARK
	case .Light:
		return LIGHT
	case .System:
	}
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
	if key.live && app.focus == .Editor {
		selecting := ui.down && ui.active == EDITOR && key.serial == app.layout_key.serial && key.version == app.layout_key.version
		lo, hi := doc_sel(&app.doc)
		key.editing = app.layout_key.editing if selecting else {line_start(text, lo), line_end(text, hi)}
	}
	if app.settings.focus && app.focus == .Editor do key.lit = paragraph(text, app.doc.focus)
	if key == app.layout_key && len(app.layout.lines) > 0 do return &app.layout

	app.layout_key = key
	virtual.arena_free_all(&app.layout_arena)
	styles: []Style
	if key.live {
		styles = page_styles(text, app.doc.marks, key.editing if key.editing.lo >= 0 else nil)
	} else {
		styles = source_styles(text, app.doc.marks)
	}
	if key.lit.lo >= 0 {
		set_tone(styles[:key.lit.lo], .Dim)
		set_tone(styles[key.lit.hi:], .Dim)
	}
	type := page_type(key.zoom) if key.live else source_type(key.zoom)
	app.layout = layout_make(text, styles, type, key.width, virtual.arena_allocator(&app.layout_arena))
	return &app.layout
}

preview_page :: proc(app: ^App, width: f32) -> ^Page {
	key := Page_Key{app.serial, app.doc.version, width, app.settings.zoom}
	if key != app.page_key {
		app.page_key = key
		virtual.arena_free_all(&app.page_arena)
		context.allocator = virtual.arena_allocator(&app.page_arena)
		app.page = page_make(doc_text(&app.doc), width, key.zoom)
	}
	return &app.page
}

// ---- Actions: what menus and shortcuts share -----------------------------------------------

Action :: enum {
	None,
	New,
	Open,
	Open_Recent, // arg: its place in the recent list
	Recent,
	Save,
	Save_As,
	Close,
	Find,
	Replace,
	Find_Next,
	Find_Previous,
	Outline,
	Focus_Mode,
	Zoom_In,
	Zoom_Out,
	Zoom_Reset,
	Set_Mode, // arg: a Mode
	Set_Width, // arg: a Width
	Set_Theme, // arg: a Theme
}

Shift :: enum {
	No,
	Yes,
	Either,
}

Shortcut :: struct {
	letter: u8, // what the key types, or 0 to go by `key`
	key:    rl_Key,
	shift:  Shift,
	action: Action,
	arg:    int,
	label:  string,
}

SHORTCUTS := [?]Shortcut {
	{letter = 'n', action = .New, label = "Ctrl+N"},
	{letter = 'o', action = .Open, label = "Ctrl+O"},
	{letter = 'r', action = .Recent, label = "Ctrl+R"},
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

// The formatting shortcuts; the toolbar holds the commands without one.
Format_Key :: struct {
	letter: u8,
	shift:  bool,
	format: Format,
}

FORMAT_KEYS := [?]Format_Key {
	{'b', false, .Bold},
	{'i', false, .Italic},
	{'x', true, .Strike},
	{'e', false, .Code},
	{'k', false, .Link},
}

run_action :: proc(app: ^App, action: Action, arg := 0) {
	app.popup = .None
	switch action {
	case .None:
	case .New:
		request(app, {kind = .New})
	case .Open:
		request(app, {kind = .Open})
	case .Open_Recent:
		if arg < len(app.settings.recent) do request(app, {.Open_File, strings.clone(app.settings.recent[arg])})
	case .Recent:
		app.popup, app.menu_at = .File, -1
	case .Save:
		save(app, {})
	case .Save_As:
		save_dialog(app, {})
	case .Close:
		request(app, {kind = .Close})
	case .Find:
		find_open(app, false)
	case .Replace:
		find_open(app, true)
	case .Find_Next:
		find_step(app, 1)
	case .Find_Previous:
		find_step(app, -1)
	case .Outline:
		app.settings.outline = !app.settings.outline
	case .Focus_Mode:
		app.settings.focus = !app.settings.focus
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
	case .Set_Theme:
		app.settings.theme = Theme(arg)
	}
}

apply_format :: proc(app: ^App, format: Format) {
	doc_apply(&app.doc, format_change(&app.doc, format))
	app.focus = .Editor
	app.reveal = true
}

// Puts the caret at heading `i` and scrolls the editor and the preview to it.
jump_to_heading :: proc(app: ^App, i: int) {
	hs := headings(doc_text(&app.doc), app.doc.marks)
	if i >= len(hs) do return
	doc_select(&app.doc, hs[i].words, hs[i].words)
	app.focus = .Editor
	l := editor_layout(app)
	app.editor_scroll.y = l.lines[layout_line(l, hs[i].words)].y
	if i < len(app.page.headings) do app.preview_scroll.y = app.page.headings[i]
}

// ---- Keys ----------------------------------------------------------------------------------

app_key :: proc(app: ^App, k: Key_Press) {
	if k.key == .ESCAPE {
		if app.popup != .None do app.popup = .None
		else if app.find.open do find_close(app)
		return
	}
	if app.popup != .None && !k.ctrl do return // the menu reads its own keys
	if k.ctrl && !k.alt {
		for s in SHORTCUTS {
			if s.shift != .Either && (s.shift == .Yes) != k.shift do continue
			if s.letter != 0 ? s.letter == k.letter : s.key == k.key {
				run_action(app, s.action, s.arg)
				return
			}
		}
	}
	if app.focus != .Editor && app.find.open {
		find_key(app, k)
		return
	}
	if app.settings.mode == .Read {
		read_key(app, k)
		return
	}
	if k.ctrl && !k.alt {
		for f in FORMAT_KEYS {
			if f.letter == k.letter && f.shift == k.shift {
				apply_format(app, f.format)
				return
			}
		}
	}
	editor_key(app, k)
}

app_type :: proc(app: ^App, typed: string) {
	if typed == "" || app.popup != .None do return
	switch app.focus {
	case .Editor:
		if app.settings.mode == .Read do return
		doc_insert(&app.doc, typed, .Typing)
		app.reveal = true
	case .Find:
		doc_insert(&app.find.query, typed, .Typing)
		find_changed(app)
	case .Replace:
		doc_insert(&app.find.replacement, typed, .Typing)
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
	case .TAB:
		if app.find.replacing do app.focus = .Replace if app.focus == .Find else .Find
		return
	case .HOME:
		doc_select(field, field.anchor if k.shift else 0, 0)
		return
	case .END:
		doc_select(field, field.anchor if k.shift else len(field.buf), len(field.buf))
		return
	}
	if k.alt && (k.letter == 'c' || k.letter == 'w') {
		if k.letter == 'c' do app.settings.match_case = !app.settings.match_case
		else do app.settings.whole_word = !app.settings.whole_word
		find_changed(app)
		return
	}
	version := field.version
	edit_key(field, k, single_line = true)
	if app.focus == .Find && field.version != version do find_changed(app)
}

@(private = "file")
read_key :: proc(app: ^App, k: Key_Press) {
	s := &app.preview_scroll
	#partial switch k.key {
	case .UP:
		s.y -= 40
	case .DOWN:
		s.y += 40
	case .PAGE_UP:
		s.y -= app.page_h - 60
	case .PAGE_DOWN, .SPACE:
		s.y += app.page_h - 60
	case .HOME:
		s.y = 0
	case .END:
		s.y = max(f32) / 4 // the view stops it at the end
	}
}

@(private = "file")
editor_key :: proc(app: ^App, k: Key_Press) {
	d := &app.doc
	app.reveal = true
	#partial switch k.key {
	case .ENTER, .KP_ENTER:
		if c, ok := return_change(d); ok && !k.shift && !k.ctrl do doc_apply(d, c)
		else do doc_insert(d, "\n")
		return
	case .TAB:
		if k.ctrl || k.alt do return
		if c, ok := tab_change(d, k.shift); ok do doc_apply(d, c)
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
			to = line.start if k.key == .HOME else prev_rune(doc_text(d), line.end) if line.soft else line.end
		}
		doc_select(d, d.anchor if k.shift else to, to)
		return
	}
	if k.ctrl && k.letter == 'v' {
		if c, ok := paste_link_change(d, clipboard_get()); ok {
			doc_apply(d, c)
			return
		}
	}
	if !edit_key(d, k) do app.reveal = false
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

// ---- Files ---------------------------------------------------------------------------------

open_file :: proc(app: ^App, path: string) {
	full, err := filepath.abs(path, context.temp_allocator)
	if err != nil do full = path
	doc, problem := doc_load(full)
	if problem != "" {
		set_notice(app, fmt.tprintf("Couldn't open %s: %s", home_relative(full), problem))
		return
	}
	set_doc(app, doc)
	settings_add_recent(&app.settings, full)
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
		start_dialog(app, .Open, filepath.dir(app.doc.path) if app.doc.path != "" else "")
	case .Open_File:
		open_file(app, then.path)
	case .Close:
		app.quit = true
	}
}

discard_and_continue :: proc(app: ^App) {
	run_then(app, take_pending(app))
}

save_and_continue :: proc(app: ^App) {
	save(app, take_pending(app))
}

// Saves a named file with unsaved changes, unless another program changed it too.
autosave :: proc(app: ^App) {
	app.autosave_due = nil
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
}

@(private = "file")
write :: proc(app: ^App, path: string, then: Then) {
	moved := path != app.doc.path
	if problem := doc_save(&app.doc, path); problem != "" {
		set_notice(app, fmt.tprintf("Couldn't save %s: %s", home_relative(path), problem))
		delete(then.path)
		return
	}
	app.conflict = false
	set_notice(app, "")
	if moved do settings_add_recent(&app.settings, app.doc.path)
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
start_dialog :: proc(app: ^App, kind: Dialog_Kind, suggested: string) -> bool {
	if app.dialog != nil do return false
	suggested := suggested
	if kind == .Open && suggested != "" do suggested = fmt.tprintf("%s/", suggested)
	d, ok := dialog_start(kind, suggested)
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
	} else if kind == .Open {
		request(app, {.Open_File, strings.clone(path)}) // the document may have changed meanwhile
	} else {
		write(app, path, then)
	}
	return true
}

// Runs on every turn of the main loop: follows dialogs, saves after a pause in typing, and looks
// for changes other programs made. True when something changed on screen.
app_tick :: proc(app: ^App, now: f64) -> (changed: bool) {
	changed = follow_dialog(app)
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
