//! The outline: the document's headings in a sidebar, to see its shape and jump around it.

use std::ops::Range;

use rune::{El, Key, KeyEvent, TextHighlight, Tx, col, el, text};

use crate::app::State;
use crate::marks::Mark;
use crate::theme::{CHROME, Palette, QUIET};

pub const WIDTH: f32 = 232.0;
/// Deeper headings step in by this much.
const INDENT: f32 = 12.0;

pub struct Heading {
    pub level: u8,
    pub title: String,
    /// The heading's line, from its first byte.
    pub line: Range<usize>,
    /// Where its words start, after the `#`s.
    pub words: usize,
}

pub fn headings(text: &str, marks: &[(Range<usize>, Mark)]) -> Vec<Heading> {
    marks
        .iter()
        .filter_map(|(r, mark)| match mark {
            Mark::Heading(level) => {
                let start = text[..r.start].rfind('\n').map_or(0, |i| i + 1);
                let title = text[r.clone()].trim().trim_end_matches('#').trim();
                Some(Heading { level: *level, title: title.to_string(), line: start..r.end, words: r.start })
            }
            _ => None,
        })
        .collect()
}

/// The heading whose section holds byte `at`.
pub fn current(headings: &[Heading], at: usize) -> Option<usize> {
    headings.iter().rposition(|h| h.line.start <= at)
}

/// The key the editor gives heading `i`'s line, and the preview its block, to scroll to.
pub fn editor_key(i: usize) -> String {
    format!("editor-heading-{i}")
}

pub fn preview_key(i: usize) -> String {
    format!("preview-heading-{i}")
}

/// Unseen highlights on the editor's heading lines, for scrolling to them.
pub fn editor_marks(headings: &[Heading]) -> impl Iterator<Item = TextHighlight> + '_ {
    let clear = rune::hex("#00000000").expect("valid hex");
    headings.iter().enumerate().map(move |(i, h)| TextHighlight::new(h.line.clone(), clear).key(editor_key(i)))
}

pub fn sidebar(s: &State, p: &Palette) -> El {
    let headings = headings(&s.doc.text, &s.doc.marks);
    let here = current(&headings, s.doc.edit.focus);
    let last = headings.len().saturating_sub(1);
    let mut list = col()
        .key(LIST)
        .role("list")
        .w_full()
        .gap(1.0)
        .on_key(move |_: &mut State, ev: &KeyEvent, tx: &mut Tx| arrow(ev, last, tx));
    if headings.is_empty() {
        list = list.child(text("Headings show up here as you add them.").font(QUIET).color(p.graphite).wrap().px(8.0));
    }
    for (i, h) in headings.iter().enumerate() {
        let on = here == Some(i);
        let color = if on { p.brass } else if h.level == 1 { p.ink } else { p.graphite };
        let title = if h.title.is_empty() { "Untitled section" } else { &h.title };
        list = list.child(
            el().key(format!("outline-{i}"))
                .role("link")
                .label(title)
                .focusable(true)
                .press_on_return()
                .w_full()
                .h(28.0)
                .pl(8.0 + f32::from(h.level.clamp(1, 4) - 1) * INDENT)
                .pr(8.0)
                .items_center()
                .radius(6.0)
                .hover_fill(p.hover)
                .on_press(move |s: &mut State, tx: &mut Tx| s.jump_to_heading(i, tx))
                .child(text(title.to_string()).font(CHROME).color(color).truncate()),
        );
    }
    col()
        .key("outline")
        .role("navigation")
        .label("Outline")
        .w(WIDTH)
        .h_full()
        .pt(14.0)
        .px(10.0)
        .scroll(rune::ScrollSpec::default())
        .child(list)
}

const LIST: &str = "outline-list";

/// Up and Down step through the headings once one has focus, and Home and End go to the ends.
fn arrow(ev: &KeyEvent, last: usize, tx: &mut Tx) -> bool {
    if ev.mods.ctrl || ev.mods.alt || ev.mods.cmd || ev.mods.shift {
        return false;
    }
    match ev.key {
        Key::Up => tx.focus_previous_in(LIST, true),
        Key::Down => tx.focus_next_in(LIST, true),
        Key::Home => tx.focus_in(LIST, "outline-0", true),
        Key::End => tx.focus_in(LIST, format!("outline-{last}"), true),
        _ => return false,
    }
    true
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::marks;

    #[test]
    fn headings_and_the_section_holding_the_caret() {
        let text = "intro\n# Ding #\ntext\n## Why\nmore\n";
        let h = headings(text, &marks::scan(text));
        let titles: Vec<_> = h.iter().map(|h| (h.level, h.title.as_str())).collect();
        assert_eq!(titles, vec![(1, "Ding"), (2, "Why")]);
        assert_eq!((h[0].line.start, h[0].words), (6, 8));
        assert_eq!(current(&h, 0), None);
        assert_eq!(current(&h, 16), Some(0));
        assert_eq!(current(&h, 30), Some(1));
    }
}
