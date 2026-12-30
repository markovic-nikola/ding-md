package ding

// The preview: the document as a printed page. The text is read into blocks, each set and placed
// once, and the page is kept until the text, its width or its size changes.

import "core:fmt"
import "core:strings"

Link :: struct {
	range: Range, // in its block's text
	url:   string,
}

Page_Text :: struct {
	layout: Layout,
	x, y:   f32,
	links:  []Link,
	text:   string,
	marker: bool, // a list item's number, which can't be selected
	// What copying puts before it: the space since the text above, and a list item's marker.
	before: string,
	lead:   string,
}

Page_Shape :: struct {
	kind:    enum {
		Rule, // a hairline
		Quote, // the bar beside quoted text
		Plate, // behind a code block
		Added, // behind a diff's lines
		Removed,
		Bullet,
		Task_Open,
		Task_Done,
		Picture,
	},
	rect:    Rect,
	picture: ^Picture,
}

// What a part of the page is, for screen readers.
Page_Node :: struct {
	role:         Role,
	parent:       int, // -1 for the page
	text:         int, // whose words it has, or -1
	r:            Rect, // for one without
	name:         string,
	done:         bool, // a task's box
	level:        int,
	place, count: int,
	cell, size:   [2]int,
}

Page :: struct {
	nodes:    [dynamic]Page_Node,
	texts:    [dynamic]Page_Text,
	shapes:   [dynamic]Page_Shape,
	headings: [dynamic]f32, // each heading's top, in the order `headings` lists them
	keep:     [dynamic][2]f32, // what paper keeps on one sheet: a heading with its first words, a short piece of code
	height:   f32,
}

// A place in the page's text.
Page_Place :: struct {
	text, at: int,
}

@(private = "file")
Setter :: struct {
	page:   ^Page,
	pictures: Picture_Source,
	type:   Type,
	zoom:   f32,
	y:      f32,
	gap:    f32, // the space owed before the next block
	first:  bool, // the next block opens the page, a quote or an item, so nothing is owed
	before: string, // for the next text, see Page_Text
	lead:   string,
	cols:   int, // how far a copied list marker is indented
	inside: int, // the node that holds what's set, or -1
}

// The space before and after each kind of block, at 100%; the larger of two that meet counts.
@(private = "file")
Margin :: [2]f32
@(private = "file")
HEADING_MARGINS := [4]Margin{{}, {0, 14}, {28, 10}, {20, 8}}
@(private = "file")
PARAGRAPH_MARGIN :: Margin{0, 12}
@(private = "file")
LIST_MARGIN :: Margin{8, 12}
@(private = "file")
ITEM_GAP :: f32(4)
@(private = "file")
QUOTE_MARGIN :: Margin{16, 16}
@(private = "file")
RULE_MARGIN :: Margin{32, 32}
@(private = "file")
TABLE_MARGIN :: Margin{10, 16}
@(private = "file")
CODE_MARGIN :: Margin{12, 24}
@(private = "file")
PICTURE_MARGIN :: Margin{24, 24}

// Where the page gets its pictures: `get` answers an image's markup with the picture and the size it
// takes in a column `width` wide, or nil when there is none to show.
Picture_Source :: struct {
	get:  proc(data: rawptr, markup: string, width: f32) -> (^Picture, [2]f32),
	data: rawptr,
}

// Everything is allocated with `context.allocator`, which the caller frees as a whole. Images
// without a picture show their alt text. `print` is for paper.
page_make :: proc(text: string, width, zoom: f32, pictures := Picture_Source{}, print := false) -> (page: Page) {
	s := Setter{page = &page, pictures = pictures, type = page_type(zoom), zoom = zoom, first = true, inside = -1}
	s.type.print = print
	s.type.code_pad = 3.5 * zoom
	page.nodes = make([dynamic]Page_Node)
	page.texts = make([dynamic]Page_Text)
	page.shapes = make([dynamic]Page_Shape)
	page.headings = make([dynamic]f32)
	page.keep = make([dynamic][2]f32)
	set_blocks(&s, blocks_read(text), 0, width, false)
	page.height = s.y
	return
}

