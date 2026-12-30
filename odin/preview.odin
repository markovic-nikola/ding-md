package ding

// The preview: the document as a printed page. The text is read into blocks, each set and placed
// once, and the page is kept until the text, its width or its size changes.

import "core:strings"

Link :: struct {
	range: Range, // in its block's text
	url:   string,
}

Page_Text :: struct {
	layout: Layout,
	x, y:   f32,
	links:  []Link,
}

Page_Shape :: struct {
	kind:  enum {
		Rule, // a hairline
		Quote, // the bar beside quoted text
		Plate, // behind a code block
		Bullet,
		Task_Open,
		Task_Done,
	},
	rect:  Rect,
}

Page :: struct {
	texts:    [dynamic]Page_Text,
	shapes:   [dynamic]Page_Shape,
	headings: [dynamic]f32, // each heading's top, in the order `headings` lists them
	height:   f32,
}

@(private = "file")
Setter :: struct {
	page:  ^Page,
	type:  Type,
	zoom:  f32,
	y:     f32,
	gap:   f32, // the space owed before the next block
	first: bool, // the next block opens the page, a quote or an item, so nothing is owed
}

// Everything is allocated with `context.allocator`, which the caller frees as a whole.
page_make :: proc(text: string, width, zoom: f32) -> (page: Page) {
	s := Setter{page = &page, type = page_type(zoom), zoom = zoom, first = true}
	page.texts = make([dynamic]Page_Text)
	page.shapes = make([dynamic]Page_Shape)
	page.headings = make([dynamic]f32)
	lines := strings.split_lines(text)
	set_blocks(&s, lines, 0, width, false)
	page.height = s.y
	return
}

// Sets the blocks in `lines` in the column from `x`. Quotes and list items hold blocks of their
// own, so their lines come back through here without the marker. `tight` is inside a list item.
@(private = "file")
set_blocks :: proc(s: ^Setter, lines: []string, x, width: f32, tight: bool) {
	i := 0
	for i < len(lines) {
		line := lines[i]
		rest := strings.trim_left_space(line)
		indent := len(line) - len(rest)

		if rest == "" {
			i += 1
			continue
		}
		if is_fence(rest) {
			fence := rest[:3]
			first := i + 1
			i = first
			for i < len(lines) && !strings.has_prefix(strings.trim_left_space(lines[i]), fence) do i += 1
			set_code(s, lines[first:i], indent, x, width)
			i += 1
			continue
		}
		if is_rule(rest) {
			block_gap(s, 24 * s.zoom)
			append(&s.page.shapes, Page_Shape{.Rule, {x, s.y, width, 1}})
			s.y += 1
			s.gap = 24 * s.zoom
			i += 1
			continue
		}
		if level := heading_level(rest); level > 0 {
			before := [4]f32{0, 0, 28, 20}
			after := [4]f32{0, 14, 10, 8}
			l := min(level, 3)
			block_gap(s, before[l] * s.zoom)
			append(&s.page.headings, s.y)
			title := strings.trim_space(strings.trim_right(strings.trim_space(rest[level:]), "#"))
			set_text(s, title, x, width, u8(l))
			s.gap = after[l] * s.zoom
			i += 1
			continue
		}
		if rest[0] == '>' {
			inner := make([dynamic]string)
			for i < len(lines) {
				t := strings.trim_left_space(lines[i])
				if t == "" || (t[0] != '>' && starts_block(lines, i)) do break
				if t[0] == '>' do t = t[2:] if strings.has_prefix(t, "> ") else t[1:]
				append(&inner, t)
				i += 1
			}
			block_gap(s, 16 * s.zoom)
			top := s.y
			step := 18 * s.zoom
			s.first = true
			set_blocks(s, inner[:], x + step, width - step, false)
			s.first = false
			append(&s.page.shapes, Page_Shape{.Quote, {x, top, 2, s.y - top}})
			s.gap = 16 * s.zoom
			continue
		}
		if marker, ordered := list_marker(rest); marker > 0 {
			i = set_item(s, lines, i, indent, marker, ordered, x, width, tight)
			continue
		}
		if rest[0] == '|' && i + 1 < len(lines) && is_delimiter_row(lines[i + 1]) {
			first := i
			for i < len(lines) && strings.has_prefix(strings.trim_left_space(lines[i]), "|") do i += 1
			set_table(s, lines[first:i], x, width)
			continue
		}

		// A paragraph: its lines run together, except after two spaces or a backslash.
		b := strings.builder_make()
		for i < len(lines) {
			t := strings.trim_left_space(lines[i])
			if strings.builder_len(b) > 0 && (t == "" || starts_block(lines, i)) do break
			hard := strings.has_suffix(t, "  ") || strings.has_suffix(t, "\\")
			t = strings.trim_right_space(t)
			if hard do t = strings.trim_suffix(t, "\\")
			strings.write_string(&b, t)
			strings.write_byte(&b, '\n' if hard else ' ')
			i += 1
		}
		block_gap(s, (4 if tight else 16) * s.zoom)
		set_text(s, strings.trim_right_space(strings.to_string(b)), x, width, 0)
		s.gap = (4 if tight else 16) * s.zoom
	}
}

