package ding

// Drawing in points, one frame's input, and the few controls the window needs. Controls are drawn
// and answered in the same call: `button` returns true when it was clicked.

import "core:math"
import "core:strings"
import "core:unicode/utf8"
import rl "vendor:raylib"

Rect :: rl.Rectangle

// ---- Shapes --------------------------------------------------------------------------------

@(private = "file")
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

fill_circle :: proc(x, y, r: f32, color: rl.Color) {
	rl.DrawCircleV({x, y} * ui_scale, r * ui_scale, color)
}

stroke_circle :: proc(x, y, r, thick: f32, color: rl.Color) {
	rl.DrawRing({x, y} * ui_scale, (r - thick) * ui_scale, r * ui_scale, 0, 360, 48, color)
}

stroke_line :: proc(x0, y0, x1, y1, thick: f32, color: rl.Color) {
	a, b, t := [2]f32{x0, y0} * ui_scale, [2]f32{x1, y1} * ui_scale, thick * ui_scale
	rl.DrawLineEx(a, b, t, color)
	rl.DrawCircleV(a, t / 2, color)
	rl.DrawCircleV(b, t / 2, color)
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
	shift:                   bool,
	clicks:                  int, // 1, 2 or 3 for a single, double or triple click
	last_click:              f64,
	last_click_at:           [2]f32,
	keys:                    [dynamic]Key_Press,
	typed:                   [dynamic]u8,
	active:                  string, // the control the mouse went down on
	blocked:                 bool, // a menu is open: nothing under it answers
	pointer:                 rl.MouseCursor,
}

@(private = "file")
REPEATING := [?]rl.KeyboardKey{.LEFT, .RIGHT, .UP, .DOWN, .BACKSPACE, .DELETE, .ENTER, .KP_ENTER, .TAB, .PAGE_UP, .PAGE_DOWN, .Z, .Y, .G, .V, .EQUAL, .MINUS}

// Reads what happened since the last frame; true when anything did.
ui_read_input :: proc() -> (active: bool) {
	clear(&ui.keys)
	clear(&ui.typed)
	mouse := rl.GetMousePosition() / ui_scale
	active = mouse != ui.mouse
	ui.mouse = mouse
	ui.wheel = rl.GetMouseWheelMoveV().y
	ui.down = rl.IsMouseButtonDown(.LEFT)
	ui.pressed = rl.IsMouseButtonPressed(.LEFT)
	ui.released = rl.IsMouseButtonReleased(.LEFT)
	ui.shift = rl.IsKeyDown(.LEFT_SHIFT) || rl.IsKeyDown(.RIGHT_SHIFT)
	active ||= ui.wheel != 0 || ui.down || ui.released
	if ui.pressed {
		now := now_seconds()
		near := abs(mouse.x - ui.last_click_at.x) < 4 && abs(mouse.y - ui.last_click_at.y) < 4
		ui.clicks = ui.clicks % 3 + 1 if near && now - ui.last_click < 0.4 else 1
		ui.last_click, ui.last_click_at = now, mouse
	}
	for key := rl.GetKeyPressed(); key != .KEY_NULL; key = rl.GetKeyPressed() do add_key(key)
	for key in REPEATING {
		if rl.IsKeyPressedRepeat(key) do add_key(key)
	}
	for r := rl.GetCharPressed(); r != 0; r = rl.GetCharPressed() {
		bytes, n := utf8.encode_rune(r)
		append(&ui.typed, ..bytes[:n])
	}
	return active || len(ui.keys) > 0 || len(ui.typed) > 0

	add_key :: proc(key: rl.KeyboardKey) {
		append(&ui.keys, Key_Press {
			key    = key,
			letter = key_letter(key),
			ctrl   = rl.IsKeyDown(.LEFT_CONTROL) || rl.IsKeyDown(.RIGHT_CONTROL),
			shift  = ui.shift,
			alt    = rl.IsKeyDown(.LEFT_ALT),
		})
	}
}

// Shortcuts follow the letters printed on the keys, so Ctrl+Z is right on a QWERTZ keyboard too. A
// layout without Latin letters uses the key's place instead.
@(private = "file")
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

// The behaviour of a button, with a wash under the mouse. `id` is a string that stays put.
button :: proc(id: string, r: Rect, p: Palette) -> bool {
	over := hovering(r)
	if over {
		fill_round(r, 6, p.hover)
		ui.pointer = .POINTING_HAND
		if ui.pressed do ui.active = id
	}
	return over && ui.released && ui.active == id
}

text_button :: proc(id, label: string, r: Rect, color: rl.Color, p: Palette) -> bool {
	clicked := button(id, r, p)
	draw_text(label, r.x + (r.width - text_width(label, .Medium, CHROME)) / 2, r.y + r.height / 2, .Medium, CHROME, color)
	return clicked
}

