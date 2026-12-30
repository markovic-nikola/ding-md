package ding

// Whole-app checks, on files in a scratch folder and without a window, then the
// exports, the blocks they are made from, code colours and spelling.

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"

// A new, empty folder. While `remembers`, settings and drafts are kept there too. The caller's
// allocator is the temporary one, so nothing here needs freeing.
@(private = "file")
scratch :: proc(name: string, remembers := false) -> string {
	base, _ := os.temp_directory(context.temp_allocator)
	dir := fmt.tprintf("%s/ding-%s-%d", base, name, os.get_pid())
	os.make_directory_all(dir)
	config_dir = dir if remembers else ""
	return dir
}

@(private = "file")
scratch_end :: proc(dir: string) {
	os.remove_all(dir)
	config_dir = ""
}

@(private = "file")
put :: proc(dir, name, text: string) -> string {
	path := fmt.tprintf("%s/%s", dir, name)
	_ = os.write_entire_file(path, text)
	return path
}

// An app as a launch leaves it, with `file` open.
@(private = "file")
launch :: proc(file := "") -> ^App {
	app := new(App)
	app_init(app, settings_load())
	open_first(app, file)
	return app
}

@(private = "file")
type_at_end :: proc(app: ^App, text: string) {
	doc_select(&app.doc, len(app.doc.buf), len(app.doc.buf))
	app_type(app, text)
	app_tick(app, app.now)
}

@(private = "file")
wait :: proc(app: ^App, seconds: f64) {
	for _ in 0 ..< int(seconds * 20) do app_tick(app, app.now + 0.05)
}

@(test)
an_untitled_document_survives_a_crash :: proc(t: T) {
	context.allocator = context.temp_allocator
	dir := scratch("draft", remembers = true)
	defer scratch_end(dir)
	app := launch()
	type_at_end(app, "Never saved.")
	wait(app, 1.5)
	testing.expect_value(t, draft_load(), "Never saved.")

	// Nothing was closed: as if Ding crashed.
	app = launch()
	testing.expect_value(t, doc_text(&app.doc), "Never saved.")
	testing.expect(t, app.doc.dirty && app.doc.path == "" && app.notice != "")
	path := fmt.tprintf("%s/kept.md", dir)
	write(app, path, {})
	testing.expect_value(t, file_text(path), "Never saved.")
	testing.expect_value(t, draft_load(), "")
}

@(test)
discarding_an_untitled_document_drops_its_draft :: proc(t: T) {
	context.allocator = context.temp_allocator
	dir := scratch("discard", remembers = true)
	defer scratch_end(dir)
	app := launch()
	type_at_end(app, "Throwaway.")
	wait(app, 1.5)
	testing.expect(t, draft_load() != "")
	request(app, {kind = .New})
	discard_and_continue(app)
	testing.expect_value(t, draft_load(), "")
	testing.expect_value(t, doc_text(&app.doc), "")
}

@(test)
opening_a_file_leaves_a_draft_for_later :: proc(t: T) {
	context.allocator = context.temp_allocator
	dir := scratch("later", remembers = true)
	defer scratch_end(dir)
	app := launch()
	type_at_end(app, "Draft.")
	wait(app, 1.5)

	app = launch(put(dir, "other.md", "Other.\n"))
	type_at_end(app, "Edited.")
	wait(app, 1.5)
	testing.expect_value(t, file_text(app.doc.path), "Other.\nEdited.")
	testing.expect_value(t, draft_load(), "Draft.")
}

@(test)
recent_files_and_view_settings_come_back :: proc(t: T) {
	context.allocator = context.temp_allocator
	dir := scratch("recent", remembers = true)
	defer scratch_end(dir)
	first, second := put(dir, "first.md", "# First\n"), put(dir, "second.md", "# Second\n")
	launch(first)
	app := launch(second)
	testing.expect(t, slice.equal(app.settings.recent[:], []string{second, first}))
	app.popup = .File
	// The open file isn't listed, so the first one after the label is first.md.
	item := menu_items(app)[1]
	testing.expect_value(t, item.label, "first.md")
	run_action(app, item.action, item.arg)
	testing.expect_value(t, app.doc.path, first)

	run_action(app, .Zoom_In)
	run_action(app, .Zoom_In)
	run_action(app, .Set_Width, int(Width.Wide))
	run_action(app, .Focus_Mode)
	settings_save(app.settings)
	again := settings_load()
	testing.expect_value(t, again.zoom, 1.25)
	testing.expect_value(t, again.width, Width.Wide)
	testing.expect(t, again.focus)
}

