package ding

// The PDF: the preview's own page laid out on numbered A4 sheets. The faces it uses go inside,
// each cut down to the glyphs that are drawn, so it looks the same everywhere and its words can be
// searched and copied.

import "core:fmt"
import "core:hash"
import "core:math"
import "core:os"
import "core:slice"
import "core:strings"
import rl "vendor:raylib"

// A4 and its margins, in PDF points, 72 to the inch.
@(private = "file")
SHEET :: [2]f32{595.28, 841.89}
@(private = "file")
SHEET_MARGIN :: [2]f32{62.36, 56.69} // 22 mm at the sides, 20 mm above and below
@(private = "file")
SHEET_ZOOM :: f32(11.0 / 16.1) // body text at 11 pt
@(private = "file")
FOOTER :: f32(7.5)

@(private = "file")
Pdf_Font :: struct {
	object: int, // 0 until the face is used
	used:   map[i32]rune, // its glyphs, and the characters they stand for
	drawn:  Drawn_Font,
}

// A face whose file can't go inside (see `Face_Data.embeds`), and the emoji: each glyph is drawn
// with the PDF's own strokes. Such a font holds 256 at most, so there are as many as it takes.
@(private = "file")
Drawn_Font :: struct {
	objects: [dynamic]int,
	codes:   map[i32]int, // a glyph's place: its font times 256, and its number there
	glyphs:  [dynamic]i32,
}

@(private = "file")
Pdf_Picture :: struct {
	picture: Picture,
	object:  int, // 0 until it is drawn
}

@(private = "file")
Pdf :: struct {
	out:      strings.Builder,
	offsets:  [dynamic]int, // where each object starts; the first is object 1
	fonts:    [Face]Pdf_Font,
	doc:      string,
	pictures: map[string]^Pdf_Picture,
	palette:  Palette,
}

pdf :: proc(text, title, doc: string) -> []u8 {
	w := Pdf{doc = doc, palette = LIGHT, out = strings.builder_make()}
	w.palette.paper = rl.WHITE
	w.offsets = make([dynamic]int)
	w.pictures = make(map[string]^Pdf_Picture)
	strings.write_string(&w.out, "%PDF-1.7\n%\xE2\xE3\xCF\xD3\n")

	column := SHEET.x - 2 * SHEET_MARGIN.x
	room := SHEET.y - 2 * SHEET_MARGIN.y
	page := page_make(text, column, SHEET_ZOOM, {pdf_picture, &w}, print = true)
	breaks := page_breaks(&page, room)

	catalog, pages, info := reserve_object(&w), reserve_object(&w), reserve_object(&w)
	resources := reserve_object(&w)
	kids := strings.builder_make()
	count := len(breaks) - 1
	for i in 0 ..< count {
		content := strings.builder_make()
		links := strings.builder_make()
		draw_sheet(&w, &content, &links, &page, breaks[i], breaks[i + 1])
		draw_footer(&w, &content, fmt.tprintf("Page %d of %d", i + 1, count))
		stream := write_stream(&w, "", content.buf[:])
		sheet := begin_object(&w)
		fmt.sbprintf(&w.out, "<< /Type /Page /Parent %d 0 R /MediaBox [0 0 %.2f %.2f] /Resources %d 0 R /Contents %d 0 R /Annots [%s] >>", pages, SHEET.x, SHEET.y, resources, stream, strings.to_string(links))
		end_object(&w)
		fmt.sbprintf(&kids, "%d 0 R ", sheet)
	}

	begin_reserved(&w, catalog)
	fmt.sbprintf(&w.out, "<< /Type /Catalog /Pages %d 0 R /ViewerPreferences << /DisplayDocTitle true >> >>", pages)
	end_object(&w)
	begin_reserved(&w, pages)
	fmt.sbprintf(&w.out, "<< /Type /Pages /Count %d /Kids [%s] >>", count, strings.to_string(kids))
	end_object(&w)
	begin_reserved(&w, info)
	fmt.sbprintf(&w.out, "<< /Title %s /Producer (" + APP_NAME + ") >>", utf16_hex(title, bom = true))
	end_object(&w)

	for face in Face {
		if w.fonts[face].object != 0 do write_font(&w, face)
		if len(w.fonts[face].drawn.glyphs) > 0 do write_drawn_fonts(&w, face)
	}
	begin_reserved(&w, resources)
	strings.write_string(&w.out, "<< /Font << ")
	for font, face in w.fonts {
		if font.object != 0 do fmt.sbprintf(&w.out, "/F%d %d 0 R ", int(face), font.object)
		for object, i in font.drawn.objects do fmt.sbprintf(&w.out, "/F%d_%d %d 0 R ", int(face), i, object)
	}
	strings.write_string(&w.out, ">> /XObject << ")
	for _, p in w.pictures do if p.object != 0 do fmt.sbprintf(&w.out, "/P%d %d 0 R ", p.object, p.object)
	strings.write_string(&w.out, ">> >>")
	end_object(&w)
	for _, p in w.pictures do rl.UnloadImage(p.picture.image)

	table := len(w.out.buf)
	fmt.sbprintf(&w.out, "xref\n0 %d\n0000000000 65535 f \n", len(w.offsets) + 1)
	for at in w.offsets do fmt.sbprintf(&w.out, "%010d 00000 n \n", at)
	fmt.sbprintf(&w.out, "trailer\n<< /Size %d /Root %d 0 R /Info %d 0 R >>\nstartxref\n%d\n%%%%EOF\n", len(w.offsets) + 1, catalog, info, table)
	return w.out.buf[:]
}

