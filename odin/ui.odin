package ding

// Drawing in points, one frame's input, and the few controls the window needs. Controls are drawn
// and answered in the same call: `button` returns true when it was clicked.

import "core:c/libc"
import "core:hash"
import "core:math"
import "core:strings"
import rl "vendor:raylib"

Rect :: rl.Rectangle

// What tells one control from another, from frame to frame.
Id :: distinct u64

id :: proc(name: string, n := 0) -> Id {
	return Id(hash.fnv64a(transmute([]u8)name) + u64(n) * 0x9E37_79B9_7F4A_7C15)
}

// ---- Shapes --------------------------------------------------------------------------------

// The whole pixels a rectangle covers.
px :: proc(r: Rect) -> Rect {
	x0, y0 := math.round(r.x * ui_scale), math.round(r.y * ui_scale)
	x1, y1 := math.round((r.x + r.width) * ui_scale), math.round((r.y + r.height) * ui_scale)
	return {x0, y0, max(x1 - x0, 1), max(y1 - y0, 1)}
}

fill_rect :: proc(r: Rect, color: rl.Color) {
	if r.width > 0 && r.height > 0 do rl.DrawRectangleRec(px(r), color)
}

fill_round :: proc(r: Rect, radius: f32, color: rl.Color) {
	q := px(r)
	rl.DrawRectangleRounded(q, min(2 * radius * ui_scale / min(q.width, q.height), 1), 8, color)
}

// The outline of a rectangle with round corners, in pixels: once around, from the top right.
CORNER_STEPS :: 8
rounded_edge :: proc(q: Rect, radius: f32) -> (edge: [4 * (CORNER_STEPS + 1)][2]f32) {
	r := clamp(radius, 0, min(q.width, q.height) / 2)
	middles := [4][2]f32{{q.x + q.width - r, q.y + r}, {q.x + r, q.y + r}, {q.x + r, q.y + q.height - r}, {q.x + q.width - r, q.y + q.height - r}}
	for middle, c in middles {
		for step in 0 ..= CORNER_STEPS {
			turn := (f32(c) + f32(step) / CORNER_STEPS) * math.PI / 2
			edge[c * (CORNER_STEPS + 1) + step] = middle + {math.cos(turn), -math.sin(turn)} * r
		}
	}
	return
}

// A line `thick` wide just inside the rectangle.
stroke_round :: proc(r: Rect, radius, thick: f32, color: rl.Color) {
	q := Rect{r.x * ui_scale, r.y * ui_scale, r.width * ui_scale, r.height * ui_scale}
	t := thick * ui_scale
	outer := rounded_edge(q, radius * ui_scale)
	inner := rounded_edge({q.x + t, q.y + t, q.width - 2 * t, q.height - 2 * t}, radius * ui_scale - t)
	for i in 0 ..< len(outer) {
		j := (i + 1) % len(outer)
		rl.DrawTriangle(outer[i], inner[j], inner[i], color)
		rl.DrawTriangle(outer[i], outer[j], inner[j], color)
	}
}

// A disc, drawn from a picture of one: shapes have too few samples to make small dots look round.
fill_circle :: proc(x, y, r: f32, color: rl.Color) {
	SIZE :: 128
	@(static) disc: rl.Texture2D
	if disc.id == 0 {
		pixels := make([]u8, SIZE * SIZE * 2, context.temp_allocator)
		for i in 0 ..< SIZE * SIZE {
			from_middle := [2]f32{f32(i % SIZE), f32(i / SIZE)} + 0.5 - SIZE / 2
			pixels[2 * i], pixels[2 * i + 1] = 255, u8(255 * clamp(SIZE / 2 - 1 - rl.Vector2Length(from_middle), 0, 1))
		}
		disc = rl.LoadTextureFromImage({raw_data(pixels), SIZE, SIZE, 1, .UNCOMPRESSED_GRAY_ALPHA})
		rl.GenTextureMipmaps(&disc)
		rl.SetTextureFilter(disc, .TRILINEAR)
	}
	half := r * ui_scale * SIZE / (SIZE - 2)
	rl.DrawTexturePro(disc, {0, 0, SIZE, SIZE}, {x * ui_scale - half, y * ui_scale - half, 2 * half, 2 * half}, {}, 0, color)
}

stroke_circle :: proc(x, y, r, thick: f32, color: rl.Color) {
	rl.DrawRing({x, y} * ui_scale, (r - thick) * ui_scale, r * ui_scale, 0, 360, 48, color)
}

