package ding

// Export: the document as a web page that stands on its own, or as a PDF (see pdf.odin). Runs on
// another thread, so a long document doesn't hold the window up.

import "base:runtime"
import "core:encoding/base64"
import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:thread"
import rl "vendor:raylib"

Export :: enum {
	HTML,
	PDF,
}

EXPORT_EXTENSIONS := [Export]string {
	.HTML = ".html",
	.PDF  = ".pdf",
}

Exporting :: struct {
	format:                 Export,
	text, title, doc, path: string,
	problem:                string,
	done:                   bool,
}

// Exports the document as it is now; a notice says when it's done.
export_start :: proc(app: ^App, format: Export, path: string) {
	if app.exporting != nil do return // one at a time
	e := new(Exporting)
	e.format = format
	e.text, e.title = strings.clone(doc_text(&app.doc)), strings.clone(doc_stem(&app.doc))
	e.doc, e.path = strings.clone(app.doc.path), strings.clone(path)
	app.exporting = e
	set_notice(app, fmt.tprintf("Exporting as %v…", format))
	thread.create_and_start_with_data(e, proc(data: rawptr) {
			context.allocator = runtime.heap_allocator()
			e := (^Exporting)(data)
			e.problem = export_to(e.format, e.text, e.title, e.doc, e.path)
			fonts_thread_end()
			free_all(context.temp_allocator)
			sync.atomic_store(&e.done, true)
		}, self_cleanup = true)
}

// True when an export has finished, and its notice is up.
export_follow :: proc(app: ^App) -> bool {
	e := app.exporting
	if e == nil || !sync.atomic_load(&e.done) do return false
	app.exporting = nil
	if e.problem == "" {
		set_notice(app, fmt.tprintf("Exported to %s", home_relative(e.path)))
		app.exported = strings.clone(e.path)
	} else {
		set_notice(app, fmt.tprintf("Couldn't export: %s", e.problem))
	}
	for s in ([?]string{e.text, e.title, e.doc, e.path, e.problem}) do delete(s)
	free(e)
	return true
}

// `ding FILE.md --export OUT`, by OUT's extension. Returns the exit code.
export_and_quit :: proc(path, out: string) -> int {
	format: Export
	switch {
	case out == "":
		fmt.eprintln("ding: --export needs a file to write, ending in .html or .pdf")
		return 2
	case has_extension(out, {EXPORT_EXTENSIONS[.HTML]}):
	case has_extension(out, {EXPORT_EXTENSIONS[.PDF]}):
		format = .PDF
	case:
		fmt.eprintfln("ding: can't export to %s: the name must end in .html or .pdf", out)
		return 2
	}
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		fmt.eprintfln("ding: couldn't read %s: %s", path, os.error_string(err))
		return 1
	}
	fonts_init()
	if problem := export_to(format, string(data), file_stem(path), path, out); problem != "" {
		fmt.eprintfln("ding: couldn't export %s: %s", path, problem)
		return 1
	}
	return 0
}

// Writes the document `text` (titled `title`, saved at `doc`) to `path`. Returns what went wrong,
// owned, or "".
export_to :: proc(format: Export, text, title, doc, path: string) -> string {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	outside := context.allocator
	context.allocator = virtual.arena_allocator(&arena)
	bytes: []u8
	switch format {
	case .HTML:
		bytes = transmute([]u8)web_page(text, title, doc)
	case .PDF:
		bytes = pdf(text, title, doc)
	}
	if err := os.write_entire_file(path, bytes); err != nil do return strings.clone(os.error_string(err), outside)
	return ""
}

// ---- The web page --------------------------------------------------------------------------

// Local pictures are carried inside the page, and it follows the reader's light or dark setting.
web_page :: proc(text, title, doc: string) -> string {
	b := strings.builder_make()
	strings.write_string(&b, "<!DOCTYPE html>\n<html>\n<head>\n<meta charset=\"utf-8\">\n<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n<meta name=\"generator\" content=\"" + APP_NAME + "\">\n<title>")
	write_escaped(&b, title)
	strings.write_string(&b, "</title>\n<style>\n" + PAGE_STYLE)
	write_colours(&b, LIGHT)
	strings.write_string(&b, "\n@media (prefers-color-scheme: dark) {\n")
	write_colours(&b, DARK)
	strings.write_string(&b, "}\n</style>\n</head>\n<body>\n<main>\n")
	write_blocks(&b, blocks_read(text, raw = true), doc)
	strings.write_string(&b, "</main>\n</body>\n</html>\n")
	return strings.to_string(b)
}

