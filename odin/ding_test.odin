package ding

// The Rust version's cases for the parts ported from it, and the behaviour that is this one's own:
// undo, layout, the preview and saving.

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"

T :: ^testing.T

marked :: proc(text: string, kind: Mark_Kind) -> string {
	parts := make([dynamic]string, context.temp_allocator)
	for m in scan(text, context.temp_allocator) {
		if m.kind == kind do append(&parts, text[m.lo:m.hi])
	}
	return strings.join(parts[:], "|", context.temp_allocator)
}

// A document from text where `^` marks the caret, or `[` and `]` a selection.
doc_at :: proc(marked: string, open := "[", close := "]") -> Document {
	text := marked
	a, b := strings.index(text, "^"), -1
	if a >= 0 {
		text, _ = strings.remove(text, "^", 1, context.temp_allocator)
		b = a
	} else {
		a = strings.index(text, open)
		text, _ = strings.remove(text, open, 1, context.temp_allocator)
		b = strings.index(text, close)
		text, _ = strings.remove(text, close, 1, context.temp_allocator)
	}
	d := doc_make(text)
	doc_select(&d, a, b)
	return d
}

show :: proc(d: ^Document) -> string {
	lo, hi := doc_sel(d)
	t := doc_text(d)
	if lo == hi do return fmt.tprintf("%s^%s", t[:lo], t[lo:])
	return fmt.tprintf("%s[%s]%s", t[:lo], t[lo:hi], t[hi:])
}

@(test)
marks_match_the_rust_scanner :: proc(t: T) {
	text := "a **b** and `c*d` [e](f)"
	testing.expect_value(t, marked(text, .Syntax), "**|**|`|`|[|](f)")
	testing.expect_value(t, marked(text, .Strong), "b")
	testing.expect_value(t, marked(text, .Code), "c*d")
	testing.expect_value(t, marked(text, .Link), "e")
	testing.expect_value(t, marked("5 * 3 and [x] and snake_case_name", .Syntax), "")
	testing.expect_value(t, marked("*a* _b_ ~~c~~ ***d***", .Emphasis), "a|b|d")
	testing.expect_value(t, marked("**see [here](u)**", .Link), "here")
	testing.expect_value(t, marked("> - [x] done", .Task_Done), "[x] ")
	testing.expect_value(t, marked("12. twelve", .Keep), "12. ")
	testing.expect_value(t, marked("| A | B |\n| - | - |\n| 1 | 2 |\n", .Table_Head), "| A | B |")
	testing.expect_value(t, marked("| just | a row |\n", .Table_Head), "")
	testing.expect_value(t, marked("```rust\nlet **x** = 1;\n```\n", .Code_Block), "```rust\nlet **x** = 1;\n```")
	testing.expect_value(t, marked("```rust\nlet **x** = 1;\n```\n", .Strong), "")
	testing.expect_value(t, marked("# Größe *ü* — [é](ü) ~~ß~~ `ö`\n", .Strike), "ß")
	testing.expect_value(t, marked("#", .Heading), "")
	// Where this scanner goes further than the Rust one: brackets inside a link's text pair up.
	testing.expect_value(t, marked("[![CI](i.svg)](u)", .Link), "![CI](i.svg)|CI")
	testing.expect_value(t, marked("[x] and [a](b)", .Link), "a")
	testing.expect_value(t, marked("[a [b] c](u)", .Link), "a [b] c")
	testing.expect_value(t, marked("[a](", .Link), "")
}

@(test)
formatting_wraps_and_unwraps :: proc(t: T) {
	Case :: struct {
		format:        Format,
		before, after: string,
	}
	cases := [?]Case {
		{.Bold, "a wo^rd b", "a **wo^rd** b"},
		{.Bold, "a **wo^rd** b", "a wo^rd b"},
		{.Bold, "a [word ]b", "a **[word]** b"},
		{.Italic, "a ^ b", "a *^* b"},
		{.Code, "[x]", "`[x]`"},
		{.Heading_2, "one^", "## one^"},
		{.Heading_2, "# one^", "## one^"},
		{.Heading_2, "## one^", "one^"},
		{.Bullets, "[a\n\nb]", "[- a\n\n- b]"},
		{.Numbers, "[- a\n- b]", "[1. a\n2. b]"},
		{.Tasks, "- a^", "- [ ] a^"},
		{.Quote, "a^", "> a^"},
		{.Quote, "> a^", "a^"},
		{.Code_Block, "a^", "```\na^\n```"},
		{.Code_Block, "```\na^\n```", "a^"},
	}
	for c in cases {
		d := doc_at(c.before)
		defer doc_destroy(&d)
		doc_apply(&d, format_change(&d, c.format))
		testing.expectf(t, show(&d) == c.after, "%v on %q: got %q, not %q", c.format, c.before, show(&d), c.after)
		doc_undo(&d)
		plain := doc_at(c.before)
		defer doc_destroy(&plain)
		testing.expectf(t, doc_text(&d) == doc_text(&plain), "one undo takes %v back", c.format)
	}
}

