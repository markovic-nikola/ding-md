//! Formatting commands for the toolbar and shortcuts: Markdown syntax added around the
//! selection, or removed when it is already there. Each command is one replacement, so a
//! single undo takes it back.

use std::ops::Range;

use crate::marks::{self, Mark, Symbol};

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Format {
    Bold,
    Italic,
    Strike,
    Code,
    Link,
    Heading(u8),
    Bullets,
    Numbers,
    Tasks,
    Quote,
    CodeBlock,
}

/// Replace `range` with `text`, then select `select` (anchor, focus) in the new text.
#[derive(Debug, PartialEq, Eq)]
pub struct Change {
    pub range: Range<usize>,
    pub text: String,
    pub select: (usize, usize),
}

/// The change `format` makes to `text` with the selection `sel` (ordered byte offsets).
pub fn apply(text: &str, sel: (usize, usize), marks: &[(Range<usize>, Mark)], format: Format) -> Change {
    let change = match format {
        Format::Bold => inline(text, sel, marks, Mark::Strong, "**"),
        Format::Italic => inline(text, sel, marks, Mark::Emphasis, "*"),
        Format::Strike => inline(text, sel, marks, Mark::Strike, "~~"),
        Format::Code => inline(text, sel, marks, Mark::Code, "`"),
        Format::Link => link(text, sel, marks),
        Format::Quote => quote(text, sel),
        Format::CodeBlock => code_block(text, sel, marks),
        Format::Heading(_) | Format::Bullets | Format::Numbers | Format::Tasks => block(text, sel, format),
    };
    tighten(text, change)
}

/// Narrows a change to the characters that differ, so undo selects only what formatting
/// added or removed: `## ` rather than the whole line.
fn tighten(text: &str, c: Change) -> Change {
    let (old, new) = (&text[c.range.clone()], c.text.as_str());
    let prefix = old.chars().zip(new.chars()).take_while(|(a, b)| a == b).map(|(a, _)| a.len_utf8()).sum::<usize>();
    let (old, new) = (&old[prefix..], &new[prefix..]);
    let suffix = old.chars().rev().zip(new.chars().rev()).take_while(|(a, b)| a == b).map(|(a, _)| a.len_utf8()).sum::<usize>();
    let start = c.range.start + prefix;
    Change { range: start..c.range.end - suffix, text: new[..new.len() - suffix].to_string(), select: c.select }
}

/// Whether the selection is already formatted this way, for the toolbar to show.
pub fn active(text: &str, sel: (usize, usize), marks: &[(Range<usize>, Mark)], format: Format) -> bool {
    let line = parse(&text[line_bounds(text, sel.0, sel.0)]);
    match format {
        Format::Bold => enclosing(marks, Mark::Strong, sel).is_some(),
        Format::Italic => enclosing(marks, Mark::Emphasis, sel).is_some(),
        Format::Strike => enclosing(marks, Mark::Strike, sel).is_some(),
        Format::Code => enclosing(marks, Mark::Code, sel).is_some(),
        Format::Link => enclosing(marks, Mark::Link, sel).is_some(),
        Format::CodeBlock => enclosing(marks, Mark::CodeBlock, sel).is_some(),
        Format::Quote => line.quoted,
        _ => line.prefix.is(format),
    }
}

/// Ticks or unticks the task box at byte `at`, the way a click on it does.
pub fn toggle_task(marks: &[(Range<usize>, Mark)], at: usize) -> Option<Change> {
    let (r, done) = marks.iter().find_map(|(r, m)| match m {
        Mark::Symbol(Symbol::Task(done)) if r.contains(&at) => Some((r.clone(), *done)),
        _ => None,
    })?;
    Some(Change { range: r.start + 1..r.start + 2, text: if done { " " } else { "x" }.into(), select: (0, 0) })
}

// ---- Inline ------------------------------------------------------------------------------------

/// Wraps the selection (or the word at the caret) in `delim`, or unwraps the mark around it.
fn inline(text: &str, sel: (usize, usize), marks: &[(Range<usize>, Mark)], mark: Mark, delim: &str) -> Change {
    if let Some(r) = enclosing(marks, mark, sel) {
        let n = match mark {
            Mark::Code => text[..r.start].bytes().rev().take_while(|&b| b == b'`').count(),
            _ => delim.len(),
        };
        let inside = |i: usize| i.clamp(r.start, r.end) - n;
        return Change { range: r.start - n..r.end + n, text: text[r.clone()].to_string(), select: (inside(sel.0), inside(sel.1)) };
    }
    let (a, b) = target(text, sel);
    let d = delim.len();
    let select = if sel.0 == sel.1 { (sel.0 + d, sel.0 + d) } else { (a + d, b + d) };
    Change { range: a..b, text: format!("{delim}{}{delim}", &text[a..b]), select }
}

