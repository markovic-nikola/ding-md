package ding

// The open document: its file, its text, the selection, undo, and what the view derives from the
// text (syntax marks, word count). The find bar's fields are documents too, so every text box
// edits the same way.

import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:time"
import "core:unicode"
import "core:unicode/utf8"

Stamp :: struct {
	modified: time.Time,
	size:     i64,
}

Edit_Kind :: enum {
	Other,
	Typing, // joins the typing before it, so undo takes back a word rather than a letter
}

Edit :: struct {
	at:                int,
	removed, inserted: string,
	before, after:     [2]int, // the selection (anchor, focus) on each side of the edit
	kind:              Edit_Kind,
}

Document :: struct {
	path:          string, // "" while untitled
	buf:           [dynamic]u8,
	anchor, focus: int,
	goal_x:        Maybe(f32), // the column Up and Down keep to
	marks:         []Mark,
	words:         int,
	version:       int, // moves with every change to the text
	saved:         string, // the text as last loaded or saved
	dirty:         bool,
	disk:          Maybe(Stamp), // the file as last loaded or saved
	undo, redo:    [dynamic]Edit,
}

doc_make :: proc(text := "", path := "") -> (d: Document) {
	append(&d.buf, text)
	d.path = strings.clone(path)
	d.saved = strings.clone(text)
	doc_derive(&d)
	return
}

doc_destroy :: proc(d: ^Document) {
	clear_edits(&d.undo)
	clear_edits(&d.redo)
	delete(d.undo)
	delete(d.redo)
	delete(d.buf)
	delete(d.path)
	delete(d.saved)
	delete(d.marks)
	d^ = {}
}

doc_text :: proc(d: ^Document) -> string {
	return string(d.buf[:])
}

doc_name :: proc(d: ^Document) -> string {
	return "Untitled" if d.path == "" else filepath.base(d.path)
}

// The file's name without its extension.
doc_stem :: proc(d: ^Document) -> string {
	return file_stem(doc_name(d))
}

file_stem :: proc(path: string) -> string {
	name := filepath.base(path)
	return strings.trim_suffix(name, filepath.ext(name))
}

// The selection in order.
doc_sel :: proc(d: ^Document) -> (lo, hi: int) {
	return min(d.anchor, d.focus), max(d.anchor, d.focus)
}

doc_select :: proc(d: ^Document, anchor, focus: int) {
	d.anchor, d.focus = clamp(anchor, 0, len(d.buf)), clamp(focus, 0, len(d.buf))
	d.goal_x = nil
}

@(private = "file")
doc_derive :: proc(d: ^Document) {
	text := doc_text(d)
	delete(d.marks)
	d.marks = scan(text)
	d.words = 0
	counted := false // whether the word being read has a letter or number yet
	for r in text {
		if unicode.is_space(r) {
			counted = false
		} else if !counted && (unicode.is_letter(r) || unicode.is_number(r)) {
			counted = true
			d.words += 1
		}
	}
	d.dirty = text != d.saved
	d.version += 1
}

// ---- Editing -------------------------------------------------------------------------------

// Replaces [lo, hi) with `text` as one undoable edit, then selects `sel` (anchor, focus).
doc_replace :: proc(d: ^Document, lo, hi: int, text: string, sel: [2]int, kind := Edit_Kind.Other) {
	if lo == hi && text == "" {
		doc_select(d, sel[0], sel[1])
		return
	}
	clear_edits(&d.redo)
	e := Edit {
		at       = lo,
		removed  = strings.clone(string(d.buf[lo:hi])),
		inserted = strings.clone(text), // `text` may point into the buffer
		before   = {d.anchor, d.focus},
		after    = sel,
		kind     = kind,
	}
	splice(&d.buf, lo, hi, e.inserted)
	if last := len(d.undo) - 1; last >= 0 && joins(d.undo[last], e) {
		prev := &d.undo[last]
		joined := strings.concatenate({prev.inserted, e.inserted})
		delete(prev.inserted)
		delete(e.inserted)
		delete(e.removed)
		prev.inserted = joined
		prev.after = sel
	} else {
		append(&d.undo, e)
	}
	doc_derive(d)
	doc_select(d, sel[0], sel[1])
}

// Typing carries on the last edit until a new word starts or the caret has moved.
@(private = "file")
joins :: proc(prev, e: Edit) -> bool {
	if prev.kind != .Typing || e.kind != .Typing || e.removed != "" do return false
	if e.at != prev.at + len(prev.inserted) || e.before != prev.after do return false
	starts_word := !is_blank(e.inserted) && is_blank(prev.inserted[len(prev.inserted) - 1:])
	return !starts_word && e.inserted != "\n"
}

