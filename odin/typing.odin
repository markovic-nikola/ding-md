package ding

// Help while typing: a port of ../src/typing.rs. Lists and quotes carry on at Return; Tab indents
// list items and moves between table cells, keeping the columns lined up; a link pasted over words
// links them; and pictures go in as Markdown. Each is one replacement, so one undo takes it back.

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"

// ---- Return --------------------------------------------------------------------------------

// Return inside a list item or quote: the next line starts with the same marker (the next number,
// an unticked box). On an empty item, Return ends the list instead: a nested item steps out a
// level, a top one loses its marker.
return_change :: proc(d: ^Document) -> (c: Change, ok: bool) {
	context.allocator = context.temp_allocator
	if d.anchor != d.focus do return
	text, at := doc_text(d), d.focus
	line := line_bounds(text, at, at)
	words := text[line.lo:line.hi]
	p := parse_line(words)
	listed := p.prefix in LIST_PREFIXES
	if !(listed || p.quoted && p.prefix == .None) || at < line.lo + p.body do return
	if strings.trim_space(words[p.body:]) == "" {
		cut := p.body
		if indent := indent_of(words); indent > 0 && listed do cut = min(indent, list_width(words))
		end := line.hi - cut
		return {line.lo, line.lo + cut, "", {end, end}}, true
	}
	before, item := words[:p.lead], words[p.lead:p.body]
	next := words[:p.body]
	#partial switch p.prefix {
	case .Number:
		digits := count_digits(item)
		n, _ := strconv.parse_int(item[:digits], 10)
		next = fmt.aprintf("%s%d%s", before, n + 1, item[digits:])
	case .Task:
		next = strings.concatenate({before, item[:len(item) - 4], "[ ] "})
	}
	end := at + 1 + len(next)
	return {at, at, strings.concatenate({"\n", next}), {end, end}}, true
}

@(private = "file")
indent_of :: proc(line: string) -> int {
	return len(line) - len(strings.trim_left(line, " "))
}

// How far a nested item of `line` steps in: the width of its list marker.
@(private = "file")
list_width :: proc(line: string) -> int {
	n, _ := list_marker(strings.trim_left_space(line))
	return n if n > 0 else 2
}

// ---- Tab -----------------------------------------------------------------------------------

// Tab (or Shift+Tab, `back`): in a table, to the next (or previous) cell, lining the columns up
// first; on list items, in (or out) a level, counting numbered items again. Elsewhere, nothing.
tab_change :: proc(d: ^Document, back: bool) -> (c: Change, ok: bool) {
	context.allocator = context.temp_allocator
	if c, ok = table_change(d, back); ok do return
	text := doc_text(d)
	lo, hi := doc_sel(d)
	sel := Range{lo, hi}
	range := line_bounds(text, lo, hi)
	lines := strings.split(text[range.lo:range.hi], "\n")
	for l in lines {
		if parse_line(l).prefix not_in LIST_PREFIXES do return
	}
	levels: map[int]bool // the levels items left and joined, which count again
	moved := make([]string, len(lines))
	changed := false
	for l, i in lines {
		step := list_width(l)
		moved[i] = l[min(indent_of(l), step):] if back else strings.concatenate({strings.repeat(" ", step), l})
		changed ||= len(moved[i]) != len(l)
		levels[indent_of(l)] = true
		levels[indent_of(moved[i])] = true
	}
	if !changed do return {lo, lo, "", {d.anchor, d.focus}}, true

	rest := list_rest(text, range.hi)
	old := strings.split(text[range.lo:rest], "\n")
	above := strings.split(text[:range.lo], "\n")
	all := make([dynamic]string)
	append(&all, ..above[:len(above) - 1])
	kept := len(all)
	for l, i in old {
		line := moved[i] if i < len(moved) else l
		append(&all, renumbered(all[:], line) if levels[indent_of(line)] else line)
	}
	return replace_lines({range.lo, rest}, sel, old, all[kept:]), true
}