stroke_line :: proc(x0, y0, x1, y1, thick: f32, color: rl.Color, round_ends := true) {
	rl.DrawLineEx([2]f32{x0, y0} * ui_scale, [2]f32{x1, y1} * ui_scale, thick * ui_scale, color)
	if !round_ends do return
	fill_circle(x0, y0, thick / 2, color)
	fill_circle(x1, y1, thick / 2, color)
}

clip_begin :: proc(r: Rect) {
	q := px(r)
	rl.BeginScissorMode(i32(q.x), i32(q.y), i32(q.width), i32(q.height))
}

clip_end :: proc() {
	rl.EndScissorMode()
}

// ---- Input ---------------------------------------------------------------------------------

Key_Press :: struct {
	key:              rl.KeyboardKey,
	letter:           u8, // what the key types on this keyboard, a to z or 0 to 9; else 0
	ctrl, shift, alt: bool,
}

ui: struct {
	mouse:                   [2]f32,
	wheel:                   f32,
	down, pressed, released: bool,
	right_pressed:           bool,
	middle_pressed:          bool,
	shift:                   bool,
	clicks:                  int, // 1, 2 or 3 for a single, double or triple click
	last_click:              f64,
	last_click_at:           [2]f32,
	keys:                    [dynamic]Key_Press, // for menus; the rest gets them from `compose_apply`, among the text
	active:                  Id, // the control the mouse went down on
	focus:                   Id, // the button the keyboard is on, if any
	fired:                   Id, // the one Return or Space pressed in this frame
	order, next_order:       [dynamic]Id, // what Tab steps through, as the last frame had it
	blocked:                 bool, // a menu is open: nothing under it answers
	pointer:                 rl.MouseCursor,
	tip:                     Tip,
	// Time, set by the main loop.
	now:                     f64,
	dt:                      f32,
	last_input:              f64,
	wake_at:                 f64, // draw again then, though nothing happens before; 0 for no need
	still:                   bool, // no motion: things are at once where they belong
	moving:                  bool, // something is on its way: draw another frame
}

// The words that show when the mouse rests on a button.
Tip :: struct {
	id:          Id,
	since:       f64,
	label, keys: string,
	r:           Rect,
	wanted:      bool, // its button is still there, under the mouse
	hushed:      bool, // pressed: no more words until the mouse has been away
}

TIP_AFTER :: 0.5

// Asks for a frame at `at`.
wake :: proc(at: f64) {
	if ui.wake_at == 0 || at < ui.wake_at do ui.wake_at = at
}

// Reads what happened since the last frame; true when anything did.
ui_read_input :: proc() -> (active: bool) {
	clear(&ui.keys)
	mouse := rl.GetMousePosition() / ui_scale
	active = mouse != ui.mouse
	ui.mouse = mouse
	ui.wheel = rl.GetMouseWheelMoveV().y
	ui.down = rl.IsMouseButtonDown(.LEFT)
	ui.pressed = rl.IsMouseButtonPressed(.LEFT)
	ui.released = rl.IsMouseButtonReleased(.LEFT)
	ui.right_pressed = rl.IsMouseButtonPressed(.RIGHT)
	ui.middle_pressed = rl.IsMouseButtonPressed(.MIDDLE)
	ui.shift = rl.IsKeyDown(.LEFT_SHIFT) || rl.IsKeyDown(.RIGHT_SHIFT)
	active ||= ui.wheel != 0 || ui.down || ui.released || ui.right_pressed || ui.middle_pressed
	if ui.pressed {
		now := now_seconds()
		near := abs(mouse.x - ui.last_click_at.x) < 4 && abs(mouse.y - ui.last_click_at.y) < 4
		ui.clicks = ui.clicks % 3 + 1 if near && now - ui.last_click < 0.4 else 1
		ui.last_click, ui.last_click_at = now, mouse
	}
	typed := compose_poll()
	for event in typed {
		if k, ok := event.(Key_Press); ok do append(&ui.keys, k)
	}
	return active || len(typed) > 0
}

// Shortcuts follow the letters printed on the keys, so Ctrl+Z is right on a QWERTZ keyboard too. A
// layout without Latin letters uses the key's place instead.
key_letter :: proc(key: rl.KeyboardKey) -> u8 {
	code := i32(key)
	if code >= '0' && code <= '9' do return u8(code)
	if code < 32 || code > 126 do return 0
	if name := string(rl.GetKeyName(key)); len(name) == 1 {
		switch name[0] {
		case 'a' ..= 'z':
			return name[0]
		case 'A' ..= 'Z':
			return name[0] + 32
		}
	}
	return u8(code) + 32 if code >= 'A' && code <= 'Z' else 0
}

hovering :: proc(r: Rect) -> bool {
	return !ui.blocked && inside(r)
}

