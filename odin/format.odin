package ding

// Formatting commands: a port of ../src/format.rs. Each is one replacement, so a single undo takes
// it back.

import "core:fmt"
import "core:strings"

Format :: enum {
	Heading_1,
	Heading_2,
	Heading_3,
	Bold,
	Italic,
	Strike,
	Code,
	Link,
	Bullets,
	Numbers,
	Tasks,
	Quote,
	Code_Block,
}

// Replace [lo, hi) with `text`, then select `sel` (anchor, focus) in the new text.
Change :: struct {
	lo, hi: int,
	text:   string,
	sel:    [2]int,
}

doc_apply :: proc(d: ^Document, c: Change) {
	doc_replace(d, c.lo, c.hi, c.text, c.sel)
}

// The change `format` makes to the document, in temporary memory.
format_change :: proc(d: ^Document, format: Format) -> Change {
	context.allocator = context.temp_allocator
	text := doc_text(d)
	lo, hi := doc_sel(d)
	sel := Range{lo, hi}
	c: Change
	switch format {
	case .Bold:
		c = inline_change(text, sel, d.marks, .Strong, "**")
	case .Italic:
		c = inline_change(text, sel, d.marks, .Emphasis, "*")
	case .Strike:
		c = inline_change(text, sel, d.marks, .Strike, "~~")
	case .Code:
		c = inline_change(text, sel, d.marks, .Code, "`")
	case .Link:
		c = link_change(text, sel, d.marks)
	case .Quote:
		c = quote_change(text, sel)
	case .Code_Block:
		c = code_block_change(text, sel, d.marks)
	case .Heading_1, .Heading_2, .Heading_3, .Bullets, .Numbers, .Tasks:
		c = block_change(text, sel, format)
	}
	// Narrowed to the characters that differ.
	prefix, suffix := common_ends(text[c.lo:c.hi], c.text)
	return {c.lo + prefix, c.hi - suffix, c.text[prefix:len(c.text) - suffix], c.sel}
}

// Whether the selection is already formatted this way, for the toolbar to show.
format_active :: proc(d: ^Document, format: Format) -> bool {
	lo, hi := doc_sel(d)
	on :: proc(d: ^Document, kind: Mark_Kind, sel: Range) -> bool {
		_, ok := enclosing(d.marks, kind, sel)
		return ok
	}
	sel := Range{lo, hi}
	#partial switch format {
	case .Bold:
		return on(d, .Strong, sel)
	case .Italic:
		return on(d, .Emphasis, sel)
	case .Strike:
		return on(d, .Strike, sel)
	case .Code:
		return on(d, .Code, sel)
	case .Link:
		return on(d, .Link, sel)
	case .Code_Block:
		return on(d, .Code_Block, sel)
	}
	text := doc_text(d)
	line := line_bounds(text, lo, lo)
	p := parse_line(text[line.lo:line.hi])
	return p.quoted if format == .Quote else prefix_is(p, format)
}

// Ticks or unticks the task box at byte `at`, the way a click on it does.
toggle_task :: proc(d: ^Document, at: int) -> bool {
	for m in d.marks {
		if (m.kind != .Task_Open && m.kind != .Task_Done) || at < m.lo || at >= m.hi do continue
		doc_replace(d, m.lo + 1, m.lo + 2, "x" if m.kind == .Task_Open else " ", {d.anchor, d.focus})
		return true
	}
	return false
}

// ---- Inline --------------------------------------------------------------------------------

// Wraps the selection (or the word at the caret) in `delim`, or unwraps the mark around it.
@(private = "file")
inline_change :: proc(text: string, sel: Range, marks: []Mark, kind: Mark_Kind, delim: string) -> Change {
	if r, ok := enclosing(marks, kind, sel); ok {
		n := len(delim)
		if kind == .Code {
			n = 0
			for r.lo - n > 0 && text[r.lo - n - 1] == '`' do n += 1
		}
		return {r.lo - n, r.hi + n, text[r.lo:r.hi], {clamp(sel.lo, r.lo, r.hi) - n, clamp(sel.hi, r.lo, r.hi) - n}}
	}
	t := format_target(text, sel)
	d := len(delim)
	after := [2]int{sel.lo + d, sel.lo + d} if sel.lo == sel.hi else {t.lo + d, t.hi + d}
	return {t.lo, t.hi, strings.concatenate({delim, text[t.lo:t.hi], delim}), after}
}

