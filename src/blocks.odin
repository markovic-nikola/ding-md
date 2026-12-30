package ding

// The document read into blocks, for the preview and the exports alike. Live mode goes by `marks`
// instead, which keep to the text as it is written.

import "core:encoding/entity"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"

Block :: struct {
	kind:     enum {
		Paragraph,
		Heading,
		Code,
		Rule,
		Quote,
		List,
		Item,
		Table,
		Html,
	},
	text:     string, // a paragraph's or a heading's words, ready for `scan_inline`; code or HTML as it is
	level:    int, // a heading's
	outlined: bool, // a heading the outline lists
	tag:      string, // the language a fence names
	number:   int, // an ordered list's first, or -1
	loose:    bool, // a list with blank lines between its items
	task:     enum {
		None,
		Open,
		Done,
	},
	children: []Block,
	rows:     [][]string, // a table's cells, the head first
	aligns:   []f32, // where each column's words sit, 0 left to 1 right
}

@(private = "file")
Reader :: struct {
	refs: map[string]string, // where `[label]: address` lines point
	raw:  bool, // keep HTML tags among the words, between RAW_START and RAW_END
}

RAW_START :: 0x01
RAW_END :: 0x02

// Reads `text` into blocks, all allocated with `context.allocator`. With `raw`, HTML tags stay among
// the words, for a web page; otherwise they are left out.
blocks_read :: proc(text: string, raw := false) -> []Block {
	r := Reader{raw = raw, refs = make(map[string]string)}
	lines := strings.split_lines(text)
	fence := ""
	for line in lines {
		rest := strings.trim_space(line)
		if fence != "" {
			if closes_fence(rest, fence) do fence = ""
		} else if is_fence(rest) {
			fence = rest[:run_length(rest, 0)]
		} else if label, address, ok := reference(rest); ok && label not_in r.refs {
			r.refs[label] = address
		}
	}
	return read_blocks(&r, lines, true)
}

// `[label]: address "title"`, but not a footnote.
@(private = "file")
reference :: proc(line: string) -> (label, address: string, ok: bool) {
	if !strings.has_prefix(line, "[") || strings.has_prefix(line, "[^") do return
	end := strings.index(line, "]:")
	if end < 2 do return
	address = strings.trim_space(line[end + 2:])
	if space := strings.index_any(address, " \t"); space >= 0 do address = address[:space]
	address = strings.trim_suffix(strings.trim_prefix(address, "<"), ">")
	return strings.to_lower(line[1:end]), address, address != ""
}

@(private = "file")
closes_fence :: proc(line, fence: string) -> bool {
	return strings.has_prefix(line, fence) && run_length(line, 0) == len(line)
}

@(private = "file")
indent_of :: proc(line: string) -> int {
	return len(line) - len(strings.trim_left_space(line))
}

@(private = "file")
is_blank :: proc(line: string) -> bool {
	return strings.trim_space(line) == ""
}

@(private = "file")
is_indented_code :: proc(line: string) -> bool {
	return !is_blank(line) && (strings.has_prefix(line, "    ") || line[0] == '\t')
}

// Whether line `i` ends a paragraph above it by starting something else.
@(private = "file")
starts_block :: proc(lines: []string, i: int) -> bool {
	t := strings.trim_left_space(lines[i])
	if t == "" || is_fence(t) || is_rule(t) || heading_level(t) > 0 || t[0] == '>' || is_html_block(t) do return true
	if n, _ := list_marker(t); n > 0 do return true
	return is_table(lines, i)
}

// A row of cells with a row of as many dashes under it.
@(private = "file")
is_table :: proc(lines: []string, i: int) -> bool {
	if i + 1 >= len(lines) || strings.index_byte(lines[i], '|') < 0 do return false
	dashes := strings.trim_space(lines[i + 1])
	return strings.index_byte(dashes, '|') >= 0 && is_table_delimiter(dashes) && len(split_cells(lines[i])) == len(split_cells(dashes))
}

