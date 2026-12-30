package ding

// Finds Markdown's syntax and what it means in the source: a port of ../src/marks.rs. Write mode
// draws the syntax in graphite; Live mode and the preview hide it and style the words.
//
// A deliberately small, line-based pass. A mark it misses just stays as plain text.

import "core:strings"
import "core:unicode/utf8"

Mark_Kind :: enum u8 {
	Syntax, // `#`, `**`, backticks, link brackets and targets
	Syntax_Line, // a whole line of syntax: a code fence, a table's delimiter row
	// Syntax that Live mode draws as a symbol instead of hiding:
	Bullet,
	Task_Open,
	Task_Done,
	Quote,
	Rule,
	Keep, // stays visible but recedes: table pipes, `1.` before an item
	// Words, and how they read:
	Heading,
	Strong,
	Emphasis,
	Strike,
	Code,
	Link,
	Code_Block, // a fenced block, fences included
	Mono, // a line of a code block or table
	Table_Head,
	Image,
}

SYNTAX_KINDS :: bit_set[Mark_Kind]{.Syntax, .Syntax_Line, .Bullet, .Task_Open, .Task_Done, .Quote, .Rule, .Keep}

Mark :: struct {
	lo, hi: int,
	kind:   Mark_Kind,
	level:  u8, // headings only, 1 to 6
}

Range :: struct {
	lo, hi: int,
}

// Every mark in `text`, in the order found.
scan :: proc(text: string, allocator := context.allocator) -> []Mark {
	out := make([dynamic]Mark, allocator)
	fence := -1
	table_row := Range{-1, -1} // the last line, while it was a table row
	start := 0
	for start < len(text) {
		nl := strings.index_byte(text[start:], '\n')
		next := len(text) if nl < 0 else start + nl + 1
		line := strings.trim_right(text[start:next], "\r\n")
		rest := strings.trim_left_space(line)
		in_table := fence < 0 && strings.has_prefix(rest, "|")
		delimiter := in_table && is_table_delimiter(rest)
		if delimiter && table_row.lo >= 0 {
			append(&out, Mark{table_row.lo, table_row.hi, .Table_Head, 0})
		}
		table_row = {start, start + len(line)} if in_table && !delimiter else {-1, -1}
		scan_line(line, start, &fence, &out)
		start = next
	}
	if fence >= 0 {
		append(&out, Mark{fence, len(text), .Code_Block, 0})
	}
	return out[:]
}

@(private = "file")
scan_line :: proc(line: string, at: int, fence: ^int, out: ^[dynamic]Mark) {
	rest := strings.trim_left_space(line)
	indent := len(line) - len(rest)
	end := at + len(line)

	if is_fence(rest) {
		append(out, Mark{at, end, .Syntax_Line, 0})
		if fence^ >= 0 {
			append(out, Mark{fence^, end, .Code_Block, 0})
			fence^ = -1
		} else {
			fence^ = at
		}
		return
	}
	if fence^ >= 0 {
		if line != "" do append(out, Mark{at, end, .Mono, 0})
		return
	}
	if rest == "" do return
	if is_rule(rest) {
		append(out, Mark{at, end, .Rule, 0})
		return
	}
	if level := heading_level(rest); level > 0 {
		words := at + indent + level + 1
		append(out, Mark{at + indent, words, .Syntax, 0})
		append(out, Mark{words, end, .Heading, u8(level)})
		scan_inline(line[words - at:], words, out)
		return
	}
	if rest[0] == '|' {
		if is_table_delimiter(rest) {
			append(out, Mark{at, end, .Syntax_Line, 0})
			return
		}
		append(out, Mark{at, end, .Mono, 0})
		for i in 0 ..< len(line) {
			if line[i] == '|' do append(out, Mark{at + i, at + i + 1, .Keep, 0})
		}
		scan_inline(line, at, out)
		return
	}

	// Block quotes, then list markers and task boxes, may stack: "> - [ ] item".
	pos := indent
	for {
		r := line[pos:]
		step := 0
		kind: Mark_Kind
		if strings.has_prefix(r, "> ") || r == ">" {
			step, kind = min(len(r), 2), .Quote
		} else if n, ordered := list_marker(r); n > 0 {
			step = n
			_, boxed := task_box(r[n:])
			// A task's box stands in for its bullet.
			kind = .Keep if ordered else .Syntax if boxed else .Bullet
		} else if done, ok := task_box(r); ok {
			step, kind = 4, .Task_Done if done else .Task_Open
		} else {
			break
		}
		append(out, Mark{at + pos, at + pos + step, kind, 0})
		pos += step
	}
	scan_inline(line[pos:], at + pos, out)
}