// ---- Sheets --------------------------------------------------------------------------------

// Where each sheet starts on the page, and where the last one ends. A sheet ends between lines,
// and a heading stays with the words under it.
@(private = "file")
page_breaks :: proc(page: ^Page, room: f32) -> []f32 {
	whole := make([dynamic][2]f32) // what a break can't go through
	append(&whole, ..page.keep[:])
	for t in page.texts {
		for line in t.layout.lines do append(&whole, [2]f32{t.y + line.y, t.y + line.y + line.h})
	}
	for s in page.shapes do if s.kind == .Picture do append(&whole, [2]f32{s.rect.y, s.rect.y + s.rect.height})
	// By where they end, the last first: moving a break up past one can only meet ones that end
	// further up.
	slice.sort_by(whole[:], proc(a, b: [2]f32) -> bool {return a.y > b.y})

	out := make([dynamic]f32)
	append(&out, 0)
	top: f32
	for page.height - top > room {
		at := top + room
		for moved := true; moved; {
			moved = false
			for span in whole {
				if span.x < at - 0.01 && span.y > at + 0.01 && span.x > top + 0.01 do at, moved = span.x, true
			}
		}
		append(&out, at)
		top = at
	}
	append(&out, max(page.height, 1))
	return out[:]
}

@(private = "file")
draw_sheet :: proc(w: ^Pdf, b, links: ^strings.Builder, page: ^Page, top, bottom: f32) {
	p := w.palette
	X :: SHEET_MARGIN.x
	// From the page's own places, y down, to the sheet's, y up.
	up :: proc(y, top: f32) -> f32 {
		return SHEET.y - SHEET_MARGIN.y - (y - top)
	}
	for s in page.shapes {
		r := s.rect
		y0, y1 := max(r.y, top), min(r.y + r.height, bottom)
		small := s.kind == .Rule || s.kind == .Bullet || s.kind == .Task_Open || s.kind == .Task_Done
		if small ? (r.y < top || r.y >= bottom) : y1 <= y0 do continue
		x := X + r.x
		switch s.kind {
		case .Rule:
			ink(b, p.rule)
			fmt.sbprintf(b, "%.2f %.2f %.2f 0.6 re f\n", x, up(r.y, top) - 0.6, r.width)
		case .Quote:
			ink(b, p.brass)
			fmt.sbprintf(b, "%.2f %.2f 1.5 %.2f re f\n", x, up(y1, top), y1 - y0)
		case .Plate:
			ink(b, p.raised)
			round_rect(b, x, up(y1, top), r.width, y1 - y0, 4)
			strings.write_string(b, "f\n")
		case .Added, .Removed:
			ink(b, over(p.added if s.kind == .Added else p.removed, p.raised))
			fmt.sbprintf(b, "%.2f %.2f %.2f %.2f re f\n", x, up(y1, top), r.width, y1 - y0)
		case .Bullet:
			ink(b, p.tones[.Muted])
			round_rect(b, x - r.width, up(r.y, top) - r.width, 2 * r.width, 2 * r.width, r.width)
			strings.write_string(b, "f\n")
		case .Task_Open, .Task_Done:
			done := s.kind == .Task_Done
			y := up(r.y + r.height, top)
			ink(b, p.box_fill if done else p.paper)
			pen(b, p.box_done if done else p.box, 0.7)
			round_rect(b, x + 0.35, y + 0.35, r.width - 0.7, r.height - 0.7, r.width / 4)
			strings.write_string(b, "B\n")
			if !done do continue
			u := r.width / 16
			cx, cy := x + r.width / 2, y + r.height / 2
			pen(b, p.tones[.Muted], 1.3 * u)
			fmt.sbprintf(b, "1 J 1 j %.2f %.2f m %.2f %.2f l %.2f %.2f l S 0 J 0 j\n", cx - 3 * u, cy - 0.2 * u, cx - 0.9 * u, cy - 2.4 * u, cx + 3.2 * u, cy + 2.4 * u)
		case .Picture:
			owner := (^Pdf_Picture)(s.picture) // its first field
			if owner.object == 0 do owner.object = write_picture_object(w, &owner.picture)
			strings.write_string(b, "q ")
			round_rect(b, x, up(r.y + r.height, top), r.width, r.height, 4)
			fmt.sbprintf(b, "W n %.3f 0 0 %.3f %.2f %.2f cm /P%d Do Q\n", r.width, r.height, x, up(r.y + r.height, top), owner.object)
		}
	}
	for &t in page.texts {
		for line in t.layout.lines {
			if t.y + line.y < top - 0.01 || t.y + line.y >= bottom - 0.01 do continue
			draw_words(w, b, links, &t, line, X + t.x, up(t.y + line.baseline, top))
		}
	}
}

