package ding

// The window's own frame: the header is its title bar, so moving, resizing and the window's buttons
// are answered here, by asking the window manager. GLFW, which raylib opens windows with, is built
// by scripts/build.sh, with wayland.c for what it can't do on Wayland.

import "core:c"
import "core:fmt"
import "vendor:x11/xlib"
import rl "vendor:raylib"

// First in line, so the linker takes GLFW from here and not from raylib, which has its own.
@(priority_index = -1)
foreign import glfw_library "../build/glfw.o"

@(default_calling_convention = "c")
foreign glfw_library {
	dingAppId: cstring
	dingDrag :: proc(window: rawptr, edge: c.int) ---
	dingWindowMenu :: proc(window: rawptr) ---
	dingClipboardPicture :: proc(size: ^uint) -> [^]u8 ---
	dingSelection :: proc() -> cstring ---
	dingSetSelection :: proc(text: cstring) ---
	dingKeySymbol :: proc(scancode: c.int, level_3: ^b32) -> u32 ---
	glfwInitHint :: proc(hint, value: c.int) ---
	glfwGetPlatform :: proc() -> c.int ---
	glfwGetWindowContentScale :: proc(window: rawptr, x, y: ^f32) ---
	glfwSetKeyCallback :: proc(window: rawptr, callback: Key_Callback) -> Key_Callback ---
	glfwSetCharCallback :: proc(window: rawptr, callback: Char_Callback) -> Char_Callback ---
	glfwSetInputMode :: proc(window: rawptr, mode, value: c.int) ---
	glfwGetX11Display :: proc() -> ^xlib.Display ---
	glfwGetX11SelectionString :: proc() -> cstring ---
	glfwSetX11SelectionString :: proc(text: cstring) ---
	glfwGetCurrentContext :: proc() -> rawptr ---
	glfwGetMonitors :: proc(count: ^c.int) -> [^]rawptr ---
	glfwGetMonitorName :: proc(monitor: rawptr) -> cstring ---
	glfwGetMonitorWorkarea :: proc(monitor: rawptr, x, y, w, h: ^c.int) ---
	glfwGetX11Window :: proc(window: rawptr) -> xlib.Window ---
}

Key_Callback :: #type proc "c" (window: rawptr, key, scancode, action, mods: c.int)
Char_Callback :: #type proc "c" (window: rawptr, letter: rune)

// Whether the window is on Wayland, once it is open; otherwise it's on X11.
on_wayland :: proc "contextless" () -> bool {
	WAYLAND :: 0x60003
	return glfwGetPlatform() == WAYLAND
}

// Comes before the window opens.
window_prepare :: proc() {
	dingAppId = APP_ID
	WAYLAND_LIBDECOR, DISABLE_LIBDECOR :: 0x53001, 0x38002 // the header is the title bar
	glfwInitHint(WAYLAND_LIBDECOR, DISABLE_LIBDECOR)
}

@(private = "file")
Monitor :: struct {
	name:      string,
	low, size: [2]i32, // without the desktop's panels, in pixels
}

// raylib's own measures leave out the desktop's scaling of a monitor.
@(private = "file")
monitors :: proc() -> []Monitor {
	count: c.int
	handles := glfwGetMonitors(&count)
	out := make([]Monitor, count, context.temp_allocator)
	for &m, i in out {
		m.name = string(glfwGetMonitorName(handles[i]))
		glfwGetMonitorWorkarea(handles[i], &m.low.x, &m.low.y, &m.size.x, &m.size.y)
	}
	return out
}

// The name of the monitor the window's middle is on, or "" if that can't be told. Wayland doesn't
// let windows know, or choose.
window_monitor :: proc() -> string {
	if on_wayland() do return ""
	p := rl.GetWindowPosition()
	middle := [2]i32{i32(p.x) + rl.GetScreenWidth() / 2, i32(p.y) + rl.GetScreenHeight() / 2}
	for m in monitors() {
		at := middle - m.low
		if at.x >= 0 && at.y >= 0 && at.x < m.size.x && at.y < m.size.y do return m.name
	}
	return ""
}

