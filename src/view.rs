//! The window: a header that is also the title bar, then the editor, the preview, or both,
//! and a quiet word count along the bottom.

use rune::{Cx, El, ScrollSpec, Span, Tx, col, el, row, text, text_input};
use rune::tok::motion;
use rune_kit::Markdown;

use crate::app::{Mode, State};
use crate::marks::Mark;
use crate::theme::{self, CHROME, EDITOR, Palette, QUIET};

/// Comfortable reading measure for both panes.
const MEASURE: f32 = 720.0;
pub const HEADER_H: f32 = 48.0;
const STATUS_H: f32 = 30.0;
const PANE_PAD_X: f32 = 40.0;
const PANE_PAD_TOP: f32 = 20.0;
/// Each mode word sits in a fixed slot so the brass marker can slide between slots.
const MODE_SLOT: f32 = 52.0;
const MARKER_W: f32 = 14.0;

pub fn view(s: &State, cx: &mut Cx<State>) -> El {
    let dark = cx.system_dark();
    let p = theme::palette(dark);
    let insets = cx.chrome_insets();

    let body = match s.mode {
        Mode::Write => editor(s, &p),
        Mode::Read => preview(s, &p),
        Mode::Split => row()
            .w_full()
            .h_full()
            .child(editor(s, &p).grow(1.0).min_w(0.0))
            .child(el().w(1.0).h_full().fill(p.rule))
            .child(preview(s, &p).grow(1.0).min_w(0.0)),
    };

    let mut root = col()
        .w_full()
        .h_full()
        .fill(p.paper)
        .child(header(s, &p, insets.leading, insets.trailing));
    if s.pending.is_some() {
        root = root.child(unsaved_bar(s, &p));
    } else if let Some(notice) = &s.notice {
        root = root.child(notice_bar(notice, &p));
    }
    root.child(col().key("body").w_full().grow(1.0).min_h(0.0).child(body))
        .child(status(s, &p))
}

// ---- Header --------------------------------------------------------------------------------

fn header(s: &State, p: &Palette, lead: f32, trail: f32) -> El {
    let dot = el().key("dirty-dot").size(6.0, 6.0).radius(3.0);
    let dot = if s.doc.dirty() { dot.fill(p.brass).label("Unsaved changes") } else { dot };
    let name = row()
        .gap(8.0)
        .items_center()
        .child(text(s.doc.name()).font(CHROME).color(p.ink).truncate())
        .child(dot);

    row()
        .key("header")
        .window_drag()
        .w_full()
        .h(HEADER_H)
        .pl(20.0 + lead)
        .pr(12.0 + trail)
        .items_center()
        .justify_between()
        .child(name.shrink())
        .child(modes(s, p))
}

/// Write · Split · Read as plain words; a short brass bar under the current one springs
/// across when the mode changes.
fn modes(s: &State, p: &Palette) -> El {
    let mut words = row().key("modes").role("tablist").label("View");
    let mut current = 0;
    for (i, (mode, label)) in Mode::ALL.into_iter().enumerate() {
        let on = s.mode == mode;
        if on {
            current = i;
        }
        words = words.child(
            el().key(format!("mode-{label}"))
                .role("tab")
                .checked(on)
                .label(label)
                .focusable(true)
                .w(MODE_SLOT)
                .h(30.0)
                .center()
                .radius(6.0)
                .hover_fill(p.hover)
                .on_press(move |s: &mut State, tx: &mut Tx| s.set_mode(mode, tx))
                .child(text(label).font(CHROME).color(if on { p.ink } else { p.graphite })),
        );
    }
    let marker = el()
        .key("mode-marker")
        .a11y_hidden()
        .size(MARKER_W, 2.0)
        .radius(1.0)
        .fill(p.brass)
        .absolute(current as f32 * MODE_SLOT + (MODE_SLOT - MARKER_W) / 2.0, 30.0)
        .motion(motion::SNAPPY);
    el().child(words).child(marker)
}

