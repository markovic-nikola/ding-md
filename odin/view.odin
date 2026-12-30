package ding

// The window: a header, any question or find bar, then the editor (as source or live), the
// preview, or both, and a quiet word count along the bottom.

import "core:fmt"
import "core:path/filepath"
import rl "vendor:raylib"

HEADER_H :: f32(48)
BAR_H :: f32(44)
STATUS_H :: f32(30)
TOOLBAR_H :: f32(36)
OUTLINE_W :: f32(232)
PANE_PAD_X :: f32(40)
PANE_PAD_TOP :: f32(20)
PANE_PAD_BOTTOM :: f32(48)
MODE_SLOT :: f32(52)
EDITOR :: "editor"

Panes :: struct {
	bar, find, outline, toolbar, editor, preview: Rect, // zero width when not shown
}

// The widest a pane's column runs, its padding included.
measure :: proc(app: ^App) -> f32 {
	return WIDTH_POINTS[app.settings.width] * app.settings.zoom + 2 * PANE_PAD_X
}

@(private = "file")
column :: proc(app: ^App, pane: Rect) -> (x, w: f32) {
	full := min(pane.width, measure(app))
	return pane.x + (pane.width - full) / 2 + PANE_PAD_X, max(full - 2 * PANE_PAD_X, 60)
}

panes :: proc(app: ^App, w, h: f32) -> (out: Panes) {
	y := HEADER_H
	if app.conflict || app.pending.kind != .None || app.notice != "" {
		out.bar = {0, y, w, BAR_H}
		y += BAR_H
	}
	if app.find.open {
		out.find = {0, y, w, BAR_H}
		y += BAR_H
	}
	body := Rect{0, y, w, max(h - y - STATUS_H, 40)}
	if app.settings.outline {
		out.outline = {body.x, body.y, OUTLINE_W, body.height}
		body.x += OUTLINE_W + 1
		body.width -= OUTLINE_W + 1
	}
	switch app.settings.mode {
	case .Write:
		out.editor = body
	case .Live:
		out.toolbar = {body.x, body.y, body.width, TOOLBAR_H}
		out.editor = {body.x, body.y + TOOLBAR_H, body.width, body.height - TOOLBAR_H}
	case .Split:
		half := (body.width - 1) / 2
		out.editor = {body.x, body.y, half, body.height}
		out.preview = {body.x + half + 1, body.y, half, body.height}
	case .Read:
		out.preview = body
	}
	if out.editor.width > 0 {
		_, app.text_w = column(app, out.editor)
		app.page_h = out.editor.height
	} else {
		app.page_h = out.preview.height
	}
	return
}

// One frame: answers the keys, then draws the window, `w` by `h` points, answering the mouse.
frame :: proc(app: ^App, w, h: f32) {
	ui.pointer = .DEFAULT
	ui.blocked = app.popup != .None
	menu_open := app.popup
	panes(app, w, h)
	app_type(app, string(ui.typed[:]))
	for k in ui.keys do app_key(app, k)
	at := panes(app, w, h)

	p := palette(app)
	rl.ClearBackground(p.paper)
	if at.editor.width > 0 do draw_editor(app, at.editor, p)
	if at.preview.width > 0 do draw_preview(app, at.preview, p)
	if app.settings.mode == .Split do fill_rect({at.preview.x - 1, at.preview.y, 1, at.preview.height}, p.rule)
	if at.toolbar.width > 0 do draw_toolbar(app, at.toolbar, p)
	if at.outline.width > 0 do draw_outline(app, at.outline, p)
	if at.find.width > 0 do draw_find(app, at.find, p)
	if at.bar.width > 0 do draw_bar(app, at.bar, p)
	draw_status(app, {0, h - STATUS_H, w, STATUS_H}, p)
	anchors := draw_header(app, w, p)
	// A menu answers from the frame after it opens, so the click that opened it doesn't close it.
	if app.popup != .None {
		ui.blocked = false
		draw_menu(app, anchors, w, h, menu_open == app.popup, p)
	}
	if !ui.down do ui.active = ""
	rl.SetMouseCursor(ui.pointer)
}