// Puts the window, before it shows, in the middle of the monitor of that name, made smaller if it
// doesn't fit there. Without such a monitor it stays where raylib put it, on the main one.
window_place :: proc(monitor: string) {
	if on_wayland() do return
	for m in monitors() {
		if m.name != monitor do continue
		size := [2]i32{min(rl.GetScreenWidth(), m.size.x), min(rl.GetScreenHeight(), m.size.y)}
		low := m.low + (m.size - size) / 2
		rl.SetWindowSize(size.x, size.y)
		rl.SetWindowPosition(low.x, low.y)
		return
	}
}

// Room for the three buttons at the header's right end.
WINDOW_BUTTONS_W :: f32(3 * BUTTON_CELL + 2 * BUTTON_GAP + 7)
@(private = "file")
BUTTON_CELL :: 34
@(private = "file")
BUTTON_GAP :: 3
@(private = "file")
CIRCLE :: f32(24)

// Where on the window's edge a drag resizes, as _NET_WM_MOVERESIZE counts them.
@(private = "file")
Grip :: enum {
	Top_Left,
	Top,
	Top_Right,
	Right,
	Bottom_Right,
	Bottom,
	Bottom_Left,
	Left,
	Move,
}

draw_window_buttons :: proc(app: ^App, w: f32, p: Palette) {
	Button :: enum {
		Minimize,
		Maximize,
		Close,
	}
	ink := rl.WHITE if app.dark else rl.BLACK
	for b in Button {
		cx := w - 7 - (2 - f32(b)) * (BUTTON_CELL + BUTTON_GAP) - f32(BUTTON_CELL) / 2
		cy := HEADER_H / 2
		r := Rect{cx - CIRCLE / 2, cy - CIRCLE / 2, CIRCLE, CIRCLE}
		over := hovering(r)
		name := id("window-button", int(b))
		if over && ui.pressed do ui.active = name
		held := over && ui.down && ui.active == name
		fill_circle(cx, cy, CIRCLE / 2, tint(name, faded(ink, 0.3 if held else 0.15 if over else 0.1)))
		switch b {
		case .Minimize:
			fill_rect({cx - 5, cy, 10, 1}, ink)
		case .Maximize:
			if rl.IsWindowMaximized() {
				stroke_round({cx - 5, cy - 3, 8, 8}, 2, 1, ink)
				fill_rect({cx - 3, cy - 5, 8, 1}, ink)
				fill_rect({cx + 4, cy - 5, 1, 8}, ink)
			} else {
				stroke_round({cx - 5, cy - 5, 10, 10}, 2, 1, ink)
			}
		case .Close:
			stroke_line(cx - 5, cy - 5, cx + 5, cy + 5, 1, ink)
			stroke_line(cx - 5, cy + 5, cx + 5, cy - 5, 1, ink)
		}
		access_add(.Button, name, fmt.tprint(b), r, clicks = true)
		if !(over && ui.released && ui.active == name) && !access_pressed(name) do continue
		switch b {
		case .Minimize:
			rl.MinimizeWindow()
		case .Maximize:
			toggle_maximized()
		case .Close:
			later(app, .Close)
		}
	}
}

@(private = "file")
toggle_maximized :: proc() {
	if rl.IsWindowMaximized() do rl.RestoreWindow()
	else do rl.MaximizeWindow()
}

// Answers the mouse on the window's edges, and on the header where no button is. Returns true on an
// edge, where nothing underneath should answer.
window_frame :: proc(w, h: f32) -> (on_edge: bool) {
	grip, ok := edge_at(w, h)
	if ok && !ui.blocked && !rl.IsWindowMaximized() {
		cursors := #partial [Grip]rl.MouseCursor {
			.Top_Left     = .RESIZE_NWSE,
			.Bottom_Right = .RESIZE_NWSE,
			.Top_Right    = .RESIZE_NESW,
			.Bottom_Left  = .RESIZE_NESW,
			.Top          = .RESIZE_NS,
			.Bottom       = .RESIZE_NS,
			.Left         = .RESIZE_EW,
			.Right        = .RESIZE_EW,
		}
		ui.pointer = cursors[grip]
		if ui.pressed do hand_over(grip)
		return true
	}
	header := id("window-header")
	bar := Rect{0, 0, w, HEADER_H}
	if hovering(bar) {
		if ui.right_pressed do window_menu()
		if ui.pressed && ui.active == 0 {
			if ui.clicks == 2 do toggle_maximized()
			else do ui.active = header
		}
	}
	moved := abs(ui.mouse.x - ui.last_click_at.x) > 3 || abs(ui.mouse.y - ui.last_click_at.y) > 3
	if ui.active == header && ui.down && moved do hand_over(.Move)
	return false
}