/// Links the selection or word, selecting the address to type; or unlinks, keeping the text.
fn link(text: &str, sel: (usize, usize), marks: &[(Range<usize>, Mark)]) -> Change {
    if let Some(r) = enclosing(marks, Mark::Link, sel) {
        let open = if text[..r.start].ends_with("![") { 2 } else { 1 };
        let end = r.end + text[r.end..].find(')').map_or(0, |i| i + 1);
        let inside = |i: usize| i.clamp(r.start, r.end) - open;
        return Change { range: r.start - open..end, text: text[r.clone()].to_string(), select: (inside(sel.0), inside(sel.1)) };
    }
    const ADDRESS: &str = "https://";
    let (a, b) = target(text, sel);
    if a == b {
        let words = "link";
        return Change { range: a..b, text: format!("[{words}]({ADDRESS})"), select: (a + 1, a + 1 + words.len()) };
    }
    let address = b + 3;
    Change { range: a..b, text: format!("[{}]({ADDRESS})", &text[a..b]), select: (address, address + ADDRESS.len()) }
}

/// The innermost `mark` holding the whole selection.
fn enclosing(marks: &[(Range<usize>, Mark)], mark: Mark, (a, b): (usize, usize)) -> Option<Range<usize>> {
    marks.iter().filter(|(r, m)| *m == mark && r.start <= a && b <= r.end).map(|(r, _)| r.clone()).min_by_key(|r| r.len())
}

/// The selection without surrounding spaces, or with none, the word at the caret.
fn target(text: &str, (a, b): (usize, usize)) -> (usize, usize) {
    if a != b {
        let s = &text[a..b];
        let lead = s.len() - s.trim_start().len();
        let trail = s.len() - s.trim_end().len();
        return if lead == s.len() { (a, b) } else { (a + lead, b - trail) };
    }
    let word = |c: char| c.is_alphanumeric() || c == '_' || c == '\'';
    let start = text[..a].char_indices().rev().take_while(|&(_, c)| word(c)).last().map_or(a, |(i, _)| i);
    let end = text[a..].char_indices().find(|&(_, c)| !word(c)).map_or(text.len(), |(i, _)| a + i);
    // A caret at a word's edge, or in a space, wraps nothing.
    if start < a && a < end { (start, end) } else { (a, a) }
}

// ---- Blocks ------------------------------------------------------------------------------------

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Prefix {
    None,
    Heading(u8),
    Bullet,
    Number,
    Task,
}

impl Prefix {
    fn is(self, format: Format) -> bool {
        matches!(
            (self, format),
            (Prefix::Bullet, Format::Bullets) | (Prefix::Number, Format::Numbers) | (Prefix::Task, Format::Tasks)
        ) || matches!((self, format), (Prefix::Heading(a), Format::Heading(b)) if a == b)
    }
}

/// A line as `lead` (indent and quote markers), a block `prefix`, and the words.
struct Line {
    lead: usize,
    quoted: bool,
    prefix: Prefix,
    /// Where the words start, after the prefix.
    body: usize,
}

fn parse(line: &str) -> Line {
    let mut lead = line.len() - line.trim_start().len();
    let mut quoted = false;
    while line[lead..].starts_with('>') {
        quoted = true;
        lead += if line[lead..].starts_with("> ") { 2 } else { 1 };
    }
    let rest = &line[lead..];
    let hashes = rest.bytes().take_while(|&b| b == b'#').count();
    let (prefix, len) = if (1..=6).contains(&hashes) && rest[hashes..].starts_with(' ') {
        (Prefix::Heading(hashes as u8), hashes + 1)
    } else if let Some((n, ordered)) = marks::list_marker(rest) {
        match (ordered, marks::task_box(&rest[n..])) {
            (false, Some(_)) => (Prefix::Task, n + 4),
            (true, _) => (Prefix::Number, n),
            (false, None) => (Prefix::Bullet, n),
        }
    } else {
        (Prefix::None, 0)
    };
    Line { lead, quoted, prefix, body: lead + len }
}

