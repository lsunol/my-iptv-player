#!/bin/sh
# Builds an UNSIGNED OpenIPTV.ipa for sideloading (SideStore, AltStore, Sideloadly).
#
#   sh ios/scripts/build-ipa.sh
#
# The IPA carries no signature and no provisioning profile on purpose: iOS only
# runs apps signed for the device that installs them, so each user signs it
# with their own Apple ID when they install it. Never publish a build signed
# with the developer's team here.
#
# Output: ios/build/dist/OpenIPTV-<version>.ipa (+ prints its SHA-256).
set -eu

IOS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT="$IOS_DIR/OpenIPTV.xcodeproj"
SCHEME="OpenIPTV"
DERIVED="$IOS_DIR/build/ipa-derived"
DIST="$IOS_DIR/build/dist"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

if [ ! -d "$IOS_DIR/Vendor/MobileVLCKit.xcframework" ]; then
    echo "MobileVLCKit is missing. Run first: sh ios/scripts/fetch_vlckit.sh" >&2
    exit 1
fi

echo "Building $SCHEME (Release, iphoneos, unsigned)..."
xcodebuild \
    -project "$PROJECT" \
    -scheme "$SCHEME" \
    -configuration Release \
    -sdk iphoneos \
    -derivedDataPath "$DERIVED" \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGN_IDENTITY="" \
    ONLY_ACTIVE_ARCH=NO \
    clean build

APP="$DERIVED/Build/Products/Release-iphoneos/$SCHEME.app"
if [ ! -d "$APP" ]; then
    echo "Build succeeded but $APP was not found" >&2
    exit 1
fi

# Version from the built bundle, so the file name always matches the app.
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Info.plist")"
OUT="$DIST/$SCHEME-$VERSION.ipa"

# An IPA is a zip with the app inside Payload/.
mkdir -p "$STAGE/Payload" "$DIST"
cp -R "$APP" "$STAGE/Payload/"
rm -f "$OUT"
(cd "$STAGE" && zip -qry "$OUT" Payload)

SHA="$(shasum -a 256 "$OUT" | cut -d' ' -f1)"
echo ""
echo "IPA:     $OUT"
echo "Version: $VERSION"
echo "SHA-256: $SHA"
echo ""
echo "Next: attach it to the GitHub release, e.g."
echo "  gh release upload v$VERSION \"$OUT\""
