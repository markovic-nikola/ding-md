//! Help while typing: lists and quotes that carry on at Return, Tab to indent list items and to
//! move between table cells (keeping the columns lined up), a link pasted over words, and
//! images put in as Markdown. Each is one replacement, so one undo takes it back.

use std::ops::Range;
use std::path::{Component, Path, PathBuf};

use crate::format::{Change, Prefix, line_bounds, parse, replace_lines};
use crate::marks;

// ---- Return --------------------------------------------------------------------------------

/// Return inside a list item or quote: the next line starts with the same marker (the next
/// number, an unticked box). On an empty item, Return ends the list instead: a nested item
/// steps out a level, a top one loses its marker.
pub fn on_return(text: &str, sel: (usize, usize)) -> Option<Change> {
    let at = sel.0;
    if sel.0 != sel.1 {
        return None;
    }
    let line = line_bounds(text, at, at);
    let words = &text[line.clone()];
    let p = parse(words);
    let listed = matches!(p.prefix, Prefix::Bullet | Prefix::Number | Prefix::Task);
    if !(listed || p.quoted && p.prefix == Prefix::None) || at < line.start + p.body {
        return None;
    }
    let marker = &words[..p.body];
    if words[p.body..].trim().is_empty() {
        let indent = words.len() - words.trim_start().len();
        let step = if listed { list_width(words) } else { 0 };
        let range = if indent > 0 && listed {
            line.start..line.start + indent.min(step)
        } else {
            line.start..line.start + p.body
        };
        // The caret stays at the end of the line: after the marker when one is left.
        let end = line.end - range.len();
        return Some(Change { range, text: String::new(), select: (end, end) });
    }
    let next = next_marker(marker, p.lead, p.prefix);
    let end = at + 1 + next.len();
    Some(Change { range: at..at, text: format!("\n{next}"), select: (end, end) })
}

/// The marker for the item after one marked `marker`, whose list syntax starts at `lead`.
fn next_marker(marker: &str, lead: usize, prefix: Prefix) -> String {
    let (before, item) = marker.split_at(lead);
    match prefix {
        Prefix::Number => {
            let digits = item.bytes().take_while(u8::is_ascii_digit).count();
            let n: u64 = item[..digits].parse().unwrap_or(0);
            format!("{before}{}{}", n + 1, &item[digits..])
        }
        Prefix::Task => format!("{before}{}[ ] ", &item[..item.len() - 4]),
        _ => marker.to_string(),
    }
}

/// How far a nested item of `line` steps in: the width of its list marker.
fn list_width(line: &str) -> usize {
    marks::list_marker(line.trim_start()).map_or(2, |(n, _)| n)
}

// ---- Tab -----------------------------------------------------------------------------------

/// Tab (or Shift+Tab, `back`): in a table, to the next (or previous) cell, lining the columns up
/// first; on list items, in (or out) a level. Elsewhere, nothing: the key does what it would.
pub fn on_tab(text: &str, sel: (usize, usize), back: bool) -> Option<Change> {
    table_tab(text, sel, back).or_else(|| indent(text, sel, back))
}

/// Indents (or outdents) every list item the selection touches, as long as all of them are.
fn indent(text: &str, sel: (usize, usize), back: bool) -> Option<Change> {
    let range = line_bounds(text, sel.0, sel.1);
    let lines: Vec<&str> = text[range.clone()].split('\n').collect();
    let listed = |l: &&str| matches!(parse(l).prefix, Prefix::Bullet | Prefix::Number | Prefix::Task);
    if !lines.iter().all(listed) {
        return None;
    }
    let moved: Vec<String> = lines
        .iter()
        .map(|l| {
            let step = list_width(l);
            if back {
                l[indent_of(l).min(step)..].to_string()
            } else {
                format!("{}{l}", " ".repeat(step))
            }
        })
        .collect();
    if moved.iter().zip(&lines).all(|(n, o)| n == o) {
        // Already at the left edge: claim the key anyway, so focus doesn't leave the editor.
        return Some(Change { range: sel.0..sel.0, text: String::new(), select: sel });
    }
    // Numbered items count again at both the level they left and the one they joined, down to
    // the end of the list.
    let levels: Vec<usize> = lines.iter().copied().chain(moved.iter().map(String::as_str)).map(indent_of).collect();
    let rest = list_rest(text, range.end);
    let old: Vec<&str> = lines.iter().copied().chain(text[range.end..rest].split('\n').skip(1)).collect();
    let above: Vec<&str> = text[..range.start].split('\n').collect();
    let above = &above[..above.len() - 1];
    let mut all: Vec<String> = above.iter().map(|l| l.to_string()).collect();
    for (i, line) in old.iter().enumerate() {
        let line = moved.get(i).cloned().unwrap_or_else(|| line.to_string());
        let line = if levels.contains(&indent_of(&line)) { renumbered(&all, &line) } else { line };
        all.push(line);
    }
    Some(replace_lines(range.start..rest, sel, &old, &all[above.len()..]))
}

