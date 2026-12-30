package ding

// How large the desktop wants things drawn. raylib only knows the monitor's own scale, which is 1
// on X11; the desktop's choice is the `Xft.dpi` resource, 96 for normal size. With fractional
// scaling, desktops such as Cinnamon ask for the next whole scale here and shrink the picture. On
// Wayland the desktop tells each window its scale, a fraction or not, once it shows.

import "core:strconv"
import "core:strings"
import "vendor:x11/xlib"

// The scale, once a window is open, and the whole desktop's size in pixels: raylib measures monitors before any scaling.
desktop :: proc() -> (scale: f32, size: [2]i32) {
	if on_wayland() {
		glfwGetWindowContentScale(glfwGetCurrentContext(), &scale, nil)
		return scale, max(i32) // a window too large is made smaller there
	}
	display := xlib.OpenDisplay(nil)
	if display == nil do return 1, max(i32)
	defer xlib.CloseDisplay(display)
	screen := xlib.DefaultScreen(display)
	scale = scale_from_resources(string(xlib.ResourceManagerString(display)))
	return scale, {xlib.DisplayWidth(display, screen), xlib.DisplayHeight(display, screen)}
}

scale_from_resources :: proc(resources: string) -> f32 {
	rest := resources
	for line in strings.split_lines_iterator(&rest) {
		if !strings.has_prefix(line, "Xft.dpi:") do continue
		dpi, ok := strconv.parse_f32(strings.trim_space(line[len("Xft.dpi:"):]))
		if ok do return clamp(dpi / 96, 1, 4)
	}
	return 1
}
