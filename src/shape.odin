package ding

// Scripts that need more than one glyph after another: letters that join or swap places, marks that
// sit on others, words that run from right to left, and emoji made of several characters. The
// system's HarfBuzz and FriBidi do the work, loaded when such text first turns up; without them,
// every character is drawn by itself, from left to right.

import "base:runtime"
import "core:c"
import "core:dynlib"
import "core:strings"
import "core:sync"
import "core:unicode"
import "core:unicode/utf8"

@(private = "file")
Glyph_Info :: struct {
	glyph, mask: u32,
	cluster:     u32, // the character it came from
	private:     [2]u32,
}

@(private = "file")
Glyph_Position :: struct {
	advance, advance_y, x, y: i32,
	private:                  u32,
}

@(private = "file")
HarfBuzz :: struct {
	blob_create:                     proc "c" (data: [^]u8, length: c.uint, mode: c.int, user, destroy: rawptr) -> rawptr,
	face_create:                     proc "c" (blob: rawptr, index: c.uint) -> rawptr,
	font_create:                     proc "c" (face: rawptr) -> rawptr,
	font_make_immutable:             proc "c" (font: rawptr),
	buffer_create:                   proc "c" () -> rawptr,
	buffer_destroy:                  proc "c" (buffer: rawptr),
	buffer_add_utf32:                proc "c" (buffer: rawptr, text: [^]rune, length: c.int, offset: c.uint, count: c.int),
	buffer_set_direction:            proc "c" (buffer: rawptr, direction: c.int),
	buffer_set_script:               proc "c" (buffer: rawptr, script: u32),
	buffer_guess_segment_properties: proc "c" (buffer: rawptr),
	buffer_get_glyph_infos:          proc "c" (buffer: rawptr, count: ^c.uint) -> [^]Glyph_Info,
	buffer_get_glyph_positions:      proc "c" (buffer: rawptr, count: ^c.uint) -> [^]Glyph_Position,
	shape:                           proc "c" (font, buffer, features: rawptr, count: c.uint),
	unicode_funcs_get_default:       proc "c" () -> rawptr,
	unicode_script:                  proc "c" (funcs: rawptr, r: rune) -> u32,
	library:                         dynlib.Library,
}

@(private = "file")
LEFT_TO_RIGHT, RIGHT_TO_LEFT :: 4, 5
@(private = "file")
COMMON, INHERITED :: 0x5A79_7979, 0x5A69_6E68 // 'Zyyy' and 'Zinh': characters of no one script

@(private = "file")
FriBidi :: struct {
	get_bidi_types:              proc "c" (text: [^]rune, length: c.int, types: [^]u32),
	get_bracket_types:           proc "c" (text: [^]rune, length: c.int, types, brackets: [^]u32),
	get_par_embedding_levels_ex: proc "c" (types, brackets: [^]u32, length: c.int, base: ^u32, levels: [^]i8) -> i8,
	library:                     dynlib.Library,
}

@(private = "file")
BASE_LTR, BASE_RTL :: u32(0x110), u32(0x111)

@(private = "file")
hb: HarfBuzz
@(private = "file")
bidi: FriBidi

@(private = "file")
shaper_ready :: proc() -> bool {
	@(static) once: sync.Once
	sync.once_do(&once, proc() {
		context = runtime.default_context()
		dynlib.initialize_symbols(&hb, "libharfbuzz.so.0", "hb_", "library")
		dynlib.initialize_symbols(&bidi, "libfribidi.so.0", "fribidi_", "library")
	})
	return hb.shape != nil && hb.unicode_script != nil
}

// HarfBuzz's view of a face. It stays as it is once made, so any thread may use it.
@(private = "file")
shaper_font :: proc(face: Face) -> rawptr {
	@(static) lock: sync.Mutex
	@(static) fonts: [Face]rawptr
	sync.guard(&lock)
	if fonts[face] == nil {
		data := emoji_data() if face == .Emoji else faces[face].data
		fonts[face] = hb.font_create(hb.face_create(hb.blob_create(raw_data(data), c.uint(len(data)), 1, nil, nil), c.uint(faces[face].number)))
		hb.font_make_immutable(fonts[face])
	}
	return fonts[face]
}

// ---- What needs it -------------------------------------------------------------------------

