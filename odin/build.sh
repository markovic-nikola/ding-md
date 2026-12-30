#!/usr/bin/env sh
# Builds Ding's Odin version: `./build.sh` for a release at build/ding, `./build.sh debug`, or
# `./build.sh test`. Needs Odin on the PATH (or in $ODIN) and a C compiler.
set -eu
cd "$(dirname "$0")"

odin=${ODIN:-odin}
cc=${CC:-cc}
mkdir -p build

# Odin ships the font rasteriser's source but, on Linux, not its library.
if [ ! -f build/stb_truetype.a ]; then
	"$cc" -c -O2 -fPIC "$("$odin" root)/vendor/stb/src/stb_truetype.c" -o build/stb_truetype.o
	ar rcs build/stb_truetype.a build/stb_truetype.o
	rm build/stb_truetype.o
fi

# Odin links with clang; the system's C compiler does as well.
if ! command -v clang >/dev/null; then
	ODIN_CLANG_PATH=$(command -v "$cc")
	export ODIN_CLANG_PATH
fi

case ${1:-release} in
release) "$odin" build . -out:build/ding -o:speed -vet -strict-style -extra-linker-flags:-s ;;
debug) "$odin" build . -out:build/ding-debug -debug -vet -strict-style ;;
# One thread: the font caches belong to the window's thread.
test) "$odin" test . -out:build/ding-test -define:ODIN_TEST_THREADS=1 -vet -strict-style ;;
*) echo "usage: build.sh [release|debug|test]" >&2; exit 2 ;;
esac
