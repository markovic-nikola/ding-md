//! The open document: its file, its editable text, whether it has unsaved changes, and what
//! the view derives from the text (syntax marks, word count), kept current in one place.

use std::io;
use std::ops::Range;
use std::path::{Path, PathBuf};
use std::sync::Arc;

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
}

impl Document {
    pub fn empty() -> Self {
        Self::with_text(None, String::new())
    }

    pub fn load(path: &Path) -> io::Result<Self> {
        let text = std::fs::read_to_string(path)?;
        Ok(Self::with_text(Some(path.to_path_buf()), text))
    }

    pub fn with_text(path: Option<PathBuf>, text: String) -> Self {
        let snapshot: Arc<str> = Arc::from(text.as_str());
        let mut edit = TextEdit::new(text);
        // Open with the caret at the top rather than after the last character.
        edit.set_caret(0);
        let mut doc = Document { path, edit, text: snapshot.clone(), marks: Vec::new(), words: 0, saved: snapshot };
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
        Ok(())
    }

    pub fn name(&self) -> String {
        self.path
            .as_deref()
            .and_then(Path::file_name)
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or_else(|| "Untitled".into())
    }
}