// Where the list that ends a line at `end` stops: after its last item or the lines that carry one
// on (indented ones, and blank lines between items).
@(private = "file")
list_rest :: proc(text: string, end: int) -> int {
	rest, at := end, end
	for at < len(text) {
		line := line_bounds(text, at + 1, at + 1)
		words := text[line.lo:line.hi]
		blank := strings.trim_space(words) == ""
		if parse_line(words).prefix in LIST_PREFIXES || (!blank && indent_of(words) > 0) {
			rest = line.hi
		} else if !blank {
			break
		}
		at = line.hi
	}
	return rest
}

// A numbered item with the number it has after the lines `above`: one more than the item before it
// at its level, or 1 when it starts that level.
@(private = "file")
renumbered :: proc(above: []string, line: string) -> string {
	p := parse_line(line)
	if p.prefix != .Number do return line
	level, n := indent_of(line), 1
	#reverse for prev in above {
		if strings.trim_space(prev) == "" || indent_of(prev) > level do continue
		q := parse_line(prev)
		if indent_of(prev) == level && q.prefix == .Number {
			item := prev[q.lead:]
			m, _ := strconv.parse_int(item[:count_digits(item)], 10)
			n = m + 1
		}
		break
	}
	digits := count_digits(line[p.lead:])
	return fmt.aprintf("%s%d%s", line[:p.lead], n, line[p.lead + digits:])
}

// ---- Tables --------------------------------------------------------------------------------

// A table's rows: the lines starting with `|` around byte `at`.
@(private = "file")
table_around :: proc(text: string, at: int) -> (r: Range, ok: bool) {
	is_row :: proc(text: string, line: Range) -> bool {
		return strings.has_prefix(strings.trim_left_space(text[line.lo:line.hi]), "|")
	}
	r = line_bounds(text, at, at)
	if !is_row(text, r) do return
	for r.lo > 0 {
		above := line_bounds(text, r.lo - 1, r.lo - 1)
		if !is_row(text, above) do break
		r.lo = above.lo
	}
	for r.hi < len(text) {
		below := line_bounds(text, r.hi + 1, r.hi + 1)
		if !is_row(text, below) do break
		r.hi = below.hi
	}
	return r, true
}

// A row's cells, without the outer pipes; `\|` stays inside a cell.
table_cells :: proc(row: string) -> []string {
	inner := strings.trim_prefix(strings.trim_space(row), "|")
	if strings.has_suffix(inner, "|") && !strings.has_suffix(inner, "\\|") do inner = inner[:len(inner) - 1]
	out := make([dynamic]string)
	start := 0
	for i := 0; i < len(inner); i += 1 {
		switch inner[i] {
		case '\\':
			if i + 1 < len(inner) && inner[i + 1] == '|' do i += 1
		case '|':
			append(&out, strings.trim_space(inner[start:i]))
			start = i + 1
		}
	}
	append(&out, strings.trim_space(inner[start:]))
	return out[:]
}

@(private = "file")
is_delimiter :: proc(cells: []string) -> bool {
	for c in cells {
		if !strings.contains(c, "-") || strings.trim_left(c, "-:") != "" do return false
	}
	return true
}

