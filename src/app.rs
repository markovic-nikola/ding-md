//! App state and everything that changes it: files, layout mode, shortcuts and the
//! unsaved-changes guard.

use std::path::{Path, PathBuf};
use std::sync::mpsc::{self, Receiver, TryRecvError};
use std::time::Duration;

use rune::{ClipboardContent, CloseResponse, FileDialogOptions, Key, KeyEvent, Tx, WakeKey, Waker};

use crate::doc::Document;
use crate::find::{self, Find};
use crate::pictures::Pictures;
use crate::preview::Preview;
use crate::outline;
use crate::session::{Session, Settings, Width, ZOOMS};
use crate::format::{self, Format};
use crate::export::Export;
use crate::format::Change;
use crate::{keys, toolbar, typing};

/// From `[package.metadata.rune.bundle]` in Cargo.toml, via build.rs.
pub const APP_NAME: &str = env!("DING_APP_NAME");
pub const APP_ID: &str = env!("DING_APP_ID");
/// From Cargo.toml; CHANGELOG.md has a section for each.
pub const VERSION: &str = env!("CARGO_PKG_VERSION");
const MD_EXTENSIONS: &[&str] = &["md", "markdown", "mdown", "mkd", "txt"];
/// A named file saves itself (and an untitled one its draft) this long after the last edit.
const AUTOSAVE_AFTER: Duration = Duration::from_secs(1);
const AUTOSAVE: WakeKey = WakeKey::new(1);
/// How often to look for changes other programs made to the open file.
const DISK_CHECK_EVERY: Duration = Duration::from_millis(1500);
const DISK_CHECK: WakeKey = WakeKey::new(2);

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

/// The header's menus.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Popup {
    /// Recent files, Open and New, under the file's name.
    File,
    /// Outline, focus, spelling, zoom and line width.
    View,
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
    next_disk_check: f64,
    /// Another program changed the file while it had unsaved changes here: saving waits until
    /// the user picks a version.
    pub conflict: bool,
    /// What the next launch restores.
    pub session: Session,
    pub settings: Settings,
    /// The open menu, if any.
    pub popup: Option<Popup>,
    /// The document's images, for Live mode.
    pub pictures: Pictures,
    /// What the preview pane shows; it waits for a pause while typing in a long document.
    pub preview: Preview,
    /// Wakes `poll` from other threads.
    pub waker: Option<Waker>,
    /// An export in progress: its result arrives here.
    exporting: Option<Receiver<Result<PathBuf, String>>>,
    /// The file the last export wrote, while its notice shows.
    pub exported: Option<PathBuf>,
    /// Whether Ding opens Markdown files by default, as of the File menu's last opening.
    pub opens_markdown: Option<bool>,
}

