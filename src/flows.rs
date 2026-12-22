//! Whole-app checks without a window: Ding runs in-process, headless, with its real hooks, on
//! files in a scratch folder.

use std::path::{Path, PathBuf};

use rune::{Env, Runtime};

use crate::app::{Mode, State, Then};
use crate::session::Session;

/// A scratch folder, removed afterwards.
struct Scratch(PathBuf);

impl Scratch {
    fn new(name: &str) -> Self {
        let dir = std::env::temp_dir().join(format!("ding-{name}-{}", std::process::id()));
        std::fs::remove_dir_all(&dir).ok();
        std::fs::create_dir_all(&dir).unwrap();
        Scratch(dir)
    }

    fn file(&self, name: &str, text: &str) -> PathBuf {
        let path = self.0.join(name);
        std::fs::write(&path, text).unwrap();
        path
    }

    fn draft(&self) -> Option<String> {
        std::fs::read_to_string(self.0.join("draft.md")).ok()
    }
}

impl Drop for Scratch {
    fn drop(&mut self) {
        std::fs::remove_dir_all(&self.0).ok();
    }
}

fn start(path: Option<PathBuf>, dir: &Scratch) -> Runtime<State> {
    let mut rt = crate::app(path, Session::in_dir(&dir.0)).headless_runtime((1100.0, 720.0), Env::new(false, 1.0));
    rt.frame(0.0);
    rt
}

fn type_at_end(rt: &mut Runtime<State>, text: &str) {
    rt.update(|s, tx| {
        let end = s.doc.edit.text.len();
        s.doc.edit.set_caret(end);
        s.doc.edit.insert(text);
        s.after_edit(tx);
    });
    rt.frame(0.0);
}

fn wait(rt: &mut Runtime<State>, secs: f64) {
    for _ in 0..(secs * 20.0) as usize {
        rt.frame(0.05);
    }
}

fn read(path: &Path) -> String {
    std::fs::read_to_string(path).unwrap()
}

#[test]
fn named_files_save_themselves_a_second_after_typing() {
    let dir = Scratch::new("autosave");
    let path = dir.file("note.md", "# Note\n");
    let mut rt = start(Some(path.clone()), &dir);
    type_at_end(&mut rt, "More.\n");
    wait(&mut rt, 0.5);
    assert_eq!(read(&path), "# Note\n", "not yet: still typing");
    wait(&mut rt, 1.0);
    assert_eq!(read(&path), "# Note\nMore.\n");
}

#[test]
fn a_clean_file_follows_changes_made_elsewhere() {
    let dir = Scratch::new("follow");
    let path = dir.file("note.md", "one\n");
    let mut rt = start(Some(path.clone()), &dir);
    std::fs::write(&path, "one\ntwo\n").unwrap();
    wait(&mut rt, 2.0);
    assert_eq!(&*rt.state.doc.text, "one\ntwo\n");
    assert!(!rt.state.conflict && !rt.state.doc.dirty());
}

#[test]
fn unsaved_edits_never_overwrite_changes_made_elsewhere() {
    let dir = Scratch::new("conflict");
    let path = dir.file("note.md", "one\n");
    let mut rt = start(Some(path.clone()), &dir);
    type_at_end(&mut rt, "mine\n");
    std::fs::write(&path, "theirs\n").unwrap();
    wait(&mut rt, 2.0);
    assert!(rt.state.conflict, "asks which version stays");
    assert_eq!(read(&path), "theirs\n", "autosave held back");

    rt.click("conflict-mine");
    rt.frame(0.0);
    assert!(!rt.state.conflict);
    assert_eq!(read(&path), "one\nmine\n");
    wait(&mut rt, 2.0);
    assert!(!rt.state.conflict, "its own save isn't a change made elsewhere");
}

#[test]
fn taking_the_disk_version_can_be_undone() {
    let dir = Scratch::new("theirs");
    let path = dir.file("note.md", "one\n");
    let mut rt = start(Some(path.clone()), &dir);
    type_at_end(&mut rt, "mine\n");
    std::fs::write(&path, "theirs\n").unwrap();
    wait(&mut rt, 2.0);
    rt.click("conflict-theirs");
    rt.frame(0.0);
    assert_eq!(&*rt.state.doc.text, "theirs\n");
    assert!(!rt.state.conflict && !rt.state.doc.dirty());

    rt.update(|s, tx| {
        s.doc.edit.undo();
        s.after_edit(tx);
    });
    wait(&mut rt, 2.0);
    assert_eq!(read(&path), "one\nmine\n", "undo brought mine back, and it saved");
}

