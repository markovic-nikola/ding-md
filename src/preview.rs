//! What the preview pane shows. In a long document, rebuilding the preview on every key is
//! what makes Split mode lag, so while you type it holds still and catches up at the first
//! pause.

use std::sync::Arc;
use std::time::Duration;

use rune::{Tx, WakeKey};

use crate::doc::Document;
use crate::outline;

/// Documents longer than this (in bytes) wait for a pause before the preview follows.
pub const PAUSE_ABOVE: usize = 20_000;
/// How long typing has to stop before the preview catches up.
pub const PAUSE: Duration = Duration::from_millis(300);
const CATCH_UP: WakeKey = WakeKey::new(3);

/// Text to preview, with where its headings start, keyed for the outline to scroll to.
pub type Source = (Arc<str>, Vec<(usize, String)>);

#[derive(Default)]
pub struct Preview {
    /// The text shown while typing.
    held: Option<Source>,
    /// When the preview catches up, in `poll`'s seconds.
    due: Option<f64>,
}

impl Preview {
    /// After an edit in Split mode: in a long document, hold the preview where the first key of
    /// this burst left it, until typing pauses.
    pub fn edited(&mut self, doc: &Document) {
        if doc.text.len() <= PAUSE_ABOVE {
            self.release();
        } else if self.held.is_none() {
            self.held = Some((doc.text.clone(), block_keys(doc)));
        }
    }

    /// Shows the document as it is from now on.
    pub fn release(&mut self) {
        self.held = None;
        self.due = None;
    }

    /// From `poll`, at `now`: every edit pushes the catch-up back; true when the pause has come
    /// and the preview must draw again.
    pub fn follow(&mut self, now: f64, edited: bool, tx: &mut Tx) -> bool {
        if self.held.is_none() {
            return false;
        }
        if edited || self.due.is_none() {
            self.due = Some(now + PAUSE.as_secs_f64());
            tx.wake_after_key(CATCH_UP, PAUSE);
        } else if self.due.is_some_and(|due| now >= due) {
            self.release();
            return true;
        }
        false
    }

    /// The text to preview, and where its headings start (keyed for the outline).
    pub fn source(&self, doc: &Document) -> Source {
        match &self.held {
            Some(held) => held.clone(),
            None => (doc.text.clone(), block_keys(doc)),
        }
    }

    #[cfg(test)]
    pub fn holding(&self) -> bool {
        self.held.is_some()
    }
}

fn block_keys(doc: &Document) -> Vec<(usize, String)> {
    outline::headings(&doc.text, &doc.marks)
        .iter()
        .enumerate()
        .map(|(i, h)| (h.line.start, outline::preview_key(i)))
        .collect()
}
