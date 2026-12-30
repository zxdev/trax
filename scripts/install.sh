#!/usr/bin/env bash
# Build and install Trax.app from source.
#   scripts/install.sh                     -> /Applications  (or ~/Applications if /Applications isn't writable)
#   INSTALL_DIR=~/Apps scripts/install.sh  -> a directory of your choice
source "$(dirname "$0")/lib.sh"
cd "$ROOT"

command -v swift >/dev/null || die "Swift toolchain not found. Install the Command Line Tools: xcode-select --install"
"$ROOT/scripts/build-app.sh"

DEST="${INSTALL_DIR:-/Applications}"
[ -w "$DEST" ] || { [ -n "${INSTALL_DIR:-}" ] && die "$DEST is not writable"; DEST="$HOME/Applications"; mkdir -p "$DEST"; warn "/Applications not writable; installing to $DEST"; }

# Replace an existing install only if it is ours; never overwrite some other app that happens to be named Trax.
if [ -e "$DEST/Trax.app" ]; then
  id="$(defaults read "$DEST/Trax.app/Contents/Info" CFBundleIdentifier 2>/dev/null || true)"
  [ "$id" = "dev.zxdev.trax" ] || die "$DEST/Trax.app exists and is not Trax's (bundle id '${id:-unknown}'); not replacing it"
fi

say "Installing to $DEST"
rm -rf "$DEST/Trax.app"
cp -R "$APP" "$DEST/Trax.app"
echo "Installed $DEST/Trax.app  (open it from Finder or: open \"$DEST/Trax.app\")"