@(test)
linking_selects_the_address :: proc(t: T) {
	d := doc_at("see <here> now", "<", ">")
	defer doc_destroy(&d)
	doc_apply(&d, format_change(&d, .Link))
	lo, hi := doc_sel(&d)
	testing.expect_value(t, doc_text(&d), "see [here](https://) now")
	testing.expect_value(t, doc_text(&d)[lo:hi], "https://")

	p := doc_at("see <here> now", "<", ">")
	defer doc_destroy(&p)
	c, ok := paste_link_change(&p, " https://x.io\n")
	testing.expect(t, ok)
	doc_apply(&p, c)
	testing.expect_value(t, show(&p), "see [here](https://x.io)^ now")
}

@(test)
return_and_tab_carry_lists :: proc(t: T) {
	Case :: struct {
		before, after: string,
	}
	returns := [?]Case {
		{"- one^", "- one\n- ^"},
		{"9. nine^", "9. nine\n10. ^"},
		{"- [x] done^", "- [x] done\n- [ ] ^"},
		{"> quoted^", "> quoted\n> ^"},
		{"- one\n- ^", "- one\n^"},
		{"- one\n  - ^", "- one\n- ^"},
	}
	for c in returns {
		d := doc_at(c.before)
		defer doc_destroy(&d)
		change, ok := return_change(&d)
		testing.expectf(t, ok, "Return carries %q on", c.before)
		doc_apply(&d, change)
		testing.expectf(t, show(&d) == c.after, "Return on %q: got %q", c.before, show(&d))
	}
	plain := doc_at("words^")
	defer doc_destroy(&plain)
	_, carried := return_change(&plain)
	testing.expect(t, !carried)

	tabs := [?]Case{{"1. one^", "   1. one^"}, {"1. a\n   1. x\n2. b^", "1. a\n   1. x\n   2. b^"}, {"- a\n- b^\n\nAfter", "- a\n  - b^\n\nAfter"}, {"1. a\n2. b^\n3. c", "1. a\n   1. b^\n2. c"}, {"- a\n- b^", "- a\n  - b^"}}
	for c in tabs {
		d := doc_at(c.before)
		defer doc_destroy(&d)
		change, ok := tab_change(&d, false)
		testing.expect(t, ok)
		doc_apply(&d, change)
		testing.expectf(t, show(&d) == c.after, "Tab on %q: got %q", c.before, show(&d))
		change, ok = tab_change(&d, true)
		testing.expect(t, ok)
		doc_apply(&d, change)
		testing.expectf(t, show(&d) == c.before, "Shift+Tab goes back to %q: got %q", c.before, show(&d))
	}
}

@(test)
tab_moves_through_a_table :: proc(t: T) {
	Case :: struct {
		back:          bool,
		before, after: string,
	}
	cases := [?]Case {
		{false, "| Name | Keys |\n|-|:-:|\n| Op^en | Ctrl+O |", "| Name | Keys   |\n| ---- | :----: |\n| Open | [Ctrl+O] |"},
		{false, "| A | B |\n| - | - |\n| 1 | 2^ |", "| A   | B   |\n| --- | --- |\n| 1   | 2   |\n| ^    |     |"},
		{true, "| A | B |\n| - | - |\n| ^1 | 2 |", "| A   | [B]   |\n| --- | --- |\n| 1   | 2   |"},
		{true, "| ^A |\n|-|", "| [A]   |\n| --- |"},
		{false, "x\n\n| é^ | b |\n\ny", "x\n\n| é   | [b]   |\n\ny"},
	}
	for c in cases {
		d := doc_at(c.before)
		defer doc_destroy(&d)
		change, ok := tab_change(&d, c.back)
		testing.expect(t, ok)
		doc_apply(&d, change)
		testing.expectf(t, show(&d) == c.after, "Tab in %q: got %q", c.before, show(&d))
	}
	for text in ([?]string{"plain^", "|^-|"}) {
		d := doc_at(text)
		defer doc_destroy(&d)
		_, ok := tab_change(&d, false)
		testing.expectf(t, !ok, "%q leaves Tab alone", text)
	}
	context.allocator = context.temp_allocator
	testing.expect_value(t, strings.join(table_cells("| a \\| b | c |"), "/"), "a \\| b/c")
}

