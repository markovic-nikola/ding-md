//! App state and everything that changes it: files, layout mode, shortcuts and the
//! unsaved-changes guard.

use std::path::{Path, PathBuf};
use std::time::Duration;

use rune::{CloseResponse, FileDialogOptions, Key, KeyEvent, Tx, WakeKey};

use crate::doc::Document;
use crate::find::{self, Find};
use crate::pictures::Pictures;
use crate::session::Session;
use crate::format::{self, Format};
use crate::toolbar;

/// From `[package.metadata.rune.bundle]` in Cargo.toml, via build.rs.
pub const APP_NAME: &str = env!("DING_APP_NAME");
pub const APP_ID: &str = env!("DING_APP_ID");
const MD_EXTENSIONS: &[&str] = &["md", "markdown", "mdown", "mkd", "txt"];
/// A named file saves itself this long after the last edit.
const AUTOSAVE_AFTER: Duration = Duration::from_secs(1);
const AUTOSAVE: WakeKey = WakeKey::new(1);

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
#[derive(Clone, PartialEq, Eq)]
pub enum Then {
    New,
    /// Ask which file to open.
    Open,
    /// Open this file, as when it's dropped on the window.
    OpenFile(PathBuf),
    Close,
}

pub struct State {
    pub doc: Document,
    pub mode: Mode,
    /// Set while asking whether to save before `Then` runs.
    pub pending: Option<Then>,
    /// A one-line message, such as a failed save.
    pub notice: Option<String>,
    /// The find bar, while it's open.
    pub find: Option<Find>,
    /// Set by each edit; `poll` turns it into an autosave deadline.
    edited: bool,
    autosave_due: Option<f64>,
    /// What the next launch restores.
    pub session: Session,
    /// The document's images, for Live mode.
    pub pictures: Pictures,
}

