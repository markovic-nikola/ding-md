#!/bin/sh
# Install Ding for the current user, without root: binary, desktop entry and icon under
# ~/.local (or $PREFIX). The files come from `rune bundle`'s Linux folder layout, so the
# desktop entry is generated from Cargo.toml's [package.metadata.rune.bundle] and never
# hand-written here.
#
#   scripts/install.sh              build and install
#   scripts/install.sh --uninstall  remove what it installed
set -eu

PREFIX="${PREFIX:-$HOME/.local}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_ID="$(sed -n '/^\[package.metadata.rune.bundle\]/,/^\[/s/^id *= *"\(.*\)"/\1/p' "$ROOT/Cargo.toml")"
BIN="ding"

installed() {
    printf '%s\n' \
        "$PREFIX/bin/$BIN" \
        "$PREFIX/share/applications/$APP_ID.desktop" \
        "$PREFIX/share/icons/hicolor/scalable/apps/$APP_ID.svg"
}

refresh() {
    command -v update-desktop-database >/dev/null && update-desktop-database -q "$PREFIX/share/applications" || true
    command -v gtk-update-icon-cache >/dev/null && gtk-update-icon-cache -q -t "$PREFIX/share/icons/hicolor" || true
}

if [ "${1:-}" = "--uninstall" ]; then
    installed | while read -r f; do rm -fv "$f"; done
    refresh
    exit 0
fi

command -v rune >/dev/null || {
    echo "Rune's CLI is missing. Install it at the Rune revision Cargo.toml pins:" >&2
    echo "  cargo install --locked --git https://github.com/anomalyco/rune --rev <rev> rune-cli" >&2
    exit 1
}

cd "$ROOT"
rune bundle --format linux-dir
STAGE="$ROOT/target/bundle/$BIN-linux-$(uname -m)/usr"

mkdir -p "$PREFIX/bin" "$PREFIX/share/applications" "$PREFIX/share/icons/hicolor/scalable/apps"
install -m 755 "$STAGE/bin/$BIN" "$PREFIX/bin/$BIN"
install -m 644 "$STAGE/share/icons/hicolor/scalable/apps/$APP_ID.svg" "$PREFIX/share/icons/hicolor/scalable/apps/"
# Point Exec at the installed binary, so launching works even if $PREFIX/bin isn't on PATH.
sed "s|^Exec=$BIN|Exec=$PREFIX/bin/$BIN|" "$STAGE/share/applications/$APP_ID.desktop" \
    > "$PREFIX/share/applications/$APP_ID.desktop"
refresh

echo "Installed Ding:"
installed