@(test)
the_outline_leads_to_headings :: proc(t: T) {
	context.allocator = context.temp_allocator
	dir := scratch("outline")
	defer scratch_end(dir)
	app := launch(put(dir, "doc.md", "# One\n\n## Two\n\n## Three\n"))
	run_action(app, .Outline)
	jump_to_heading(app, 1)
	testing.expect_value(t, app.doc.focus, 10) // just after `## `
	hs := headings("intro\n# Ding #\ntext\n## Why\nmore\n", scan("intro\n# Ding #\ntext\n## Why\nmore\n", context.temp_allocator))
	testing.expect_value(t, len(hs), 2)
	testing.expect_value(t, hs[0].title, "Ding")
	testing.expect_value(t, current_heading(hs, 0), -1)
	testing.expect_value(t, current_heading(hs, 16), 0)
	testing.expect_value(t, current_heading(hs, 30), 1)

	app.focus = .Control
	defer ui.focus = {}
	step :: proc(app: ^App, keys: ..rl_Key) -> Id {
		ui.focus = outline_id(0)
		for key in keys do press(app, key)
		return ui.focus
	}
	testing.expect_value(t, step(app, .DOWN), outline_id(1))
	testing.expect_value(t, step(app, .END, .UP), outline_id(1))
	testing.expect_value(t, step(app, .END, .DOWN), outline_id(2))
	testing.expect_value(t, step(app, .DOWN, .HOME), outline_id(0))
}

@(test)
pictures_land_beside_the_document :: proc(t: T) {
	context.allocator = context.temp_allocator
	dir, outside := scratch("pictures"), scratch("pictures-outside")
	defer scratch_end(dir)
	defer scratch_end(outside)
	photo := put(outside, "cat photo.jpg", "not really a jpeg")
	app := launch(put(dir, "doc.md", "Intro\n"))
	doc_select(&app.doc, 5, 5)
	drop_files(app, {photo})
	testing.expect_value(t, doc_text(&app.doc), "Intro\n![cat photo](<images/cat photo.jpg>)\n")
	testing.expect(t, os.is_file(fmt.tprintf("%s/images/cat photo.jpg", dir)), "copied in, so the folder travels whole")
	paste_picture(app, {1, 2, 3})
	testing.expect(t, strings.contains(doc_text(&app.doc), "![pasted](images/pasted.png)"))
	testing.expect(t, os.is_file(fmt.tprintf("%s/images/pasted.png", dir)))

	untitled := launch()
	paste_picture(untitled, {1, 2, 3})
	testing.expect_value(t, doc_text(&untitled.doc), "")
	testing.expect(t, strings.has_prefix(untitled.notice, "Save the document first"))

	source :: proc(markup: string, doc := "/notes/today.md") -> string {return picture_path(doc, markup)}
	testing.expect_value(t, source("![a](img/cat.png)"), "/notes/img/cat.png")
	testing.expect_value(t, source("![a](/abs/cat.png \"A cat\")"), "/abs/cat.png")
	testing.expect_value(t, source("![a](cat.png)", ""), "cat.png")
	testing.expect_value(t, source("![a](https://example.com/cat.png)"), "")
	testing.expect_value(t, source("![a](<images/my cat.png> \"A cat\")"), "/notes/images/my cat.png")
}

@(test)
a_long_document_previews_at_the_first_pause_in_typing :: proc(t: T) {
	context.allocator = context.temp_allocator
	dir := scratch("pause")
	defer scratch_end(dir)
	app := launch(put(dir, "long.md", strings.repeat("Words in a paragraph.\n\n", PREVIEW_WAITS_ABOVE / 20)))
	set_mode(app, .Split)
	preview_page(app, 500)
	type_at_end(app, "x")
	preview_page(app, 500)
	testing.expect(t, app.page_key.version != app.doc.version, "held while typing")
	wait(app, PREVIEW_PAUSE + 0.1)
	preview_page(app, 500)
	testing.expect_value(t, app.page_key.version, app.doc.version)

	open_file(app, put(dir, "short.md", "Short.\n"))
	preview_page(app, 500)
	type_at_end(app, "x")
	preview_page(app, 500)
	testing.expect_value(t, app.page_key.version, app.doc.version)
}

