//! The window: a header that is also the title bar, then the editor (as source or live), the
//! preview, or both, and a quiet word count along the bottom.

use std::path::Path;

use rune::{Cx, El, Icon, PopupEntry, PopupItem, PopupMenu, ScrollSpec, Span, SurfaceFit, Tx, col, el, icon, row, text, text_input};
use rune::tok::motion;
use rune_kit::{Kit, Markdown, Menu, MenuItem};

use crate::export::Export;
use crate::app::{APP_NAME, Mode, Popup, State, Then, VERSION};
use crate::session::Width;
use crate::{find, keys, live, marks, outline};
use crate::marks::Mark;
use crate::theme::{self, CHROME, Palette, QUIET};
use crate::toolbar::toolbar;

pub const HEADER_H: f32 = 48.0;
/// The editor's scroll viewport, which find scrolls to bring a match into view.
pub const EDITOR_PANE: &str = "editor-pane";
const STATUS_H: f32 = 30.0;
const PANE_PAD_X: f32 = 40.0;
const PANE_PAD_TOP: f32 = 20.0;
/// Each mode word sits in a fixed slot so the brass marker can slide between slots.
const MODE_SLOT: f32 = 52.0;
const MARKER_W: f32 = 14.0;
/// Images in Live mode fit the text column and stay shorter than this.
/// The tallest a picture shows, at 100% zoom; exports use it too.
pub const PICTURE_MAX_H: f32 = 420.0;
const PICTURE_GAP: f32 = 8.0;

/// A pane's width: the chosen line width at the chosen zoom, plus its margins.
fn measure(s: &State) -> f32 {
    s.settings.width.points() * s.settings.zoom + 2.0 * PANE_PAD_X
}

pub fn view(s: &State, cx: &mut Cx<State>) -> El {
    if !cx.is_maximized() {
        // Kept for the next launch; the state can't change during `view`, so it's a cell.
        s.session.window.set(Some(cx.window_size()));
    }
    let dark = cx.system_dark();
    let p = theme::palette(dark);
    let insets = cx.chrome_insets();
    let kit = theme::chrome_kit(&p);
    // Open menus draw here, above everything else.
    let mut layer = Vec::new();

    let body = match s.mode {
        Mode::Write => editor(s, &p, false),
        Mode::Live => col()
            .w_full()
            .h_full()
            .child(
                // Sits on the text column, its first tool over the text's left edge.
                row().w_full().max_w(measure(s)).self_center().px(PANE_PAD_X - 7.0).pt(6.0).child(toolbar(s, &p)),
            )
            .child(editor(s, &p, true).grow(1.0).min_h(0.0)),
        Mode::Read => preview(s, &p),
        Mode::Split => row()
            .w_full()
            .h_full()
            .child(editor(s, &p, false).grow(1.0).min_w(0.0))
            .child(el().w(1.0).h_full().fill(p.rule))
            .child(preview(s, &p).grow(1.0).min_w(0.0)),
    };

    let body = if s.settings.outline {
        row()
            .w_full()
            .h_full()
            .child(outline::sidebar(s, &p))
            .child(el().w(1.0).h_full().fill(p.rule))
            .child(col().grow(1.0).min_w(0.0).h_full().child(body))
    } else {
        body
    };

    let mut root = col()
        .w_full()
        .h_full()
        .fill(p.paper)
        .child(header(s, &p, insets.leading, insets.trailing, &kit, &mut layer));
    if s.conflict {
        root = root.child(conflict_bar(s, &p));
    } else if s.pending.is_some() {
        root = root.child(unsaved_bar(s, &p));
    } else if let Some(notice) = &s.notice {
        root = root.child(notice_bar(s, notice, &p));
    }
    if let Some(f) = &s.find {
        root = root.child(find::bar(f, s, &p));
    }
    let root = root
        .child(col().key("body").w_full().grow(1.0).min_h(0.0).child(body))
        .child(status(s, &p))
        // Dropping a Markdown file anywhere on the window opens it; a picture goes in.
        .accepts_files(crate::app::accepts_drop)
        .on_drop_files(|s: &mut State, paths, tx: &mut Tx| s.open_dropped(paths, tx))
        // The editor's own menu offers Spellcheck too; it's the same setting.
        .on_spellcheck(s.settings.spellcheck, |s: &mut State, on, _| s.change(|o| o.spellcheck = on));
    rune_kit::root(root, layer)
}

