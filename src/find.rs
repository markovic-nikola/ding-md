//! Find and replace: the bar under the header, its matching, and what it does to the document.
//! Matching ignores case unless asked not to, and can keep to whole words; each replacement is
//! one undoable edit.

use std::ops::Range;

use rune::{El, TextEdit, TextHighlight, Tx, el, row, text, text_input};

use crate::app::State;
use crate::session::Settings;
use crate::theme::{CHROME, Palette, QUIET};

/// The current match's highlight, which scrolls into view.
pub const CURRENT: &str = "find-current";

pub struct Find {
    pub query: TextEdit,
    pub replacement: TextEdit,
    /// Whether the replace field shows.
    pub replacing: bool,
    /// Index of the current match.
    pub current: usize,
}

impl Find {
    pub fn new(query: &str, replacing: bool) -> Self {
        let mut query = TextEdit::new(query.to_string());
        query.set_selection(0, query.text.len());
        Find { query, replacement: TextEdit::new(String::new()), replacing, current: 0 }
    }
}

/// Every place `query` occurs in `text`, without overlaps, matching case and whole words as
/// the settings say.
pub fn matches(text: &str, query: &str, how: Settings) -> Vec<Range<usize>> {
    let mut out = Vec::new();
    if query.is_empty() {
        return out;
    }
    let word = |c: Option<char>| c.is_some_and(|c| c.is_alphanumeric() || c == '_');
    let mut i = 0;
    while i < text.len() {
        let found = match_at(&text[i..], query, how.match_case).filter(|len| {
            !how.whole_word || (!word(text[..i].chars().next_back()) && !word(text[i + len..].chars().next()))
        });
        match found {
            Some(len) => {
                out.push(i..i + len);
                i += len;
            }
            None => i += text[i..].chars().next().map_or(1, char::len_utf8),
        }
    }
    out
}

/// The byte length of the match of `query` at the start of `s`, if there is one.
fn match_at(s: &str, query: &str, case: bool) -> Option<usize> {
    let mut chars = s.char_indices();
    for q in query.chars() {
        let (_, c) = chars.next()?;
        let same = if case { c == q } else { c.to_lowercase().eq(q.to_lowercase()) };
        if !same {
            return None;
        }
    }
    Some(chars.next().map_or(s.len(), |(i, _)| i))
}

/// The first match at or after `at`, wrapping to the first.
pub fn nearest(matches: &[Range<usize>], at: usize) -> usize {
    matches.iter().position(|m| m.start >= at).unwrap_or(0)
}

/// The text with every match replaced, covering only first to last match, so the edit is small.
pub fn replace_all(text: &str, matches: &[Range<usize>], with: &str) -> Option<(Range<usize>, String)> {
    let (first, last) = (matches.first()?, matches.last()?);
    let mut out = String::new();
    let mut at = first.start;
    for m in matches {
        out.push_str(&text[at..m.start]);
        out.push_str(with);
        at = m.end;
    }
    Some((first.start..last.end, out))
}

// ---- View ----------------------------------------------------------------------------------

/// Highlights for the editor: every match, the current one stronger and keyed for scrolling.
pub fn highlights(s: &State, p: &Palette) -> Vec<TextHighlight> {
    let Some(find) = &s.find else { return Vec::new() };
    matches(&s.doc.text, &find.query.text, s.settings)
        .into_iter()
        .enumerate()
        .map(|(i, m)| match i == find.current {
            true => TextHighlight::new(m, p.match_current).key(CURRENT),
            false => TextHighlight::new(m, p.match_other),
        })
        .collect()
}

