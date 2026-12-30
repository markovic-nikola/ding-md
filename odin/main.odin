package ding

// Ding, a Markdown viewer and editor: the Rust app in the folder above, written again in Odin on
// raylib.
//
//	ding [--scale N] [FILE.md]
//	ding FILE.md --export OUT.html|OUT.pdf
//	ding --snap OUT.png [--scene NAME] [--theme light|dark] [--scale N] [FILE.md]

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import rl "vendor:raylib"

rl_Key :: rl.KeyboardKey

SAMPLE :: #load("../assets/sample.md", string)

// The version is Cargo.toml's, so both apps report the same one.
app_version :: proc() -> string {
	manifest := #load("../Cargo.toml", string)
	for line in strings.split_lines_iterator(&manifest) {
		if strings.has_prefix(line, "version = \"") do return strings.trim(line[len("version = "):], "\"")
	}
	return "?"
}

Options :: struct {
	file, snap, scene, theme: string,
	export:                   Maybe(string),
	scale:                    f32,
}

main :: proc() {
	options, ok := read_arguments()
	if !ok do os.exit(2)
	rl.SetTraceLogLevel(.WARNING)
	app := new(App)
	if out, exporting := options.export.?; exporting && options.file != "" do os.exit(export_and_quit(options.file, out))
	if options.snap != "" do snap(app, options)
	else do run(app, options)
}

@(private = "file")
read_arguments :: proc() -> (o: Options, ok: bool) {
	args := os.args[1:]
	for i := 0; i < len(args); i += 1 {
		value :: proc(args: []string, i: ^int) -> string {
			i^ += 1
			return args[i^] if i^ < len(args) else ""
		}
		switch args[i] {
		case "--version":
			fmt.println(APP_NAME, app_version(), "(Odin)")
			os.exit(0)
		case "--help", "-h":
			fmt.println("Usage: ding [--scale N] [FILE.md]\n       ding FILE.md --export OUT.html|OUT.pdf\n       ding --snap OUT.png [--scene NAME] [--theme light|dark] [--scale N] [FILE.md]")
			fmt.println("Scenes: sample write split read outline focus focus-write zoom find find-options unsaved conflict file-menu view-menu")
			os.exit(0)
		case "--export":
			o.export = value(args, &i)
		case "--snap":
			o.snap = value(args, &i)
		case "--scene":
			o.scene = value(args, &i)
		case "--theme":
			o.theme = value(args, &i)
		case "--scale":
			o.scale, _ = strconv.parse_f32(value(args, &i))
		case:
			if strings.has_prefix(args[i], "-") {
				fmt.eprintln("Unknown option:", args[i])
				return
			}
			o.file = path_from_argument(args[i])
		}
	}
	return o, true
}

// A plain path, or a `file://` address as file managers pass through the desktop entry's `%U`.
path_from_argument :: proc(arg: string, allocator := context.allocator) -> string {
	if !strings.has_prefix(arg, "file://") do return strings.clone(arg, allocator)
	// Drop an optional host ("file://localhost/…"), then undo percent-encoding.
	path := arg[len("file://"):]
	if slash := strings.index_byte(path, '/'); slash >= 0 do path = path[slash:]
	out := make([dynamic]u8, 0, len(path), allocator)
	for i := 0; i < len(path); i += 1 {
		if path[i] == '%' && i + 2 < len(path) {
			if n, ok := strconv.parse_uint(path[i + 1:i + 3], 16); ok {
				append(&out, u8(n))
				i += 2
				continue
			}
		}
		append(&out, path[i])
	}
	return string(out[:])
}

// `shown` is for a window to look at, which has to fit the desktop; a picture can be any size.
@(private = "file")
open_window :: proc(size: [2]i32, scale: f32, shown: bool) {
	rl.SetConfigFlags({.WINDOW_RESIZABLE, .WINDOW_UNDECORATED, .WINDOW_HIDDEN} + (rl.ConfigFlags{.VSYNC_HINT} if shown else {}))
	window_prepare()
	rl.InitWindow(size.x, size.y, APP_NAME)
	desktop_scale, limit := desktop()
	ui_scale = scale if scale > 0 else desktop_scale
	w, h := i32(f32(size.x) * ui_scale), i32(f32(size.y) * ui_scale)
	// raylib shrinks a window to the monitor's unscaled size, which can be too small.
	if shown do w, h = min(w, limit.x), min(h, limit.y)
	rl.SetWindowSize(w, h)
	if on_wayland() {
		// A window out of sight would wait for the screen there without end, and nothing be saved.
		rl.ClearWindowState({.VSYNC_HINT})
		rl.SetTargetFPS(max(rl.GetMonitorRefreshRate(rl.GetCurrentMonitor()), 60))
	}
	rl.SetExitKey(.KEY_NULL)
}

// How often to ask the desktop whether it is dark.
@(private = "file")
LOOK_EVERY :: 3.0

