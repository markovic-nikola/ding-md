#!/usr/bin/env bash
# Build Ding's signed apt repository from .deb files: the one release.yml publishes on the
# gh-pages branch, so `apt upgrade` and the Software Updater offer each new release.
#
#   scripts/build-apt-repo.sh OUTDIR DEB [DEB...]
#
# Writes into OUTDIR (the root GitHub Pages serves):
#   KEY.gpg                                        the public signing key that users add to apt
#   dists/stable/InRelease, Release, Release.gpg   the signed index
#   dists/stable/main/binary-amd64/Packages{,.gz}
#   pool/main/<letter>/<package>/*.deb
#
# Signs with the secret key APT_GPG_KEY names, or else the only one in gpg's keyring (release.yml
# imports it from the APT_GPG_PRIVATE_KEY secret; README's Release section says how to make it).
# APT_SIGN=0 leaves the index unsigned, to look at the layout.
set -euo pipefail

OUT="${1:?usage: build-apt-repo.sh OUTDIR DEB [DEB...]}"
shift
[ $# -gt 0 ] || { echo "build-apt-repo: no .deb files given" >&2; exit 1; }

SUITE=stable
COMPONENT=main
ARCH=amd64

for deb in "$@"; do
    package="$(dpkg-deb -f "$deb" Package)"
    mkdir -p "$OUT/pool/$COMPONENT/${package:0:1}/$package"
    cp -f "$deb" "$OUT/pool/$COMPONENT/${package:0:1}/$package/"
done

cd "$OUT"
mkdir -p "dists/$SUITE/$COMPONENT/binary-$ARCH"
# Packages names each .deb by its path from the repository's root, so this runs from there.
apt-ftparchive --arch "$ARCH" packages pool > "dists/$SUITE/$COMPONENT/binary-$ARCH/Packages"
gzip -9cn "dists/$SUITE/$COMPONENT/binary-$ARCH/Packages" > "dists/$SUITE/$COMPONENT/binary-$ARCH/Packages.gz"
# Written beside dists/ first: inside it, Release would list its own half-written self.
rm -f "dists/$SUITE/Release" "dists/$SUITE/InRelease" "dists/$SUITE/Release.gpg"
apt-ftparchive release \
    -o APT::FTPArchive::Release::Origin=Ding \
    -o APT::FTPArchive::Release::Label=Ding \
    -o APT::FTPArchive::Release::Suite="$SUITE" \
    -o APT::FTPArchive::Release::Codename="$SUITE" \
    -o APT::FTPArchive::Release::Architectures="$ARCH" \
    -o APT::FTPArchive::Release::Components="$COMPONENT" \
    -o APT::FTPArchive::Release::Description="Ding, a Markdown editor" \
    "dists/$SUITE" > Release.new
mv Release.new "dists/$SUITE/Release"

if [ "${APT_SIGN:-1}" = 1 ]; then
    if [ -z "${APT_GPG_KEY:-}" ]; then
        keys="$(gpg --batch --list-secret-keys --with-colons | awk -F: '$1 == "sec" { s = 1 } s && $1 == "fpr" { print $10; s = 0 }')"
        [ -n "$keys" ] || { echo "build-apt-repo: gpg has no secret key to sign with" >&2; exit 1; }
        [ "$(printf '%s\n' "$keys" | wc -l)" = 1 ] || { echo "build-apt-repo: gpg has several secret keys; name one in APT_GPG_KEY" >&2; exit 1; }
        APT_GPG_KEY="$keys"
    fi
    sign() { gpg --batch --yes --pinentry-mode loopback --local-user "$APT_GPG_KEY" "$@"; }
    # Today's apt reads InRelease; Release.gpg is the detached signature older ones look for.
    sign --clearsign -o "dists/$SUITE/InRelease" "dists/$SUITE/Release"
    sign --detach-sign --armor -o "dists/$SUITE/Release.gpg" "dists/$SUITE/Release"
    gpg --batch --armor --export "$APT_GPG_KEY" > KEY.gpg
    echo "Signed with $APT_GPG_KEY."
else
    echo "APT_SIGN=0: the index is unsigned, and apt will refuse it."
fi

echo "apt repository in $OUT:"
find . -type f | sort | sed 's|^\./|  |'