// ---- Header --------------------------------------------------------------------------------

@(private = "file")
draw_header :: proc(app: ^App, w: f32, p: Palette) -> (anchors: [Popup]f32) {
	cy := HEADER_H / 2
	modes_x := w - 12 - 4 * MODE_SLOT
	view_w := 8 + text_width("View", .Medium, CHROME) + 9 + 6 + 8
	view_x := modes_x - 8 - view_w

	name := doc_name(&app.doc)
	name_w := min(text_width(name, .Medium, CHROME), view_x - 80)
	anchors[.File], anchors[.View] = 12, view_x
	if button("file-button", {12, 9, name_w + 8 + 9 + 6 + 8, 30}, p) do toggle_popup(app, .File)
	draw_text_fit(name, 20, cy, name_w, .Medium, CHROME, p.ink)
	chevron(20 + name_w + 9, cy, p.graphite)
	if app.doc.dirty do fill_circle(20 + name_w + 34, cy, 3, p.brass)

	if button("view-button", {view_x, 9, view_w, 30}, p) do toggle_popup(app, .View)
	chevron(draw_text("View", view_x + 8, cy, .Medium, CHROME, p.graphite) + 9, cy, p.graphite)

	labels := [Mode]string{.Write = "Write", .Live = "Live", .Split = "Split", .Read = "Read"}
	for label, mode in labels {
		r := Rect{modes_x + f32(mode) * MODE_SLOT, 9, MODE_SLOT, 30}
		on := app.settings.mode == mode
		if text_button(label, label, r, p.ink if on else p.graphite, p) do set_mode(app, mode)
		if on do fill_rect({r.x + (MODE_SLOT - 14) / 2, 39, 14, 2}, p.brass)
	}
	return
}

@(private = "file")
toggle_popup :: proc(app: ^App, popup: Popup) {
	app.popup = .None if app.popup == popup else popup
	app.menu_at = -1
}

// ---- Menus ---------------------------------------------------------------------------------

@(private = "file")
Item :: struct {
	label, detail, keys: string,
	action:              Action,
	arg:                 int,
	kind:                enum {
		Item,
		Label,
		Separator,
	},
	checked:             bool,
}

@(private = "file")
menu_items :: proc(app: ^App) -> []Item {
	items := make([dynamic]Item, context.temp_allocator)
	action :: proc(label: string, action: Action, checked := false, detail := "") -> Item {
		return {label = label, action = action, keys = shortcut_label(action), checked = checked, detail = detail}
	}
	o := &app.settings
	#partial switch app.popup {
	case .File:
		heading := len(items)
		append(&items, Item{label = "No recent files yet", kind = .Label})
		for path, i in o.recent {
			if path == app.doc.path do continue
			items[heading].label = "Recent"
			append(&items, Item{label = filepath.base(path), detail = home_relative(filepath.dir(path)), action = .Open_Recent, arg = i})
		}
		append(&items, Item{kind = .Separator})
		append(&items, action("Open…", .Open), action("New", .New), action("Save as…", .Save_As))
	case .View:
		append(&items, action("Outline", .Outline, o.outline), action("Focus on the paragraph", .Focus_Mode, o.focus))
		append(&items, Item{kind = .Separator})
		append(&items, action("Bigger text", .Zoom_In), action("Smaller text", .Zoom_Out))
		append(&items, action("Actual size", .Zoom_Reset, detail = fmt.tprintf("Now %.0f%%", o.zoom * 100)))
		append(&items, Item{kind = .Separator}, Item{label = "Line width", kind = .Label})
		for width in Width {
			append(&items, Item{label = fmt.tprint(width), action = .Set_Width, arg = int(width), checked = o.width == width})
		}
		append(&items, Item{kind = .Separator}, Item{label = "Theme", kind = .Label})
		for theme in Theme {
			append(&items, Item{label = fmt.tprint(theme), action = .Set_Theme, arg = int(theme), checked = o.theme == theme})
		}
	}
	append(&items, Item{kind = .Separator}, Item{label = fmt.tprintf("%s %s in Odin", APP_NAME, app_version()), kind = .Label})
	return items[:]
}