// ---- Header --------------------------------------------------------------------------------

fn header(s: &State, p: &Palette, lead: f32, trail: f32, kit: &Kit, layer: &mut Vec<El>) -> El {
    row()
        .key("header")
        .window_drag()
        .w_full()
        .h(HEADER_H)
        .pl(12.0 + lead)
        .pr(12.0 + trail)
        .items_center()
        .justify_between()
        .child(file_menu(s, p, kit, layer).shrink())
        .child(row().items_center().gap(8.0).child(view_menu(s, p, kit, layer)).child(modes(s, p)))
}

/// A quiet header button that opens `popup`.
fn menu_button(s: &State, p: &Palette, key: &'static str, label: &'static str, popup: Popup) -> El {
    row()
        .key(key)
        .role("button")
        .label(label)
        .expanded(s.popup == Some(popup))
        .focusable(true)
        .h(30.0)
        .px(8.0)
        .gap(6.0)
        .items_center()
        .radius(6.0)
        .hover_fill(p.hover)
        .on_press(move |s: &mut State, _: &mut Tx| s.toggle_popup(popup))
}

/// A header menu in Ding's colours.
fn menu(key: &'static str, trigger: El, open: bool, p: &Palette) -> Menu {
    Menu::new(key)
        .trigger(trigger)
        .open(open)
        .on_close(|s: &mut State| s.popup = None)
        .surface_fill(p.paper)
        .border_color(p.rule)
        .selected_fill(p.hover)
        .check_color(p.brass)
}

/// The file's name, which opens recent files, Open and New.
fn file_menu(s: &State, p: &Palette, kit: &Kit, layer: &mut Vec<El>) -> El {
    let dot = el().key("dirty-dot").size(6.0, 6.0).radius(3.0);
    let dot = if s.doc.dirty() { dot.fill(p.brass).label("Unsaved changes") } else { dot };
    let trigger = menu_button(s, p, "file-button", "Recent files", Popup::File)
        .child(text(s.doc.name()).font(CHROME).color(p.ink).truncate())
        .child(icon(&CHEVRON, 12.0).color(p.graphite))
        .child(dot);
    let mut menu = menu("file-menu", trigger, s.popup == Some(Popup::File), p)
        .min_width(300.0)
        .max_width(420.0);
    let recent: Vec<_> = s.session.recent().into_iter().filter(|r| Some(r) != s.doc.path.as_ref()).collect();
    menu = menu.group_label(if recent.is_empty() { "No recent files yet" } else { "Recent" });
    for (i, path) in recent.into_iter().enumerate() {
        let name = path.file_name().map_or_else(|| path.display().to_string(), |n| n.to_string_lossy().into_owned());
        let place = path.parent().map(home_relative).unwrap_or_default();
        menu = menu.item(
            MenuItem::new(name)
                .key(format!("recent-{i}"))
                .description(place)
                .on_select_tx(move |s: &mut State, tx: &mut Tx| s.open_recent(path.clone(), tx)),
        );
    }
    menu = menu
        .separator()
        .item(MenuItem::new("Open…").key("menu-open").shortcut(keys::OPEN.label()).on_select_tx(|s: &mut State, tx: &mut Tx| s.request(Then::Open, tx)))
        .item(MenuItem::new("New").key("menu-new").shortcut(keys::NEW.label()).on_select_tx(|s: &mut State, tx: &mut Tx| s.request(Then::New, tx)))
        .separator();
    for format in Export::ALL {
        menu = menu.item(
            MenuItem::new(format!("Export as {}…", format.name()))
                .key(format!("export-{}", format.extension()))
                .on_select_tx(move |s: &mut State, tx: &mut Tx| s.export(format, tx)),
        );
    }
    if s.opens_markdown == Some(false) {
        menu = menu.separator().item(
            MenuItem::new(format!("Open Markdown files with {APP_NAME}"))
                .key("make-default")
                .description("When you double-click them")
                .on_select(State::open_markdown_with_ding),
        );
    }
    menu.separator().group_label(format!("{APP_NAME} {VERSION}")).build(kit, layer)
}