@(test)
pictures_go_on_their_own_line :: proc(t: T) {
	d := doc_at("before[ ]after")
	defer doc_destroy(&d)
	doc_apply(&d, insert_block(&d, "![](a.png)"))
	testing.expect_value(t, show(&d), "before\n![](a.png)^\nafter")
	testing.expect_value(t, image_markup("cat", "my cat.png"), "![cat](<my cat.png>)")
	testing.expect_value(t, link_path("/notes", "/notes/images/a.png"), "images/a.png")
	testing.expect_value(t, link_path("/notes", "/notes-2/b.png"), "/notes-2/b.png")
	testing.expect_value(t, link_path("", "/x/c.png"), "/x/c.png")
	testing.expect(t, is_image("a.PNG") && is_image("/x/b.svg") && !is_image("png") && !is_image("a.md"))
}

@(test)
undo_takes_back_words :: proc(t: T) {
	d := doc_make()
	defer doc_destroy(&d)
	for c in ([?]string{"o", "n", "e", " ", "t", "w", "o"}) do doc_insert(&d, c, .Typing)
	doc_undo(&d)
	testing.expect_value(t, show(&d), "one ^")
	doc_undo(&d)
	testing.expect_value(t, show(&d), "^")
	testing.expect(t, !d.dirty, "back to the saved text")
	doc_redo(&d)
	doc_redo(&d)
	testing.expect_value(t, show(&d), "one two^")
	testing.expect(t, !doc_redo(&d))
	doc_select(&d, 0, 3)
	doc_insert(&d, "1")
	doc_undo(&d)
	testing.expect_value(t, show(&d), "[one] two")
}

@(test)
common_ends_stay_on_runes :: proc(t: T) {
	check :: proc(t: T, a, b: string, prefix, suffix: int) {
		p, s := common_ends(a, b)
		testing.expect_value(t, [2]int{p, s}, [2]int{prefix, suffix})
	}
	check(t, "dïng bell", "dïng ball", 7, 2)
	check(t, "same", "same", 4, 0)
	check(t, "ab", "b", 0, 1)
	check(t, "é", "è", 0, 0)
}

@(test)
paragraphs_reach_the_blank_lines :: proc(t: T) {
	text := "one\n\ntwo\nthree\n\nfour"
	for c in ([?]struct {
			at:   int,
			want: string,
		}{{0, "one"}, {7, "two\nthree"}, {13, "two\nthree"}, {4, ""}, {len(text), "four"}}) {
		r := paragraph(text, c.at)
		testing.expect_value(t, text[r.lo:r.hi], c.want)
	}
	testing.expect_value(t, paragraph("", 0), Range{0, 0})
}

@(test)
finding :: proc(t: T) {
	at :: proc(text, query: string, match_case := false, whole_word := false) -> string {
		return fmt.tprint(find_matches(text, query, match_case, whole_word))
	}
	testing.expect_value(t, at("aaaa", "aa"), fmt.tprint([]Range{{0, 2}, {2, 4}}))
	testing.expect_value(t, len(find_matches("Ding, ding — DÏNG and dïng", "dïng", false, false)), 2)
	testing.expect_value(t, len(find_matches("Ding is adding dings", "Ding", true, false)), 1)
	testing.expect_value(t, len(find_matches("Ding is adding dings to ding_bat, ding.", "ding", false, true)), 2)
}

// ---- Layout --------------------------------------------------------------------------------

