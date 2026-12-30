# Changelog

What changed in each release of Ding. `scripts/release.sh` takes the notes for a release from
here, so every version in src/about.odin needs a section before it ships.

## Unreleased

## 0.3.0 (2026-12-30)

Ding is written anew, in Odin instead of Rust. It looks and works as before, and keeps your settings, recent files, added words and draft.

- The download is about 1.5 MB instead of 21 MB, and 4 MB installed instead of 55 MB.
- Text in the preview can be selected and copied, and local pictures show there.
- Ding opens on the monitor you last used it on. On Wayland the desktop still decides.
- Screen readers read the document, not only the controls around it.
- In Live mode each paragraph takes its own direction, right to left or left to right, and not that of the document's first letter.
- Code in an exported PDF has its colours, and pages end between lines, so nothing is cut through.
- A picture inside a link, such as a badge, reads as a link.
- Ding draws with OpenGL 3.3 and no longer needs Vulkan.

## 0.2.2 (2026-12-22)

- The `.deb` installs: earlier ones listed their files but not their folders, so dpkg stopped at `/usr/share/ding-md/`.

## 0.2.1 (2026-12-22)

- Ubuntu, Linux Mint and Debian can install Ding from its own apt repository, so `apt upgrade` and the Software Updater bring new versions.

## 0.2.0 (2026-12-22)

- Tab and Shift+Tab renumber numbered lists at the level an item leaves and the one it joins.
- Words added to the dictionary from the editor's menu are kept between launches.
- The outline works from the keyboard: arrow keys, Home and End move between headings, and Enter jumps to one.
- Exported PDFs show code in IBM Plex Mono, as the editor does, whatever fonts the system has.
- The binary is about a fifth smaller (55 MB), built with whole-program optimisation.
- Every push is tested and packaged on GitHub Actions, and a pushed tag publishes the release.

## 0.1.0 (2026-12-22)

The first release.

**Writing**
- Four modes: Write (the Markdown source), Live (the source dressed as the page, syntax showing only on the line you're editing), Split (source beside a preview) and Read. Live is the default.
- A formatting toolbar in Live mode: headings, bold, italic, strikethrough, code, links, lists, tasks, quotes and code blocks, each one undo.
- Return carries lists and quotes on and ends them on an empty item. Tab and Shift+Tab move list items in and out a level, and move between table cells, lining the columns up.
- Pasting a web address over words makes them a link. Pasted pictures are saved in an `images` folder beside the document; dropped picture files are copied there.
- Find and replace, with match case and whole words.
- Clickable task boxes, bold table headers and pictures shown in place.

**Reading and focus**
- An outline of the document's headings to jump between.
- Focus mode, which fades everything but the paragraph you're writing.
- Spell checking, zoom and three line widths.

**Files**
- Autosave a second after you stop typing, and crash drafts for untitled documents.
- Changes made to the file elsewhere load by themselves; if you have unsaved edits too, Ding asks which version stays.
- Recent files, drag and drop, and the last file, mode and window size remembered.
- Export to HTML (pictures carried inside the page) and PDF, from the File menu or with `ding notes.md --export notes.pdf`.
- Opens from file managers, and can make itself the app for Markdown files.

**Speed**
- Split mode's preview waits for a pause in typing in long documents, so typing stays quick.