// Moves down by the larger of the last block's space after and this one's space before.
@(private = "file")
block_gap :: proc(s: ^Setter, before: f32) {
	if !s.first do s.y += max(before, s.gap)
	s.gap, s.first = 0, false
}

@(private = "file")
is_delimiter_row :: proc(line: string) -> bool {
	t := strings.trim_space(line)
	return strings.has_prefix(t, "|") && is_table_delimiter(t)
}

// Whether line `i` ends a paragraph above it by starting something else.
@(private = "file")
starts_block :: proc(lines: []string, i: int) -> bool {
	t := strings.trim_left_space(lines[i])
	if t == "" || is_fence(t) || is_rule(t) || heading_level(t) > 0 || t[0] == '>' do return true
	if n, _ := list_marker(t); n > 0 do return true
	return t[0] == '|' && i + 1 < len(lines) && is_delimiter_row(lines[i + 1])
}

// One list item with everything indented under it; returns the line after it.
@(private = "file")
set_item :: proc(s: ^Setter, lines: []string, start, indent, marker: int, ordered: bool, x, width: f32, tight: bool) -> int {
	first := strings.trim_left_space(lines[start])
	label := first[:marker - 1]
	body := first[marker:]
	done, task := task_box(body)
	if task do body = body[4:]

	inner := make([dynamic]string)
	append(&inner, body)
	i := start + 1
	blank := false
	for i < len(lines) {
		t := strings.trim_left_space(lines[i])
		in_by := len(lines[i]) - len(t)
		if t == "" {
			blank = true
			append(&inner, "")
			i += 1
			continue
		}
		if in_by > indent && in_by >= min(indent + 2, indent + marker) {
			append(&inner, lines[i][min(in_by, indent + marker):])
		} else if !blank && !starts_block(lines, i) {
			append(&inner, t) // a paragraph carried on without its indent
		} else {
			break
		}
		blank = false
		i += 1
	}

	// Items sit close together; a list keeps its distance from what surrounds it.
	block_gap(s, (4 if tight || is_item_above(lines, start) else 16) * s.zoom)
	u := s.zoom * 1.15
	step := 32 * u
	line_h := s.type.heights[0]
	cy := s.y + baseline_in(.Regular, s.type.sizes[0], line_h) - s.type.sizes[0] * 0.33
	if ordered {
		styles := make([]Style, len(label))
		set_tone(styles, .Graphite)
		l := layout_make(label, styles, s.type, 0)
		append(&s.page.texts, Page_Text{layout = l, x = x + step - 8 * u - l.width, y = s.y})
	} else {
		kind := Page_Shape{.Bullet, {x + 16 * u, cy, 2.4 * u, 0}}
		if task do kind = {.Task_Done if done else .Task_Open, {x + 14 * u, cy, 5.5 * u, 0}}
		append(&s.page.shapes, kind)
	}
	top := s.y
	s.first = true
	set_blocks(s, inner[:], x + step, width - step, true)
	s.first = false
	if s.y == top do s.y += line_h // an empty item still takes a line
	next_item := i < len(lines) && is_item(lines[i])
	s.gap = (4 if tight || next_item else 16) * s.zoom
	return i
}

@(private = "file")
is_item :: proc(line: string) -> bool {
	n, _ := list_marker(strings.trim_left_space(line))
	return n > 0
}

@(private = "file")
is_item_above :: proc(lines: []string, i: int) -> bool {
	for j := i - 1; j >= 0; j -= 1 {
		t := strings.trim_left_space(lines[j])
		if t == "" do continue
		return is_item(lines[j]) || len(t) < len(lines[j])
	}
	return false
}

@(private = "file")
set_code :: proc(s: ^Setter, lines: []string, indent: int, x, width: f32) {
	b := strings.builder_make()
	for l, i in lines {
		if i > 0 do strings.write_byte(&b, '\n')
		cut := 0
		for cut < min(indent, len(l)) && l[cut] == ' ' do cut += 1
		strings.write_string(&b, l[cut:])
	}
	text := strings.to_string(b)
	styles := make([]Style, len(text))
	add_flags(styles, {.Mono})
	type := s.type
	type.heights[0] = 20 * 1.15 * s.zoom
	type.sizes[0] = type.code_size
	pad := 12 * s.zoom
	block_gap(s, 16 * s.zoom)
	l := layout_make(text, styles, type, width - 2 * pad)
	append(&s.page.shapes, Page_Shape{.Plate, {x, s.y, width, l.height + 2 * pad}})
	append(&s.page.texts, Page_Text{layout = l, x = x + pad, y = s.y + pad})
	s.y += l.height + 2 * pad
	s.gap = 16 * s.zoom
}