impl State {
    /// Opens `path`; without one, a draft a crash left behind, else the file open last time.
    /// The mode is the one last used.
    pub fn new(path: Option<PathBuf>, session: Session) -> Self {
        for word in session.words() {
            rune::spell::learn(&word);
        }
        let draft = if path.is_none() { session.draft() } else { None };
        let path = path.or_else(|| session.last_file()).filter(|_| draft.is_none());
        let mut s = State {
            doc: Document::empty(),
            mode: session.mode().unwrap_or(Mode::Live),
            pending: None,
            notice: None,
            find: None,
            edited: false,
            autosave_due: None,
            next_disk_check: 0.0,
            conflict: false,
            settings: session.settings(),
            popup: None,
            session,
            pictures: Pictures::default(),
            preview: Preview::default(),
            waker: None,
            exporting: None,
            exported: None,
            opens_markdown: None,
        };
        if let Some(path) = path {
            s.load(&path);
        }
        if let Some(text) = draft {
            s.doc = Document::recovered(text);
            s.notice = Some("Recovered the untitled document Ding had open when it last stopped unexpectedly.".into());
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
        if self.mode == Mode::Split {
            self.preview.edited(&self.doc);
        }
        if self.doc.dirty() != was_dirty {
            tx.set_title(self.title());
        }
    }

    pub fn set_mode(&mut self, mode: Mode, tx: &mut Tx) {
        self.mode = mode;
        self.preview.release();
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

    fn apply(&mut self, c: Change, tx: &mut Tx) {
        self.replace(c.range, &c.text, c.select, tx);
    }

    /// Return in the editor: carries a list or quote on. False leaves it to the editor.
    fn type_return(&mut self, tx: &mut Tx) -> bool {
        let Some(c) = typing::on_return(&self.doc.text, self.doc.edit.range()) else { return false };
        self.apply(c, tx);
        true
    }

    /// Tab in the editor: table cells, list levels. False leaves it to the editor.
    fn type_tab(&mut self, back: bool, tx: &mut Tx) -> bool {
        let Some(c) = typing::on_tab(&self.doc.text, self.doc.edit.range(), back) else { return false };
        self.apply(c, tx);
        true
    }

    /// Adds the word at `range` of the document to the dictionary, for this and later launches.
    pub fn add_word(&mut self, (a, b): (usize, usize)) {
        let Some(word) = self.doc.text.get(a..b).map(str::to_string) else { return };
        rune::spell::learn(&word);
        self.session.add_word(&word);
    }

    /// A paste into the editor: an image or image files go in as pictures, and a web address
    /// pasted over words links them. False leaves the paste to the editor.
    pub fn paste(&mut self, content: &ClipboardContent, tx: &mut Tx) -> bool {
        if let Some(image) = content.image() {
            self.paste_image(image.png(), tx);
            return true;
        }
        let images: Vec<PathBuf> = content.files().iter().filter(|p| typing::is_image(p)).cloned().collect();
        if !images.is_empty() {
            self.insert_images(&images, tx);
            return true;
        }
        let pasted = content.url().unwrap_or(content.text());
        let Some(c) = typing::link_paste(&self.doc.text, self.doc.edit.range(), pasted) else { return false };
        self.apply(c, tx);
        true
    }

    /// The folder pictures for this document go in: `images` beside it. None while untitled.
    fn images_dir(&self) -> Option<PathBuf> {
        Some(self.doc.path.as_deref()?.parent()?.join("images"))
    }

    /// Saves a pasted picture beside the document and puts it in.
    fn paste_image(&mut self, png: &[u8], tx: &mut Tx) {
        let Some(dir) = self.images_dir() else {
            self.notice = Some("Save the document first: pasted pictures are saved in a folder beside it.".into());
            return;
        };
        let path = typing::free_name(&dir, "pasted", "png");
        match std::fs::create_dir_all(&dir).and_then(|()| std::fs::write(&path, png)) {
            Ok(()) => self.insert_images(&[path], tx),
            Err(err) => self.notice = Some(format!("Couldn't save the pasted picture: {err}")),
        }
    }

    /// Puts pictures in at the caret, each on its own line. One already inside the document's
    /// folder is linked where it is; others are copied into its `images` folder first, so the
    /// document keeps working when the folder moves. An untitled document links them in place.
    pub fn insert_images(&mut self, paths: &[PathBuf], tx: &mut Tx) {
        let folder = self.doc.path.as_deref().and_then(Path::parent).map(Path::to_path_buf);
        let mut lines = Vec::new();
        for path in paths {
            let path = std::path::absolute(path).unwrap_or_else(|_| path.clone());
            let placed = match (&folder, self.images_dir()) {
                (Some(folder), Some(images)) if !path.starts_with(folder) => {
                    let stem = path.file_stem().map_or("image".into(), |s| s.to_string_lossy().into_owned());
                    let ext = path.extension().map_or("png".into(), |e| e.to_string_lossy().into_owned());
                    let copy = typing::free_name(&images, &stem, &ext);
                    match std::fs::create_dir_all(&images).and_then(|()| std::fs::copy(&path, &copy)) {
                        Ok(_) => copy,
                        Err(err) => {
                            self.notice = Some(format!("Couldn't copy {}: {err}", path.display()));
                            continue;
                        }
                    }
                }
                _ => path,
            };
            let alt = placed.file_stem().map_or(String::new(), |s| s.to_string_lossy().into_owned());
            lines.push(typing::image_markup(&alt, &typing::link_path(folder.as_deref(), &placed)));
        }
        if lines.is_empty() {
            return;
        }
        let c = typing::insert_block(&self.doc.text, self.doc.edit.range(), &lines.join("\n"));
        self.apply(c, tx);
        if self.mode == Mode::Read {
            self.set_mode(Mode::Live, tx);
        }
    }

    /// Asks where to export the document as `format`, then writes it there.
    pub fn export(&mut self, format: Export, tx: &mut Tx) {
        self.popup = None;
        let options = FileDialogOptions {
            title: format!("Export as {}", format.name()),
            file_name: Some(format!("{}.{}", self.doc.stem(), format.extension())),
            ..FileDialogOptions::default()
        }
        .filter(format.name(), &[format.extension()]);
        tx.save_file(options, move |s: &mut State, result, _tx: &mut Tx| match result {
            Ok(Some(path)) => s.export_to(format, path),
            Ok(None) => {}
            Err(err) => s.notice = Some(format!("Save dialog unavailable: {err}")),
        });
    }

    /// Exports on another thread, so a long document doesn't hold the window up.
    pub fn export_to(&mut self, format: Export, path: PathBuf) {
        let (text, title, doc) = (self.doc.text.clone(), self.doc.stem(), self.doc.path.clone());
        let (done, result) = mpsc::channel();
        let waker = self.waker.clone();
        std::thread::spawn(move || {
            let written = format
                .render(&text, &title, doc.as_deref())
                .and_then(|bytes| std::fs::write(&path, bytes).map_err(|err| err.to_string()))
                .map(|()| path);
            let _ = done.send(written);
            if let Some(wake) = waker {
                wake();
            }
        });
        self.exporting = Some(result);
        self.exported = None;
        self.notice = Some(format!("Exporting as {}…", format.name()));
    }

    /// From `poll`: true when an export finished.
    fn follow_export(&mut self) -> bool {
        let Some(result) = &self.exporting else { return false };
        let outcome = match result.try_recv() {
            Err(TryRecvError::Empty) => return false,
            Ok(outcome) => outcome,
            Err(TryRecvError::Disconnected) => Err("the export stopped unexpectedly".into()),
        };
        self.exporting = None;
        match outcome {
            Ok(path) => {
                self.notice = Some(format!("Exported to {}", crate::view::home_relative(&path)));
                self.exported = Some(path);
            }
            Err(err) => self.notice = Some(format!("Couldn't export: {err}")),
        }
        true
    }

    /// Opens what the last export wrote, in the app the system picks for it.
    pub fn open_export(&mut self, tx: &mut Tx) {
        if let Some(path) = self.exported.take()
            && let Err(err) = tx.open_path(&path)
        {
            self.notice = Some(format!("Couldn't open {}: {err}", path.display()));
            return;
        }
        self.notice = None;
    }

    pub fn dismiss_notice(&mut self, _tx: &mut Tx) {
        self.notice = None;
        self.exported = None;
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

    // ---- View settings ---------------------------------------------------------------------

    /// Changes the settings and keeps them for the next launch.
    pub fn change(&mut self, f: impl FnOnce(&mut Settings)) {
        f(&mut self.settings);
        self.session.keep_settings(&self.settings);
    }

    /// One step bigger (`1`) or smaller (`-1`) along `ZOOMS`; `0` back to 100%.
    pub fn zoom(&mut self, step: i32) {
        let now = ZOOMS.iter().position(|z| *z == self.settings.zoom).unwrap_or(2);
        let next = match step {
            0 => 1.0,
            _ => ZOOMS[(now as i32 + step).clamp(0, ZOOMS.len() as i32 - 1) as usize],
        };
        self.change(|s| s.zoom = next);
    }

    pub fn set_width(&mut self, width: Width) {
        self.change(|s| s.width = width);
    }

    /// Match case or whole words changed: the find bar starts again from the caret.
    pub fn change_find(&mut self, f: impl FnOnce(&mut Settings), tx: &mut Tx) {
        self.change(f);
        self.find_changed(tx);
        tx.focus("find", false);
    }

    pub fn toggle_popup(&mut self, popup: Popup) {
        self.popup = if self.popup == Some(popup) { None } else { Some(popup) };
        if self.popup == Some(Popup::File) {
            // Asked each time: another app may have taken Markdown over since.
            self.opens_markdown = crate::desktop::is_default();
        }
    }

    /// Makes Ding the app that opens Markdown files when they're double-clicked.
    pub fn open_markdown_with_ding(&mut self) {
        self.popup = None;
        match crate::desktop::make_default() {
            Ok(()) => {
                self.opens_markdown = Some(true);
                self.notice = Some(format!("Markdown files now open in {APP_NAME}."));
            }
            Err(err) => self.notice = Some(format!("Couldn't make {APP_NAME} the default for Markdown: {err}")),
        }
    }

    /// Puts the caret at heading `i` of the outline and scrolls the editor and preview to it.
    pub fn jump_to_heading(&mut self, i: usize, tx: &mut Tx) {
        let headings = outline::headings(&self.doc.text, &self.doc.marks);
        let Some(h) = headings.get(i) else { return };
        // Clear of the top edge by about a line.
        let margin = 24.0;
        // The caret moves in every mode, so the outline marks the section and editing resumes there.
        (self.doc.edit.anchor, self.doc.edit.focus) = (h.words, h.words);
        if self.mode != Mode::Read {
            tx.focus("editor", false);
            tx.scroll_key_to(outline::editor_key(i), margin);
        }
        if matches!(self.mode, Mode::Read | Mode::Split) {
            tx.scroll_key_to(outline::preview_key(i), margin);
        }
    }

    pub fn open_recent(&mut self, path: PathBuf, tx: &mut Tx) {
        self.popup = None;
        self.request(Then::OpenFile(path), tx);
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
        let found = find::matches(&self.doc.text, &find.query.text, self.settings);
        find.current = find::nearest(&found, self.doc.edit.range().0);
        self.show_match(&found, tx);
    }

    /// Moves to the next (`1`) or previous (`-1`) match, wrapping around.
    pub fn find_step(&mut self, dir: isize, tx: &mut Tx) {
        let Some(find) = &mut self.find else { return };
        let found = find::matches(&self.doc.text, &find.query.text, self.settings);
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
        let found = find::matches(&self.doc.text, &find.query.text, self.settings);
        let Some(m) = found.get(find.current).cloned() else { return };
        let with = find.replacement.text.clone();
        let end = m.start + with.len();
        self.replace(m, &with, (end, end), tx);
        // The next match takes this one's place in the count.
        let found = find::matches(&self.doc.text, &self.find.as_ref().expect("find bar is open").query.text, self.settings);
        if let Some(find) = &mut self.find {
            find.current = find::nearest(&found, end);
        }
        self.show_match(&found, tx);
    }

    pub fn replace_every(&mut self, tx: &mut Tx) {
        let Some(find) = &self.find else { return };
        let found = find::matches(&self.doc.text, &find.query.text, self.settings);
        let Some((range, text)) = find::replace_all(&self.doc.text, &found, &find.replacement.text) else { return };
        let end = range.start + text.len();
        self.replace(range, &text, (end, end), tx);
        self.find_changed(tx);
    }

    fn load(&mut self, path: &Path) {
        match Document::load(path) {
            Ok(doc) => {
                self.doc = doc;
                self.preview.release();
                self.notice = None;
                self.conflict = false;
                self.session.add_recent(path);
            }
            Err(err) => self.notice = Some(format!("Couldn't open {}: {err}", path.display())),
        }
    }

    // ---- Guarded actions -------------------------------------------------------------------

    /// Files dropped on the window: pictures go in at the caret; otherwise the first Markdown
    /// file opens.
    pub fn open_dropped(&mut self, paths: &[PathBuf], tx: &mut Tx) {
        let images: Vec<PathBuf> = paths.iter().filter(|p| typing::is_image(p)).cloned().collect();
        if !images.is_empty() {
            self.insert_images(&images, tx);
        } else if let Some(path) = paths.iter().find(|p| is_markdown(p)) {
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
                self.preview.release();
                self.notice = None;
                self.conflict = false;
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
        if self.doc.path.is_none() {
            self.session.keep_draft(None);
        }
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

    /// Saves a named file with unsaved changes, unless another program changed it too, and
    /// keeps an untitled one's text as a draft to recover. True when nothing is left unsaved.
    fn autosave(&mut self, tx: &mut Tx) -> bool {
        self.autosave_due = None;
        if self.doc.path.is_none() {
            self.session.keep_draft(self.doc.dirty().then_some(&*self.doc.text));
        }
        if let (true, Some(path)) = (self.doc.dirty(), self.doc.path.clone())
            && !self.found_conflict()
        {
            self.write(&path, None, tx);
        }
        !self.doc.dirty()
    }

    /// Saves to the current file (or asks where), then runs `then` if the save succeeded.
    pub fn save(&mut self, then: Option<Then>, tx: &mut Tx) {
        match self.doc.path.clone() {
            Some(_) if self.found_conflict() => self.pending = then,
            Some(path) => self.write(&path, then, tx),
            None => save_dialog(self, then, tx),
        }
    }

    /// Whether writing now would overwrite another program's changes; then the user chooses.
    fn found_conflict(&mut self) -> bool {
        self.conflict |= self.doc.changed_on_disk();
        self.conflict
    }

    /// Follows changes other programs make to the file: quietly when nothing here is unsaved,
    /// else by asking which version to keep.
    fn check_disk(&mut self, tx: &mut Tx) -> bool {
        if self.conflict || !self.doc.changed_on_disk() {
            return false;
        }
        if self.doc.dirty() {
            self.conflict = true;
        } else {
            self.reload(tx);
        }
        true
    }

    fn reload(&mut self, tx: &mut Tx) {
        match self.doc.reload() {
            Ok(()) => {
                self.preview.release();
                self.conflict = false;
                tx.set_title(self.title());
            }
            Err(err) => self.notice = Some(format!("Couldn't reload {}: {err}", self.doc.name())),
        }
    }

    /// Conflict resolved by keeping this version: it replaces the file.
    pub fn keep_mine(&mut self, tx: &mut Tx) {
        self.conflict = false;
        let then = self.pending.take();
        if let Some(path) = self.doc.path.clone() {
            self.write(&path, then, tx);
        }
    }

    /// Conflict resolved by taking the file's version; undo brings this one back.
    pub fn take_theirs(&mut self, tx: &mut Tx) {
        self.reload(tx);
        if let Some(then) = self.pending.take().filter(|_| !self.conflict) {
            self.run(then, tx);
        }
    }

    pub(crate) fn write(&mut self, path: &Path, then: Option<Then>, tx: &mut Tx) {
        let was_untitled = self.doc.path.is_none();
        match self.doc.save_to(path) {
            Ok(()) => {
                if was_untitled {
                    self.session.keep_draft(None);
                    self.session.add_recent(path);
                }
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

/// Whether `path` is something Ding takes when dropped: Markdown to open, or a picture.
pub fn accepts_drop(path: &Path) -> bool {
    is_markdown(path) || typing::is_image(path)
}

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

/// Alt plus `c`, as the find bar's options use.
fn is_alt(ev: &KeyEvent, c: char) -> bool {
    ev.mods.alt && !ev.mods.ctrl && matches!(&ev.key, Key::Text(t) if t.eq_ignore_ascii_case(c.encode_utf8(&mut [0; 4])))
}

/// Window-wide shortcuts; they run before the focused editor sees the key.
pub fn on_key_capture(s: &mut State, ev: &KeyEvent, tx: &mut Tx) -> bool {
    let shift = ev.mods.shift;
    let plain = !ev.mods.ctrl && !ev.mods.alt && !ev.mods.cmd;
    let writing = s.doc.edit.focused && s.mode != Mode::Read;
    if writing && plain && !shift && ev.key == Key::Enter {
        return s.type_return(tx);
    } else if writing && plain && ev.key == Key::Tab {
        return s.type_tab(shift, tx);
    } else if ev.key == Key::Escape && s.popup.is_some() {
        s.popup = None;
    } else if is_alt(ev, 'c') && s.find.is_some() {
        s.change_find(|o| o.match_case ^= true, tx);
    } else if is_alt(ev, 'w') && s.find.is_some() {
        s.change_find(|o| o.whole_word ^= true, tx);
    } else if keys::OUTLINE.matches(ev) {
        s.change(|o| o.outline ^= true);
    } else if keys::FOCUS.matches(ev) {
        s.change(|o| o.focus ^= true);
    } else if keys::SPELLING.matches(ev) {
        s.change(|o| o.spellcheck ^= true);
    } else if keys::ZOOM_IN.matches(ev) {
        s.zoom(1);
    } else if keys::ZOOM_OUT.matches(ev) {
        s.zoom(-1);
    } else if keys::ZOOM_RESET.matches(ev) {
        s.zoom(0);
    } else if keys::RECENT.matches(ev) {
        s.toggle_popup(Popup::File);
    } else if ev.is_command('s') && shift {
        save_dialog(s, None, tx);
    } else if ev.is_command('s') {
        s.save(None, tx);
    } else if keys::OPEN.matches(ev) {
        s.request(Then::Open, tx);
    } else if keys::NEW.matches(ev) {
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
    let mut changed = s.pictures.follow(&s.doc);
    changed |= s.follow_export();
    changed |= s.preview.follow(now, s.edited, tx);
    if now >= s.next_disk_check {
        s.next_disk_check = now + DISK_CHECK_EVERY.as_secs_f64();
        tx.wake_after_key(DISK_CHECK, DISK_CHECK_EVERY);
        changed |= s.check_disk(tx);
    }
    if std::mem::take(&mut s.edited) {
        s.autosave_due = Some(now + AUTOSAVE_AFTER.as_secs_f64());
        tx.wake_after_key(AUTOSAVE, AUTOSAVE_AFTER);
    }
    if s.autosave_due.is_some_and(|due| now >= due) {
        s.autosave(tx);
        return true;
    }
    changed
}

pub fn on_close_request(s: &mut State, tx: &mut Tx) -> CloseResponse {
    if !s.autosave(tx) {
        s.pending = Some(Then::Close);
        CloseResponse::Defer
    } else {
        CloseResponse::Close
    }
}