@(private = "file")
is_blank :: proc(s: string) -> bool {
	return strings.trim_space(s) == ""
}

doc_undo :: proc(d: ^Document) -> bool {
	e, ok := pop_safe(&d.undo)
	if !ok do return false
	splice(&d.buf, e.at, e.at + len(e.inserted), e.removed)
	append(&d.redo, e)
	doc_derive(d)
	doc_select(d, e.before[0], e.before[1])
	return true
}

doc_redo :: proc(d: ^Document) -> bool {
	e, ok := pop_safe(&d.redo)
	if !ok do return false
	splice(&d.buf, e.at, e.at + len(e.removed), e.inserted)
	e.kind = .Other
	append(&d.undo, e)
	doc_derive(d)
	doc_select(d, e.after[0], e.after[1])
	return true
}

// Undo reaches no further back than this.
doc_forget_edits :: proc(d: ^Document) {
	clear_edits(&d.undo)
	clear_edits(&d.redo)
}

@(private = "file")
clear_edits :: proc(edits: ^[dynamic]Edit) {
	for e in edits {
		delete(e.removed)
		delete(e.inserted)
	}
	clear(edits)
}

@(private = "file")
splice :: proc(buf: ^[dynamic]u8, lo, hi: int, text: string) {
	old_len, grown := len(buf), len(text) - (hi - lo)
	if grown > 0 do resize(buf, old_len + grown)
	copy(buf[hi + grown:], buf[hi:old_len])
	if grown < 0 do resize(buf, old_len + grown)
	copy(buf[lo:], text)
}

// Changes the text in passing: undo knows nothing of it, so it must be put back before any edit.
doc_overlay :: proc(d: ^Document, lo, hi: int, text: string) {
	splice(&d.buf, lo, hi, strings.clone(text, context.temp_allocator))
	doc_derive(d)
}

// Types `text` over the selection.
doc_insert :: proc(d: ^Document, text: string, kind := Edit_Kind.Other) {
	lo, hi := doc_sel(d)
	end := lo + len(text)
	doc_replace(d, lo, hi, text, {end, end}, kind)
}

doc_delete :: proc(d: ^Document, lo, hi: int) {
	if lo < hi do doc_replace(d, lo, hi, "", {lo, lo})
}

// How many bytes `a` and `b` share at the start and, after that, at the end; on rune boundaries.
common_ends :: proc(a, b: string) -> (prefix, suffix: int) {
	n := min(len(a), len(b))
	for prefix < n && a[prefix] == b[prefix] do prefix += 1
	for prefix > 0 && (splits_rune(a, prefix) || splits_rune(b, prefix)) do prefix -= 1
	for suffix < n - prefix && a[len(a) - 1 - suffix] == b[len(b) - 1 - suffix] do suffix += 1
	for suffix > 0 && (splits_rune(a, len(a) - suffix) || splits_rune(b, len(b) - suffix)) do suffix -= 1
	return
}

@(private = "file")
splits_rune :: proc(s: string, at: int) -> bool {
	return at < len(s) && !utf8.rune_start(s[at])
}

// ---- Moving --------------------------------------------------------------------------------

prev_rune :: proc(text: string, at: int) -> int {
	if at <= 0 do return 0
	_, n := utf8.decode_last_rune(text[:at])
	return at - n
}

next_rune :: proc(text: string, at: int) -> int {
	if at >= len(text) do return len(text)
	_, n := utf8.decode_rune(text[at:])
	return at + n
}

// One step back over a character as the reader sees it: accents and joined emoji go whole.
prev_char :: proc(text: string, at: int) -> int {
	to := prev_rune(text, at)
	if to == 0 || text[to] < utf8.RUNE_SELF do return to
	start := line_start(text, at)
	graphemes := utf8.decode_grapheme_iterator_make(text[start:at])
	for _, grapheme in utf8.decode_grapheme_iterate(&graphemes) do to = start + grapheme.byte_index
	return to
}

next_char :: proc(text: string, at: int) -> int {
	to := next_rune(text, at)
	if to >= len(text) || text[to] < utf8.RUNE_SELF do return to
	graphemes := utf8.decode_grapheme_iterator_make(text[at:line_end(text, to)])
	first, _, _ := utf8.decode_grapheme_iterate(&graphemes)
	return max(at + len(first), to)
}