@(private = "file")
HTML_BLOCKS :: " address article aside blockquote body center details dialog dd div dl dt fieldset figcaption figure footer form h1 h2 h3 h4 h5 h6 head header hr html iframe li link main menu nav ol p picture pre script section style summary table tbody td tfoot th thead title tr ul "

@(private = "file")
is_html_block :: proc(line: string) -> bool {
	if !strings.has_prefix(line, "<") do return false
	if strings.has_prefix(line, "<!") do return true
	name := strings.trim_prefix(line[1:], "/")
	end := 0
	for end < len(name) && is_word_byte(name[end]) do end += 1
	if end == 0 do return false
	word := strings.concatenate({" ", strings.to_lower(name[:end], context.temp_allocator), " "}, context.temp_allocator)
	if strings.contains(HTML_BLOCKS, word) do return true
	// Any other tag counts when it has the line to itself.
	tag := html_tag(line)
	return tag > 0 && is_blank(line[tag:])
}

// The length of the HTML tag or comment `s` starts with, or 0.
@(private = "file")
html_tag :: proc(s: string) -> int {
	if strings.has_prefix(s, "<!--") {
		end := strings.index(s, "-->")
		return end + 3 if end > 0 else 0
	}
	i := 1
	if i < len(s) && s[i] == '/' do i += 1
	if i >= len(s) || !(s[i] >= 'a' && s[i] <= 'z' || s[i] >= 'A' && s[i] <= 'Z') do return 0
	for i < len(s) && (is_word_byte(s[i]) || s[i] == '-') do i += 1
	if i < len(s) && strings.index_byte(" \t\n/>", s[i]) < 0 do return 0
	quote: u8
	for ; i < len(s); i += 1 {
		switch {
		case quote != 0:
			if s[i] == quote do quote = 0
		case s[i] == '"' || s[i] == '\'':
			quote = s[i]
		case s[i] == '<':
			return 0
		case s[i] == '>':
			return i + 1
		}
	}
	return 0
}