// Whether one glyph for each character, from left to right, is not enough for `text`.
needs_shaping :: proc(text: string) -> bool {
	for i := 0; i < len(text); {
		if text[i] < 0xCC { // everything before U+0300
			i += 1
			continue
		}
		r, n := utf8.decode_rune(text[i:])
		if is_complex(r) do return shaper_ready()
		i += n
	}
	return false
}

@(private = "file")
is_complex :: proc(r: rune) -> bool {
	switch r {
	case 0x0300 ..= 0x036F, 0x0483 ..= 0x0489, 0x0590 ..= 0x109F, 0x1100 ..= 0x11FF, 0x135D ..= 0x135F, 0x1700 ..= 0x1CFF, 0x1DC0 ..= 0x1DFF:
	case 0x200C ..= 0x200F, 0x202A ..= 0x202E, 0x2066 ..= 0x2069, 0x20D0 ..= 0x20FF, 0x302A ..= 0x302F, 0x3099, 0x309A:
	case 0xA66F ..= 0xA6F1, 0xA800 ..= 0xABFF, 0xD7B0 ..= 0xD7FF, 0xFB1D ..= 0xFDFF, 0xFE00 ..= 0xFE0F, 0xFE20 ..= 0xFE2F, 0xFE70 ..= 0xFEFE:
	case 0x10800 ..= 0x11FFF, 0x16B00 ..= 0x16B8F, 0x1D165 ..= 0x1D1AD, 0x1E000 ..= 0x1EFFF, 0x1F1E6 ..= 0x1F1FF, 0x1F3FB ..= 0x1F3FF, 0xE0000 ..= 0xE01EF:
	case:
		return false
	}
	return true
}

// Which way a text runs: as its first letter does.
text_rtl :: proc(text: string) -> (rtl, known: bool) {
	for r in text {
		switch r {
		case 0x0660 ..= 0x066C, 0x06F0 ..= 0x06F9: // digits run left to right in any script
		case 0x05D0 ..= 0x05F4, 0x0608, 0x060B, 0x060D, 0x061B ..= 0x064A, 0x066D ..= 0x066F, 0x0671 ..= 0x06D5, 0x06E5, 0x06E6, 0x06EE, 0x06EF, 0x06FA ..= 0x070F, 0x0710, 0x0712 ..= 0x072F, 0x074D ..= 0x07A5, 0x07B1 ..= 0x07EA, 0x07F4, 0x07F5, 0x07FA ..= 0x0815, 0x0840 ..= 0x0858, 0x0860 ..= 0x08C9, 0x200F, 0xFB1D, 0xFB1F ..= 0xFD3D, 0xFD50 ..= 0xFDFC, 0xFE70 ..= 0xFEFC, 0x10800 ..= 0x10FFF, 0x1E800 ..= 0x1EFFF:
			return true, true
		case:
			if r == 0x200E || unicode.is_letter(r) do return false, true
		}
	}
	return
}

// ---- Shaping -------------------------------------------------------------------------------

// A character as it takes part in shaping.
@(private = "file")
Piece :: struct {
	at, to:   int, // its bytes
	style:    Style,
	grapheme: int, // which of the reader's characters it belongs to
}

