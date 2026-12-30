package ding

// Styled text set into wrapped lines, for the editor and the preview alike. Every glyph keeps the
// byte it came from, so a click finds its place in the text and the caret finds its place on the
// page, whatever is hidden between.

import "core:strings"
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
	at:    int, // the byte it came from
	id:    Glyph_Id,
	x, w:  f32,
	size:  f32,
	style: Style,
}

Line :: struct {
	first, count: int, // its glyphs
	start, end:   int, // its bytes, line break excluded
	y, h:         f32,
	baseline:     f32, // from the layout's top
	soft:         bool, // wrapped: the text carries on, on the next line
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
// `pictures` go under the lines that name them, in order.
layout_make :: proc(text: string, styles: []Style, type: Type, width: f32, allocator := context.allocator, pictures: []Placed_Picture = nil) -> Layout {
	l := Layout{code_pad = type.code_pad, pictures = pictures}
	placed := 0
	l.glyphs = make([dynamic]Glyph, 0, len(text), allocator)
	l.lines = make([dynamic]Line, 0, len(text) / 40 + 1, allocator)
	line := Line{}
	x: f32
	break_at := -1 // the glyph a full line would wrap before
	in_word := false // whether a - or / comes after a letter; `--flag` and `://` hold together
	zoom := type.sizes[0] / (14 * 1.15)

	i := 0
	for i < len(text) {
		r, n := utf8.decode_rune(text[i:])
		s := styles[i]
		at := i
		i += n
		if .Hidden in s.flags || r == '\r' do continue
		if r == '\n' {
			line.end = at
			finish(&l, &line, type)
			place_pictures(&l, &placed, at)
			line = {first = len(l.glyphs), start = i}
			x, break_at = 0, -1
			continue
		}

		g := Glyph{at = at, style = s}
		if .Symbol in s.flags {
			g.w = SYMBOL_WIDTHS[s.symbol] * zoom
			g.size = type.sizes[0]
		} else {
			mono := type.mono || .Mono in s.flags
			bold := .Bold in s.flags
			face: Face = .Print_Mono if mono && type.print else .Mono_Bold if mono && bold else .Mono if mono else .Semibold if bold else .Regular
			g.size = type.code_size if mono && s.level == 0 else type.sizes[s.level]
			if len(l.glyphs) == line.first && .Code in s.flags do x += type.code_pad
			if r == '\t' {
				g.id = glyph_id(face, ' ')
				g.w = 4 * g.id.advance * g.size
			} else {
				g.id = glyph_id_emoji(face, r) if strings.has_prefix(text[i:], "\uFE0F") else glyph_id(face, r)
				g.w = g.id.advance * g.size
				if type.tabular && r >= '0' && r <= '9' {
					spare := (glyph_id(face, '0').advance * g.size - g.w) / 2
					x += spare
					g.w += spare
				}
			}
			if len(l.glyphs) > line.first {
				prev := l.glyphs[len(l.glyphs) - 1]
				if .Symbol not_in prev.style.flags && prev.size == g.size do x += kerning(prev.id, g.id) * g.size
				if (.Code in prev.style.flags) != (.Code in s.flags) do x += type.code_pad
			}
		}
		g.x = x

		space := r == ' ' || r == '\t'
		if width > 0 && !space && x + g.w > width && len(l.glyphs) > line.first {
			b := break_at if break_at > line.first else len(l.glyphs)
			next_start := l.glyphs[b].at if b < len(l.glyphs) else at
			line.end, line.soft = next_start, true
			finish(&l, &line, type, b)
			line = {first = b, start = next_start}
			shift := l.glyphs[b].x if b < len(l.glyphs) else x
			for &moved in l.glyphs[b:] do moved.x -= shift
			x -= shift
			g.x = x
			break_at = -1
		}
		append(&l.glyphs, g)
		x += g.w
		if space || is_wide(r) || (r == '-' || r == '/') && in_word do break_at = len(l.glyphs)
		in_word = unicode.is_letter(r) || unicode.is_digit(r)
	}
	line.end = len(text)
	finish(&l, &line, type)
	place_pictures(&l, &placed, len(text))
	return l

	place_pictures :: proc(l: ^Layout, placed: ^int, upto: int) {
		for placed^ < len(l.pictures) && l.pictures[placed^].at <= upto {
			p := &l.pictures[placed^]
			p.y = l.height + PICTURE_GAP
			l.height += p.size.y + 2 * PICTURE_GAP
			placed^ += 1
		}
	}

	// Scripts written without spaces break anywhere.
	is_wide :: proc(r: rune) -> bool {return r >= 0x2E80 && r <= 0xFFDC}

	finish :: proc(l: ^Layout, line: ^Line, type: Type, last := -1) {
		end := last if last >= 0 else len(l.glyphs)
		line.count = end - line.first
		line.y = l.height
		line.h = type.heights[0]
		size := type.sizes[0]
		for g in l.glyphs[line.first:end] {
			line.h = max(line.h, type.heights[g.style.level])
			size = max(size, g.size)
			if g.id.index != 0 && !is_space_glyph(g) do l.width = max(l.width, g.x + g.w)
		}
		line.baseline = line.y + baseline_in(.Mono if type.mono else .Regular, size, line.h)
		l.height += line.h
		append(&l.lines, line^)
	}

	is_space_glyph :: proc(g: Glyph) -> bool {
		return g.id.index == glyph_id(g.id.face, ' ').index
	}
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

line_glyphs :: proc(l: ^Layout, line: Line) -> []Glyph {
	return l.glyphs[line.first:line.first + line.count]
}

// Where byte `at` sits across its line.
line_x :: proc(l: ^Layout, line: Line, at: int) -> f32 {
	gs := line_glyphs(l, line)
	for g in gs {
		if g.at >= at do return g.x
	}
	return gs[len(gs) - 1].x + gs[len(gs) - 1].w if len(gs) > 0 else 0
}

// The byte nearest `x` on a line.
line_byte :: proc(l: ^Layout, line: Line, x: f32) -> int {
	gs := line_glyphs(l, line)
	for g in gs {
		if x < g.x + g.w / 2 do return g.at
	}
	// The end of a wrapped line belongs to the next one, so stop before its last character.
	if line.soft && len(gs) > 0 do return gs[len(gs) - 1].at
	return line.end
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
		gs := line_glyphs(l, line)

		for h in highlights {
			if h.range.hi <= line.start || h.range.lo > line.end || h.range.lo >= h.range.hi do continue
			if line.soft && h.range.lo == line.end do continue // that place is on the next line
			x0 := line_x(l, line, max(h.range.lo, line.start))
			x1 := line_x(l, line, h.range.hi) if h.range.hi <= line.end else line_x(l, line, line.end) + 6
			fill_rect({x + x0, y + line.y, x1 - x0, line.h}, h.color)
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
			draw_glyph(g.id, x + g.x, base, g.size, color, .Italic in g.style.flags, .Bold in g.style.flags && (g.id.face == .Mono || g.id.face == .Print_Mono))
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
	cy := base - g.size * 0.33
	switch g.style.symbol {
	case .Bullet:
		fill_circle(x + 4.5 * u, cy, 2.6 * u, color)
	case .Task_Open, .Task_Done:
		draw_task_box(x + 7 * u, cy, 6 * u, g.style.symbol == .Task_Done, color, accent, p.paper)
	case .Quote:
		fill_rect({x, y + 3.5 * u, 4.5 * u, 19 * u}, accent)
	case .Rule:
		for i in 0 ..< 3 do fill_circle(x + (3 + f32(i) * 10) * u, cy, 1.6 * u, color)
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
