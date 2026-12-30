#!/bin/sh
# Make a release of Ding from the committed tree: check it, bundle it, and tag it.
#
#   scripts/release.sh           checks, bundles into dist/<version>/, tags v<version>
#   scripts/release.sh --no-tag  the same without the tag, to try a release out
#
# The version comes from src/about.odin and the notes from its section in CHANGELOG.md; to cut a
# new release, raise the version there and move the Unreleased notes under a heading for it.
# The tag stays local: pushing it makes GitHub Actions build and publish the release.
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
TAG_IT=yes
[ "${1:-}" = "--no-tag" ] && TAG_IT=no

VERSION="$(scripts/package.sh version)"
TAG="v$VERSION"
OUT="$ROOT/dist/$VERSION"

fail() { echo "release: $*" >&2; exit 1; }

[ -z "$(git status --porcelain)" ] || fail "the tree has uncommitted changes; commit them first"
# Building for a pushed tag (release.yml): it must name this version.
if [ "${GITHUB_REF_TYPE:-}" = tag ] && [ "${GITHUB_REF_NAME:-}" != "$TAG" ]; then
    fail "the tag is $GITHUB_REF_NAME but src/about.odin's version is $VERSION"
fi
if [ "$TAG_IT" = yes ] && git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
    fail "$TAG is already tagged; raise the version in src/about.odin"
fi
# This version's notes: the lines under "## <version> (…)" up to the next heading.
NOTES="$(awk -v v="$VERSION" '
    /^## / { inside = (index($0, "## " v " ") == 1) ; next }
    inside { print }
' CHANGELOG.md)"
[ -n "$(printf '%s' "$NOTES" | tr -d '[:space:]')" ] || fail "CHANGELOG.md has no notes under a \"## $VERSION (date)\" heading"

echo "Checking $TAG…"
scripts/build.sh test

echo "Bundling…"
scripts/package.sh bundle
printf '%s\n' "$NOTES" | sed '/./,$!d' > "$OUT/NOTES.md"

if [ "$TAG_IT" = yes ]; then
    printf 'Ding %s\n\n%s\n' "$VERSION" "$NOTES" | git tag -a "$TAG" -F -
    echo "Tagged $TAG (not pushed)."
fi
echo "Release files in $OUT:"
ls -1 "$OUT"