// Sets the glyphs of text[start:end], in the order they are read, and says whether the paragraph
// runs from right to left.
set_shaped :: proc(l: ^Layout, text: string, styles: []Style, start, end: int, type: Type) -> (rtl: bool) {
	context.allocator = context.temp_allocator
	runes := make([dynamic]rune, 0, end - start)
	pieces := make([dynamic]Piece, 0, end - start)
	shown := strings.builder_make(0, end - start)
	for i := start; i < end; {
		r, n := utf8.decode_rune(text[i:])
		at := i
		i += n
		if .Hidden in styles[at].flags || r == '\r' do continue
		if .Symbol in styles[at].flags do r = '•'
		append(&runes, r)
		append(&pieces, Piece{at = at, to = i, style = styles[at]})
		strings.write_rune(&shown, r)
	}
	count := len(runes)
	if count == 0 do return
	graphemes := utf8.decode_grapheme_iterator_make(strings.to_string(shown))
	for i, n := 0, 0; i < count; n += 1 {
		cluster, _ := utf8.decode_grapheme_iterate(&graphemes) or_break
		for _ in cluster {
			pieces[i].grapheme = n
			i += 1
		}
	}

	rtl, _ = text_rtl(strings.to_string(shown))
	levels := make([]i8, count)
	if bidi.get_par_embedding_levels_ex != nil && bidi.get_bidi_types != nil && bidi.get_bracket_types != nil {
		types, brackets := make([]u32, count), make([]u32, count)
		base := BASE_RTL if rtl else BASE_LTR
		bidi.get_bidi_types(raw_data(runes), c.int(count), raw_data(types))
		bidi.get_bracket_types(raw_data(runes), c.int(count), raw_data(types), raw_data(brackets))
		if bidi.get_par_embedding_levels_ex(raw_data(types), raw_data(brackets), c.int(count), &base, raw_data(levels)) == 0 do rtl = false
	} else {
		rtl = false
	}

	// Characters that are fine by themselves are set as in any other text; the rest go to HarfBuzz in
	// runs of one face, size, direction and script.
	Run :: struct {
		first:  int,
		face:   Face,
		size:   f32,
		level:  i8,
		script: u32,
	}
	run: Maybe(Run)
	plain := false // whether the last glyph was set by itself
	for i := 0; i < count; {
		next := i + 1
		for next < count && pieces[next].grapheme == pieces[i].grapheme do next += 1
		r, style, level := runes[i], pieces[i].style, levels[i]
		alone := next == i + 1 && !is_complex(r) && level % 2 == 0
		if alone || r == ' ' || r == '\t' || .Symbol in style.flags {
			if open, ok := run.?; ok do shape_run(l, runes[:], pieces[:], i, open.first, open.face, open.size, open.level, open.script)
			run = nil
			set_plain(l, r, pieces[i].at, pieces[i].to, style, type, kerned = plain)
			l.glyphs[len(l.glyphs) - 1].level = u8(level)
			plain = true
			i = next
			continue
		}
		plain = false
		face, size := look_of(style, type)
		face = cluster_face(runes[i:next], face)
		script := hb.unicode_script(hb.unicode_funcs_get_default(), r)
		if script == INHERITED do script = COMMON
		open, ok := run.?
		if ok && open.face == face && open.size == size && open.level == level && (open.script == script || script == COMMON || open.script == COMMON) {
			if open.script == COMMON do open.script = script
			run = open
		} else {
			if ok do shape_run(l, runes[:], pieces[:], i, open.first, open.face, open.size, open.level, open.script)
			run = Run{i, face, size, level, script}
		}
		i = next
	}
	if open, ok := run.?; ok do shape_run(l, runes[:], pieces[:], count, open.first, open.face, open.size, open.level, open.script)
	return
}

// The face that can draw a whole character, marks and all.
@(private = "file")
cluster_face :: proc(runes: []rune, face: Face) -> Face {
	if emoji := glyph_id_emoji(face, runes[0]); emoji.face == .Emoji && emoji.index != 0 {
		if is_emoji(runes[0]) do return .Emoji
		for r in runes[1:] do if r == 0xFE0F do return .Emoji
	}
	base := glyph_id(face, runes[0])
	chosen := base.face if base.face != .Emoji else face
	for r in runes[1:] {
		mark := glyph_id(chosen, r)
		if mark.face == chosen || mark.face == .Emoji do continue
		if face_has(mark.face, runes[0]) do chosen = mark.face
	}
	return chosen
}