@(private = "file")
PAGE_STYLE :: `body { line-height: 1.6; }
code, pre { font-family: "IBM Plex Mono", ui-monospace, monospace; }
h1 { font-size: 1.9em; line-height: 1.25; margin: 0.2em 0 0.6em; }
h2 { font-size: 1.4em; line-height: 1.3; margin: 1.4em 0 0.5em; }
h3 { font-size: 1.15em; margin: 1.2em 0 0.4em; }
code, pre { font-size: 0.9em; }
code { padding: 0.1em 0.3em; border-radius: 3px; }
pre { padding: 0.8em 1em; border-radius: 6px; overflow-x: auto; }
pre code { padding: 0; background: none; }
blockquote { margin: 1em 0; padding-left: 1em; border-left: 2px solid; }
hr { border: none; border-top: 1px solid; margin: 2em 0; }
table { border-collapse: collapse; margin: 1em 0; }
th, td { border: 1px solid; padding: 0.35em 0.7em; text-align: left; }
th { font-weight: bold; }
li.task { list-style: none; }
img { max-width: 100%; border-radius: 6px; }
body { font-family: Inter, system-ui, sans-serif; }
main { max-width: 40rem; margin: 3rem auto 5rem; padding: 0 1.5rem; }
body { font-size: 17px; margin: 0; }
li.task .box { margin-left: -1.3em; }
`

@(private = "file")
write_colours :: proc(b: ^strings.Builder, p: Palette) {
	hex :: proc(c: rl.Color) -> string {
		return fmt.tprintf("#%02x%02x%02x", c.r, c.g, c.b)
	}
	ink, brass, raised, rule := hex(p.ink), hex(p.brass), hex(p.raised), hex(p.rule)
	fmt.sbprintf(b, "body {{ background: %s; color: %s; }}\na {{ color: %s; }}\n", hex(p.paper), ink, brass)
	fmt.sbprintf(b, "h1, h2, h3, h4, h5, h6 {{ color: %s; }}\nblockquote {{ border-left-color: %s; }}\n", ink, brass)
	fmt.sbprintf(b, "code, pre {{ background: %s; }}\nhr {{ border-top-color: %s; }}\nth, td {{ border-color: %s; }}\n", raised, rule, rule)
	fmt.sbprintf(b, ".box {{ color: %s; }}\n.box.done {{ color: %s; }}\n", hex(p.graphite), brass)
}

write_escaped :: proc(b: ^strings.Builder, s: string) {
	for i in 0 ..< len(s) {
		switch s[i] {
		case '&':
			strings.write_string(b, "&amp;")
		case '<':
			strings.write_string(b, "&lt;")
		case '>':
			strings.write_string(b, "&gt;")
		case '"':
			strings.write_string(b, "&quot;")
		case:
			strings.write_byte(b, s[i])
		}
	}
}

// `tight` leaves an item's words without a paragraph around them.
write_blocks :: proc(b: ^strings.Builder, blocks: []Block, doc: string, tight := false) {
	for block in blocks {
		switch block.kind {
		case .Paragraph:
			if !tight do strings.write_string(b, "<p>")
			write_words(b, block.text, doc)
			strings.write_string(b, "\n" if tight else "</p>\n")
		case .Heading:
			fmt.sbprintf(b, "<h%d>", block.level)
			write_words(b, block.text, doc)
			fmt.sbprintf(b, "</h%d>\n", block.level)
		case .Code:
			strings.write_string(b, "<pre><code")
			if block.tag != "" {
				strings.write_string(b, " class=\"language-")
				write_escaped(b, block.tag)
				strings.write_byte(b, '"')
			}
			strings.write_byte(b, '>')
			write_escaped(b, block.text)
			strings.write_string(b, "\n</code></pre>\n")
		case .Rule:
			strings.write_string(b, "<hr />\n")
		case .Quote:
			strings.write_string(b, "<blockquote>\n")
			write_blocks(b, block.children, doc)
			strings.write_string(b, "</blockquote>\n")
		case .List:
			tag := "ul" if block.number < 0 else "ol"
			if block.number >= 0 && block.number != 1 do fmt.sbprintf(b, "<ol start=\"%d\">\n", block.number)
			else do fmt.sbprintf(b, "<%s>\n", tag)
			write_blocks(b, block.children, doc, !block.loose)
			fmt.sbprintf(b, "</%s>\n", tag)
		case .Item:
			switch block.task {
			case .None:
				strings.write_string(b, "<li>")
			case .Open:
				strings.write_string(b, `<li class="task"><span class="box">☐</span> `)
			case .Done:
				strings.write_string(b, `<li class="task"><span class="box done">☑</span> `)
			}
			from := len(b.buf)
			write_blocks(b, block.children, doc, tight)
			// The last line break goes: `<li>words</li>`.
			if len(b.buf) > from do pop(&b.buf)
			strings.write_string(b, "</li>\n")
		case .Table:
			strings.write_string(b, "<table>")
			for row, i in block.rows {
				cell := "th" if i == 0 else "td"
				strings.write_string(b, "<thead><tr>" if i == 0 else "<tr>")
				for words, col in row {
					fmt.sbprintf(b, "<%s", cell)
					if block.aligns[col] > 0 do strings.write_string(b, ` style="text-align: right"` if block.aligns[col] == 1 else ` style="text-align: center"`)
					strings.write_byte(b, '>')
					write_words(b, words, doc)
					fmt.sbprintf(b, "</%s>", cell)
				}
				strings.write_string(b, "</tr></thead><tbody>\n" if i == 0 else "</tr>\n")
			}
			strings.write_string(b, "</tbody></table>\n")
		case .Html:
			strings.write_string(b, block.text)
			strings.write_byte(b, '\n')
		}
	}
}