pub fn bar(find: &Find, s: &State, p: &Palette) -> El {
    let found = matches(&s.doc.text, &find.query.text, s.settings);
    let count = match (find.query.text.is_empty(), found.len()) {
        (true, _) => String::new(),
        (false, 0) => "No matches".into(),
        (false, n) => format!("{} of {n}", find.current.min(n - 1) + 1),
    };
    let field = |edit: &TextEdit, key: &'static str, hint: &'static str| {
        text_input(edit, CHROME)
            .key(key)
            .label(hint)
            .placeholder(hint, p.graphite)
            .color(p.ink)
            .caret(p.brass, p.selection)
            .single_line()
            .w(220.0)
            .px(10.0)
            .py(6.0)
            .radius(6.0)
            .fill(p.paper)
            .border(1.0, p.rule)
    };
    let button = |key: &'static str, label: &'static str, enabled: bool, f: fn(&mut State, &mut Tx)| {
        let b = el().key(key).role("button").label(label).px(10.0).h(28.0).items_center().radius(6.0);
        let face = text(label).font(CHROME).color(if enabled { p.ink } else { p.graphite });
        if enabled { b.focusable(true).hover_fill(p.hover).on_press(move |s: &mut State, tx: &mut Tx| f(s, tx)) } else { b }
            .child(face)
    };
    // An option that stays pressed: brass while on.
    let option = |key: &'static str, face: &'static str, label: &'static str, on: bool, alt: &'static str| {
        el().key(key)
            .role("switch")
            .checked(on)
            .label(label)
            .help(label)
            .help_keys(["Alt", alt])
            .focusable(true)
            .w(30.0)
            .h(28.0)
            .center()
            .radius(6.0)
            .hover_fill(p.hover)
            .child(text(face).font(CHROME).color(if on { p.brass } else { p.graphite }))
    };
    let any = !found.is_empty();

    let mut bar = row()
        .key("find-bar")
        .role("search")
        .w_full()
        .h(44.0)
        .pl(20.0)
        .pr(12.0)
        .gap(6.0)
        .items_center()
        .fill(p.raised)
        .child(
            field(&find.query, "find", "Find")
                .on_edit(|s: &mut State| &mut s.find.as_mut().expect("find bar is open").query)
                .on_input_change(|s: &mut State, tx: &mut Tx| s.find_changed(tx))
                .on_submit(|s: &mut State, tx: &mut Tx| s.find_step(1, tx)),
        )
        .child(
            option("find-case", "Aa", "Match case", s.settings.match_case, "C")
                .on_press(|s: &mut State, tx: &mut Tx| s.change_find(|o| o.match_case ^= true, tx)),
        )
        .child(
            option("find-word", "W", "Whole words", s.settings.whole_word, "W")
                .on_press(|s: &mut State, tx: &mut Tx| s.change_find(|o| o.whole_word ^= true, tx)),
        )
        .child(text(count).font(QUIET).color(p.graphite).w(72.0))
        .child(button("find-prev", "Previous", any, |s, tx| s.find_step(-1, tx)).help_keys(["Ctrl", "Shift", "G"]))
        .child(button("find-next", "Next", any, |s, tx| s.find_step(1, tx)).help_keys(["Ctrl", "G"]));
    if find.replacing {
        bar = bar
            .child(el().a11y_hidden().w(1.0).h(16.0).mx(6.0).fill(p.rule))
            .child(
                field(&find.replacement, "replace", "Replace with")
                    .on_edit(|s: &mut State| &mut s.find.as_mut().expect("find bar is open").replacement)
                    .on_submit(|s: &mut State, tx: &mut Tx| s.replace_current(tx)),
            )
            .child(button("replace-one", "Replace", any, State::replace_current))
            .child(button("replace-all", "Replace all", any, State::replace_every));
    }
    bar.child(el().grow(1.0)).child(button("find-close", "Done", true, |s, tx| s.close_find(tx)))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn found<'a>(text: &'a str, query: &str, how: Settings) -> Vec<&'a str> {
        matches(text, query, how).into_iter().map(|r| &text[r]).collect()
    }

    #[test]
    fn matches_ignore_case_and_keep_byte_ranges() {
        let any = Settings::default();
        let text = "Ding, ding — DÏNG and dïng";
        assert_eq!(found(text, "ding", any), vec!["Ding", "ding"]);
        assert_eq!(found(text, "dïng", any), vec!["DÏNG", "dïng"]);
        assert!(matches(text, "", any).is_empty());
        assert_eq!(matches("aaaa", "aa", any), vec![0..2, 2..4]);
    }

    #[test]
    fn case_and_whole_words_narrow_the_matches() {
        let text = "Ding is adding dings to ding_bat, ding.";
        let case = Settings { match_case: true, ..Settings::default() };
        let word = Settings { whole_word: true, ..Settings::default() };
        assert_eq!(found(text, "Ding", case), vec!["Ding"]);
        assert_eq!(matches(text, "ding", word).iter().map(|r| r.start).collect::<Vec<_>>(), vec![0, 34]);
        assert_eq!(found("dïng, dïngs", "DÏNG", word), vec!["dïng"]);
    }

    #[test]
    fn nearest_wraps_to_the_first() {
        let m = vec![2..4, 8..10];
        assert_eq!((nearest(&m, 0), nearest(&m, 5), nearest(&m, 9)), (0, 1, 0));
    }

    #[test]
    fn replace_all_covers_first_to_last_match() {
        let text = "a cat, a cat";
        let (range, with) = replace_all(text, &matches(text, "cat", Settings::default()), "dog").unwrap();
        assert_eq!((range, with.as_str()), (2..12, "dog, a dog"));
    }
}
