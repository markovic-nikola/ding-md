//! Ding: a modern, minimal Markdown viewer and editor.
//!
//! `ding [FILE.md] [rune flags…]` — in debug builds Rune's headless flags work too, e.g.
//! `ding README.md --snap out.png --scene read`.

#![forbid(unsafe_code)]

mod app;
mod doc;
mod marks;
mod theme;
mod view;

use std::path::PathBuf;

use rune::{App, AppSpec, Titlebar};

use app::{APP_NAME, Mode, State};

const SAMPLE: &str = include_str!("../assets/sample.md");

fn main() {
    // The first argument, unless it is a flag, is the file to open; the rest go to Rune.
    let mut args: Vec<String> = std::env::args().skip(1).collect();
    let path = match args.first() {
        Some(first) if !first.starts_with('-') => Some(PathBuf::from(args.remove(0))),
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
        ..AppSpec::without_init(APP_NAME, (1100.0, 720.0), view::view)
    };

    let state = State::new(path);
    let title = state.title();
    App::new_with(AppSpec { title: title.into(), ..spec }, move || state)
        .args(args)
        // The header is the title bar; on X11 too, Rune draws the frame and caption buttons.
        .titlebar(Titlebar::new(view::HEADER_H).own_frame(true))
        .on_key_capture(app::on_key_capture)
        .on_close_request(app::on_close_request)
        .run();
}