// Quotes and list items hold blocks of their own, so their lines come back through here without the
// marker.
@(private = "file")
read_blocks :: proc(r: ^Reader, lines: []string, top := false) -> []Block {
	out := make([dynamic]Block)
	i := 0
	for i < len(lines) {
		line := lines[i]
		rest := strings.trim_left_space(line)
		if rest == "" {
			i += 1
			continue
		}
		if is_indented_code(line) {
			first, last := i, i
			for ; i < len(lines) && (is_blank(lines[i]) || is_indented_code(lines[i])); i += 1 {
				if !is_blank(lines[i]) do last = i
			}
			append(&out, Block{kind = .Code, text = unindented(lines[first:last + 1], 4)})
			continue
		}
		if is_fence(rest) {
			fence := rest[:run_length(rest, 0)]
			tag, _, _ := strings.partition(strings.trim_space(rest[len(fence):]), " ")
			first := i + 1
			i = first
			for i < len(lines) && !closes_fence(strings.trim_space(lines[i]), fence) do i += 1
			append(&out, Block{kind = .Code, tag = tag, text = unindented(lines[first:i], indent_of(line))})
			i += 1
			continue
		}
		if is_rule(rest) {
			append(&out, Block{kind = .Rule})
			i += 1
			continue
		}
		if level := heading_level(rest); level > 0 {
			title := strings.trim_space(rest[level:])
			// Hashes after the words close the heading.
			if bare := strings.trim_right(title, "#"); bare == "" || strings.has_suffix(bare, " ") do title = strings.trim_space(bare)
			append(&out, Block{kind = .Heading, level = level, outlined = top, text = inline_text(r, title)})
			i += 1
			continue
		}
		if rest[0] == '>' {
			inner := make([dynamic]string)
			for i < len(lines) {
				t := strings.trim_left_space(lines[i])
				if t == "" || (t[0] != '>' && starts_block(lines, i)) do break
				if t[0] == '>' do t = t[2:] if strings.has_prefix(t, "> ") else t[1:]
				append(&inner, t)
				i += 1
			}
			append(&out, Block{kind = .Quote, children = read_blocks(r, inner[:])})
			continue
		}
		if marker, _ := list_marker(rest); marker > 0 {
			list: Block
			list, i = read_list(r, lines, i)
			append(&out, list)
			continue
		}
		if is_table(lines, i) {
			first := i
			i += 2
			for i < len(lines) && !starts_block(lines, i) do i += 1
			append(&out, read_table(r, lines[first:i]))
			continue
		}
		if is_html_block(rest) {
			first := i
			if strings.has_prefix(rest, "<!--") {
				for i < len(lines) && !strings.contains(lines[i], "-->") do i += 1
				i = min(i + 1, len(lines))
			} else {
				for i < len(lines) && !is_blank(lines[i]) do i += 1
			}
			append(&out, Block{kind = .Html, text = strings.join(lines[first:i], "\n")})
			continue
		}
		if _, _, is_reference := reference(rest); is_reference {
			i += 1
			continue
		}

		// A paragraph: its lines run together, except after two spaces or a backslash.
		b := strings.builder_make()
		block := Block{kind = .Paragraph}
		for i < len(lines) {
			t := strings.trim_left_space(lines[i])
			if strings.builder_len(b) > 0 {
				// A line of = or - under the words makes them a heading.
				if under := strings.trim_right_space(t); under != "" && (under[0] == '=' || under[0] == '-') && run_length(under, 0) == len(under) {
					block.kind, block.level = .Heading, 1 if under[0] == '=' else 2
					i += 1
					break
				}
				if starts_block(lines, i) do break
			}
			hard := strings.has_suffix(t, "  ") || strings.has_suffix(t, "\\")
			t = strings.trim_right_space(t)
			if hard do t = strings.trim_suffix(t, "\\")
			strings.write_string(&b, t)
			strings.write_byte(&b, '\n' if hard else ' ')
			i += 1
		}
		block.text = inline_text(r, strings.trim_right_space(strings.to_string(b)))
		append(&out, block)
	}
	return out[:]
}

@(private = "file")
unindented :: proc(lines: []string, by: int) -> string {
	b := strings.builder_make()
	for l, i in lines {
		if i > 0 do strings.write_byte(&b, '\n')
		cut := 0
		if strings.has_prefix(l, "\t") && by > 0 do cut = 1
		else do for cut < min(by, len(l)) && l[cut] == ' ' do cut += 1
		strings.write_string(&b, l[cut:])
	}
	return strings.to_string(b)
}

// The list starting at line `start`, and the line after it. A list ends where the marks its items
// have change.
@(private = "file")
read_list :: proc(r: ^Reader, lines: []string, start: int) -> (list: Block, next: int) {
	mark_of :: proc(line: string) -> (mark: u8, marker: int, ordered: bool) {
		t := strings.trim_left_space(line)
		if is_rule(t) do return
		marker, ordered = list_marker(t)
		if marker > 0 do mark = t[marker - 2]
		return
	}
	mark, first_marker, ordered := mark_of(lines[start])
	list = {kind = .List, number = -1}
	if ordered do list.number, _ = strconv.parse_int(strings.trim_left_space(lines[start])[:first_marker - 2])
	items := make([dynamic]Block)
	next = start
	for {
		item := Block{kind = .Item}
		indent := indent_of(lines[next])
		_, marker, _ := mark_of(lines[next])
		body := lines[next][indent + marker:]
		if done, task := task_box(body); task {
			item.task = .Done if done else .Open
			body = body[4:]
		}
		// The item goes on through everything indented under it.
		inner := make([dynamic]string)
		append(&inner, body)
		next += 1
		blank := false
		for next < len(lines) {
			line := lines[next]
			if is_blank(line) {
				blank = true
				append(&inner, "")
				next += 1
				continue
			}
			in_by := indent_of(line)
			if in_by > indent && in_by >= min(indent + 2, indent + marker) {
				if blank && marker_free(inner[:]) do list.loose = true
				append(&inner, line[min(in_by, indent + marker):])
			} else if !blank && !starts_block(lines, next) {
				append(&inner, strings.trim_left_space(line)) // a paragraph carried on without its indent
			} else {
				break
			}
			blank = false
			next += 1
		}
		item.children = read_blocks(r, inner[:])
		append(&items, item)
		if next >= len(lines) do break
		if again, _, _ := mark_of(lines[next]); again != mark do break
		if blank do list.loose = true
	}
	list.children = items[:]
	return

	marker_free :: proc(inner: []string) -> bool {
		for line in inner[1:] {
			if n, _ := list_marker(strings.trim_left_space(line)); n > 0 do return false
		}
		return true
	}
}

