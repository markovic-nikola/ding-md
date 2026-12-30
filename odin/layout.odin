package ding

// Styled text set into wrapped lines, for the editor and the preview alike. Every glyph keeps the
// byte it came from, so a click finds its place in the text and the caret finds its place on the
// page, whatever is hidden between.

import "core:slice"
import "core:unicode"
import "core:unicode/utf8"
import rl "vendor:raylib"

Flag :: enum u8 {
	Bold,
	Italic,
	Mono,
	Strike,
	Code, // on a small raised plate
	Hidden,
	Symbol, // the first byte of syntax drawn as a symbol; the rest of it is hidden
	Underline,
}

Tone :: enum u8 {
	Ink,
	Graphite,
	Brass,
	Dim,
	// What the colours of code in the preview stand for. `highlight` gives them out.
	Muted,
	Comment,
	Punctuation,
	Operator,
	Variable,
	Keyword,
	String,
	Number,
	Type,
	Function,
	Property,
	Regex,
	Attribute,
}

Symbol :: enum u8 {
	Bullet,
	Task_Open,
	Task_Done,
	Quote,
	Rule,
}

// How one byte of the text looks.
Style :: struct {
	flags:  bit_set[Flag;u8],
	tone:   Tone,
	level:  u8, // the heading level, 0 for body text
	symbol: Symbol,
}

Glyph :: struct {
	at, to: int, // the bytes it came from
	id:     Glyph_Id,
	x, w:   f32,
	dx, dy: f32, // where it is drawn, from `x` and the baseline, y up
	size:   f32,
	style:  Style,
	level:  u8, // odd for text that runs from right to left
	part:   bool, // drawn with the glyph before it, such as an accent; it takes no room
}

Line :: struct {
	first, count: int, // its glyphs
	start, end:   int, // its bytes, line break excluded
	y, h:         f32,
	baseline:     f32, // from the layout's top
	soft:         bool, // wrapped: the text carries on, on the next line
	rtl:          bool, // its paragraph runs from right to left
	mixed:        bool, // it holds words that do, so it isn't drawn in the order it is read
}

// A picture shown under the line that names it, in Live mode.
Placed_Picture :: struct {
	at:      int, // the byte its markup ends at
	picture: ^Picture,
	size:    [2]f32,
	y:       f32, // set by the layout
}

Layout :: struct {
	glyphs:   [dynamic]Glyph,
	lines:    [dynamic]Line,
	height:   f32,
	width:    f32, // of the widest line
	code_pad: f32,
	pictures: []Placed_Picture,
}

// ---- Styles --------------------------------------------------------------------------------

// The source as written, with its syntax in graphite.
source_styles :: proc(text: string, marks: []Mark, allocator := context.temp_allocator) -> []Style {
	out := make([]Style, len(text), allocator)
	for m in marks {
		if m.kind in SYNTAX_KINDS do set_tone(out[m.lo:m.hi], .Graphite)
		if m.kind == .Heading do add_flags(out[m.lo:m.hi], {.Bold})
	}
	return out
}

// The source dressed as the page it describes: headings grow, emphasis turns bold or italic, and
// the syntax hides, except on the `editing` lines, where it shows in graphite.
page_styles :: proc(text: string, marks: []Mark, editing: Maybe(Range), allocator := context.temp_allocator) -> []Style {
	out := make([]Style, len(text), allocator)
	touches :: proc(m: Mark, editing: Maybe(Range)) -> bool {
		e, ok := editing.?
		return ok && m.lo <= e.hi && m.hi >= e.lo
	}
	// A code block shows its fences while the caret is anywhere in it.
	open_block := Range{-1, -1}
	for m in marks {
		if m.kind == .Code_Block && touches(m, editing) do open_block = {m.lo, m.hi}
	}
	for m in marks {
		span := out[m.lo:m.hi]
		shown := touches(m, editing)
		switch m.kind {
		case .Syntax:
			set_tone(span, .Graphite)
			if !shown do add_flags(span, {.Hidden})
		case .Syntax_Line:
			if shown || (open_block.lo <= m.lo && m.hi <= open_block.hi) {
				set_tone(span, .Graphite)
				add_flags(span, {.Mono})
				continue
			}
			// A hidden line takes its line break with it, so no blank line is left behind.
			lo, hi := m.lo, m.hi
			if hi < len(text) && text[hi] == '\r' do hi += 1
			if hi < len(text) {
				hi += 1
			} else if lo > 0 {
				lo -= 1
			}
			add_flags(out[lo:hi], {.Hidden})
		case .Keep:
			set_tone(span, .Graphite)
		case .Bullet, .Task_Open, .Task_Done, .Quote, .Rule:
			set_tone(span, .Graphite)
			if shown || len(span) == 0 do continue
			add_flags(span, {.Hidden})
			span[0].flags = {.Symbol}
			#partial switch m.kind {
			case .Bullet:
				span[0].symbol = .Bullet
			case .Task_Open:
				span[0].symbol = .Task_Open
			case .Task_Done:
				span[0].symbol = .Task_Done
			case .Quote:
				span[0].symbol = .Quote
			case .Rule:
				span[0].symbol = .Rule
			}
		case .Heading:
			// From the line's start, so the hashes match the words when they show.
			for &s in out[line_start(text, m.lo):m.hi] {
				s.level = min(m.level, 3)
				s.flags += {.Bold}
			}
		case .Strong, .Table_Head:
			add_flags(span, {.Bold})
		case .Emphasis:
			add_flags(span, {.Italic})
		case .Strike:
			add_flags(span, {.Strike})
			set_tone(span, .Graphite)
		case .Code:
			add_flags(span, {.Mono, .Code})
		case .Link:
			set_tone(span, .Brass)
		case .Mono:
			add_flags(span, {.Mono})
		case .Code_Block, .Image:
		}
	}
	return out
}