// Sets blocks in the column from `x`. Quotes and list items hold blocks of their own, which come
// back through here.
@(private = "file")
set_blocks :: proc(s: ^Setter, blocks: []Block, x, width: f32, in_item: bool) {
	for block in blocks {
		if s.lead == "" do s.before = "\n\n"
		switch block.kind {
		case .Paragraph:
			// The words of an item sit close; what follows them inside it keeps its distance.
			opens := in_item && s.first
			set_paragraph(s, block.text, x, width, 8 if in_item else PARAGRAPH_MARGIN[0])
			if !opens do s.gap = max(s.gap, PARAGRAPH_MARGIN[1] * s.zoom)
		case .Heading:
			margin := HEADING_MARGINS[min(block.level, 3)]
			block_gap(s, margin[0])
			if block.outlined do append(&s.page.headings, s.y)
			append(&s.page.keep, [2]f32{s.y, 0})
			set_text(s, block.text, x, width, u8(block.level))
			s.page.keep[len(s.page.keep) - 1][1] = s.y + margin[1] * s.zoom + s.type.heights[0]
			s.gap = margin[1] * s.zoom
		case .Code:
			set_code(s, block.text, block.tag, x, width)
		case .Rule:
			block_gap(s, RULE_MARGIN[0])
			append(&s.page.shapes, Page_Shape{kind = .Rule, rect = {x, s.y, width, 0}})
			s.gap = RULE_MARGIN[1] * s.zoom
		case .Quote:
			block_gap(s, QUOTE_MARGIN[0])
			top := s.y
			step := 18 * s.zoom
			rtl := block_rtl(block)
			s.first = true
			held := node_open(s, {role = .Block_Quote}, x, width)
			set_blocks(s, block.children, x if rtl else x + step, width - step, false)
			node_close(s, held)
			s.first = false
			append(&s.page.shapes, Page_Shape{kind = .Quote, rect = {x + width - 2 if rtl else x, top, 2, s.y - top}})
			s.gap = QUOTE_MARGIN[1] * s.zoom
		case .List:
			margin := Margin{ITEM_GAP, ITEM_GAP} if in_item else LIST_MARGIN
			block_gap(s, margin[0])
			held := node_open(s, {role = .List}, x, width)
			defer node_close(s, held)
			for item, i in block.children {
				if i > 0 do block_gap(s, ITEM_GAP)
				held_item := node_open(s, {role = .List_Item, place = i + 1, count = len(block.children)}, x, width)
				defer node_close(s, held_item)
				if i > 0 || in_item do s.before = "\n"
				set_item(s, item, block.number + i if block.number >= 0 else -1, x, width)
				s.gap = max(s.gap, ITEM_GAP * s.zoom)
			}
			s.gap = max(s.gap, margin[1] * s.zoom)
		case .Table:
			set_table(s, block, x, width)
		case .Item, .Html:
		}
	}
}

// Starts what holds the nodes of everything set until `node_close`, which takes what this returns.
@(private = "file")
node_open :: proc(s: ^Setter, node: Page_Node, x, width: f32) -> (outside: int) {
	node := node
	node.parent, node.text, node.r = s.inside, -1, {x, s.y, width, 0}
	append(&s.page.nodes, node)
	outside = s.inside
	s.inside = len(s.page.nodes) - 1
	return
}

@(private = "file")
node_close :: proc(s: ^Setter, outside: int) {
	r := &s.page.nodes[s.inside].r
	r.height = s.y - r.y
	s.inside = outside
}

// Describes the page to a screen reader, its corner at (x, y).
page_tell :: proc(page: ^Page, x, y: f32, pane: Rect) {
	if !access_making() do return
	// A node comes after the one that holds it, and before the next that isn't in it.
	open := make([dynamic]int, context.temp_allocator)
	for node, i in page.nodes {
		for len(open) > 0 && open[len(open) - 1] != node.parent {
			pop(&open)
			access_close()
		}
		r, name := node.r, node.name
		if node.text >= 0 && node.text < len(page.texts) {
			t := &page.texts[node.text]
			r, name = {t.x, t.y, t.layout.width, t.layout.height}, text_shown(t, {0, len(t.text)})
		}
		r.x += x
		r.y += y
		told := access_open(node.role, id("page", i), name, r)
		append(&open, i)
		if r.y > pane.y + pane.height || r.y + r.height < pane.y do told.states -= {.Showing}
		told.level, told.place, told.count, told.cell, told.size = node.level, node.place, node.count, node.cell, node.size
		if node.role == .Check_Box {
			told.states += {.Checkable, .Read_Only}
			if node.done do told.states += {.Checked}
		}
	}
	for _ in open do access_close()
}