@(private = "file")
draw_menu :: proc(app: ^App, anchors: [Popup]f32, w, h: f32, answers: bool, p: Palette) {
	items := menu_items(app)
	item_height :: proc(i: Item) -> f32 {
		switch i.kind {
		case .Item:
			return 42 if i.detail != "" else 30
		case .Label:
			return 26
		case .Separator:
			return 9
		}
		return 0
	}
	height: f32 = 12
	for i in items do height += item_height(i)
	width: f32 = 300 if app.popup == .File else 290
	r := Rect{clamp(anchors[app.popup], 8, max(w - width - 8, 8)), 42, width, height}
	fill_round({r.x, r.y + 3, r.width, r.height + 1}, 9, {0, 0, 0, 24})
	fill_round({r.x - 1, r.y - 1, r.width + 2, r.height + 2}, 9, p.rule)
	fill_round(r, 8, p.paper)

	step := 0
	enter := false
	if answers {
		for k in ui.keys {
			#partial switch k.key {
			case .DOWN:
				step = 1
			case .UP:
				step = -1
			case .ENTER, .KP_ENTER:
				enter = true
			}
		}
	}
	if step != 0 {
		at := app.menu_at
		if at < 0 && step < 0 do at = 0
		for _ in items {
			at = (at + step + len(items)) % len(items)
			if items[at].kind == .Item do break
		}
		app.menu_at = at
	}

	chosen := -1
	y := r.y + 6
	for item, i in items {
		ih := item_height(item)
		row := Rect{r.x + 6, y, r.width - 12, ih}
		y += ih
		switch item.kind {
		case .Separator:
			fill_rect({r.x, row.y + 4, r.width, 1}, p.rule)
			continue
		case .Label:
			draw_text(item.label, row.x + 10, row.y + ih / 2, .Regular, QUIET, p.graphite)
			continue
		case .Item:
		}
		if inside(row) {
			ui.pointer = .POINTING_HAND
			if rl.GetMouseDelta() != {} do app.menu_at = i
			if answers && ui.released do chosen = i
		}
		if app.menu_at == i do fill_round(row, 5, p.hover)
		if app.menu_at == i && enter do chosen = i
		text_x := row.x + 10
		if app.popup == .View {
			if item.checked {
				stroke_line(text_x, row.y + ih / 2, text_x + 3, row.y + ih / 2 + 3, 1.4, p.brass)
				stroke_line(text_x + 3, row.y + ih / 2 + 3, text_x + 9, row.y + ih / 2 - 4, 1.4, p.brass)
			}
			text_x += 20
		}
		room := row.x + row.width - 10 - text_x - text_width(item.keys, .Regular, QUIET)
		label_y := row.y + (ih / 2 if item.detail == "" else 14)
		draw_text_fit(item.label, text_x, label_y, room, .Medium, CHROME, p.ink)
		if item.detail != "" do draw_text_fit(item.detail, text_x, row.y + 30, room, .Regular, QUIET, p.graphite)
		draw_text(item.keys, row.x + row.width - 10 - text_width(item.keys, .Regular, QUIET), label_y, .Regular, QUIET, p.graphite)
	}
	if chosen >= 0 {
		run_action(app, items[chosen].action, items[chosen].arg)
	} else if answers && ui.pressed && !inside(r) {
		app.popup = .None
	}
}

// ---- Editor and preview --------------------------------------------------------------------