// Links the selection or word, selecting the address to type; or unlinks, keeping the text.
@(private = "file")
link_change :: proc(text: string, sel: Range, marks: []Mark) -> Change {
	if r, ok := enclosing(marks, .Link, sel); ok {
		open := 2 if strings.has_suffix(text[:r.lo], "![") else 1
		end := r.hi + strings.index_byte(text[r.hi:], ')') + 1
		return {r.lo - open, end, text[r.lo:r.hi], {clamp(sel.lo, r.lo, r.hi) - open, clamp(sel.hi, r.lo, r.hi) - open}}
	}
	ADDRESS :: "https://"
	t := format_target(text, sel)
	if t.lo == t.hi {
		return {t.lo, t.hi, "[link](" + ADDRESS + ")", {t.lo + 1, t.lo + 1 + len("link")}}
	}
	address := t.hi + 3
	return {t.lo, t.hi, fmt.aprintf("[%s](%s)", text[t.lo:t.hi], ADDRESS), {address, address + len(ADDRESS)}}
}

// The innermost mark of this kind holding the whole selection.
@(private = "file")
enclosing :: proc(marks: []Mark, kind: Mark_Kind, sel: Range) -> (best: Range, ok: bool) {
	for m in marks {
		if m.kind != kind || m.lo > sel.lo || sel.hi > m.hi do continue
		if !ok || m.hi - m.lo < best.hi - best.lo do best, ok = {m.lo, m.hi}, true
	}
	return
}

// The selection without surrounding spaces, or with none, the word at the caret.
@(private = "file")
format_target :: proc(text: string, sel: Range) -> Range {
	if sel.lo != sel.hi {
		s := text[sel.lo:sel.hi]
		lead := len(s) - len(strings.trim_left_space(s))
		trail := len(s) - len(strings.trim_right_space(s))
		return sel if lead == len(s) else {sel.lo + lead, sel.hi - trail}
	}
	w := sel
	for w.lo > 0 && is_word_rune(rune_before(text, w.lo)) do w.lo = prev_rune(text, w.lo)
	for w.hi < len(text) && is_word_rune(rune_at(text, w.hi)) do w.hi = next_rune(text, w.hi)
	// A caret at a word's edge, or in a space, wraps nothing.
	return w if w.lo < sel.lo && sel.lo < w.hi else sel
}

// ---- Blocks --------------------------------------------------------------------------------

Prefix :: enum {
	None,
	Heading,
	Bullet,
	Number,
	Task,
}

LIST_PREFIXES :: bit_set[Prefix]{.Bullet, .Number, .Task}

// A line as `lead` (indent and quote markers), a block prefix, and the words from `body` on.
Line_Parts :: struct {
	lead:   int,
	quoted: bool,
	prefix: Prefix,
	level:  int,
	body:   int,
}

parse_line :: proc(line: string) -> (p: Line_Parts) {
	p.lead = len(line) - len(strings.trim_left_space(line))
	for p.lead < len(line) && line[p.lead] == '>' {
		p.quoted = true
		p.lead += 2 if strings.has_prefix(line[p.lead:], "> ") else 1
	}
	rest := line[p.lead:]
	n := 0
	if level := heading_level(rest); level > 0 {
		p.prefix, p.level, n = .Heading, level, level + 1
	} else if marker, ordered := list_marker(rest); marker > 0 {
		n = marker
		_, boxed := task_box(rest[marker:])
		switch {
		case ordered:
			p.prefix = .Number
		case boxed:
			p.prefix = .Task
			n += 4
		case:
			p.prefix = .Bullet
		}
	}
	p.body = p.lead + n
	return
}

@(private = "file")
prefix_is :: proc(p: Line_Parts, format: Format) -> bool {
	#partial switch format {
	case .Bullets:
		return p.prefix == .Bullet
	case .Numbers:
		return p.prefix == .Number
	case .Tasks:
		return p.prefix == .Task
	case .Heading_1, .Heading_2, .Heading_3:
		return p.prefix == .Heading && p.level == int(format) + 1
	}
	return false
}