// Moves down by the larger of the last block's space after and this one's space before.
@(private = "file")
block_gap :: proc(s: ^Setter, before: f32) {
	if !s.first do s.y += max(before * s.zoom, s.gap)
	s.gap, s.first = 0, false
}

// A paragraph's words, with the pictures among them as blocks of their own.
@(private = "file")
set_paragraph :: proc(s: ^Setter, text: string, x, width, before: f32) {
	from := 0
	if s.pictures.get != nil {
		marks := make([dynamic]Mark)
		scan_inline(text, 0, &marks, escapes = true)
		for m in marks {
			if m.kind != .Image || m.lo < from do continue
			picture, size := s.pictures.get(s.pictures.data, text[m.lo:m.hi], width)
			if picture == nil do continue
			if words := strings.trim_space(text[from:m.lo]); words != "" {
				block_gap(s, before)
				set_text(s, words, x, width, 0)
				s.before = "\n\n"
			}
			block_gap(s, PICTURE_MARGIN[0])
			append(&s.page.shapes, Page_Shape{.Picture, {x, s.y, size.x, size.y}, picture})
			alt := text[m.lo + 2:m.hi]
			alt = alt[:max(strings.index(alt, "]("), 0)]
			append(&s.page.nodes, Page_Node{role = .Image, parent = s.inside, text = -1, name = alt, r = {x, s.y, size.x, size.y}})
			s.y += size.y
			s.gap = PICTURE_MARGIN[1] * s.zoom
			from = m.hi
		}
	}
	if words := strings.trim_space(text[from:]) if from > 0 else text; words != "" {
		block_gap(s, before)
		set_text(s, words, x, width, 0)
	}
}

// One list item with everything in it. `number` is -1 for a bullet.
@(private = "file")
set_item :: proc(s: ^Setter, item: Block, number: int, x, width: f32) {
	rtl := block_rtl(item)
	first_shape, first_text := len(s.page.shapes), len(s.page.texts)
	u := s.zoom * 1.15
	step := 32 * u
	line_h := s.type.heights[0]
	cy := s.y + baseline_in(.Regular, s.type.sizes[0], line_h) - s.type.sizes[0] * 0.33
	sign := "- "
	if number >= 0 {
		label := fmt.aprintf("%d.", number)
		sign = fmt.aprintf("%s ", label)
		if rtl do label = fmt.aprintf("\u200F%s", label)
		styles := make([]Style, len(label))
		set_tone(styles, .Muted)
		type := s.type
		type.tabular = true
		l := layout_make(label, styles, type, 0)
		append(&s.page.texts, Page_Text{layout = l, x = x + step - 9 * u - l.width, y = s.y, text = label, marker = true})
	} else if item.task != .None {
		done := item.task == .Done
		sign = "- [x] " if done else "- [ ] "
		append(&s.page.nodes, Page_Node{role = .Check_Box, parent = s.inside, text = len(s.page.texts), done = done, r = {x, s.y, step, line_h}})
		append(&s.page.shapes, Page_Shape{kind = .Task_Done if done else .Task_Open, rect = {x + 9 * u, s.y + (line_h - 16 * u) / 2, 16 * u, 16 * u}})
	} else {
		append(&s.page.shapes, Page_Shape{kind = .Bullet, rect = {x + 16 * u, cy, 2.1 * u, 0}})
	}
	cols := s.cols
	s.lead = strings.concatenate({strings.repeat(" ", cols), sign})
	s.cols += 2 if number < 0 else len(sign)
	top := s.y
	s.first = true
	if rtl do mirror(s, first_shape, first_text, x, width)
	set_blocks(s, item.children, x if rtl else x + step, width - step, true)
	s.first = false
	s.cols, s.lead = cols, ""
	if s.y == top do s.y += line_h // an empty item still takes a line
}

