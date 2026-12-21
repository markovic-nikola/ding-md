//! What Ding remembers between launches: the last file, the mode and the window size, kept in
//! Rune's prefs (`~/.config/<app id>/prefs.json`).

use std::cell::Cell;
use std::path::PathBuf;

use rune::prefs::Prefs;

use crate::app::{APP_ID, Mode};

const FILE: &str = "file";
const MODE: &str = "mode";
const WIDTH: &str = "width";
const HEIGHT: &str = "height";
const MAXIMIZED: &str = "maximized";

pub struct Session {
    prefs: Prefs,
    /// The window's content size while not maximized, as the view last laid it out.
    pub window: Cell<Option<(f32, f32)>>,
}

impl Session {
    /// `persist` false keeps everything in memory, so test runs leave real settings alone.
    pub fn open(persist: bool) -> Self {
        let prefs = if persist { Prefs::open(APP_ID) } else { Prefs::memory() };
        Session { prefs, window: Cell::new(None) }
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
