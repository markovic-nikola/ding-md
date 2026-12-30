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
}

tone_color :: proc(p: Palette, tone: Tone) -> rl.Color {
	switch tone {
	case .Ink:
		return p.ink
	case .Graphite:
		return p.graphite
	case .Brass:
		return p.brass
	case .Dim:
		return p.dim
	}
	return p.ink
}

// Window chrome, and the quietest text: word count, hints.
CHROME :: f32(13)
QUIET :: f32(11.5)

// The sizes a layout is set in: size and line height, by heading level (0 is body text).
Type :: struct {
	sizes, heights: [4]f32,
	code_size:      f32,
	mono:           bool, // everything in monospace: Write mode
}

// The page: Live mode and the preview.
page_type :: proc(zoom: f32) -> Type {
	s := 1.15 * zoom
	return {sizes = {14 * s, 24 * s, 18 * s, 15 * s}, heights = {22.4 * s, 32 * s, 26 * s, 22 * s}, code_size = 14 * s * 0.9}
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