add_flags :: proc(span: []Style, flags: bit_set[Flag;u8]) {
	for &s in span do s.flags += flags
}

set_tone :: proc(span: []Style, tone: Tone) {
	for &s in span do s.tone = tone
}

// ---- Setting -------------------------------------------------------------------------------

@(private = "file")
SYMBOL_WIDTHS := [Symbol]f32 {
	.Bullet    = 18,
	.Task_Open = 22,
	.Task_Done = 22,
	.Quote     = 17,
	.Rule      = 60,
}

// Sets `text` in lines no wider than `width` (0 for no limit). `styles` has one entry per byte.
// `pictures` go under the lines that name them, in order. Paragraphs that run from right to left
// end at the right edge of `width`, or of the widest line when not `flush`.
layout_make :: proc(text: string, styles: []Style, type: Type, width: f32, allocator := context.allocator, pictures: []Placed_Picture = nil, flush := true) -> Layout {
	l := Layout{code_pad = type.code_pad, pictures = pictures}
	placed := 0
	l.glyphs = make([dynamic]Glyph, 0, len(text), allocator)
	l.lines = make([dynamic]Line, 0, len(text) / 40 + 1, allocator)
	for start := 0; start <= len(text); {
		// A hidden line break doesn't end the paragraph.
		end := start
		for end < len(text) && (text[end] != '\n' || .Hidden in styles[end].flags) do end += 1
		first := len(l.glyphs)
		shaped := needs_shaping(text[start:end])
		rtl := false
		if shaped {
			rtl = set_shaped(&l, text, styles, start, end, type)
		} else {
			for i := start; i < end; {
				r, n := utf8.decode_rune(text[i:])
				if .Hidden not_in styles[i].flags && r != '\r' do set_plain(&l, r, i, i + n, styles[i], type, len(l.glyphs) > first)
				i += n
			}
		}
		break_lines(&l, text, first, {start = start, end = end, mixed = shaped, rtl = rtl}, type, width)
		for placed < len(l.pictures) && l.pictures[placed].at <= end {
			p := &l.pictures[placed]
			p.y = l.height + PICTURE_GAP
			l.height += p.size.y + 2 * PICTURE_GAP
			placed += 1
		}
		start = end + 1
	}
	room := width if width > 0 && flush else l.width
	for line in l.lines {
		if !line.rtl do continue
		shift := room - line_width(&l, line)
		for &g in line_glyphs(&l, line) do g.x += shift
		l.width = max(l.width, room)
	}
	return l
}

// The face and size a style is set in.
look_of :: proc(s: Style, type: Type) -> (face: Face, size: f32) {
	mono := type.mono || .Mono in s.flags
	bold := .Bold in s.flags
	face = .Print_Mono if mono && type.print else .Mono_Bold if mono && bold else .Mono if mono else .Semibold if bold else type.face
	return face, type.code_size if mono && s.level == 0 else type.sizes[s.level]
}

