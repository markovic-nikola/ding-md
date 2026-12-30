package ding

// Pictures: the files a document's `![alt](source)` names, loaded in the background, and the ones
// on the clipboard. Only local files: web addresses stay as their alt text.

import "base:runtime"
import "core:c/libc"
import "core:dynlib"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:thread"
import rl "vendor:raylib"
import "vendor:raylib/rlgl"

// A picture fits the text's column and stays shorter than this, at 100% zoom; exports use it too.
PICTURE_MAX_H :: f32(420)
PICTURE_GAP :: f32(8)
// Pictures are kept at up to this many times the size they show at, for zoom and dense screens.
@(private = "file")
SHARPNESS :: 3

Picture :: struct {
	path:    string,
	size:    [2]f32, // its own, in points
	image:   rl.Image, // from the loading thread, until it is a texture
	texture: rl.Texture2D,
	state:   enum u8 {
		Loading,
		Ready,
		Failed,
	},
}

Pictures :: struct {
	files:    map[string]^Picture,
	ready:    int, // how many had loaded at the last look
	revision: int, // moves when what can be shown changes
	serial:   int, // the document they are for
	key:      [2]Id, // its text and place, as of the last look
}

// Loads the pictures the document names now. Cheap when nothing changed.
pictures_follow :: proc(app: ^App) {
	ps := &app.pictures
	context.allocator = runtime.heap_allocator()
	if ps.serial != app.serial {
		// Another document: nothing on the page shows the old one's pictures any more.
		ps.serial = app.serial
		ps.key = {}
		gone := make([dynamic]^Picture, context.temp_allocator)
		for _, p in ps.files do if sync.atomic_load(&p.state) != .Loading do append(&gone, p)
		for p in gone {
			delete_key(&ps.files, p.path)
			if p.texture.id != 0 do rl.UnloadTexture(p.texture)
			rl.UnloadImage(p.image)
			delete(p.path)
			free(p)
		}
		ps.ready = 0
	}
	if key := ([2]Id{id("version", app.doc.version), id(app.doc.path)}); key != ps.key {
		ps.key = key
		text := doc_text(&app.doc)
		for m in app.doc.marks {
			if m.kind != .Image do continue
			path := picture_path(app.doc.path, text[m.lo:m.hi])
			if path == "" || path in ps.files || !os.is_file(path) do continue
			p := new(Picture)
			p.path = strings.clone(path)
			ps.files[p.path] = p
			thread.create_and_start_with_data(p, load_picture, self_cleanup = true)
		}
	}
	ready := 0
	for _, p in ps.files do if sync.atomic_load(&p.state) != .Loading do ready += 1
	if ready < len(ps.files) do wake(ui.now + 0.03)
	if ready != ps.ready do ps.revision += 1
	ps.ready = ready
}

// The picture for an image's markup, once it has loaded, with the size it shows at in a column
// `width` wide.
picture_get :: proc(app: ^App, markup: string, width: f32) -> (p: ^Picture, size: [2]f32) {
	found, ok := app.pictures.files[picture_path(app.doc.path, markup)]
	if !ok || sync.atomic_load(&found.state) != .Ready do return
	fit := min(width / found.size.x, PICTURE_MAX_H * app.settings.zoom / found.size.y, 1)
	return found, found.size * fit
}

// The local file `![alt](source "title")` names, relative to the document's folder; "" for none.
picture_path :: proc(doc, markup: string) -> string {
	return local_file(doc, picture_source_of(markup))
}

picture_source_of :: proc(markup: string) -> string {
	open := strings.index(markup, "](")
	close := strings.last_index_byte(markup, ')')
	if open < 0 || close < open + 2 do return ""
	source := strings.trim_space(markup[open + 2:close])
	// `<…>` holds a source with spaces; otherwise it ends at the first space (a title follows).
	if strings.has_prefix(source, "<") {
		end := strings.index_byte(source, '>')
		return source[1:end] if end > 0 else ""
	}
	if space := strings.index_any(source, " \t\n"); space >= 0 do return source[:space]
	return source
}

// The file an image source names, for a document at `doc`; "" for web addresses and inline data.
local_file :: proc(doc, source: string) -> string {
	path := strings.trim_prefix(source, "file://")
	if path == "" || strings.contains(path, "://") || strings.has_prefix(path, "data:") do return ""
	if doc == "" || filepath.is_abs(path) do return path
	folder := filepath.dir(doc)
	return fmt.tprintf("%s/%s", folder if folder != "" else ".", path)
}

// ---- Loading -------------------------------------------------------------------------------

// The desktop's own picture library, which reads every format its viewers do.
@(private = "file")
Pixbuf_Library :: struct {
	get_file_info:              proc "c" (path: cstring, w, h: ^i32) -> rawptr,
	new_from_file_at_scale:     proc "c" (path: cstring, w, h: i32, keep_shape: b32, err: rawptr) -> rawptr,
	apply_embedded_orientation: proc "c" (pixbuf: rawptr) -> rawptr,
	get_width:                  proc "c" (pixbuf: rawptr) -> i32,
	get_height:                 proc "c" (pixbuf: rawptr) -> i32,
	get_rowstride:              proc "c" (pixbuf: rawptr) -> i32,
	get_n_channels:             proc "c" (pixbuf: rawptr) -> i32,
	get_pixels:                 proc "c" (pixbuf: rawptr) -> [^]u8,
	library:                    dynlib.Library,
}