// Which way a block reads, by its first words.
@(private = "file")
block_rtl :: proc(block: Block) -> bool {
	first_letter :: proc(block: Block) -> (rtl, known: bool) {
		if rtl, known = text_rtl(block.text); known do return
		for cells in block.rows do for cell in cells do if rtl, known = text_rtl(cell); known do return
		for child in block.children do if rtl, known = first_letter(child); known do return
		return
	}
	rtl, _ := first_letter(block)
	return rtl
}

// Turns what was set since then about the middle of its column, for blocks that read from right to
// left.
@(private = "file")
mirror :: proc(s: ^Setter, first_shape, first_text: int, x, width: f32) {
	for &shape in s.page.shapes[first_shape:] {
		r := &shape.rect
		r.x = 2 * x + width - r.x - (0 if shape.kind == .Bullet else r.width) // a bullet's is its middle
	}
	for &t in s.page.texts[first_text:] do t.x = 2 * x + width - t.x - t.layout.width
}

@(private = "file")
set_code :: proc(s: ^Setter, text, tag: string, x, width: f32) {
	styles := make([]Style, len(text))
	add_flags(styles, {.Mono})
	highlight(tag, text, styles)
	u := s.zoom * 1.15
	type := s.type
	type.heights[0] = 20 * u
	type.code_size = 13 * u
	type.sizes[0] = type.code_size
	pad := 12 * s.zoom
	block_gap(s, CODE_MARGIN[0])
	l := layout_make(text, styles, type, width - 2 * pad)
	append(&s.page.shapes, Page_Shape{kind = .Plate, rect = {x, s.y, width, l.height + 2 * pad}})
	if is_diff(tag) {
		from: u8
		for line, j in l.lines {
			// A wrapped line goes on as it started.
			if j == 0 || !l.lines[j - 1].soft do from = text[line.start] if line.start < line.end else 0
			if from != '+' && from != '-' do continue
			append(&s.page.shapes, Page_Shape{kind = .Added if from == '+' else .Removed, rect = {x + 1, s.y + pad + line.y, width - 2, line.h}})
		}
	}
	append_text(s, {layout = l, x = x + pad, y = s.y + pad, text = text})
	if len(l.lines) <= 12 do append(&s.page.keep, [2]f32{s.y, s.y + l.height + 2 * pad})
	s.y += l.height + 2 * pad
	s.gap = CODE_MARGIN[1] * s.zoom
}

@(private = "file")
append_text :: proc(s: ^Setter, t: Page_Text, node := Page_Node{role = .Label}) {
	t, node := t, node
	node.parent, node.text = s.inside, len(s.page.texts)
	append(&s.page.nodes, node)
	t.before, t.lead = s.before, s.lead
	s.before, s.lead = "\n\n", ""
	append(&s.page.texts, t)
}

@(private = "file")
set_table :: proc(s: ^Setter, table: Block, x, width: f32) {
	Cell :: struct {
		text:   string,
		styles: []Style,
		links:  []Link,
	}
	type := s.type
	type.tabular = true
	rows := make([dynamic][]Cell)
	widths := make([dynamic]f32)
	for words, i in table.rows {
		cells := make([]Cell, len(words))
		for w, col in words {
			styles, links := inline_styles(w, 0)
			if i == 0 do add_flags(styles, {.Bold})
			cells[col] = {w, styles, links}
			natural := layout_make(w, styles, type, 0).width
			if col == len(widths) do append(&widths, 0)
			widths[col] = max(widths[col], natural)
		}
		append(&rows, cells)
	}
	gap := 20 * s.zoom
	total := -gap / 2
	for w in widths do total += w + gap
	if total > width {
		gaps := gap * (f32(len(widths)) - 0.5)
		shrink := (width - gaps) / (total - gaps)
		for &w in widths do w = max(w * shrink, 40)
		total = width
	}
	first_shape, first_text := len(s.page.shapes), len(s.page.texts)
	pad := 6.25 * s.zoom
	block_gap(s, TABLE_MARGIN[0])
	held := node_open(s, {role = .Table, size = {len(rows), len(widths)}}, x, width)
	defer node_close(s, held)
	for cells, row in rows {
		held_row := node_open(s, {role = .Table_Row}, x, width)
		defer node_close(s, held_row)
		s.y += pad
		cx, tallest := x, s.type.heights[0]
		for c, col in cells {
			// A hair wider than measured, so rounding never wraps a cell that fits.
			l := layout_make(c.text, c.styles, type, widths[col] + 0.5, flush = false)
			append_text(s, {layout = l, x = cx + max(widths[col] - l.width, 0) * table.aligns[col], y = s.y, links = c.links, text = c.text}, {role = .Column_Header if row == 0 else .Table_Cell, cell = {row, col}})
			s.before = "\t"
			cx += widths[col] + gap
			tallest = max(tallest, l.height)
		}
		s.before = "\n"
		s.y += tallest + pad
		append(&s.page.shapes, Page_Shape{kind = .Rule, rect = {x, s.y, total, 0}})
	}
	if block_rtl(table) do mirror(s, first_shape, first_text, x, width)
	s.gap = TABLE_MARGIN[1] * s.zoom
}