// One line of words, with what lies behind and under them, its baseline at (x, y).
@(private = "file")
draw_words :: proc(w: ^Pdf, b, links: ^strings.Builder, t: ^Page_Text, line: Line, x, y: f32) {
	p := w.palette
	glyphs := whole_glyphs(&t.layout, line)
	Look :: struct {
		face:  Face,
		size:  f32,
		style: Style,
		link:  string,
	}
	look_of :: proc(t: ^Page_Text, g: Glyph) -> Look {
		return {g.id.face, g.size, g.style, link_at(t, g.at)}
	}
	for i := 0; i < len(glyphs); {
		first := glyphs[i]
		look := look_of(t, first)
		end := i + 1
		for end < len(glyphs) && look_of(t, glyphs[end]) == look do end += 1
		run := glyphs[i:end]
		i = end
		x0, reach := x + first.x, first.x
		for g in run do reach = max(reach, g.x + g.w)
		width := reach - first.x
		color := tone_color(p, look.style.tone)

		if .Code in look.style.flags {
			ink(b, over(faded(p.ink, 0.08), p.paper))
			round_rect(b, x0 - t.layout.code_pad, y - look.size * 0.27, width + 2 * t.layout.code_pad, look.size * 1.1, 2.5)
			strings.write_string(b, "f\n")
		}
		if .Underline in look.style.flags {
			ink(b, over(faded(color, 0.4), p.paper))
			fmt.sbprintf(b, "%.2f %.2f %.2f 0.6 re f\n", x0, y - 1.9, width)
		}
		if look.link != "" {
			fmt.sbprintf(links, "<< /Type /Annot /Subtype /Link /Border [0 0 0] /Rect [%.2f %.2f %.2f %.2f] /A << /S /URI /URI ", x0, y - look.size * 0.25, x0 + width, y + look.size * 0.8)
			write_pdf_string(links, look.link)
			strings.write_string(links, " >> >> ")
		}
		ink(b, color)

		font := &w.fonts[look.face]
		if font.used == nil do font.used = make(map[i32]rune)
		for g in run do if g.id.index not_in font.used do font.used[g.id.index] = rune_at(t.text, g.at)
		slant: f32 = 0.18 if .Italic in look.style.flags && look.face != .Emoji else 0
		if .Strike in look.style.flags do fmt.sbprintf(b, "%.2f %.2f %.2f 0.7 re f\n", x0, y + look.size * 0.3, width)
		if !faces[look.face].embeds {
			draw_drawn(w, b, t.text, look.face, look.size, slant, run, x, y)
			continue
		}
		if font.object == 0 {
			font.object = reserve_object(w)
		}
		// The faces with no bold of their own here are drawn with an outline as well.
		thick := .Bold in look.style.flags && look.face != .Semibold && !faces[look.face].bold
		if thick do pen(b, color, look.size * 0.035)
		fmt.sbprintf(b, "BT /F%d %.3f Tf %d Tr 1 0 %.2f 1 %.3f %.3f Tm [<", int(look.face), look.size, 2 if thick else 0, slant, x0, y)
		reached := first.x // where the reader's pen is
		for g, n in run {
			means, ends := meaning(t.text, run, n)
			if means != "" || g.dy != 0 {
				strings.write_string(b, ">] TJ ")
				if means != "" do write_meaning(b, means)
				fmt.sbprintf(b, "%.2f Ts [<", g.dy)
			}
			if gap := (g.x + g.dx - reached) / g.size * 1000; math.abs(gap) > 0.5 {
				fmt.sbprintf(b, "> %.1f <", -gap)
				reached = g.x + g.dx
			}
			fmt.sbprintf(b, "%04X", g.id.index)
			reached += g.id.advance * g.size
			if g.dy != 0 || ends do fmt.sbprintf(b, ">] TJ %s0 Ts [<", "EMC " if ends else "")
		}
		strings.write_string(b, ">] TJ ET\n")
	}
}

