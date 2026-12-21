//! Finds Markdown's syntax marks in the source so the editor can draw them in graphite,
//! leaving the words in full ink. Display only: the text itself is never changed.
//!
//! A deliberately small, line-based pass. It doesn't need CommonMark's precision; a mark it
//! misses just stays in ink.

use std::ops::Range;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Mark {
    /// Syntax that should recede: `#`, `**`, `>`, list bullets, fences, link targets…
    Syntax,
    /// The words of a heading.
    Heading,
}

pub fn scan(text: &str) -> Vec<(Range<usize>, Mark)> {
    let mut out = Vec::new();
    let mut in_fence = false;
    let mut start = 0;
    for line in text.split_inclusive('\n') {
        let body = line.trim_end_matches(['\n', '\r']);
        scan_line(body, start, &mut in_fence, &mut out);
        start += line.len();
    }
    out
}

fn scan_line(line: &str, at: usize, in_fence: &mut bool, out: &mut Vec<(Range<usize>, Mark)>) {
    let indent = line.len() - line.trim_start().len();
    let rest = &line[indent..];
    let whole = at..at + line.len();

    if rest.starts_with("```") || rest.starts_with("~~~") {
        *in_fence = !*in_fence;
        out.push((whole, Mark::Syntax));
        return;
    }
    if *in_fence || rest.is_empty() {
        return;
    }

    // Thematic break: ---, ***, ___
    let compact: String = rest.chars().filter(|c| !c.is_whitespace()).collect();
    if compact.len() >= 3 && ["-", "*", "_"].iter().any(|m| compact.chars().all(|c| c.to_string() == *m)) {
        out.push((whole, Mark::Syntax));
        return;
    }

    // Heading: the hashes recede, the words come forward.
    let hashes = rest.bytes().take_while(|&b| b == b'#').count();
    if (1..=6).contains(&hashes) && rest[hashes..].starts_with(' ') {
        let marker_end = at + indent + hashes + 1;
        out.push((at + indent..marker_end, Mark::Syntax));
        out.push((marker_end..whole.end, Mark::Heading));
        inline(&line[marker_end - at..], marker_end, out);
        return;
    }

    // Table rows: every pipe recedes; the delimiter row entirely.
    if rest.starts_with('|') {
        if rest.chars().all(|c| matches!(c, '|' | '-' | ':' | ' ')) {
            out.push((whole, Mark::Syntax));
            return;
        }
        for (i, b) in line.bytes().enumerate() {
            if b == b'|' {
                out.push((at + i..at + i + 1, Mark::Syntax));
            }
        }
        inline(line, at, out);
        return;
    }

    // Block quotes, then list markers and task boxes, may stack: "> - [ ] item".
    let mut pos = indent;
    loop {
        let r = &line[pos..];
        let step = if r.starts_with("> ") || r == ">" {
            r.len().min(2)
        } else if let Some(n) = list_marker(r) {
            n
        } else if r.starts_with("[ ] ") || r.starts_with("[x] ") || r.starts_with("[X] ") {
            4
        } else {
            break;
        };
        out.push((at + pos..at + pos + step, Mark::Syntax));
        pos += step;
    }
    inline(&line[pos..], at + pos, out);
}

/// `- `, `* `, `+ `, `1. `, `1) ` → the marker's length with its space.
fn list_marker(r: &str) -> Option<usize> {
    let b = r.as_bytes();
    if b.len() >= 2 && matches!(b[0], b'-' | b'*' | b'+') && b[1] == b' ' {
        return Some(2);
    }
    let digits = b.iter().take_while(|c| c.is_ascii_digit()).count();
    if (1..=9).contains(&digits) && b.len() > digits + 1 && matches!(b[digits], b'.' | b')') && b[digits + 1] == b' ' {
        return Some(digits + 2);
    }
    None
}

/// Emphasis runs, code ticks, strikethrough, and link/image syntax within one line.
fn inline(s: &str, at: usize, out: &mut Vec<(Range<usize>, Mark)>) {
    let b = s.as_bytes();
    let mut i = 0;
    while i < b.len() {
        match b[i] {
            b'`' => {
                let n = b[i..].iter().take_while(|&&c| c == b'`').count();
                out.push((at + i..at + i + n, Mark::Syntax));
                // Skip the code span's content so marks inside it stay as written.
                let close = s[i + n..].find(&s[i..i + n]).map(|p| i + n + p);
                match close {
                    Some(c) => {
                        out.push((at + c..at + c + n, Mark::Syntax));
                        i = c + n;
                    }
                    None => i += n,
                }
            }
            b'*' | b'~' => {
                let n = b[i..].iter().take_while(|&&c| c == b[i]).count();
                if b[i] == b'*' || n >= 2 {
                    out.push((at + i..at + i + n, Mark::Syntax));
                }
                i += n;
            }
            b'!' if b.get(i + 1) == Some(&b'[') => {
                out.push((at + i..at + i + 2, Mark::Syntax));
                i += 2;
            }
            b'[' => {
                out.push((at + i..at + i + 1, Mark::Syntax));
                i += 1;
            }
            b']' => {
                // "](target)" recedes whole; a lone "]" just itself.
                let end = if b.get(i + 1) == Some(&b'(') {
                    s[i..].find(')').map(|p| i + p + 1).unwrap_or(i + 1)
                } else {
                    i + 1
                };
                out.push((at + i..at + end, Mark::Syntax));
                i = end;
            }
            _ => i += 1,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn syntax(text: &str) -> Vec<&str> {
        scan(text).into_iter().filter(|(_, m)| *m == Mark::Syntax).map(|(r, _)| &text[r]).collect()
    }

    #[test]
    fn heading_hashes_recede_and_words_stay() {
        let marks = scan("## Why\n");
        assert_eq!(marks, vec![(0..3, Mark::Syntax), (3..6, Mark::Heading)]);
    }

    #[test]
    fn inline_marks() {
        assert_eq!(syntax("a **b** and `c*d` [e](f)"), vec!["**", "**", "`", "`", "[", "](f)"]);
    }

    #[test]
    fn quotes_lists_and_tasks_stack() {
        assert_eq!(syntax("> - [x] done"), vec!["> ", "- ", "[x] "]);
        assert_eq!(syntax("12. twelve"), vec!["12. "]);
    }

    #[test]
    fn fenced_code_is_left_alone() {
        assert_eq!(syntax("```rust\nlet **x** = 1;\n```\n"), vec!["```rust", "```"]);
    }

    #[test]
    fn multibyte_text_keeps_boundaries() {
        let text = "# Größe *ü* — [é](ü)\n";
        for (r, _) in scan(text) {
            let _ = &text[r]; // panics if a range splits a character
        }
    }
}
