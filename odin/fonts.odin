package ding

// Type: glyph measures, and a texture that glyphs are rasterised into as they are first drawn.
// Positions are in points; `ui_scale` turns them into pixels, so text stays sharp at any scale.

import "base:runtime"
import "core:c"
import "core:math"
import "core:os"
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
	GetGlyphKernAdvance :: proc(info: ^Font_Info, a, b: c.int) -> c.int ---
	GetGlyphBitmapBoxSubpixel :: proc(info: ^Font_Info, glyph: c.int, sx, sy, dx, dy: f32, x0, y0, x1, y1: ^c.int) ---
	MakeGlyphBitmapSubpixel :: proc(info: ^Font_Info, out: [^]u8, w, h, stride: c.int, sx, sy, dx, dy: f32, glyph: c.int) ---
}

Face :: enum u8 {
	Regular,
	Medium,
	Semibold,
	Mono,
	Fallback, // the system's, for characters the others lack
}

@(private = "file")
FALLBACK_PATHS := [?]string{"/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf", "/usr/share/fonts/TTF/DejaVuSans.ttf", "/usr/share/fonts/dejavu-sans-fonts/DejaVuSans.ttf"}

@(private = "file")
Face_Data :: struct {
	info:            Font_Info,
	em:              f32, // font units to ems
	ascent, descent: f32, // in ems, both positive
	loaded:          bool,
}

Glyph_Id :: struct {
	face:    Face,
	index:   i32,
	advance: f32, // in ems
}

@(private = "file")
faces: [Face]Face_Data
@(private = "file")
glyph_ids: map[u64]Glyph_Id
@(private = "file")
kerns: map[u64]f32

ui_scale: f32 = 1

fonts_init :: proc() {
	if faces[.Regular].loaded do return
	// Kept for the whole run, whatever allocator the caller is using.
	context.allocator = runtime.heap_allocator()
	glyph_ids = make(map[u64]Glyph_Id)
	kerns = make(map[u64]f32)
	load_face(.Regular, #load("assets/fonts/Inter-Regular.ttf"))
	load_face(.Medium, #load("assets/fonts/Inter-Medium.ttf"))
	load_face(.Semibold, #load("assets/fonts/Inter-SemiBold.ttf"))
	load_face(.Mono, #load("../assets/fonts/IBMPlexMono-Regular.ttf"))
	for path in FALLBACK_PATHS {
		if data, err := os.read_entire_file(path, context.allocator); err == nil {
			load_face(.Fallback, data)
			break
		}
	}
}

@(private = "file")
load_face :: proc(face: Face, data: []u8) {
	f := &faces[face]
	if InitFont(&f.info, raw_data(data), 0) == 0 do return
	f.em = ScaleForMappingEmToPixels(&f.info, 1)
	ascent, descent, gap: c.int
	GetFontVMetrics(&f.info, &ascent, &descent, &gap)
	f.ascent, f.descent = f32(ascent) * f.em, -f32(descent) * f.em
	f.loaded = true
}

// The glyph for `r`, from the fallback face when this one lacks it.
glyph_id :: proc(face: Face, r: rune) -> Glyph_Id {
	key := u64(face) << 32 | u64(r)
	if g, ok := glyph_ids[key]; ok do return g
	g := Glyph_Id {
		face = face,
	}
	g.index = FindGlyphIndex(&faces[face].info, c.int(r))
	if g.index == 0 && faces[.Fallback].loaded {
		if index := FindGlyphIndex(&faces[.Fallback].info, c.int(r)); index != 0 {
			g.face, g.index = .Fallback, index
		}
	}
	advance, bearing: c.int
	GetGlyphHMetrics(&faces[g.face].info, g.index, &advance, &bearing)
	g.advance = f32(advance) * faces[g.face].em
	glyph_ids[key] = g
	return g
}

// The space to add between two glyphs, in ems.
kerning :: proc(a, b: Glyph_Id) -> f32 {
	if a.face != b.face || a.face == .Mono do return 0
	key := u64(a.face) << 48 | u64(a.index) << 24 | u64(b.index)
	if k, ok := kerns[key]; ok do return k
	k := f32(GetGlyphKernAdvance(&faces[a.face].info, a.index, b.index)) * faces[a.face].em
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
	texture:   rl.Texture2D,
	glyphs:    map[Atlas_Key]Atlas_Glyph,
	x, y, row: c.int, // the next free spot, and the height of its row
}

@(private = "file")
atlas_glyph :: proc(key: Atlas_Key) -> Atlas_Glyph {
	if g, ok := atlas.glyphs[key]; ok do return g
	if atlas.texture.id == 0 {
		blank := make([]u8, ATLAS * ATLAS * 2, context.temp_allocator)
		image := rl.Image{raw_data(blank), ATLAS, ATLAS, 1, .UNCOMPRESSED_GRAY_ALPHA}
		atlas.texture = rl.LoadTextureFromImage(image)
		rl.SetTextureFilter(atlas.texture, .BILINEAR)
	}
	f := &faces[key.face]
	scale := ScaleForMappingEmToPixels(&f.info, f32(key.size) / 8)
	shift := f32(key.phase) / PHASES
	x0, y0, x1, y1: c.int
	GetGlyphBitmapBoxSubpixel(&f.info, key.index, scale, scale, shift, 0, &x0, &y0, &x1, &y1)
	w, h := x1 - x0, y1 - y0
	g: Atlas_Glyph
	if w > 0 && h > 0 && w < ATLAS && h < ATLAS {
		if atlas.x + w + 1 > ATLAS {
			atlas.x, atlas.y, atlas.row = 0, atlas.y + atlas.row + 1, 0
		}
		if atlas.y + h + 1 > ATLAS {
			// Full: draw what is waiting, then start again.
			rlgl.DrawRenderBatchActive()
			clear(&atlas.glyphs)
			atlas.x, atlas.y, atlas.row = 0, 0, 0
		}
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
		rl.UpdateTextureRec(atlas.texture, {f32(atlas.x), f32(atlas.y), f32(pw), f32(ph)}, raw_data(pixels))
		g = {f32(atlas.x), f32(atlas.y), f32(w), f32(h), f32(x0), f32(y0)}
		atlas.x += pw
		atlas.row = max(atlas.row, h)
	}
	atlas.glyphs[key] = g
	return g
}

// Draws one glyph with its pen at (x, baseline), in points.
draw_glyph :: proc(id: Glyph_Id, x, baseline, size: f32, color: rl.Color, italic := false, bold := false) {
	px, py := x * ui_scale, math.round(baseline * ui_scale)
	left := math.floor(px)
	phase := min(u8((px - left) * PHASES), PHASES - 1)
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
	rlgl.SetTexture(atlas.texture.id)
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

text_width :: proc(s: string, face: Face, size: f32) -> (w: f32) {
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
