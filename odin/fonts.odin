package ding

// Type: glyph measures, and a texture that glyphs are rasterised into as they are first drawn.
// Positions are in points; `ui_scale` turns them into pixels, so text stays sharp at any scale.

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import rl "vendor:raylib"
import "vendor:raylib/rlgl"

// Built by build.sh from the stb_truetype source that ships with Odin.
foreign import stbtt "build/stb_truetype.a"

@(private = "file")
Font_Info :: struct #align (16) {
	opaque: [256]u8, // stbtt_fontinfo takes 160 bytes; only stb looks inside
}

@(private = "file", default_calling_convention = "c", link_prefix = "stbtt_")
foreign stbtt {
	InitFont :: proc(info: ^Font_Info, data: [^]u8, offset: c.int) -> c.int ---
	FindGlyphIndex :: proc(info: ^Font_Info, codepoint: c.int) -> c.int ---
	ScaleForMappingEmToPixels :: proc(info: ^Font_Info, pixels: f32) -> f32 ---
	GetFontVMetrics :: proc(info: ^Font_Info, ascent, descent, line_gap: ^c.int) ---
	GetGlyphHMetrics :: proc(info: ^Font_Info, glyph: c.int, advance, bearing: ^c.int) ---
	GetFontOffsetForIndex :: proc(data: [^]u8, index: c.int) -> c.int ---
	GetGlyphKernAdvance :: proc(info: ^Font_Info, a, b: c.int) -> c.int ---
	GetGlyphBitmapBoxSubpixel :: proc(info: ^Font_Info, glyph: c.int, sx, sy, dx, dy: f32, x0, y0, x1, y1: ^c.int) ---
	GetGlyphShape :: proc(info: ^Font_Info, glyph: c.int, points: ^[^]Outline_Point) -> c.int ---
	FreeShape :: proc(info: ^Font_Info, points: [^]Outline_Point) ---
	MakeGlyphBitmapSubpixel :: proc(info: ^Font_Info, out: [^]u8, w, h, stride: c.int, sx, sy, dx, dy: f32, glyph: c.int) ---
}

Face :: enum u8 {
	Regular,
	Medium,
	Semibold,
	Mono,
	Mono_Bold,
	Print_Mono, // code in exports, whatever the desktop's is
	Fallback, // the system's, for characters the others lack
	Fallback_2,
	Fallback_3,
	Fallback_4,
	Fallback_5,
	Fallback_6,
	Fallback_7,
	Fallback_8,
	Emoji, // pictures, see emoji.odin; its glyph 0 is nothing at all
}
FALLBACKS :: bit_set[Face]{.Fallback, .Fallback_2, .Fallback_3, .Fallback_4, .Fallback_5, .Fallback_6, .Fallback_7, .Fallback_8}

// One point of an outline, as stb gives it, in font units.
Outline_Point :: struct {
	x, y, cx, cy, cx1, cy1: i16,
	kind:                   enum u8 {
		Move = 1,
		Line,
		Curve, // one handle
		Cubic, // two
	},
	padding:                u8,
}

@(private = "file")
PLEX_MONO := #load("../assets/fonts/IBMPlexMono-Regular.ttf")

@(private = "file")
FALLBACK_PATHS := [?]string{"/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf", "/usr/share/fonts/TTF/DejaVuSans.ttf", "/usr/share/fonts/dejavu-sans-fonts/DejaVuSans.ttf"}

Face_Data :: struct {
	info:            Font_Info,
	data:            []u8,
	number:          int, // which of the faces in the file it is
	embeds:          bool, // whether a PDF can carry the file
	bold:            bool, // a fallback for bold text
	em:              f32, // font units to ems
	ascent, descent: f32, // in ems, both positive
	loaded:          bool,
}

Glyph_Id :: struct {
	face:    Face,
	index:   i32,
	advance: f32, // in ems
}

// Draws nothing and takes no room.
NOTHING :: Glyph_Id{face = .Emoji}

faces: [Face]Face_Data
// Each thread keeps its own: an export measures text while the window does too.
@(private = "file", thread_local)
glyph_ids: map[u64]Glyph_Id
@(private = "file", thread_local)
kerns: map[u64]f32

ui_scale: f32 = 1