// A line's glyphs from the left, each with all the characters it stands for.
@(private = "file")
whole_glyphs :: proc(l: ^Layout, line: Line) -> []Glyph {
	if !line.mixed && !needs_whole(line_glyphs(l, line)) do return line_glyphs(l, line)
	out := make([dynamic]Glyph)
	for g in line_glyphs(l, line) {
		if g.id != NOTHING || g.part || g.w == 0 || len(out) == 0 {
			append(&out, g)
			continue
		}
		// Room the last glyph shares with it, for the caret.
		first := len(out) - 1
		for out[first].part do first -= 1
		for &o in out[first:] {
			o.to = g.to
			if g.level % 2 == 1 {
				o.x -= g.w
				o.dx += g.w
			}
		}
		out[first].w += g.w
	}
	slice.stable_sort_by(out[:], proc(a, b: Glyph) -> bool {return a.x < b.x})
	return out[:]

	needs_whole :: proc(glyphs: []Glyph) -> bool {
		for g in glyphs do if g.id == NOTHING do return true
		return false
	}
}

// What a glyph and its parts stand for, when that is more than one character; and whether such a
// group ends with this glyph.
@(private = "file")
meaning :: proc(text: string, run: []Glyph, n: int) -> (means: string, ends: bool) {
	g := run[n]
	several := g.to > next_rune(text, g.at) && .Symbol not_in g.style.flags
	if !several do return
	return "" if g.part else text[g.at:g.to], n + 1 == len(run) || !run[n + 1].part
}

@(private = "file")
write_meaning :: proc(b: ^strings.Builder, means: string) {
	fmt.sbprintf(b, "/Span << /ActualText %s >> BDC ", utf16_hex(means, bom = true))
}

@(private = "file")
draw_footer :: proc(w: ^Pdf, b: ^strings.Builder, words: string) {
	type := page_type(1)
	type.sizes[0] = FOOTER
	styles := make([]Style, len(words))
	set_tone(styles, .Muted)
	t := Page_Text{layout = layout_make(words, styles, type, 0), text = strings.clone(words)}
	none := strings.builder_make()
	draw_words(w, b, &none, &t, t.layout.lines[0], (SHEET.x - t.layout.width) / 2, SHEET_MARGIN.y / 2)
}

@(private = "file")
ink :: proc(b: ^strings.Builder, c: rl.Color) {
	fmt.sbprintf(b, "%.3f %.3f %.3f rg\n", f32(c.r) / 255, f32(c.g) / 255, f32(c.b) / 255)
}

@(private = "file")
pen :: proc(b: ^strings.Builder, c: rl.Color, width: f32) {
	fmt.sbprintf(b, "%.3f %.3f %.3f RG %.3f w\n", f32(c.r) / 255, f32(c.g) / 255, f32(c.b) / 255, width)
}

// A see-through colour as it looks over a solid one.
@(private = "file")
over :: proc(c, under: rl.Color) -> rl.Color {
	return rl.ColorAlphaBlend(under, c, rl.WHITE)
}

@(private = "file")
round_rect :: proc(b: ^strings.Builder, x, y, width, height, radius: f32) {
	r := min(radius, width / 2, height / 2)
	k := r * 0.4477 // from the corner to a curve's handle, for a quarter circle
	x1, y1 := x + width, y + height
	fmt.sbprintf(b, "%.2f %.2f m %.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c ", x + r, y, x1 - r, y, x1 - k, y, x1, y + k, x1, y + r)
	fmt.sbprintf(b, "%.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c ", x1, y1 - r, x1, y1 - k, x1 - k, y1, x1 - r, y1)
	fmt.sbprintf(b, "%.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c ", x + r, y1, x + k, y1, x, y1 - k, x, y1 - r)
	fmt.sbprintf(b, "%.2f %.2f l %.2f %.2f %.2f %.2f %.2f %.2f c h ", x, y + r, x, y + k, x + k, y, x + r, y)
}