// Where Backspace deletes back to: an accent goes before its letter, but joined emoji go whole.
prev_deleted :: proc(text: string, at: int) -> int {
	to := prev_char(text, at)
	for r in text[to:at] do if is_emoji(r) || r == 0xFE0F || r == 0x20E3 do return to
	return prev_rune(text, at)
}

is_word_rune :: proc(r: rune) -> bool {
	return unicode.is_letter(r) || unicode.is_number(r) || r == '_' || r == '\''
}

prev_word :: proc(text: string, at: int) -> int {
	i := at
	for i > 0 && !is_word_rune(rune_before(text, i)) do i = prev_rune(text, i)
	for i > 0 && is_word_rune(rune_before(text, i)) do i = prev_rune(text, i)
	return i
}

next_word :: proc(text: string, at: int) -> int {
	i := at
	for i < len(text) && !is_word_rune(rune_at(text, i)) do i = next_rune(text, i)
	for i < len(text) && is_word_rune(rune_at(text, i)) do i = next_rune(text, i)
	return i
}

// The word around `at`, or the single character there.
word_at :: proc(text: string, at: int) -> Range {
	r := Range{at, at}
	for r.lo > 0 && is_word_rune(rune_before(text, r.lo)) do r.lo = prev_rune(text, r.lo)
	for r.hi < len(text) && is_word_rune(rune_at(text, r.hi)) do r.hi = next_rune(text, r.hi)
	if r.lo == r.hi && at < len(text) && text[at] != '\n' do r.hi = next_rune(text, at)
	return r
}

rune_at :: proc(text: string, at: int) -> rune {
	r, _ := utf8.decode_rune(text[at:])
	return r
}

rune_before :: proc(text: string, at: int) -> rune {
	r, _ := utf8.decode_last_rune(text[:at])
	return r
}

// ---- Files ---------------------------------------------------------------------------------

file_stamp :: proc(path: string) -> Maybe(Stamp) {
	info, err := os.stat(path, context.temp_allocator)
	if err != nil do return nil
	return Stamp{info.modification_time, info.size}
}

// The file's text, or why it can't be shown.
read_text :: proc(path: string, allocator := context.temp_allocator) -> (text: string, problem: string) {
	data, err := os.read_entire_file(path, allocator)
	if err != nil do return "", os.error_string(err)
	if !utf8.valid_string(string(data)) do return "", "it isn't UTF-8 text"
	return string(data), ""
}

doc_load :: proc(path: string) -> (d: Document, problem: string) {
	// The stamp comes first: a write between the two then shows as a change, not a loss.
	stamp := file_stamp(path)
	text: string
	text, problem = read_text(path)
	if problem != "" do return
	d = doc_make(text, path)
	d.disk = stamp
	return
}

doc_save :: proc(d: ^Document, path: string) -> (problem: string) {
	if err := os.write_entire_file(path, d.buf[:]); err != nil do return os.error_string(err)
	fresh := strings.clone(path) // `path` may be the document's own
	delete(d.path)
	d.path = fresh
	delete(d.saved)
	d.saved = strings.clone(doc_text(d))
	d.dirty = false
	d.disk = file_stamp(d.path)
	return
}

// Whether another program has written the file since it was loaded or saved here. A deleted file
// doesn't count: saving brings it back.
doc_changed_on_disk :: proc(d: ^Document) -> bool {
	known, had := d.disk.?
	if d.path == "" || !had do return false
	now, there := file_stamp(d.path).?
	return there && now != known
}

// Takes the file's text from disk as one undoable edit, keeping the caret by its words.
doc_reload :: proc(d: ^Document) -> (problem: string) {
	stamp := file_stamp(d.path)
	fresh: string
	fresh, problem = read_text(d.path)
	if problem != "" do return
	old := doc_text(d)
	prefix, suffix := common_ends(old, fresh)
	lo, hi := prefix, len(old) - suffix
	inserted := fresh[prefix:len(fresh) - suffix]
	// Inside the change, the caret stays as far along as the new text reaches.
	follow :: proc(at, lo, hi: int, inserted: string) -> int {
		if at <= lo do return at
		if at >= hi do return at - hi + lo + len(inserted)
		in_change := min(at - lo, len(inserted))
		for in_change > 0 && splits_rune(inserted, in_change) do in_change -= 1
		return lo + in_change
	}
	sel := [2]int{follow(d.anchor, lo, hi, inserted), follow(d.focus, lo, hi, inserted)}
	doc_replace(d, lo, hi, inserted, sel)
	delete(d.saved)
	d.saved = strings.clone(doc_text(d))
	d.dirty = false
	d.disk = stamp
	return
}
