#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
config="${CONFIGURATION:-release}"
mkdir -p .build
lock="$PWD/.build/lumen-package.lock"
if ! mkdir "$lock" 2>/dev/null; then
    echo 'Another Lumen packaging job is running.' >&2
    exit 1
fi
staging="$(mktemp -d "$PWD/.build/lumen-package.XXXXXX")"
trap 'rm -rf "$staging"; rmdir "$lock"' EXIT
swift build -c "$config"
bin_dir="$(swift build -c "$config" --show-bin-path)"
metal_src="$PWD/Sources/LumenRender/Shaders/Shaders.metal"
# Xcode 16's SwiftPM copies Shaders.metal instead of compiling it, while newer
# Xcodes compile it into default.metallib. Compile from source whenever a bundle
# is missing its metallib so packaging never depends on SwiftPM's behaviour.
for bundle in "$bin_dir/"*.bundle; do
    [ -d "$bundle" ] || continue
    resources="$bundle/Contents/Resources"
    mkdir -p "$resources"
    if [ ! -f "$resources/default.metallib" ] && [ -f "$metal_src" ]; then
        scratch="$(mktemp -d)"
        if xcrun -sdk macosx metal -c "$metal_src" -o "$scratch/Shaders.air" 2>/dev/null; then
            xcrun -sdk macosx metallib "$scratch/Shaders.air" -o "$resources/default.metallib"
        fi
        rm -rf "$scratch"
    fi
done
destination="$PWD/.build/Lumen.app"
app="$staging/Lumen.app"
if pgrep -x Lumen >/dev/null; then
    echo 'Quit Lumen before packaging. Replacing a running app invalidates macOS permission requests.' >&2
    exit 1
fi
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin_dir/Lumen" "$app/Contents/MacOS/Lumen"
# The agent CLI lives inside the app bundle so an MCP client can use
# /Applications/Lumen.app/Contents/MacOS/lumen-cli as its command.
if [ -x "$bin_dir/lumen-cli" ]; then
  cp "$bin_dir/lumen-cli" "$app/Contents/MacOS/lumen-cli"
fi
# Ship stripped: local symbol tables are disk weight with no runtime use.
# Runs before every codesign below (strip invalidates prior signatures).
strip -x "$app/Contents/MacOS/Lumen"
if [ -x "$app/Contents/MacOS/lumen-cli" ]; then
  strip -x "$app/Contents/MacOS/lumen-cli"
fi
cp App/Info.plist "$app/Contents/Info.plist"
# The native app ships the music library and the curated studio click tiles.
# Legacy interaction MP3s and the generic touches folder are retired: the
# canonical recorded catalog lives in Contents/Resources/Sounds.
mkdir -p "$app/Contents/Resources/Audio"
ditto App/public/assets/music "$app/Contents/Resources/Audio/music"
ditto App/public/assets/typing "$app/Contents/Resources/Audio/typing"
ditto App/public/assets/cursor-clicks "$app/Contents/Resources/Audio/cursor-clicks"
# CC0 one-shot library (typing keys + clicks) produced by scripts/rebuild_recorded_sounds.py.
# BundledAudioAssets.sound(named:) resolves it from Contents/Resources/Sounds.
if [ -d Resources/Sounds ]; then
    ditto Resources/Sounds "$app/Contents/Resources/Sounds"
fi
mkdir -p "$app/Contents/Resources/Wallpapers"
if [ -d App/public/assets/wallpapers ]; then
    ditto App/public/assets/wallpapers "$app/Contents/Resources/Wallpapers"
fi
for bundle in "$bin_dir/"*.bundle; do
    [ -d "$bundle" ] || continue
    case "$(basename "$bundle")" in
        *Tests*.bundle) continue ;; # dev/test payloads never ship in release
    esac
    ditto "$bundle" "$app/Contents/Resources/$(basename "$bundle")"