@(private = "file")
set_table :: proc(s: ^Setter, lines: []string, x, width: f32) {
	Cell :: struct {
		text:   string,
		styles: []Style,
		links:  []Link,
	}
	rows := make([dynamic][]Cell)
	widths := make([dynamic]f32)
	for line, i in lines {
		if i == 1 do continue // the delimiter row
		words := split_cells(line)
		cells := make([]Cell, len(words))
		for w, col in words {
			styles, links := inline_styles(w, 0)
			if i == 0 do add_flags(styles, {.Bold})
			cells[col] = {w, styles, links}
			natural := layout_make(w, styles, s.type, 0).width
			if col == len(widths) do append(&widths, 0)
			widths[col] = max(widths[col], natural)
		}
		append(&rows, cells)
	}
	gap := 20 * s.zoom
	total := -gap
	for w in widths do total += w + gap
	if total > width {
		room := width - gap * f32(len(widths) - 1)
		shrink := room / (total - gap * f32(len(widths) - 1))
		for &w in widths do w = max(w * shrink, 40)
		total = width
	}
	pad := 6.25 * s.zoom
	block_gap(s, 16 * s.zoom)
	for cells in rows {
		s.y += pad
		cx, tallest := x, s.type.heights[0]
		for c, col in cells {
			// A hair wider than measured, so rounding never wraps a cell that fits.
			l := layout_make(c.text, c.styles, s.type, widths[col] + 0.5)
			append(&s.page.texts, Page_Text{l, cx, s.y, c.links})
			cx += widths[col] + gap
			tallest = max(tallest, l.height)
		}
		s.y += tallest + pad
		append(&s.page.shapes, Page_Shape{.Rule, {x, s.y, total, 1}})
	}
	s.gap = 16 * s.zoom
}

// A row's cells, without the outer pipes; `\|` stays inside a cell.
split_cells :: proc(row: string) -> []string {
	r := strings.trim_prefix(strings.trim_space(row), "|")
	out := make([dynamic]string)
	start := 0
	for i in 0 ..< len(r) {
		if r[i] != '|' || (i > 0 && r[i - 1] == '\\') do continue
		append(&out, strings.trim_space(r[start:i]))
		start = i + 1
	}
	if last := strings.trim_space(r[start:]); last != "" do append(&out, last)
	return out[:]
}

@(private = "file")
set_text :: proc(s: ^Setter, text: string, x, width: f32, level: u8) {
	styles, links := inline_styles(text, level)
	l := layout_make(text, styles, s.type, width)
	append(&s.page.texts, Page_Text{l, x, s.y, links})
	s.y += l.height
}

// The look of a block's words, its syntax hidden, and where its links go.
@(private = "file")
inline_styles :: proc(text: string, level: u8) -> ([]Style, []Link) {
	marks := make([dynamic]Mark)
	scan_inline(text, 0, &marks, escapes = true)
	styles := page_styles(text, marks[:], nil, context.allocator)
	links := make([dynamic]Link)
	for m in marks {
		if m.kind != .Link do continue
		target := text[m.hi + 2:]
		target = target[:strings.index_byte(target, ')')]
		if space := strings.index_byte(target, ' '); space >= 0 do target = target[:space] // a title follows
		append(&links, Link{{m.lo, m.hi}, target})
	}
	if level > 0 {
		for &st in styles {
			st.level = level
			st.flags += {.Bold}
		}
	}
	return styles, links[:]
}

// Draws the page with its corner at (x, y), and returns the link under the mouse.
page_draw :: proc(page: ^Page, x, y: f32, pane: Rect, p: Palette) -> (link: string) {
	top, bottom := pane.y, pane.y + pane.height
	for shape in page.shapes {
		r := shape.rect
		r.x += x
		r.y += y
		if r.y > bottom || r.y + max(r.height, 20) < top do continue
		switch shape.kind {
		case .Rule:
			fill_rect(r, p.rule)
		case .Quote:
			fill_rect(r, p.brass)
		case .Plate:
			fill_round(r, 6, p.rule)
			fill_round({r.x + 1, r.y + 1, r.width - 2, r.height - 2}, 5, p.raised)
		case .Bullet:
			fill_circle(r.x, r.y, r.width, p.graphite)
		case .Task_Open, .Task_Done:
			draw_task_box(r.x, r.y, r.width, shape.kind == .Task_Done, p.graphite, p.brass, p.paper)
		}
	}
	for &t in page.texts {
		if y + t.y > bottom || y + t.y + t.layout.height < top do continue
		layout_draw(&t.layout, x + t.x, y + t.y, top, bottom, p)
		if !hovering(pane) || len(t.links) == 0 do continue
		g := layout_glyph(&t.layout, ui.mouse.x - x - t.x, ui.mouse.y - y - t.y) or_continue
		link = link_at(&t, g.at)
	}
	return
}

// Where the link at byte `at` of a block goes. Around a picture the outer link, found first, wins.
link_at :: proc(t: ^Page_Text, at: int) -> string {
	for l in t.links {
		if at >= l.range.lo && at < l.range.hi do return l.url
	}
	return ""
}
