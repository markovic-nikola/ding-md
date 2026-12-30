#!/bin/sh
# Installs or packages Ding's Odin version. It sits beside the Rust one: its command is
# `ding-odin`, and its settings and desktop entry are its own.
#
#   ./package.sh install      build and install for this user, under ~/.local (or $PREFIX)
#   ./package.sh uninstall    remove what that installed
#   ./package.sh bundle       build a .deb and a .tar.gz into build/packages/
#
# The version, description, categories and maintainer come from the Rust version's Cargo.toml, the
# app's ID and file types from dialog.odin.
set -eu
umask 022
cd "$(dirname "$0")"

BIN=ding-odin
PACKAGE=ding-md-odin
PREFIX="${PREFIX:-$HOME/.local}"

cargo_value() { sed -n "s/^$1 *= *\"\(.*\)\"/\1/p" ../Cargo.toml | head -n 1; }
APP_ID="$(sed -n 's/^APP_ID :: "\(.*\)"/\1/p' dialog.odin)"
MIME_TYPES="$(sed -n 's/^MIME_TYPES :: \[\]string{\(.*\)}/\1/p' dialog.odin | tr -d '" ' | tr ',' ';');"
VERSION="$(cargo_value version)"

# What goes where, below /usr or $PREFIX.
desktop="share/applications/$APP_ID.desktop"
icon="share/icons/hicolor/scalable/apps/$APP_ID.svg"
notices="share/$PACKAGE/THIRD_PARTY_LICENSES.md"
licence="share/$PACKAGE/LICENSE"

# Every library and font inside the binary, with the notice its licence asks for.
write_notices() {
	odin_root="$("${ODIN:-odin}" root)"
	echo "# Third-party licences"
	notice() {
		printf '\n## %s\n\n````text\n' "$1"
		cat
		printf '````\n'
	}
	notice "Odin (core and vendor libraries)" < "$odin_root/LICENSE"
	notice "raylib" < "$odin_root/vendor/raylib/LICENSE"
	notice "GLFW" < build/glfw-*/LICENSE.md
	for file in build/glfw-*/deps/wayland/*.xml ./*.xml; do
		sed -n '/<copyright>/,/<\/copyright>/p' "$file" | sed '/copyright>/d; s/^ *//' | notice "Wayland protocol: $(basename "$file" .xml)"
	done
	# stb_truetype carries its licence at the end of its source.
	sed -n '/^This software is available under 2 licenses/,/^-*$/p; /^ALTERNATIVE A/,/^\*\//p' "$odin_root/vendor/stb/src/stb_truetype.h" | sed '/^\*\//d' | notice "stb_truetype"
	for file in assets/fonts/*-LICENSE.txt ../assets/fonts/*-LICENSE.txt; do
		notice "Font: $(basename "$file" -LICENSE.txt)" < "$file"
	done
}

# Builds, and puts every file under $1. The desktop entry starts $2.
stage() {
	./build.sh
	mkdir -p "$1/bin" "$1/share/applications" "$1/share/icons/hicolor/scalable/apps" "$1/share/$PACKAGE"
	install -m 755 build/ding "$1/bin/$BIN"
	install -m 644 ../assets/icon.svg "$1/$icon"
	install -m 644 ../LICENSE "$1/$licence"
	write_notices > "$1/$notices"
	cat > "$1/$desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Ding (Odin)
Comment=A modern, minimal Markdown viewer and editor
Exec=$2 %U
Icon=$APP_ID
Terminal=false
StartupWMClass=$APP_ID
Categories=$(cargo_value category)
MimeType=$MIME_TYPES
EOF
}

refresh() {
	if command -v update-desktop-database >/dev/null; then update-desktop-database -q "$PREFIX/share/applications" || true; fi
	if command -v gtk-update-icon-cache >/dev/null; then gtk-update-icon-cache -q -t "$PREFIX/share/icons/hicolor" || true; fi
}

case ${1:-} in
install)
	# The full path, so launching works even if $PREFIX/bin isn't on the PATH.
	stage "$PREFIX" "$PREFIX/bin/$BIN"
	refresh
	echo "Installed Ding (Odin) as $PREFIX/bin/$BIN"
	;;
uninstall)
	for file in "bin/$BIN" "$desktop" "$icon" "$notices" "$licence"; do rm -fv "$PREFIX/$file"; done
	rmdir "$PREFIX/share/$PACKAGE" 2>/dev/null || true
	refresh
	;;
bundle)
	out=build/packages
	rm -rf "$out"
	name="$BIN-$VERSION-linux-$(uname -m)"
	stage "$out/$name/usr" "$BIN"
	tar -C "$out" --owner=0 --group=0 -czf "$out/$name.tar.gz" "$name"
	mkdir -p "$out/$name/DEBIAN"
	cat > "$out/$name/DEBIAN/control" <<EOF
Package: $PACKAGE
Version: $VERSION
Architecture: $(dpkg --print-architecture)
Maintainer: $(cargo_value copyright)
Installed-Size: $(du -sk "$out/$name/usr" | cut -f1)
Depends: libc6, libharfbuzz0b, libfribidi0, libx11-6, libgl1, libxrandr2, libxinerama1, libxcursor1, libxi6, fontconfig, zenity
Recommends: libwayland-client0, libwayland-cursor0, libwayland-egl1, libxkbcommon0, libegl1, libdbus-1-3, libhunspell-1.7-0, hunspell-en-us, libgdk-pixbuf-2.0-0, xdg-utils
Section: editors
Priority: optional
Homepage: $(cargo_value repository)
Description: Markdown viewer and editor, written in Odin
 An experimental version of Ding on raylib, with its own command, settings and
 desktop entry, so it can be installed beside the main one.
EOF
	find "$out/$name" -type d -exec chmod 0755 {} +
	dpkg-deb --build --root-owner-group "$out/$name" "$out/${PACKAGE}_${VERSION}_$(dpkg --print-architecture).deb" >/dev/null
	rm -rf "${out:?}/$name"
	(cd "$out" && sha256sum ./*.tar.gz ./*.deb | sed 's| \./| |' > SHA256SUMS)
	ls -1 "$out"
	;;
*)
	echo "usage: package.sh install|uninstall|bundle" >&2
	exit 2
	;;
esac
