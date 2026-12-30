package ding

// Ding, a Markdown viewer and editor: the Rust app in the folder above, written again in Odin on
// raylib.
//
//	ding [--scale N] [FILE.md]
//	ding --snap OUT.png [--scene NAME] [--theme light|dark] [--scale N] [FILE.md]

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"
import rl "vendor:raylib"
import "vendor:raylib/rlgl"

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
	scale:                    f32,
}

main :: proc() {
	options, ok := read_arguments()
	if !ok do os.exit(2)
	rl.SetTraceLogLevel(.WARNING)
	app := new(App)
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
			fmt.println("Usage: ding [--scale N] [FILE.md]\n       ding --snap OUT.png [--scene NAME] [--theme light|dark] [--scale N] [FILE.md]")
			fmt.println("Scenes: sample write split read outline focus find unsaved file-menu view-menu")
			os.exit(0)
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
			o.file = args[i]
		}
	}
	return o, true
}

// `shown` is for a window to look at, which has to fit the desktop; a picture can be any size.
@(private = "file")
open_window :: proc(size: [2]i32, scale: f32, shown: bool) {
	rl.SetConfigFlags({.MSAA_4X_HINT, .WINDOW_RESIZABLE, .WINDOW_HIDDEN} + (rl.ConfigFlags{.VSYNC_HINT} if shown else {}))
	desktop_scale, limit := desktop()
	ui_scale = scale if scale > 0 else desktop_scale
	w, h := i32(f32(size.x) * ui_scale), i32(f32(size.y) * ui_scale)
	rl.InitWindow(w, h, APP_NAME)
	// raylib shrinks a window to the monitor's unscaled size, which can be too small.
	if shown do w, h = min(w, limit.x), min(h, limit.y)
	rl.SetWindowSize(w, h)
	rl.SetExitKey(.KEY_NULL)
}

@(private = "file")
run :: proc(app: ^App, o: Options) {
	settings := settings_load()
	last := strings.clone(settings.file, context.temp_allocator)
	app_init(app, settings)
	app.dark = system_dark()
	if o.file != "" do open_file(app, o.file)
	else if last != "" && os.exists(last) do open_file(app, last)

	open_window(settings.window, o.scale, true)
	set_min_size()
	rl.ClearWindowState({.WINDOW_HIDDEN})

	title := ""
	frames := 3 // to draw before resting; a click's effect can take a frame to show
	was_focused := true
	for !app.quit {
		active := ui_read_input()
		if rl.WindowShouldClose() {
			request(app, {kind = .Close})
			active = true
		}
		if rl.IsFileDropped() {
			dropped := rl.LoadDroppedFiles()
			if dropped.count > 0 do request(app, {.Open_File, strings.clone(string(dropped.paths[0]))})
			rl.UnloadDroppedFiles(dropped)
			active = true
		}
		focused := rl.IsWindowFocused()
		if focused && !was_focused && o.scale <= 0 do follow_scale(app.settings.window)
		active ||= rl.IsWindowResized() || focused != was_focused
		was_focused = focused
		active ||= app_tick(app, now_seconds())
		if active do frames = 3

		if frames > 0 {
			frames -= 1
			size := [2]f32{f32(rl.GetScreenWidth()), f32(rl.GetScreenHeight())} / ui_scale
			rl.BeginDrawing()
			frame(app, size.x, size.y)
			rl.EndDrawing()
			if !rl.IsWindowMaximized() do app.settings.window = {i32(size.x), i32(size.y)}
			if t := app_title(app); t != title {
				delete(title)
				title = strings.clone(t)
				rl.SetWindowTitle(strings.clone_to_cstring(title, context.temp_allocator))
			}
		} else {
			// Nothing to draw: rest, and look for input again shortly.
			time.sleep(8 * time.Millisecond)
			rl.PollInputEvents()
		}
		free_all(context.temp_allocator)
	}
	if app.doc.path == "" {
		delete(app.settings.file)
		app.settings.file = ""
	}
	settings_save(app.settings)
	rl.CloseWindow()
}

@(private = "file")
set_min_size :: proc() {
	rl.SetWindowMinSize(i32(480 * ui_scale), i32(320 * ui_scale))
}

// Takes up a scale chosen in the desktop's settings while Ding was open, keeping the window's size
// in points. A maximized window keeps its pixels instead: the desktop sizes that one.
@(private = "file")
follow_scale :: proc(size: [2]i32) {
	scale, limit := desktop()
	if scale == ui_scale do return
	ui_scale = scale
	set_min_size()
	if rl.IsWindowMaximized() do return
	rl.SetWindowSize(min(i32(f32(size.x) * scale), limit.x), min(i32(f32(size.y) * scale), limit.y))
}

// Draws one scene and writes it as a picture, without showing a window.
@(private = "file")
snap :: proc(app: ^App, o: Options) {
	app_init(app, DEFAULT_SETTINGS)
	app.settings.theme = .Dark if o.theme == "dark" else .Light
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
	case "find":
		find_open(app, true)
		app_type(app, "e")
	case "unsaved":
		doc_replace(&app.doc, len(app.doc.buf), len(app.doc.buf), "\nAn unsaved line.\n", {0, 0})
		app.pending = {kind = .Close}
	case "file-menu":
		app.popup, app.menu_at = .File, -1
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
		frame(app, f32(size.x), f32(size.y))
		rl.EndDrawing()
	}
	rl.BeginDrawing()
	frame(app, f32(size.x), f32(size.y))
	rlgl.DrawRenderBatchActive()
	image := rl.LoadImageFromScreen()
	rl.EndDrawing()
	written := rl.ExportImage(image, strings.clone_to_cstring(o.snap, context.temp_allocator))
	rl.CloseWindow()
	if !written do os.exit(1)
}