@(private = "file")
draw_editor :: proc(app: ^App, pane: Rect, p: Palette) {
	d := &app.doc
	x, _ := column(app, pane)
	l := editor_layout(app)
	scroll := &app.editor_scroll
	over_text := hovering(pane) && ui.mouse.x < pane.x + pane.width - 12
	if over_text do ui.pointer = .IBEAM

	mx, my := ui.mouse.x - x, ui.mouse.y - (pane.y + PANE_PAD_TOP - scroll.y)
	if over_text && ui.pressed {
		app.focus = .Editor
		ticked := false
		if app.settings.mode == .Live {
			if g, ok := layout_glyph(l, mx, my); ok do ticked = toggle_task(d, g.at)
			if ticked do ui.pointer = .POINTING_HAND
		}
		if !ticked {
			ui.active = EDITOR
			at := layout_byte(l, mx, my)
			switch ui.clicks {
			case 2:
				w := word_at(doc_text(d), at)
				doc_select(d, w.lo, w.hi)
			case 3:
				lo, hi := line_start(doc_text(d), at), line_end(doc_text(d), at)
				doc_select(d, lo, min(hi + 1, len(d.buf)))
			case:
				doc_select(d, d.anchor if ui.shift else at, at)
			}
		}
	} else if ui.active == EDITOR && ui.down && ui.clicks == 1 {
		at := layout_byte(l, mx, my)
		if at != d.focus do doc_select(d, d.anchor, at)
		if ui.mouse.y < pane.y do scroll.y -= 12
		if ui.mouse.y > pane.y + pane.height do scroll.y += 12
	} else if app.settings.mode == .Live && over_text {
		if g, ok := layout_glyph(l, mx, my); ok && .Symbol in g.style.flags {
			if g.style.symbol == .Task_Open || g.style.symbol == .Task_Done do ui.pointer = .POINTING_HAND
		}
	}
	l = editor_layout(app) // the click may have moved the caret to another line

	caret := l.lines[layout_line(l, d.focus)]
	if app.reveal {
		app.reveal = false
		margin: f32 = 12
		if caret.y < scroll.y + margin - PANE_PAD_TOP do scroll.y = caret.y + PANE_PAD_TOP - margin
		bottom := caret.y + caret.h + PANE_PAD_TOP + margin
		if bottom > scroll.y + pane.height do scroll.y = bottom - pane.height
	}
	content := PANE_PAD_TOP + l.height + PANE_PAD_BOTTOM
	scroll.y = clamp(scroll.y, 0, max(content - pane.height, 0))

	clip_begin(pane)
	y := pane.y + PANE_PAD_TOP - scroll.y
	marks := make([dynamic]Highlight, context.temp_allocator)
	for m, i in app_matches(app) {
		append(&marks, Highlight{m, p.match_current if i == app.find.current else p.match_other})
	}
	lo, hi := doc_sel(d)
	if app.focus == .Editor do append(&marks, Highlight{{lo, hi}, p.selection})
	layout_draw(l, x, y, pane.y, pane.y + pane.height, p, marks[:])
	if len(d.buf) == 0 {
		face: Face = .Regular if app.settings.mode == .Live else .Mono
		size := page_type(app.settings.zoom).sizes[0] if app.settings.mode == .Live else source_type(app.settings.zoom).sizes[0]
		draw_text("Start writing", x + 3, y + caret.h / 2, face, size, p.graphite)
	}
	if app.focus == .Editor {
		fill_rect({x + line_x(l, caret, d.focus) - 0.75, y + caret.y + caret.h * 0.12, 1.75, caret.h * 0.76}, p.brass)
	}
	scroll_update(scroll, "editor-scroll", pane, content, p)
	clip_end()
}

@(private = "file")
draw_preview :: proc(app: ^App, pane: Rect, p: Palette) {
	x, w := column(app, pane)
	page := preview_page(app, w)
	content := PANE_PAD_TOP + 2 + page.height + PANE_PAD_BOTTOM
	clip_begin(pane)
	scroll_update(&app.preview_scroll, "preview-scroll", pane, content, p)
	y := pane.y + PANE_PAD_TOP + 2 - app.preview_scroll.y
	if len(page.texts) == 0 && len(page.shapes) == 0 {
		hint := "The preview appears here as you write."
		if app.settings.mode == .Read do hint = "This document is empty. Press Ctrl+1 or Ctrl+2 to write."
		draw_text(hint, x, y + 10, .Regular, QUIET, p.graphite)
	}
	if link := page_draw(page, x, y, pane, p); is_web_address(link) {
		ui.pointer = .POINTING_HAND
		if ui.pressed do ui.active = "preview-link"
		if ui.released && ui.active == "preview-link" do open_address(link)
	}
	clip_end()
}