// A block's words: the styles the preview draws them in, as tags.
@(private = "file")
write_words :: proc(b: ^strings.Builder, text, doc: string) {
	TAGS := [?]struct {
		flag: Flag,
		name: string,
	}{{.Bold, "strong"}, {.Italic, "em"}, {.Strike, "del"}, {.Code, "code"}}
	marks := make([dynamic]Mark)
	scan_inline(text, 0, &marks, escapes = true)
	styles := page_styles(text, marks[:], nil, context.allocator)

	close_tags :: proc(b: ^strings.Builder, open: ^[dynamic]string) {
		for len(open) > 0 do fmt.sbprintf(b, "</%s>", pop(open))
	}
	open := make([dynamic]string)
	now: bit_set[Flag;u8]
	link := "" // where the words being written go
	link_ends := 0
	i := 0
	for i < len(text) {
		if text[i] == RAW_START {
			end := strings.index_byte(text[i:], RAW_END)
			close_tags(b, &open)
			now = {}
			strings.write_string(b, text[i + 1:i + end])
			i += end + 1
			continue
		}
		if link != "" && i >= link_ends {
			close_tags(b, &open)
			strings.write_string(b, "</a>")
			link, now = "", {}
		}
		// An image, or a link that starts here; an image's mark comes before its alt text's.
		image: Maybe(Mark)
		for m in marks {
			#partial switch m.kind {
			case .Image:
				if m.lo == i do image = m
			case .Link:
				if m.lo != i || link != "" || inside_image(marks[:], m) do continue
				close_tags(b, &open)
				now = {}
				target := link_target(text, m)
				link, link_ends = target, m.hi
				strings.write_string(b, `<a href="`)
				write_escaped(b, target)
				strings.write_string(b, `">`)
			}
		}
		if m, ok := image.?; ok {
			write_picture(b, text[m.lo:m.hi], doc)
			i = m.hi
			continue
		}
		if .Hidden in styles[i].flags {
			i += 1
			continue
		}
		if flags := styles[i].flags & {.Bold, .Italic, .Strike, .Code}; flags != now {
			close_tags(b, &open)
			now = flags
			for tag in TAGS {
				if tag.flag not_in flags do continue
				fmt.sbprintf(b, "<%s>", tag.name)
				append(&open, tag.name)
			}
		}
		next := next_rune(text, i)
		if text[i] == '\n' do strings.write_string(b, "<br />\n")
		else do write_escaped(b, text[i:next])
		i = next
	}
	close_tags(b, &open)
	if link != "" do strings.write_string(b, "</a>")
}

// Whether a link's mark is only the alt text of an image.
inside_image :: proc(marks: []Mark, m: Mark) -> bool {
	for other in marks {
		if other.kind == .Image && m.lo > other.lo && m.hi < other.hi do return true
	}
	return false
}

@(private = "file")
write_picture :: proc(b: ^strings.Builder, markup, doc: string) {
	alt, _, _ := strings.partition(markup[2:], "](")
	source := picture_source_of(markup)
	strings.write_string(b, `<img src="`)
	data: []u8
	path := local_file(doc, source)
	if path != "" do data, _ = os.read_entire_file(path, context.allocator)
	if len(data) > 0 {
		encoded, _ := base64.encode(data)
		fmt.sbprintf(b, "data:%s;base64,%s", mime(path), encoded)
	} else {
		write_escaped(b, source)
	}
	strings.write_string(b, `" alt="`)
	plain, _ := strings.replace_all(alt, "*", "")
	write_escaped(b, plain)
	strings.write_string(b, `">`)
}

@(private = "file")
mime :: proc(path: string) -> string {
	switch strings.to_lower(filepath.ext(path), context.temp_allocator) {
	case ".jpg", ".jpeg":
		return "image/jpeg"
	case ".gif":
		return "image/gif"
	case ".webp":
		return "image/webp"
	case ".svg":
		return "image/svg+xml"
	case ".bmp":
		return "image/bmp"
	}
	return "image/png"
}