fn indent_of(line: &str) -> usize {
    line.len() - line.trim_start_matches(' ').len()
}

/// Where the list that ends a line at `end` stops: after its last item or the lines that carry
/// one on (indented ones, and blank lines between items).
fn list_rest(text: &str, end: usize) -> usize {
    let mut rest = end;
    let mut at = end;
    while at < text.len() {
        let line = line_bounds(text, at + 1, at + 1);
        let words = &text[line.clone()];
        let item = matches!(parse(words).prefix, Prefix::Bullet | Prefix::Number | Prefix::Task);
        if item || (!words.trim().is_empty() && indent_of(words) > 0) {
            rest = line.end;
        } else if !words.trim().is_empty() {
            break;
        }
        at = line.end;
    }
    rest
}

/// A numbered item with the number it has after the lines `above`: one more than the item
/// before it at its level, or 1 when it starts that level.
fn renumbered(above: &[String], line: &str) -> String {
    let p = parse(line);
    if p.prefix != Prefix::Number {
        return line.to_string();
    }
    let level = indent_of(line);
    let mut n = 1;
    for prev in above.iter().rev() {
        if prev.trim().is_empty() || indent_of(prev) > level {
            continue;
        }
        let q = parse(prev);
        if indent_of(prev) == level && q.prefix == Prefix::Number {
            n = number(prev, q.lead).map_or(1, |m| m + 1);
        }
        break;
    }
    let digits = line[p.lead..].bytes().take_while(u8::is_ascii_digit).count();
    format!("{}{n}{}", &line[..p.lead], &line[p.lead + digits..])
}

fn number(line: &str, lead: usize) -> Option<u64> {
    let digits = line[lead..].bytes().take_while(u8::is_ascii_digit).count();
    line[lead..lead + digits].parse().ok()
}

// ---- Tables --------------------------------------------------------------------------------

/// A table's rows: the lines starting with `|` around byte `at`.
fn table_around(text: &str, at: usize) -> Option<Range<usize>> {
    let is_row = |l: &str| l.trim_start().starts_with('|');
    let here = line_bounds(text, at, at);
    if !is_row(&text[here.clone()]) {
        return None;
    }
    let mut start = here.start;
    while start > 0 {
        let above = line_bounds(text, start - 1, start - 1);
        if !is_row(&text[above.clone()]) {
            break;
        }
        start = above.start;
    }
    let mut end = here.end;
    while end < text.len() {
        let below = line_bounds(text, end + 1, end + 1);
        if !is_row(&text[below.clone()]) {
            break;
        }
        end = below.end;
    }
    Some(start..end)
}

/// A row's cells, without the outer pipes; `\|` stays inside a cell.
fn cells(row: &str) -> Vec<String> {
    let row = row.trim();
    let row = row.strip_prefix('|').unwrap_or(row);
    let row = if row.ends_with('|') && !row.ends_with("\\|") { &row[..row.len() - 1] } else { row };
    let mut out = vec![String::new()];
    let mut chars = row.chars().peekable();
    while let Some(c) = chars.next() {
        match c {
            '\\' if chars.peek() == Some(&'|') => {
                out.last_mut().expect("one cell at least").push_str("\\|");
                chars.next();
            }
            '|' => out.push(String::new()),
            c => out.last_mut().expect("one cell at least").push(c),
        }
    }
    out.into_iter().map(|c| c.trim().to_string()).collect()
}