inside :: proc(r: Rect) -> bool {
	return ui.mouse.x >= r.x && ui.mouse.x < r.x + r.width && ui.mouse.y >= r.y && ui.mouse.y < r.y + r.height
}

// ---- Controls ------------------------------------------------------------------------------

// The behaviour of a button, with a wash under the mouse and a ring under the keyboard. `help` shows
// when the mouse rests on it, with the keys that do the same.
button :: proc(id: Id, r: Rect, p: Palette, help := "", keys := "", focusable := true) -> bool {
	over := hovering(r)
	if over {
		ui.pointer = .POINTING_HAND
		if ui.pressed do ui.active = id
		if help != "" || keys != "" do want_tip(id, r, help, keys)
	}
	fill_round(r, 6, faded(p.hover, wash(id, over)))
	told := access_add(.Button, id, help, r, clicks = true)
	told.keys = keys
	if focusable {
		told.states += {.Focusable}
		append(&ui.next_order, id)
		if ui.focus == id do stroke_round({r.x - 1, r.y - 1, r.width + 2, r.height + 2}, 7, 1.5, faded(p.brass, 0.7))
	}
	return over && ui.released && ui.active == id || ui.fired == id && focusable || access_pressed(id)
}

@(private = "file")
want_tip :: proc(id: Id, r: Rect, label, keys: string) {
	t := &ui.tip
	if t.id != id do t^ = {id = id, since = ui.now}
	t.wanted, t.r, t.label, t.keys = true, r, label, keys
	t.hushed ||= ui.pressed
	if ui.now < t.since + TIP_AFTER do wake(t.since + TIP_AFTER)
}

// Draws the words for the button under the mouse, once it has rested there.
tip_draw :: proc(w: f32, p: Palette) {
	t := &ui.tip
	defer t.wanted = false
	if !t.wanted do t^ = {}
	if t.id == 0 || t.hushed || ui.now < t.since + TIP_AFTER do return
	SIZE :: f32(11)
	keys := strings.split(t.keys, "+", context.temp_allocator) if t.keys != "" else nil
	width := 16 + text_width(t.label, .Medium, SIZE)
	for k in keys do width += text_width(k, .Medium, SIZE) + 10 + (4 if t.label != "" || k != keys[0] else 0)
	r := Rect{clamp(t.r.x + (t.r.width - width) / 2, 4, max(w - width - 4, 4)), t.r.y + t.r.height + 4, width, 26}
	fill_panel(r, 5, p)
	cy := r.y + r.height / 2
	x := draw_text(t.label, r.x + 8, cy, .Medium, SIZE, p.ink)
	for k, i in keys {
		if t.label != "" || i > 0 do x += 4
		cap_w := text_width(k, .Medium, SIZE) + 10
		fill_round({x, cy - 9, cap_w, 18}, 3, p.raised)
		draw_text(k, x + 5, cy, .Medium, SIZE, p.graphite)
		x += cap_w
	}
}

// A sheet above the window: menus and tips.
fill_panel :: proc(r: Rect, radius: f32, p: Palette) {
	for i in 0 ..< 6 {
		spread := f32(6 - i) * 1.6
		fill_round({r.x - spread, r.y - spread + 4, r.width + 2 * spread, r.height + 2 * spread}, radius + spread, {0, 0, 0, 5})
	}
	fill_round({r.x - 1, r.y - 1, r.width + 2, r.height + 2}, radius + 1, p.rule)
	fill_round(r, radius, p.paper)
}

text_button :: proc(id: Id, label: string, r: Rect, color: rl.Color, p: Palette, help := "", keys := "") -> bool {
	clicked := button(id, r, p, help, keys)
	if help == "" do access_last().name = label
	draw_text(label, r.x + (r.width - text_width(label, .Medium, CHROME)) / 2, r.y + r.height / 2, .Medium, CHROME, color)
	return clicked
}

CHEVRON_W :: f32(12)

// The mark of a button that opens a menu: a 16-unit icon at 12 points.
chevron :: proc(x, cy: f32, color: rl.Color) {
	U :: f32(0.75)
	stroke_line(x + 4.5 * U, cy - 1.5 * U, x + 8 * U, cy + 2 * U, 1.4 * U, color)
	stroke_line(x + 8 * U, cy + 2 * U, x + 11.5 * U, cy - 1.5 * U, 1.4 * U, color)
}

// ---- Scrolling -----------------------------------------------------------------------------

// A pane's scroll position. The wheel moves `to`, and `y` glides after it; the thumb at the pane's
// right edge drags it.
Scroll :: struct {
	y, to, speed: f32,
	grab:         f32, // where on the thumb the mouse holds it
	seen:         f64, // when it last moved
}