// ---- Objects -------------------------------------------------------------------------------

@(private = "file")
reserve_object :: proc(w: ^Pdf) -> int {
	append(&w.offsets, 0)
	return len(w.offsets)
}

@(private = "file")
begin_reserved :: proc(w: ^Pdf, object: int) {
	w.offsets[object - 1] = len(w.out.buf)
	fmt.sbprintf(&w.out, "%d 0 obj\n", object)
}

@(private = "file")
begin_object :: proc(w: ^Pdf) -> int {
	object := reserve_object(w)
	begin_reserved(w, object)
	return object
}

@(private = "file")
end_object :: proc(w: ^Pdf) {
	strings.write_string(&w.out, "\nendobj\n")
}

// A stream, compressed unless `entries` says how it already is.
@(private = "file")
write_stream :: proc(w: ^Pdf, entries: string, data: []u8, packed := false) -> int {
	data := data
	filter := ""
	if !packed {
		data = deflated(data)
		filter = "/Filter /FlateDecode"
	}
	object := begin_object(w)
	fmt.sbprintf(&w.out, "<< /Length %d %s %s >>\nstream\n", len(data), filter, entries)
	append(&w.out.buf, ..data)
	strings.write_string(&w.out, "\nendstream")
	end_object(w)
	return object
}

@(private = "file")
deflated :: proc(data: []u8) -> []u8 {
	size: i32
	packed := rl.CompressData(raw_data(data), i32(len(data)), &size)
	defer rl.MemFree(packed)
	out := make([]u8, int(size) + 6)
	out[0], out[1] = 0x78, 0x9C
	copy(out[2:], packed[:size])
	sum := hash.adler32(data)
	for i in 0 ..< 4 do out[len(out) - 4 + i] = u8(sum >> uint(24 - 8 * i))
	return out
}

@(private = "file")
write_pdf_string :: proc(b: ^strings.Builder, s: string) {
	strings.write_byte(b, '(')
	for i in 0 ..< len(s) {
		if s[i] == '(' || s[i] == ')' || s[i] == '\\' do strings.write_byte(b, '\\')
		if s[i] >= ' ' do strings.write_byte(b, s[i])
	}
	strings.write_byte(b, ')')
}

@(private = "file")
utf16_hex :: proc(s: string, bom := false) -> string {
	b := strings.builder_make()
	strings.write_string(&b, "<FEFF" if bom else "<")
	for r in s {
		if r >= 0x10000 do fmt.sbprintf(&b, "%04X%04X", 0xD800 + (int(r) - 0x10000) >> 10, 0xDC00 + (int(r) - 0x10000) & 0x3FF)
		else do fmt.sbprintf(&b, "%04X", int(r))
	}
	strings.write_byte(&b, '>')
	return strings.to_string(b)
}

// ---- Pictures ------------------------------------------------------------------------------

@(private = "file")
pdf_picture :: proc(data: rawptr, markup: string, width: f32) -> (^Picture, [2]f32) {
	w := (^Pdf)(data)
	path := picture_path(w.doc, markup)
	if path == "" do return nil, {}
	p, known := w.pictures[path]
	if !known {
		p = new(Pdf_Picture)
		p.picture.path = path
		p.picture.image, p.picture.size = picture_read(path)
		w.pictures[path] = p
	}
	if p.picture.image.data == nil do return nil, {}
	size := p.picture.size * 0.75 // a pixel is a 96th of an inch
	return &p.picture, size * min(width / size.x, PICTURE_MAX_H * 0.75 / size.y, 1)
}

@(private = "file")
write_picture_object :: proc(w: ^Pdf, p: ^Picture) -> int {
	// A photo goes in as it is, unless it has to be turned, which its EXIF part would say.
	if data, err := os.read_entire_file(p.path, context.allocator); err == nil && len(data) > 3 && data[0] == 0xFF && data[1] == 0xD8 && !strings.contains(string(data[:min(len(data), 65536)]), "Exif") {
		if channels := jpeg_channels(data); channels == 1 || channels == 3 {
			return write_stream(w, fmt.tprintf("/Type /XObject /Subtype /Image /Width %.0f /Height %.0f /ColorSpace /%s /BitsPerComponent 8 /Filter /DCTDecode", p.size.x, p.size.y, "DeviceGray" if channels == 1 else "DeviceRGB"), data, packed = true)
		}
	}
	return write_image_object(w, &p.image)
}