is_fence :: proc(s: string) -> bool {
	return strings.has_prefix(s, "```") || strings.has_prefix(s, "~~~")
}

// A thematic break: ---, ***, ___
is_rule :: proc(s: string) -> bool {
	mark: u8
	count := 0
	for i in 0 ..< len(s) {
		switch s[i] {
		case ' ', '\t':
		case '-', '*', '_':
			if mark != 0 && s[i] != mark do return false
			mark = s[i]
			count += 1
		case:
			return false
		}
	}
	return count >= 3
}

// 1 to 6 for a heading's line, otherwise 0.
heading_level :: proc(s: string) -> int {
	n := run_length(s, 0)
	return n if len(s) > n && s[0] == '#' && n <= 6 && s[n] == ' ' else 0
}

// A table's delimiter row, such as `| --- | :-: |`.
is_table_delimiter :: proc(row: string) -> bool {
	dash := false
	for i in 0 ..< len(row) {
		switch row[i] {
		case '-':
			dash = true
		case '|', ':', ' ':
		case:
			return false
		}
	}
	return dash
}

// The marker's length with its space (0 for none), and whether it is a number.
list_marker :: proc(r: string) -> (n: int, ordered: bool) {
	if len(r) >= 2 && (r[0] == '-' || r[0] == '*' || r[0] == '+') && r[1] == ' ' do return 2, false
	digits := count_digits(r)
	if digits >= 1 && digits <= 9 && len(r) > digits + 1 && (r[digits] == '.' || r[digits] == ')') && r[digits + 1] == ' ' {
		return digits + 2, true
	}
	return 0, false
}

count_digits :: proc(s: string) -> (n: int) {
	for n < len(s) && s[n] >= '0' && s[n] <= '9' do n += 1
	return
}

// `[ ] ` or `[x] `, and whether it is ticked.
task_box :: proc(r: string) -> (done: bool, ok: bool) {
	if len(r) < 4 do return
	switch r[:4] {
	case "[ ] ":
		return false, true
	case "[x] ", "[X] ":
		return true, true
	}
	return
}

// How many times the byte at `i` repeats from there.
run_length :: proc(s: string, i: int) -> (n: int) {
	for i + n < len(s) && s[i + n] == s[i] do n += 1
	return
}

// Code spans, emphasis, strikethrough and links within one line. Only paired syntax counts: a
// lone `*` or `[` is just a character. `escapes` hides the backslash of `\*`, for the preview.
scan_inline :: proc(s: string, at: int, out: ^[dynamic]Mark, escapes := false) {
	i := 0
	for i < len(s) {
		c := s[i]
		run := run_length(s, i)
		next := -1
		switch c {
		case '\\':
			if escapes && i + 1 < len(s) && is_punctuation(s[i + 1]) {
				append(out, Mark{at + i, at + i + 1, .Syntax, 0})
				next = i + 2
			}
		case '`':
			if p := strings.index(s[i + run:], s[i:i + run]); p >= 0 {
				close := i + run + p
				append(out, Mark{at + i, at + i + run, .Syntax, 0})
				append(out, Mark{at + i + run, at + close, .Code, 0})
				append(out, Mark{at + close, at + close + run, .Syntax, 0})
				next = close + run
			}
		case '*', '_', '~':
			// `_` only opens at a word start, so snake_case stays as written.
			opens := c != '_' || i == 0 || !is_word_byte(s[i - 1])
			n := min(run, 3)
			if c == '~' do opens = n == 2
			// The preview reads "2 * 3" as it stands: a mark opens against its word.
			if escapes && i + run < len(s) && s[i + run] == ' ' do opens = false
			close := closing_run(s, i + run, c, n, escapes) if opens else -1
			if close >= 0 {
				kind: Mark_Kind = .Strike if c == '~' else .Emphasis if n == 1 else .Strong
				append(out, Mark{at + i, at + i + n, .Syntax, 0})
				append(out, Mark{at + i + n, at + close, kind, 0})
				if n == 3 do append(out, Mark{at + i + n, at + close, .Emphasis, 0})
				scan_inline(s[i + n:close], at + i + n, out, escapes)
				append(out, Mark{at + close, at + close + n, .Syntax, 0})
				next = close + n
			}
		case '[', '!':
			if c == '!' && !(i + 1 < len(s) && s[i + 1] == '[') do break
			open := 2 if c == '!' else 1
			if text_end, end, ok := link_end(s, i + open); ok {
				if c == '!' do append(out, Mark{at + i, at + end, .Image, 0})
				append(out, Mark{at + i, at + i + open, .Syntax, 0})
				append(out, Mark{at + i + open, at + text_end, .Link, 0})
				scan_inline(s[i + open:text_end], at + i + open, out, escapes)
				append(out, Mark{at + text_end, at + end, .Syntax, 0})
				next = end
			}
		}
		if next < 0 do next = i + (run if c < utf8.RUNE_SELF else 1)
		i = next
		for i < len(s) && !utf8.rune_start(s[i]) do i += 1
	}
}