@(private = "file")
pixbuf: Pixbuf_Library
@(private = "file")
pixbuf_once: sync.Once

@(private = "file")
load_picture :: proc(data: rawptr) {
	context.allocator = runtime.heap_allocator()
	defer free_all(context.temp_allocator)
	p := (^Picture)(data)
	p.image, p.size = picture_read(p.path)
	sync.atomic_store(&p.state, .Ready if p.image.data != nil && p.size.x > 0 && p.size.y > 0 else .Failed)
}

// A picture file's pixels, no larger than it can ever show, and its own size.
picture_read :: proc(path: string) -> (image: rl.Image, size: [2]f32) {
	sync.once_do(&pixbuf_once, proc() {
		dynlib.initialize_symbols(&pixbuf, "libgdk_pixbuf-2.0.so.0", "gdk_pixbuf_", "library")
	})
	name := strings.clone_to_cstring(path, context.temp_allocator)
	lib := &pixbuf
	if lib.get_pixels != nil && lib.new_from_file_at_scale != nil {
		w, h: i32
		if lib.get_file_info(name, &w, &h) == nil || w <= 0 || h <= 0 do return
		fit := min(WIDTH_POINTS[.Wide] * SHARPNESS / f32(w), PICTURE_MAX_H * SHARPNESS / f32(h))
		// Drawings stay sharp at any size; a photo gains nothing from being made larger.
		if !has_extension(path, {".svg"}) do fit = min(fit, 1)
		loaded := lib.new_from_file_at_scale(name, max(i32(f32(w) * fit), 1), max(i32(f32(h) * fit), 1), true, nil)
		if loaded == nil do return
		turned := lib.apply_embedded_orientation(loaded)
		if turned == nil do turned = loaded
		iw, ih := lib.get_width(turned), lib.get_height(turned)
		channels, stride := lib.get_n_channels(turned), lib.get_rowstride(turned)
		from := lib.get_pixels(turned)
		to := ([^]u8)(rl.MemAlloc(u32(iw * ih * channels)))
		for row in 0 ..< ih do runtime.mem_copy(to[row * iw * channels:], from[row * stride:], int(iw * channels))
		// The pixels are ours now; the library's own copy goes with its reference.
		if unref, found := dynlib.symbol_address(lib.library, "g_object_unref"); found {
			release := (proc "c" (object: rawptr))(unref)
			if turned != loaded do release(turned)
			release(loaded)
		}
		size = {f32(w), f32(h)}
		if (iw > ih) != (w > h) do size = size.yx // it was on its side
		return {to, iw, ih, 1, .UNCOMPRESSED_R8G8B8A8 if channels == 4 else .UNCOMPRESSED_R8G8B8}, size
	}
	image = rl.LoadImage(name)
	return image, {f32(image.width), f32(image.height)}
}

// Draws a picture with rounded corners.
picture_draw :: proc(p: ^Picture, r: Rect, radius := f32(6)) {
	if p.texture.id == 0 {
		p.texture = rl.LoadTextureFromImage(p.image)
		rl.GenTextureMipmaps(&p.texture)
		rl.SetTextureFilter(p.texture, .TRILINEAR)
		rl.SetTextureWrap(p.texture, .CLAMP)
		rl.UnloadImage(p.image)
		p.image = {}
	}
	q := px(r)
	edge := rounded_edge(q, radius * ui_scale)
	corner :: proc(q: Rect, at: [2]f32) {
		rlgl.TexCoord2f((at.x - q.x) / q.width, (at.y - q.y) / q.height)
		rlgl.Vertex2f(at.x, at.y)
	}
	rlgl.SetTexture(p.texture.id)
	rlgl.Begin(rlgl.QUADS)
	rlgl.Color4ub(255, 255, 255, 255)
	middle := [2]f32{q.x + q.width / 2, q.y + q.height / 2}
	for at, i in edge {
		next := edge[(i + 1) % len(edge)]
		corner(q, middle)
		corner(q, at)
		corner(q, next)
		corner(q, next)
	}
	rlgl.End()
	rlgl.SetTexture(0)
}

// ---- The clipboard -------------------------------------------------------------------------

// The picture on the clipboard as a PNG file's bytes, or nil.
clipboard_picture :: proc() -> []u8 {
	if on_wayland() {
		length: uint
		copied := dingClipboardPicture(&length)
		defer libc.free(copied)
		return slice.clone(copied[:length], context.temp_allocator) if copied != nil else nil
	}
	image := rl.GetClipboardImage()
	if image.data == nil do return nil
	defer rl.UnloadImage(image)
	size: i32
	data := rl.ExportImageToMemory(image, ".png", &size)
	if data == nil do return nil
	defer rl.MemFree(data)
	out := make([]u8, size, context.temp_allocator)
	copy(out, ([^]u8)(data)[:size])
	return out
}

// The picture files copied in a file manager, which puts their paths or addresses on the clipboard
// as text; nil when the text is anything else.
clipboard_files :: proc(pasted: string) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	for line in strings.split_lines(strings.trim_space(pasted), context.temp_allocator) {
		if !strings.has_prefix(line, "/") && !strings.has_prefix(line, "file://") do return nil
		path := path_from_argument(line, context.temp_allocator)
		if !is_image(path) || !os.is_file(path) do return nil
		append(&out, path)
	}
	return out[:]
}