@(private = "file")
shown :: proc(text: string, editing: Maybe(Range) = nil) -> string {
	fonts_init()
	styles := page_styles(text, scan(text, context.temp_allocator), editing)
	l := layout_make(text, styles, page_type(1), 0, context.temp_allocator)
	b := strings.builder_make(context.temp_allocator)
	for line, i in l.lines {
		if i > 0 do strings.write_byte(&b, '/')
		for g in line_glyphs(&l, line) {
			if .Symbol in g.style.flags do strings.write_byte(&b, '@')
			else do strings.write_rune(&b, rune_at(text, g.at))
		}
	}
	return strings.to_string(b)
}

@(test)
live_mode_hides_syntax_away_from_the_caret :: proc(t: T) {
	text := "# Title\n\nSome **bold** text"
	testing.expect_value(t, shown(text), "Title//Some bold text")
	testing.expect_value(t, shown(text, Range{9, len(text)}), "Title//Some **bold** text")
	testing.expect_value(t, shown("a\n```\ncode\n```\nb"), "a/code/b")
	testing.expect_value(t, shown("a\n```\ncode\n```\nb", Range{6, 10}), "a/```/code/```/b")
	testing.expect_value(t, shown("- one\n- [x] two\n> three"), "@one/@two/@three")
	testing.expect_value(t, shown("[![CI](i.svg)](https://x.io) after"), "CI after")
}

@(test)
lines_wrap_and_places_round_trip :: proc(t: T) {
	fonts_init()
	text := "The quick brown fox jumps over the lazy dog.\nÜber — zwei\n\nAnUnbreakableWordThatIsMuchTooLongForTheColumn"
	l := layout_make(text, make([]Style, len(text), context.temp_allocator), page_type(1), 120, context.temp_allocator)
	testing.expect(t, len(l.lines) > 7)
	testing.expect(t, l.width <= 120, "nothing sticks out")
	testing.expect_value(t, l.lines[0].start, 0)
	for line, i in l.lines[1:] {
		above := l.lines[i]
		testing.expect_value(t, line.start, above.end if above.soft else above.end + 1)
	}
	// Every place in the text is where a click on it lands.
	for r, at in text {
		if r == '\n' do continue
		line := l.lines[layout_line(&l, at)]
		testing.expect_value(t, layout_byte(&l, line_x(&l, line, at) + 0.1, line.y + 1), at)
	}
}

@(test)
addresses_and_flags_wrap_whole :: proc(t: T) {
	fonts_init()
	text := "get https://x.io/some/path with --no-tag -- --theme well-known"
	styles := make([]Style, len(text), context.temp_allocator)
	inside_words := 0
	for width in 90 ..< 400 {
		l := layout_make(text, styles, page_type(1), f32(width), context.temp_allocator)
		for line in l.lines do if line.soft {
			before := text[:line.end]
			for bad in ([]string{":", ":/", "//", " -", "--"}) do testing.expectf(t, !strings.has_suffix(before, bad), "width %d breaks after %q", width, before)
			if strings.has_suffix(before, "some/") || strings.has_suffix(before, "well-") do inside_words += 1
		}
	}
	testing.expect(t, inside_words > 0)
}

@(test)
the_preview_sets_every_block :: proc(t: T) {
	fonts_init()
	context.allocator = context.temp_allocator
	page := page_make(SAMPLE, 600, 1)
	testing.expect_value(t, len(page.headings), 3)
	bullets, done, rules, plates, quotes := 0, 0, 0, 0, 0
	for s in page.shapes {
		#partial switch s.kind {
		case .Bullet:
			bullets += 1
		case .Task_Done:
			done += 1
		case .Rule:
			rules += 1
		case .Plate:
			plates += 1
		case .Quote:
			quotes += 1
		}
	}
	testing.expect_value(t, [5]int{bullets, done, rules, plates, quotes}, [5]int{3, 1, 5, 1, 1})
	// A badge goes where the link around it does, not to its picture.
	badge := page_make("[![CI](https://x.io/i.svg)](https://x.io/ci)", 300, 1)
	testing.expect_value(t, link_at(&badge.texts[0], len("[![")), "https://x.io/ci")
	// Awkward input is still a page.
	for text in ([?]string{"", "\n\n", "-", "- ", ">", "> ", "|", "|\n|-|", "```", "- a\n\n      deep\n- b", "> - > 1. x\n>\n> y", "[a](", "\\", "#", "****", "1. \n   - \n"}) {
		_ = page_make(text, 300, 1)
		_ = shown(text)
	}
}

