//! App state and everything that changes it: files, layout mode, shortcuts and the
//! unsaved-changes guard.

use std::path::{Path, PathBuf};

use rune::{CloseResponse, FileDialogOptions, KeyEvent, Tx};

use crate::doc::Document;
use crate::format::{self, Format};
use crate::toolbar;

/// From `[package.metadata.rune.bundle]` in Cargo.toml, via build.rs.
pub const APP_NAME: &str = env!("DING_APP_NAME");
pub const APP_ID: &str = env!("DING_APP_ID");
const MD_EXTENSIONS: &[&str] = &["md", "markdown", "mdown", "mkd", "txt"];

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Mode {
    /// The Markdown source, syntax in graphite.
    Write,
    /// The source dressed as the page; syntax shows only on the lines being edited.
    Live,
    Split,
    Read,
}

impl Mode {
    /// In header order; Ctrl+1… picks them in this order too.
    pub const ALL: [(Mode, &'static str); 4] =
        [(Mode::Write, "Write"), (Mode::Live, "Live"), (Mode::Split, "Split"), (Mode::Read, "Read")];
}

/// What to do once unsaved changes are saved or discarded.
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Then {
    New,
    Open,
    Close,
}

pub struct State {
    pub doc: Document,
    pub mode: Mode,
    /// Set while asking whether to save before `Then` runs.
    pub pending: Option<Then>,
    /// A one-line message, such as a failed save.
    pub notice: Option<String>,
}

impl State {
    pub fn new(path: Option<PathBuf>) -> Self {
        let mut s = State { doc: Document::empty(), mode: Mode::Split, pending: None, notice: None };
        if let Some(path) = path {
            s.load(&path);
        }
        s
    }

    pub fn title(&self) -> String {
        let dot = if self.doc.dirty() { "• " } else { "" };
        format!("{dot}{} — {APP_NAME}", self.doc.name())
    }

    pub fn after_edit(&mut self, tx: &mut Tx) {
        let was_dirty = self.doc.dirty();
        self.doc.sync();
        if self.doc.dirty() != was_dirty {
            tx.set_title(self.title());
        }
    }

    pub fn set_mode(&mut self, mode: Mode, tx: &mut Tx) {
        self.mode = mode;
        if mode != Mode::Read {
            tx.focus_when_shown("editor", false);
        }
    }

    /// Applies a toolbar format to the selection as one undoable edit.
    pub fn format(&mut self, f: Format, tx: &mut Tx) {
        let doc = &mut self.doc;
        let c = format::apply(&doc.text, doc.edit.range(), &doc.marks, f);
        // Set the ends directly: `set_selection` would snap them out of text Live mode hides.
        (doc.edit.anchor, doc.edit.focus) = (c.range.start, c.range.end);
        doc.edit.insert(&c.text);
        (doc.edit.anchor, doc.edit.focus) = c.select;
        self.after_edit(tx);
        tx.focus_when_shown("editor", false);
    }

    fn load(&mut self, path: &Path) {
        match Document::load(path) {
            Ok(doc) => {
                self.doc = doc;
                self.notice = None;
            }
            Err(err) => self.notice = Some(format!("Couldn't open {}: {err}", path.display())),
        }
    }

    // ---- Guarded actions -------------------------------------------------------------------

    /// Runs `then` now, or first asks about unsaved changes.
    pub fn request(&mut self, then: Then, tx: &mut Tx) {
        if self.doc.dirty() {
            self.pending = Some(then);
        } else {
            self.run(then, tx);
        }
    }

    fn run(&mut self, then: Then, tx: &mut Tx) {
        self.pending = None;
        match then {
            Then::New => {
                self.doc = Document::empty();
                self.notice = None;
                tx.set_title(self.title());
                self.set_mode(Mode::Write, tx);
            }
            Then::Open => open_dialog(tx),
            Then::Close => tx.close_window(),
        }
    }

    pub fn discard_and_continue(&mut self, tx: &mut Tx) {
        if let Some(then) = self.pending {
            self.run(then, tx);
        }
    }

    pub fn save_and_continue(&mut self, tx: &mut Tx) {
        let then = self.pending.take();
        self.save(then, tx);
    }

    pub fn cancel_pending(&mut self) {
        self.pending = None;
    }

    // ---- Saving ----------------------------------------------------------------------------

    /// Saves to the current file (or asks where), then runs `then` if the save succeeded.
    pub fn save(&mut self, then: Option<Then>, tx: &mut Tx) {
        match self.doc.path.clone() {
            Some(path) => self.write(&path, then, tx),
            None => save_dialog(self, then, tx),
        }
    }

    fn write(&mut self, path: &Path, then: Option<Then>, tx: &mut Tx) {
        match self.doc.save_to(path) {
            Ok(()) => {
                self.notice = None;
                tx.set_title(self.title());
                if let Some(then) = then {
                    self.run(then, tx);
                }
            }
            Err(err) => self.notice = Some(format!("Couldn't save {}: {err}", path.display())),
        }
    }
}

// ---- Dialogs -------------------------------------------------------------------------------

fn md_options(title: &str) -> FileDialogOptions {
    FileDialogOptions { title: title.into(), ..FileDialogOptions::default() }
        .filter("Markdown", MD_EXTENSIONS)
}

fn open_dialog(tx: &mut Tx) {
    tx.open_files(md_options("Open"), |s: &mut State, result, tx: &mut Tx| match result {
        Ok(Some(paths)) => {
            if let Some(path) = paths.first() {
                s.load(path);
                tx.set_title(s.title());
            }
        }
        Ok(None) => {}
        Err(err) => s.notice = Some(format!("Open dialog unavailable: {err}")),
    });
}

pub fn save_dialog(s: &State, then: Option<Then>, tx: &mut Tx) {
    let options = FileDialogOptions {
        file_name: Some(match &s.doc.path {
            Some(_) => s.doc.name(),
            None => "Untitled.md".into(),
        }),
        ..md_options("Save As")
    };
    tx.save_file(options, move |s: &mut State, result, tx: &mut Tx| match result {
        Ok(Some(path)) => s.write(&path, then, tx),
        Ok(None) => {}
        Err(err) => s.notice = Some(format!("Save dialog unavailable: {err}")),
    });
}

// ---- Window hooks --------------------------------------------------------------------------

/// Window-wide shortcuts; they run before the focused editor sees the key.
pub fn on_key_capture(s: &mut State, ev: &KeyEvent, tx: &mut Tx) -> bool {
    let shift = ev.mods.shift;
    if ev.is_command('s') && shift {
        save_dialog(s, None, tx);
    } else if ev.is_command('s') {
        s.save(None, tx);
    } else if ev.is_command('o') {
        s.request(Then::Open, tx);
    } else if ev.is_command('n') {
        s.request(Then::New, tx);
    } else if ev.is_command('w') || ev.is_command('q') {
        s.request(Then::Close, tx);
    } else if let Some((_, &(mode, _))) = ('1'..).zip(&Mode::ALL).find(|(key, _)| ev.is_command(*key)) {
        s.set_mode(mode, tx);
    } else if let Some(f) = toolbar::shortcut(ev).filter(|_| s.mode != Mode::Read) {
        s.format(f, tx);
    } else {
        return false;
    }
    true
}

pub fn on_close_request(s: &mut State, _tx: &mut Tx) -> CloseResponse {
    if s.doc.dirty() {
        s.pending = Some(Then::Close);
        CloseResponse::Defer
    } else {
        CloseResponse::Close
    }
}