/// `dir` with the home folder shown as `~`.
pub fn home_relative(dir: &Path) -> String {
    match std::env::home_dir().and_then(|home| dir.strip_prefix(home).ok().map(Path::to_path_buf)) {
        Some(rest) if rest.as_os_str().is_empty() => "~".into(),
        Some(rest) => format!("~/{}", rest.display()),
        None => dir.display().to_string(),
    }
}

/// Outline, focus, spelling, zoom and line width.
fn view_menu(s: &State, p: &Palette, kit: &Kit, layer: &mut Vec<El>) -> El {
    let o = s.settings;
    let trigger = menu_button(s, p, "view-button", "View options", Popup::View)
        .child(text("View").font(CHROME).color(p.graphite))
        .child(icon(&CHEVRON, 12.0).color(p.graphite));
    let toggle = |key: &'static str, label: &'static str, on: bool, chord: keys::Chord, f: fn(&mut crate::session::Settings)| {
        MenuItem::new(label).key(key).checked(on).shortcut(chord.label()).on_select(move |s: &mut State| s.change(f))
    };
    let zoom = |key: &'static str, label: &'static str, chord: keys::Chord, step: i32| {
        MenuItem::new(label).key(key).shortcut(chord.label()).on_select(move |s: &mut State| s.zoom(step))
    };
    let mut menu = menu("view-menu", trigger, s.popup == Some(Popup::View), p)
        .min_width(260.0)
        .item(toggle("view-outline", "Outline", o.outline, keys::OUTLINE, |o| o.outline ^= true))
        .item(toggle("view-focus", "Focus on the paragraph", o.focus, keys::FOCUS, |o| o.focus ^= true))
        .item(toggle("view-spelling", "Check spelling", o.spellcheck, keys::SPELLING, |o| o.spellcheck ^= true))
        .separator()
        .item(zoom("view-zoom-in", "Bigger text", keys::ZOOM_IN, 1))
        .item(zoom("view-zoom-out", "Smaller text", keys::ZOOM_OUT, -1))
        .item(zoom("view-zoom-reset", "Actual size", keys::ZOOM_RESET, 0).description(format!("Now {:.0}%", o.zoom * 100.0)))
        .separator()
        .group_label("Line width");
    for (width, label) in Width::ALL {
        menu = menu.item(
            MenuItem::new(label)
                .key(format!("view-width-{label}"))
                .radio(o.width == width)
                .on_select(move |s: &mut State| s.set_width(width)),
        );
    }
    if s.opens_markdown == Some(false) {
        menu = menu.separator().item(
            MenuItem::new(format!("Open Markdown files with {APP_NAME}"))
                .key("make-default")
                .description("When you double-click them")
                .on_select(State::open_markdown_with_ding),
        );
    }
    menu.separator().group_label(format!("{APP_NAME} {VERSION}")).build(kit, layer)
}

/// Write · Live · Split · Read as plain words; a short brass bar under the current one springs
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