// Adds the glyph for one character. Until the line is broken, its `x` is the space before it, which
// is there when it is `kerned` with the last one.
set_plain :: proc(l: ^Layout, r: rune, at, to: int, s: Style, type: Type, kerned: bool) {
	g := Glyph{at = at, to = to, style = s}
	if .Symbol in s.flags {
		g.w = SYMBOL_WIDTHS[s.symbol] * type.sizes[0] / (14 * 1.15)
		g.size = type.sizes[0]
	} else {
		face: Face
		face, g.size = look_of(s, type)
		g.id = glyph_id(face, ' ' if r == '\t' else r)
		g.w = g.id.advance * g.size * (4 if r == '\t' else 1)
		if type.tabular && r >= '0' && r <= '9' {
			g.w = glyph_id(face, '0').advance * g.size
			g.dx = (g.w - g.id.advance * g.size) / 2
		}
		if kerned {
			prev := l.glyphs[len(l.glyphs) - 1]
			if r != '\t' && .Symbol not_in prev.style.flags && prev.size == g.size do g.x = kerning(prev.id, g.id) * g.size
		}
	}
	append(&l.glyphs, g)
}

// Breaks a paragraph, whose glyphs start at `first`, into lines. `whole` is the paragraph as one.
@(private = "file")
break_lines :: proc(l: ^Layout, text: string, first: int, whole: Line, type: Type, width: f32) {
	line := whole
	line.first = first
	x: f32
	break_at := -1 // the glyph a full line would wrap before
	in_word := false // whether a - or / comes after a letter; `--flag` and `://` hold together
	for i := first; i < len(l.glyphs); i += 1 {
		g := &l.glyphs[i]
		if g.part {
			g.x = l.glyphs[i - 1].x
			continue
		}
		code := .Code in g.style.flags
		x += g.x
		if i == first && code || i > line.first && (.Code in l.glyphs[i - 1].style.flags) != code do x += l.code_pad
		g.x = x
		r := rune_at(text, g.at)
		space := r == ' ' || r == '\t'
		if width > 0 && !space && x + g.w > width && i > line.first {
			b := break_at if break_at > line.first else i
			line.end, line.soft = l.glyphs[b].at, true
			finish(l, line, text, type, b)
			line.first, line.start = b, line.end
			shift := l.glyphs[b].x
			for &moved in l.glyphs[b:i + 1] do moved.x -= shift
			x -= shift
			break_at = -1
		}
		x += g.w
		if space || is_wide(r) || (r == '-' || r == '/') && in_word {
			break_at = i + 1
			for break_at < len(l.glyphs) && l.glyphs[break_at].part do break_at += 1
		}
		in_word = unicode.is_letter(r) || unicode.is_digit(r)
	}
	line.end, line.soft = whole.end, false
	finish(l, line, text, type, len(l.glyphs))
	return

	// Scripts written without spaces break anywhere.
	is_wide :: proc(r: rune) -> bool {return r >= 0x2E80 && r <= 0xFFDC}

	finish :: proc(l: ^Layout, whole: Line, text: string, type: Type, end: int) {
		line := whole
		line.count = end - line.first
		line.y = l.height
		line.h = type.heights[0]
		size := type.sizes[0]
		gs := line_glyphs(l, line)
		if line.mixed {
			line.mixed = line.rtl
			for g in gs do line.mixed ||= g.level > 0
		}
		if line.mixed {
			_, inked := place_mixed(l, &line, text)
			l.width = max(l.width, inked)
		}
		for g in gs {
			line.h = max(line.h, type.heights[g.style.level])
			size = max(size, g.size)
			if !line.mixed && !is_blank(text, g) do l.width = max(l.width, g.x + g.w)
		}
		line.baseline = line.y + baseline_in(.Mono if type.mono else .Regular, size, line.h)
		l.height += line.h
		append(&l.lines, line)
	}
}

// Whether a glyph leaves nothing to see at the end of a line.
@(private = "file")
is_blank :: proc(text: string, g: Glyph) -> bool {
	return .Symbol in g.style.flags || text[g.at] == ' ' || text[g.at] == '\t'
}

// ---- Places --------------------------------------------------------------------------------

// The line holding byte `at`.
layout_line :: proc(l: ^Layout, at: int) -> int {
	lo, hi := 0, len(l.lines) - 1
	for lo < hi {
		mid := (lo + hi + 1) / 2
		if l.lines[mid].start <= at do lo = mid
		else do hi = mid - 1
	}
	return lo
}

// A line's glyphs, as they are read.
line_glyphs :: proc(l: ^Layout, line: Line) -> []Glyph {
	return l.glyphs[line.first:line.first + line.count]
}

