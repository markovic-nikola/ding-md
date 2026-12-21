# Ding

A modern, minimal Markdown viewer and editor for Linux, built in Rust on [Rune](https://github.com/anomalyco/rune).

## Run

```sh
cargo run -- path/to/file.md
```

Without a file it opens an empty, untitled document. The first build fetches Rune and the pinned toolchain (see `rust-toolchain.toml`), so it takes a few minutes.

## Use

| Action               | Keys            |
| -------------------- | --------------- |
| New                  | Ctrl+N          |
| Open                 | Ctrl+O          |
| Save                 | Ctrl+S          |
| Save as              | Ctrl+Shift+S    |
| Write / Split / Read | Ctrl+1 / 2 / 3  |
| Close                | Ctrl+W, Ctrl+Q  |

Closing, opening or starting a new file with unsaved changes asks whether to save first.

## Check the UI headlessly

Debug builds include Rune's headless tooling, which renders to PNG without a display:

```sh
cargo run -- --snap out.png --scene sample --theme dark
cargo run -- --list-scenes
```

Scenes (`sample`, `write`, `read`, `unsaved`) are defined in `src/main.rs`.

## Layout

- `src/main.rs`: startup, command-line file argument, test scenes
- `src/app.rs`: state, files, shortcuts, unsaved-changes guard
- `src/doc.rs`: the document model (path, text, dirty state, derived marks and word count)
- `src/marks.rs`: finds Markdown syntax so the editor can draw it in graphite
- `src/theme.rs`: the palette and type, the single source for every colour and size
- `src/view.rs`: the UI

## Updating Rune

Rune is pre-release. Both Rune lines in `Cargo.toml` pin the same `rev`; bump them together, and match `rust-toolchain.toml` to the `rust-toolchain.toml` of Rune at that revision.
