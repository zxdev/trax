#!/usr/bin/env bash
# Build dist/Trax-<version>.dmg: a disk image with Trax.app and an Applications shortcut to drag it onto.
#
#   scripts/make-dmg.sh                 build the app first if needed, then the image
#   NOTARY_PROFILE=trax scripts/make-dmg.sh --notarize
#                                       also notarize and staple (needs a Developer ID build; see docs/releasing.md)
source "$(dirname "$0")/lib.sh"
cd "$ROOT"

NOTARIZE=0; [ "${1:-}" = "--notarize" ] && NOTARIZE=1
[ -d "$APP" ] || "$ROOT/scripts/build-app.sh"

DMG="$DIST/Trax-$VERSION.dmg"
STAGE="$(mktemp -d)"; trap 'rm -rf "$STAGE"' EXIT
say "Staging"
cp -R "$APP" "$STAGE/Trax.app"
ln -s /Applications "$STAGE/Applications"
cp "$ROOT/LICENSE" "$STAGE/LICENSE.txt"

say "Creating $DMG"
rm -f "$DMG"
# `hdiutil create -srcfolder` is deprecated in favour of `diskutil image create from` (macOS 15+). Prefer the new
# command, and fall back to hdiutil on older systems where it doesn't exist.
if diskutil image create from --help >/dev/null 2>&1; then
  diskutil image create from --format UDZO --volumeName "Trax $VERSION" "$STAGE" "$DMG" >/dev/null
else
  hdiutil create -volname "Trax $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
fi
[ -f "$DMG" ] || die "image was not created"
hdiutil verify "$DMG" >/dev/null || die "image failed verification"

IDENTITY="${CODESIGN_IDENTITY:--}"
[ "$IDENTITY" != "-" ] && codesign --force --timestamp --sign "$IDENTITY" "$DMG"

if [ "$NOTARIZE" = 1 ]; then
  [ "$IDENTITY" != "-" ] || die "notarization needs a Developer ID build (set CODESIGN_IDENTITY)"
  [ -n "${NOTARY_PROFILE:-}" ] || die "set NOTARY_PROFILE (xcrun notarytool store-credentials …)"
  say "Notarizing (this waits for Apple)"
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
fi

say "Done: $DMG"
echo "sha256: $(shasum -a 256 "$DMG" | cut -d' ' -f1)"
du -h "$DMG" | awk '{print "size:   "$1}'