@(test)
exports_write_a_web_page_and_a_pdf :: proc(t: T) {
	context.allocator = context.temp_allocator
	dir := scratch("export")
	defer scratch_end(dir)
	app := launch(put(dir, "notes.md", "# Notes\n\n- [x] export works\n"))
	for format in Export {
		out := fmt.tprintf("%s/out%s", dir, EXPORT_EXTENSIONS[format])
		export_start(app, format, out)
		testing.expect(t, strings.has_prefix(app.notice, "Exporting as"))
		for _ in 0 ..< 3000 {
			if export_follow(app) do break
			time.sleep(10 * time.Millisecond)
		}
		testing.expect_value(t, app.exported, out)
		testing.expect(t, strings.has_prefix(app.notice, "Exported to"), app.notice)
		testing.expect(t, strings.contains(file_text(out), "<h1>Notes</h1>" if format == .HTML else "%PDF-"))
		run_action(app, .Dismiss_Notice)
		testing.expect(t, app.notice == "" && app.exported == "")
	}
	export_start(app, .HTML, fmt.tprintf("%s/nowhere/out.html", dir))
	for !export_follow(app) do time.sleep(10 * time.Millisecond)
	testing.expect(t, strings.has_prefix(app.notice, "Couldn't export: "))
}

@(private = "file")
html :: proc(text: string, doc := "") -> string {
	b := strings.builder_make(context.temp_allocator)
	write_blocks(&b, blocks_read(text, raw = true), doc)
	return strings.to_string(b)
}

@(test)
the_web_page_says_what_the_document_does :: proc(t: T) {
	context.allocator = context.temp_allocator
	body := html("- [x] done\n- [ ] open\n\n![A *cat*](cat.png)\n")
	testing.expect(t, strings.contains(body, `<li class="task"><span class="box done">☑</span> done</li>`), body)
	testing.expect(t, strings.contains(body, `<li class="task"><span class="box">☐</span> open</li>`), body)
	testing.expect(t, strings.contains(body, `<img src="cat.png" alt="A cat">`), body)

	testing.expect_value(t, html("a < b & **c** ~~d~~ `e<f`"), "<p>a &lt; b &amp; <strong>c</strong> <del>d</del> <code>e&lt;f</code></p>\n")
	testing.expect_value(t, html("[a *b*](u.md) x"), "<p><a href=\"u.md\">a <em>b</em></a> x</p>\n")
	testing.expect_value(t, html("Press <kbd>Ctrl</kbd>  \nnow"), "<p>Press <kbd>Ctrl</kbd><br />\nnow</p>\n")
	testing.expect_value(t, html("3. a\n4. b"), "<ol start=\"3\">\n<li>a</li>\n<li>b</li>\n</ol>\n")
	testing.expect_value(t, html("```js\nx < 1\n```"), "<pre><code class=\"language-js\">x &lt; 1\n</code></pre>\n")
	testing.expect_value(t, html("> q\n\n---"), "<blockquote>\n<p>q</p>\n</blockquote>\n<hr />\n")
	testing.expect_value(t, html("[![CI](https://x.io/b.svg)](https://x.io)"), "<p><a href=\"https://x.io\"><img src=\"https://x.io/b.svg\" alt=\"CI\"></a></p>\n")

	dir := scratch("web-page")
	defer scratch_end(dir)
	put(dir, "dot.png", "\x89PNG fake")
	page := web_page("# Hi & bye\n\n![dot](dot.png)\n", "Hi & bye", fmt.tprintf("%s/doc.md", dir))
	testing.expect(t, strings.contains(page, "<title>Hi &amp; bye</title>"))
	testing.expect(t, strings.contains(page, `<img src="data:image/png;base64,iVBORyBmYWtl" alt="dot">`))
	testing.expect(t, strings.contains(page, "prefers-color-scheme: dark"))
}