@(private = "file")
read_table :: proc(r: ^Reader, lines: []string) -> Block {
	aligns := make([dynamic]f32)
	for dashes in split_cells(lines[1]) {
		left, right := strings.has_prefix(dashes, ":"), strings.has_suffix(dashes, ":")
		append(&aligns, 0.5 if left && right else 1 if right else 0)
	}
	rows := make([dynamic][]string)
	for line, i in lines {
		if i == 1 do continue
		cells := split_cells(line)
		if len(cells) > len(aligns) do cells = cells[:len(aligns)] // cells no column has a head for
		for &c in cells do c = inline_text(r, c)
		append(&rows, cells)
	}
	return {kind = .Table, rows = rows[:], aligns = aligns[:]}
}

// A row's cells, without the outer pipes; `\|` stays inside a cell.
split_cells :: proc(row: string) -> []string {
	r := strings.trim_prefix(strings.trim_space(row), "|")
	out := make([dynamic]string)
	start := 0
	for i in 0 ..< len(r) {
		if r[i] != '|' || (i > 0 && r[i - 1] == '\\') do continue
		append(&out, strings.trim_space(r[start:i]))
		start = i + 1
	}
	if last := strings.trim_space(r[start:]); last != "" do append(&out, last)
	return out[:]
}

// ---- Words ---------------------------------------------------------------------------------