/// Headings and lists: set on every non-blank line the selection touches, or cleared when
/// they all have it already.
fn block(text: &str, sel: (usize, usize), format: Format) -> Change {
    let range = line_bounds(text, sel.0, sel.1);
    let lines: Vec<&str> = text[range.clone()].split('\n').collect();
    let parsed: Vec<Line> = lines.iter().map(|l| parse(l)).collect();
    let blank = |l: &str, p: &Line| l[p.body..].trim().is_empty() && p.prefix == Prefix::None;
    let mut filled = lines.iter().zip(&parsed).filter(|(l, p)| !blank(l, p)).peekable();
    let clear = filled.peek().is_some() && filled.all(|(_, p)| p.prefix.is(format));

    let mut number = 0;
    let new: Vec<String> = lines
        .iter()
        .zip(&parsed)
        .map(|(l, p)| {
            if blank(l, p) && lines.len() > 1 {
                return l.to_string();
            }
            let prefix = match format {
                _ if clear => String::new(),
                Format::Heading(n) => format!("{} ", "#".repeat(usize::from(n))),
                Format::Bullets => "- ".into(),
                Format::Tasks => "- [ ] ".into(),
                _ => {
                    number += 1;
                    format!("{number}. ")
                }
            };
            format!("{}{prefix}{}", &l[..p.lead], &l[p.body..])
        })
        .collect();
    replace_lines(range, sel, &lines, &new)
}

/// Quotes the lines, or unquotes them one level when they are all quoted.
fn quote(text: &str, sel: (usize, usize)) -> Change {
    let range = line_bounds(text, sel.0, sel.1);
    let lines: Vec<&str> = text[range.clone()].split('\n').collect();
    let filled = |l: &str| !l.trim().is_empty();
    let all_quoted = lines.iter().filter(|l| filled(l)).all(|l| l.trim_start().starts_with('>'));
    let new: Vec<String> = lines
        .iter()
        .map(|l| {
            let indent = l.len() - l.trim_start().len();
            let rest = &l[indent..];
            if all_quoted {
                let quote = if rest.starts_with("> ") { 2 } else { usize::from(rest.starts_with('>')) };
                format!("{}{}", &l[..indent], &rest[quote..])
            } else if filled(l) || lines.len() == 1 {
                format!("{}> {rest}", &l[..indent])
            } else {
                l.to_string()
            }
        })
        .collect();
    replace_lines(range, sel, &lines, &new)
}

/// Fences the lines as a code block, or removes the fences of the block the caret is in.
fn code_block(text: &str, sel: (usize, usize), marks: &[(Range<usize>, Mark)]) -> Change {
    if let Some(r) = enclosing(marks, Mark::CodeBlock, sel) {
        let block = &text[r.clone()];
        let open = block.find('\n').map_or(block.len(), |i| i + 1);
        let close = block.rfind('\n').filter(|&i| i + 1 > open && block[i + 1..].trim_start().starts_with("```"));
        let inner = match close {
            Some(i) => &block[open..i],
            None => &block[open..],
        };
        let inside = |i: usize| (r.start + i.saturating_sub(r.start + open)).min(r.start + inner.len());
        let select = (inside(sel.0), inside(sel.1));
        return Change { range: r, text: inner.to_string(), select };
    }
    let range = line_bounds(text, sel.0, sel.1);
    let inner = &text[range.clone()];
    let select = if sel.0 == sel.1 { (sel.0 + 4, sel.0 + 4) } else { (range.start + 4, range.start + 4 + inner.len()) };
    Change { range, text: format!("```\n{inner}\n```"), select }
}

/// The whole lines from `a` to `b`, line breaks excluded; a selection ending at the start of
/// a line leaves that line out.
fn line_bounds(text: &str, a: usize, b: usize) -> Range<usize> {
    let b = if b > a && text[..b].ends_with('\n') { b - 1 } else { b };
    let start = text[..a].rfind('\n').map_or(0, |i| i + 1);
    let end = text[b..].find('\n').map_or(text.len(), |i| b + i);
    start..end
}

