//! The open document: its file, its editable text, whether it has unsaved changes, and what
//! the view derives from the text (syntax marks, word count), kept current in one place.

use std::io;
use std::ops::Range;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::SystemTime;

use rune::TextEdit;

use crate::marks::{self, Mark};

pub struct Document {
    pub path: Option<PathBuf>,
    /// The editor's model; the source of truth for the text.
    pub edit: TextEdit,
    /// Snapshot of `edit.text`, shared cheaply with the preview each frame.
    pub text: Arc<str>,
    /// Markdown syntax in `text`, for the editor to draw quietly.
    pub marks: Vec<(Range<usize>, Mark)>,
    pub words: usize,
    /// The text as last loaded or saved.
    saved: Arc<str>,
    /// The file as last loaded or saved, to notice changes made by other programs.
    disk: Option<Stamp>,
}

/// A file's modification time and length: when either moves, someone else wrote it.
type Stamp = (Option<SystemTime>, u64);

fn stamp(path: &Path) -> Option<Stamp> {
    std::fs::metadata(path).ok().map(|m| (m.modified().ok(), m.len()))
}

/// How many bytes `a` and `b` share at the start and, after that, at the end; on char boundaries.
pub fn common_ends(a: &str, b: &str) -> (usize, usize) {
    let prefix = a.chars().zip(b.chars()).take_while(|(x, y)| x == y).map(|(x, _)| x.len_utf8()).sum::<usize>();
    let (a, b) = (&a[prefix..], &b[prefix..]);
    let suffix = a.chars().rev().zip(b.chars().rev()).take_while(|(x, y)| x == y).map(|(x, _)| x.len_utf8()).sum();
    (prefix, suffix)
}

impl Document {
    pub fn empty() -> Self {
        Self::with_text(None, String::new())
    }

    pub fn load(path: &Path) -> io::Result<Self> {
        let text = std::fs::read_to_string(path)?;
        let mut doc = Self::with_text(Some(path.to_path_buf()), text);
        doc.disk = stamp(path);
        Ok(doc)
    }

    /// Text recovered from a crash: untitled, and unsaved.
    pub fn recovered(text: String) -> Self {
        let mut doc = Self::with_text(None, text);
        doc.saved = Arc::from("");
        doc
    }

    /// Whether another program has written the file since it was loaded or saved here. A deleted
    /// file doesn't count: saving brings it back.
    pub fn changed_on_disk(&self) -> bool {
        match (&self.path, self.disk) {
            (Some(path), Some(known)) => stamp(path).is_some_and(|now| now != known),
            _ => false,
        }
    }

    /// Takes the file's text from disk as one undoable edit, so the caret stays where it was
    /// and undo brings back what was here.
    pub fn reload(&mut self) -> io::Result<()> {
        let path = self.path.clone().ok_or_else(|| io::Error::other("untitled"))?;
        let new = std::fs::read_to_string(&path)?;
        let old = std::mem::take(&mut self.edit.text);
        self.edit.text = old.clone();
        let (prefix, suffix) = common_ends(&old, &new);
        let changed = prefix..old.len() - suffix;
        let inserted = &new[prefix..new.len() - suffix];
        // A caret after the change moves with the text after it; one inside stays put.
        let follow = |at: usize| match at {
            at if at <= changed.start => at,
            at if at >= changed.end => at - changed.end + changed.start + inserted.len(),
            at => new.floor_char_boundary(at.min(changed.start + inserted.len())),
        };
        let (anchor, focus) = (follow(self.edit.anchor), follow(self.edit.focus));
        (self.edit.anchor, self.edit.focus) = (changed.start, changed.end);
        self.edit.insert(inserted);
        (self.edit.anchor, self.edit.focus) = (anchor, focus);
        self.sync();
        self.saved = self.text.clone();
        self.disk = stamp(&path);
        Ok(())
    }

    pub fn with_text(path: Option<PathBuf>, text: String) -> Self {
        let snapshot: Arc<str> = Arc::from(text.as_str());
        let mut edit = TextEdit::new(text);
        // Open with the caret at the top rather than after the last character.
        edit.set_caret(0);
        let mut doc =
            Document { path, edit, text: snapshot.clone(), marks: Vec::new(), words: 0, saved: snapshot, disk: None };
        doc.derive();
        doc
    }

    /// Call after every edit so the preview, marks and dirty state follow the editor.
    pub fn sync(&mut self) {
        if *self.text != *self.edit.text {
            self.text = Arc::from(self.edit.text.as_str());
            self.derive();
        }
    }

    fn derive(&mut self) {
        self.marks = marks::scan(&self.text);
        self.words = self.text.split_whitespace().filter(|w| w.chars().any(char::is_alphanumeric)).count();
    }

    pub fn dirty(&self) -> bool {
        self.text != self.saved
    }

    pub fn save_to(&mut self, path: &Path) -> io::Result<()> {
        std::fs::write(path, self.text.as_bytes())?;
        self.path = Some(path.to_path_buf());
        self.saved = self.text.clone();
        self.disk = stamp(path);
        Ok(())
    }

    /// The file name without its extension: what exports are called.
    pub fn stem(&self) -> String {
        self.path.as_deref().and_then(Path::file_stem).map_or("Untitled".into(), |s| s.to_string_lossy().into_owned())
    }

    pub fn name(&self) -> String {
        self.path
            .as_deref()
            .and_then(Path::file_name)
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or_else(|| "Untitled".into())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn common_ends_stay_on_char_boundaries() {
        assert_eq!(common_ends("dïng bell", "dïng ball"), (7, 2));
        assert_eq!(common_ends("same", "same"), (4, 0));
        assert_eq!(common_ends("ab", "b"), (0, 1));
    }

    #[test]
    fn reload_takes_the_disk_text_and_keeps_the_caret() {
        let dir = std::env::temp_dir().join(format!("ding-reload-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("note.md");
        std::fs::write(&path, "one\ntwo\nthree").unwrap();
        let mut doc = Document::load(&path).unwrap();
        doc.edit.set_caret(9); // the "h" of "three"
        assert!(!doc.changed_on_disk());
        std::fs::write(&path, "one\n2\nthree").unwrap();
        assert!(doc.changed_on_disk());
        doc.reload().unwrap();
        assert_eq!(&*doc.text, "one\n2\nthree");
        assert_eq!(doc.edit.focus, 7, "still on the h");
        assert!(!doc.dirty() && !doc.changed_on_disk());
        // A change all around the caret leaves it where it was.
        std::fs::write(&path, "zero\none\ntwo\nthree!").unwrap();
        doc.reload().unwrap();
        assert_eq!(doc.edit.focus, 7);
        doc.edit.undo();
        doc.sync();
        assert_eq!(&*doc.text, "one\n2\nthree", "undo brings back the text before the reload");
        std::fs::remove_dir_all(dir).ok();
    }
}