// A block's words with everything `scan_inline` doesn't know rewritten as what it does: addresses
// and references become links, entities the characters they stand for, and HTML tags go.
@(private = "file")
inline_text :: proc(r: ^Reader, s: string, in_link := false) -> string {
	b := strings.builder_make()
	i := 0
	for i < len(s) {
		c := s[i]
		rest := s[i:]
		switch c {
		case '\\':
			n := min(2, len(rest))
			strings.write_string(&b, rest[:n])
			i += n
			continue
		case '`':
			run := run_length(s, i)
			if p := strings.index(rest[run:], rest[:run]); p >= 0 {
				code := rest[run:run + p]
				// A space on either side keeps the ticks inside from closing it; it isn't shown.
				if len(code) > 2 && code[0] == ' ' && code[len(code) - 1] == ' ' && code[1] != '`' && code[len(code) - 2] != '`' do code = code[1:len(code) - 1]
				strings.write_string(&b, rest[:run])
				strings.write_string(&b, code)
				strings.write_string(&b, rest[:run])
				i += 2 * run + p
				continue
			}
			strings.write_string(&b, rest[:run])
			i += run
			continue
		case '<':
			if close := strings.index_byte(rest, '>'); close > 0 && !strings.contains_any(rest[:close], " \n") {
				address := rest[1:close]
				if is_web_address(address) || strings.has_prefix(address, "mailto:") {
					write_link(&b, address, address)
					i += close + 1
					continue
				}
			}
			if tag := html_tag(rest); tag > 0 {
				if r.raw {
					strings.write_byte(&b, RAW_START)
					strings.write_string(&b, rest[:tag])
					strings.write_byte(&b, RAW_END)
				}
				i += tag
				continue
			}
		case '&':
			if semicolon := strings.index_byte(rest, ';'); semicolon > 1 && semicolon < 32 {
				if ch, ok := entity_rune(rest[1:semicolon]); ok {
					write_literal(&b, ch)
					i += semicolon + 1
					continue
				}
			}
		case 'h':
			if !in_link && (i == 0 || !is_word_byte(s[i - 1])) && (strings.has_prefix(rest, "https://") || strings.has_prefix(rest, "http://")) {
				end := 0
				for end < len(rest) && rest[end] > ' ' && rest[end] != '<' do end += 1
				// What ends a sentence isn't part of the address, nor a bracket it doesn't open.
				for end > 0 && (strings.index_byte("?!.,:;*_~'\"", rest[end - 1]) >= 0 || rest[end - 1] == ')' && strings.count(rest[:end], ")") > strings.count(rest[:end], "(")) do end -= 1
				write_link(&b, rest[:end], rest[:end])
				i += end
				continue
			}
		case '!', '[':
			open := 2 if c == '!' else 1
			if c == '!' && !strings.has_prefix(rest, "![") do break
			if text_end, end, ok := link_end(s, i + open); ok {
				strings.write_string(&b, s[i:i + open])
				strings.write_string(&b, s[i + open:text_end] if c == '!' else inline_text(r, s[i + open:text_end], true))
				strings.write_string(&b, s[text_end:end])
				i = end
				continue
			}
			if text, address, n := reference_use(r, rest[open - 1:]); n > 0 {
				strings.write_string(&b, rest[:open])
				strings.write_string(&b, inline_text(r, text, true))
				strings.write_string(&b, "](")
				strings.write_string(&b, address)
				strings.write_byte(&b, ')')
				i += open - 1 + n
				continue
			}
		}
		n := utf8.rune_size(rune_at(s, i)) if c >= utf8.RUNE_SELF else 1
		strings.write_string(&b, rest[:clamp(n, 1, len(rest))])
		i += clamp(n, 1, len(rest))
	}
	return strings.to_string(b)
}

@(private = "file")
write_link :: proc(b: ^strings.Builder, words, address: string) {
	strings.write_byte(b, '[')
	for r in words do write_literal(b, r)
	strings.write_string(b, "](")
	strings.write_string(b, address)
	strings.write_byte(b, ')')
}

// A character that stands for itself, whatever it means in Markdown.
@(private = "file")
write_literal :: proc(b: ^strings.Builder, r: rune) {
	if r < utf8.RUNE_SELF && is_punctuation(u8(r)) do strings.write_byte(b, '\\')
	strings.write_rune(b, r)
}

@(private = "file")
entity_rune :: proc(name: string) -> (r: rune, ok: bool) {
	if name[0] != '#' {
		names, _, found := entity.named_xml_entity_to_rune(name)
		return names[0], found
	}
	code: int
	if len(name) > 2 && (name[1] == 'x' || name[1] == 'X') do code, ok = strconv.parse_int(name[2:], 16)
	else do code, ok = strconv.parse_int(name[1:], 10)
	return rune(code), ok && code > 0 && code <= utf8.MAX_RUNE
}

// `[words][label]`, `[words][]` or `[label]`, where the document says what the label points to.
@(private = "file")
reference_use :: proc(r: ^Reader, s: string) -> (words, address: string, n: int) {
	if len(r.refs) == 0 do return
	close := strings.index_byte(s, ']')
	if close < 2 do return
	words, n = s[1:close], close + 1
	label := words
	if strings.has_prefix(s[n:], "[") {
		if end := strings.index_byte(s[n:], ']'); end > 0 {
			if end > 1 do label = s[n + 1:n + end]
			n += end + 1
		}
	}
	found: bool
	address, found = r.refs[strings.to_lower(label, context.temp_allocator)]
	if !found do n = 0
	return
}