chevron :: proc(x, y: f32, color: rl.Color) {
	stroke_line(x, y - 1.3, x + 3, y + 1.5, 1.2, color)
	stroke_line(x + 3, y + 1.5, x + 6, y - 1.3, 1.2, color)
}

// A pane's scroll position, moved by the wheel and by dragging the thumb at its right edge.
Scroll :: struct {
	y:    f32,
	grab: f32, // where on the thumb the mouse holds it
}

scroll_update :: proc(s: ^Scroll, id: string, pane: Rect, content: f32, p: Palette) {
	limit := max(content - pane.height, 0)
	if hovering(pane) do s.y -= ui.wheel * 60
	if limit > 0 {
		thumb_h := max(pane.height * pane.height / content, 28)
		travel := pane.height - thumb_h
		track := Rect{pane.x + pane.width - 12, pane.y, 12, pane.height}
		thumb := Rect{track.x + 4, pane.y + travel * clamp(s.y / limit, 0, 1), 5, thumb_h}
		if hovering(track) && ui.pressed {
			ui.active = id
			on_thumb := ui.mouse.y >= thumb.y && ui.mouse.y < thumb.y + thumb_h
			s.grab = ui.mouse.y - thumb.y if on_thumb else thumb_h / 2
		}
		held := ui.active == id && ui.down
		if held do s.y = (ui.mouse.y - s.grab - pane.y) / travel * limit
		if held || hovering(track) {
			thumb.y = pane.y + travel * clamp(s.y / limit, 0, 1)
			color := p.graphite
			color.a = 150 if held else 90
			fill_round(thumb, 2.5, color)
		}
	}
	s.y = clamp(s.y, 0, limit)
}

// ---- Editing keys --------------------------------------------------------------------------

clipboard_set :: proc(text: string) {
	rl.SetClipboardText(strings.clone_to_cstring(text, context.temp_allocator))
}

clipboard_get :: proc() -> string {
	raw := rl.GetClipboardText()
	if raw == nil do return ""
	text, _ := strings.replace_all(string(raw), "\r\n", "\n", context.temp_allocator)
	return text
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
		else do move(d, prev_word(text, d.focus) if k.ctrl else prev_rune(text, d.focus), k)
		return true
	case .RIGHT:
		if lo != hi && !k.shift && !k.ctrl do move(d, hi, k)
		else do move(d, next_word(text, d.focus) if k.ctrl else next_rune(text, d.focus), k)
		return true
	case .BACKSPACE:
		if lo == hi do lo = prev_word(text, lo) if k.ctrl else prev_rune(text, lo)
		doc_delete(d, lo, hi)
		return true
	case .DELETE:
		if lo == hi do hi = next_word(text, hi) if k.ctrl else next_rune(text, hi)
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
		if single_line do pasted, _ = strings.replace_all(strings.trim_space(pasted), "\n", " ", context.temp_allocator)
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

// A one-line text box over a document of its own.
text_field :: proc(id: string, d: ^Document, r: Rect, hint: string, focused: bool, p: Palette) -> (wants_focus: bool) {
	fill_round(r, 6, p.rule)
	fill_round({r.x + 1, r.y + 1, r.width - 2, r.height - 2}, 5, p.paper)
	text := doc_text(d)
	pad: f32 = 10
	room := r.width - 2 * pad
	// Long text slides so the caret stays in the box.
	slide := max(text_width(text[:d.focus], .Medium, CHROME) - room, 0)
	x := r.x + pad - slide
	if hovering(r) {
		ui.pointer = .IBEAM
		if ui.pressed {
			ui.active = id
			wants_focus = true
		}
	}
	if ui.active == id && ui.down {
		at := 0
		for at < len(text) {
			next := next_rune(text, at)
			middle := (text_width(text[:at], .Medium, CHROME) + text_width(text[:next], .Medium, CHROME)) / 2
			if ui.mouse.x - x < middle do break
			at = next
		}
		doc_select(d, at if ui.pressed && !ui.shift else d.anchor, at)
		if ui.pressed && ui.clicks > 1 do doc_select(d, 0, len(text))
	}
	clip_begin({r.x + pad - 1, r.y, room + 2, r.height})
	cy := r.y + r.height / 2
	if text == "" do draw_text(hint, x, cy, .Medium, CHROME, p.graphite)
	if focused {
		lo, hi := doc_sel(d)
		x0, x1 := x + text_width(text[:lo], .Medium, CHROME), x + text_width(text[:hi], .Medium, CHROME)
		fill_rect({x0, cy - 9, x1 - x0, 18}, p.selection)
	}
	draw_text(text, x, cy, .Medium, CHROME, p.ink)
	if focused do fill_rect({x + text_width(text[:d.focus], .Medium, CHROME), cy - 8, 1.5, 16}, p.brass)
	clip_end()
	return
}
