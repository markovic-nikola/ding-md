package ding

// Ding's palette and type, with the values of ../src/theme.rs: cool paper, blue-black ink,
// graphite for everything that should recede, and one brass accent.

import "core:os"
import "core:strings"
import "core:time"
import rl "vendor:raylib"

Palette :: struct {
	paper, raised, ink, graphite, rule, brass: rl.Color,
	selection, hover:                          rl.Color,
	match_other, match_current:                rl.Color,
	dim:                                       rl.Color, // outside the paragraph, in focus mode
	wrong:                                     rl.Color, // under a misspelled word
	added, removed:                            rl.Color, // behind a diff's lines
	box, box_done, box_fill:                   rl.Color, // a checkbox in the preview: its edge, and filled in
	tones:                                     [Tone]rl.Color,
}

DARK :: Palette {
	paper         = {0x17, 0x1A, 0x21, 0xFF},
	raised        = {0x1E, 0x22, 0x2B, 0xFF},
	ink           = {0xE4, 0xE7, 0xEC, 0xFF},
	graphite      = {0x6F, 0x77, 0x87, 0xFF},
	rule          = {0x27, 0x2C, 0x36, 0xFF},
	brass         = {0xD9, 0xA4, 0x41, 0xFF},
	selection     = {0xD9, 0xA4, 0x41, 0x38},
	hover         = {0xFF, 0xFF, 0xFF, 0x0D},
	match_other   = {0xD9, 0xA4, 0x41, 0x33},
	match_current = {0xD9, 0xA4, 0x41, 0x80},
	dim           = {0xE4, 0xE7, 0xEC, 0x47},
	wrong         = {0xFF, 0x00, 0x00, 0xFF},
	added         = {0x4F, 0xB0, 0x7B, 0x30},
	removed       = {0xE0, 0x5A, 0x5A, 0x30},
	box           = {0x34, 0x37, 0x3F, 0xFF},
	box_done      = {0x49, 0x4C, 0x55, 0xFF},
	box_fill      = {0x20, 0x23, 0x2B, 0xFF},
	tones         = #partial {
		.Muted = {0xA3, 0xA7, 0xB1, 0xFF},
		.Comment = {0x95, 0x99, 0xA2, 0xFF},
		.Punctuation = {0xA3, 0xA7, 0xB1, 0xFF},
		.Operator = {0xC7, 0xCA, 0xD1, 0xFF},
		.Variable = {0xC8, 0xCB, 0xD0, 0xFF},
		.Keyword = {0xC2, 0xA3, 0xE7, 0xFF},
		.String = {0x8B, 0xC4, 0x8C, 0xFF},
		.Number = {0xE2, 0xA4, 0x71, 0xFF},
		.Type = {0x5A, 0xC7, 0xC7, 0xFF},
		.Function = {0x88, 0xB6, 0xF2, 0xFF},
		.Property = {0xEC, 0x99, 0x9F, 0xFF},
		.Regex = {0x6C, 0xC8, 0xAA, 0xFF},
		.Attribute = {0xEA, 0x9D, 0x83, 0xFF},
	},
}

