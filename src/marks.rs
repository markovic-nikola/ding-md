//! Finds Markdown's syntax and what it means in the source: Write mode draws the syntax in
//! graphite, and Live mode hides it and styles the words. Display only: the text itself is
//! never changed.
//!
//! A deliberately small, line-based pass. It doesn't need CommonMark's precision; a mark it
//! misses just stays as plain text.

use std::ops::Range;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Mark {
    /// Syntax: `#`, `**`, backticks, link brackets and targets…
    Syntax,
    /// A whole line of syntax (a code fence, a table's delimiter row), line break excluded.
    SyntaxLine,
    /// Syntax that Live mode draws as a symbol instead of hiding.
    Symbol(Symbol),
    /// The words of a heading, level 1–6.
    Heading(u8),
    Strong,
    Emphasis,
    Strike,
    /// The content of an inline code span.
    Code,
    /// The text of a link or image.
    Link,
    /// A fenced code block, fences included.
    CodeBlock,
    /// A line of a code block or table, drawn in monospace by Live mode.
    Mono,
    /// A table's header row: the row above its delimiter row.
    TableHead,
    /// A whole image, `![alt](source)`.
    Image,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Symbol {
    /// `- `, `* ` or `+ ` before a list item.
    Bullet,
    /// `[ ] ` or `[x] `; true when done.
    Task(bool),
    /// `> ` before quoted text.
    Quote,
    /// A thematic break: `---`, `***`, `___`.
    Rule,
    /// Syntax that stays visible but recedes: table pipes, `1.` before an ordered item.
    Keep,
}

impl Mark {
    /// Whether this mark is syntax rather than the words it styles.
    pub fn is_syntax(self) -> bool {
        matches!(self, Mark::Syntax | Mark::SyntaxLine | Mark::Symbol(_))
    }
}

pub fn scan(text: &str) -> Vec<(Range<usize>, Mark)> {
    let mut out = Vec::new();
    let mut fence_start = None;
    let mut start = 0;
    // The last line, while it was a table row: the header, if a delimiter row follows.
    let mut table_row: Option<Range<usize>> = None;
    for line in text.split_inclusive('\n') {
        let body = line.trim_end_matches(['\n', '\r']);
        let rest = body.trim_start();
        let in_table = fence_start.is_none() && rest.starts_with('|');
        if in_table
            && is_table_delimiter(rest)
            && let Some(head) = table_row.take()
        {
            out.push((head, Mark::TableHead));
        }
        table_row = (in_table && !is_table_delimiter(rest)).then(|| start..start + body.len());
        scan_line(body, start, &mut fence_start, &mut out);
        start += line.len();
    }
    if let Some(open) = fence_start {
        out.push((open..text.len(), Mark::CodeBlock));
    }
    out
}

fn scan_line(line: &str, at: usize, fence_start: &mut Option<usize>, out: &mut Vec<(Range<usize>, Mark)>) {
    let indent = line.len() - line.trim_start().len();
    let rest = &line[indent..];
    let whole = at..at + line.len();

    if rest.starts_with("```") || rest.starts_with("~~~") {
        out.push((whole.clone(), Mark::SyntaxLine));
        match fence_start.take() {
            Some(open) => out.push((open..whole.end, Mark::CodeBlock)),
            None => *fence_start = Some(at),
        }
        return;
    }
    if fence_start.is_some() {
        if !line.is_empty() {
            out.push((whole, Mark::Mono));
        }
        return;
    }
    if rest.is_empty() {
        return;
    }

    // Thematic break: ---, ***, ___
    let compact: String = rest.chars().filter(|c| !c.is_whitespace()).collect();
    if compact.len() >= 3 && ["-", "*", "_"].iter().any(|m| compact.chars().all(|c| c.to_string() == *m)) {
        out.push((whole, Mark::Symbol(Symbol::Rule)));
        return;
    }

    // Heading: the hashes are syntax, the words come forward.
    let hashes = rest.bytes().take_while(|&b| b == b'#').count();
    if (1..=6).contains(&hashes) && rest[hashes..].starts_with(' ') {
        let marker_end = at + indent + hashes + 1;
        out.push((at + indent..marker_end, Mark::Syntax));
        out.push((marker_end..whole.end, Mark::Heading(hashes as u8)));
        inline(&line[marker_end - at..], marker_end, out);
        return;
    }

    // Table rows: monospace so columns line up; the delimiter row is all syntax.
    if rest.starts_with('|') {
        if is_table_delimiter(rest) {
            out.push((whole, Mark::SyntaxLine));
            return;
        }
        out.push((whole, Mark::Mono));
        for (i, b) in line.bytes().enumerate() {
            if b == b'|' {
                out.push((at + i..at + i + 1, Mark::Symbol(Symbol::Keep)));
            }
        }
        inline(line, at, out);
        return;
    }

    // Block quotes, then list markers and task boxes, may stack: "> - [ ] item".
    let mut pos = indent;
    loop {
        let r = &line[pos..];
        let (step, mark) = if r.starts_with("> ") || r == ">" {
            (r.len().min(2), Mark::Symbol(Symbol::Quote))
        } else if let Some((n, ordered)) = list_marker(r) {
            let symbol = if ordered {
                Mark::Symbol(Symbol::Keep)
            } else if task_box(&r[n..]).is_some() {
                // The box stands in for the bullet.
                Mark::Syntax
            } else {
                Mark::Symbol(Symbol::Bullet)
            };
            (n, symbol)
        } else if let Some(done) = task_box(r) {
            (4, Mark::Symbol(Symbol::Task(done)))
        } else {
            break;
        };
        out.push((at + pos..at + pos + step, mark));
        pos += step;
    }
    inline(&line[pos..], at + pos, out);
}

/// What isn't prose, for spell checking to skip: code, syntax, link targets and web addresses.
pub fn unspelled(text: &str, marks: &[(Range<usize>, Mark)]) -> Vec<Range<usize>> {
    let mut out: Vec<Range<usize>> = marks
        .iter()
        .filter(|(_, m)| matches!(m, Mark::Code | Mark::CodeBlock | Mark::Syntax | Mark::SyntaxLine | Mark::Image))
        .map(|(r, _)| r.clone())
        .collect();
    let mut at = 0;
    for word in text.split_inclusive(char::is_whitespace) {
        let bare = word.trim_end();
        if bare.contains("://") || bare.starts_with("www.") {
            out.push(at..at + bare.len());
        }
        at += word.len();
    }
    out
}

/// A table's delimiter row, such as `| --- | :-: |`.
fn is_table_delimiter(row: &str) -> bool {
    row.contains('-') && row.chars().all(|c| matches!(c, '|' | '-' | ':' | ' '))
}

/// `- `, `* `, `+ ` → (2, false); `1. `, `1) ` → (the marker's length with its space, true).
pub fn list_marker(r: &str) -> Option<(usize, bool)> {
    let b = r.as_bytes();
    if b.len() >= 2 && matches!(b[0], b'-' | b'*' | b'+') && b[1] == b' ' {
        return Some((2, false));
    }
    let digits = b.iter().take_while(|c| c.is_ascii_digit()).count();
    if (1..=9).contains(&digits) && b.len() > digits + 1 && matches!(b[digits], b'.' | b')') && b[digits + 1] == b' ' {
        return Some((digits + 2, true));
    }
    None
}

/// `[ ] ` → false, `[x] ` → true.
pub fn task_box(r: &str) -> Option<bool> {
    match r.get(..4)? {
        "[ ] " => Some(false),
        "[x] " | "[X] " => Some(true),
        _ => None,
    }
}

/// Code spans, emphasis, strikethrough and links within one line. Only paired syntax counts:
/// a lone `*` or `[` is just a character.
fn inline(s: &str, at: usize, out: &mut Vec<(Range<usize>, Mark)>) {
    let b = s.as_bytes();
    let mut i = 0;
    while i < b.len() {
        let c = b[i];
        let run = b[i..].iter().take_while(|&&x| x == c).count();
        let paired = match c {
            b'`' => s[i + run..].find(&s[i..i + run]).map(|p| {
                let close = i + run + p;
                out.push((at + i..at + i + run, Mark::Syntax));
                out.push((at + i + run..at + close, Mark::Code));
                out.push((at + close..at + close + run, Mark::Syntax));
                close + run
            }),
            b'*' | b'_' | b'~' => {
                // `_` only opens at a word start, so snake_case stays as written.
                let opens = c != b'_' || i == 0 || !b[i - 1].is_ascii_alphanumeric();
                let n = run.min(3);
                let fits = if c == b'~' { n == 2 } else { opens };
                let close = fits.then(|| closing_run(s, i + run, c, n)).flatten();
                close.map(|close| {
                    let mark = match (c, n) {
                        (b'~', _) => Mark::Strike,
                        (_, 1) => Mark::Emphasis,
                        _ => Mark::Strong,
                    };
                    out.push((at + i..at + i + n, Mark::Syntax));
                    out.push((at + i + n..at + close, mark));
                    if n == 3 {
                        out.push((at + i + n..at + close, Mark::Emphasis));
                    }
                    inline(&s[i + n..close], at + i + n, out);
                    out.push((at + close..at + close + n, Mark::Syntax));
                    close + n
                })
            }
            b'[' | b'!' if c == b'[' || b.get(i + 1) == Some(&b'[') => {
                let open = if c == b'!' { 2 } else { 1 };
                link_end(s, i + open).map(|(text_end, end)| {
                    if c == b'!' {
                        out.push((at + i..at + end, Mark::Image));
                    }
                    out.push((at + i..at + i + open, Mark::Syntax));
                    out.push((at + i + open..at + text_end, Mark::Link));
                    inline(&s[i + open..text_end], at + i + open, out);
                    out.push((at + text_end..at + end, Mark::Syntax));
                    end
                })
            }
            _ => None,
        };
        i = paired.unwrap_or(i + if c.is_ascii() { run } else { 1 });
        while !s.is_char_boundary(i) {
            i += 1;
        }
    }
}

/// The start of the next run of exactly `n` `c`s after `from`, with something between.
fn closing_run(s: &str, from: usize, c: u8, n: usize) -> Option<usize> {
    let b = s.as_bytes();
    let mut j = from;
    while j < b.len() {
        if b[j] == c {
            let len = b[j..].iter().take_while(|&&x| x == c).count();
            if len == n && j > from {
                return Some(j);
            }
            j += len;
        } else {
            j += 1;
        }
    }
    None
}

/// For `text](target)` starting at `from`: the offsets of `]` and just past `)`.
fn link_end(s: &str, from: usize) -> Option<(usize, usize)> {
    let close = from + s[from..].find("](")?;
    let end = close + 2 + s[close + 2..].find(')')? + 1;
    (close > from).then_some((close, end))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn syntax(text: &str) -> Vec<&str> {
        scan(text).into_iter().filter(|(_, m)| m.is_syntax()).map(|(r, _)| &text[r]).collect()
    }

    fn marked(text: &str, mark: Mark) -> Vec<&str> {
        scan(text).into_iter().filter(|(_, m)| *m == mark).map(|(r, _)| &text[r]).collect()
    }

    #[test]
    fn heading_hashes_recede_and_words_stay() {
        let marks = scan("## Why\n");
        assert_eq!(marks, vec![(0..3, Mark::Syntax), (3..6, Mark::Heading(2))]);
    }

    #[test]
    fn inline_marks() {
        let text = "a **b** and `c*d` [e](f)";
        assert_eq!(syntax(text), vec!["**", "**", "`", "`", "[", "](f)"]);
        assert_eq!(marked(text, Mark::Strong), vec!["b"]);
        assert_eq!(marked(text, Mark::Code), vec!["c*d"]);
        assert_eq!(marked(text, Mark::Link), vec!["e"]);
    }

    #[test]
    fn only_paired_syntax_counts() {
        assert_eq!(syntax("5 * 3 and [x] and snake_case_name"), Vec::<&str>::new());
        assert_eq!(marked("*a* _b_ ~~c~~ ***d***", Mark::Emphasis), vec!["a", "b", "d"]);
        assert_eq!(marked("~~c~~ ***d***", Mark::Strike), vec!["c"]);
        assert_eq!(marked("**see [here](u)**", Mark::Link), vec!["here"]);
    }

    #[test]
    fn quotes_lists_and_tasks_stack() {
        assert_eq!(syntax("> - [x] done"), vec!["> ", "- ", "[x] "]);
        assert_eq!(marked("> - [x] done", Mark::Symbol(Symbol::Task(true))), vec!["[x] "]);
        assert_eq!(marked("- item", Mark::Symbol(Symbol::Bullet)), vec!["- "]);
        assert_eq!(marked("12. twelve", Mark::Symbol(Symbol::Keep)), vec!["12. "]);
    }

    #[test]
    fn table_header_is_the_row_above_the_delimiter() {
        let text = "| A | B |\n| - | - |\n| 1 | 2 |\n";
        assert_eq!(marked(text, Mark::TableHead), vec!["| A | B |"]);
        assert!(marked("| just | a row |\n", Mark::TableHead).is_empty());
    }

    #[test]
    fn code_links_and_addresses_go_unspelled() {
        let text = "Teh `fn mian` [site](https://x.io/pg) or https://ex.am/ple ok";
        let skipped: Vec<&str> = unspelled(text, &scan(text)).into_iter().map(|r| &text[r]).collect();
        assert!(skipped.contains(&"fn mian"));
        assert!(skipped.contains(&"](https://x.io/pg)"));
        assert!(skipped.contains(&"https://ex.am/ple"));
        assert!(!skipped.iter().any(|s| s.contains("Teh")), "prose is checked");
    }

    #[test]
    fn fenced_code_is_left_alone() {
        let text = "```rust\nlet **x** = 1;\n```\n";
        assert_eq!(syntax(text), vec!["```rust", "```"]);
        assert_eq!(marked(text, Mark::Mono), vec!["let **x** = 1;"]);
        assert_eq!(marked(text, Mark::CodeBlock), vec!["```rust\nlet **x** = 1;\n```"]);
    }

    #[test]
    fn multibyte_text_keeps_boundaries() {
        let text = "# Größe *ü* — [é](ü) ~~ß~~ `ö`\n";
        for (r, _) in scan(text) {
            let _ = &text[r]; // panics if a range splits a character
        }
    }
}