fn is_delimiter(cells: &[String]) -> bool {
    cells.iter().all(|c| !c.is_empty() && c.contains('-') && c.chars().all(|ch| matches!(ch, '-' | ':')))
}

/// The table with every column padded to its widest cell. Returns the lines, and where each
/// cell's words sit in the result, by row and column.
fn align(rows: &[Vec<String>]) -> (String, Vec<Vec<Range<usize>>>) {
    let columns = rows.iter().map(Vec::len).max().unwrap_or(1);
    let width = |c: &str| c.chars().count();
    let widths: Vec<usize> = (0..columns)
        .map(|col| {
            rows.iter()
                .filter(|r| !is_delimiter(r))
                .filter_map(|r| r.get(col))
                .map(|c| width(c))
                .max()
                .unwrap_or(0)
                .max(3)
        })
        .collect();
    let mut out = String::new();
    let mut spans = Vec::new();
    for (i, row) in rows.iter().enumerate() {
        if i > 0 {
            out.push('\n');
        }
        let delimiter = is_delimiter(row);
        let mut places = Vec::new();
        out.push('|');
        for (col, w) in widths.iter().enumerate() {
            let cell = row.get(col).map_or("", String::as_str);
            out.push(' ');
            let start = out.len();
            if delimiter {
                let (left, right) = (cell.starts_with(':'), cell.len() > 1 && cell.ends_with(':'));
                let dashes = w - usize::from(left) - usize::from(right);
                out.push_str(&format!("{}{}{}", if left { ":" } else { "" }, "-".repeat(dashes), if right { ":" } else { "" }));
            } else {
                out.push_str(cell);
                out.push_str(&" ".repeat(w - width(cell)));
            }
            places.push(start..start + cell.len());
            out.push_str(" |");
        }
        spans.push(places);
    }
    (out, spans)
}

/// Tab in a table: line the columns up, then select the next cell's words (a new row after the
/// last cell). Shift+Tab goes back; the delimiter row is skipped both ways.
fn table_tab(text: &str, sel: (usize, usize), back: bool) -> Option<Change> {
    let range = table_around(text, sel.0)?;
    let lines: Vec<&str> = text[range.clone()].split('\n').collect();
    let mut rows: Vec<Vec<String>> = lines.iter().map(|l| cells(l)).collect();

    // Where the caret is: its row, and its column by the pipes before it.
    let mut row = 0;
    let mut at = range.start;
    for (i, l) in lines.iter().enumerate() {
        if sel.0 <= at + l.len() {
            row = i;
            break;
        }
        at += l.len() + 1;
    }
    let before = &lines[row][..(sel.0 - at).min(lines[row].len())];
    let col = before.trim_start().strip_prefix('|').unwrap_or(before).matches('|').count();

    let columns = rows.iter().map(Vec::len).max().unwrap_or(1);
    let cells_in_order: Vec<(usize, usize)> = (0..rows.len())
        .filter(|&r| !is_delimiter(&rows[r]))
        .flat_map(|r| (0..columns).map(move |c| (r, c)))
        .collect();
    let here = cells_in_order.iter().position(|&(r, c)| r == row && c == col.min(columns - 1)).unwrap_or(0);
    let target = if back {
        cells_in_order[here.saturating_sub(1)]
    } else if here + 1 < cells_in_order.len() {
        cells_in_order[here + 1]
    } else {
        rows.push(vec![String::new(); columns]);
        (rows.len() - 1, 0)
    };
    let (table, places) = align(&rows);
    let cell = places[target.0][target.1].clone();
    Some(Change {
        range: range.clone(),
        text: table,
        select: (range.start + cell.start, range.start + cell.end),
    })
}

// ---- Paste ---------------------------------------------------------------------------------

/// A web address pasted over words on one line makes them a link to it.
pub fn link_paste(text: &str, sel: (usize, usize), pasted: &str) -> Option<Change> {
    let url = pasted.trim();
    let is_url = (url.starts_with("https://") || url.starts_with("http://") || url.starts_with("mailto:"))
        && !url.contains(char::is_whitespace);
    let words = &text[sel.0..sel.1];
    if !is_url || words.is_empty() || words.contains('\n') {
        return None;
    }
    let link = format!("[{words}]({url})");
    let end = sel.0 + link.len();
    Some(Change { range: sel.0..sel.1, text: link, select: (end, end) })
}