@(private = "file")
run :: proc(app: ^App, o: Options) {
	config_dir_find()
	settings := settings_load()
	app_init(app, settings)
	app.dark = system_dark()
	open_first(app, o.file)

	compose_start()
	open_window(settings.window, o.scale, true)
	compose_attach()
	window_name_itself()
	set_min_size()
	rl.ClearWindowState({.WINDOW_HIDDEN})
	if settings.maximized do rl.MaximizeWindow()

	access_start()
	title := ""
	frames := 3 // to draw before resting; a click's effect can take a frame to show
	drawn_at: f64
	next_look := now_seconds() + LOOK_EVERY
	was_focused := true
	for !app.quit {
		ui.now = now_seconds()
		active := ui_read_input()
		if rl.WindowShouldClose() {
			compose_end(app)
			request(app, {kind = .Close})
			active = true
		}
		if rl.IsFileDropped() {
			dropped := rl.LoadDroppedFiles()
			paths := make([]string, dropped.count, context.temp_allocator)
			for &path, i in paths do path = strings.clone(string(dropped.paths[i]), context.temp_allocator)
			rl.UnloadDroppedFiles(dropped)
			compose_end(app)
			drop_files(app, paths)
			active = true
		}
		focused := rl.IsWindowFocused()
		if (focused && !was_focused || on_wayland()) && o.scale <= 0 do follow_scale(app.settings.window)
		active ||= rl.IsWindowResized() || focused != was_focused
		if !focused do compose_end(app)
		was_focused = focused
		if active do ui.last_input = ui.now
		active |= app_tick(app, ui.now)
		active |= access_serve(app)
		if focused && ui.now > next_look {
			next_look = ui.now + LOOK_EVERY
			if dark := system_dark(); dark != app.dark {
				app.dark = dark
				active = true
			}
		}
		if active do frames = 3
		if ui.wake_at > 0 && ui.now >= ui.wake_at do frames = max(frames, 1)

		if frames > 0 {
			frames -= 1
			// The first frame after a rest moves things by one frame's time, not by the whole rest.
			ui.dt = clamp(f32(ui.now - drawn_at), 1.0 / 240, 1.0 / 30) if ui.moving else 1.0 / 60
			drawn_at = ui.now
			size := [2]f32{f32(rl.GetScreenWidth()), f32(rl.GetScreenHeight())} / ui_scale
			rl.BeginDrawing()
			canvas_begin()
			frame(app, size.x, size.y)
			canvas_end()
			rl.EndDrawing()
			if ui.moving do frames = max(frames, 1)
			if !rl.IsWindowMaximized() do app.settings.window = {i32(size.x), i32(size.y)}
			if t := app_title(app); t != title {
				delete(title)
				title = strings.clone(t)
				rl.SetWindowTitle(strings.clone_to_cstring(title, context.temp_allocator))
			}
		} else {
			// Nothing to draw: rest, and look for input again shortly.
			access_rest(8)
			rl.PollInputEvents()
		}
		free_all(context.temp_allocator)
	}
	if app.doc.path == "" {
		delete(app.settings.file)
		app.settings.file = ""
	}
	app.settings.maximized = bool(rl.IsWindowMaximized())
	settings_save(app.settings)
	rl.CloseWindow()
}

@(private = "file")
set_min_size :: proc() {
	rl.SetWindowMinSize(i32(f32(MIN_WINDOW.x) * ui_scale), i32(f32(MIN_WINDOW.y) * ui_scale))
}

// Takes up a scale chosen in the desktop's settings while Ding was open, keeping the window's size
// in points. A maximized window keeps its pixels instead: the desktop sizes that one.
@(private = "file")
follow_scale :: proc(size: [2]i32) {
	scale, limit := desktop()
	if scale == ui_scale do return
	ui_scale = scale
	set_min_size()
	if rl.IsWindowMaximized() || on_wayland() do return // where the size in points stays by itself
	rl.SetWindowSize(min(i32(f32(size.x) * scale), limit.x), min(i32(f32(size.y) * scale), limit.y))
}

// Draws one scene and writes it as a picture, without showing a window.
@(private = "file")
snap :: proc(app: ^App, o: Options) {
	app_init(app, DEFAULT_SETTINGS)
	app.dark = o.theme == "dark"
	ui.still = true
	if o.file != "" do open_file(app, o.file)
	else do set_doc(app, doc_make(SAMPLE))
	app.focus = .Find // so no caret shows, as in the Rust app's pictures

	writing :: proc(app: ^App) {
		at := strings.index(doc_text(&app.doc), "A quiet") + 4
		doc_select(&app.doc, at, at)
		app.focus = .Editor
	}
	switch o.scene {
	case "", "sample":
	case "write":
		app.settings.mode = .Write
	case "split":
		app.settings.mode = .Split
	case "read":
		app.settings.mode = .Read
	case "outline":
		writing(app)
		app.settings.outline = true
	case "focus":
		writing(app)
		app.settings.focus = true
	case "focus-write":
		writing(app)
		app.settings.focus = true
		app.settings.mode = .Write
	case "zoom":
		app.settings.zoom, app.settings.width = 1.25, .Narrow
	case "find-options":
		app.settings.whole_word = true
		find_open(app, false)
		doc_insert(&app.find.query, "ding")
		find_changed(app)
	case "conflict":
		app.conflict = true
	case "find":
		find_open(app, true)
		app_type(app, "e")
	case "unsaved":
		doc_replace(&app.doc, len(app.doc.buf), len(app.doc.buf), "\nAn unsaved line.\n", {0, 0})
		app.pending = {kind = .Close}
	case "file-menu":
		app.popup, app.menu_at = .File, -1
		app.elsewhere = true // as on a desktop where another app opens Markdown
	case "view-menu":
		app.popup, app.menu_at = .View, -1
	case:
		fmt.eprintln("Unknown scene:", o.scene)
		os.exit(2)
	}

	size := DEFAULT_SETTINGS.window
	open_window(size, o.scale if o.scale > 0 else 1, false)
	ui.mouse = {-1, -1}
	for _ in 0 ..< 2 {
		rl.BeginDrawing()
		canvas_begin()
		frame(app, f32(size.x), f32(size.y))
		canvas_end()
		rl.EndDrawing()
	}
	rl.BeginDrawing()
	canvas_begin()
	frame(app, f32(size.x), f32(size.y))
	canvas_end()
	image := rl.LoadImageFromScreen()
	rl.EndDrawing()
	written := rl.ExportImage(image, strings.clone_to_cstring(o.snap, context.temp_allocator))
	rl.CloseWindow()
	if !written do os.exit(1)
}
