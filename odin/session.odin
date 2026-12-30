package ding

// What Ding remembers between launches, in ~/.config/md.ding.Ding.odin: apart from the Rust version's,
// so trying this one leaves those settings alone. Settings are in prefs.json; beside it is a copy of
// an untitled document's unsaved text, so a crash doesn't lose it.

import "core:encoding/json"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"

APP_NAME :: "Ding"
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

ZOOMS := [?]f32{0.8, 0.9, 1.0, 1.1, 1.25, 1.4, 1.6, 1.8, 2.0}

Settings :: struct {
	file:          string, // open when Ding last closed
	recent:        [dynamic]string, // newest first
	mode:          Mode,
	window:        [2]i32, // in points, while not maximized
	maximized:     bool,
	outline:       bool,
	focus:         bool,
	zoom:          f32,
	width:         Width,
	spellcheck:    bool,
	words:         [dynamic]string, // added to the dictionary
	match_case:    bool,
	whole_word:    bool,
}

DEFAULT_SETTINGS :: Settings {
	mode   = .Live,
	window = {1100, 720},
	zoom   = 1,
	width  = .Medium,
	spellcheck = true,
}

MIN_WINDOW :: [2]i32{520, 360}

// Where settings and the draft are kept; while empty, nothing is remembered, as in tests and
// pictures.
config_dir: string

config_dir_find :: proc() {
	if dir, err := os.user_config_dir(context.temp_allocator); err == nil {
		config_dir, _ = filepath.join({dir, APP_ID}, context.allocator)
	}
}

@(private = "file")
config_path :: proc(name: string) -> string {
	if config_dir == "" do return ""
	path, _ := filepath.join({config_dir, name}, context.temp_allocator)
	return path
}

settings_load :: proc() -> Settings {
	s := DEFAULT_SETTINGS
	data, err := os.read_entire_file(config_path("prefs.json"), context.temp_allocator)
	if err != nil do return s
	if json.unmarshal(data, &s) != nil do return DEFAULT_SETTINGS
	if !slice.contains(ZOOMS[:], s.zoom) do s.zoom = 1
	s.window = {max(s.window.x, MIN_WINDOW.x), max(s.window.y, MIN_WINDOW.y)}
	return s
}

// Best effort: a session that can't be kept shouldn't get in the way.
settings_save :: proc(s: Settings) {
	if config_dir == "" do return
	data, err := json.marshal(s, {pretty = true, use_enum_names = true}, context.temp_allocator)
	if err != nil do return
	os.make_directory_all(config_dir)
	_ = os.write_entire_file(config_path("prefs.json"), data)
}

// Unsaved untitled text left behind when Ding last stopped without asking.
draft_load :: proc() -> string {
	data, err := os.read_entire_file(config_path("draft.md"), context.temp_allocator)
	return string(data) if err == nil else ""
}

// Keeps `text` as the draft to recover, or with "" lets go of it.
draft_keep :: proc(text: string) {
	if config_dir == "" do return
	if text == "" {
		os.remove(config_path("draft.md"))
	} else {
		os.make_directory_all(config_dir)
		_ = os.write_entire_file(config_path("draft.md"), text)
	}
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

settings_add_word :: proc(s: ^Settings, word: string) {
	if slice.contains(s.words[:], word) do return
	append(&s.words, strings.clone(word))
	slice.sort(s.words[:])
}

// `path` with the home folder as ~.
home_relative :: proc(path: string) -> string {
	home := os.get_env("HOME", context.temp_allocator)
	if home != "" && strings.has_prefix(path, home) && (len(path) == len(home) || path[len(home)] == '/') {
		return strings.concatenate({"~", path[len(home):]}, context.temp_allocator)
	}
	return path
}