// ---- Images --------------------------------------------------------------------------------

/// The image extensions Ding puts in as pictures.
pub const IMAGE_EXTENSIONS: &[&str] = &["png", "jpg", "jpeg", "gif", "webp", "svg", "bmp"];

pub fn is_image(path: &Path) -> bool {
    path.extension()
        .and_then(|e| e.to_str())
        .is_some_and(|e| IMAGE_EXTENSIONS.iter().any(|x| x.eq_ignore_ascii_case(e)))
}

/// Puts `markup` (an image) on a line of its own at the caret.
pub fn insert_block(text: &str, sel: (usize, usize), markup: &str) -> Change {
    let (start, end) = sel;
    let before = if start == 0 || text[..start].ends_with('\n') { "" } else { "\n" };
    let after = if end == text.len() || text[end..].starts_with('\n') { "" } else { "\n" };
    let inserted = format!("{before}{markup}{after}");
    let caret = start + before.len() + markup.len();
    Change { range: start..end, text: inserted, select: (caret, caret) }
}

/// `![alt](path)`, with the path in `<…>` when it has spaces.
pub fn image_markup(alt: &str, path: &str) -> String {
    if path.contains(' ') { format!("![{alt}](<{path}>)") } else { format!("![{alt}]({path})") }
}

/// The path to write for `image` in a document in `dir`: relative when it's inside `dir`.
pub fn link_path(dir: Option<&Path>, image: &Path) -> String {
    let relative = dir.and_then(|d| image.strip_prefix(d).ok());
    let shown = relative.unwrap_or(image);
    shown.components().filter_map(|c| match c {
        Component::Normal(s) => Some(s.to_string_lossy().into_owned()),
        Component::RootDir => Some(String::new()),
        _ => None,
    }).collect::<Vec<_>>().join("/")
}

