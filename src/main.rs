//! Ding: a modern, minimal Markdown viewer and editor.
//!
//! `ding [FILE.md] [rune flags…]` — in debug builds Rune's headless flags work too, e.g.
//! `ding README.md --snap out.png --scene read`.

#![forbid(unsafe_code)]

mod app;
mod doc;
mod find;
mod format;
mod live;
mod marks;
mod pictures;
mod session;
mod theme;
mod toolbar;
mod view;

use std::path::PathBuf;

use rune::{App, AppSpec, Titlebar};

use app::{APP_ID, APP_NAME, Mode, State};

const SAMPLE: &str = include_str!("../assets/sample.md");

fn main() {
    // Matches the installed desktop entry, so the window groups under Ding's launcher icon.
    rune::set_app_id(APP_ID);

    // The first argument, unless it is a flag, is the file to open; the rest go to Rune.
    let mut args: Vec<String> = std::env::args().skip(1).collect();
    let path = match args.first() {
        Some(first) if !first.starts_with('-') => Some(path_from_arg(&args.remove(0))),
        _ => None,
    };

    let spec = AppSpec::<State> {
        min_size: Some((520.0, 360.0)),
        scenes: &[
            ("sample", |s| s.doc = doc::Document::with_text(None, SAMPLE.into())),
            ("write", |s| {
                s.doc = doc::Document::with_text(None, SAMPLE.into());
                s.mode = Mode::Write;
            }),
            ("split", |s| {
                s.doc = doc::Document::with_text(None, SAMPLE.into());
                s.mode = Mode::Split;
            }),
            ("read", |s| {
                s.doc = doc::Document::with_text(None, SAMPLE.into());
                s.mode = Mode::Read;
            }),
            ("unsaved", |s| {
                s.doc = doc::Document::with_text(None, SAMPLE.into());
                s.doc.edit.text.push_str("\nAn unsaved line.\n");
                s.doc.sync();
                s.pending = Some(app::Then::Close);
            }),
        ],
        poll: Some(app::poll),
        setup: Some(|s, waker| s.pictures.start(waker)),
        ..AppSpec::without_init(APP_NAME, (1100.0, 720.0), view::view)
    };

    // Rune's tooling flags (--snap, --script…) mean a test run: it remembers nothing.
    let session = session::Session::open(args.is_empty());
    let size = session.size().unwrap_or(spec.size);
    let maximized = session.maximized();
    let state = State::new(path, session);
    let title = state.title();
    App::new_with(AppSpec { title: title.into(), size, ..spec }, move || state)
        .args(args)
        .maximized(maximized)
        .on_close(app::on_close)
        // The header is the title bar; on X11 too, Rune draws the frame and caption buttons.
        .titlebar(Titlebar::new(view::HEADER_H).own_frame(true))
        .on_key_capture(app::on_key_capture)
        .on_close_request(app::on_close_request)
        .run();
}

/// A plain path, or a `file://` URI as file managers pass through the desktop entry's `%U`.
fn path_from_arg(arg: &str) -> PathBuf {
    let Some(rest) = arg.strip_prefix("file://") else {
        return PathBuf::from(arg);
    };
    // Drop an optional host ("file://localhost/…"), then undo percent-encoding.
    let path = rest.find('/').map_or(rest, |i| &rest[i..]);
    let bytes = path.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        let hex = bytes.get(i + 1..i + 3).and_then(|h| std::str::from_utf8(h).ok());
        match (bytes[i], hex.and_then(|h| u8::from_str_radix(h, 16).ok())) {
            (b'%', Some(b)) => {
                out.push(b);
                i += 3;
            }
            (b, _) => {
                out.push(b);
                i += 1;
            }
        }
    }
    PathBuf::from(String::from_utf8_lossy(&out).into_owned())
}

#[cfg(test)]
mod tests {
    use super::path_from_arg;
    use std::path::Path;

    #[test]
    fn plain_paths_pass_through() {
        assert_eq!(path_from_arg("notes/a b.md"), Path::new("notes/a b.md"));
    }

    #[test]
    fn file_uris_are_decoded() {
        assert_eq!(path_from_arg("file:///home/me/My%20Notes.md"), Path::new("/home/me/My Notes.md"));
        assert_eq!(path_from_arg("file://localhost/tmp/%C3%BC.md"), Path::new("/tmp/ü.md"));
    }
}
