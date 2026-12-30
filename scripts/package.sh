#!/bin/sh
# Installs or packages Ding: the binary, its desktop entry and icon, and the licences.
#
#   scripts/package.sh install      build and install for this user, under ~/.local (or $PREFIX)
#   scripts/package.sh uninstall    remove what that installed
#   scripts/package.sh bundle       write a .tar.gz, a .deb, their checksums and the libraries'
#                                   notices to dist/<version>/, in place of what is there
#   scripts/package.sh version      print the version
#
# The name, version, app ID, file types and the rest come from src/about.odin.
set -eu
umask 022
cd "$(dirname "$0")/.."

BIN=ding
PACKAGE=ding-md
PREFIX="${PREFIX:-$HOME/.local}"

about() { sed -n "s/^$1 :: \"\(.*\)\"\$/\1/p" src/about.odin; }
APP_ID="$(about APP_ID)"
VERSION="$(about VERSION)"
MIME_TYPES="$(sed -n 's/^MIME_TYPES :: \[\]string{\(.*\)}/\1/p' src/about.odin | tr -d '" ' | tr ',' ';');"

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
	cat build/glfw-*/LICENSE.md | notice "GLFW"
	for file in build/glfw-*/deps/wayland/*.xml src/*.xml; do
		# Some have no notice of their own.
		text="$(sed -n '/<copyright>/,/<\/copyright>/p' "$file" | sed '/copyright>/d; s/^ *//')"
		[ -z "$text" ] || printf '%s\n' "$text" | notice "Wayland protocol: $(basename "$file" .xml)"
	done
	# stb_truetype carries its licence at the end of its source.
	sed -n '/^This software is available under 2 licenses/,/^-*$/p; /^ALTERNATIVE A/,/^\*\//p' "$odin_root/vendor/stb/src/stb_truetype.h" | sed '/^\*\//d' | notice "stb_truetype"
	for file in assets/fonts/*-LICENSE.txt; do
		notice "Font: $(basename "$file" -LICENSE.txt)" < "$file"
	done
}

# Builds, and puts every file under $1. The desktop entry starts $2.
stage() {
	scripts/build.sh
	mkdir -p "$1/bin" "$1/share/applications" "$1/share/icons/hicolor/scalable/apps" "$1/share/$PACKAGE"
	install -m 755 build/ding "$1/bin/$BIN"
	install -m 644 assets/icon.svg "$1/$icon"
	install -m 644 LICENSE "$1/$licence"
	write_notices > "$1/$notices"
	cat > "$1/$desktop" <<EOF
[Desktop Entry]
Type=Application
Name=$(about APP_NAME)
Comment=$(about DESCRIPTION)
Exec=$2 %U
Icon=$APP_ID
Terminal=false
StartupWMClass=$APP_ID
Categories=$(about CATEGORIES)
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
	echo "Installed $(about APP_NAME) as $PREFIX/bin/$BIN"
	;;
uninstall)
	for file in "bin/$BIN" "$desktop" "$icon" "$notices" "$licence"; do rm -fv "$PREFIX/$file"; done
	rmdir "$PREFIX/share/$PACKAGE" 2>/dev/null || true
	refresh
	;;
bundle)
	out="dist/$VERSION"
	rm -rf "$out"
	name="$BIN-$VERSION-linux-$(uname -m)"
	stage "$out/$name/usr" "$BIN"
	cp "$out/$name/usr/$notices" "$out/"
	tar -C "$out" --owner=0 --group=0 -czf "$out/$name.tar.gz" "$name"
	mkdir -p "$out/$name/DEBIAN"
	cat > "$out/$name/DEBIAN/control" <<EOF
Package: $PACKAGE
Version: $VERSION
Architecture: $(dpkg --print-architecture)
Maintainer: $(about MAINTAINER)
Installed-Size: $(du -sk "$out/$name/usr" | cut -f1)
Depends: libc6, libharfbuzz0b, libfribidi0, libx11-6, libgl1, libxrandr2, libxinerama1, libxcursor1, libxi6, fontconfig, zenity
Recommends: libwayland-client0, libwayland-cursor0, libwayland-egl1, libxkbcommon0, libegl1, libdbus-1-3, libhunspell-1.7-0, hunspell-en-us, libgdk-pixbuf-2.0-0, xdg-utils
Section: editors
Priority: optional
Homepage: $(about HOMEPAGE)
Description: $(about DESCRIPTION)
EOF
	find "$out/$name" -type d -exec chmod 0755 {} +
	dpkg-deb --build --root-owner-group "$out/$name" "$out/" >/dev/null
	rm -rf "${out:?}/$name"
	(cd "$out" && sha256sum ./*.tar.gz ./*.deb | sed 's| \./| |' > SHA256SUMS)
	;;
version) echo "$VERSION" ;;
*)
	echo "usage: package.sh install|uninstall|bundle|version" >&2
	exit 2
	;;
esac