@(private = "file")
write_image_object :: proc(w: ^Pdf, image: ^rl.Image) -> int {
	rl.ImageFormat(image, .UNCOMPRESSED_R8G8B8A8)
	count := int(image.width * image.height)
	pixels := ([^]u8)(image.data)[:count * 4]
	colors, clear := make([]u8, count * 3), make([]u8, count)
	solid := true
	for i in 0 ..< count {
		copy(colors[i * 3:][:3], pixels[i * 4:][:3])
		clear[i] = pixels[i * 4 + 3]
		solid &&= clear[i] == 255
	}
	size := fmt.tprintf("/Type /XObject /Subtype /Image /Width %d /Height %d /BitsPerComponent 8", image.width, image.height)
	mask := ""
	if !solid do mask = fmt.tprintf("/SMask %d 0 R", write_stream(w, fmt.tprintf("%s /ColorSpace /DeviceGray", size), clear))
	return write_stream(w, fmt.tprintf("%s /ColorSpace /DeviceRGB %s", size, mask), colors)
}

// How many colours a JPEG file has, from its frame's header; 0 when it can't be told.
@(private = "file")
jpeg_channels :: proc(data: []u8) -> int {
	i := 2
	for i + 9 < len(data) && data[i] == 0xFF {
		kind := data[i + 1]
		if kind >= 0xC0 && kind <= 0xC2 do return int(data[i + 9])
		i += 2 + int(data[i + 2]) << 8 + int(data[i + 3])
	}
	return 0
}

// ---- Fonts ---------------------------------------------------------------------------------

@(private = "file")
write_font :: proc(w: ^Pdf, face: Face) {
	font := &w.fonts[face]
	f := &faces[face]
	name := fmt.tprintf("DINGPD+Ding-%v", face)
	used, _ := slice.map_keys(font.used)
	slice.sort(used)

	program := write_stream(w, "", font_subset(f.data, used))
	descriptor := begin_object(w)
	fmt.sbprintf(&w.out, "<< /Type /FontDescriptor /FontName /%s /Flags 4 /FontBBox [-1000 -300 2000 1100] /ItalicAngle 0 /Ascent %.0f /Descent %.0f /CapHeight 720 /StemV 80 /FontFile2 %d 0 R >>", name, f.ascent * 1000, -f.descent * 1000, program)
	end_object(w)

	meanings := make([][2]int, len(used))
	for glyph, i in used do meanings[i] = {int(glyph), int(font.used[glyph])}
	to_unicode := write_meanings(w, meanings, 2)

	descendant := begin_object(w)
	fmt.sbprintf(&w.out, "<< /Type /Font /Subtype /CIDFontType2 /BaseFont /%s /CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> /CIDToGIDMap /Identity /FontDescriptor %d 0 R /W [", name, descriptor)
	for glyph in used do fmt.sbprintf(&w.out, "%d [%.1f] ", glyph, glyph_advance(face, glyph) * 1000)
	strings.write_string(&w.out, "] >>")
	end_object(w)

	begin_reserved(w, font.object)
	fmt.sbprintf(&w.out, "<< /Type /Font /Subtype /Type0 /BaseFont /%s /Encoding /Identity-H /DescendantFonts [%d 0 R] /ToUnicode %d 0 R >>", name, descendant, to_unicode)
	end_object(w)
}

// Which characters a font's codes stand for, so its words can be searched and copied. `bytes` is
// how long a code is.
@(private = "file")
write_meanings :: proc(w: ^Pdf, meanings: [][2]int, bytes: int) -> int {
	b := strings.builder_make()
	strings.write_string(&b, "/CIDInit /ProcSet findresource begin 12 dict begin begincmap /CMapName /Ding def /CMapType 2 def\n1 begincodespacerange ")
	strings.write_string(&b, "<00> <FF>" if bytes == 1 else "<0000> <FFFF>")
	strings.write_string(&b, " endcodespacerange\n")
	for from := 0; from < len(meanings); from += 100 {
		part := meanings[from:min(from + 100, len(meanings))]
		fmt.sbprintf(&b, "%d beginbfchar\n", len(part))
		for m in part {
			if bytes == 1 do fmt.sbprintf(&b, "<%02X> ", m[0])
			else do fmt.sbprintf(&b, "<%04X> ", m[0])
			r := rune(m[1])
			fmt.sbprintf(&b, "%s\n", utf16_hex(fmt.tprintf("%r", ' ' if r == '\t' else r)))
		}
		strings.write_string(&b, "endbfchar\n")
	}
	strings.write_string(&b, "endcmap end end\n")
	return write_stream(w, "", b.buf[:])
}