is_word_byte :: proc(c: u8) -> bool {
	switch c {
	case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9':
		return true
	}
	return false
}

is_punctuation :: proc(c: u8) -> bool {
	switch c {
	case '!' ..= '/', ':' ..= '@', '[' ..= '`', '{' ..= '~':
		return true
	}
	return false
}

// The start of the next run of exactly `n` `c`s after `from`, with something between.
@(private = "file")
closing_run :: proc(s: string, from: int, c: u8, n: int, escapes: bool) -> int {
	j := from
	for j < len(s) {
		if escapes && s[j] == '\\' {
			j += 2
			continue
		}
		if s[j] != c {
			j += 1
			continue
		}
		run := run_length(s, j)
		if run == n && j > from && !(escapes && s[j - 1] == ' ') do return j
		j += run
	}
	return -1
}

// For `text](target)` starting at `from`: the offsets of `]` and just past `)`. Brackets inside the
// text pair up first, so a badge, `[![alt](picture)](target)`, is one link around a picture.
link_end :: proc(s: string, from: int) -> (text_end, end: int, ok: bool) {
	depth := 0
	text_end = from
	find: for text_end < len(s) {
		switch s[text_end] {
		case '\\':
			text_end += 1
		case '[':
			depth += 1
		case ']':
			if depth == 0 do break find
			depth -= 1
		}
		text_end += 1
	}
	if text_end == from || !strings.has_prefix(s[min(text_end, len(s)):], "](") do return
	q := strings.index_byte(s[text_end + 2:], ')')
	if q < 0 do return
	return text_end, text_end + 2 + q + 1, true
}

// ---- Headings ------------------------------------------------------------------------------

Heading :: struct {
	level: u8,
	title: string,
	line:  int, // the first byte of its line
	words: int, // where its words start, after the `#`s
}

headings :: proc(text: string, marks: []Mark, allocator := context.temp_allocator) -> []Heading {
	out := make([dynamic]Heading, allocator)
	for m in marks {
		if m.kind != .Heading do continue
		title := strings.trim_space(strings.trim_right(strings.trim_space(text[m.lo:m.hi]), "#"))
		append(&out, Heading{m.level, title, line_start(text, m.lo), m.lo})
	}
	return out[:]
}

// The heading whose section holds byte `at`, or -1.
current_heading :: proc(hs: []Heading, at: int) -> int {
	#reverse for h, i in hs {
		if h.line <= at do return i
	}
	return -1
}

// ---- Lines ---------------------------------------------------------------------------------

line_start :: proc(text: string, at: int) -> int {
	return strings.last_index_byte(text[:at], '\n') + 1
}

line_end :: proc(text: string, at: int) -> int {
	i := strings.index_byte(text[at:], '\n')
	return len(text) if i < 0 else at + i
}

// The whole lines from `a` to `b`, line breaks excluded; a selection ending at the start of a line
// leaves that line out.
line_bounds :: proc(text: string, a, b: int) -> Range {
	b := b
	if b > a && text[b - 1] == '\n' do b -= 1
	return {line_start(text, a), line_end(text, b)}
}

// The paragraph holding byte `at`, for focus mode: its lines out to the blank lines around it.
paragraph :: proc(text: string, at: int) -> Range {
	blank :: proc(s: string) -> bool {return strings.trim_space(s) == ""}
	r := Range{line_start(text, at), line_end(text, at)}
	if blank(text[r.lo:r.hi]) do return r
	for r.lo > 0 {
		above := line_start(text, r.lo - 1)
		if blank(text[above:r.lo - 1]) do break
		r.lo = above
	}
	for r.hi < len(text) {
		below := line_end(text, r.hi + 1)
		if blank(text[r.hi + 1:below]) do break
		r.hi = below
	}
	return r
}