// A line's glyphs, from the left.
line_drawn :: proc(l: ^Layout, line: Line) -> []Glyph {
	gs := line_glyphs(l, line)
	if !line.mixed do return gs
	drawn := slice.clone(gs, context.temp_allocator)
	slice.stable_sort_by(drawn, proc(a, b: Glyph) -> bool {return a.x < b.x})
	return drawn
}

// Where a line ends on the right.
line_width :: proc(l: ^Layout, line: Line) -> (w: f32) {
	for g in line_glyphs(l, line) do w = max(w, g.x + g.w)
	return
}

// The side of a glyph that comes before it, or after it, as it is read.
@(private = "file")
glyph_edge :: proc(g: Glyph, after: bool) -> f32 {
	return g.x + g.w if (g.level % 2 == 1) != after else g.x
}

// Where byte `at` sits across its line.
line_x :: proc(l: ^Layout, line: Line, at: int) -> f32 {
	gs := line_glyphs(l, line)
	for g in gs {
		if g.at >= at && !g.part do return glyph_edge(g, after = false)
	}
	#reverse for g in gs do if !g.part do return glyph_edge(g, after = true)
	return 0
}

// The byte nearest `x` on a line.
line_byte :: proc(l: ^Layout, line: Line, x: f32) -> int {
	gs := line_glyphs(l, line)
	nearest, distance := -1, max(f32)
	for g, i in gs {
		if g.w <= 0 do continue
		away := max(g.x - x, x - g.x - g.w, 0)
		if away < distance do nearest, distance = i, away
		if away == 0 do break
	}
	if nearest < 0 do return line.end
	g := gs[nearest]
	if (x < g.x + g.w / 2) != (g.level % 2 == 1) do return g.at
	for after in gs[nearest + 1:] do if !after.part do return after.at
	// The end of a wrapped line belongs to the next one, so stop before its last character.
	return g.at if line.soft else line.end
}

// The parts of a line that text[lo:hi] covers, as left and right edges. Words of the other
// direction can split it.
line_spans :: proc(l: ^Layout, line: Line, lo, hi: int) -> [][2]f32 {
	out := make([dynamic][2]f32, context.temp_allocator)
	if !line.mixed {
		append(&out, [2]f32{line_x(l, line, lo), line_x(l, line, hi)})
		return out[:]
	}
	for g in line_drawn(l, line) {
		if g.at < lo || g.at >= hi || g.w <= 0 do continue
		if n := len(out); n > 0 && g.x - out[n - 1].y < 0.01 + l.code_pad do out[n - 1].y = g.x + g.w
		else do append(&out, [2]f32{g.x, g.x + g.w})
	}
	return out[:]
}

// The place one step to the left or right of byte `at`, across a line whose words run both ways.
// At the line's edge it goes on to the line before or after.
layout_step :: proc(l: ^Layout, at: int, right: bool) -> int {
	i := layout_line(l, at)
	line := l.lines[i]
	here := line_x(l, line, at)
	best, distance := -1, max(f32)
	stop :: proc(best: ^int, distance: ^f32, away: f32, to: int) {
		if away > 0.01 && away < distance^ do best^, distance^ = to, away
	}
	way: f32 = 1 if right else -1
	for g in line_glyphs(l, line) {
		if g.w > 0 do stop(&best, &distance, (glyph_edge(g, after = false) - here) * way, g.at)
	}
	if !line.soft do stop(&best, &distance, (line_x(l, line, line.end) - here) * way, line.end)
	if best >= 0 do return best
	if right != line.rtl do return l.lines[i + 1].start if i + 1 < len(l.lines) else line.end
	if i == 0 do return line.start
	before := l.lines[i - 1]
	return line_glyphs(l, before)[before.count - 1].at if before.soft && before.count > 0 else before.end
}

line_at_y :: proc(l: ^Layout, y: f32) -> int {
	lo, hi := 0, len(l.lines) - 1
	for lo < hi {
		mid := (lo + hi + 1) / 2
		if l.lines[mid].y <= y do lo = mid
		else do hi = mid - 1
	}
	return lo
}

layout_byte :: proc(l: ^Layout, x, y: f32) -> int {
	return line_byte(l, l.lines[line_at_y(l, y)], x)
}

// The glyph right under a point, or none.
layout_glyph :: proc(l: ^Layout, x, y: f32) -> (g: Glyph, ok: bool) {
	if y < 0 || y >= l.height do return
	for under in line_glyphs(l, l.lines[line_at_y(l, y)]) {
		if x >= under.x && x < under.x + under.w do return under, true
	}
	return
}

