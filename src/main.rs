//! Ding: a modern, minimal Markdown viewer and editor.
//!
//! `ding [FILE.md] [rune flags…]` — in debug builds Rune's headless flags work too, e.g.
//! `ding README.md --snap out.png --scene read`.

#![forbid(unsafe_code)]

mod app;
mod desktop;
mod doc;
mod export;
mod find;
#[cfg(test)]
mod flows;
mod format;
mod keys;
mod live;
mod marks;
mod outline;
mod pictures;
mod preview;
mod session;
mod theme;
mod toolbar;
mod typing;
mod view;

use std::path::{Path, PathBuf};

use rune::{App, AppSpec, Titlebar};

use app::{APP_ID, APP_NAME, Mode, State};

const SAMPLE: &str = include_str!("../assets/sample.md");

/// A headless test scene (`--scene NAME`): its name, and how it sets up the state.
type Scene = (&'static str, fn(&mut State));

fn sample(s: &mut State) {
    s.doc = doc::Document::with_text(None, SAMPLE.into());
}

/// The sample with the caret in its second paragraph.
fn writing(s: &mut State) {
    sample(s);
    let at = SAMPLE.find("A quiet").unwrap_or(0) + 4;
    s.doc.edit.set_caret(at);
    s.doc.edit.focused = true;
}

const SCENES: &[Scene] = &[
    ("sample", sample),
    ("write", |s| {
        sample(s);
        s.mode = Mode::Write;
    }),
    ("split", |s| {
        sample(s);
        s.mode = Mode::Split;
    }),
    ("read", |s| {
        sample(s);
        s.mode = Mode::Read;
    }),
    ("unsaved", |s| {
        sample(s);
        s.doc.edit.text.push_str("\nAn unsaved line.\n");
        s.doc.sync();
        s.pending = Some(app::Then::Close);
    }),
    ("conflict", |s| {
        sample(s);
        s.conflict = true;
    }),
    ("outline", |s| {
        writing(s);
        s.settings.outline = true;
    }),
    ("focus", |s| {
        writing(s);
        s.settings.focus = true;
    }),
    ("focus-write", |s| {
        writing(s);
        s.settings.focus = true;
        s.mode = Mode::Write;
    }),
    ("zoom", |s| {
        sample(s);
        s.settings.zoom = 1.25;
        s.settings.width = session::Width::Narrow;
    }),
    ("view-menu", |s| {
        sample(s);
        s.popup = Some(app::Popup::View);
    }),
    ("file-menu", |s| {
        sample(s);
        s.popup = Some(app::Popup::File);
        // As on a desktop where another app opens Markdown.
        s.opens_markdown = Some(false);
    }),
    ("find-options", |s| {
        sample(s);
        s.settings.whole_word = true;
        s.find = Some(find::Find::new("ding", false));
    }),
];

fn main() {
    // Matches the installed desktop entry, so the window groups under Ding's launcher icon.
    rune::set_app_id(APP_ID);

    // The first argument, unless it is a flag, is the file to open; the rest go to Rune.
    let mut args: Vec<String> = std::env::args().skip(1).collect();
    let path = match args.first() {
        Some(first) if !first.starts_with('-') => Some(path_from_arg(&args.remove(0))),
        _ => None,
    };

    if args.iter().any(|a| a == "--version") {
        println!("{APP_NAME} {}", app::VERSION);
        return;
    }

    // `ding notes.md --export notes.pdf` writes the export and quits, without a window.
    if let (Some(path), Some(i)) = (&path, args.iter().position(|a| a == "--export")) {
        std::process::exit(export_and_quit(path, args.get(i + 1).map(PathBuf::from)));
    }

    // Rune's tooling flags (--snap, --script…) mean a test run: it remembers nothing.
    let session = session::Session::open(args.is_empty());
    app(path, session).args(args).run();
}

/// Ding, opening `path` (or what `session` restores).
fn app(path: Option<PathBuf>, session: session::Session) -> App<State> {
    let spec = AppSpec::<State> {
        min_size: Some((520.0, 360.0)),
        scenes: SCENES,
        poll: Some(app::poll),
        setup: Some(|s, waker| {
            s.pictures.start(waker.clone());
            s.waker = Some(waker);
        }),
        ..AppSpec::without_init(APP_NAME, (1100.0, 720.0), view::view)
    };
    let size = session.size().unwrap_or(spec.size);
    let maximized = session.maximized();
    let state = State::new(path, session);
    let title = state.title();
    App::new_with(AppSpec { title: title.into(), size, ..spec }, move || state)
        .maximized(maximized)
        .on_close(app::on_close)
        // The header is the title bar; on X11 too, Rune draws the frame and caption buttons.
        .titlebar(Titlebar::new(view::HEADER_H).own_frame(true))
        .on_key_capture(app::on_key_capture)
        .on_close_request(app::on_close_request)
}

/// A plain path, or a `file://` URI as file managers pass through the desktop entry's `%U`.
/// Exports `path` to `out` (by its extension: .html or .pdf); the exit code says how it went.
fn export_and_quit(path: &Path, out: Option<PathBuf>) -> i32 {
    let formats = || export::Export::ALL.map(|f| format!(".{}", f.extension())).join(" or ");
    let Some(out) = out else {
        eprintln!("ding: --export needs a file to write, ending in {}", formats());
        return 2;
    };
    let ext = out.extension().and_then(|e| e.to_str()).unwrap_or_default().to_ascii_lowercase();
    let Some(format) = export::Export::ALL.into_iter().find(|f| f.extension() == ext) else {
        eprintln!("ding: can't export to {}: the name must end in {}", out.display(), formats());
        return 2;
    };
    let text = match std::fs::read_to_string(path) {
        Ok(text) => text,
        Err(err) => {
            eprintln!("ding: couldn't read {}: {err}", path.display());
            return 1;
        }
    };
    let title = path.file_stem().map_or("Untitled".into(), |s| s.to_string_lossy().into_owned());
    match format.render(&text, &title, Some(path)).and_then(|bytes| std::fs::write(&out, bytes).map_err(|e| e.to_string())) {
        Ok(()) => 0,
        Err(err) => {
            eprintln!("ding: couldn't export {}: {err}", path.display());
            1
        }
    }
}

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
