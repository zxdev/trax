#!/usr/bin/env bash
# Build dist/Trax.app: release-build both executables, assemble the bundle, sign it.
#
#   scripts/build-app.sh                       ad-hoc signed (runs on this Mac; others must approve it in Gatekeeper)
#   CODESIGN_IDENTITY="Developer ID Application: Name (TEAMID)" scripts/build-app.sh
#                                              signed with a real identity + hardened runtime (needed to notarize)
source "$(dirname "$0")/lib.sh"
cd "$ROOT"

say "Building Trax $VERSION (release)"
swift_retry build -c release --product Trax
swift_retry build -c release --product TraxPTYDaemon
BIN="$(swift build -c release --show-bin-path 2>/dev/null || true)"
# --show-bin-path follows the default backend; if we fell back to native, ask that one.
[ -x "$BIN/Trax" ] || BIN="$(swift build --build-system native -c release --show-bin-path 2>/dev/null)"
[ -x "$BIN/Trax" ] && [ -x "$BIN/TraxPTYDaemon" ] || die "built products not found in $BIN"

say "Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/Trax" "$BIN/TraxPTYDaemon" "$APP/Contents/MacOS/"
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
cp "$ROOT/LICENSE" "$ROOT/NOTICE" "$ROOT/THIRD_PARTY_LICENSES.md" "$APP/Contents/Resources/"
BUILD="$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null || echo 1)"
sed -e "s/@VERSION@/$VERSION/" -e "s/@BUILD@/$BUILD/" "$ROOT/Resources/Info.plist.in" > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null || die "Info.plist is invalid"

IDENTITY="${CODESIGN_IDENTITY:--}"
if [ "$IDENTITY" = "-" ]; then
  warn "no CODESIGN_IDENTITY: signing ad-hoc. Fine for this Mac; other Macs will show a Gatekeeper warning."
  FLAGS=(--force --sign -)
else
  FLAGS=(--force --timestamp --options runtime --sign "$IDENTITY")
fi
say "Signing ($([ "$IDENTITY" = "-" ] && echo ad-hoc || echo "$IDENTITY"))"
codesign "${FLAGS[@]}" "$APP/Contents/MacOS/TraxPTYDaemon"     # inner code first
codesign "${FLAGS[@]}" "$APP"
codesign --verify --deep --strict "$APP" || die "signature verification failed"

say "Done: $APP"
du -sh "$APP" | awk '{print "size: "$1}'
