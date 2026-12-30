package ding

// Spell checking with the system's Hunspell and its dictionaries, found as the Rust version finds
// them. Both are looked for when first needed and loaded on a thread of their own; without them,
// nothing is marked.

import "base:runtime"
import "core:c"
import "core:dynlib"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:unicode"
import "core:unicode/utf8"

SUGGESTIONS_MAX :: 5

@(private = "file")
Hunspell :: struct {
	create:    proc "c" (aff, dic: cstring) -> rawptr,
	spell:     proc "c" (h: rawptr, word: cstring) -> c.int,
	suggest:   proc "c" (h: rawptr, list: ^[^]cstring, word: cstring) -> c.int,
	add:       proc "c" (h: rawptr, word: cstring) -> c.int,
	free_list: proc "c" (h: rawptr, list: ^[^]cstring, n: c.int),
	encoding:  proc "c" (h: rawptr) -> cstring,
	library:   dynlib.Library,
}

@(private = "file")
Dictionary :: struct {
	handle: rawptr,
	latin:  bool, // ISO 8859-1 inside, rather than UTF-8
}

@(private = "file")
spell: struct {
	hunspell:     Hunspell,
	dictionaries: [dynamic]Dictionary,
	started:      bool,
	ready:        bool, // set by the loading thread, once it's done
	known:        map[string]bool, // the words asked about so far, and whether they're right
	learned:      [dynamic]string,
	revision:     int, // moves when answers change
	asked:        string, // the word the suggestions are for
	suggestions:  [dynamic]string,
}

// Starts loading the dictionaries, the first time.
spell_start :: proc() {
	if spell.started do return
	spell.started = true
	thread.create_and_start(load, self_cleanup = true)
}

// Moves when text should be checked again.
spell_revision :: proc() -> int {
	if !sync.atomic_load(&spell.ready) do return -1
	return spell.revision
}

@(private = "file")
load :: proc() {
	context.allocator = runtime.heap_allocator()
	defer free_all(context.temp_allocator)
	h := &spell.hunspell
	for name in ([]string{"libhunspell-1.7.so.0", "libhunspell-1.7.so", "libhunspell.so"}) {
		if n, _ := dynlib.initialize_symbols(h, name, "Hunspell_", "library"); n > 0 && h.create != nil do break
	}
	if h.create == nil || h.spell == nil do return
	dirs := dictionary_dirs()
	for language in languages() {
		for dir in dirs {
			aff := fmt.tprintf("%s/%s.aff", dir, language)
			dic := fmt.tprintf("%s/%s.dic", dir, language)
			if !os.is_file(aff) || !os.is_file(dic) do continue
			d := Dictionary{handle = h.create(strings.clone_to_cstring(aff, context.temp_allocator), strings.clone_to_cstring(dic, context.temp_allocator))}
			if d.handle == nil do continue
			encoding := strings.to_upper(string(h.encoding(d.handle)), context.temp_allocator) if h.encoding != nil else ""
			d.latin = !strings.contains(encoding, "UTF")
			append(&spell.dictionaries, d)
			break
		}
	}
	sync.atomic_store(&spell.ready, true)
}

@(private = "file")
dictionary_dirs :: proc() -> []string {
	env :: proc(name: string) -> string {return os.get_env(name, context.temp_allocator)}
	out := make([dynamic]string, context.temp_allocator)
	if dic := env("DICPATH"); dic != "" do append(&out, ..strings.split(dic, ":", context.temp_allocator))
	if data := env("XDG_DATA_HOME"); data != "" do append(&out, fmt.tprintf("%s/hunspell", data))
	else do append(&out, fmt.tprintf("%s/.local/share/hunspell", env("HOME")))
	for dir in strings.split(env("XDG_DATA_DIRS"), ":", context.temp_allocator) {
		if dir != "" do append(&out, fmt.tprintf("%s/hunspell", strings.trim_right(dir, "/")))
	}
	append(&out, "/usr/local/share/hunspell", "/usr/share/hunspell", "/usr/share/myspell/dicts", "/usr/share/myspell")
	return out[:]
}

// The languages the desktop is set to, such as en_US, best first; American English for none.
@(private = "file")
languages :: proc() -> []string {
	out := make([dynamic]string, context.temp_allocator)
	for name in ([]string{"LANGUAGE", "LC_ALL", "LC_MESSAGES", "LANG"}) {
		value := os.get_env(name, context.temp_allocator)
		for part in strings.split(value, ":", context.temp_allocator) {
			language := part
			if cut := strings.index_any(language, ".@"); cut >= 0 do language = language[:cut]
			if language == "" || language == "C" || language == "POSIX" do continue
			seen := false
			for l in out do seen ||= l == language
			if !seen do append(&out, language)
		}
		if len(out) > 0 do break
	}
	if len(out) == 0 do append(&out, "en_US")
	return out[:]
}

// Whether a dictionary knows the word, or the user added it.
@(private = "file")
is_right :: proc(word: string) -> bool {
	if right, seen := spell.known[word]; seen do return right
	right := len(spell.dictionaries) == 0
	for l in spell.learned do right ||= l == word || strings.equal_fold(l, word) && l == strings.to_lower(l, context.temp_allocator)
	// A typographic apostrophe is the plain one to a dictionary.
	plain, _ := strings.replace_all(word, "’", "'", context.temp_allocator)
	for d in spell.dictionaries {
		if right do break
		encoded, fits := encode(d, plain)
		right = !fits || spell.hunspell.spell(d.handle, encoded) != 0
	}
	context.allocator = runtime.heap_allocator()
	if len(spell.known) > 50_000 {
		for k in spell.known do delete(k)
		clear(&spell.known)
	}
	spell.known[strings.clone(word)] = right
	return right
}