fonts_init :: proc() {
	if faces[.Regular].loaded do return
	// Kept for the whole run, whatever allocator the caller is using.
	context.allocator = runtime.heap_allocator()
	load_face(.Regular, #load("assets/fonts/Inter-Regular.ttf"))
	load_face(.Medium, #load("assets/fonts/Inter-Medium.ttf"))
	load_face(.Semibold, #load("assets/fonts/Inter-SemiBold.ttf"))
	// Code is in the desktop's own monospace, as in the Rust version, or else in the one built in.
	if load_system_face(.Mono, "monospace") do load_system_face(.Mono_Bold, "monospace:bold")
	load_face(.Print_Mono, PLEX_MONO)
	if !faces[.Mono].loaded do load_face(.Mono, PLEX_MONO)
	for path in FALLBACK_PATHS {
		if data, err := os.read_entire_file(path, context.allocator); err == nil {
			load_face(.Fallback, data)
			break
		}
	}
}

// Loads the font the desktop uses for a name such as "monospace".
@(private = "file")
load_system_face :: proc(face: Face, name: string) -> bool {
	state, answer, _, err := os.process_exec({command = {"fc-match", "-f", "%{file}|%{index}", name}}, context.temp_allocator)
	if err != nil || state.exit_code != 0 do return false
	path, _, index := strings.partition(string(answer), "|")
	data, unread := os.read_entire_file(path, context.allocator)
	if unread != nil do return false
	number, _ := strconv.parse_int(index)
	return load_face(face, data, number & 0xFFFF) // the rest of it picks a variation
}

// The fallback face that has `r`: one that is loaded, or else what the desktop suggests.
@(private = "file")
fallback_for :: proc(r: rune, bold: bool) -> (face: Face, index: i32) {
	@(static) lock: sync.Mutex
	@(static) asked: map[[2]int]bool
	question := [2]int{int(r), int(bold)}
	sync.guard(&lock)
	for f in FALLBACKS {
		if faces[f].loaded && faces[f].bold != bold do continue
		if !faces[f].loaded {
			// Private characters mean something to one app only, and no font is asked about twice.
			if r < 0x80 || r >= 0xE000 && r < 0xF900 || asked[question] do break
			context.allocator = runtime.heap_allocator()
			if asked == nil do asked = make(map[[2]int]bool)
			asked[question] = true
			if !load_system_face(f, fmt.tprintf("sans%s:charset=%x", ":bold" if bold else "", int(r))) do break
			faces[f].bold = bold
		}
		if index = FindGlyphIndex(&faces[f].info, c.int(r)); index != 0 do return f, index
	}
	return .Regular, 0
}

@(private = "file")
emoji_for :: proc(r: rune) -> i32 {
	@(static) once: sync.Once
	sync.once_do(&once, proc() {
		context = runtime.default_context()
		state, path, _, err := os.process_exec({command = {"fc-match", "-f", "%{file}", "emoji"}}, context.temp_allocator)
		if err != nil || state.exit_code != 0 do return
		data, unread := os.read_entire_file(string(path), context.allocator)
		if unread == nil && !emoji_load(data) do delete(data)
	})
	return emoji_index(r)
}

@(private = "file")
load_face :: proc(face: Face, data: []u8, index := 0) -> bool {
	f := &faces[face]
	if len(data) == 0 do return false
	offset := GetFontOffsetForIndex(raw_data(data), c.int(index))
	if offset < 0 || InitFont(&f.info, raw_data(data), offset) == 0 do return false
	// It takes one with a single face, whose letters are TrueType outlines.
	f.embeds = data[0] == 0 || string(data[:4]) == "true"
	f.em = ScaleForMappingEmToPixels(&f.info, 1)
	ascent, descent, gap: c.int
	GetFontVMetrics(&f.info, &ascent, &descent, &gap)
	f.ascent, f.descent = f32(ascent) * f.em, -f32(descent) * f.em
	f.data, f.number, f.loaded = data, index, true
	return true
}

// The glyph for `r`, from the fallback face when this one lacks it.
glyph_id :: proc(face: Face, r: rune) -> Glyph_Id {
	if face == .Mono_Bold && !faces[face].loaded do return glyph_id(.Mono, r) // thickened as it's drawn
	key := u64(face) << 32 | u64(r)
	if g, ok := glyph_ids[key]; ok do return g
	g := Glyph_Id {
		face = face,
	}
	switch {
	case r >= 0xFE00 && r <= 0xFE0F, r >= 0x200B && r <= 0x200D, r == 0x2060, r == 0xFEFF:
		g.face = .Emoji // characters that only say how to treat others
	case is_emoji(r):
		if index := emoji_for(r); index != 0 do g.face, g.index = .Emoji, index
	}
	if g.face != .Emoji do g.index = FindGlyphIndex(&faces[face].info, c.int(r))
	if g.index == 0 && g.face != .Emoji {
		if other, index := fallback_for(r, face == .Semibold || face == .Mono_Bold); index != 0 do g.face, g.index = other, index
	}
	g.advance = glyph_advance(g.face, g.index)
	if glyph_ids == nil do glyph_ids = make(map[u64]Glyph_Id, runtime.heap_allocator())
	glyph_ids[key] = g
	return g
}

face_has :: proc(face: Face, r: rune) -> bool {
	return FindGlyphIndex(&faces[face].info, c.int(r)) != 0
}

// `r` as a picture, for one followed by the character that asks for that.
glyph_id_emoji :: proc(face: Face, r: rune) -> Glyph_Id {
	index := emoji_for(r)
	return {.Emoji, index, glyph_advance(.Emoji, index)} if index != 0 else glyph_id(face, r)
}

// A glyph's own width, in ems.
glyph_advance :: proc(face: Face, index: i32) -> f32 {
	if face == .Emoji {
		e, _ := emoji_get(index)
		return e.advance
	}
	advance, bearing: c.int
	GetGlyphHMetrics(&faces[face].info, index, &advance, &bearing)
	return f32(advance) * faces[face].em
}

// A glyph's outline in font units; free it with `glyph_outline_free`.
glyph_outline :: proc(face: Face, index: i32) -> []Outline_Point {
	points: [^]Outline_Point
	count := GetGlyphShape(&faces[face].info, index, &points)
	return points[:count]
}

glyph_outline_free :: proc(face: Face, outline: []Outline_Point) {
	FreeShape(&faces[face].info, raw_data(outline))
}

// Frees what a thread that measured text kept.
fonts_thread_end :: proc() {
	delete(glyph_ids)
	delete(kerns)
	glyph_ids, kerns = nil, nil
}

// The space to add between two glyphs, in ems.
kerning :: proc(a, b: Glyph_Id) -> f32 {
	if a.face != b.face || a.face == .Mono || a.face == .Mono_Bold || a.face == .Print_Mono || a.face == .Emoji do return 0
	key := u64(a.face) << 48 | u64(a.index) << 24 | u64(b.index)
	if k, ok := kerns[key]; ok do return k
	k := f32(GetGlyphKernAdvance(&faces[a.face].info, a.index, b.index)) * faces[a.face].em
	if kerns == nil do kerns = make(map[u64]f32, runtime.heap_allocator())
	kerns[key] = k
	return k
}

// How far below a line's top its baseline sits, with the text centred in the line.
baseline_in :: proc(face: Face, size, height: f32) -> f32 {
	f := &faces[face]
	return (height - (f.ascent + f.descent) * size) / 2 + f.ascent * size
}

// ---- Atlas ---------------------------------------------------------------------------------

@(private = "file")
ATLAS :: 2048
@(private = "file")
PHASES :: 4 // glyphs are drawn at quarter-pixel steps, for even spacing

@(private = "file")
Atlas_Key :: struct {
	face:  Face,
	phase: u8,
	size:  u16, // in eighths of a pixel
	index: i32,
}

@(private = "file")
Atlas_Glyph :: struct {
	x, y, w, h: f32, // in the texture
	dx, dy:     f32, // from the pen to the bitmap's corner
}

@(private = "file")
atlas: struct {
	sheets: [Atlas_Sheet]struct {
		texture:   rl.Texture2D,
		x, y, row: c.int, // the next free spot, and the height of its row
	},
	glyphs: map[Atlas_Key]Atlas_Glyph,
}

@(private = "file")
Atlas_Sheet :: enum {
	Letters, // how much of each pixel is covered
	Colours, // made when the first emoji is drawn
}

@(private = "file")
sheet_of :: proc(face: Face) -> Atlas_Sheet {
	return .Colours if face == .Emoji else .Letters
}

// Finds room for `w` by `h` pixels, emptying the atlas when it is full.
@(private = "file")
atlas_place :: proc(sheet: Atlas_Sheet, w, h: c.int) -> (x, y: c.int) {
	s := &atlas.sheets[sheet]
	if s.texture.id == 0 {
		bytes := 2 if sheet == .Letters else 4
		blank := make([]u8, ATLAS * ATLAS * bytes, context.temp_allocator)
		image := rl.Image{raw_data(blank), ATLAS, ATLAS, 1, .UNCOMPRESSED_GRAY_ALPHA if sheet == .Letters else .UNCOMPRESSED_R8G8B8A8}
		s.texture = rl.LoadTextureFromImage(image)
		rl.SetTextureFilter(s.texture, .BILINEAR)
	}
	if s.x + w > ATLAS do s.x, s.y, s.row = 0, s.y + s.row, 0
	if s.y + h > ATLAS {
		// Draw what is waiting, then start again.
		rlgl.DrawRenderBatchActive()
		clear(&atlas.glyphs)
		for &other in atlas.sheets do other.x, other.y, other.row = 0, 0, 0
	}
	x, y = s.x, s.y
	s.x += w
	s.row = max(s.row, h)
	return
}

@(private = "file")
atlas_emoji :: proc(key: Atlas_Key) -> (g: Atlas_Glyph) {
	e, _ := emoji_get(key.index)
	if len(e.png) == 0 do return
	image := emoji_image(e)
	defer rl.UnloadImage(image)
	if image.data == nil do return
	size := f32(key.size) / 8
	w, h := i32(math.round(e.w * size)), i32(math.round(e.h * size))
	if w < 1 || h < 1 || w + 2 > ATLAS || h + 2 > ATLAS do return
	rl.ImageAlphaPremultiply(&image)
	rl.ImageResize(&image, w, h)
	// Back to plain colours, which is what everything else is drawn with.
	pixels := ([^][4]u8)(image.data)[:w * h]
	for &p in pixels {
		if p.a > 0 do for i in 0 ..< 3 do p[i] = u8(min(int(p[i]) * 255 / int(p.a), 255))
	}
	rl.ImageResizeCanvas(&image, w + 1, h + 1, 0, 0, rl.BLANK)
	x, y := atlas_place(.Colours, w + 1, h + 1)
	rl.UpdateTextureRec(atlas.sheets[.Colours].texture, {f32(x), f32(y), f32(w + 1), f32(h + 1)}, image.data)
	return {f32(x), f32(y), f32(w), f32(h), math.round(e.x * size), -math.round(e.y * size)}
}

@(private = "file")
atlas_glyph :: proc(key: Atlas_Key) -> Atlas_Glyph {
	if g, ok := atlas.glyphs[key]; ok do return g
	if key.face == .Emoji {
		g := atlas_emoji(key)
		atlas.glyphs[key] = g
		return g
	}
	f := &faces[key.face]
	scale := ScaleForMappingEmToPixels(&f.info, f32(key.size) / 8)
	shift := f32(key.phase) / PHASES
	x0, y0, x1, y1: c.int
	GetGlyphBitmapBoxSubpixel(&f.info, key.index, scale, scale, shift, 0, &x0, &y0, &x1, &y1)
	w, h := x1 - x0, y1 - y0
	g: Atlas_Glyph
	if w > 0 && h > 0 && w < ATLAS && h < ATLAS {
		coverage := make([]u8, w * h, context.temp_allocator)
		MakeGlyphBitmapSubpixel(&f.info, raw_data(coverage), w, h, w, scale, scale, shift, 0, key.index)
		// One clear pixel around each glyph, so a slanted one doesn't pick up its neighbours.
		pw, ph := w + 1, h + 1
		pixels := make([]u8, pw * ph * 2, context.temp_allocator)
		for row in 0 ..< h {
			for col in 0 ..< w {
				at := (row * pw + col) * 2
				pixels[at], pixels[at + 1] = 255, coverage[row * w + col]
			}
		}
		x, y := atlas_place(.Letters, pw, ph)
		rl.UpdateTextureRec(atlas.sheets[.Letters].texture, {f32(x), f32(y), f32(pw), f32(ph)}, raw_data(pixels))
		g = {f32(x), f32(y), f32(w), f32(h), f32(x0), f32(y0)}
	}
	atlas.glyphs[key] = g
	return g
}

// Draws one glyph with its pen at (x, baseline), in points.
draw_glyph :: proc(id: Glyph_Id, x, baseline, size: f32, color: rl.Color, italic := false, bold := false) {
	px, py := x * ui_scale, math.round(baseline * ui_scale)
	left := math.floor(px)
	phase := min(u8((px - left) * PHASES), PHASES - 1)
	color, italic := color, italic
	if id.face == .Emoji {
		if id.index == 0 do return
		left, phase, italic = math.round(px), 0, false
		color.rgb = 255
	}
	g := atlas_glyph({id.face, phase, u16(math.round(size * ui_scale * 8)), id.index})
	if g.w == 0 do return
	x0, y0 := left + g.dx, py + g.dy
	x1, y1 := x0 + g.w, y0 + g.h
	// Slanted about the baseline, for the faces that have no italic here.
	SLANT :: 0.18
	top := (py - y0) * SLANT if italic else 0
	bottom := (py - y1) * SLANT if italic else 0
	u0, v0 := g.x / ATLAS, g.y / ATLAS
	u1, v1 := (g.x + g.w) / ATLAS, (g.y + g.h) / ATLAS
	rlgl.SetTexture(atlas.sheets[sheet_of(id.face)].texture.id)
	rlgl.Begin(rlgl.QUADS)
	rlgl.Color4ub(color.r, color.g, color.b, color.a)
	for pass in 0 ..< (2 if bold else 1) {
		dx := f32(pass) * max(size * ui_scale * 0.035, 0.5)
		rlgl.TexCoord2f(u0, v0)
		rlgl.Vertex2f(x0 + top + dx, y0)
		rlgl.TexCoord2f(u0, v1)
		rlgl.Vertex2f(x0 + bottom + dx, y1)
		rlgl.TexCoord2f(u1, v1)
		rlgl.Vertex2f(x1 + bottom + dx, y1)
		rlgl.TexCoord2f(u1, v0)
		rlgl.Vertex2f(x1 + top + dx, y0)
	}
	rlgl.End()
	rlgl.SetTexture(0)
}

// ---- Short strings: the window's own labels ------------------------------------------------

// A label's words set on one line, for text that needs shaping or a caret.
label_layout :: proc(s: string, face: Face, size: f32) -> Layout {
	type := Type{face = face, sizes = size, heights = size}
	return layout_make(s, make([]Style, len(s), context.temp_allocator), type, 0, context.temp_allocator)
}

text_width :: proc(s: string, face: Face, size: f32) -> (w: f32) {
	if needs_shaping(s) {
		l := label_layout(s, face, size)
		return line_width(&l, l.lines[0])
	}
	prev: Glyph_Id
	for r, i in s {
		g := glyph_id(face, r)
		if i > 0 do w += kerning(prev, g) * size
		w += g.advance * size
		prev = g
	}
	return
}

// Draws `s` with its capitals centred on `cy`; returns where it ends.
draw_text :: proc(s: string, x, cy: f32, face: Face, size: f32, color: rl.Color, italic := false) -> f32 {
	x := x
	if needs_shaping(s) {
		l := label_layout(s, face, size)
		for g in l.glyphs do draw_glyph(g.id, x + g.x + g.dx, cy + 0.36 * size - g.dy, size, color, italic)
		return x + line_width(&l, l.lines[0])
	}
	prev: Glyph_Id
	for r, i in s {
		g := glyph_id(face, r)
		if i > 0 do x += kerning(prev, g) * size
		draw_glyph(g, x, cy + 0.36 * size, size, color, italic)
		x += g.advance * size
		prev = g
	}
	return x
}

// As much of `s` as fits in `width`, ending in an ellipsis when some is left out.
draw_text_fit :: proc(s: string, x, cy, width: f32, face: Face, size: f32, color: rl.Color) -> f32 {
	if text_width(s, face, size) <= width do return draw_text(s, x, cy, face, size, color)
	room := width - text_width("…", face, size)
	end := 0
	for end < len(s) {
		next := next_rune(s, end)
		if text_width(s[:next], face, size) > room do break
		end = next
	}
	return draw_text("…", draw_text(s[:end], x, cy, face, size, color), cy, face, size, color)
}

// `s` in lines no wider than `width`, broken at spaces.
wrap_text :: proc(s: string, width: f32, face: Face, size: f32) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	start, fits := 0, 0 // the line's start, and how far it is known to fit
	for at := 0; at < len(s); {
		end := strings.index_byte(s[at + 1:], ' ')
		end = len(s) if end < 0 else at + 1 + end
		if fits > start && text_width(s[start:end], face, size) > width {
			append(&out, s[start:fits])
			start = fits + 1
		}
		at, fits = end, end
	}
	append(&out, s[start:])
	return out[:]
}