@(private = "file")
shape_run :: proc(l: ^Layout, runes: []rune, pieces: []Piece, end, first: int, face: Face, size: f32, level: i8, script: u32) {
	buffer := hb.buffer_create()
	defer hb.buffer_destroy(buffer)
	// The whole paragraph goes along, as letters join across a change of style.
	hb.buffer_add_utf32(buffer, raw_data(runes), c.int(len(runes)), c.uint(first), c.int(end - first))
	backwards := level % 2 == 1
	hb.buffer_set_direction(buffer, RIGHT_TO_LEFT if backwards else LEFT_TO_RIGHT)
	if script != COMMON do hb.buffer_set_script(buffer, script)
	hb.buffer_guess_segment_properties(buffer)
	hb.shape(shaper_font(face), buffer, nil, 0)

	n: c.uint
	infos := hb.buffer_get_glyph_infos(buffer, &n)[:n]
	positions := hb.buffer_get_glyph_positions(buffer, &n)[:n]
	em := 0 if face == .Emoji else faces[face].em
	// The glyphs come as they are drawn, from the left; they are kept as they are read.
	lo, hi := 0, int(n)
	for lo < hi {
		from, to := lo, hi
		if backwards {
			from = hi - 1
			for from > lo && infos[from - 1].cluster == infos[hi - 1].cluster do from -= 1
			hi = from
		} else {
			to = lo + 1
			for to < hi && infos[to].cluster == infos[lo].cluster do to += 1
			lo = to
		}
		this := int(infos[from].cluster)
		next := end
		if lo < hi do next = int(infos[hi - 1 if backwards else lo].cluster)

		width: f32
		for i in from ..< to do width += glyph_advance(face, i32(infos[i].glyph)) if face == .Emoji else f32(positions[i].advance) * em
		// A glyph for several characters makes room for the caret between them: each gets a share.
		shares := pieces[next - 1].grapheme - pieces[this].grapheme + 1
		share := width / f32(shares)
		pen := share - width if backwards else 0
		for i in from ..< to {
			g := Glyph {
				at    = pieces[this].at,
				to    = pieces[next - 1].to,
				id    = {face, i32(infos[i].glyph), glyph_advance(face, i32(infos[i].glyph))},
				w     = share * size if i == from else 0,
				size  = size,
				style = pieces[this].style,
				level = u8(level),
				part  = i > from,
			}
			g.dx, g.dy = pen * size, 0
			if face != .Emoji {
				g.dx += f32(positions[i].x) * em * size
				g.dy = f32(positions[i].y) * em * size
			}
			pen += g.id.advance if face == .Emoji else f32(positions[i].advance) * em
			append(&l.glyphs, g)
		}
		if shares == 1 do continue
		at := this
		first_of := len(l.glyphs) - (to - from)
		for number in 0 ..< shares {
			after := at + 1
			for after < next && pieces[after].grapheme == pieces[at].grapheme do after += 1
			if number == 0 {
				for &g in l.glyphs[first_of:] do g.to = pieces[after - 1].to
			} else {
				append(&l.glyphs, Glyph{at = pieces[at].at, to = pieces[after - 1].to, id = NOTHING, w = share * size, size = size, style = pieces[at].style, level = u8(level)})
			}
			at = after
		}
	}
}

// ---- Order ---------------------------------------------------------------------------------

// Puts the glyphs of a line that holds words from right to left where they are drawn, from 0 on;
// returns how wide it is with and without the spaces at its end.
place_mixed :: proc(l: ^Layout, line: ^Line, text: string) -> (width, inked: f32) {
	gs := l.glyphs[line.first:line.first + line.count]
	order := make([dynamic]int, 0, len(gs), context.temp_allocator)
	highest: u8
	for g, i in gs {
		if g.part do continue
		append(&order, i)
	}
	trailing: f32
	for i := len(order) - 1; i >= 0; i -= 1 {
		g := &gs[order[i]]
		if text[g.at] != ' ' && text[g.at] != '\t' do break
		g.level = 1 if line.rtl else 0
		trailing += g.w
	}
	for i in order do highest = max(highest, gs[i].level)
	for level := highest; level > 0; level -= 1 {
		for i := 0; i < len(order); i += 1 {
			if gs[order[i]].level < level do continue
			start := i
			for i < len(order) && gs[order[i]].level >= level do i += 1
			for a, b := start, i - 1; a < b; a, b = a + 1, b - 1 do order[a], order[b] = order[b], order[a]
		}
	}
	// The space each had before it, which only holds between the same two.
	gaps := make([]f32, len(gs), context.temp_allocator)
	last := -1
	for g, i in gs {
		if g.part do continue
		if last >= 0 do gaps[i] = g.x - gs[last].x - gs[last].w
		last = i
	}
	x: f32
	for i, n in order {
		g := &gs[i]
		code := .Code in g.style.flags
		if n == 0 {
			if code do x += l.code_pad
		} else {
			before := order[n - 1]
			if before < i && gs[i].level % 2 == 0 && gs[before].level == g.level do x += gaps[i]
			else if (.Code in gs[before].style.flags) != code do x += l.code_pad
		}
		g.x = x
		x += g.w
		for j := i + 1; j < len(gs) && gs[j].part; j += 1 do gs[j].x = g.x
	}
	return x, x - trailing
}