// ---- Outline -------------------------------------------------------------------------------

@(private = "file")
draw_outline :: proc(app: ^App, r: Rect, p: Palette) {
	fill_rect({r.x + r.width, r.y, 1, r.height}, p.rule)
	hs := headings(doc_text(&app.doc), app.doc.marks)
	clip_begin(r)
	defer clip_end()
	if len(hs) == 0 {
		draw_text("Headings show up here", r.x + 18, r.y + 24, .Regular, QUIET, p.graphite)
		draw_text("as you add them.", r.x + 18, r.y + 41, .Regular, QUIET, p.graphite)
		return
	}
	ROW :: f32(29)
	scroll_update(&app.outline_scroll, "outline-scroll", r, 28 + f32(len(hs)) * ROW, p)
	here := current_heading(hs, app.doc.focus)
	for h, i in hs {
		row := Rect{r.x + 10, r.y + 14 + f32(i) * ROW - app.outline_scroll.y, r.width - 20, ROW - 1}
		if row.y > r.y + r.height || row.y + row.height < r.y do continue
		if hovering(r) && button(fmt.tprintf("outline-%d", i), row, p) do jump_to_heading(app, i)
		inset := 8 + f32(min(h.level, 4) - 1) * 12
		color := p.brass if i == here else p.ink if h.level == 1 else p.graphite
		draw_text_fit(h.title if h.title != "" else "Untitled section", row.x + inset, row.y + row.height / 2, row.width - inset - 8, .Medium, CHROME, color)
	}
}

// ---- Bars ----------------------------------------------------------------------------------

@(private = "file")
Bar :: struct {
	r:     Rect,
	right: f32, // where the next button from the right ends
}

@(private = "file")
bar_button :: proc(bar: ^Bar, id, label: string, color: rl.Color, p: Palette) -> bool {
	w := text_width(label, .Medium, CHROME) + 24
	bar.right -= w
	r := Rect{bar.right, bar.r.y + (bar.r.height - 28) / 2, w, 28}
	bar.right -= 4
	return text_button(id, label, r, color, p)
}

@(private = "file")
draw_bar :: proc(app: ^App, r: Rect, p: Palette) {
	fill_rect(r, p.raised)
	bar := Bar{r, r.x + r.width - 12}
	message: string
	name := doc_name(&app.doc)
	switch {
	case app.conflict:
		message = fmt.tprintf("%s changed on disk while you were editing. Which version stays?", name)
		if bar_button(&bar, "conflict-mine", "Mine", p.brass, p) do keep_mine(app)
		else if bar_button(&bar, "conflict-theirs", "The one on disk", p.ink, p) do take_theirs(app)
	case app.pending.kind != .None:
		message = fmt.tprintf("Save changes to %s?", name)
		save := bar_button(&bar, "unsaved-save", "Save", p.brass, p)
		discard := bar_button(&bar, "unsaved-discard", "Don't save", p.ink, p)
		cancel := bar_button(&bar, "unsaved-cancel", "Cancel", p.ink, p)
		if save do save_and_continue(app)
		else if discard do discard_and_continue(app)
		else if cancel do cancel_pending(app)
	case:
		message = fmt.tprint(app.notice)
		if bar_button(&bar, "notice-ok", "OK", p.ink, p) do set_notice(app, "")
	}
	draw_text_fit(message, r.x + 20, r.y + r.height / 2, bar.right - r.x - 32, .Medium, CHROME, p.ink)
}

