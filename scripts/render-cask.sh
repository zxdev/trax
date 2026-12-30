#!/usr/bin/env bash
# Render packaging/homebrew/trax.rb.in into dist/trax.rb using the current VERSION and the built DMG's sha256.
#   REPO=you/trax scripts/render-cask.sh
source "$(dirname "$0")/lib.sh"
: "${REPO:?set REPO to your GitHub owner/name, e.g. REPO=you/trax}"
DMG="$DIST/Trax-$VERSION.dmg"
[ -f "$DMG" ] || die "$DMG not found; run scripts/make-dmg.sh first"
SHA="$(shasum -a 256 "$DMG" | cut -d' ' -f1)"
mkdir -p "$DIST"
sed -e "s/@VERSION@/$VERSION/g" -e "s/@SHA256@/$SHA/g" -e "s#@REPO@#$REPO#g" "$ROOT/packaging/homebrew/trax.rb.in" > "$DIST/trax.rb"
ruby -c "$DIST/trax.rb" >/dev/null || die "rendered cask has a Ruby syntax error"
say "Wrote $DIST/trax.rb  (version $VERSION, sha256 ${SHA:0:12}…)"
echo "Copy it to Casks/trax.rb in your tap repository."
