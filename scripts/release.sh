#!/bin/sh
# Make a release of Ding from the committed tree: check it, bundle it, and tag it.
#
#   scripts/release.sh           checks, bundles into dist/<version>/, tags v<version>
#   scripts/release.sh --no-tag  the same without the tag, to try a release out
#
# The version comes from Cargo.toml and the notes from its section in CHANGELOG.md; to cut a
# new release, raise the version there and move the Unreleased notes under a heading for it.
# The tag stays local: pushing it makes GitHub Actions build and publish the release.
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
TAG_IT=yes
[ "${1:-}" = "--no-tag" ] && TAG_IT=no

VERSION="$(sed -n 's/^version *= *"\(.*\)"/\1/p' Cargo.toml | head -n 1)"
TAG="v$VERSION"
OUT="$ROOT/dist/$VERSION"
ARCH="$(uname -m)"

fail() { echo "release: $*" >&2; exit 1; }

[ -z "$(git status --porcelain)" ] || fail "the tree has uncommitted changes; commit them first"
# Building for a pushed tag (release.yml): it must name this version.
if [ "${GITHUB_REF_TYPE:-}" = tag ] && [ "${GITHUB_REF_NAME:-}" != "$TAG" ]; then
    fail "the tag is $GITHUB_REF_NAME but Cargo.toml's version is $VERSION"
fi
if [ "$TAG_IT" = yes ] && git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
    fail "$TAG is already tagged; raise the version in Cargo.toml"
fi
# This version's notes: the lines under "## <version> (…)" up to the next heading.
NOTES="$(awk -v v="$VERSION" '
    /^## / { inside = (index($0, "## " v " ") == 1) ; next }
    inside { print }
' CHANGELOG.md)"
[ -n "$(printf '%s' "$NOTES" | tr -d '[:space:]')" ] || fail "CHANGELOG.md has no notes under a \"## $VERSION (date)\" heading"

command -v rune >/dev/null || fail "Rune's CLI is missing; scripts/install.sh says how to get it"

echo "Checking $TAG…"
cargo test --quiet
cargo clippy --quiet --all-targets -- -D warnings

echo "Bundling…"
rm -rf "$OUT"
mkdir -p "$OUT"
# Ding's licence and the libraries' notices go inside the packages (usr/share/ding-md/) and
# beside them.
scripts/notices.py > "$OUT/THIRD_PARTY_LICENSES.md"
rune bundle --target-dir "${CARGO_TARGET_DIR:-$ROOT/target}" --out-dir "$OUT/bundle" \
    --resource "LICENSE:LICENSE" --resource "$OUT/THIRD_PARTY_LICENSES.md:THIRD_PARTY_LICENSES.md"
mv "$OUT/bundle/ding-linux-$ARCH.tar.gz" "$OUT/ding-$VERSION-linux-$ARCH.tar.gz"
# Rune's bundler writes the .deb's files without their folders, and dpkg won't make a folder the
# package doesn't list: installing fails at usr/share/ding-md/. Unpacked and built again with
# dpkg-deb, the package lists every folder, owned by root.
dpkg-deb --raw-extract "$OUT"/bundle/*.deb "$OUT/deb"
find "$OUT/deb" -type d -exec chmod 0755 {} +
dpkg-deb --build --root-owner-group "$OUT/deb" "$OUT/" >/dev/null
dpkg-deb --contents "$OUT"/*.deb | grep ' \./usr/share/ding-md/$' >/dev/null || fail "the .deb lists no usr/share/ding-md/ folder"
rm -rf "$OUT/bundle" "$OUT/deb"
printf '%s\n' "$NOTES" | sed '/./,$!d' > "$OUT/NOTES.md"
(cd "$OUT" && sha256sum ./*.tar.gz ./*.deb | sed 's| \./| |' > SHA256SUMS)

if [ "$TAG_IT" = yes ]; then
    printf 'Ding %s\n\n%s\n' "$VERSION" "$NOTES" | git tag -a "$TAG" -F -
    echo "Tagged $TAG (not pushed)."
fi
echo "Release files in $OUT:"
ls -1 "$OUT"