@(private = "file")
set_text :: proc(s: ^Setter, text: string, x, width: f32, level: u8) {
	styles, links := inline_styles(text, level)
	l := layout_make(text, styles, s.type, width)
	append_text(s, {layout = l, x = x, y = s.y, links = links, text = text}, {role = .Heading if level > 0 else .Label, level = int(level)})
	s.y += l.height
}

// The look of a block's words, its syntax hidden, and where its links go.
@(private = "file")
inline_styles :: proc(text: string, level: u8) -> ([]Style, []Link) {
	marks := make([dynamic]Mark)
	scan_inline(text, 0, &marks, escapes = true)
	styles := page_styles(text, marks[:], nil, context.allocator)
	links := make([dynamic]Link)
	image: Range
	for m in marks {
		#partial switch m.kind {
		case .Image:
			image = {m.lo, m.hi}
		case .Strike:
			set_tone(styles[m.lo:m.hi], .Ink) // struck words keep their colour here
		case .Link:
			if m.lo >= image.lo && m.hi < image.hi {
				// The alt text of a picture that can't be shown is words like any other, unless there is
				// a link around it.
				outer := len(links) > 0 && links[len(links) - 1].range.hi >= image.hi
				if !outer do set_tone(styles[m.lo:m.hi], .Ink)
				continue
			}
			for &st in styles[m.lo:m.hi] {
				st.tone = .Brass
				st.flags = st.flags - {.Code} + {.Underline}
			}
			append(&links, Link{{m.lo, m.hi}, link_target(text, m)})
		}
	}
	if level > 0 {
		for &st in styles {
			st.level = min(level, 3)
			st.flags += {.Bold}
			if level > 3 && st.tone == .Ink do st.tone = .Muted
		}
	}
	return styles, links[:]
}

// Where a link goes, by the mark on its words.
link_target :: proc(text: string, m: Mark) -> string {
	target := text[m.hi + 2:]
	target = target[:strings.index_byte(target, ')')]
	if space := strings.index_byte(target, ' '); space >= 0 do target = target[:space] // a title follows
	return target
}

// ---- Drawing -------------------------------------------------------------------------------