/// A name in `dir` not taken yet: `stem.ext`, else `stem-2.ext`, `stem-3.ext`…
pub fn free_name(dir: &Path, stem: &str, ext: &str) -> PathBuf {
    let first = dir.join(format!("{stem}.{ext}"));
    if !first.exists() {
        return first;
    }
    (2..).map(|n| dir.join(format!("{stem}-{n}.{ext}"))).find(|p| !p.exists()).expect("some name is free")
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Applies a change and puts `^` at the caret, or `[…]` around the selection.
    fn after(text: &str, c: Option<Change>) -> String {
        let c = c.expect("a change");
        let mut out = text.to_string();
        out.replace_range(c.range, &c.text);
        let (a, b) = c.select;
        if a == b {
            out.insert(a, '^');
        } else {
            out.insert(b, ']');
            out.insert(a, '[');
        }
        out
    }

    fn caret(text: &str) -> (String, (usize, usize)) {
        let at = text.find('^').expect("a caret");
        (text.replacen('^', "", 1), (at, at))
    }

    fn ret(text: &str) -> Option<String> {
        let (t, sel) = caret(text);
        on_return(&t, sel).map(|c| after(&t, Some(c)))
    }

    #[test]
    fn return_carries_lists_and_quotes_on() {
        assert_eq!(ret("- milk^").as_deref(), Some("- milk\n- ^"));
        assert_eq!(ret("9. nine^").as_deref(), Some("9. nine\n10. ^"));
        assert_eq!(ret("  - [x] done^").as_deref(), Some("  - [x] done\n  - [ ] ^"));
        assert_eq!(ret("> said^").as_deref(), Some("> said\n> ^"));
        assert_eq!(ret("> - quoted item^").as_deref(), Some("> - quoted item\n> - ^"));
        assert_eq!(ret("- sp^lit").as_deref(), Some("- sp\n- ^lit"));
    }

    #[test]
    fn return_on_an_empty_item_ends_the_list() {
        assert_eq!(ret("- a\n- ^").as_deref(), Some("- a\n^"));
        assert_eq!(ret("- a\n  - ^").as_deref(), Some("- a\n- ^"), "a nested item steps out first");
        assert_eq!(ret("- a\n- ^").and_then(|t| ret(&t)), None, "then a plain line follows, so Return is the editor's");
        assert_eq!(ret("> ^").as_deref(), Some("^"));
    }

    #[test]
    fn return_elsewhere_is_left_alone() {
        assert_eq!(ret("plain^"), None);
        assert_eq!(ret("# Heading^"), None);
        assert_eq!(ret("^- before the marker"), None);
    }

    #[test]
    fn tab_indents_list_items_and_shift_tab_outdents() {
        let (t, sel) = caret("- a\n- b^");
        assert_eq!(after(&t, on_tab(&t, sel, false)), "- a\n  - b^");
        let (t, sel) = caret("- a\n  - b^");
        assert_eq!(after(&t, on_tab(&t, sel, true)), "- a\n- b^");
        let (t, sel) = caret("1. one^");
        assert_eq!(after(&t, on_tab(&t, sel, false)), "   1. one^");
        let (t, sel) = caret("plain^");
        assert!(on_tab(&t, sel, false).is_none());
    }

    #[test]
    fn numbered_items_count_again_when_they_change_level() {
        let tab = |text: &str, back| {
            let (t, sel) = caret(text);
            after(&t, on_tab(&t, sel, back))
        };
        assert_eq!(tab("1. a\n2. b^\n3. c", false), "1. a\n   1. b^\n2. c", "a new level starts at 1, and the old one closes up");
        assert_eq!(tab("1. a\n   1. b^\n2. c", true), "1. a\n2. b^\n3. c", "back out, it takes the next number");
        assert_eq!(tab("1. a\n   1. x\n2. b^", false), "1. a\n   1. x\n   2. b^", "joining a level continues it");
        assert_eq!(tab("- a\n- b^\n\nAfter", false), "- a\n  - b^\n\nAfter", "bullets keep their marks");
    }

    #[test]
    fn tab_lines_a_table_up_and_moves_cell_to_cell() {
        let (t, sel) = caret("| Name | Keys |\n|-|:-:|\n| Op^en | Ctrl+O |");
        assert_eq!(
            after(&t, on_tab(&t, sel, false)),
            "| Name | Keys   |\n| ---- | :----: |\n| Open | [Ctrl+O] |"
        );
        let (t, sel) = caret("| A | B |\n| - | - |\n| 1 | 2^ |");
        assert_eq!(
            after(&t, on_tab(&t, sel, false)),
            "| A   | B   |\n| --- | --- |\n| 1   | 2   |\n| ^    |     |",
            "a new row after the last cell"
        );
        let (t, sel) = caret("| A | B |\n| - | - |\n| ^1 | 2 |");
        assert_eq!(
            after(&t, on_tab(&t, sel, true)),
            "| A   | [B]   |\n| --- | --- |\n| 1   | 2   |",
            "back over the delimiter row"
        );
    }

    #[test]
    fn cells_keep_escaped_pipes() {
        assert_eq!(cells("| a \\| b | c |"), vec!["a \\| b", "c"]);
    }

    #[test]
    fn a_pasted_address_links_the_selected_words() {
        let t = "see the docs here";
        let c = link_paste(t, (8, 12), " https://ding.md/docs \n");
        assert_eq!(after(t, c), "see the [docs](https://ding.md/docs)^ here");
        assert!(link_paste(t, (8, 8), "https://x.io").is_none(), "nothing selected");
        assert!(link_paste(t, (8, 12), "not a link").is_none());
    }

    #[test]
    fn images_go_on_their_own_line_with_paths_beside_the_document() {
        let t = "before after";
        assert_eq!(after(t, Some(insert_block(t, (6, 7), "![](a.png)"))), "before\n![](a.png)^\nafter");
        assert_eq!(image_markup("cat", "my cat.png"), "![cat](<my cat.png>)");
        let dir = Path::new("/notes");
        assert_eq!(link_path(Some(dir), Path::new("/notes/images/a.png")), "images/a.png");
        assert_eq!(link_path(Some(dir), Path::new("/elsewhere/b.png")), "/elsewhere/b.png");
        assert_eq!(link_path(None, Path::new("/x/c.png")), "/x/c.png");
    }
}