@(private = "file")
draw_find :: proc(app: ^App, r: Rect, p: Palette) {
	fill_rect(r, p.raised)
	cy := r.y + r.height / 2
	x := r.x + 20
	f := &app.find
	found := app_matches(app)
	field_w: f32 = 220 if r.width > 1000 else 150
	if text_field("find", &f.query, {x, cy - 15, field_w, 30}, "Find", app.focus == .Find, p) do app.focus = .Find
	x += field_w + 6

	option :: proc(id, label: string, on: ^bool, x: ^f32, cy: f32, p: Palette) -> bool {
		clicked := text_button(id, label, {x^, cy - 14, 30, 28}, p.brass if on^ else p.graphite, p)
		if clicked do on^ = !on^
		x^ += 36
		return clicked
	}
	narrowed := option("find-case", "Aa", &app.settings.match_case, &x, cy, p)
	narrowed |= option("find-word", "W", &app.settings.whole_word, &x, cy, p)
	if narrowed do find_changed(app)

	count := ""
	if len(f.query.buf) > 0 do count = fmt.tprintf("%d of %d", min(f.current, len(found) - 1) + 1, len(found)) if len(found) > 0 else "No matches"
	draw_text(count, x, cy, .Regular, QUIET, p.graphite)
	x += 72

	press :: proc(id, label: string, enabled: bool, x: ^f32, cy: f32, p: Palette) -> bool {
		w := text_width(label, .Medium, CHROME) + 20
		r := Rect{x^, cy - 14, w, 28}
		x^ += w + 6
		if enabled do return text_button(id, label, r, p.ink, p)
		draw_text(label, r.x + 10, cy, .Medium, CHROME, p.graphite)
		return false
	}
	any_found := len(found) > 0
	if press("find-prev", "Previous", any_found, &x, cy, p) do find_step(app, -1)
	if press("find-next", "Next", any_found, &x, cy, p) do find_step(app, 1)
	if f.replacing {
		fill_rect({x + 6, cy - 8, 1, 16}, p.rule)
		x += 18
		if text_field("replace", &f.replacement, {x, cy - 15, field_w, 30}, "Replace with", app.focus == .Replace, p) do app.focus = .Replace
		x += field_w + 6
		if press("replace-one", "Replace", any_found, &x, cy, p) do replace_current(app)
		if press("replace-all", "Replace all", any_found, &x, cy, p) do replace_all(app)
	}
	bar := Bar{r, r.x + r.width - 12}
	if x < bar.right - 60 && bar_button(&bar, "find-close", "Done", p.ink, p) do find_close(app)
}

@(private = "file")
draw_status :: proc(app: ^App, r: Rect, p: Palette) {
	right := r.x + r.width - 20
	cy := r.y + r.height / 2
	put :: proc(s: string, right: ^f32, cy: f32, p: Palette) {
		if s == "" do return
		right^ -= text_width(s, .Regular, QUIET)
		draw_text(s, right^, cy, .Regular, QUIET, p.graphite)
		right^ -= 16
	}
	n := app.doc.words
	if n > 0 do put(fmt.tprintf("%d word%s", n, "" if n == 1 else "s"), &right, cy, p)
	if app.settings.zoom != 1 do put(fmt.tprintf("%.0f%%", app.settings.zoom * 100), &right, cy, p)
}

// ---- Toolbar -------------------------------------------------------------------------------