@(test)
the_scale_is_the_desktops :: proc(t: T) {
	testing.expect_value(t, scale_from_resources("Xft.antialias:\t1\nXft.dpi:\t192\nXft.rgba:\trgb\n"), 2)
	testing.expect_value(t, scale_from_resources("Xft.dpi:\t144"), 1.5)
	testing.expect_value(t, scale_from_resources("Xft.dpi:\t72"), 1)
	testing.expect_value(t, scale_from_resources(""), 1)
}

// ---- The app -------------------------------------------------------------------------------

@(private = "file")
temp_file :: proc(name, text: string) -> string {
	dir, _ := os.temp_directory(context.temp_allocator)
	path, _ := filepath.join({dir, fmt.tprintf("ding-odin-%d-%s", os.get_pid(), name)}, context.temp_allocator)
	_ = os.write_entire_file(path, text)
	return path
}

file_text :: proc(path: string) -> string {
	data, _ := os.read_entire_file(path, context.temp_allocator)
	return string(data)
}

press :: proc(app: ^App, key: rl_Key, letter: u8 = 0, ctrl := false, shift := false) {
	app_key(app, {key = key, letter = letter, ctrl = ctrl, shift = shift})
}

@(test)
a_named_file_saves_itself :: proc(t: T) {
	context.allocator = context.temp_allocator
	path := temp_file("autosave.md", "one\n")
	defer os.remove(path)
	app: App
	app_init(&app, DEFAULT_SETTINGS)
	open_file(&app, path)
	app_type(&app, "x")
	app_tick(&app, 10)
	testing.expect(t, app.doc.dirty, "not at once")
	app_tick(&app, 11.1)
	testing.expect(t, !app.doc.dirty)
	testing.expect_value(t, file_text(path), "xone\n")
}

@(test)
other_programs_changes_are_never_overwritten :: proc(t: T) {
	context.allocator = context.temp_allocator
	path := temp_file("conflict.md", "one\ntwo\n")
	defer os.remove(path)
	app: App
	app_init(&app, DEFAULT_SETTINGS)
	open_file(&app, path)

	// Nothing unsaved here: the new version comes in quietly, and undo brings the old one back.
	temp_file("conflict.md", "one\ntwo\nthree\n")
	app_tick(&app, 100)
	testing.expect_value(t, doc_text(&app.doc), "one\ntwo\nthree\n")
	testing.expect(t, !app.conflict && !app.doc.dirty)

	// Both changed: Ding asks, and the file stays as the other program left it.
	app_type(&app, "mine ")
	temp_file("conflict.md", "theirs, and longer\n")
	app_tick(&app, 200)
	app_tick(&app, 300)
	testing.expect(t, app.conflict)
	testing.expect_value(t, file_text(path), "theirs, and longer\n")
	take_theirs(&app)
	testing.expect_value(t, doc_text(&app.doc), "theirs, and longer\n")
	press(&app, .Z, 'z', ctrl = true)
	testing.expect_value(t, doc_text(&app.doc), "mine one\ntwo\nthree\n")
	keep_mine(&app)
	testing.expect_value(t, file_text(path), "mine one\ntwo\nthree\n")
	testing.expect(t, !app.conflict)
}

@(test)
closing_asks_about_an_untitled_document :: proc(t: T) {
	context.allocator = context.temp_allocator
	app: App
	app_init(&app, DEFAULT_SETTINGS)
	app_type(&app, "words")
	press(&app, .Q, 'q', ctrl = true)
	testing.expect(t, !app.quit)
	testing.expect_value(t, app.pending.kind, Then_Kind.Close)
	cancel_pending(&app)
	testing.expect_value(t, app.pending.kind, Then_Kind.None)
	press(&app, .Q, 'q', ctrl = true)
	discard_and_continue(&app)
	testing.expect(t, app.quit)
}