@(test)
the_pdf_is_well_formed :: proc(t: T) {
	context.allocator = context.temp_allocator
	fonts_init()
	text := strings.concatenate({"# Title\n\nSome **words** and a [link](https://x.io/(a)).\n\n| A | B |\n|-|-|\n| 1 | 2 |\n\n", strings.repeat("Paragraph.\n\n", 100)})
	bytes := string(pdf(text, "Title", ""))
	testing.expect(t, strings.has_prefix(bytes, "%PDF-") && strings.has_suffix(bytes, "%%EOF\n"))
	testing.expect(t, strings.contains(bytes, "/URI (https://x.io/"))
	testing.expect(t, strings.count(bytes, "/Type /Page /Parent") > 2)
	// The table at the end says where each object starts.
	table := bytes[strings.last_index(bytes, "xref\n0 "):]
	lines := strings.split_lines(table)
	for i in 1 ..< 6 {
		at := 0
		for r in lines[2 + i][:10] do at = at * 10 + int(r - '0')
		testing.expect(t, strings.has_prefix(bytes[at:], fmt.tprintf("%d 0 obj", i)))
	}
}

@(test)
documents_read_into_blocks :: proc(t: T) {
	context.allocator = context.temp_allocator
	kinds :: proc(text: string) -> string {
		b := strings.builder_make(context.temp_allocator)
		write :: proc(b: ^strings.Builder, blocks: []Block) {
			for block, i in blocks {
				if i > 0 do strings.write_byte(b, ' ')
				fmt.sbprint(b, block.kind)
				if len(block.children) > 0 {
					strings.write_byte(b, '(')
					write(b, block.children)
					strings.write_byte(b, ')')
				}
			}
		}
		write(&b, blocks_read(text))
		return strings.to_string(b)
	}
	testing.expect_value(t, kinds("Title\n===\n\nwords\nmore\n\n***\n"), "Heading Paragraph Rule")
	testing.expect_value(t, kinds("- a\n  - b\n\n  c\n- d\n"), "List(Item(Paragraph List(Item(Paragraph)) Paragraph) Item(Paragraph))")
	testing.expect_value(t, kinds("- a\n+ b\n"), "List(Item(Paragraph)) List(Item(Paragraph))")
	testing.expect_value(t, kinds("> a\n> ```\n> b\n> ```\n"), "Quote(Paragraph Code)")
	testing.expect_value(t, kinds("| a |\n|---|\n| b |\n\n    code\n\n<div>\nx\n</div>\n"), "Table Code Html")
	testing.expect_value(t, kinds("a | b\nplain\n#not a heading\n"), "Paragraph")
}

@(test)
code_is_coloured_by_its_language :: proc(t: T) {
	context.allocator = context.temp_allocator
	tones :: proc(tag, code: string, tone: Tone) -> string {
		styles := make([]Style, len(code))
		highlight(tag, code, styles)
		out := make([dynamic]string)
		for i := 0; i < len(code); {
			start := i
			for i < len(code) && styles[i].tone == tone && code[i] != ' ' do i += 1
			if i > start do append(&out, code[start:i])
			else do i += 1
		}
		return strings.join(out[:], "|")
	}
	rust := `fn main() { let x = "a // b"; } // done`
	testing.expect_value(t, tones("rust", rust, .Keyword), "fn|let")
	testing.expect_value(t, tones("rust", rust, .String), `"a|//|b"`)
	testing.expect_value(t, tones("rust", rust, .Comment), "//|done")
	testing.expect_value(t, tones("python", "x = 42 # y", .Number), "42")
	testing.expect_value(t, tones("", "let x", .Keyword), "")
	testing.expect(t, is_diff("diff") && !is_diff("rust"))
}

@(test)
spelling_marks_prose_and_learns_words :: proc(t: T) {
	context.allocator = context.temp_allocator
	text := "Teh `fn mian` [site](https://x.io/pg) or https://ex.am/ple ok"
	parts := make([dynamic]string)
	for r in unspelled(text, scan(text, context.temp_allocator)) do append(&parts, text[r.lo:r.hi])
	testing.expect(t, slice.contains(parts[:], "fn mian") || strings.contains(strings.join(parts[:], "|"), "fn mian"))
	for part in parts do testing.expect(t, !strings.contains(part, "Teh"), "prose is checked")

	spell_start()
	for _ in 0 ..< 500 {
		if spell_revision() >= 0 do break
		time.sleep(10 * time.Millisecond)
	}
	wrong := make([dynamic]string)
	prose := "Teh dog's NASA 3rd x1 wrold isn't dingmd"
	for r in spell_check(prose, nil) do append(&wrong, prose[r.lo:r.hi])
	if len(wrong) == 0 do return // no dictionary on this computer
	testing.expect_value(t, strings.join(wrong[:], "|"), "Teh|wrold|dingmd")
	testing.expect(t, slice.contains(spell_suggest("wrold"), "world"))
	spell_learn("dingmd")
	testing.expect_value(t, len(spell_check("dingmd", nil)), 0)

	// The text's menu offers them, above what every text has.
	app := launch()
	app_type(app, "wrold")
	app.menu_word = {0, 5}
	app.popup = .Edit
	items := menu_items(app)
	testing.expect_value(t, items[0].action, Action.Suggestion)
	labels := make([dynamic]string)
	for item in items do append(&labels, item.label)
	testing.expect(t, slice.contains(labels[:], "Copy"))
	run_action(app, .Suggestion, slice.linear_search(spell_suggest("wrold"), "world") or_else 0)
	testing.expect_value(t, doc_text(&app.doc), "world")
}

