//! Shortcuts that menus also show: one place for each key and the label it shows.

use rune::{Key, KeyEvent};

#[derive(Clone, Copy)]
pub enum Chord {
    /// Ctrl and `key`; `shift` says whether Shift is held, or `None` when it doesn't matter
    /// (Ctrl+= and Ctrl++ are one key on most layouts).
    Ctrl { key: char, shift: Option<bool>, also: Option<char> },
    /// A function key.
    F(u8),
}

impl Chord {
    const fn ctrl(key: char) -> Self {
        Chord::Ctrl { key, shift: Some(false), also: None }
    }

    const fn ctrl_shift(key: char) -> Self {
        Chord::Ctrl { key, shift: Some(true), also: None }
    }

    pub fn matches(self, ev: &KeyEvent) -> bool {
        match self {
            Chord::Ctrl { key, shift, also } => {
                (ev.is_command(key) || also.is_some_and(|c| ev.is_command(c)))
                    && shift.is_none_or(|shift| shift == ev.mods.shift)
            }
            Chord::F(n) => ev.key == Key::Function(n),
        }
    }

    pub fn label(self) -> String {
        match self {
            Chord::Ctrl { key, shift, .. } => {
                let shift = if shift == Some(true) { "Shift+" } else { "" };
                format!("Ctrl+{shift}{}", key.to_ascii_uppercase())
            }
            Chord::F(n) => format!("F{n}"),
        }
    }
}

pub const NEW: Chord = Chord::ctrl('n');
pub const OPEN: Chord = Chord::ctrl('o');
pub const RECENT: Chord = Chord::ctrl('r');
pub const OUTLINE: Chord = Chord::ctrl_shift('l');
pub const FOCUS: Chord = Chord::ctrl_shift('f');
pub const SPELLING: Chord = Chord::F(7);
pub const ZOOM_IN: Chord = Chord::Ctrl { key: '=', shift: None, also: Some('+') };
pub const ZOOM_OUT: Chord = Chord::Ctrl { key: '-', shift: None, also: None };
pub const ZOOM_RESET: Chord = Chord::ctrl('0');