// Tab in a table: line the columns up, then select the next cell's words (a new row after the last
// cell). Shift+Tab goes back; the delimiter row is skipped both ways.
@(private = "file")
table_change :: proc(d: ^Document, back: bool) -> (c: Change, ok: bool) {
	text := doc_text(d)
	caret, _ := doc_sel(d)
	range := table_around(text, caret) or_return
	rows := make([dynamic][]string)
	columns, row, col := 1, 0, 0
	at := range.lo
	for line in strings.split(text[range.lo:range.hi], "\n") {
		if at <= caret {
			row = len(rows)
			before := strings.trim_prefix(strings.trim_left_space(line[:min(caret - at, len(line))]), "|")
			col = strings.count(before, "|")
		}
		at += len(line) + 1
		append(&rows, table_cells(line))
		columns = max(columns, len(rows[len(rows) - 1]))
	}

	order := make([dynamic][2]int) // every cell but the delimiter's, by row and column
	here := 0
	for r, i in rows {
		if is_delimiter(r) do continue
		for j in 0 ..< columns {
			if i == row && j == min(col, columns - 1) do here = len(order)
			append(&order, [2]int{i, j})
		}
	}
	if len(order) == 0 do return // only a delimiter row so far
	target: [2]int
	switch {
	case back:
		target = order[max(here - 1, 0)]
	case here + 1 < len(order):
		target = order[here + 1]
	case:
		target = {len(rows), 0}
		append(&rows, make([]string, columns))
	}

	// Every column as wide as its widest cell.
	widths := make([]int, columns)
	for &w, j in widths {
		w = 3
		for r in rows do if j < len(r) && !is_delimiter(r) do w = max(w, utf8.rune_count_in_string(r[j]))
	}
	b := strings.builder_make()
	for r, i in rows {
		if i > 0 do strings.write_byte(&b, '\n')
		strings.write_byte(&b, '|')
		for w, j in widths {
			cell := r[j] if j < len(r) else ""
			strings.write_byte(&b, ' ')
			if target == {i, j} do c.sel = range.lo + strings.builder_len(b) + [2]int{0, len(cell)}
			if is_delimiter(r) {
				left, right := strings.has_prefix(cell, ":"), len(cell) > 1 && strings.has_suffix(cell, ":")
				if left do strings.write_byte(&b, ':')
				for _ in int(left) + int(right) ..< w do strings.write_byte(&b, '-')
				if right do strings.write_byte(&b, ':')
			} else {
				strings.write_string(&b, cell)
				for _ in utf8.rune_count_in_string(cell) ..< w do strings.write_byte(&b, ' ')
			}
			strings.write_string(&b, " |")
		}
	}
	c.lo, c.hi, c.text = range.lo, range.hi, strings.to_string(b)
	return c, true
}

// ---- Paste ---------------------------------------------------------------------------------

// A web address pasted over words on one line makes them a link to it.
paste_link_change :: proc(d: ^Document, pasted: string) -> (c: Change, ok: bool) {
	url := strings.trim_space(pasted)
	lo, hi := doc_sel(d)
	words := doc_text(d)[lo:hi]
	if !is_web_address(url) || words == "" || strings.contains(words, "\n") do return
	link := fmt.tprintf("[%s](%s)", words, url)
	end := lo + len(link)
	return {lo, hi, link, {end, end}}, true
}

is_web_address :: proc(s: string) -> bool {
	known := strings.has_prefix(s, "https://") || strings.has_prefix(s, "http://") || strings.has_prefix(s, "mailto:")
	return known && strings.index_proc(s, unicode.is_space) < 0
}

// ---- Pictures ------------------------------------------------------------------------------

IMAGE_EXTENSIONS :: []string{".png", ".jpg", ".jpeg", ".gif", ".webp", ".svg", ".bmp"}

has_extension :: proc(path: string, extensions: []string) -> bool {
	for e in extensions do if strings.equal_fold(filepath.ext(path), e) do return true
	return false
}

is_image :: proc(path: string) -> bool {
	return has_extension(path, IMAGE_EXTENSIONS)
}

// Puts `markup` (one image or more) on lines of its own at the caret.
insert_block :: proc(d: ^Document, markup: string) -> Change {
	text := doc_text(d)
	lo, hi := doc_sel(d)
	before := "" if lo == 0 || text[lo - 1] == '\n' else "\n"
	after := "" if hi == len(text) || text[hi] == '\n' else "\n"
	caret := lo + len(before) + len(markup)
	return {lo, hi, strings.concatenate({before, markup, after}, context.temp_allocator), {caret, caret}}
}

// `![alt](path)`, with the path in `<…>` when it has spaces.
image_markup :: proc(alt, path: string) -> string {
	return fmt.tprintf("![%s](<%s>)" if strings.contains(path, " ") else "![%s](%s)", alt, path)
}

// The path to write for `image` in a document in `dir`: relative when it's inside `dir`.
link_path :: proc(dir, image: string) -> string {
	if dir != "" && strings.has_prefix(image, dir) {
		rest := image[len(dir):]
		if strings.has_prefix(rest, "/") do return rest[1:]
		if strings.has_suffix(dir, "/") do return rest
	}
	return image
}

// A path in `dir` not taken yet: `stem.ext`, else `stem-2.ext`, `stem-3.ext`…
free_name :: proc(dir, stem, ext: string) -> string {
	path := fmt.tprintf("%s/%s%s", dir, stem, ext)
	for n := 2; os.exists(path); n += 1 do path = fmt.tprintf("%s/%s-%d%s", dir, stem, n, ext)
	return path
}
