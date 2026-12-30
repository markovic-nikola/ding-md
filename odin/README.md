# Ding in Odin

An experiment: Ding written again in [Odin](https://odin-lang.org) on raylib, to compare with the Rust version in the folder above. There is no UI toolkit underneath, so the text layout, editor, preview and controls are all here.

## Build

Needs Odin (made with `dev-2026-12a`) and a C compiler. File dialogs use `zenity`.

```sh
./build.sh          # build/ding
./build.sh debug    # build/ding-debug
./build.sh test
build/ding path/to/file.md
```

`$ODIN` names the compiler when it isn't on the `PATH`. To draw a scene to a picture, without showing a window (`--help` lists the scenes):

```sh
build/ding --snap out.png --scene split --theme dark --scale 2
```

## What it does

Write, Live, Split and Read modes; the toolbar and formatting shortcuts; lists that carry on at Return and indent with Tab; find and replace; the outline, focus mode, zoom, line width and themes; autosave that never overwrites another program's changes. Keys are the ones in [the main README](../README.md#use).

Not here yet: HTML and PDF export, spell checking, pictures, Tab in tables, syntax colours in code, drafts of untitled documents after a crash, selecting text in the preview, and packages. Text is set left to right without shaping, so scripts such as Arabic don't display properly.

Everything is drawn at the scale the desktop asks for (`Xft.dpi`), checked again whenever you come back to the window; `--scale 1.5` overrides it.

Settings are kept in `~/.config/md.ding.Ding.odin/`, apart from the Rust version's.

## Shared with the Rust version

The sample document, IBM Plex Mono and the version number are read from the folder above when building. `theme.odin` repeats the colours of `src/theme.rs`, and `marks.odin` and `format.odin` are ports of the Rust files they name: a change to one needs making in the other. Inter is in `assets/fonts/`, with its licence.