impl State {
    /// Opens `path`, else the file open last time; the mode is the one last used.
    pub fn new(path: Option<PathBuf>, session: Session) -> Self {
        let path = path.or_else(|| session.last_file());
        let mut s = State {
            doc: Document::empty(),
            mode: session.mode().unwrap_or(Mode::Live),
            pending: None,
            notice: None,
            find: None,
            edited: false,
            autosave_due: None,
            session,
            pictures: Pictures::default(),
        };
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
        self.edited = true;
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

    /// Replaces `range` with `text` as one undoable edit, then selects `select`.
    fn replace(&mut self, range: std::ops::Range<usize>, text: &str, select: (usize, usize), tx: &mut Tx) {
        let edit = &mut self.doc.edit;
        // Set the ends directly: `set_selection` would snap them out of text Live mode hides.
        (edit.anchor, edit.focus) = (range.start, range.end);
        edit.insert(text);
        (edit.anchor, edit.focus) = select;
        self.after_edit(tx);
    }

    /// Applies a toolbar format to the selection as one undoable edit.
    pub fn format(&mut self, f: Format, tx: &mut Tx) {
        let doc = &self.doc;
        let c = format::apply(&doc.text, doc.edit.range(), &doc.marks, f);
        self.replace(c.range, &c.text, c.select, tx);
        tx.focus_when_shown("editor", false);
    }

    /// A click in Live mode: on a task box, ticks or unticks it and claims the click.
    pub fn press_in_editor(&mut self, at: Option<usize>, tx: &mut Tx) -> bool {
        let doc = &self.doc;
        let Some(c) = at.and_then(|at| format::toggle_task(&doc.marks, at)) else { return false };
        let sel = (doc.edit.anchor, doc.edit.focus);
        self.replace(c.range, &c.text, sel, tx);
        true
    }

    // ---- Find and replace ------------------------------------------------------------------

    /// Opens the find bar, starting from the selected words; `replacing` shows the replace field.
    pub fn open_find(&mut self, replacing: bool, tx: &mut Tx) {
        if self.mode == Mode::Read {
            self.mode = Mode::Live;
        }
        let selected = self.doc.edit.selected();
        match &mut self.find {
            Some(find) => find.replacing |= replacing,
            None => {
                let seed = if selected.contains('\n') { "" } else { selected };
                self.find = Some(Find::new(seed, replacing));
            }
        }
        tx.focus("find", false);
        self.find_changed(tx);
    }

    pub fn close_find(&mut self, tx: &mut Tx) {
        self.find = None;
        tx.focus("editor", false);
    }

    /// After the query changes: the match nearest the caret becomes current.
    pub fn find_changed(&mut self, tx: &mut Tx) {
        let Some(find) = &mut self.find else { return };
        let found = find::matches(&self.doc.text, &find.query.text);
        find.current = find::nearest(&found, self.doc.edit.range().0);
        self.show_match(&found, tx);
    }

    /// Moves to the next (`1`) or previous (`-1`) match, wrapping around.
    pub fn find_step(&mut self, dir: isize, tx: &mut Tx) {
        let Some(find) = &mut self.find else { return };
        let found = find::matches(&self.doc.text, &find.query.text);
        if found.is_empty() {
            return;
        }
        find.current = (find.current as isize + dir).rem_euclid(found.len() as isize) as usize;
        self.show_match(&found, tx);
    }

    /// Selects the current match in the editor and scrolls it into view.
    fn show_match(&mut self, found: &[std::ops::Range<usize>], tx: &mut Tx) {
        let Some(m) = self.find.as_ref().and_then(|f| found.get(f.current)) else { return };
        (self.doc.edit.anchor, self.doc.edit.focus) = (m.start, m.end);
        tx.scroll_center_unless_visible_in(crate::view::EDITOR_PANE, find::CURRENT);
    }

    pub fn replace_current(&mut self, tx: &mut Tx) {
        let Some(find) = &self.find else { return };
        let found = find::matches(&self.doc.text, &find.query.text);
        let Some(m) = found.get(find.current).cloned() else { return };
        let with = find.replacement.text.clone();
        let end = m.start + with.len();
        self.replace(m, &with, (end, end), tx);
        // The next match takes this one's place in the count.
        let found = find::matches(&self.doc.text, &self.find.as_ref().expect("find bar is open").query.text);
        if let Some(find) = &mut self.find {
            find.current = find::nearest(&found, end);
        }
        self.show_match(&found, tx);
    }

    pub fn replace_every(&mut self, tx: &mut Tx) {
        let Some(find) = &self.find else { return };
        let found = find::matches(&self.doc.text, &find.query.text);
        let Some((range, text)) = find::replace_all(&self.doc.text, &found, &find.replacement.text) else { return };
        let end = range.start + text.len();
        self.replace(range, &text, (end, end), tx);
        self.find_changed(tx);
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

    /// Opens the first Markdown file dropped on the window.
    pub fn open_dropped(&mut self, paths: &[PathBuf], tx: &mut Tx) {
        if let Some(path) = paths.iter().find(|p| is_markdown(p)) {
            self.request(Then::OpenFile(path.clone()), tx);
        }
    }

    /// Runs `then` now, or first asks about unsaved changes a named file can't save itself.
    pub fn request(&mut self, then: Then, tx: &mut Tx) {
        if !self.autosave(tx) {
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
                self.set_mode(if self.mode == Mode::Read { Mode::Live } else { self.mode }, tx);
            }
            Then::Open => open_dialog(tx),
            Then::OpenFile(path) => {
                self.load(&path);
                tx.set_title(self.title());
            }
            Then::Close => tx.close_window(),
        }
    }

    pub fn discard_and_continue(&mut self, tx: &mut Tx) {
        if let Some(then) = self.pending.take() {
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

    /// Saves a named file with unsaved changes. True when nothing is left unsaved.
    fn autosave(&mut self, tx: &mut Tx) -> bool {
        self.autosave_due = None;
        if let (true, Some(path)) = (self.doc.dirty(), self.doc.path.clone()) {
            self.write(&path, None, tx);
        }
        !self.doc.dirty()
    }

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

/// Whether `path` has one of the extensions Ding opens.
pub fn is_markdown(path: &Path) -> bool {
    path.extension().and_then(|e| e.to_str()).is_some_and(|e| MD_EXTENSIONS.iter().any(|m| m.eq_ignore_ascii_case(e)))
}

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
    } else if ev.is_command('f') {
        s.open_find(false, tx);
    } else if ev.is_command('h') {
        s.open_find(true, tx);
    } else if ev.is_command('g') && s.find.is_some() {
        s.find_step(if shift { -1 } else { 1 }, tx);
    } else if ev.key == Key::Escape && s.find.is_some() {
        s.close_find(tx);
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

/// Remembers the file, mode and window for the next launch.
pub fn on_close(s: &mut State, tx: &mut Tx) {
    s.session.remember(s.doc.path.as_ref(), s.mode, tx.window_maximized());
}

/// Runs every frame: loads the document's images, arms the autosave timer after edits, and
/// saves once it runs out.
pub fn poll(s: &mut State, now: f64, tx: &mut Tx) -> bool {
    let pictures_changed = s.pictures.follow(&s.doc);
    if std::mem::take(&mut s.edited) && s.doc.path.is_some() {
        s.autosave_due = Some(now + AUTOSAVE_AFTER.as_secs_f64());
        tx.wake_after_key(AUTOSAVE, AUTOSAVE_AFTER);
    }
    if s.autosave_due.is_some_and(|due| now >= due) {
        s.autosave(tx);
        return true;
    }
    pictures_changed
}

pub fn on_close_request(s: &mut State, tx: &mut Tx) -> CloseResponse {
    if !s.autosave(tx) {
        s.pending = Some(Then::Close);
        CloseResponse::Defer
    } else {
        CloseResponse::Close
    }
}
