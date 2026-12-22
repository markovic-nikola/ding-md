//! What Ding remembers between launches: the last file, the mode and the window size, kept in
//! Rune's prefs (`~/.config/<app id>/prefs.json`), and beside them a copy of an untitled
//! document's unsaved text, so a crash doesn't lose it.

use std::cell::Cell;
use std::path::{Path, PathBuf};

use rune::prefs::Prefs;

use crate::app::{APP_ID, Mode};

const FILE: &str = "file";
const MODE: &str = "mode";
const WIDTH: &str = "width";
const HEIGHT: &str = "height";
const MAXIMIZED: &str = "maximized";
const RECENT: &str = "recent";
const OUTLINE: &str = "outline";
const FOCUS: &str = "focus";
const SPELLCHECK: &str = "spellcheck";
const ZOOM: &str = "zoom";
const LINE_WIDTH: &str = "width_name";
const MATCH_CASE: &str = "match_case";
const WHOLE_WORD: &str = "whole_word";
const WORDS: &str = "words";

/// How many files the recent list keeps.
const RECENT_MAX: usize = 10;

/// How Ding is set up to look and behave, kept between launches.
#[derive(Clone, Copy, PartialEq, Debug)]
pub struct Settings {
    pub outline: bool,
    /// Dims everything but the paragraph being written.
    pub focus: bool,
    pub spellcheck: bool,
    /// The document's type size, as a multiple; the window's own controls keep theirs.
    pub zoom: f32,
    pub width: Width,
    pub match_case: bool,
    pub whole_word: bool,
}

impl Default for Settings {
    fn default() -> Self {
        Settings {
            outline: false,
            focus: false,
            spellcheck: true,
            zoom: 1.0,
            width: Width::Medium,
            match_case: false,
            whole_word: false,
        }
    }
}

/// How long the text's lines run.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Width {
    Narrow,
    Medium,
    Wide,
}

impl Width {
    pub const ALL: [(Width, &'static str); 3] = [(Width::Narrow, "Narrow"), (Width::Medium, "Medium"), (Width::Wide, "Wide")];

    /// The text column, in points at 100% zoom.
    pub fn points(self) -> f32 {
        match self {
            Width::Narrow => 520.0,
            Width::Medium => 640.0,
            Width::Wide => 820.0,
        }
    }

    fn name(self) -> &'static str {
        Self::ALL.iter().find(|(w, _)| *w == self).map_or("Medium", |(_, n)| n)
    }
}

/// The steps Ctrl+= and Ctrl+- move through.
pub const ZOOMS: [f32; 9] = [0.8, 0.9, 1.0, 1.1, 1.25, 1.4, 1.6, 1.8, 2.0];

pub struct Session {
    prefs: Prefs,
    /// Where an untitled document's unsaved text is kept; none for a session kept in memory.
    draft: Option<PathBuf>,
    /// The window's content size while not maximized, as the view last laid it out.
    pub window: Cell<Option<(f32, f32)>>,
}

impl Session {
    /// `persist` false keeps everything in memory, so test runs leave real settings alone.
    pub fn open(persist: bool) -> Self {
        Self::with(if persist { Prefs::open(APP_ID) } else { Prefs::memory() })
    }

    /// A session kept in `dir`, for tests.
    #[cfg(test)]
    pub fn in_dir(dir: &Path) -> Self {
        Self::with(Prefs::at(dir.join("prefs.json")))
    }

    fn with(prefs: Prefs) -> Self {
        let draft = prefs.path().and_then(Path::parent).map(|dir| dir.join("draft.md"));
        Session { prefs, draft, window: Cell::new(None) }
    }

    /// Unsaved untitled text left behind when Ding last closed without asking.
    pub fn draft(&self) -> Option<String> {
        std::fs::read_to_string(self.draft.as_ref()?).ok().filter(|t| !t.is_empty())
    }

    /// Keeps `text` as the draft to recover, or with `None` lets go of it.
    pub fn keep_draft(&self, text: Option<&str>) {
        let Some(path) = &self.draft else { return };
        // Best effort, like the rest of the session.
        match text {
            Some(text) => {
                std::fs::create_dir_all(path.parent().unwrap_or(Path::new("."))).ok();
                std::fs::write(path, text).ok();
            }
            None => {
                std::fs::remove_file(path).ok();
            }
        }
    }

    /// The file open when Ding last closed, if it still exists.
    pub fn last_file(&self) -> Option<PathBuf> {
        self.prefs.get::<String>(FILE).map(PathBuf::from).filter(|p| p.is_file())
    }

    pub fn mode(&self) -> Option<Mode> {
        let name = self.prefs.get::<String>(MODE)?;
        Mode::ALL.iter().find(|(_, label)| *label == name).map(|(mode, _)| *mode)
    }