// ---- Panes ---------------------------------------------------------------------------------

fn editor(s: &State, p: &Palette) -> El {
    let spans: Vec<Span> = s
        .doc
        .marks
        .iter()
        .map(|(r, mark)| match mark {
            Mark::Syntax => Span::new(r.start, r.end).color(p.graphite),
            Mark::Heading => Span::new(r.start, r.end).weight(600.0),
        })
        .collect();
    let field = text_input(&s.doc.edit, EDITOR)
        .key("editor")
        .label("Markdown source")
        .placeholder("Start writing", p.graphite)
        .color(p.ink)
        .caret(p.brass, p.selection)
        .spans(spans)
        .return_inserts_newline(true)
        .w_full()
        .max_w(MEASURE)
        .self_center()
        .px(PANE_PAD_X)
        .pt(PANE_PAD_TOP)
        .pb(48.0)
        .on_edit(|s: &mut State| &mut s.doc.edit)
        .on_input_change(|s: &mut State, tx: &mut Tx| s.after_edit(tx))
        .animate_edit_layout();
    // The field grows with its text; the pane scrolls it, as rune-kit's TextArea does.
    col().key("editor-pane").w_full().h_full().scroll(ScrollSpec::default()).child(field)
}

fn preview(s: &State, p: &Palette) -> El {
    let content = if s.doc.text.trim().is_empty() {
        let hint = match s.mode {
            Mode::Read => "This document is empty. Press Ctrl+1 to write.",
            _ => "The preview appears here as you write.",
        };
        text(hint).font(QUIET).color(p.graphite)
    } else {
        Markdown::from_shared(s.doc.text.clone()).key("preview").render(&theme::markdown(p))
    };
    col()
        .key("preview-pane")
        .w_full()
        .h_full()
        .scroll(ScrollSpec::default())
        .child(col().w_full().max_w(MEASURE).self_center().px(PANE_PAD_X).pt(PANE_PAD_TOP + 2.0).pb(48.0).child(content))
}

// ---- Bars ----------------------------------------------------------------------------------

fn status(s: &State, p: &Palette) -> El {
    let words = match s.doc.words {
        0 => String::new(),
        1 => "1 word".to_string(),
        n => format!("{n} words"),
    };
    row()
        .key("status")
        .role("status")
        .w_full()
        .h(STATUS_H)
        .px(20.0)
        .items_center()
        .justify_end()
        .child(text(words).font(QUIET).color(p.graphite))
}

fn unsaved_bar(s: &State, p: &Palette) -> El {
    let button = |key: &'static str, label: &'static str, primary: bool, f: fn(&mut State, &mut Tx)| {
        el().key(key)
            .role("button")
            .focusable(true)
            .px(12.0)
            .h(28.0)
            .items_center()
            .radius(6.0)
            .hover_fill(p.hover)
            .on_press(move |s: &mut State, tx: &mut Tx| f(s, tx))
            .child(text(label).font(CHROME).color(if primary { p.brass } else { p.ink }))
    };
    row()
        .key("unsaved-bar")
        .role("alert")
        .w_full()
        .h(44.0)
        .pl(20.0)
        .pr(12.0)
        .gap(4.0)
        .items_center()
        .fill(p.raised)
        .child(text(format!("Save changes to {}?", s.doc.name())).font(CHROME).color(p.ink).grow(1.0).truncate())
        .child(button("unsaved-cancel", "Cancel", false, |s, _| s.cancel_pending()))
        .child(button("unsaved-discard", "Don't save", false, State::discard_and_continue))
        .child(button("unsaved-save", "Save", true, State::save_and_continue))
}

fn notice_bar(notice: &str, p: &Palette) -> El {
    row()
        .key("notice")
        .role("status")
        .w_full()
        .px(20.0)
        .py(12.0)
        .fill(p.raised)
        .child(text(notice).font(CHROME).color(p.ink).wrap())
}