// Draws the page with its corner at (x, y), what's selected lit, and returns the link under the
// mouse.
page_draw :: proc(page: ^Page, x, y: f32, pane: Rect, p: Palette, selection: [2]Page_Place = {}) -> (link: string) {
	top, bottom := pane.y, pane.y + pane.height
	for shape in page.shapes {
		r := shape.rect
		r.x += x
		r.y += y
		if r.y > bottom || r.y + max(r.height, 20) < top do continue
		switch shape.kind {
		case .Rule:
			r.height = max(0.5, 1 / ui_scale)
			fill_rect(r, p.rule)
		case .Quote:
			fill_rect(r, p.brass)
		case .Plate:
			edge := max(0.5, 1 / ui_scale)
			fill_round(r, 6, p.rule)
			fill_round({r.x + edge, r.y + edge, r.width - 2 * edge, r.height - 2 * edge}, 6 - edge, p.raised)
		case .Added, .Removed:
			fill_rect(r, p.added if shape.kind == .Added else p.removed)
		case .Bullet:
			fill_circle(r.x, r.y, r.width, p.tones[.Muted])
		case .Task_Open, .Task_Done:
			done := shape.kind == .Task_Done
			radius := r.width / 4
			fill_round(r, radius, p.box_done if done else p.box)
			fill_round({r.x + 1, r.y + 1, r.width - 2, r.height - 2}, radius - 1, p.box_fill if done else p.paper)
			if !done do continue
			u := r.width / 16
			cx, cy := r.x + r.width / 2, r.y + r.height / 2
			stroke_line(cx - 3 * u, cy + 0.2 * u, cx - 0.9 * u, cy + 2.4 * u, 1.3 * u, p.tones[.Muted])
			stroke_line(cx - 0.9 * u, cy + 2.4 * u, cx + 3.2 * u, cy - 2.4 * u, 1.3 * u, p.tones[.Muted])
		case .Picture:
			picture_draw(shape.picture, r)
		}
	}
	lo, hi := selected_places(selection)
	for &t, i in page.texts {
		if y + t.y > bottom || y + t.y + t.layout.height < top do continue
		lit: [1]Highlight
		if !t.marker do lit[0] = {selected_range(&t, i, lo, hi), p.selection}
		layout_draw(&t.layout, x + t.x, y + t.y, top, bottom, p, lit[:])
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

// ---- Selecting -----------------------------------------------------------------------------

// The place nearest a point on the page.
page_place :: proc(page: ^Page, x, y: f32) -> (best: Page_Place) {
	nearest := max(f32)
	for &t, i in page.texts {
		if t.marker do continue
		dy := max(t.y - y, y - (t.y + t.layout.height), 0)
		dx := max(t.x - x, x - (t.x + t.layout.width), 0)
		// Up and down come first; side by side only cells of a table compete.
		distance := dy * 10_000 + dx
		if distance >= nearest do continue
		nearest = distance
		best = {i, layout_byte(&t.layout, x - t.x, clamp(y - t.y, 0, t.layout.height))}
	}
	return
}

// From the first place to the last, whichever way it was dragged.
@(private = "file")
selected_places :: proc(s: [2]Page_Place) -> (lo, hi: Page_Place) {
	a, b := s[0], s[1]
	if a.text > b.text || a.text == b.text && a.at > b.at do return b, a
	return a, b
}

@(private = "file")
selected_range :: proc(t: ^Page_Text, i: int, lo, hi: Page_Place) -> Range {
	if i < lo.text || i > hi.text do return {}
	return {lo.at if i == lo.text else 0, min(hi.at, len(t.text)) if i == hi.text else len(t.text)}
}

page_all :: proc(page: ^Page) -> (s: [2]Page_Place) {
	if len(page.texts) == 0 do return
	last := len(page.texts) - 1
	return {{0, 0}, {last, len(page.texts[last].text)}}
}

// What's selected as plain text: the words without their syntax, blocks apart, list items behind
// their markers and table cells behind tabs.
page_copy :: proc(page: ^Page, selection: [2]Page_Place, allocator := context.temp_allocator) -> string {
	lo, hi := selected_places(selection)
	b := strings.builder_make(allocator)
	if lo == hi do return ""
	for &t, i in page.texts {
		if t.marker || i < lo.text || i > hi.text do continue
		range := selected_range(&t, i, lo, hi)
		if i > lo.text do strings.write_string(&b, t.before)
		if range.lo == 0 do strings.write_string(&b, t.lead)
		strings.write_string(&b, text_shown(&t, range))
	}
	return strings.to_string(b)
}

// The words of a text as they show, without their syntax.
@(private = "file")
text_shown :: proc(t: ^Page_Text, range: Range) -> string {
	b := strings.builder_make(context.temp_allocator)
	for line, j in t.layout.lines {
		for g in line_glyphs(&t.layout, line) {
			if g.at >= range.lo && g.at < range.hi && !g.part do strings.write_string(&b, t.text[g.at:g.to])
		}
		if !line.soft && j + 1 < len(t.layout.lines) && line.end >= range.lo && line.end < range.hi do strings.write_byte(&b, '\n')
	}
	return strings.to_string(b)
}
