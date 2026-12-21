//! Ding and the desktop: whether double-clicking a Markdown file opens Ding, and making it so.
//! Both go through `xdg-mime`, which every freedesktop desktop ships.

use std::process::Command;

use crate::app::APP_ID;

/// The MIME types Ding's desktop entry declares (from Cargo.toml's `file_types`).
fn mime_types() -> impl Iterator<Item = &'static str> {
    env!("DING_MIME_TYPES").split(';').filter(|m| !m.is_empty())
}

fn entry() -> String {
    format!("{APP_ID}.desktop")
}

/// Whether Ding opens Markdown files by default; None when the desktop can't say.
pub fn is_default() -> Option<bool> {
    if cfg!(test) {
        return None;
    }
    let mime = mime_types().next()?;
    let out = Command::new("xdg-mime").args(["query", "default", mime]).output().ok()?;
    out.status.success().then(|| String::from_utf8_lossy(&out.stdout).trim() == entry())
}

/// Makes Ding the app that opens Markdown files.
pub fn make_default() -> Result<(), String> {
    let status = Command::new("xdg-mime")
        .args(["default", &entry()])
        .args(mime_types())
        .status()
        .map_err(|err| format!("couldn't run xdg-mime: {err}"))?;
    if status.success() { Ok(()) } else { Err(format!("xdg-mime failed ({status})")) }
}

#[cfg(test)]
mod tests {
    #[test]
    fn the_mime_types_come_from_the_bundle_settings() {
        assert_eq!(super::mime_types().collect::<Vec<_>>(), ["text/markdown", "text/x-markdown"]);
    }
}
