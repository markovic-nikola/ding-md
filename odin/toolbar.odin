package ding

// Live mode's formatting toolbar, and the shortcuts it shows: the single table of tools, with their
// names and keys.

import "core:math"
import rl "vendor:raylib"

Tool :: struct {
	name:   string,
	face:   string, // the letters it shows; those without have an icon
	letter: u8, // with Ctrl, and Shift where `shift` says so
	shift:  bool,
	keys:   string,
}

TOOLS := [Format]Tool {
	.Heading_1  = {name = "Heading 1", face = "H1"},
	.Heading_2  = {name = "Heading 2", face = "H2"},
	.Heading_3  = {name = "Heading 3", face = "H3"},
	.Bold       = {name = "Bold", face = "B", letter = 'b', keys = "Ctrl+B"},
	.Italic     = {name = "Italic", face = "I", letter = 'i', keys = "Ctrl+I"},
	.Strike     = {name = "Strikethrough", face = "S", letter = 'x', shift = true, keys = "Ctrl+Shift+X"},
	.Code       = {name = "Code", letter = 'e', keys = "Ctrl+E"},
	.Link       = {name = "Link", letter = 'k', keys = "Ctrl+K"},
	.Bullets    = {name = "Bulleted list"},
	.Numbers    = {name = "Numbered list"},
	.Tasks      = {name = "Task list"},
	.Quote      = {name = "Quote"},
	.Code_Block = {name = "Code block"},
}

draw_toolbar :: proc(app: ^App, text_x: f32, r: Rect, p: Palette) {
	x := text_x - 7 // the first tool sits over the text's left edge
	access_open(.Tool_Bar, id("toolbar"), "Formatting", {x, r.y + 6, 13 * 32 + 2 * 19 - 2, 30})
	defer access_close()
	for format in Format {
		tool := TOOLS[format]
		if format == .Bold || format == .Bullets {
			fill_rect({x + 8, r.y + 13, 1, 16}, p.rule)
			x += 19
		}
		b := Rect{x, r.y + 6, 30, 30}
		x += 32
		name := id("tool", int(format))
		active := format_active(&app.doc, format)
		color := tint(name, p.brass if active else p.graphite)
		// Pressing a tool leaves the caret in the text, so the keyboard doesn't stop here.
		if button(name, b, p, tool.name, tool.keys, focusable = false) do later(app, .Format, int(format))
		told := access_last()
		told.role = .Toggle_Button
		if active do told.states += {.Pressed}
		cx, cy := b.x + 15, b.y + 15
		if tool.face == "" {
			draw_icon(format, cx - 8, cy - 8, color, p)
			continue
		}
		w := text_width(tool.face, .Semibold, CHROME)
		draw_text(tool.face, cx - w / 2, cy, .Semibold, CHROME, color, format == .Italic)
		if format == .Strike do fill_rect({cx - w / 2 - 1, cy, w + 2, 1.2}, color)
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
	#partial switch format {
	case .Code:
		path(x, y, 1.3, color, {5.5, 4.5}, {2, 8}, {5.5, 11.5})
		path(x, y, 1.3, color, {10.5, 4.5}, {14, 8}, {10.5, 11.5})
	case .Link:
		// Two links of a chain, each a long ring, corner to corner.
		for left in ([2]f32{1.25, 7.25}) {
			ring: [21][2]f32
			for &point, i in ring {
				at := ring_point(f32(i) / 20)
				px, py := left + at.x - 8, at.y
				point = {8 + (px + py) * 0.7071, 8 + (py - px) * 0.7071}
			}
			path(x, y, 1.3, color, ..ring[:])
		}
	case .Bullets:
		for row in 1 ..= 3 {
			fill_circle(x + 3, y + f32(row) * 4, 1.1, color)
			path(x, y, 1.3, color, {6.5, f32(row) * 4}, {13.5, f32(row) * 4})
		}
	case .Numbers:
		path(x, y, 1, color, {2.4, 3.1}, {3.5, 2.5}, {3.5, 6.1})
		path(x, y, 1, color, {2.2, 9.9}, {2.75, 9.45}, {3.6, 9.4}, {4.3, 10.2}, {3.9, 11}, {2.7, 12}, {2.2, 12.9}, {4.4, 12.9})
		for row in ([3]f32{4.3, 8, 11.7}) do path(x, y, 1.3, color, {7, row}, {13.5, row})
	case .Tasks:
		for top in ([2]f32{2.25, 10.25}) do stroke_round({x + 1.2, y + top - 0.55, 4.6, 4.6}, 1.35, 1.1, color)
		path(x, y, 1, color, {2.6, 4}, {3.3, 4.7}, {4.5, 3.2})
		path(x, y, 1.3, color, {7.5, 4}, {13.5, 4})
		path(x, y, 1.3, color, {7.5, 12}, {13.5, 12})
	case .Quote:
		path(x, y, 1.6, color, {3, 3}, {3, 13})
		path(x, y, 1.3, color, {6.5, 5}, {13.5, 5})
		path(x, y, 1.3, color, {6.5, 8}, {13.5, 8})
		path(x, y, 1.3, color, {6.5, 11}, {11, 11})
	case .Code_Block:
		stroke_round({x + 1.1, y + 2.1, 13.8, 11.8}, 2.65, 1.3, color)
		path(x, y, 1.2, color, {6.5, 6.25}, {4.75, 8}, {6.5, 9.75})
		path(x, y, 1.2, color, {9.5, 6.25}, {11.25, 8}, {9.5, 9.75})
	}

	// A point on a ring 7.5 by 4 with round ends, centred on y = 0, `t` of the way around.
	ring_point :: proc(t: f32) -> [2]f32 {
		STRAIGHT :: f32(3.5)
		at := t * 20
		switch {
		case at < 2:
			return {2 + STRAIGHT * at / 2, -2}
		case at < 10:
			turn := (at - 2) / 8 * rl.PI
			return {5.5 + 2 * math.sin(turn), -2 * math.cos(turn)}
		case at < 12:
			return {5.5 - STRAIGHT * (at - 10) / 2, 2}
		}
		turn := (at - 12) / 8 * rl.PI
		return {2 - 2 * math.sin(turn), 2 * math.cos(turn)}
	}
}