#[test]
fn an_untitled_document_survives_a_crash() {
    let dir = Scratch::new("draft");
    let mut rt = start(None, &dir);
    type_at_end(&mut rt, "Never saved.\n");
    wait(&mut rt, 1.5);
    assert_eq!(dir.draft().as_deref(), Some("Never saved.\n"));
    drop(rt); // No close hooks: as if Ding crashed.

    let mut rt = start(None, &dir);
    assert_eq!(&*rt.state.doc.text, "Never saved.\n");
    assert!(rt.state.doc.dirty() && rt.state.doc.path.is_none());
    assert!(rt.state.notice.is_some(), "says what happened");

    let path = dir.0.join("kept.md");
    rt.update(|s, tx| s.write(&path, None, tx));
    rt.frame(0.0);
    assert_eq!(read(&path), "Never saved.\n");
    assert_eq!(dir.draft(), None, "saved, so nothing to recover");
}

#[test]
fn discarding_an_untitled_document_drops_its_draft() {
    let dir = Scratch::new("discard");
    let mut rt = start(None, &dir);
    type_at_end(&mut rt, "Throwaway.\n");
    wait(&mut rt, 1.5);
    assert!(dir.draft().is_some());
    rt.update(|s, tx| s.request(Then::New, tx));
    rt.frame(0.0);
    rt.click("unsaved-discard");
    rt.frame(0.0);
    assert_eq!(dir.draft(), None);
    assert!(rt.state.doc.text.is_empty());
}

#[test]
fn opening_a_file_leaves_a_draft_for_later() {
    let dir = Scratch::new("later");
    let mut rt = start(None, &dir);
    type_at_end(&mut rt, "Draft.\n");
    wait(&mut rt, 1.5);
    drop(rt);

    let path = dir.file("other.md", "Other.\n");
    let mut rt = start(Some(path), &dir);
    type_at_end(&mut rt, "Edited.\n");
    wait(&mut rt, 1.5);
    assert_eq!(&*rt.state.doc.text, "Other.\nEdited.\n");
    assert_eq!(dir.draft().as_deref(), Some("Draft.\n"), "still there to recover");
}

#[test]
fn recent_files_reopen_from_the_file_menu() {
    let dir = Scratch::new("recent");
    let first = dir.file("first.md", "# First\n");
    let second = dir.file("second.md", "# Second\n");
    drop(start(Some(first.clone()), &dir));
    let mut rt = start(Some(second.clone()), &dir);
    assert_eq!(rt.state.session.recent(), vec![second.clone(), first.clone()]);

    rt.update(|s, _| s.toggle_popup(crate::app::Popup::File));
    rt.frame(0.0);
    rt.click("recent-0"); // the current file isn't listed, so this is first.md
    rt.frame(0.0);
    assert_eq!(rt.state.doc.path.as_deref(), Some(first.as_path()));
    assert_eq!(rt.state.popup, None);
}

#[test]
fn the_outline_puts_the_caret_on_a_heading() {
    let dir = Scratch::new("outline");
    let path = dir.file("doc.md", "# One\n\ntext\n\n## Two\n\nmore\n");
    let mut rt = start(Some(path), &dir);
    rt.update(|s, _| s.change(|o| o.outline = true));
    rt.frame(0.0);
    rt.click("outline-1");
    rt.frame(0.0);
    assert_eq!(rt.state.doc.edit.range(), (16, 16), "just after `## `");
}

#[test]
fn arrow_keys_step_through_the_outline() {
    let dir = Scratch::new("outline-keys");
    let path = dir.file("doc.md", "# One\n\n## Two\n\n## Three\n");
    let mut rt = start(Some(path), &dir);
    rt.update(|s, _| s.change(|o| o.outline = true));
    rt.frame(0.0);
    let mut go = |keys: &[rune::Key]| {
        rt.update(|_, tx| tx.focus("outline-0", true));
        rt.frame(0.0);
        for key in keys {
            press(&mut rt, key.clone(), false);
        }
        press(&mut rt, rune::Key::Enter, false);
        rt.state.doc.edit.focus
    };
    assert_eq!(go(&[]), 2, "Enter goes to the heading in focus");
    assert_eq!(go(&[rune::Key::Down]), 10, "Down, then Enter, goes to Two");
    assert_eq!(go(&[rune::Key::End, rune::Key::Up]), 10, "End, then Up, comes back to Two");
    assert_eq!(go(&[rune::Key::End]), 18, "End goes to Three");
    assert_eq!(go(&[rune::Key::Down, rune::Key::Home]), 2, "Home goes back to One");
}