@(private = "file")
draw_drawn :: proc(w: ^Pdf, b: ^strings.Builder, text: string, face: Face, size, slant: f32, run: []Glyph, x, y: f32) {
	font := &w.fonts[face].drawn
	if font.codes == nil do font.codes = make(map[i32]int)
	for g, n in run {
		if g.id == NOTHING do continue
		means, ends := meaning(text, run, n)
		if means != "" do write_meaning(b, means)
		defer if ends do strings.write_string(b, "EMC\n")
		code, known := font.codes[g.id.index]
		if !known {
			code = len(font.glyphs)
			font.codes[g.id.index] = code
			append(&font.glyphs, g.id.index)
			if code % 256 == 0 do append(&font.objects, reserve_object(w))
		}
		fmt.sbprintf(b, "BT /F%d_%d %.3f Tf 1 0 %.2f 1 %.3f %.3f Tm <%02X> Tj ET\n", int(face), code / 256, size, slant, x + g.x + g.dx, y + g.dy, code % 256)
	}
}

@(private = "file")
write_drawn_fonts :: proc(w: ^Pdf, face: Face) {
	font := &w.fonts[face]
	for object, i in font.drawn.objects {
		glyphs := font.drawn.glyphs[i * 256:min(len(font.drawn.glyphs), (i + 1) * 256)]
		meanings := make([][2]int, len(glyphs))
		names, widths, procs, pictures := strings.builder_make(), strings.builder_make(), strings.builder_make(), strings.builder_make()
		for glyph, code in glyphs {
			meanings[code] = {code, int(font.used[glyph])}
			advance := glyph_advance(face, glyph) * 1000
			fmt.sbprintf(&names, "/g%d ", code)
			fmt.sbprintf(&widths, "%.1f ", advance)
			b := strings.builder_make()
			if e, ok := emoji_get(glyph); face == .Emoji && ok {
				image := emoji_image(e)
				if image.data != nil {
					picture := write_image_object(w, &image)
					rl.UnloadImage(image)
					fmt.sbprintf(&pictures, "/P%d %d 0 R ", picture, picture)
					fmt.sbprintf(&b, "%.1f 0 d0 q %.1f 0 0 %.1f %.1f %.1f cm /P%d Do Q", advance, e.w * 1000, e.h * 1000, e.x * 1000, (e.y - e.h) * 1000, picture)
				}
			} else if face != .Emoji {
				write_outline(&b, face, glyph, advance)
			}
			fmt.sbprintf(&procs, "/g%d %d 0 R ", code, write_stream(w, "", b.buf[:]))
		}
		to_unicode := write_meanings(w, meanings, 1)
		begin_reserved(w, object)
		fmt.sbprintf(&w.out, "<< /Type /Font /Subtype /Type3 /FontBBox [0 -250 1000 950] /FontMatrix [0.001 0 0 0.001 0 0] /FirstChar 0 /LastChar %d /Widths [%s] /Encoding << /Type /Encoding /Differences [0 %s] >> /CharProcs << %s >> /Resources << /XObject << %s >> >> /ToUnicode %d 0 R >>", len(glyphs) - 1, strings.to_string(widths), strings.to_string(names), strings.to_string(procs), strings.to_string(pictures), to_unicode)
		end_object(w)
	}
}

// A glyph as a shape to fill, in thousandths of an em.
@(private = "file")
write_outline :: proc(b: ^strings.Builder, face: Face, glyph: i32, advance: f32) {
	unit := faces[face].em * 1000
	outline := glyph_outline(face, glyph)
	defer glyph_outline_free(face, outline)
	lo, hi: [2]f32
	for p in outline {
		at := [2]f32{f32(p.x), f32(p.y)} * unit
		lo, hi = {min(lo.x, at.x), min(lo.y, at.y)}, {max(hi.x, at.x), max(hi.y, at.y)}
	}
	// A little more than the points, for curves that swing past them.
	fmt.sbprintf(b, "%.1f 0 %.0f %.0f %.0f %.0f d1\n", advance, lo.x - 50, lo.y - 50, hi.x + 50, hi.y + 50)
	pen: [2]f32
	for p in outline {
		to := [2]f32{f32(p.x), f32(p.y)} * unit
		h1, h2 := [2]f32{f32(p.cx), f32(p.cy)} * unit, [2]f32{f32(p.cx1), f32(p.cy1)} * unit
		switch p.kind {
		case .Move:
			fmt.sbprintf(b, "%.1f %.1f m\n", to.x, to.y)
		case .Line:
			fmt.sbprintf(b, "%.1f %.1f l\n", to.x, to.y)
		case .Curve, .Cubic:
			if p.kind == .Curve do h1, h2 = pen + (h1 - pen) * 2 / 3, to + (h1 - to) * 2 / 3
			fmt.sbprintf(b, "%.1f %.1f %.1f %.1f %.1f %.1f c\n", h1.x, h1.y, h2.x, h2.y, to.x, to.y)
		}
		pen = to
	}
	strings.write_string(b, "f")
}