/// Replaces `old` lines with `new` ones. A caret keeps its place in its words; a selection
/// grows to cover the changed lines.
fn replace_lines(range: Range<usize>, sel: (usize, usize), old: &[&str], new: &[String]) -> Change {
    let text = new.join("\n");
    let end = range.start + text.len();
    if sel.0 != sel.1 {
        return Change { select: (range.start, end), range, text };
    }
    let (mut old_at, mut new_at) = (range.start, range.start);
    for (o, n) in old.iter().zip(new) {
        if sel.0 <= old_at + o.len() {
            // What follows the prefix keeps its distance from the line's end.
            let from_end = (old_at + o.len() - sel.0).min(o.len() - parse(o).body);
            let caret = new_at + n.len() - from_end;
            return Change { range, text, select: (caret, caret) };
        }
        old_at += o.len() + 1;
        new_at += n.len() + 1;
    }
    Change { range, text, select: (end, end) }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Applies `format` to `text`, where `|` marks the caret or `[` and `]` a selection, and
    /// returns the result in the same notation.
    fn run(marked: &str, format: Format) -> String {
        let (text, sel) = unmark(marked);
        let c = apply(&text, sel, &marks::scan(&text), format);
        let out = format!("{}{}{}", &text[..c.range.start], c.text, &text[c.range.end..]);
        mark(&out, c.select)
    }

    fn unmark(marked: &str) -> (String, (usize, usize)) {
        if let Some(i) = marked.find('|') {
            return (marked.replacen('|', "", 1), (i, i));
        }
        let a = marked.find('[').expect("caret or selection");
        let b = marked.rfind(']').expect("selection end") - 1;
        (format!("{}{}{}", &marked[..a], &marked[a + 1..b + 1], &marked[b + 2..]), (a, b))
    }

    fn mark(text: &str, (a, b): (usize, usize)) -> String {
        if a == b {
            format!("{}|{}", &text[..a], &text[a..])
        } else {
            format!("{}[{}]{}", &text[..a], &text[a..b], &text[b..])
        }
    }

    #[test]
    fn inline_wraps_and_unwraps() {
        assert_eq!(run("say [hello] there", Format::Bold), "say **[hello]** there");
        assert_eq!(run("say **[hello]** there", Format::Bold), "say [hello] there");
        assert_eq!(run("say hel|lo there", Format::Italic), "say *hel|lo* there");
        assert_eq!(run("say *hel|lo* there", Format::Italic), "say hel|lo there");
        assert_eq!(run("a | b", Format::Code), "a `|` b");
        assert_eq!(run("[ two words ]", Format::Strike), " ~~[two words]~~ ");
        // Bold and italic together: each comes off on its own.
        assert_eq!(run("***b|i***", Format::Bold), "*b|i*");
        assert_eq!(run("***b|i***", Format::Italic), "**b|i**");
    }

    #[test]
    fn links_select_the_address_and_unlink_keeps_the_words() {
        assert_eq!(run("see [docs] now", Format::Link), "see [docs]([https://]) now");
        assert_eq!(run("see | now", Format::Link), "see [[link]](https://) now");
        assert_eq!(run("see [do|cs](https://x.io) now", Format::Link), "see do|cs now");
    }

    #[test]
    fn headings_and_lists_set_replace_and_clear() {
        assert_eq!(run("Ti|tle", Format::Heading(1)), "# Ti|tle");
        assert_eq!(run("# Ti|tle", Format::Heading(2)), "## Ti|tle");
        assert_eq!(run("## Ti|tle", Format::Heading(2)), "Ti|tle");
        assert_eq!(run("- it|em", Format::Heading(3)), "### it|em");
        assert_eq!(run("[one\n\ntwo]", Format::Bullets), "[- one\n\n- two]");
        assert_eq!(run("[- one\n- two]", Format::Bullets), "[one\ntwo]");
        assert_eq!(run("[- one\ntwo]", Format::Numbers), "[1. one\n2. two]");
        assert_eq!(run("- [x] do|ne", Format::Tasks), "do|ne");
        assert_eq!(run("> qu|ote", Format::Tasks), "> - [ ] qu|ote");
        assert_eq!(run("|", Format::Bullets), "- |");
    }

    #[test]
    fn quotes_and_code_blocks_toggle() {
        assert_eq!(run("[one\ntwo]", Format::Quote), "[> one\n> two]");
        assert_eq!(run("> on|e", Format::Quote), "on|e");
        assert_eq!(run("let| x", Format::CodeBlock), "```\nlet| x\n```");
        assert_eq!(run("```\nlet| x\n```", Format::CodeBlock), "let| x");
    }

    #[test]
    fn task_boxes_toggle_where_clicked() {
        let text = "- [ ] todo\n- [x] done";
        let m = marks::scan(text);
        let c = toggle_task(&m, 3).unwrap();
        assert_eq!((c.range, c.text.as_str()), (3..4, "x"));
        let c = toggle_task(&m, 14).unwrap();
        assert_eq!((c.range, c.text.as_str()), (14..15, " "));
        assert!(toggle_task(&m, 8).is_none());
    }

    #[test]
    fn changes_cover_only_what_differs() {
        let text = "## Title";
        let c = apply(text, (5, 5), &marks::scan(text), Format::Tasks);
        assert_eq!((c.range, c.text.as_str()), (0..2, "- [ ]"));
    }

    #[test]
    fn toolbar_state_follows_the_caret() {
        let text = "## A **bold** [link](u)\n- [ ] task";
        let m = marks::scan(text);
        assert!(active(text, (8, 8), &m, Format::Bold));
        assert!(active(text, (8, 8), &m, Format::Heading(2)));
        assert!(!active(text, (3, 3), &m, Format::Bold));
        assert!(active(text, (16, 16), &m, Format::Link));
        assert!(active(text, (30, 30), &m, Format::Tasks));
        assert!(!active(text, (30, 30), &m, Format::Bullets));
    }
}