@(private = "file")
draw_toolbar :: proc(app: ^App, r: Rect, p: Palette) {
	x, _ := column(app, r)
	x -= 7
	labels := [Format]string{.Heading_1 = "H1", .Heading_2 = "H2", .Heading_3 = "H3", .Bold = "B", .Italic = "I", .Strike = "S", .Code = "code", .Link = "link", .Bullets = "bullets", .Numbers = "numbers", .Tasks = "tasks", .Quote = "quote", .Code_Block = "code-block"}
	for format in Format {
		if format == .Bold || format == .Bullets {
			fill_rect({x + 8, r.y + 13, 1, 16}, p.rule)
			x += 19
		}
		b := Rect{x, r.y + 6, 30, 30}
		x += 32
		color := p.brass if format_active(&app.doc, format) else p.graphite
		if button(labels[format], b, p) do apply_format(app, format)
		cx, cy := b.x + 15, b.y + 15
		if format <= .Strike {
			w := text_width(labels[format], .Semibold, CHROME)
			draw_text(labels[format], cx - w / 2, cy, .Semibold, CHROME, color, format == .Italic)
			if format == .Strike do fill_rect({cx - w / 2 - 1, cy, w + 2, 1.2}, color)
		} else {
			draw_icon(format, cx - 8, cy - 8, color, p)
		}
	}
}

// The icons of ../src/toolbar.rs, on the same 16-unit grid.
@(private = "file")
draw_icon :: proc(format: Format, x, y: f32, color: rl.Color, p: Palette) {
	path :: proc(x, y, thick: f32, color: rl.Color, points: ..[2]f32) {
		for i in 1 ..< len(points) {
			stroke_line(x + points[i - 1].x, y + points[i - 1].y, x + points[i].x, y + points[i].y, thick, color)
		}
	}
	box :: proc(x, y, w, h, radius, thick: f32, color, paper: rl.Color) {
		fill_round({x, y, w, h}, radius, color)
		fill_round({x + thick, y + thick, w - 2 * thick, h - 2 * thick}, max(radius - thick, 0.5), paper)
	}
	#partial switch format {
	case .Code:
		path(x, y, 1.3, color, {5.5, 4.5}, {2, 8}, {5.5, 11.5})
		path(x, y, 1.3, color, {10.5, 4.5}, {14, 8}, {10.5, 11.5})
	case .Link:
		// Two links of a chain, corner to corner.
		path(x, y, 1.3, color, {7, 5.2}, {9.2, 3}, {11.2, 2.8}, {13, 4.6}, {12.9, 6.7}, {10.7, 8.9})
		path(x, y, 1.3, color, {9, 10.8}, {6.8, 13}, {4.8, 13.2}, {3, 11.4}, {3.1, 9.3}, {5.3, 7.1})
		path(x, y, 1.3, color, {6.2, 9.8}, {9.8, 6.2})
	case .Bullets:
		for row in 1 ..= 3 {
			fill_circle(x + 3, y + f32(row) * 4, 1.2, color)
			path(x, y, 1.3, color, {6.5, f32(row) * 4}, {13.5, f32(row) * 4})
		}
	case .Numbers:
		draw_text("1", x + 1.2, y + 4.4, .Semibold, 7.5, color)
		draw_text("2", x + 0.8, y + 11.8, .Semibold, 7.5, color)
		for row in ([3]f32{4.3, 8, 11.7}) do path(x, y, 1.3, color, {7, row}, {13.5, row})
	case .Tasks:
		box(x + 1.5, y + 2, 4, 4, 1, 1, color, p.paper)
		box(x + 1.5, y + 10, 4, 4, 1, 1, color, p.paper)
		path(x, y, 1, color, {2.6, 4}, {3.3, 4.7}, {4.5, 3.2})
		path(x, y, 1.3, color, {7.5, 4}, {13.5, 4})
		path(x, y, 1.3, color, {7.5, 12}, {13.5, 12})
	case .Quote:
		path(x, y, 1.6, color, {3, 3}, {3, 13})
		path(x, y, 1.3, color, {6.5, 5}, {13.5, 5})
		path(x, y, 1.3, color, {6.5, 8}, {13.5, 8})
		path(x, y, 1.3, color, {6.5, 11}, {11, 11})
	case .Code_Block:
		box(x + 1, y + 2, 14, 12, 2.5, 1.3, color, p.paper)
		path(x, y, 1.2, color, {6.5, 6.25}, {4.75, 8}, {6.5, 9.75})
		path(x, y, 1.2, color, {9.5, 6.25}, {11.25, 8}, {9.5, 9.75})
	}
}