// Headings and lists: set on every non-blank line the selection touches, or cleared when they all
// have it already.
@(private = "file")
block_change :: proc(text: string, sel: Range, format: Format) -> Change {
	range := line_bounds(text, sel.lo, sel.hi)
	lines := strings.split(text[range.lo:range.hi], "\n")
	blank :: proc(l: string) -> bool {
		p := parse_line(l)
		return p.prefix == .None && strings.trim_space(l[p.body:]) == ""
	}
	filled, matching := 0, 0
	for l in lines {
		if blank(l) do continue
		filled += 1
		if prefix_is(parse_line(l), format) do matching += 1
	}
	remove := filled > 0 && filled == matching
	number := 0
	fresh := make([]string, len(lines))
	for l, i in lines {
		if blank(l) && len(lines) > 1 {
			fresh[i] = l
			continue
		}
		prefix := ""
		if !remove {
			#partial switch format {
			case .Heading_1, .Heading_2, .Heading_3:
				hashes := "### "
				prefix = hashes[2 - int(format):]
			case .Bullets:
				prefix = "- "
			case .Tasks:
				prefix = "- [ ] "
			case:
				number += 1
				prefix = fmt.aprintf("%d. ", number)
			}
		}
		p := parse_line(l)
		fresh[i] = strings.concatenate({l[:p.lead], prefix, l[p.body:]})
	}
	return replace_lines(range, sel, lines, fresh)
}

// Quotes the lines, or unquotes them one level when they are all quoted.
@(private = "file")
quote_change :: proc(text: string, sel: Range) -> Change {
	range := line_bounds(text, sel.lo, sel.hi)
	lines := strings.split(text[range.lo:range.hi], "\n")
	all_quoted := true
	any_filled := false
	for l in lines {
		t := strings.trim_left_space(l)
		if t == "" do continue
		any_filled = true
		if t[0] != '>' do all_quoted = false
	}
	all_quoted &&= any_filled
	fresh := make([]string, len(lines))
	for l, i in lines {
		rest := strings.trim_left_space(l)
		indent := l[:len(l) - len(rest)]
		if all_quoted {
			cut := 2 if strings.has_prefix(rest, "> ") else 1 if strings.has_prefix(rest, ">") else 0
			fresh[i] = strings.concatenate({indent, rest[cut:]})
		} else if rest != "" || len(lines) == 1 {
			fresh[i] = strings.concatenate({indent, "> ", rest})
		} else {
			fresh[i] = l
		}
	}
	return replace_lines(range, sel, lines, fresh)
}

// Fences the lines as a code block, or removes the fences of the block the caret is in.
@(private = "file")
code_block_change :: proc(text: string, sel: Range, marks: []Mark) -> Change {
	if r, ok := enclosing(marks, .Code_Block, sel); ok {
		block := text[r.lo:r.hi]
		nl := strings.index_byte(block, '\n')
		open := len(block) if nl < 0 else nl + 1
		close := len(block)
		if last := strings.last_index_byte(block, '\n'); last + 1 > open && is_fence(strings.trim_left_space(block[last + 1:])) {
			close = last
		} else if last + 1 == open && is_fence(strings.trim_left_space(block[open:])) {
			close = open // an empty block: only its two fences
		}
		inner := block[open:close]
		inside :: proc(at: int, r: Range, open, inner: int) -> int {
			return min(r.lo + max(at - r.lo - open, 0), r.lo + inner)
		}
		return {r.lo, r.hi, inner, {inside(sel.lo, r, open, len(inner)), inside(sel.hi, r, open, len(inner))}}
	}
	range := line_bounds(text, sel.lo, sel.hi)
	inner := text[range.lo:range.hi]
	after := [2]int{sel.lo + 4, sel.lo + 4} if sel.lo == sel.hi else {range.lo + 4, range.lo + 4 + len(inner)}
	return {range.lo, range.hi, strings.concatenate({"```\n", inner, "\n```"}), after}
}

// Replaces `old` lines with `fresh` ones. A caret keeps its place in its words; a selection grows
// to cover the changed lines.
replace_lines :: proc(range: Range, sel: Range, old, fresh: []string) -> Change {
	text := strings.join(fresh, "\n")
	end := range.lo + len(text)
	if sel.lo != sel.hi do return {range.lo, range.hi, text, {range.lo, end}}
	old_at, new_at := range.lo, range.lo
	for o, i in old {
		if sel.lo <= old_at + len(o) {
			// What follows the prefix keeps its distance from the line's end.
			from_end := min(old_at + len(o) - sel.lo, len(o) - parse_line(o).body)
			caret := new_at + len(fresh[i]) - from_end
			return {range.lo, range.hi, text, {caret, caret}}
		}
		old_at += len(o) + 1
		new_at += len(fresh[i]) + 1
	}
	return {range.lo, range.hi, text, {end, end}}
}