// ---- Drawing -------------------------------------------------------------------------------

Highlight :: struct {
	range: Range,
	color: rl.Color,
}

// Draws the lines between `top` and `bottom` (in window points) with the layout's corner at (x, y).
layout_draw :: proc(l: ^Layout, x, y, top, bottom: f32, p: Palette, highlights: []Highlight = nil) {
	for i in line_at_y(l, top - y) ..< len(l.lines) {
		line := l.lines[i]
		if y + line.y > bottom do break
		gs := line_drawn(l, line)

		for h in highlights {
			if h.range.hi <= line.start || h.range.lo > line.end || h.range.lo >= h.range.hi do continue
			if line.soft && h.range.lo == line.end do continue // that place is on the next line
			for span in line_spans(l, line, max(h.range.lo, line.start), min(h.range.hi, line.end)) {
				fill_rect({x + span.x, y + line.y, span.y - span.x, line.h}, h.color)
			}
			// The line break shows as a little more.
			if h.range.hi > line.end do fill_rect({x + line_x(l, line, line.end) - (6 if line.rtl else 0), y + line.y, 6, line.h}, h.color)
		}

		// Plates behind inline code, one per run.
		for j := 0; j < len(gs); j += 1 {
			if .Code not_in gs[j].style.flags do continue
			first := gs[j]
			for j + 1 < len(gs) && (.Code in gs[j + 1].style.flags) do j += 1
			last := gs[j]
			if l.code_pad > 0 {
				fill_round({x + first.x - l.code_pad, y + line.baseline - first.size * 0.83, last.x + last.w - first.x + 2 * l.code_pad, first.size * 1.1}, 4, faded(p.ink, 0.08))
			} else {
				fill_round({x + first.x - 2, y + line.baseline - first.size, last.x + last.w - first.x + 4, first.size * 1.3}, 3, p.raised)
			}
		}

		base := y + line.baseline
		for g in gs {
			color := tone_color(p, g.style.tone)
			if .Symbol in g.style.flags {
				draw_symbol(g, x + g.x, y + line.y, line.h, base, color, p)
				continue
			}
			draw_glyph(g.id, x + g.x + g.dx, base - g.dy, g.size, color, .Italic in g.style.flags, .Bold in g.style.flags && (g.id.face == .Mono || g.id.face == .Print_Mono))
			if .Strike in g.style.flags do fill_rect({x + g.x, base - g.size * 0.3, g.w, 1}, color)
			if .Underline in g.style.flags do fill_rect({x + g.x, base + 2, g.w, 1}, faded(color, 0.4))
		}
	}
}

@(private = "file")
draw_symbol :: proc(g: Glyph, x, y, h, base: f32, color: rl.Color, p: Palette) {
	dim := g.style.tone == .Dim
	accent := color if dim else p.brass
	u := g.size / 16.1 // drawn for body text at 100%
	// Right to left, it stands as far from the other side.
	from :: proc(g: Glyph, x, left, width: f32) -> f32 {
		return x + g.w - left - width if g.level % 2 == 1 else x + left
	}
	cy := base - g.size * 0.33
	switch g.style.symbol {
	case .Bullet:
		fill_circle(from(g, x, 4.5 * u, 0), cy, 2.6 * u, color)
	case .Task_Open, .Task_Done:
		draw_task_box(from(g, x, 7 * u, 0), cy, 6 * u, g.style.symbol == .Task_Done, color, accent, p.paper)
	case .Quote:
		fill_rect({from(g, x, 0, 4.5 * u), y + 3.5 * u, 4.5 * u, 19 * u}, accent)
	case .Rule:
		for i in 0 ..< 3 do fill_circle(from(g, x, (3 + f32(i) * 10) * u, 0), cy, 1.6 * u, color)
	}
}

draw_task_box :: proc(cx, cy, r: f32, done: bool, color, accent, paper: rl.Color) {
	if !done {
		stroke_circle(cx, cy, r, 1.3, color)
		return
	}
	fill_circle(cx, cy, r, accent)
	stroke_line(cx - r * 0.42, cy + r * 0.05, cx - r * 0.08, cy + r * 0.38, 1.4, paper)
	stroke_line(cx - r * 0.08, cy + r * 0.38, cx + r * 0.46, cy - r * 0.32, 1.4, paper)
}
