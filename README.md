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

| Action                               | Keys                     |
| ------------------------------------ | ------------------------ |
| New / Open                           | Ctrl+N / Ctrl+O          |
| Recent files                         | Ctrl+R                   |
| Save / Save as                       | Ctrl+S / Ctrl+Shift+S    |
| Write / Live / Split / Read          | Ctrl+1 / 2 / 3 / 4       |
| Bold / Italic                        | Ctrl+B / Ctrl+I          |
| Strikethrough                        | Ctrl+Shift+X             |
| Code / Link                          | Ctrl+E / Ctrl+K          |
| Next table cell / list level in      | Tab                      |
| Previous table cell / list level out | Shift+Tab                |
| A plain new line in a list           | Shift+Return             |
| Find / Find and replace              | Ctrl+F / Ctrl+H          |
| Next / previous match                | Ctrl+G / Ctrl+Shift+G    |
| Match case / whole words             | Alt+C / Alt+W (in find)  |
| Close the find bar or a menu         | Esc                      |
| Outline                              | Ctrl+Shift+L             |
| Focus on the paragraph               | Ctrl+Shift+F             |
| Check spelling                       | F7                       |
| Bigger / smaller / actual size text  | Ctrl+= / Ctrl+- / Ctrl+0 |
| Close                                | Ctrl+W, Ctrl+Q           |

**Write** shows the Markdown source. **Live**, where Ding opens, shows it as the formatted page while you type: the syntax disappears, except on the line you're editing, and a toolbar adds or removes headings, emphasis, links, lists, quotes and code. **Split** puts the source beside the preview, and **Read** shows the preview alone.

In Live, clicking a task's circle ticks it off, table header rows are bold, and images from local files show under their line, fitted to the text column (web images stay as their alt text). Relative image paths are read from the document's folder.

While you write:

- Return in a list starts the next item: the next number, or an unticked box after a task. Return on an empty item ends the list, stepping a nested item out a level first. Quotes carry on the same way.
- Tab and Shift+Tab move list items in and out a level. In a table they move to the next or previous cell, line the columns up as they go, and Tab after the last cell adds a row.
- Pasting a web address over selected words makes them a link.
- Pasting a picture (a screenshot, say) saves it in an `images` folder beside the document and puts it in. Dropping or pasting picture files does the same, copying them into `images` unless they're already in the document's folder. An untitled document links dropped files where they are, and asks to be saved before taking a pasted picture.

Each of these is one edit, so one undo takes it back.

Find highlights every match, ignoring case unless **Aa** is on; **W** keeps to whole words. Return in the find field goes to the next match, and Replace all is one edit, so one undo brings everything back.

The file's name in the header opens recent files, Open and New. **View** holds the outline, focus mode, spell checking, text size and line width:

- The outline lists the headings in a sidebar, marks the section you're in and jumps to a heading when clicked, in the editor and the preview.
- Focus mode fades everything but the paragraph you're writing.
- Spell checking underlines misspelled words using the system's Hunspell dictionaries, and skips code, link addresses and web addresses. Right-click a word for suggestions.
- Text size zooms the document only; the header and bars keep their size. Line width keeps lines at about the same number of words at any size.

A file with a name saves itself a second after you stop typing, and again before Ding opens another file or closes. An untitled document can't, so closing, opening or starting a new file then asks whether to save first; so does any change Ding couldn't write.

Ding checks the open file every couple of seconds. If another program changed it and nothing here is unsaved, Ding quietly takes the new version, as one undoable edit. If both changed, nothing is overwritten: Ding asks which version stays, and taking the one on disk can still be undone.

An untitled document's text is kept as a draft while you type. If Ding stops without asking (a crash, a power cut), the next launch brings it back. Saving it or choosing Don't save removes the draft.

Drop a Markdown file on the window to open it (a picture goes into the document instead). Ding reopens the last file, mode, window size and view settings when started without a file. They are kept in `~/.config/md.ding.Ding/`, `prefs.json` beside `draft.md`.

## Check the UI headlessly

Debug builds include Rune's headless tooling, which renders to PNG without a display:

```sh
cargo run -- --snap out.png --scene sample --theme dark
cargo run -- --list-scenes
```

Scenes are defined in `src/main.rs`: `sample` in the default Live mode, `write`, `split`, `read`, `unsaved`, `conflict`, `outline`, `focus`, `focus-write`, `zoom`, `view-menu`, `file-menu` and `find-options`.

## Layout

- `src/main.rs`: startup, command-line file argument, test scenes
- `src/app.rs`: state, files, shortcuts, autosave, unsaved-changes guard
- `src/session.rs`: what Ding remembers between launches: settings, recent files, the draft
- `src/keys.rs`: shortcuts that menus also show, each defined once
- `src/find.rs`: find and replace, and its bar
- `src/outline.rs`: the outline sidebar
- `src/pictures.rs`: loading the images Live mode shows
- `src/doc.rs`: the document model (path, text, dirty state, derived marks and word count)
- `src/marks.rs`: finds Markdown syntax and what it means, for both Write and Live
- `src/live.rs`: Live mode, which hides the syntax and styles the words
- `src/format.rs`: formatting commands, each one undoable edit
- `src/typing.rs`: help while typing: lists, Tab in tables, pasted links and pictures
- `src/toolbar.rs`: Live mode's toolbar and the formatting shortcuts
- `src/theme.rs`: the palette and type, the single source for every colour and size
- `src/view.rs`: the UI
- `src/flows.rs`: tests that run the whole app in-process, without a window
- `assets/icon.svg`: the app icon
- `scripts/install.sh`: per-user install from the bundler's output

## Updating Rune

Rune is pre-release. Both Rune lines in `Cargo.toml` pin the same `rev`; bump them together, and match `rust-toolchain.toml` to the `rust-toolchain.toml` of Rune at that revision.