@(private = "file")
edge_at :: proc(w, h: f32) -> (g: Grip, ok: bool) {
	EDGE :: 5
	CORNER :: 16
	m := ui.mouse
	if m.x < 0 || m.y < 0 || m.x >= w || m.y >= h do return
	near_x := m.x < EDGE || m.x >= w - EDGE
	near_y := m.y < EDGE || m.y >= h - EDGE
	if !near_x && !near_y do return
	left, right := m.x < CORNER, m.x >= w - CORNER
	top, bottom := m.y < CORNER, m.y >= h - CORNER
	switch {
	case top && left:
		return .Top_Left, true
	case top && right:
		return .Top_Right, true
	case bottom && left:
		return .Bottom_Left, true
	case bottom && right:
		return .Bottom_Right, true
	case near_y:
		return .Top if top else .Bottom, true
	}
	return .Left if left else .Right, true
}

// Names the window after the desktop entry, which gives it its icon and its place in the taskbar.
window_name_itself :: proc() {
	if on_wayland() do return // named as it opened
	display := glfwGetX11Display()
	if display == nil do return
	hint := xlib.XClassHint{APP_ID, APP_ID}
	xlib.SetClassHint(display, glfwGetX11Window(glfwGetCurrentContext()), &hint)
}

// Lets the window manager carry on with the drag. It takes the mouse, so the button coming up is
// told to our own window first; otherwise it would seem held for good.
@(private = "file")
hand_over :: proc(grip: Grip) {
	ui.active = 0
	if on_wayland() {
		// xdg-shell's edges: top 1, bottom 2, left 4 and right 8, together at the corners.
		EDGES := [Grip]c.int{.Top_Left = 5, .Top = 1, .Top_Right = 9, .Right = 8, .Bottom_Right = 10, .Bottom = 2, .Bottom_Left = 6, .Left = 4, .Move = 0}
		dingDrag(glfwGetCurrentContext(), EDGES[grip])
		return
	}
	display := glfwGetX11Display()
	if display == nil do return
	window := glfwGetX11Window(glfwGetCurrentContext())
	x, y := pointer_on_desktop(display)
	up: xlib.XEvent
	up.xbutton = {type = .ButtonRelease, display = display, window = window, button = .Button1, same_screen = true}
	xlib.SendEvent(display, window, false, {}, &up)
	xlib.UngrabPointer(display, 0)
	ask_manager(display, window, "_NET_WM_MOVERESIZE", {x, y, int(grip), 1, 1})
}

@(private = "file")
window_menu :: proc() {
	if on_wayland() {
		dingWindowMenu(glfwGetCurrentContext())
		return
	}
	display := glfwGetX11Display()
	if display == nil do return
	x, y := pointer_on_desktop(display)
	xlib.UngrabPointer(display, 0)
	ask_manager(display, glfwGetX11Window(glfwGetCurrentContext()), "_GTK_SHOW_WINDOW_MENU", {0, x, y, 0, 0})
}

@(private = "file")
pointer_on_desktop :: proc(display: ^xlib.Display) -> (x, y: int) {
	root, child: xlib.Window
	rx, ry, wx, wy: i32
	mask: xlib.InputMask
	xlib.QueryPointer(display, xlib.DefaultRootWindow(display), &root, &child, &rx, &ry, &wx, &wy, &mask)
	return int(rx), int(ry)
}

@(private = "file")
ask_manager :: proc(display: ^xlib.Display, window: xlib.Window, message: cstring, data: [5]int) {
	e: xlib.XEvent
	e.xclient = {type = .ClientMessage, display = display, window = window, format = 32}
	e.xclient.message_type = xlib.InternAtom(display, message, false)
	e.xclient.data.l = data
	xlib.SendEvent(display, xlib.DefaultRootWindow(display), false, {.SubstructureNotify, .SubstructureRedirect}, &e)
	xlib.Flush(display)
}
