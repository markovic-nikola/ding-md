package ding

// Find and replace: its matching, and what it does to the document. Matching ignores case unless
// asked not to, and can keep to whole words; each replacement is one undoable edit.

import "core:strings"
import "core:unicode"
import "core:unicode/utf8"

Find :: struct {
	open, replacing:    bool,
	query, replacement: Document,
	current:            int,
}

// Every place `query` occurs in `text`, without overlaps.
find_matches :: proc(text, query: string, match_case, whole_word: bool, allocator := context.temp_allocator) -> []Range {
	out := make([dynamic]Range, allocator)
	if query == "" do return nil
	word :: proc(r: rune) -> bool {return unicode.is_letter(r) || unicode.is_number(r) || r == '_'}
	i := 0
	for i < len(text) {
		n := match_at(text[i:], query, match_case)
		if n > 0 && whole_word {
			if (i > 0 && word(rune_before(text, i))) || (i + n < len(text) && word(rune_at(text, i + n))) do n = 0
		}
		if n > 0 do append(&out, Range{i, i + n})
		i = i + n if n > 0 else next_rune(text, i)
	}
	return out[:]
}

// The byte length of the match of `query` at the start of `s`, or 0.
@(private = "file")
match_at :: proc(s, query: string, match_case: bool) -> int {
	i := 0
	for q in query {
		if i >= len(s) do return 0
		r, n := utf8.decode_rune(s[i:])
		if r != q && (match_case || unicode.to_lower(r) != unicode.to_lower(q)) do return 0
		i += n
	}
	return i
}

app_matches :: proc(app: ^App) -> []Range {
	if !app.find.open do return nil
	return find_matches(doc_text(&app.doc), doc_text(&app.find.query), app.settings.match_case, app.settings.whole_word)
}

find_open :: proc(app: ^App, replacing: bool) {
	if app.settings.mode == .Read do set_mode(app, .Live)
	if !app.find.open {
		lo, hi := doc_sel(&app.doc)
		seed := doc_text(&app.doc)[lo:hi]
		if strings.contains(seed, "\n") do seed = ""
		doc_destroy(&app.find.query)
		app.find.query = doc_make(seed)
		app.find.open = true
	}
	app.find.replacing ||= replacing
	doc_select(&app.find.query, 0, len(app.find.query.buf))
	app.focus = .Find
	find_changed(app)
}

find_close :: proc(app: ^App) {
	app.find.open, app.find.replacing = false, false
	app.focus = .Editor
}

// After the query changes: the first match at or after the caret becomes current.
find_changed :: proc(app: ^App) {
	found := app_matches(app)
	at, _ := doc_sel(&app.doc)
	app.find.current = 0
	for m, i in found {
		if m.lo >= at {
			app.find.current = i
			break
		}
	}
	show_match(app, found)
}

// Moves to the next (1) or previous (-1) match, wrapping around.
find_step :: proc(app: ^App, dir: int) {
	found := app_matches(app)
	if len(found) == 0 do return
	app.find.current = (app.find.current + dir + len(found)) % len(found)
	show_match(app, found)
}

@(private = "file")
show_match :: proc(app: ^App, found: []Range) {
	if app.find.current >= len(found) do return
	m := found[app.find.current]
	doc_select(&app.doc, m.lo, m.hi)
	app.reveal = .Match
}

replace_current :: proc(app: ^App) {
	found := app_matches(app)
	if app.find.current >= len(found) do return
	m := found[app.find.current]
	with := doc_text(&app.find.replacement)
	end := m.lo + len(with)
	doc_replace(&app.doc, m.lo, m.hi, with, {end, end})
	find_changed(app)
}

// Every match in one edit, reaching only from the first to the last.
replace_all :: proc(app: ^App) {
	found := app_matches(app)
	if len(found) == 0 do return
	text, with := doc_text(&app.doc), doc_text(&app.find.replacement)
	b := strings.builder_make(context.temp_allocator)
	lo, hi := found[0].lo, found[len(found) - 1].hi
	at := lo
	for m in found {
		strings.write_string(&b, text[at:m.lo])
		strings.write_string(&b, with)
		at = m.hi
	}
	end := lo + strings.builder_len(b)
	doc_replace(&app.doc, lo, hi, strings.to_string(b), {end, end})
	find_changed(app)
}
