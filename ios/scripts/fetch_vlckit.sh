#!/bin/sh
# Downloads VideoLAN's official MobileVLCKit binary (LGPL-2.1) into
# ios/Vendor/MobileVLCKit.xcframework. The binary is not committed (it is
# ~hundreds of MB); run this once after cloning, before building:
#
#   sh ios/scripts/fetch_vlckit.sh
#
# Source and SHA-256 come from VideoLAN's own CocoaPods spec
# (MobileVLCKit 3.7.5). The archive is refused if the hash does not match.
set -eu

VERSION="3.7.5"
URL="https://download.videolan.org/pub/cocoapods/prod/MobileVLCKit-3.7.5-a213fd11-6de05adc.tar.xz"
SHA256="a76f7a6cfcde4209b56f943e6e18400659d8a7a93ff482f8b1d059468d11e6be"

IOS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VENDOR="$IOS_DIR/Vendor"
TARGET="$VENDOR/MobileVLCKit.xcframework"

if [ -d "$TARGET" ] && [ -f "$VENDOR/.vlckit-version" ] && [ "$(cat "$VENDOR/.vlckit-version")" = "$VERSION" ]; then
    echo "MobileVLCKit $VERSION already in $TARGET"
    exit 0
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "Downloading MobileVLCKit $VERSION from download.videolan.org..."
curl -fL --retry 3 -o "$WORK/vlckit.tar.xz" "$URL"
ACTUAL="$(shasum -a 256 "$WORK/vlckit.tar.xz" | cut -d' ' -f1)"
if [ "$ACTUAL" != "$SHA256" ]; then
    echo "SHA-256 mismatch: expected $SHA256, got $ACTUAL" >&2
    exit 1
fi

mkdir -p "$WORK/x"
tar -xJf "$WORK/vlckit.tar.xz" -C "$WORK/x"
FOUND="$(find "$WORK/x" -maxdepth 3 -type d -name MobileVLCKit.xcframework | head -n 1)"
if [ -z "$FOUND" ]; then
    echo "MobileVLCKit.xcframework not found in the archive" >&2
    exit 1
fi

mkdir -p "$VENDOR"
rm -rf "$TARGET"
mv "$FOUND" "$TARGET"
LICENSE="$(find "$WORK/x" -maxdepth 3 -name 'COPYING*' | head -n 1)"
[ -n "$LICENSE" ] && cp "$LICENSE" "$VENDOR/MobileVLCKit-COPYING.txt"
echo "$VERSION" > "$VENDOR/.vlckit-version"
echo "MobileVLCKit $VERSION ready in $TARGET"