#[test]
fn view_settings_come_back_next_time() {
    let dir = Scratch::new("settings");
    let mut rt = start(None, &dir);
    rt.update(|s, _| {
        s.zoom(1);
        s.zoom(1);
        s.set_width(crate::session::Width::Wide);
        s.change(|o| o.focus = true);
    });
    drop(rt);
    let rt = start(None, &dir);
    let o = rt.state.settings;
    assert_eq!((o.zoom, o.width, o.focus), (1.25, crate::session::Width::Wide, true));
}

/// Focuses the editor with the caret at `at`.
fn caret_at(rt: &mut Runtime<State>, at: usize) {
    rt.update(move |s, tx| {
        s.doc.edit.set_caret(at);
        tx.focus("editor", false);
    });
    rt.frame(0.0);
}

fn press(rt: &mut Runtime<State>, key: rune::Key, shift: bool) {
    let mut ev = rune::KeyEvent::from(key);
    ev.mods.shift = shift;
    rt.key(ev);
    rt.frame(0.0);
}

#[test]
fn return_and_tab_help_with_lists_and_tables() {
    let dir = Scratch::new("typing");
    let path = dir.file("doc.md", "- milk\n\n| A | B |\n|-|-|\n| 1 | 2 |\n");
    let mut rt = start(Some(path), &dir);
    caret_at(&mut rt, 6);
    press(&mut rt, rune::Key::Enter, false);
    assert!(rt.state.doc.text.starts_with("- milk\n- \n"), "{:?}", rt.state.doc.text);
    press(&mut rt, rune::Key::Tab, false);
    assert!(rt.state.doc.text.starts_with("- milk\n  - \n"), "{:?}", rt.state.doc.text);

    let in_table = rt.state.doc.text.find("| 1").unwrap() + 2;
    caret_at(&mut rt, in_table);
    press(&mut rt, rune::Key::Tab, false);
    assert!(rt.state.doc.text.ends_with("| A   | B   |\n| --- | --- |\n| 1   | 2   |\n"), "{:?}", rt.state.doc.text);
    assert_eq!(rt.state.doc.edit.selected(), "2");
}

#[test]
fn pasting_an_address_over_words_links_them() {
    let dir = Scratch::new("link");
    let path = dir.file("doc.md", "read the docs\n");
    let mut rt = start(Some(path), &dir);
    rt.update(|s, tx| {
        s.doc.edit.set_selection(9, 13);
        assert!(s.paste(&rune::ClipboardContent::new("https://ding.md"), tx));
    });
    assert_eq!(&*rt.state.doc.text, "read the [docs](https://ding.md)\n");
    rt.update(|s, tx| assert!(!s.paste(&rune::ClipboardContent::new("plain words"), tx), "left to the editor"));
}

#[test]
fn pasted_and_dropped_pictures_land_beside_the_document() {
    let dir = Scratch::new("pictures");
    let path = dir.file("doc.md", "Intro\n");
    let outside = Scratch::new("pictures-outside");
    let photo = outside.file("cat photo.jpg", "not really a jpeg");
    let mut rt = start(Some(path), &dir);
    caret_at(&mut rt, 5);
    rt.update(|s, tx| s.open_dropped(std::slice::from_ref(&photo), tx));
    assert_eq!(&*rt.state.doc.text, "Intro\n![cat photo](<images/cat photo.jpg>)\n");
    assert!(dir.0.join("images/cat photo.jpg").is_file(), "copied in, so the folder travels whole");

    let png = rune::ClipboardImage::from_rgba(1, 1, &[200, 150, 40, 255]).unwrap();
    rt.update(|s, tx| assert!(s.paste(&rune::ClipboardContent::default().with_image(png), tx)));
    assert!(rt.state.doc.text.contains("![pasted](images/pasted.png)"), "{:?}", rt.state.doc.text);
    assert!(dir.0.join("images/pasted.png").is_file());
}

