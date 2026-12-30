# Ding in Odin

An experiment: Ding written again in [Odin](https://odin-lang.org) on raylib, to compare with the Rust version in the folder above. There is no UI toolkit underneath, so the text layout, editor, preview and controls are all here.

## Build

Needs Odin (made with `dev-2026-12a`), a C compiler, `curl`, `unzip`, and the headers GLFW is built with. On Debian and Ubuntu:

```sh
sudo apt install libxrandr-dev libxinerama-dev libxcursor-dev libxi-dev libxext-dev libwayland-dev libxkbcommon-dev
```

The first build downloads GLFW's source, which opens the window on X11 and Wayland: the GLFW inside raylib knows only X11.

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

To install it for yourself, beside the Rust version, as `ding-odin`, or to make a `.deb` and a `.tar.gz` in `build/packages/`:

```sh
./package.sh install      # and `uninstall`
./package.sh bundle
```

At run time it uses the desktop's own tools and libraries where they are there: `zenity` for file dialogs, `fc-match` for fonts, HarfBuzz and FriBidi for Arabic, Hebrew, Indic scripts and joined emoji, Hunspell for spelling, GDK-PixBuf for picture formats raylib doesn't read, D-Bus for screen readers and for composing Chinese, Japanese and Korean through ibus or fcitx, and `xdg-open` and `xdg-mime`.

## What it does

What the Rust version does, with the same keys: see [the main README](../README.md#use). Four things differ on purpose:

- Text in the preview can be selected and copied, and local pictures show there.
- Code in an exported PDF has its colours.
- In Live mode each paragraph takes its own direction, right to left or left to right, and not that of the document's first letter.
- A PDF's pages end between lines, so nothing is cut through or misplaced there; a heading stays with its text, and short code stays whole.

Everything is drawn at the scale the desktop asks for: on Wayland the window's own, on X11 `Xft.dpi`, checked again whenever you come back to the window; `--scale 1.5` overrides it.

Settings are kept in `~/.config/md.ding.Ding.odin/`, apart from the Rust version's.

## Shared with the Rust version

The sample document, IBM Plex Mono and the version number are read from the folder above when building. `theme.odin` repeats the colours of `src/theme.rs`, the page style in `export.odin` that of `src/export.rs`, and `marks.odin`, `format.odin` and `typing.odin` are ports of the Rust files they name: a change to one needs making in the other. Inter is in `assets/fonts/`, with its licence.
