//! Live mode: the Markdown source, dressed as the page it describes. Headings grow, emphasis
//! turns bold or italic, links turn brass and the syntax disappears, except on the lines
//! being edited, where it comes back in graphite so it can be changed. Display only: the text
//! itself is never changed.

use std::ops::Range;

use rune::{Color, Span};

use crate::marks::{Mark, Symbol};
use crate::theme::{Page, Palette};

/// Everything Live mode draws over the editor field.
#[derive(Default)]
pub struct Dressing {
    pub spans: Vec<Span>,
    pub conceal: Vec<Range<usize>>,
    pub replace: Vec<(Range<usize>, &'static str)>,
    pub strikes: Vec<(usize, usize, Option<Color>)>,
    /// Each image's markup, and whether its line is being edited.
    pub images: Vec<(Range<usize>, bool)>,
}

/// `caret` is the selection while the field has focus; its lines show their syntax.
pub fn dress(text: &str, marks: &[(Range<usize>, Mark)], caret: Option<Range<usize>>, page: &Page, p: &Palette) -> Dressing {
    let editing = caret.map(|c| lines_around(text, c));
    let touches = |r: &Range<usize>| editing.as_ref().is_some_and(|e| r.start <= e.end && r.end >= e.start);
    // A code block shows its fences while the caret is anywhere in it.
    let open_blocks: Vec<&Range<usize>> =
        marks.iter().filter(|(r, m)| *m == Mark::CodeBlock && touches(r)).map(|(r, _)| r).collect();
    let in_open_block = |r: &Range<usize>| open_blocks.iter().any(|b| b.start <= r.start && r.end <= b.end);

    let mut d = Dressing::default();
    for (r, mark) in marks {
        let r = r.clone();
        let faint = || Span::new(r.start, r.end).color(p.graphite);
        match *mark {
            Mark::Syntax if touches(&r) => d.spans.push(faint()),
            Mark::Syntax => d.conceal.push(r),
            Mark::SyntaxLine if touches(&r) || in_open_block(&r) => d.spans.push(faint().mono().size(page.code_size)),
            Mark::SyntaxLine => d.conceal.push(with_line_break(text, r)),
            Mark::Symbol(symbol) if touches(&r) || symbol == Symbol::Keep => d.spans.push(faint()),
            Mark::Symbol(symbol) => {
                let (shown, color) = match symbol {
                    Symbol::Bullet => ("•  ", p.graphite),
                    Symbol::Task(false) => ("○  ", p.graphite),
                    Symbol::Task(true) => ("●  ", p.brass),
                    Symbol::Quote => ("▍ ", p.brass),
                    Symbol::Rule => ("⁂", p.graphite),
                    Symbol::Keep => unreachable!("kept symbols are drawn as written"),
                };
                d.replace.push((r.clone(), shown));
                d.spans.push(Span::new(r.start, r.end).color(color));
            }
            Mark::Heading(level) => {
                // From the line's start, so the hashes match the words when they show.
                let style = page.heading(level);
                let start = text[..r.start].rfind('\n').map_or(0, |i| i + 1);
                d.spans.push(Span::new(start, r.end).size(style.size).weight(style.weight));
            }
            Mark::Strong => d.spans.push(Span::new(r.start, r.end).bold()),
            Mark::Emphasis => d.spans.push(Span::new(r.start, r.end).italic()),
            Mark::Strike => {
                d.spans.push(faint());
                d.strikes.push((r.start, r.end, Some(p.graphite)));
            }
            Mark::Code => d.spans.push(Span::new(r.start, r.end).mono().size(page.code_size).bg(p.raised, 3.0)),
            Mark::Link => d.spans.push(Span::new(r.start, r.end).color(p.brass)),
            Mark::Mono => d.spans.push(Span::new(r.start, r.end).mono().size(page.code_size)),
            Mark::TableHead => d.spans.push(Span::new(r.start, r.end).bold()),
            Mark::Image => d.images.push((r.clone(), touches(&r))),
            Mark::CodeBlock => {}
        }
    }
    d
}

/// The whole lines a selection touches, line breaks excluded.
fn lines_around(text: &str, sel: Range<usize>) -> Range<usize> {
    let (lo, hi) = (sel.start.min(sel.end).min(text.len()), sel.start.max(sel.end).min(text.len()));
    let start = text[..lo].rfind('\n').map_or(0, |i| i + 1);
    let end = text[hi..].find('\n').map_or(text.len(), |i| hi + i);
    start..end
}

/// A hidden whole line takes its line break with it, so no blank line is left behind.
fn with_line_break(text: &str, r: Range<usize>) -> Range<usize> {
    if text[r.end..].starts_with('\n') {
        r.start..r.end + 1
    } else if r.start > 0 && text[..r.start].ends_with('\n') {
        r.start - 1..r.end
    } else {
        r
    }
}

/// What to hide of an image's markup while its picture shows: alone on its line, the line break
/// before it too, so the picture takes the line's place.
pub fn image_markup(text: &str, r: Range<usize>) -> Range<usize> {
    let ends_line = text[r.end..].is_empty() || text[r.end..].starts_with('\n');
    if r.start > 0 && text[..r.start].ends_with('\n') && ends_line { r.start - 1..r.end } else { r }
}

/// The paragraph holding byte `at` for focus mode: its lines out to the blank lines around it.
pub fn paragraph(text: &str, at: usize) -> Range<usize> {
    let mut lines = Vec::new();
    let mut start = 0;
    for line in text.split_inclusive('\n') {
        lines.push(start..start + line.trim_end_matches('\n').len());
        start += line.len();
    }
    if text.is_empty() || text.ends_with('\n') {
        lines.push(start..start);
    }
    let blank = |i: usize| text[lines[i].clone()].trim().is_empty();
    let here = lines.iter().position(|r| at <= r.end).unwrap_or(lines.len() - 1);
    if blank(here) {
        return lines[here].clone();
    }
    let first = (0..here).rev().take_while(|&i| !blank(i)).last().unwrap_or(here);
    let last = (here + 1..lines.len()).take_while(|&i| !blank(i)).last().unwrap_or(here);
    lines[first].start..lines[last].end
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{marks, theme};

    fn dressed(text: &str, caret: Option<usize>) -> Dressing {
        let p = theme::palette(false);
        dress(text, &marks::scan(text), caret.map(|c| c..c), &theme::page(&p, 1.0), &p)
    }

    #[test]
    fn syntax_hides_away_from_the_caret_and_shows_on_its_line() {
        let text = "# Title\n\nSome **bold** text\n";
        let hidden: Vec<&str> = dressed(text, None).conceal.iter().map(|r| &text[r.clone()]).collect();
        assert_eq!(hidden, vec!["# ", "**", "**"]);
        // Caret in "Some": that line's marks show, the heading's stay hidden.
        let hidden: Vec<&str> = dressed(text, Some(11)).conceal.iter().map(|r| &text[r.clone()]).collect();
        assert_eq!(hidden, vec!["# "]);
    }

    #[test]
    fn fences_hide_with_their_line_breaks_unless_the_caret_is_inside() {
        let text = "a\n```\ncode\n```\nb";
        let hidden: Vec<&str> = dressed(text, Some(0)).conceal.iter().map(|r| &text[r.clone()]).collect();
        assert_eq!(hidden, vec!["```\n", "```\n"]);
        assert!(dressed(text, Some(7)).conceal.is_empty());
    }

    #[test]
    fn the_paragraph_reaches_the_blank_lines_around_it() {
        let text = "one\n\ntwo\nthree\n\nfour";
        assert_eq!(&text[paragraph(text, 0)], "one");
        assert_eq!(&text[paragraph(text, 7)], "two\nthree");
        assert_eq!(&text[paragraph(text, 13)], "two\nthree");
        assert_eq!(paragraph(text, 4), 4..4, "on a blank line, only that line");
        assert_eq!(&text[paragraph(text, text.len())], "four");
        assert_eq!(paragraph("", 0), 0..0);
    }

    #[test]
    fn symbols_replace_bullets_and_boxes() {
        let text = "- one\n- [x] two\n";
        let shown: Vec<&str> = dressed(text, None).replace.iter().map(|(_, s)| *s).collect();
        assert_eq!(shown, vec!["•  ", "●  "]);
    }
}