done
# DeepFilterNet is staged explicitly at Contents/Resources/DeepFilterNet
# below, and DeepFilterNet.executable resolves that Bundle.main path first
# (Sources/LumenAudio/DeepFilterNet.swift), so the identical copy SwiftPM
# embeds in Lumen_LumenAudio.bundle is unreachable dead weight (~27 MB).
rm -rf "$app/Contents/Resources/Lumen_LumenAudio.bundle/Contents/Resources/DeepFilterNet"
if ! find "$app/Contents/Resources" -name default.metallib -print -quit | /usr/bin/grep -q .; then
    echo 'Missing default.metallib after packaging.' >&2
    exit 1
fi
icon_dir="$staging/Lumen.iconset"
mkdir -p "$icon_dir"
swift - App/public/assets/brand/logo/lumen-icon.png "$icon_dir" <<'SWIFT'
import AppKit
let args = CommandLine.arguments
guard let source = NSImage(contentsOfFile: args[1]) else { fatalError("Cannot read Lumen logo") }
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0), let context = NSGraphicsContext(bitmapImageRep: bitmap) else { fatalError("Icon allocation failed") }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let side = CGFloat(pixels), width = side, height = width * source.size.height / source.size.width
        source.draw(in: NSRect(x: (side - width) / 2, y: (side - height) / 2, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()
        let suffix = scale == 2 ? "@2x" : ""
        let output = URL(fileURLWithPath: args[2]).appendingPathComponent("icon_\(size)x\(size)\(suffix).png")
        guard let data = bitmap.representation(using: .png, properties: [:]) else { fatalError("Icon encoding failed") }
        try data.write(to: output)
    }
}
SWIFT
iconutil -c icns "$icon_dir" -o "$app/Contents/Resources/Lumen.icns"
mkdir -p "$app/Contents/Frameworks"
cp Vendor/moonshine/lib/*.dylib "$app/Contents/Frameworks/" 2>/dev/null || true
install_name_tool -add_rpath "@executable_path/../Frameworks" "$app/Contents/MacOS/Lumen" 2>/dev/null || true
for f in "$app"/Contents/Frameworks/*.dylib; do
    [ -e "$f" ] || continue
    strip -x "$f" # dynamic exports untouched; verified symbol parity (Track 12)
    codesign --force --sign "${LUMEN_SIGN_ID:--}" "$f"
done

signing_identity="${CODE_SIGN_IDENTITY:-}"
if [ -z "$signing_identity" ]; then
    identities="$(security find-identity -v -p codesigning | sed -nE 's/^[[:space:]]*[0-9]+\) ([A-F0-9]{40}) .*/\1/p')"
    if [ "$(printf '%s\n' "$identities" | sed '/^$/d' | wc -l | tr -d ' ')" = 1 ]; then
        signing_identity="$identities"
    else
        signing_identity=-
        echo 'Using ad hoc signing. Set CODE_SIGN_IDENTITY for stable macOS permissions across builds.' >&2
    fi
fi
# Stage the pinned model executable at the explicit installed lookup path.
df_source="$PWD/Sources/LumenAudio/Resources/DeepFilterNet"
df_dest="$app/Contents/Resources/DeepFilterNet"
if [ "$(uname -m)" = arm64 ]; then
    [ -x "$df_source/deep-filter" ] || { echo 'Missing executable DeepFilterNet helper' >&2; exit 1; }
    ditto "$df_source" "$df_dest"
    strip -x "$df_dest/deep-filter"
    chmod 755 "$df_dest/deep-filter"
    codesign --force --sign "$signing_identity" "$df_dest/deep-filter"
    codesign --verify --strict "$df_dest/deep-filter"
fi
codesign --force --sign "$signing_identity" --identifier com.lumen.studio "$app"
codesign --verify --strict "$app"
plutil -lint "$app/Contents/Info.plist"
if pgrep -x Lumen >/dev/null; then
    echo 'Lumen was opened during packaging. Quit it before installing the new build.' >&2
    exit 1
fi
swift - "$app" "$destination" <<'SWIFT'
import Foundation
import Darwin
let source = CommandLine.arguments[1], destination = CommandLine.arguments[2]
let result = FileManager.default.fileExists(atPath: destination)
    ? renameatx_np(AT_FDCWD, source, AT_FDCWD, destination, UInt32(RENAME_SWAP))
    : rename(source, destination)
guard result == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
SWIFT
codesign --verify --strict "$destination"
echo "Built $destination"