WHEEL_STEP :: f32(120)

scroll_jump :: proc(s: ^Scroll, y: f32) {
	s.y, s.to, s.speed = y, y, 0
}

// Answers the wheel and the thumb, and draws the thumb while it is of use.
scroll_update :: proc(s: ^Scroll, name: Id, pane: Rect, content: f32, p: Palette) {
	THUMB, THUMB_HOVER :: f32(6), f32(10)
	limit := max(content - pane.height, 0)
	if hovering(pane) do s.to -= ui.wheel * WHEEL_STEP
	s.to = clamp(s.to, 0, limit)
	was := s.y
	if limit > 0 {
		room := pane.height - 4
		thumb_h := max(room * pane.height / content, 24)
		travel := room - thumb_h
		track := Rect{pane.x + pane.width - 14, pane.y, 14, pane.height}
		top := pane.y + 2 + travel * clamp(s.y / limit, 0, 1)
		over := hovering(track)
		if over && ui.pressed {
			ui.active = name
			on_thumb := ui.mouse.y >= top && ui.mouse.y < top + thumb_h
			s.grab = ui.mouse.y - top if on_thumb else thumb_h / 2
		}
		held := ui.active == name && ui.down
		if held do scroll_jump(s, clamp((ui.mouse.y - s.grab - pane.y - 2) / travel * limit, 0, limit))
		spring(&s.y, &s.speed, s.to, SCROLL, 0.3)
		if s.y != was do s.seen = ui.now
		lately := s.seen > 0 && ui.now < s.seen + 0.75
		if lately do wake(s.seen + 0.75)
		if shows := presence(name, held || over || lately, 0.14, 0.28); shows > 0 {
			width := THUMB + (THUMB_HOVER - THUMB) * presence(name + 1, held || over, 0.12, 0.12)
			top = pane.y + 2 + travel * clamp(s.y / limit, 0, 1)
			color := p.graphite
			color.a = u8(shows * (170 if held else 110))
			fill_round({pane.x + pane.width - 2 - width, top, width, thumb_h}, width / 2, color)
		}
	} else {
		scroll_jump(s, 0)
	}
}

// ---- Editing keys --------------------------------------------------------------------------

clipboard_set :: proc(text: string) {
	rl.SetClipboardText(strings.clone_to_cstring(text, context.temp_allocator))
}

clipboard_get :: proc() -> string {
	raw := rl.GetClipboardText()
	if raw == nil do return ""
	return plain_lines(string(raw))
}

// The text selected last in any window, which the middle button pastes.
selection_get :: proc() -> string {
	if on_wayland() {
		selected := dingSelection()
		defer libc.free(rawptr(selected))
		return strings.clone(plain_lines(string(selected)), context.temp_allocator)
	}
	raw := glfwGetX11SelectionString()
	return plain_lines(string(raw)) if raw != nil else ""
}

// Offers what is selected here to a middle click elsewhere.
selection_set :: proc(text: string) {
	if text == "" do return
	selected := strings.clone_to_cstring(text, context.temp_allocator)
	if on_wayland() do dingSetSelection(selected)
	else do glfwSetX11SelectionString(selected)
}

@(private = "file")
plain_lines :: proc(text: string) -> string {
	plain, _ := strings.replace_all(text, "\r\n", "\n", context.temp_allocator)
	return plain
}

@(private = "file")
one_line :: proc(text: string) -> string {
	line, _ := strings.replace_all(strings.trim_space(text), "\n", " ", context.temp_allocator)
	return line
}

// The keys every text box shares: moving, selecting, deleting, the clipboard and undo. Returns
// true when the key was one of them.
edit_key :: proc(d: ^Document, k: Key_Press, single_line := false) -> bool {
	text := doc_text(d)
	lo, hi := doc_sel(d)
	move :: proc(d: ^Document, to: int, k: Key_Press) {
		doc_select(d, d.anchor if k.shift else to, to)
	}
	#partial switch k.key {
	case .LEFT:
		if lo != hi && !k.shift && !k.ctrl do move(d, lo, k)
		else do move(d, prev_word(text, d.focus) if k.ctrl else prev_char(text, d.focus), k)
		return true
	case .RIGHT:
		if lo != hi && !k.shift && !k.ctrl do move(d, hi, k)
		else do move(d, next_word(text, d.focus) if k.ctrl else next_char(text, d.focus), k)
		return true
	case .BACKSPACE:
		if lo == hi do lo = prev_word(text, lo) if k.ctrl else prev_deleted(text, lo)
		doc_delete(d, lo, hi)
		return true
	case .DELETE:
		if lo == hi do hi = next_word(text, hi) if k.ctrl else next_char(text, hi)
		doc_delete(d, lo, hi)
		return true
	}
	if !k.ctrl || k.alt do return false
	switch k.letter {
	case 'a':
		doc_select(d, 0, len(d.buf))
	case 'c':
		if lo != hi do clipboard_set(text[lo:hi])
	case 'x':
		if k.shift do return false // strikethrough
		if lo != hi {
			clipboard_set(text[lo:hi])
			doc_delete(d, lo, hi)
		}
	case 'v':
		pasted := clipboard_get()
		if single_line do pasted = one_line(pasted)
		doc_insert(d, pasted)
	case 'z':
		if k.shift do doc_redo(d)
		else do doc_undo(d)
	case 'y':
		doc_redo(d)
	case:
		return false
	}
	return true
}

