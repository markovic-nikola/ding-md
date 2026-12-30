#!/usr/bin/env sh
# Builds Ding. Needs Odin on the PATH (or in $ODIN), a C compiler, wayland-scanner and the headers
# named below. The first build downloads GLFW: the one inside raylib knows only X11.
#
#   scripts/build.sh          a release, at build/ding
#   scripts/build.sh debug    build/ding-debug
#   scripts/build.sh test     builds and runs the tests
set -eu
cd "$(dirname "$0")/.."

odin=${ODIN:-odin}
cc=${CC:-cc}
mkdir -p build

# Odin ships the font rasteriser's source but, on Linux, not its library.
if [ ! -f build/stb_truetype.a ]; then
	"$cc" -c -O2 -fPIC "$("$odin" root)/vendor/stb/src/stb_truetype.c" -o build/stb_truetype.o
	ar rcs build/stb_truetype.a build/stb_truetype.o
	rm build/stb_truetype.o
fi

# The window library, for X11 and Wayland, in place of the one inside raylib.
GLFW=3.4
GLFW_SHA256=b5ec004b2712fd08e8861dc271428f048775200a2df719ccf575143ba749a3e9
if [ ! -f build/glfw.o ] || [ src/wayland.c -nt build/glfw.o ]; then
	glfw=build/glfw-$GLFW
	if [ ! -d "$glfw" ]; then
		curl -fsSL -o build/glfw.zip "https://github.com/glfw/glfw/releases/download/$GLFW/glfw-$GLFW.zip"
		echo "$GLFW_SHA256  build/glfw.zip" | sha256sum -c --quiet
		unzip -q build/glfw.zip -d build
		rm build/glfw.zip
	fi
	for header in X11/extensions/Xrandr.h X11/extensions/Xinerama.h X11/Xcursor/Xcursor.h X11/extensions/XInput2.h X11/extensions/shape.h wayland-client.h xkbcommon/xkbcommon.h; do
		echo "#include <X11/Xlib.h>
#include <$header>" | "$cc" ${CPPFLAGS:-} -E -x c - >/dev/null 2>&1 || {
			echo "build.sh: $header is missing. On Debian and Ubuntu: sudo apt install libxrandr-dev libxinerama-dev libxcursor-dev libxi-dev libxext-dev libwayland-dev libxkbcommon-dev" >&2
			exit 1
		}
	done
	objects=build/glfw-objects
	mkdir -p "$objects"
	for protocol in "$glfw"/deps/wayland/*.xml src/*.xml; do
		name=$(basename "$protocol" .xml)
		wayland-scanner client-header "$protocol" "$objects/$name-client-protocol.h"
		wayland-scanner private-code "$protocol" "$objects/$name-client-protocol-code.h"
	done
	for source in context init input monitor platform vulkan window egl_context osmesa_context glx_context \
		null_init null_joystick null_monitor null_window posix_module posix_poll posix_thread posix_time \
		linux_joystick x11_init x11_monitor x11_window xkb_unicode wl_monitor ../../../src/wayland; do
		"$cc" ${CPPFLAGS:-} -c -O2 -fPIC -D_DEFAULT_SOURCE -D_GLFW_X11 -D_GLFW_WAYLAND -DHAVE_MEMFD_CREATE \
			-I "$glfw/src" -I "$glfw/include" -I "$objects" "$glfw/src/$source.c" -o "$objects/$(basename "$source").o"
	done
	ld -r -o build/glfw.o "$objects"/*.o
fi

# Odin links with clang; the system's C compiler does as well.
if ! command -v clang >/dev/null; then
	ODIN_CLANG_PATH=$(command -v "$cc")
	export ODIN_CLANG_PATH
fi

case ${1:-release} in
release) "$odin" build src -out:build/ding -o:speed -vet -strict-style -extra-linker-flags:-s ;;
debug) "$odin" build src -out:build/ding-debug -debug -vet -strict-style ;;
# One thread: the font caches belong to the window's thread.
test) "$odin" test src -out:build/ding-test -define:ODIN_TEST_THREADS=1 -vet -strict-style ;;
*) echo "usage: build.sh [release|debug|test]" >&2; exit 2 ;;
esac
