//! Whole-app checks without a window: Ding runs in-process, headless, with its real hooks, on
//! files in a scratch folder.

use std::path::{Path, PathBuf};

use rune::{Env, Runtime};

use crate::app::{State, Then};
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
