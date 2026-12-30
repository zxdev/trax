#!/usr/bin/env bash
# Regenerate Resources/AppIcon.icns from Resources/icon.png.
#
# icon.png is a canvas with a square app tile in the middle. Using the whole canvas would shrink the tile and bake in
# its background, so this finds the tile by its lit rim, crops it, and draws it as a standard macOS icon: an 824-pt
# tile centred on a transparent 1024 canvas with rounded corners.
source "$(dirname "$0")/lib.sh"
SRC="$ROOT/Resources/icon.png"; OUT="$ROOT/Resources/AppIcon.icns"
[ -f "$SRC" ] || die "$SRC not found"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT

cat > "$WORK/icon.swift" <<'SWIFT'
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[1]) as CFURL, nil),
      let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { fatalError("cannot read \(args[1])") }
let w = img.width, h = img.height

// Read RGBA pixels.
var px = [UInt8](repeating: 0, count: w * h * 4)
let cs = CGColorSpaceCreateDeviceRGB()
let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))

// Walking in from the left, right and top along the middle, the tile starts where the canvas gets clearly brighter.
// The bottom edge is not searched: the drop shadow hides it, and the tile is square.
func lum(_ x: Int, _ y: Int) -> Int { let i = (y * w + x) * 4; return (Int(px[i]) + Int(px[i + 1]) + Int(px[i + 2])) / 3 }
func edge(_ n: Int, _ at: (Int) -> Int) -> Int {
    guard let e = (0..<n / 2).first(where: { at($0) - at(0) > 14 }) else { fatalError("tile edge not found") }
    return e
}
let left = edge(w) { lum($0, h / 2) }, right = w - 1 - edge(w) { lum(w - 1 - $0, h / 2) }, top = edge(h) { lum(w / 2, $0) }
let side = right - left + 1
FileHandle.standardError.write("tile: x \(left)-\(right), top \(top)  (\(side) square)\n".data(using: .utf8)!)
guard side > w / 2, top + side <= h else { fatalError("that doesn't look like a centred tile") }

// Crop slightly inside the tile edge so no canvas leaks in at the sides.
let inset = 3
let crop = CGRect(x: left + inset, y: top + inset, width: side - 2 * inset, height: side - 2 * inset)
guard let tile = img.cropping(to: crop) else { fatalError("crop failed") }

// Draw as a macOS icon: 824-pt tile on a transparent 1024 canvas, rounded corners (clip removes the crop's corner bleed).
let S = 1024, art = 824, off = (S - art) / 2
let out = CGContext(data: nil, width: S, height: S, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
out.interpolationQuality = .high
let rect = CGRect(x: off, y: off, width: art, height: art)
let radius = CGFloat(art) * 0.225
out.saveGState()
out.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)); out.clip()
out.draw(tile, in: rect)
out.restoreGState()

let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: args[2]) as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, out.makeImage()!, nil)
guard CGImageDestinationFinalize(dest) else { fatalError("write failed") }
SWIFT

say "Rendering 1024px master from $(basename "$SRC")"
swiftc -O -o "$WORK/icon" "$WORK/icon.swift"
"$WORK/icon" "$SRC" "$WORK/master.png"

say "Building iconset"
SET="$WORK/AppIcon.iconset"; mkdir -p "$SET"
for s in 16 32 128 256 512; do
  sips -z $s $s "$WORK/master.png" --out "$SET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$WORK/master.png" --out "$SET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$SET" -o "$OUT"
say "Wrote $OUT ($(du -h "$OUT" | cut -f1))"