// Underlines what an input method is composing, more so the part it is converting.
draw_composed :: proc(l: ^Layout, d: ^Document, x, y: f32, p: Palette) {
	range, target := composed_in(d)
	if range.lo == range.hi do return
	for line in l.lines[layout_line(l, range.lo):layout_line(l, range.hi) + 1] {
		under := y + line.baseline + 3
		for span in line_spans(l, line, max(range.lo, line.start), min(range.hi, line.end)) do fill_rect({x + span.x, under, span.y - span.x, 1}, p.ink)
		if target.hi <= line.start || target.lo >= line.end do continue
		for span in line_spans(l, line, max(target.lo, line.start), min(target.hi, line.end)) do fill_rect({x + span.x, under, span.y - span.x, 2}, p.ink)
	}
}

// The caret blinks while nothing happens, and stays on after a minute of that.
caret_shows :: proc() -> bool {
	HALF :: 0.6
	idle := ui.now - ui.last_input
	if ui.still || idle > 60 do return true
	turns := int(idle / HALF)
	wake(ui.last_input + f64(turns + 1) * HALF)
	return turns % 2 == 0
}

// A one-line text box over a document of its own.
text_field :: proc(id: Id, box: Text_Box, d: ^Document, r: Rect, hint: string, focused: bool, p: Palette) -> (wants_focus: bool) {
	fill_round(r, 6, p.rule)
	fill_round({r.x + 1, r.y + 1, r.width - 2, r.height - 2}, 5, p.paper)
	append(&ui.next_order, id)
	text := doc_text(d)
	pad: f32 = 10
	room := r.width - 2 * pad
	l := label_layout(text, .Medium, CHROME)
	line := l.lines[0]
	// Long text slides so the caret stays in the box.
	x := r.x + pad - max(line_x(&l, line, d.focus) - room, 0)
	if hovering(r) {
		ui.pointer = .IBEAM
		if ui.pressed {
			ui.active = id
			wants_focus = true
		}
	}
	if hovering(r) && ui.middle_pressed {
		wants_focus = true
		doc_select(d, len(text), len(text))
		at := line_byte(&l, line, ui.mouse.x - x)
		doc_select(d, at, at)
		doc_insert(d, one_line(selection_get()))
		text = doc_text(d)
		l = label_layout(text, .Medium, CHROME)
		line = l.lines[0]
	}
	if ui.active == id && ui.down {
		at := line_byte(&l, line, ui.mouse.x - x)
		doc_select(d, at if ui.pressed && !ui.shift else d.anchor, at)
		if ui.pressed && ui.clicks > 1 do doc_select(d, 0, len(text))
	}
	clip_begin({r.x + pad - 1, r.y, room + 2, r.height})
	cy := r.y + r.height / 2
	told := access_add(.Entry, id, hint, r, clicks = true)
	told.text, told.origin = box, {x, cy - CHROME / 2}
	told.states += {.Editable, .Focusable, .Single_Line, .Selectable_Text}
	wants_focus ||= access_pressed(id)
	if text == "" do draw_text(hint, x, cy, .Medium, CHROME, p.graphite)
	if focused {
		lo, hi := doc_sel(d)
		for span in line_spans(&l, line, lo, hi) do fill_rect({x + span.x, cy - 9, span.y - span.x, 18}, p.selection)
	}
	draw_text(text, x, cy, .Medium, CHROME, p.ink)
	if focused {
		caret := Rect{x + line_x(&l, line, d.focus), cy - 8, 1.5, 16}
		draw_composed(&l, d, x, cy + 0.36 * CHROME - line.baseline, p)
		compose_place(caret)
		if caret_shows() do fill_rect(caret, p.brass)
	}
	clip_end()
	return
}