#[test]
fn an_untitled_document_asks_to_be_saved_before_pasting_a_picture() {
    let dir = Scratch::new("untitled-picture");
    let mut rt = start(None, &dir);
    let png = rune::ClipboardImage::from_rgba(1, 1, &[0, 0, 0, 255]).unwrap();
    rt.update(|s, tx| assert!(s.paste(&rune::ClipboardContent::default().with_image(png), tx)));
    assert!(rt.state.doc.text.is_empty());
    assert!(rt.state.notice.as_deref().is_some_and(|n| n.starts_with("Save the document first")));
}

/// Not a check but a measurement: milliseconds per keystroke and per idle frame in each mode,
/// in an 11,000-line document. `cargo test --release big_document_timing -- --ignored --nocapture`
#[test]
#[ignore]
fn big_document_timing() {
    use std::time::Instant;
    let dir = Scratch::new("big");
    let section = "## Section\n\nSome **bold** and *italic* words with `code` and a [link](https://x.io).\n\n- [ ] a task\n- item two\n\n| A | B |\n|-|-|\n| 1 | 2 |\n\n";
    let text = section.repeat(1000);
    let path = dir.file("big.md", &text);
    let per = |t: Instant, n: u32| t.elapsed().as_secs_f64() * 1000.0 / f64::from(n);
    for (mode, label) in Mode::ALL {
        let mut rt = start(Some(path.clone()), &dir);
        rt.update(move |s, _| s.mode = mode);
        rt.frame(0.0);
        caret_at(&mut rt, text.len() / 2);
        let n = 20;
        let t = Instant::now();
        for _ in 0..n {
            rt.update(|s, tx| {
                s.doc.edit.insert("x");
                s.after_edit(tx);
            });
            rt.frame(1.0 / 60.0);
        }
        let typing = per(t, n);
        let t = Instant::now();
        for _ in 0..n {
            rt.update(|_, _| {});
            rt.frame(1.0 / 60.0);
        }
        eprintln!("{label:>5}: {typing:5.1} ms a keystroke, {:5.1} ms an idle frame", per(t, n));
    }
}

#[test]
fn a_long_document_previews_at_the_first_pause_in_typing() {
    let dir = Scratch::new("pause");
    let long = "Words in a paragraph.\n\n".repeat(crate::preview::PAUSE_ABOVE / 20);
    let path = dir.file("long.md", &long);
    let mut rt = start(Some(path), &dir);
    rt.update(|s, tx| s.set_mode(Mode::Split, tx));
    type_at_end(&mut rt, "x");
    assert!(rt.state.preview.holding(), "held while typing");
    wait(&mut rt, crate::preview::PAUSE.as_secs_f64() + 0.1);
    assert!(!rt.state.preview.holding());
    assert_eq!(rt.state.preview.source(&rt.state.doc).0, rt.state.doc.text, "caught up");

    let short = dir.file("short.md", "Short.\n");
    rt.update(|s, tx| s.open_dropped(&[short], tx));
    rt.frame(0.0);
    type_at_end(&mut rt, "x");
    assert!(!rt.state.preview.holding(), "a short document previews every key");
}

#[test]
fn exports_write_a_web_page_and_a_pdf() {
    let dir = Scratch::new("export");
    let path = dir.file("notes.md", "# Notes\n\n- [x] export works\n");
    let mut rt = start(Some(path), &dir);
    for format in crate::export::Export::ALL {
        let out = dir.0.join(format!("out.{}", format.extension()));
        rt.update(|s, _| s.export_to(format, out.clone()));
        // Up to 30 seconds: the first PDF reads the system's fonts.
        for _ in 0..3000 {
            if !rt.state.notice.as_deref().is_some_and(|n| n.starts_with("Exporting")) {
                break;
            }
            std::thread::sleep(std::time::Duration::from_millis(10));
            rt.frame(0.01);
        }
        assert_eq!(rt.state.exported.as_deref(), Some(out.as_path()), "{:?}", rt.state.notice);
        assert!(rt.state.notice.as_deref().is_some_and(|n| n.starts_with("Exported to")));
        let bytes = std::fs::read(&out).unwrap();
        match format {
            crate::export::Export::Html => assert!(String::from_utf8(bytes).unwrap().contains("<h1>Notes</h1>")),
            crate::export::Export::Pdf => assert!(bytes.starts_with(b"%PDF-")),
        }
        rt.click("notice-dismiss");
        rt.frame(0.0);
        assert!(rt.state.notice.is_none() && rt.state.exported.is_none());
    }
}