@(private = "file")
encode :: proc(d: Dictionary, word: string) -> (encoded: cstring, fits: bool) {
	if !d.latin do return strings.clone_to_cstring(word, context.temp_allocator), true
	out := make([dynamic]u8, context.temp_allocator)
	for r in word {
		if r > 0xFF do return
		append(&out, u8(r))
	}
	append(&out, 0)
	return cstring(raw_data(out)), true
}

@(private = "file")
decode :: proc(d: Dictionary, word: cstring) -> string {
	if !d.latin do return strings.clone(string(word))
	b := strings.builder_make()
	for byte in transmute([]u8)string(word) do strings.write_rune(&b, rune(byte))
	return strings.to_string(b)
}

// The misspelled words in `text`, outside the ranges in `skip`, which are in order of their start.
spell_check :: proc(text: string, skip: []Range, allocator := context.temp_allocator) -> []Range {
	out := make([dynamic]Range, allocator)
	if !sync.atomic_load(&spell.ready) do return nil
	at, s := 0, 0
	for at < len(text) {
		start := at
		for at < len(text) && !unicode.is_space(rune_at(text, at)) do at = next_rune(text, at)
		chunk := text[start:at]
		if at == start {
			at = next_rune(text, at)
			continue
		}
		if strings.contains_any(chunk, "/@`_\\=<>{}") || strings.contains(chunk, "::") do continue
		i := 0
		for i < len(chunk) {
			word := chunk[i:word_end(chunk, i)]
			if word == "" {
				i = next_rune(chunk, i)
				continue
			}
			r := Range{start + i, start + i + len(word)}
			i += len(word)
			for s < len(skip) && skip[s].hi <= r.lo do s += 1
			skipped := false
			for k in skip[s:] {
				if k.lo >= r.hi do break
				skipped ||= k.hi > r.lo
			}
			if !skipped && worth_checking(word) && !is_right(word) do append(&out, r)
		}
	}
	return out[:]
}

// Where the word starting at `at` ends: letters and digits, and an apostrophe or full stop between.
@(private = "file")
word_end :: proc(s: string, at: int) -> int {
	part :: proc(r: rune) -> bool {return unicode.is_letter(r) || unicode.is_number(r) || unicode.is_combining(r)}
	i := at
	for i < len(s) {
		r := rune_at(s, i)
		next := next_rune(s, i)
		if !part(r) {
			joins := (r == '\'' || r == '’' || r == '.') && i > at && next < len(s) && part(rune_at(s, next))
			if !joins do break
		}
		i = next
	}
	return i
}

// Two letters or more, with nothing else but apostrophes, and no capital after the first letter:
// that's an acronym or a name from code.
@(private = "file")
worth_checking :: proc(word: string) -> bool {
	letters := 0
	for r, i in word {
		if unicode.is_letter(r) do letters += 1
		else if r != '\'' && r != '’' do return false
		if i > 0 && unicode.is_upper(r) do return false
	}
	return letters >= 2
}

// What to write instead of `word`, best first. Kept until another word is asked about.
spell_suggest :: proc(word: string) -> []string {
	if !sync.atomic_load(&spell.ready) || word == "" do return nil
	if word == spell.asked do return spell.suggestions[:]
	context.allocator = runtime.heap_allocator()
	delete(spell.asked)
	spell.asked = strings.clone(word)
	for s in spell.suggestions do delete(s)
	clear(&spell.suggestions)
	h := &spell.hunspell
	if h.suggest == nil || h.free_list == nil do return nil
	for d in spell.dictionaries {
		encoded := encode(d, word) or_continue
		list: [^]cstring
		n := h.suggest(d.handle, &list, encoded)
		for i in 0 ..< int(n) {
			found := decode(d, list[i])
			seen := found == word || len(spell.suggestions) >= SUGGESTIONS_MAX || !utf8.valid_string(found)
			for s in spell.suggestions do seen ||= s == found
			if seen do delete(found)
			else do append(&spell.suggestions, found)
		}
		if n > 0 do h.free_list(d.handle, &list, n)
	}
	return spell.suggestions[:]
}

// Takes a word as right from now on.
spell_learn :: proc(word: string) {
	context.allocator = runtime.heap_allocator()
	append(&spell.learned, strings.clone(word))
	for k in spell.known do delete(k)
	clear(&spell.known)
	spell.revision += 1
}

// What isn't prose, for spell checking to skip: code, syntax, pictures and web addresses.
unspelled :: proc(text: string, marks: []Mark, allocator := context.temp_allocator) -> []Range {
	covered := make([]bool, len(text), context.temp_allocator)
	cover :: proc(covered: []bool) {for &c in covered do c = true}
	for m in marks {
		#partial switch m.kind {
		case .Code, .Code_Block, .Syntax, .Syntax_Line, .Image:
			cover(covered[m.lo:m.hi])
		}
	}
	at := 0
	for at < len(text) {
		start := at
		for at < len(text) && !unicode.is_space(rune_at(text, at)) do at = next_rune(text, at)
		if strings.contains(text[start:at], "://") || strings.has_prefix(text[start:at], "www.") do cover(covered[start:at])
		if at == start do at = next_rune(text, at)
	}
	out := make([dynamic]Range, allocator)
	for c, i in covered {
		if !c do continue
		if len(out) > 0 && out[len(out) - 1].hi == i do out[len(out) - 1].hi = i + 1
		else do append(&out, Range{i, i + 1})
	}
	return out[:]
}