/// The Markdown source: plain with syntax in graphite, or `live`, dressed as the page.
fn editor(s: &State, p: &Palette, live: bool) -> El {
    let doc = &s.doc;
    let zoom = s.settings.zoom;
    let field = if live {
        let page = theme::page(p, zoom);
        let caret = doc.edit.focused.then_some(doc.edit.anchor..doc.edit.focus);
        let mut d = live::dress(&doc.text, &doc.marks, caret, &page, p);
        // Each loaded image shows under its line; its markup hides unless the line is edited.
        let mut pictures = Vec::new();
        for (r, editing) in &d.images {
            if let Some((image, [w, h])) = s.pictures.get(doc, &doc.text[r.clone()]) {
                let max_w = measure(s) - 2.0 * PANE_PAD_X;
                let scale = (max_w / w).min(PICTURE_MAX_H * zoom / h).min(1.0);
                let (w, h) = (w * scale, h * scale);
                let frame = el().size(w, h).radius(6.0).clip_rounded(6.0).pixels_fit(image.pixels(), SurfaceFit::Fit);
                pictures.push((r.end, h + 2.0 * PICTURE_GAP, row().py(PICTURE_GAP).child(frame)));
                if !editing {
                    d.conceal.push(live::image_markup(&doc.text, r.clone()));
                }
            }
        }
        d.spans.extend(focus_dimming(s, p));
        // Spans go last: each of these calls maps every span through what's hidden, so setting
        // them once, after the rest, halves the cost in a long document.
        let mut field = text_input(&doc.edit, page.body)
            .label("Document")
            .conceal(d.conceal)
            .replace_ranges(d.replace)
            .strikes(d.strikes)
            .spans(d.spans);
        for (at, height, picture) in pictures {
            field = field.line_widget(at, height, picture);
        }
        field
            .on_input_press(|s: &mut State, press, tx: &mut Tx| s.press_in_editor(press.glyph_offset(), tx))
    } else {
        let spans: Vec<Span> = doc
            .marks
            .iter()
            .filter_map(|(r, mark)| match mark {
                m if m.is_syntax() => Some(Span::new(r.start, r.end).color(p.graphite)),
                Mark::Heading(_) => Some(Span::new(r.start, r.end).weight(600.0)),
                _ => None,
            })
            .chain(focus_dimming(s, p))
            .collect();
        text_input(&doc.edit, theme::editor(zoom)).label("Markdown source").spans(spans)
    };
    let headings = outline::headings(&doc.text, &doc.marks);
    let field = field
        .text_highlights(find::highlights(s, p).into_iter().chain(outline::editor_marks(&headings)))
        .spellcheck(s.settings.spellcheck)
        .spellcheck_skip(marks::unspelled(&doc.text, &doc.marks))
        .field_menu(|_, _, menu| keep_learned_words(menu), |s: &mut State, id, menu, _| {
            if let (ADD_WORD, Some(word)) = (id, menu.misspelled_word()) {
                s.add_word(word);
            }
        })
        .key("editor")
        .placeholder("Start writing", p.graphite)
        .color(p.ink)
        .caret(p.brass, p.selection)
        .return_inserts_newline(true)
        .w_full()
        .max_w(measure(s))
        .self_center()
        .px(PANE_PAD_X)
        .pt(PANE_PAD_TOP)
        .pb(48.0)
        .on_input_paste(|s: &mut State, content, tx: &mut Tx| s.paste(content, tx))
        .on_edit(|s: &mut State| &mut s.doc.edit)
        .on_input_change(|s: &mut State, tx: &mut Tx| s.after_edit(tx))
        .animate_edit_layout();
    // The field grows with its text; the pane scrolls it, as rune-kit's TextArea does.
    col().key(EDITOR_PANE).w_full().h_full().scroll(ScrollSpec::default()).child(field)
}

/// In focus mode, everything but the paragraph being written fades back.
fn focus_dimming(s: &State, p: &Palette) -> Vec<Span> {
    let doc = &s.doc;
    if !s.settings.focus || !doc.edit.focused {
        return Vec::new();
    }
    let here = live::paragraph(&doc.text, doc.edit.focus);
    [0..here.start, here.end..doc.text.len()]
        .into_iter()
        .filter(|r| !r.is_empty())
        .map(|r| Span::new(r.start, r.end).color(p.dim))
        .collect()
}

fn preview(s: &State, p: &Palette) -> El {
    let content = if s.doc.text.trim().is_empty() {
        let hint = match s.mode {
            Mode::Read => "This document is empty. Press Ctrl+1 or Ctrl+2 to write.",
            _ => "The preview appears here as you write.",
        };
        text(hint).font(QUIET).color(p.graphite)
    } else {
        let (source, keys) = s.preview.source(&s.doc);
        Markdown::from_shared(source)
            .key("preview")
            // Keyed by heading, so the outline can scroll to them.
            .block_keys(keys)
            .render(&theme::markdown(p, s.settings.zoom))
    };
    col()
        .key("preview-pane")
        .w_full()
        .h_full()
        .scroll(ScrollSpec::default())
        .child(col().w_full().max_w(measure(s)).self_center().px(PANE_PAD_X).pt(PANE_PAD_TOP + 2.0).pb(48.0).child(content))
}

// ---- Bars ----------------------------------------------------------------------------------