@(test)
keys_move_and_edit :: proc(t: T) {
	context.allocator = context.temp_allocator
	app: App
	app_init(&app, DEFAULT_SETTINGS)
	app_type(&app, "- one")
	press(&app, .ENTER)
	app_type(&app, "two")
	testing.expect_value(t, show(&app.doc), "- one\n- two^")
	press(&app, .UP)
	press(&app, .HOME, shift = true)
	testing.expect_value(t, app.doc.focus, 0)
	press(&app, .END, ctrl = true)
	press(&app, .BACKSPACE, ctrl = true)
	testing.expect_value(t, show(&app.doc), "- one\n- ^")
	press(&app, .B, 'b', ctrl = true)
	app_type(&app, "x")
	testing.expect_value(t, show(&app.doc), "- one\n- **x^**")
	press(&app, .FOUR, '4', ctrl = true)
	app_type(&app, "ignored in Read")
	testing.expect_value(t, doc_text(&app.doc), "- one\n- **x**")

	press(&app, .H, 'h', ctrl = true)
	app_type(&app, "one")
	ui.order = make([dynamic]Id) // as a frame leaves it
	defer ui.order = {}
	append(&ui.order, FIND_FIELD, id("find-bar"), REPLACE_FIELD)
	press(&app, .TAB)
	testing.expect_value(t, app.focus, Focus.Control)
	press(&app, .TAB)
	app_type(&app, "1")
	replace_all(&app)
	testing.expect_value(t, doc_text(&app.doc), "- 1\n- **x**")
}

// ---- Shaping -------------------------------------------------------------------------------

@(private = "file")
plain_layout :: proc(text: string, width: f32 = 0) -> Layout {
	fonts_init()
	return layout_make(text, make([]Style, len(text), context.temp_allocator), page_type(1), width, context.temp_allocator)
}

@(test)
words_from_right_to_left :: proc(t: T) {
	HEBREW :: "שלום abc 12 עולם"
	if !needs_shaping(HEBREW) do return // no HarfBuzz here
	l := plain_layout(HEBREW, 400)
	line := l.lines[0]
	testing.expect(t, line.rtl && line.mixed)
	// It starts at the right edge, and its Latin words still read from the left.
	testing.expect(t, abs(line_x(&l, line, 0) - 400) < 0.01)
	a, c := strings.index(HEBREW, "abc"), strings.index(HEBREW, "c 12")
	testing.expect(t, line_x(&l, line, a) < line_x(&l, line, c))
	testing.expect(t, line_x(&l, line, a) > line_x(&l, line, len(HEBREW)))
	// Selecting from one direction into the other lights two pieces.
	testing.expect_value(t, len(line_spans(&l, line, strings.index(HEBREW, "ם"), a + 2)), 2)

	// A line that starts in English stays on the left.
	l = plain_layout("abc שלום", 400)
	testing.expect(t, !l.lines[0].rtl && l.lines[0].mixed && l.lines[0].count > 0)
	testing.expect_value(t, line_x(&l, l.lines[0], 0), 0)
}

@(test)
clicks_find_their_place_in_any_script :: proc(t: T) {
	text := "Mixed עברית and العربية لا words, नमस्ते, é g̈, 👨‍👩‍👧 🇷🇸 end\nשלום (hello) 42, then more\nplain"
	for width in ([]f32{0, 90, 150, 600}) {
		l := plain_layout(text, width)
		for line in l.lines {
			for g in line_glyphs(&l, line) {
				if g.part || g.w <= 0 do continue
				inside: f32 = g.x + g.w * (0.9 if g.level % 2 == 1 else 0.1)
				testing.expect_value(t, layout_byte(&l, inside, line.y + 1), g.at)
			}
		}
		// Every byte is shown once, in order.
		reached := 0
		for g in l.glyphs {
			if g.part do continue
			testing.expect(t, g.at == reached || g.at == reached + 1 && text[reached] == '\n', "a gap in the text")
			reached = g.to
		}
		testing.expect_value(t, reached, len(text))
	}
}

@(test)
arrows_cross_mixed_lines :: proc(t: T) {
	TEXT :: "ab עברית cd\nשלום abc עולם\nend"
	if !needs_shaping(TEXT) do return
	l := plain_layout(TEXT, 300)
	for right in ([]bool{true, false}) {
		// From one end of each line to the other, always the same way.
		for line in l.lines[:2] {
			at := line.start if line.rtl != right else line.end
			x := line_x(&l, line, at)
			steps := 0
			for {
				next := layout_step(&l, at, right)
				if next < line.start || next > line.end || next == at do break
				next_x := line_x(&l, line, next)
				testing.expect(t, (next_x > x) == right)
				at, x = next, next_x
				steps += 1
			}
			testing.expect(t, steps >= 9)
		}
	}
}

