package ding

// What Ding remembers between launches, in ~/.config/md.ding.Ding.odin/prefs.json: apart from the
// Rust version's, so trying this one leaves those settings alone.

import "core:encoding/json"
import "core:os"
import "core:path/filepath"
import "core:strings"

APP_NAME :: "Ding"
CONFIG_DIR :: "md.ding.Ding.odin"
RECENT_MAX :: 10

Mode :: enum {
	Write,
	Live,
	Split,
	Read,
}

Width :: enum {
	Narrow,
	Medium,
	Wide,
}

// The text column, in points at 100% zoom.
WIDTH_POINTS := [Width]f32 {
	.Narrow = 520,
	.Medium = 640,
	.Wide   = 820,
}

Theme :: enum {
	System,
	Light,
	Dark,
}

ZOOMS := [?]f32{0.8, 0.9, 1.0, 1.1, 1.25, 1.4, 1.6, 1.8, 2.0}

Settings :: struct {
	file:          string, // open when Ding last closed
	recent:        [dynamic]string, // newest first
	mode:          Mode,
	window:        [2]i32, // in points
	outline:       bool,
	focus:         bool,
	zoom:          f32,
	width:         Width,
	theme:         Theme,
	match_case:    bool,
	whole_word:    bool,
}

DEFAULT_SETTINGS :: Settings {
	mode   = .Live,
	window = {1100, 720},
	zoom   = 1,
	width  = .Medium,
}

@(private = "file")
settings_path :: proc() -> (path: string, ok: bool) {
	dir, err := os.user_config_dir(context.temp_allocator)
	if err != nil do return
	joined, _ := filepath.join({dir, CONFIG_DIR, "prefs.json"}, context.temp_allocator)
	return joined, true
}

settings_load :: proc() -> Settings {
	s := DEFAULT_SETTINGS
	path := settings_path() or_else ""
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil do return s
	if json.unmarshal(data, &s) != nil do return DEFAULT_SETTINGS
	s.zoom = clamp(s.zoom, ZOOMS[0], ZOOMS[len(ZOOMS) - 1])
	s.window = {max(s.window.x, 480), max(s.window.y, 320)}
	return s
}

// Best effort: a session that can't be kept shouldn't get in the way.
settings_save :: proc(s: Settings) {
	path, ok := settings_path()
	if !ok do return
	data, err := json.marshal(s, {pretty = true, use_enum_names = true}, context.temp_allocator)
	if err != nil do return
	os.make_directory_all(filepath.dir(path))
	_ = os.write_entire_file(path, data)
}

settings_add_recent :: proc(s: ^Settings, path: string) {
	fresh := strings.clone(path)
	for r, i in s.recent {
		if r != path do continue
		delete(r)
		ordered_remove(&s.recent, i)
		break
	}
	inject_at(&s.recent, 0, fresh)
	for len(s.recent) > RECENT_MAX do delete(pop(&s.recent))
	delete(s.file)
	s.file = strings.clone(fresh)
}

// `path` with the home folder as ~.
home_relative :: proc(path: string) -> string {
	home := os.get_env("HOME", context.temp_allocator)
	if home != "" && strings.has_prefix(path, home) && (len(path) == len(home) || path[len(home)] == '/') {
		return strings.concatenate({"~", path[len(home):]}, context.temp_allocator)
	}
	return path
}