fn status(s: &State, p: &Palette) -> El {
    let words = match s.doc.words {
        0 => String::new(),
        1 => "1 word".to_string(),
        n => format!("{n} words"),
    };
    let zoom = match s.settings.zoom {
        1.0 => String::new(),
        z => format!("{:.0}%", z * 100.0),
    };
    row()
        .key("status")
        .role("status")
        .w_full()
        .h(STATUS_H)
        .px(20.0)
        .gap(16.0)
        .items_center()
        .justify_end()
        .child(text(zoom).font(QUIET).color(p.graphite))
        .child(text(words).font(QUIET).color(p.graphite))
}

/// A text button for the bars; `primary` is the one Return would mean.
fn bar_button(p: &Palette, key: &'static str, label: &'static str, primary: bool, f: fn(&mut State, &mut Tx)) -> El {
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
}

/// A question across the window, with its answers on the right.
fn question_bar(key: &'static str, question: String, p: &Palette) -> El {
    row()
        .key(key)
        .role("alert")
        .w_full()
        .h(44.0)
        .pl(20.0)
        .pr(12.0)
        .gap(4.0)
        .items_center()
        .fill(p.raised)
        .child(text(question).font(CHROME).color(p.ink).grow(1.0).truncate())
}

fn unsaved_bar(s: &State, p: &Palette) -> El {
    question_bar("unsaved-bar", format!("Save changes to {}?", s.doc.name()), p)
        .child(bar_button(p, "unsaved-cancel", "Cancel", false, |s, _| s.cancel_pending()))
        .child(bar_button(p, "unsaved-discard", "Don't save", false, State::discard_and_continue))
        .child(bar_button(p, "unsaved-save", "Save", true, State::save_and_continue))
}

fn conflict_bar(s: &State, p: &Palette) -> El {
    let question = format!("{} changed on disk while you were editing. Which version stays?", s.doc.name());
    question_bar("conflict-bar", question, p)
        .child(bar_button(p, "conflict-theirs", "The one on disk", false, State::take_theirs))
        .child(bar_button(p, "conflict-mine", "Mine", true, State::keep_mine))
}

fn notice_bar(s: &State, notice: &str, p: &Palette) -> El {
    let mut bar = row()
        .key("notice")
        .role("status")
        .w_full()
        .pl(20.0)
        .pr(12.0)
        .py(8.0)
        .gap(4.0)
        .items_center()
        .fill(p.raised)
        .child(text(notice).font(CHROME).color(p.ink).wrap().grow(1.0));
    if s.exported.is_some() {
        bar = bar.child(bar_button(p, "notice-open", "Open", true, State::open_export));
    }
    bar.child(bar_button(p, "notice-dismiss", "OK", false, State::dismiss_notice))
}

// ---- Icons ---------------------------------------------------------------------------------

/// Marks a header button that opens a menu.
static CHEVRON: Icon = Icon {
    name: "ding-chevron",
    view: 16.0,
    body: r#"<path d="M4.5 6.5L8 10l3.5-3.5" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round"/>"#,
};

const ADD_WORD: &str = "add-word";

/// The editor's menu with Rune's Learn Spelling, which on Linux lasts until Ding closes, swapped
/// for an item that also keeps the word in the session.
fn keep_learned_words(menu: PopupMenu) -> PopupMenu {
    menu.entries().iter().fold(PopupMenu::new(), |out, entry| match entry {
        PopupEntry::Item(item) if item.id() == "learn-spelling" => {
            out.item(PopupItem::new(ADD_WORD, "Add to Dictionary"))
        }
        PopupEntry::Item(item) => out.item(item.clone()),
        PopupEntry::Separator => out.separator(),
        PopupEntry::Submenu { title, menu, enabled } => out.submenu_enabled(title.clone(), menu.clone(), *enabled),
        _ => out,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_editor_menu_keeps_added_words() {
        let rune_menu = PopupMenu::new()
            .item(PopupItem::new("suggestion-0", "Ding"))
            .separator()
            .item(PopupItem::new("learn-spelling", "Learn Spelling"))
            .separator()
            .item(PopupItem::new("copy", "Copy"));
        let menu = keep_learned_words(rune_menu);
        let ids: Vec<&str> = menu
            .entries()
            .iter()
            .map(|e| match e {
                PopupEntry::Item(i) => i.id(),
                _ => "-",
            })
            .collect();
        assert_eq!(ids, ["suggestion-0", "-", ADD_WORD, "-", "copy"]);
    }
}