    pub fn size(&self) -> Option<(f32, f32)> {
        Some((self.prefs.get(WIDTH)?, self.prefs.get(HEIGHT)?))
    }

    pub fn maximized(&self) -> bool {
        self.prefs.get(MAXIMIZED).unwrap_or(false)
    }

    pub fn settings(&self) -> Settings {
        let d = Settings::default();
        let p = &self.prefs;
        let width = p.get::<String>(LINE_WIDTH).and_then(|n| Width::ALL.iter().find(|(_, l)| *l == n).map(|(w, _)| *w));
        Settings {
            outline: p.get(OUTLINE).unwrap_or(d.outline),
            focus: p.get(FOCUS).unwrap_or(d.focus),
            spellcheck: p.get(SPELLCHECK).unwrap_or(d.spellcheck),
            zoom: p.get::<f32>(ZOOM).filter(|z| ZOOMS.contains(z)).unwrap_or(d.zoom),
            width: width.unwrap_or(d.width),
            match_case: p.get(MATCH_CASE).unwrap_or(d.match_case),
            whole_word: p.get(WHOLE_WORD).unwrap_or(d.whole_word),
        }
    }

    pub fn keep_settings(&mut self, s: &Settings) {
        let p = &mut self.prefs;
        p.set(OUTLINE, &s.outline).ok();
        p.set(FOCUS, &s.focus).ok();
        p.set(SPELLCHECK, &s.spellcheck).ok();
        p.set(ZOOM, &s.zoom).ok();
        p.set(LINE_WIDTH, s.width.name()).ok();
        p.set(MATCH_CASE, &s.match_case).ok();
        p.set(WHOLE_WORD, &s.whole_word).ok();
    }

    /// Words added to the dictionary, which the spell checker would otherwise forget at exit.
    pub fn words(&self) -> Vec<String> {
        self.prefs.get(WORDS).unwrap_or_default()
    }

    pub fn add_word(&mut self, word: &str) {
        let mut words = self.words();
        if !words.iter().any(|w| w == word) {
            words.push(word.to_string());
            words.sort();
            self.prefs.set(WORDS, &words).ok();
        }
    }

    /// Files opened or saved lately, newest first, that still exist.
    pub fn recent(&self) -> Vec<PathBuf> {
        let paths: Vec<String> = self.prefs.get(RECENT).unwrap_or_default();
        paths.into_iter().map(PathBuf::from).filter(|p| p.is_file()).collect()
    }

    /// Puts `path` at the top of the recent list.
    pub fn add_recent(&mut self, path: &Path) {
        let path = std::path::absolute(path).unwrap_or_else(|_| path.to_path_buf());
        let mut paths: Vec<String> = self.prefs.get(RECENT).unwrap_or_default();
        let text = path.to_string_lossy().into_owned();
        paths.retain(|p| *p != text);
        paths.insert(0, text);
        paths.truncate(RECENT_MAX);
        self.prefs.set(RECENT, &paths).ok();
    }

    /// Writes what the next launch restores. Failures are ignored: it's a convenience.
    pub fn remember(&mut self, file: Option<&PathBuf>, mode: Mode, maximized: bool) {
        match file {
            Some(path) => self.prefs.set(FILE, &path.to_string_lossy().into_owned()).ok(),
            None => self.prefs.remove(FILE).ok(),
        };
        if let Some((_, label)) = Mode::ALL.iter().find(|(m, _)| *m == mode) {
            self.prefs.set(MODE, *label).ok();
        }
        if let Some((w, h)) = self.window.get() {
            self.prefs.set(WIDTH, &w).ok();
            self.prefs.set(HEIGHT, &h).ok();
        }
        self.prefs.set(MAXIMIZED, &maximized).ok();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn settings_and_recent_files_come_back() {
        let dir = std::env::temp_dir().join(format!("ding-session-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let files: Vec<PathBuf> = (0..12).map(|i| dir.join(format!("{i}.md"))).collect();
        for f in &files {
            std::fs::write(f, "").unwrap();
        }
        let wanted = Settings { outline: true, zoom: 1.25, width: Width::Wide, whole_word: true, ..Settings::default() };
        {
            let mut s = Session::in_dir(&dir);
            assert_eq!(s.settings(), Settings::default());
            s.keep_settings(&wanted);
            for f in &files {
                s.add_recent(f);
            }
            s.add_recent(&files[3]);
            s.add_word("Rune");
            s.add_word("Ding");
            s.add_word("Rune");
        }
        let s = Session::in_dir(&dir);
        assert_eq!(s.settings(), wanted);
        assert_eq!(s.words(), ["Ding", "Rune"], "added words stay, once each");
        let recent = s.recent();
        assert_eq!(recent.len(), RECENT_MAX);
        assert_eq!((&recent[0], &recent[1]), (&files[3], &files[11]), "newest first, no repeats");
        std::fs::remove_dir_all(dir).ok();
    }
}