LIGHT :: Palette {
	paper         = {0xF5, 0xF6, 0xF8, 0xFF},
	raised        = {0xEC, 0xEE, 0xF2, 0xFF},
	ink           = {0x1B, 0x22, 0x30, 0xFF},
	graphite      = {0x8A, 0x92, 0xA0, 0xFF},
	rule          = {0xE1, 0xE4, 0xEA, 0xFF},
	brass         = {0xA8, 0x79, 0x16, 0xFF},
	selection     = {0xC8, 0x96, 0x1F, 0x33},
	hover         = {0x1B, 0x22, 0x30, 0x0D},
	match_other   = {0xC8, 0x96, 0x1F, 0x30},
	match_current = {0xC8, 0x96, 0x1F, 0x70},
	dim           = {0x1B, 0x22, 0x30, 0x4D},
	wrong         = {0xFF, 0x00, 0x00, 0xFF},
	added         = {0x2E, 0x8B, 0x57, 0x28},
	removed       = {0xC8, 0x3C, 0x3C, 0x22},
	box           = {0xC5, 0xCF, 0xE2, 0xFF},
	box_done      = {0xB2, 0xBC, 0xCE, 0xFF},
	box_fill      = {0xE6, 0xF0, 0xFF, 0xFF},
	tones         = #partial {
		.Muted = {0x64, 0x6D, 0x7D, 0xFF},
		.Comment = {0x65, 0x6C, 0x7A, 0xFF},
		.Punctuation = {0x64, 0x6D, 0x7D, 0xFF},
		.Operator = {0x3F, 0x47, 0x56, 0xFF},
		.Variable = {0x6B, 0x6C, 0x6F, 0xFF},
		.Keyword = {0x79, 0x55, 0xA0, 0xFF},
		.String = {0x35, 0x7A, 0x3A, 0xFF},
		.Number = {0x9A, 0x55, 0x05, 0xFF},
		.Type = {0x00, 0x78, 0x79, 0xFF},
		.Function = {0x34, 0x6A, 0xAC, 0xFF},
		.Property = {0xA2, 0x48, 0x52, 0xFF},
		.Regex = {0x00, 0x7C, 0x60, 0xFF},
		.Attribute = {0xA1, 0x4D, 0x2F, 0xFF},
	},
}

tone_color :: proc(p: Palette, tone: Tone) -> rl.Color {
	#partial switch tone {
	case .Ink:
		return p.ink
	case .Graphite:
		return p.graphite
	case .Brass:
		return p.brass
	case .Dim:
		return p.dim
	}
	return p.tones[tone]
}

// Window chrome, and the quietest text: word count, hints.
CHROME :: f32(13)
QUIET :: f32(11.5)

// The sizes a layout is set in: size and line height, by heading level (0 is body text).
Type :: struct {
	sizes, heights: [4]f32,
	code_size:      f32,
	face:           Face, // of plain words
	mono:           bool, // everything in monospace: Write mode
	tabular:        bool, // digits as wide as each other, in tables and list numbers
	print:          bool, // for paper: code in the face built in, not the desktop's
	code_pad:       f32, // the space inline code's plate takes on either side, in the preview
}

// The page, as the preview prints it.
page_type :: proc(zoom: f32) -> Type {
	s := 1.15 * zoom
	return {sizes = {14 * s, 24 * s, 18 * s, 15 * s}, heights = {22.4 * s, 32 * s, 26 * s, 22 * s}, code_size = 14 * s * 0.9}
}

// The page in Live mode: the same words, on lines as far apart as their size asks.
live_type :: proc(zoom: f32) -> Type {
	type := page_type(zoom)
	for size, level in type.sizes do type.heights[level] = size * 1.6
	return type
}

// The writing desk: one monospace size throughout.
source_type :: proc(zoom: f32) -> Type {
	return {sizes = 14.5 * zoom, heights = 25 * zoom, code_size = 14.5 * zoom, mono = true}
}

// Whether the desktop asks apps to be dark.
system_dark :: proc() -> bool {
	desc := os.Process_Desc {
		command = {
			"gdbus", "call", "--session", "--timeout", "1",
			"--dest", "org.freedesktop.portal.Desktop",
			"--object-path", "/org/freedesktop/portal/desktop",
			"--method", "org.freedesktop.portal.Settings.Read",
			"org.freedesktop.appearance", "color-scheme",
		},
	}
	state, stdout, _, err := os.process_exec(desc, context.temp_allocator)
	return err == nil && state.exit_code == 0 && strings.contains(string(stdout), "uint32 1")
}

now_seconds :: proc() -> f64 {
	@(static) start: time.Tick
	if start == {} do start = time.tick_now()
	return time.duration_seconds(time.tick_since(start))
}