// The font file with only the outlines of `used`; every glyph keeps its number.
@(private = "file")
font_subset :: proc(data: []u8, used: []i32) -> []u8 {
	u16_at :: proc(d: []u8, at: int) -> int {
		return int(d[at]) << 8 | int(d[at + 1])
	}
	u32_at :: proc(d: []u8, at: int) -> int {
		return u16_at(d, at) << 16 | u16_at(d, at + 2)
	}
	put :: proc(out: ^[dynamic]u8, value, bytes: int) {
		for i in 0 ..< bytes do append(out, u8(value >> uint(8 * (bytes - 1 - i))))
	}
	tables := make(map[string][]u8)
	for i in 0 ..< u16_at(data, 4) {
		record := data[12 + 16 * i:][:16]
		tables[string(record[:4])] = data[u32_at(record, 8):][:u32_at(record, 12)]
	}
	head, loca, glyf := tables["head"], tables["loca"], tables["glyf"]
	if head == nil || loca == nil || glyf == nil do return data
	count := u16_at(tables["maxp"], 4)
	outline :: proc(head, loca, glyf: []u8, glyph: int) -> []u8 {
		long := u16_at(head, 50) == 1
		from := u32_at(loca, 4 * glyph) if long else 2 * u16_at(loca, 2 * glyph)
		to := u32_at(loca, 4 * glyph + 4) if long else 2 * u16_at(loca, 2 * glyph + 2)
		return glyf[from:to]
	}

	// An accented letter is drawn from its parts, so those stay too.
	keep := make([]bool, count)
	waiting := make([dynamic]int)
	append(&waiting, 0)
	for glyph in used do append(&waiting, int(glyph))
	for len(waiting) > 0 {
		glyph := pop(&waiting)
		if glyph >= count || keep[glyph] do continue
		keep[glyph] = true
		shape := outline(head, loca, glyf, glyph)
		if len(shape) < 10 || shape[0] < 0x80 do continue
		for at := 10; at + 4 <= len(shape); {
			flags := u16_at(shape, at)
			append(&waiting, u16_at(shape, at + 2))
			at += 8 if flags & 0x1 != 0 else 6
			if flags & 0x8 != 0 do at += 2
			if flags & 0x40 != 0 do at += 4
			if flags & 0x80 != 0 do at += 8
			if flags & 0x20 == 0 do break
		}
	}
	new_loca, new_glyf := make([dynamic]u8), make([dynamic]u8)
	for glyph in 0 ..< count {
		put(&new_loca, len(new_glyf), 4)
		if !keep[glyph] do continue
		append(&new_glyf, ..outline(head, loca, glyf, glyph))
		for len(new_glyf) % 4 != 0 do append(&new_glyf, 0)
	}
	put(&new_loca, len(new_glyf), 4)
	new_head := slice.clone(head)
	new_head[50], new_head[51] = 0, 1
	tables["head"], tables["loca"], tables["glyf"] = new_head, new_loca[:], new_glyf[:]

	NAMES := [?]string{"cvt ", "fpgm", "glyf", "head", "hhea", "hmtx", "loca", "maxp", "prep"}
	kept := 0
	for name in NAMES do if name in tables do kept += 1
	out, bodies := make([dynamic]u8), make([dynamic]u8)
	put(&out, 0x10000, 4)
	put(&out, kept, 2)
	steps := int(math.floor(math.log2(f32(kept))))
	put(&out, 16 << uint(steps), 2)
	put(&out, steps, 2)
	put(&out, 16 * kept - 16 << uint(steps), 2)
	for name in NAMES {
		table := tables[name] or_continue
		at := len(bodies)
		append(&bodies, ..table)
		for len(bodies) % 4 != 0 do append(&bodies, 0)
		sum := 0
		for i := at; i < len(bodies); i += 4 do sum += u32_at(bodies[:], i)
		append(&out, name)
		put(&out, sum & 0xFFFF_FFFF, 4)
		put(&out, 12 + 16 * kept + at, 4)
		put(&out, len(table), 4)
	}
	append(&out, ..bodies[:])
	return out[:]
}
