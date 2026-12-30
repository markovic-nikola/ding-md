package ding

// The window: a header that is also the title bar, any question or find bar, then the editor (as
// source or live), the preview, or both, and a quiet word count along the bottom.

import "core:fmt"
import "core:math"
import rl "vendor:raylib"

HEADER_H :: f32(48)
BAR_H :: f32(44)
STATUS_H :: f32(30)
TOOLBAR_H :: f32(36)
OUTLINE_W :: f32(232)
PANE_PAD_X :: f32(40)
PANE_PAD_TOP :: f32(20)
PANE_PAD_BOTTOM :: f32(48)
// Each mode word sits in a fixed slot, so the brass marker can slide between slots.
MODE_SLOT :: f32(52)
MARKER_W :: f32(14)

// The text boxes, for the keyboard to move between.
EDITOR :: Id(#hash("editor", "fnv64a"))
FIND_FIELD :: Id(#hash("find", "fnv64a"))
REPLACE_FIELD :: Id(#hash("replace", "fnv64a"))

outline_id :: proc(i: int) -> Id {
	return id("outline", i)
}

Panes :: struct {
	bar, find, body, outline, toolbar, editor, preview: Rect, // zero width when not shown
}

// The question or notice under the header.
Bar_Kind :: enum {
	None,
	Conflict,
	Unsaved,
	Notice,
}

@(private = "file")
bar_kind :: proc(app: ^App) -> Bar_Kind {
	switch {
	case app.conflict:
		return .Conflict
	case app.pending.kind != .None:
		return .Unsaved
	case app.notice != "":
		return .Notice
	}
	return .None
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

// Where everything belongs, once nothing is moving.
panes :: proc(app: ^App, w, h: f32) -> (out: Panes) {
	y := HEADER_H
	if kind := bar_kind(app); kind != .None {
		bar_h := BAR_H
		if kind == .Notice {
			lines := wrap_text(app.notice, notice_width(app, w), .Medium, CHROME)
			bar_h = max(BAR_H, f32(len(lines)) * NOTICE_LINE + 16)
		}
		out.bar = {0, y, w, bar_h}
		y += bar_h
	}
	if app.find.open {
		out.find = {0, y, w, BAR_H}
		y += BAR_H
	}
	body := Rect{0, y, w, max(h - y - STATUS_H, 40)}
	out.body = body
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

// ---- What comes and goes -------------------------------------------------------------------

// What the last frame showed, to tell what has changed since.
Shown :: struct {
	size:    [2]f32,
	scale:   f32,
	mode:    Mode,
	outline: bool,
	bar:     Bar_Kind,
	find:    bool,
	popup:   Popup,
	at:      Panes, // where things were drawn, on their way or not
	menu:    Rect,
}

@(private = "file")
shown: Shown

@(private = "file")
BODY :: Id(#hash("body", "fnv64a"))
@(private = "file")
BODY_TOP :: Id(#hash("body-top", "fnv64a"))
@(private = "file")
EDITOR_TOP :: Id(#hash("editor-top", "fnv64a"))
@(private = "file")
FIND_TOP :: Id(#hash("find-top", "fnv64a"))
@(private = "file")
TOOLBAR :: Id(#hash("toolbar", "fnv64a"))
@(private = "file")
PREVIEW :: Id(#hash("preview", "fnv64a"))

// Lets go of what has gone since the last frame, and brings in what's new.
@(private = "file")
transitions :: proc(app: ^App, at: Panes) {
	was := &shown
	mode, outline := app.settings.mode, app.settings.outline
	if mode != was.mode || outline != was.outline {
		// Between Live and Split the editor stays, and what's beside it comes or goes. Any other
		// change replaces the whole page.
		edits :: bit_set[Mode]{.Live, .Split}
		if outline == was.outline && mode in edits && was.mode in edits {
			if mode == .Split {
				ghost_leave(was.at.toolbar, .Body)
				presence_reset(PREVIEW)
			} else {
				preview := was.at.preview
				preview.x -= 1
				preview.width += 1
				ghost_leave(preview, .Body)
				presence_reset(TOOLBAR)
			}
		} else {
			ghost_leave(was.at.body, .Body)
			presence_reset(BODY)
			glide_reset(EDITOR_TOP, at.editor.y - at.body.y)
		}
	}
	kind := bar_kind(app)
	if kind != was.bar {
		ghost_leave(was.at.bar, .Bars)
		presence_reset(id("bar"))
	}
	if app.find.open != was.find {
		ghost_leave(was.at.find, .Bars)
		presence_reset(FIND_TOP)
		if app.find.open do glide_reset(FIND_TOP, at.find.y)
	}
	if app.popup != was.popup do ghost_leave({was.menu.x - 12, was.menu.y - 12, was.menu.width + 24, was.menu.height + 28}, .Menu, SNAP_OUT)
}

// Covers something that is coming in with what of the paper still shows through.
@(private = "file")
veil :: proc(r: Rect, name: Id, p: Palette) {
	if shows := presence(name, true); shows < 1 do fill_rect(r, faded(p.paper, 1 - shows))
}

// One frame: answers the keys, then draws the window, `w` by `h` points, answering the mouse.
frame :: proc(app: ^App, w, h: f32) {
	ui.pointer = .DEFAULT
	ui.fired = 0
	ui.moving = false
	ui.wake_at = 0
	clear(&ui.next_order)
	pictures_follow(app)
	was_open := app.popup

	command := app.queued
	if command.action != .None || ui.pressed || ui.right_pressed || ui.middle_pressed do compose_end(app)
	app.queued = {}
	panes(app, w, h)
	run_action(app, command.action, command.arg)
	panes(app, w, h)
	compose_apply(app)
	if app.focus != .Control do ui.focus = 0
	at := panes(app, w, h)
	access_begin(app, w, h)

	// Nothing glides while the window itself changes size, or in the first frame.
	still := ui.still
	ui.still ||= shown.size != {w, h} || shown.scale != ui_scale
	if !ui.still do transitions(app, at)

	// The body follows the bars down and up; it draws at where it is on the way.
	slide := math.round((glide(BODY_TOP, at.body.y) - at.body.y) * ui_scale) / ui_scale
	for r in ([]^Rect{&at.body, &at.outline, &at.toolbar, &at.editor, &at.preview}) {
		r.y += slide
		r.height -= slide
	}
	if at.toolbar.width > 0 do at.toolbar.height = TOOLBAR_H
	if at.editor.width > 0 {
		drift := math.round((glide(EDITOR_TOP, at.editor.y - at.body.y) - (at.editor.y - at.body.y)) * ui_scale) / ui_scale
		at.editor.y += drift
		at.editor.height -= drift
	}
	if at.find.width > 0 do at.find.y = glide(FIND_TOP, at.find.y)

	p := palette(app)
	rl.ClearBackground(p.paper)
	ui.blocked = app.popup != .None || was_open != .None
	ui.blocked ||= window_frame(w, h)
	anchors := draw_header(app, w, p)

	bars := Rect{0, HEADER_H, w, max(at.body.y - HEADER_H, 0)}
	if bars.height > 0 {
		clip_begin(bars)
		if at.bar.width > 0 {
			draw_bar(app, at.bar, p)
			veil(at.bar, id("bar"), p)
		}
		if at.find.width > 0 {
			draw_find(app, at.find, p)
			veil(at.find, FIND_TOP, p)
		}
		ghosts_draw(.Bars)
		clip_end()
	} else {
		ghosts_draw(.Bars)
	}

	if at.outline.width > 0 do draw_outline(app, at.outline, p)
	if at.toolbar.width > 0 {
		x, _ := column(app, at.toolbar)
		draw_toolbar(app, x, at.toolbar, p)
		veil(at.toolbar, TOOLBAR, p)
	}
	if at.editor.width > 0 do draw_editor(app, at.editor, p)
	if at.preview.width > 0 {
		draw_preview(app, at.preview, p)
		if app.settings.mode == .Split {
			fill_rect({at.preview.x - 1, at.preview.y, 1, at.preview.height}, p.rule)
			veil({at.preview.x - 1, at.preview.y, at.preview.width + 1, at.preview.height}, PREVIEW, p)
		}
	}
	veil(at.body, BODY, p)
	ghosts_draw(.Body)
	draw_status(app, {0, h - STATUS_H, w, STATUS_H}, p)

	// A menu answers from the frame after it opens, so the click that opened it doesn't close it.
	menu: Rect
	if app.popup != .None {
		ui.blocked = false
		menu = draw_menu(app, anchors, w, h, was_open == app.popup, p)
	}
	ghosts_draw(.Menu)
	tip_draw(w, p)

	access_end(app, focused_id(app))
	compose_follow(app, focused_id(app))
	if !ui.down do ui.active = 0
	rl.SetMouseCursor(ui.pointer)
	ui.order, ui.next_order = ui.next_order, ui.order
	ui.still = still
	shown = {{w, h}, ui_scale, app.settings.mode, app.settings.outline, bar_kind(app), app.find.open, app.popup, at, menu}
}

// What has the keyboard, for a screen reader.
@(private = "file")
focused_id :: proc(app: ^App) -> Id {
	if app.popup != .None do return menu_id(app.menu_at) if app.menu_at >= 0 else id("menu")
	switch app.focus {
	case .Editor:
		return EDITOR if app.settings.mode != .Read else PREVIEW
	case .Find:
		return FIND_FIELD
	case .Replace:
		return REPLACE_FIELD
	case .Preview:
		return PREVIEW
	case .Control:
	}
	return ui.focus
}

// ---- Header --------------------------------------------------------------------------------

@(private = "file")
draw_header :: proc(app: ^App, w: f32, p: Palette) -> (anchors: [Popup]f32) {
	cy := HEADER_H / 2
	GAP :: f32(6)
	modes_x := w - WINDOW_BUTTONS_W - 12 - 4 * MODE_SLOT
	view_w := 8 + text_width("View", .Medium, CHROME) + GAP + CHEVRON_W + 8
	view_x := modes_x - 8 - view_w

	name := doc_name(&app.doc)
	AROUND_NAME :: 8 + GAP + CHEVRON_W + GAP + 6 + 8 // the button's padding, the chevron and the dot
	name_w := min(text_width(name, .Medium, CHROME), view_x - 12 - 8 - AROUND_NAME)
	anchors[.File], anchors[.View] = 12, view_x
	menu_button :: proc(app: ^App, name, told: string, r: Rect, action: Action, popup: Popup, p: Palette) {
		if button(id(name), r, p) && app.popup != popup do later(app, action)
		access_last().name = told
	}
	menu_button(app, "file-button", "Recent files", {12, 9, name_w + AROUND_NAME, 30}, .File_Menu, .File, p)
	draw_text_fit(name, 20, cy, name_w + 0.5, .Medium, CHROME, p.ink)
	chevron(20 + name_w + GAP, cy, p.graphite)
	dot := tint(id("dirty-dot"), p.brass if app.doc.dirty else faded(p.brass, 0))
	fill_circle(20 + name_w + GAP + CHEVRON_W + GAP + 3, cy, 3, dot)

	menu_button(app, "view-button", "View options", {view_x, 9, view_w, 30}, .View_Menu, .View, p)
	chevron(draw_text("View", view_x + 8, cy, .Medium, CHROME, p.graphite) + GAP, cy, p.graphite)

	labels := [Mode]string{.Write = "Write", .Live = "Live", .Split = "Split", .Read = "Read"}
	access_open(.Page_Tab_List, id("modes"), "View", {modes_x, 9, 4 * MODE_SLOT, 30}).states += {.Horizontal}
	for label, mode in labels {
		r := Rect{modes_x + f32(mode) * MODE_SLOT, 9, MODE_SLOT, 30}
		slot := id("mode", int(mode))
		color := tint(slot, p.ink if app.settings.mode == mode else p.graphite)
		if text_button(slot, label, r, color, p) do later(app, .Set_Mode, int(mode))
		told := access_last()
		told.role = .Page_Tab
		told.states += {.Selectable}
		if app.settings.mode == mode do told.states += {.Selected}
	}
	access_close()
	marker := glide(id("mode-marker"), f32(app.settings.mode) * MODE_SLOT, SNAP)
	fill_round({modes_x + marker + (MODE_SLOT - MARKER_W) / 2, 39, MARKER_W, 2}, 1, p.brass)
	draw_window_buttons(app, w, p)
	return
}

// ---- Editor and preview --------------------------------------------------------------------

@(private = "file")
draw_editor :: proc(app: ^App, pane: Rect, p: Palette) {
	d := &app.doc
	x, _ := column(app, pane)
	l := editor_layout(app)
	scroll := &app.editor_scroll
	over_text := hovering(pane) && ui.mouse.x < pane.x + pane.width - 14
	if over_text do ui.pointer = .IBEAM
	append(&ui.next_order, EDITOR)
	told := access_add(.Entry, EDITOR, "Document", pane, clicks = true)
	told.text, told.origin = .Document, {x, pane.y + PANE_PAD_TOP - scroll.y}
	told.states += {.Editable, .Focusable, .Multi_Line, .Selectable_Text}
	if access_pressed(EDITOR) do app.focus = .Editor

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
			app.resting = nil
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
	} else if over_text && ui.right_pressed {
		app.focus = .Editor
		at := layout_byte(l, mx, my)
		app.menu_word = {}
		lo, hi := doc_sel(d)
		for w in misspelled(app) {
			if at < w.lo || at > w.hi do continue
			app.menu_word = w
			doc_select(d, w.lo, w.hi)
		}
		if app.menu_word.hi == 0 && (at < lo || at > hi || lo == hi) do doc_select(d, at, at)
		app.popup, app.menu_at, app.menu_place = .Edit, -1, ui.mouse
	} else if over_text && ui.middle_pressed {
		app.focus, app.resting = .Editor, nil
		at := layout_byte(l, mx, my)
		if pasted := selection_get(); pasted != "" {
			doc_select(d, at, at)
			doc_insert(d, pasted)
		}
	} else if ui.active == EDITOR && ui.released {
		lo, hi := doc_sel(d)
		selection_set(doc_text(d)[lo:hi])
	} else if ui.active == EDITOR && ui.down && ui.clicks == 1 {
		at := layout_byte(l, mx, my)
		if at != d.focus do doc_select(d, d.anchor, at)
		if ui.mouse.y < pane.y do scroll_jump(scroll, scroll.y - 12)
		if ui.mouse.y > pane.y + pane.height do scroll_jump(scroll, scroll.y + 12)
	} else if app.settings.mode == .Live && over_text {
		if g, ok := layout_glyph(l, mx, my); ok && .Symbol in g.style.flags {
			if g.style.symbol == .Task_Open || g.style.symbol == .Task_Done do ui.pointer = .POINTING_HAND
		}
	}
	l = editor_layout(app) // the click may have moved the caret to another line

	caret := l.lines[layout_line(l, d.focus)]
	content := PANE_PAD_TOP + l.height + PANE_PAD_BOTTOM
	limit := max(content - pane.height, 0)
	above, below := caret.y + PANE_PAD_TOP, caret.y + caret.h + PANE_PAD_TOP // in the scrolled page
	MARGIN :: f32(12)
	switch app.reveal {
	case .None:
	case .Caret:
		if above - MARGIN < scroll.y do scroll_jump(scroll, max(above - MARGIN, 0))
		if below + MARGIN > scroll.y + pane.height do scroll_jump(scroll, below + MARGIN - pane.height)
	case .Match:
		if above < scroll.to || below > scroll.to + pane.height do scroll.to = clamp((above + below - pane.height) / 2, 0, limit)
	case .Heading:
		scroll.to = clamp(above - HEADING_MARGIN, 0, limit)
	}
	app.reveal = .None
	if scroll.y > limit do scroll_jump(scroll, limit)

	clip_begin(pane)
	y := pane.y + PANE_PAD_TOP - scroll.y
	marks := make([dynamic]Highlight, context.temp_allocator)
	for m, i in app_matches(app) {
		append(&marks, Highlight{m, p.match_current if i == app.find.current else p.match_other})
	}
	lo, hi := doc_sel(d)
	if app.focus == .Editor do append(&marks, Highlight{{lo, hi}, p.selection})
	layout_draw(l, x, y, pane.y, pane.y + pane.height, p, marks[:])
	for shown_picture in l.pictures {
		r := Rect{x, y + shown_picture.y, shown_picture.size.x, shown_picture.size.y}
		if r.y < pane.y + pane.height && r.y + r.height > pane.y do picture_draw(shown_picture.picture, r)
	}
	for word in misspelled(app) {
		line := l.lines[layout_line(l, word.lo)]
		if y + line.y > pane.y + pane.height do break
		if y + line.y + line.h < pane.y do continue
		if composed, _ := composed_in(d); word.lo < composed.hi && word.hi > composed.lo do continue
		for span in line_spans(l, line, word.lo, min(word.hi, line.end)) do draw_squiggle(x + span.x, x + span.y, y + line.baseline + 1.5, p.wrong)
	}
	if len(d.buf) == 0 {
		face: Face = .Regular if app.settings.mode == .Live else .Mono
		size := page_type(app.settings.zoom).sizes[0] if app.settings.mode == .Live else source_type(app.settings.zoom).sizes[0]
		draw_text("Start writing", x, y + caret.h / 2, face, size, p.graphite)
	}
	draw_composed(l, d, x, y, p)
	at := Rect{x + line_x(l, caret, d.focus) - 0.75, y + caret.y + caret.h * 0.12, 1.75, caret.h * 0.76}
	if app.focus == .Editor do compose_place(at)
	if writing(app) && caret_shows() do fill_rect(at, p.brass)
	scroll_update(scroll, id("editor-scroll"), pane, content, p)
	clip_end()
}

@(private = "file")
draw_squiggle :: proc(x0, x1, y: f32, color: rl.Color) {
	STEP :: f32(3)
	up := false
	for x := x0; x < x1; x += STEP {
		stroke_line(x, y + (0 if up else 2), min(x + STEP, x1), y + (2 if up else 0), 1, color)
		up = !up
	}
}

@(private = "file")
draw_preview :: proc(app: ^App, pane: Rect, p: Palette) {
	x, w := column(app, pane)
	page := preview_page(app, w)
	content := PANE_PAD_TOP + 2 + page.height + PANE_PAD_BOTTOM
	clip_begin(pane)
	defer clip_end()
	y := pane.y + PANE_PAD_TOP + 2 - app.preview_scroll.y
	if len(page.texts) == 0 && len(page.shapes) == 0 {
		hint := "The preview appears here as you write."
		if app.settings.mode == .Read do hint = "This document is empty. Press Ctrl+1 or Ctrl+2 to write."
		draw_text(hint, x, y + 7, .Regular, QUIET, p.graphite)
	}
	told := access_open(.Panel, PREVIEW, "Preview", pane)
	told.states += {.Focusable}
	page_tell(page, x, y, pane)
	access_close()
	link := page_draw(page, x, y, pane, p, app.page_selection)
	s := &app.page_selection
	if hovering(pane) && ui.mouse.x < pane.x + pane.width - 14 && len(page.texts) > 0 {
		ui.pointer = .POINTING_HAND if is_web_address(link) else .IBEAM
		place := page_place(page, ui.mouse.x - x, ui.mouse.y - y)
		text := page.texts[place.text].text
		if ui.pressed {
			ui.active = PREVIEW
			app.focus = .Preview
			switch ui.clicks {
			case 2:
				word := word_at(text, place.at)
				s^ = {{place.text, word.lo}, {place.text, word.hi}}
			case 3:
				s^ = {{place.text, 0}, {place.text, len(text)}}
			case:
				s^ = {s[0] if ui.shift else place, place}
			}
		}
		// A click follows a link; a drag over it selects its words.
		if ui.released && ui.active == PREVIEW && s[0] == s[1] && is_web_address(link) do open_address(link)
	}
	if ui.active == PREVIEW && ui.down && ui.clicks == 1 && len(page.texts) > 0 {
		s[1] = page_place(page, ui.mouse.x - x, ui.mouse.y - y)
		if ui.mouse.y < pane.y do scroll_jump(&app.preview_scroll, app.preview_scroll.y - 12)
		if ui.mouse.y > pane.y + pane.height do scroll_jump(&app.preview_scroll, app.preview_scroll.y + 12)
	}
	scroll_update(&app.preview_scroll, id("preview-scroll"), pane, content, p)
}

// ---- Outline -------------------------------------------------------------------------------

@(private = "file")
draw_outline :: proc(app: ^App, r: Rect, p: Palette) {
	fill_rect({r.x + r.width, r.y, 1, r.height}, p.rule)
	hs := headings(doc_text(&app.doc), app.doc.marks)
	clip_begin(r)
	defer clip_end()
	if len(hs) == 0 {
		for line, i in wrap_text("Headings show up here as you add them.", r.width - 36, .Regular, QUIET) {
			draw_text(line, r.x + 18, r.y + 22 + f32(i) * 16, .Regular, QUIET, p.graphite)
		}
		return
	}
	ROW :: f32(29)
	s := &app.outline_scroll
	here := current_heading(hs, app.doc.focus)
	access_open(.Panel, id("outline"), "Outline", r)
	defer access_close()
	for h, i in hs {
		name := outline_id(i)
		top := 14 + f32(i) * ROW
		if ui.focus == name do s.to = clamp(s.to, top + ROW - r.height, top)
		row := Rect{r.x + 10, r.y + top - s.y, r.width - 20, ROW - 1}
		title := h.title if h.title != "" else "Untitled section"
		if button(name, row, p) do later(app, .Jump, i)
		told := access_last()
		told.name, told.level = title, int(h.level)
		if row.y > r.y + r.height || row.y + row.height < r.y do told.states -= {.Showing}
		if row.y > r.y + r.height || row.y + row.height < r.y do continue
		inset := 8 + f32(min(h.level, 4) - 1) * 12
		color := tint(name, p.brass if i == here else p.ink if h.level == 1 else p.graphite)
		draw_text_fit(title, row.x + inset, row.y + row.height / 2, row.width - inset - 8, .Medium, CHROME, color)
	}
	scroll_update(s, id("outline-scroll"), r, 14 + f32(len(hs)) * ROW, p)
}

// ---- Bars ----------------------------------------------------------------------------------

@(private = "file")
NOTICE_LINE :: f32(17)

@(private = "file")
Bar :: struct {
	r:     Rect,
	right: f32, // where the next button from the right ends
}

@(private = "file")
bar_button_width :: proc(label: string) -> f32 {
	return text_width(label, .Medium, CHROME) + 24
}

@(private = "file")
bar_button :: proc(bar: ^Bar, app: ^App, label: string, action: Action, color: rl.Color, p: Palette) {
	w := bar_button_width(label)
	bar.right -= w
	r := Rect{bar.right, bar.r.y + (bar.r.height - 28) / 2, w, 28}
	bar.right -= 4
	if text_button(id("bar", int(action)), label, r, color, p) do later(app, action)
}

// How wide a notice's words can run.
@(private = "file")
notice_width :: proc(app: ^App, w: f32) -> f32 {
	buttons := bar_button_width("OK")
	if app.exported != "" do buttons += bar_button_width("Open") + 4
	return w - 20 - 12 - 4 - buttons
}

@(private = "file")
draw_bar :: proc(app: ^App, r: Rect, p: Palette) {
	fill_rect(r, p.raised)
	bar := Bar{r, r.x + r.width - 12}
	message: string
	access_open(.Notification, id("bar"), "", r)
	defer access_close()
	defer access_name(id("bar"), message)
	name := doc_name(&app.doc)
	switch bar_kind(app) {
	case .None:
	case .Conflict:
		message = fmt.tprintf("%s changed on disk while you were editing. Which version stays?", name)
		bar_button(&bar, app, "Mine", .Keep_Mine, p.brass, p)
		bar_button(&bar, app, "The one on disk", .Take_Theirs, p.ink, p)
	case .Unsaved:
		message = fmt.tprintf("Save changes to %s?", name)
		bar_button(&bar, app, "Save", .Save_Pending, p.brass, p)
		bar_button(&bar, app, "Don't save", .Discard_Pending, p.ink, p)
		bar_button(&bar, app, "Cancel", .Cancel_Pending, p.ink, p)
	case .Notice:
		bar_button(&bar, app, "OK", .Dismiss_Notice, p.ink, p)
		if app.exported != "" do bar_button(&bar, app, "Open", .Open_Export, p.brass, p)
		lines := wrap_text(app.notice, notice_width(app, r.width), .Medium, CHROME)
		top := r.y + (r.height - f32(len(lines)) * NOTICE_LINE) / 2
		for line, i in lines do draw_text(line, r.x + 20, top + (f32(i) + 0.5) * NOTICE_LINE, .Medium, CHROME, p.ink)
		message = app.notice
		return
	}
	draw_text_fit(message, r.x + 20, r.y + r.height / 2, bar.right - r.x - 20, .Medium, CHROME, p.ink)
}

@(private = "file")
draw_find :: proc(app: ^App, r: Rect, p: Palette) {
	fill_rect(r, p.raised)
	f := &app.find
	access_open(.Panel, FIND_TOP, "Find", r)
	defer access_close()
	found := app_matches(app)
	any_found := len(found) > 0
	GAP :: f32(6)
	Row :: struct {
		x, cy: f32,
	}
	at := Row{r.x + 20, r.y + r.height / 2}
	press :: proc(app: ^App, at: ^Row, label: string, action: Action, enabled: bool, p: Palette, keys := "") {
		w := text_width(label, .Medium, CHROME) + 20
		b := Rect{at.x, at.cy - 14, w, 28}
		at.x += w + GAP
		color := tint(id("find-bar", int(action)), p.ink if enabled else p.graphite)
		if enabled {
			if text_button(id("find-bar", int(action)), label, b, color, p, "", keys) do later(app, action)
		} else {
			draw_text(label, b.x + 10, at.cy, .Medium, CHROME, color)
			access_add(.Button, id("find-bar", int(action)), label, b).states -= {.Enabled, .Sensitive}
		}
	}
	// An option that stays pressed: brass while on.
	option :: proc(app: ^App, at: ^Row, face, label: string, action: Action, on: bool, p: Palette, keys: string) {
		name := id("find-bar", int(action))
		color := tint(name, p.brass if on else p.graphite)
		if text_button(name, face, {at.x, at.cy - 14, 30, 28}, color, p, label, keys) do later(app, action)
		told := access_last()
		told.role = .Toggle_Button
		if on do told.states += {.Pressed}
		at.x += 30 + GAP
	}

	// The fields give way when the window is too narrow for the whole bar.
	fields: f32 = 2 if f.replacing else 1
	rest: f32 = 760 if f.replacing else 470
	field_w := clamp((r.width - rest) / fields, 90, 220)
	if text_field(FIND_FIELD, .Find, &f.query, {at.x, at.cy - 14, field_w, 28}, "Find", app.focus == .Find, p) do app.focus = .Find
	at.x += field_w + GAP
	option(app, &at, "Aa", "Match case", .Match_Case, app.settings.match_case, p, "Alt+C")
	option(app, &at, "W", "Whole words", .Whole_Word, app.settings.whole_word, p, "Alt+W")

	count := ""
	if len(f.query.buf) > 0 do count = fmt.tprintf("%d of %d", min(f.current, len(found) - 1) + 1, len(found)) if any_found else "No matches"
	draw_text(count, at.x, at.cy, .Regular, QUIET, p.graphite)
	access_add(.Label, id("find-count"), count, {at.x, at.cy - 7, 72, 14})
	at.x += 72 + GAP
	press(app, &at, "Previous", .Find_Previous, any_found, p, "Ctrl+Shift+G")
	press(app, &at, "Next", .Find_Next, any_found, p, "Ctrl+G")
	if f.replacing {
		fill_rect({at.x + 6, at.cy - 8, 1, 16}, p.rule)
		at.x += 13 + GAP
		if text_field(REPLACE_FIELD, .Replace, &f.replacement, {at.x, at.cy - 14, field_w, 28}, "Replace with", app.focus == .Replace, p) do app.focus = .Replace
		at.x += field_w + GAP
		press(app, &at, "Replace", .Replace_One, any_found, p)
		press(app, &at, "Replace all", .Replace_All, any_found, p)
	}
	at.x = max(at.x, r.x + r.width - 12 - text_width("Done", .Medium, CHROME) - 20)
	press(app, &at, "Done", .Find_Close, true, p)
}

@(private = "file")
draw_status :: proc(app: ^App, r: Rect, p: Palette) {
	cy := r.y + r.height / 2
	words := ""
	if n := app.doc.words; n > 0 do words = fmt.tprintf("%d word%s", n, "" if n == 1 else "s")
	access_add(.Status_Bar, id("status"), words, r)
	words_w := text_width(words, .Regular, QUIET)
	words_x := glide(id("status-words"), words_w)
	draw_text(words, r.x + r.width - 20 - words_x, cy, .Regular, QUIET, p.graphite)

	zoomed := app.settings.zoom != 1
	shows := presence(id("status-zoom"), zoomed)
	if !zoomed do return
	zoom := fmt.tprintf("%.0f%%", app.settings.zoom * 100)
	draw_text(zoom, r.x + r.width - 20 - words_x - 16 - text_width(zoom, .Regular, QUIET), cy, .Regular, QUIET, faded(p.graphite, shows))
}
