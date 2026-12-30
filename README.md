# Ding

[![CI](https://github.com/markovic-nikola/ding-md/actions/workflows/ci.yml/badge.svg)](https://github.com/markovic-nikola/ding-md/actions/workflows/ci.yml)

A modern, minimal Markdown viewer and editor for Linux, built in Rust on [Rune](https://github.com/anomalyco/rune).

![Ding in Live mode: the Markdown source shown as the finished page](assets/screenshots/live-light.png)

Write, Live, Split and Read modes; an outline, focus mode and spell checking; autosave that never overwrites changes made elsewhere; export to HTML and PDF.

| Dark | Split |
| --- | --- |
| ![Live mode in the dark theme](assets/screenshots/live-dark.png) | ![Split mode: source beside the preview](assets/screenshots/split.png) |

## Download

**On Ubuntu, Linux Mint and Debian**, add Ding's apt repository once, and `apt upgrade` and the Software Updater bring each new version along with the rest of the system:

```sh
sudo install -d -m 0755 /etc/apt/keyrings
sudo wget -qO /etc/apt/keyrings/ding-md.asc https://markovic-nikola.github.io/ding-md/KEY.gpg
echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/ding-md.asc] https://markovic-nikola.github.io/ding-md stable main" | sudo tee /etc/apt/sources.list.d/ding-md.list
sudo apt update && sudo apt install ding-md
```

To remove it again: `sudo apt remove ding-md`, then delete those two files.

Each [release](https://github.com/markovic-nikola/ding-md/releases) also has the `.deb` itself, and a `.tar.gz` for other distributions, with `SHA256SUMS` to check them against. A `.deb` installed by hand gets no updates; adding the repository afterwards upgrades it in place.

```sh
sudo apt install ./ding-md_*_amd64.deb
```

The `.tar.gz` holds `usr/bin/ding` and its desktop entry and icon, laid out to copy under `/usr` or `~/.local`.

## Run

```sh
cargo run -- path/to/file.md
```

Without a file it opens an empty, untitled document. The first build fetches Rune and the pinned toolchain (see `rust-toolchain.toml`), so it takes a few minutes.

## Install from source

Packaging uses Rune's CLI. Install it once, at the Rune revision `Cargo.toml` pins:

```sh
cargo install --locked --git https://github.com/anomalyco/rune --rev <rev> rune-cli
```

**For your user, no root:** builds a release and puts the binary, desktop entry and icon under `~/.local`, so Ding shows up in your app launcher and in "Open With" for `.md` files.

```sh
scripts/install.sh
scripts/install.sh --uninstall
```

**As packages:** the release script without its tag (see Release) writes the `.deb` and `.tar.gz` to `dist/<version>/`.

```sh
scripts/release.sh --no-tag
sudo apt install ./dist/*/ding-md_*_amd64.deb
```

Once installed, file managers list Ding under "Open With" for Markdown files. To have Ding open them on a double-click, choose **Open Markdown files with Ding** in the File menu; it shows only while another app is the default.

Name, app ID, icon, categories and file types live in one place: `[package.metadata.rune.bundle]` in `Cargo.toml`. The bundler generates the desktop entry from it, and `build.rs` passes the name, ID and MIME types to the app.

asdadasd

## Release

The version lives in `Cargo.toml`, and each version has a section in [CHANGELOG.md](CHANGELOG.md); `ding --version` and the foot of the File menu show it. To release, raise the version, move the Unreleased notes under a heading for it, commit, then:

```sh
scripts/release.sh
scripts/release.sh --no-tag
```

It refuses an uncommitted tree or a version without notes, runs the tests and clippy, and writes `dist/<version>/`: the `.tar.gz`, the `.deb`, `SHA256SUMS`, `NOTES.md` and `THIRD_PARTY_LICENSES.md`. That last one, from `scripts/notices.py`, holds the notices of every library built in, as their licences ask; it also goes inside both packages with Ding's LICENSE, under `usr/share/ding-md/`. Then it tags `v<version>` locally (`--no-tag` skips that, to try a release out). Pushing the tag publishes the release: GitHub Actions builds it again with the same script and creates the GitHub release with those files and the notes.

```sh
git push origin main v<version>
```

The same workflow adds the `.deb` to the apt repository, served by GitHub Pages from the `gh-pages` branch; `scripts/build-apt-repo.sh` builds it, keeping the five newest packages. It is signed with a key kept in the repository secret `APT_GPG_PRIVATE_KEY`; without that secret the release still publishes, with a warning that the apt repository did not. To make the key, once, with no passphrase (CI signs unattended):

```sh
gpg --batch --passphrase '' --quick-gen-key "Ding apt repository <markovic-nikola@users.noreply.github.com>" rsa4096 sign never
gpg --armor --export-secret-keys "Ding apt repository" | gh secret set APT_GPG_PRIVATE_KEY --repo markovic-nikola/ding-md
```

Keep a backup of that key: users trust it, and a new one means everyone adds the repository again. After the first release that publishes `gh-pages`, turn on GitHub Pages for it (Settings, Pages, deploy from the `gh-pages` branch, root).

On every push to `main` and every pull request, CI runs the same script with `--no-tag`, so the tests, clippy and packaging all have to pass, and keeps the packages for two weeks as a download from the run. Both workflows share their setup, in `.github/actions/setup/`.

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
- Tab and Shift+Tab move list items in and out a level, and numbered items count again at both levels. In a table they move to the next or previous cell, line the columns up as they go, and Tab after the last cell adds a row.
- Pasting a web address over selected words makes them a link.
- Pasting a picture (a screenshot, say) saves it in an `images` folder beside the document and puts it in. Dropping or pasting picture files does the same, copying them into `images` unless they're already in the document's folder. An untitled document links dropped files where they are, and asks to be saved before taking a pasted picture.

Each of these is one edit, so one undo takes it back.

Find highlights every match, ignoring case unless **Aa** is on; **W** keeps to whole words. Return in the find field goes to the next match, and Replace all is one edit, so one undo brings everything back.

The file's name in the header opens recent files, Open and New. **View** holds the outline, focus mode, spell checking, text size and line width:

- The outline lists the headings in a sidebar, marks the section you're in and jumps to a heading when clicked, in the editor and the preview. From the keyboard, Tab to a heading, move with the arrow keys, Home and End, and press Enter or Space to jump.
- Focus mode fades everything but the paragraph you're writing.
- Spell checking underlines misspelled words using the system's Hunspell dictionaries, and skips code, link addresses and web addresses. Right-click a word for suggestions, or to add it to your dictionary; Ding keeps added words between launches.
- Text size zooms the document only; the header and bars keep their size. Line width keeps lines at about the same number of words at any size.

A file with a name saves itself a second after you stop typing, and again before Ding opens another file or closes. An untitled document can't, so closing, opening or starting a new file then asks whether to save first; so does any change Ding couldn't write.

Ding checks the open file every couple of seconds. If another program changed it and nothing here is unsaved, Ding quietly takes the new version, as one undoable edit. If both changed, nothing is overwritten: Ding asks which version stays, and taking the one on disk can still be undone.

An untitled document's text is kept as a draft while you type. If Ding stops without asking (a crash, a power cut), the next launch brings it back. Saving it or choosing Don't save removes the draft.

**Export:** the File menu exports the document as a web page or a PDF, in Read mode's type and Ding's colours. The web page carries its local pictures inside it and follows the reader's light or dark setting; the PDF is A4 with numbered pages, with code in IBM Plex Mono as in the editor. Exports run in the background, and a notice offers to open the result. From a terminal, the extension picks the format:

```sh
ding notes.md --export notes.pdf
ding notes.md --export notes.html
```

**Long documents:** in Split mode, a document over about 20 KB previews at the first pause in typing rather than on every key, so typing stays quick. To measure typing speed in each mode, run `cargo test --release big_document_timing -- --ignored --nocapture`.

Drop a Markdown file on the window to open it (a picture goes into the document instead). Ding reopens the last file, mode, window size and view settings when started without a file. They are kept in `~/.config/md.ding.Ding/`, `prefs.json` beside `draft.md`.

## Check the UI headlessly

Debug builds include Rune's headless tooling, which renders to PNG without a display:

```sh
cargo run -- --snap out.png --scene sample --theme dark
cargo run -- --list-scenes
```

Scenes are defined in `src/main.rs`: `sample` in the default Live mode, `write`, `split`, `read`, `unsaved`, `conflict`, `outline`, `focus`, `focus-write`, `zoom`, `view-menu`, `file-menu` and `find-options`.

The README's screenshots come from these scenes at twice the size:

```sh
cargo run -- --snap assets/screenshots/live-light.png --scene sample --theme light --settle --scale 2
cargo run -- --snap assets/screenshots/live-dark.png --scene sample --theme dark --settle --scale 2
cargo run -- --snap assets/screenshots/split.png --scene split --theme light --settle --scale 2
```

## Layout

- `src/main.rs`: startup, command line (file, `--export`, `--version`), test scenes
- `src/app.rs`: state, files, shortcuts, autosave, unsaved-changes guard
- `src/session.rs`: what Ding remembers between launches: settings, recent files, the draft
- `src/keys.rs`: shortcuts that menus also show, each defined once
- `src/export.rs`: export to HTML and PDF, both from one HTML rendering
- `src/preview.rs`: what the preview shows, holding still while you type in a long document
- `src/desktop.rs`: whether Ding opens Markdown files by default, and making it so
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
- `assets/screenshots/`: the README's pictures, from the `sample` and `split` scenes
- `scripts/install.sh`: per-user install from the bundler's output
- `scripts/release.sh`: checks, bundles and tags a release
- `scripts/build-apt-repo.sh`: the signed apt repository a release publishes
- `scripts/notices.py`: the licence notices of the libraries built into Ding
- `.github/`: CI on every push, and the release and apt repository built and published from a pushed tag
- `CHANGELOG.md`: what changed in each release
- `odin/`: an experimental version of Ding in Odin, with its own README

## Updating Rune

Rune is pre-release. Both Rune lines in `Cargo.toml` pin the same `rev`; bump them together, and match `rust-toolchain.toml` to the `rust-toolchain.toml` of Rune at that revision.

## Licence

Ding is released under the [MIT licence](LICENSE). It is built on [Rune](https://github.com/anomalyco/rune), whose bundled fonts, Inter and IBM Plex Mono, are under the SIL Open Font License. Ding carries its own copy of IBM Plex Mono in `assets/fonts/`, with its licence, for code in exported PDFs. Each release's `THIRD_PARTY_LICENSES.md` lists every library and font built in.
