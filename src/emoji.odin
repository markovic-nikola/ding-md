package ding

// Colour emoji, read straight from the desktop's emoji font: a table of PNG pictures, which
// stb_truetype doesn't know about.

import rl "vendor:raylib"

Emoji :: struct {
	png:     []u8,
	x, y:    f32, // from the pen to the picture's top left corner, y up, in ems
	w, h:    f32, // in ems
	advance: f32,
}

@(private = "file")
emoji_font: struct {
	data:       []u8,
	characters: int, // where its character map starts
	places:     int, // its table of where pictures are
	pictures:   int, // the pictures
}

@(private = "file")
big_u16 :: proc(d: []u8, at: int) -> int {
	return int(d[at]) << 8 | int(d[at + 1]) if at + 2 <= len(d) else 0
}

@(private = "file")
big_u32 :: proc(d: []u8, at: int) -> int {
	return big_u16(d, at) << 16 | big_u16(d, at + 2)
}

// Takes up an emoji font. False when it isn't one with pictures.
emoji_load :: proc(data: []u8) -> bool {
	f := &emoji_font
	characters := 0
	for i in 0 ..< big_u16(data, 4) {
		record := 12 + 16 * i
		if record + 16 > len(data) do return false
		at := big_u32(data, record + 8)
		switch string(data[record:][:4]) {
		case "cmap":
			characters = at
		case "CBLC":
			f.places = at
		case "CBDT":
			f.pictures = at
		}
	}
	if characters == 0 || f.places == 0 || f.pictures == 0 do return false
	for i in 0 ..< big_u16(data, characters + 2) {
		at := characters + big_u32(data, characters + 4 + 8 * i + 4)
		if big_u16(data, at) == 12 do f.characters = at
	}
	if f.characters == 0 do return false
	f.data = data
	return true
}

emoji_data :: proc() -> []u8 {return emoji_font.data}

// Whether a character is a picture by itself; others, such as ✓ and ☑, are signs in the text.
is_emoji :: proc(r: rune) -> bool {
	if r >= 0x1F000 do return r < 0x20000
	switch r {
	case 0x231A, 0x231B, 0x23E9 ..= 0x23EC, 0x23F0, 0x23F3, 0x25FD, 0x25FE, 0x2614, 0x2615, 0x2648 ..= 0x2653, 0x267F, 0x2693, 0x26A1, 0x26AA, 0x26AB, 0x26BD, 0x26BE, 0x26C4, 0x26C5, 0x26CE, 0x26D4, 0x26EA, 0x26F2, 0x26F3, 0x26F5, 0x26FA, 0x26FD, 0x2705, 0x270A, 0x270B, 0x2728, 0x274C, 0x274E, 0x2753 ..= 0x2755, 0x2757, 0x2795 ..= 0x2797, 0x27B0, 0x27BF, 0x2B1B, 0x2B1C, 0x2B50, 0x2B55:
		return true
	}
	return false
}

// The number of the emoji for `r`; 0 when the font has none.
emoji_index :: proc(r: rune) -> i32 {
	d, at := emoji_font.data, emoji_font.characters
	if d == nil do return 0
	lo, hi := 0, big_u32(d, at + 12)
	for lo < hi {
		mid := (lo + hi) / 2
		group := at + 16 + 12 * mid
		first, last := big_u32(d, group), big_u32(d, group + 4)
		switch {
		case int(r) < first:
			hi = mid
		case int(r) > last:
			lo = mid + 1
		case:
			return i32(big_u32(d, group + 8) + int(r) - first)
		}
	}
	return 0
}

emoji_get :: proc(index: i32) -> (e: Emoji, ok: bool) {
	d, strike := emoji_font.data, emoji_font.places + 8
	if d == nil || index == 0 do return
	glyph := int(index)
	list := emoji_font.places + big_u32(d, strike)
	per_em := f32(d[strike + 45])
	for i in 0 ..< big_u32(d, strike + 8) {
		first, last := big_u16(d, list + 8 * i), big_u16(d, list + 8 * i + 2)
		if glyph < first || glyph > last do continue
		at := list + big_u32(d, list + 8 * i + 4)
		n := glyph - first
		from: int
		switch big_u16(d, at) {
		case 1:
			from = big_u32(d, at + 8 + 4 * n)
		case 3:
			from = big_u16(d, at + 8 + 2 * n)
		case:
			return
		}
		from += emoji_font.pictures + big_u32(d, at + 4)
		measures: int // how many bytes of them come before the picture
		switch big_u16(d, at + 2) {
		case 17:
			measures = 5
		case 18:
			measures = 8
		case:
			return
		}
		size := big_u32(d, from + measures)
		if from + measures + 4 + size > len(d) || per_em == 0 do return
		e.h, e.w = f32(d[from]) / per_em, f32(d[from + 1]) / per_em
		e.x, e.y = f32(i8(d[from + 2])) / per_em, f32(i8(d[from + 3])) / per_em
		e.advance = f32(d[from + 4]) / per_em
		e.png = d[from + measures + 4:][:size]
		return e, true
	}
	return
}

// The emoji's picture, for the caller to unload.
emoji_image :: proc(e: Emoji) -> rl.Image {
	image := rl.LoadImageFromMemory(".png", raw_data(e.png), i32(len(e.png)))
	if image.data != nil do rl.ImageFormat(&image, .UNCOMPRESSED_R8G8B8A8)
	return image
}