@(test)
characters_go_whole :: proc(t: T) {
	FAMILY, FLAG, ACCENT :: "👨‍👩‍👧", "🇷🇸", "g\u0308"
	TEXT :: "a" + FAMILY + FLAG + ACCENT + "z"
	stops := []int{0, 1, 1 + len(FAMILY), 1 + len(FAMILY + FLAG), 1 + len(FAMILY + FLAG + ACCENT), len(TEXT)}
	for stop, i in stops[1:] {
		testing.expect_value(t, next_char(TEXT, stops[i]), stop)
		testing.expect_value(t, prev_char(TEXT, stop), stops[i])
	}
	// Backspace takes emoji whole, but only the accent off a letter.
	testing.expect_value(t, prev_deleted(TEXT, stops[2]), stops[1])
	testing.expect_value(t, prev_deleted(TEXT, stops[3]), stops[2])
	testing.expect_value(t, prev_deleted(TEXT, stops[4]), stops[4] - len("\u0308"))
}

@(test)
right_to_left_blocks_are_mirrored :: proc(t: T) {
	if !needs_shaping("שלום") do return
	context.allocator = context.temp_allocator
	fonts_init()
	page := page_make("- שלום\n\n> שלום\n\n- hello\n", 500, 1)
	testing.expect(t, page.shapes[0].kind == .Bullet && page.shapes[0].rect.x > 400)
	testing.expect(t, page.shapes[1].kind == .Quote && page.shapes[1].rect.x > 400)
	testing.expect(t, page.shapes[2].kind == .Bullet && page.shapes[2].rect.x < 100)
	testing.expect_value(t, page_copy(&page, page_all(&page)), "- שלום\n\nשלום\n\n- hello")
}

// ---- Composing -----------------------------------------------------------------------------

@(test)
composing_stays_out_of_undo_and_the_file :: proc(t: T) {
	context.allocator = context.temp_allocator
	app := new(App)
	app_init(app, DEFAULT_SETTINGS)
	app_type(app, "one two")
	doc_select(&app.doc, 4, 7)

	compose_event(app, Composed{"にほ", 3, {0, 3}})
	testing.expect_value(t, doc_text(&app.doc), "one にほ")
	testing.expect_value(t, app.doc.focus, 7)
	range, target := composed_in(&app.doc)
	testing.expect_value(t, range, Range{4, 10})
	testing.expect_value(t, target, Range{4, 7})
	app_tick(app, 100) // it isn't time to save, whatever the clock says
	testing.expect_value(t, app.autosave_due, nil)

	compose_event(app, Composed{"日本", 6, {}})
	testing.expect_value(t, doc_text(&app.doc), "one 日本")
	compose_event(app, Composed{})
	testing.expect_value(t, doc_text(&app.doc), "one ")
	testing.expect(t, !composing())
	compose_event(app, Typed{"日本"})
	testing.expect_value(t, doc_text(&app.doc), "one 日本")

	compose_event(app, Taken_Back{-1, 1})
	testing.expect_value(t, doc_text(&app.doc), "one 日")
	for doc_undo(&app.doc) {}
	testing.expect_value(t, doc_text(&app.doc), "")
}

@(test)
composing_is_settled_by_anything_else :: proc(t: T) {
	context.allocator = context.temp_allocator
	app := new(App)
	app_init(app, DEFAULT_SETTINGS)
	app_type(app, "a ")
	compose_event(app, Composed{"か", 3, {}})
	compose_end(app)
	testing.expect(t, !composing())
	testing.expect_value(t, doc_text(&app.doc), "a か")
	doc_undo(&app.doc)
	testing.expect_value(t, doc_text(&app.doc), "a ")
	compose_event(app, Composed{"か", 3, {}})
	compose_event(app, Key_Press{key = .ENTER})
	testing.expect_value(t, doc_text(&app.doc), "a か\n")
	doc_undo(&app.doc)
	doc_undo(&app.doc)

	// Nothing is composed where nothing can be typed.
	set_mode(app, .Read)
	compose_event(app, Composed{"か", 3, {}})
	testing.expect(t, !composing())
	testing.expect_value(t, doc_text(&app.doc), "a ")
}