@(test)
the_preview_copies_as_words :: proc(t: T) {
	context.allocator = context.temp_allocator
	fonts_init()
	page := page_make("# Title\n\nSome **bold** words.\n\n- one\n- two\n\n| A | B |\n|---|---|\n| 1 | 2 |\n", 500, 1)
	testing.expect_value(t, page_copy(&page, page_all(&page)), "Title\n\nSome bold words.\n\n- one\n- two\n\nA\tB\n1\t2")
}

// prefs.json as Ding 0.1 and 0.2 wrote it, whose settings an upgrade keeps.
@(test)
settings_from_earlier_versions_come_back :: proc(t: T) {
	context.allocator = context.temp_allocator
	dir := scratch("prefs", remembers = true)
	defer scratch_end(dir)
	path := fmt.tprintf("%s/prefs.json", dir)
	_ = os.write_entire_file(path, `{"file":"/tmp/a.md","focus":true,"height":640.5,"match_case":true,"maximized":true,"mode":"Split","outline":true,"recent":["/tmp/a.md","/tmp/b.md"],"spellcheck":false,"whole_word":true,"width":900.0,"width_name":"Wide","words":["Ding","Rune"],"zoom":1.25}`)
	for _ in 0 ..< 2 {
		s := settings_load()
		testing.expect_value(t, window_size(s), [2]i32{900, 640})
		testing.expect(t, s.focus && s.match_case && s.maximized && s.outline && s.whole_word && !s.spellcheck)
		testing.expect(t, s.mode == .Split && s.width == .Wide && s.zoom == 1.25 && s.file == "/tmp/a.md")
		testing.expect(t, slice.equal(s.recent[:], []string{"/tmp/a.md", "/tmp/b.md"}) && slice.equal(s.words[:], []string{"Ding", "Rune"}))
		// And the same again from what this version writes, under the same names.
		settings_save(s)
	}
	data, _ := os.read_entire_file(path, context.temp_allocator)
	for key in ([]string{`"width": 900`, `"height": 640.5`, `"width_name": "Wide"`, `"mode": "Split"`}) do testing.expect(t, strings.contains(string(data), key), key)

	// Whatever is missing is as in a new installation.
	_ = os.write_entire_file(path, `{"mode":"Read","width":10.0,"height":10.0}`)
	s := settings_load()
	testing.expect(t, s.mode == .Read && s.width == .Medium && s.spellcheck && s.zoom == 1)
	testing.expect_value(t, window_size(s), MIN_WINDOW)
}

@(test)
files_come_as_paths_or_addresses :: proc(t: T) {
	testing.expect_value(t, path_from_argument("notes/a b.md", context.temp_allocator), "notes/a b.md")
	testing.expect_value(t, path_from_argument("file:///home/me/My%20Notes.md", context.temp_allocator), "/home/me/My Notes.md")
	testing.expect_value(t, path_from_argument("file://localhost/tmp/%C3%BC.md", context.temp_allocator), "/tmp/ü.md")
}

@(test)
an_opened_file_shows_clean_until_it_is_written_in :: proc(t: T) {
	context.allocator = context.temp_allocator
	dir := scratch("resting")
	defer scratch_end(dir)
	path := put(dir, "doc.md", "# One\n")
	app := launch(path)
	testing.expect(t, !writing(app))
	app_type(app, "x")
	testing.expect(t, writing(app))
	testing.expect_value(t, doc_text(&app.doc), "x# One\n")
	app = launch(path)
	press(app, .DOWN)
	testing.expect(t, writing(app))
	testing.expect(t, writing(launch()), "an untitled one is there to be written")
}
