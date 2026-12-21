# Ding

A modern, minimal Markdown viewer and editor for Linux, built in Rust on [Rune](https://github.com/anomalyco/rune).

## Run

```sh
cargo run -- path/to/file.md
```

Without a file it opens an empty, untitled document. The first build fetches Rune and the pinned toolchain (see `rust-toolchain.toml`), so it takes a few minutes.

## Install

Packaging uses Rune's CLI. Install it once, at the Rune revision `Cargo.toml` pins:

```sh
cargo install --locked --git https://github.com/anomalyco/rune --rev <rev> rune-cli
```

**For your user, no root:** builds a release and puts the binary, desktop entry and icon under `~/.local`, so Ding shows up in your app launcher and in "Open With" for `.md` files.

```sh
scripts/install.sh
scripts/install.sh --uninstall
```

**As packages:** writes a `.deb`, a `.tar.gz` and a plain folder layout to `target/bundle/`.

```sh
rune bundle
sudo apt install ./target/bundle/ding-md_*.deb
```

To make Ding the default app for Markdown files:

```sh
xdg-mime default md.ding.Ding.desktop text/markdown
```

Name, app ID, icon, categories and file types live in one place: `[package.metadata.rune.bundle]` in `Cargo.toml`. The bundler generates the desktop entry from it, and `build.rs` passes the name and ID to the app.

## Use

| Action                      | Keys               |
| --------------------------- | ------------------ |
| New                         | Ctrl+N             |
| Open                        | Ctrl+O             |
| Save                        | Ctrl+S             |
| Save as                     | Ctrl+Shift+S       |
| Write / Live / Split / Read | Ctrl+1 / 2 / 3 / 4 |
| Bold / Italic               | Ctrl+B / Ctrl+I    |
| Strikethrough               | Ctrl+Shift+X       |
| Code / Link                 | Ctrl+E / Ctrl+K    |
| Find / Find and replace     | Ctrl+F / Ctrl+H    |
| Next / previous match       | Ctrl+G / Ctrl+Shift+G |
| Close the find bar          | Esc                |
| Close                       | Ctrl+W, Ctrl+Q     |

**Write** shows the Markdown source. **Live**, where Ding opens, shows it as the formatted page while you type: the syntax disappears, except on the line you're editing, and a toolbar adds or removes headings, emphasis, links, lists, quotes and code. **Split** puts the source beside the preview, and **Read** shows the preview alone.

In Live, clicking a task's circle ticks it off, table header rows are bold, and images from local files show under their line, fitted to the text column (web images stay as their alt text). Relative image paths are read from the document's folder.

Find matches text regardless of case and highlights every match; Return in the find field goes to the next one, and Replace all is one edit, so one undo brings everything back.

A file with a name saves itself a second after you stop typing, and again before Ding opens another file or closes. An untitled document can't, so closing, opening or starting a new file then asks whether to save first; so does any change Ding couldn't write.

Drop a Markdown file on the window to open it. Ding reopens the last file, mode and window size when started without a file; they are kept in `~/.config/md.ding.Ding/prefs.json`.

## Check the UI headlessly

Debug builds include Rune's headless tooling, which renders to PNG without a display:

```sh
cargo run -- --snap out.png --scene sample --theme dark
cargo run -- --list-scenes
```

Scenes (`sample` in the default Live mode, then `write`, `split`, `read` and `unsaved`) are defined in `src/main.rs`.

## Layout

- `src/main.rs`: startup, command-line file argument, test scenes
- `src/app.rs`: state, files, shortcuts, autosave, unsaved-changes guard
- `src/session.rs`: what Ding remembers between launches
- `src/find.rs`: find and replace, and its bar
- `src/pictures.rs`: loading the images Live mode shows
- `src/doc.rs`: the document model (path, text, dirty state, derived marks and word count)
- `src/marks.rs`: finds Markdown syntax and what it means, for both Write and Live
- `src/live.rs`: Live mode, which hides the syntax and styles the words
- `src/format.rs`: formatting commands, each one undoable edit
- `src/toolbar.rs`: Live mode's toolbar and the formatting shortcuts
- `src/theme.rs`: the palette and type, the single source for every colour and size
- `src/view.rs`: the UI
- `assets/icon.svg`: the app icon
- `scripts/install.sh`: per-user install from the bundler's output

## Updating Rune

Rune is pre-release. Both Rune lines in `Cargo.toml` pin the same `rev`; bump them together, and match `rust-toolchain.toml` to the `rust-toolchain.toml` of Rune at that revision.
