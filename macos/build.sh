#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="${OUT:-$PWD/build/mac}"
mkdir -p "$out"
temp=$(mktemp -d "${TMPDIR:-/tmp}/klever.XXXXXXXX")
trap 'rm -rf "$temp"' EXIT
app="$temp/Klever.app"
res="$app/Contents/Resources"
mkdir -p "$res" "$app/Contents/MacOS"
cp -X macos/Info.plist "$app/Contents/"
if [[ "${CHECK_APP:-0}" == 1 ]]; then
  plutil -replace CFBundleIdentifier -string local.klever.browser.mac.check "$app/Contents/Info.plist"
fi
cp -X ui/*.jpg ui/Manrope.ttf ui/OFL.txt filters/NOTICE.md "$res/"
python3 macos/resources.py "$res"
ico="$temp/Clover.iconset"
mkdir "$ico"
for size in 16 32 128 256 512; do
  for scale in 1 2; do
    suffix=""; if [[ $scale == 2 ]]; then suffix="@2x"; fi
    sips -s format png -z "$((size*scale))" "$((size*scale))" ui/clover.ico --out "$ico/icon_${size}x${size}${suffix}.png" >/dev/null
  done
done
python3 - "$ico" "$res/Clover.icns" <<'PYICON'
import sys,struct,pathlib
src=pathlib.Path(sys.argv[1])
payload=b''
for kind,dim in zip('icp4 icp5 ic07 ic08 ic09 ic10'.split(),['16x16','32x32','128x128','256x256','512x512','512x512@2x']):
    data=(src/('icon_'+dim+'.png')).read_bytes()
    assert data.startswith(b'\x89PNG')
    payload+=struct.pack('>4sI',kind.encode(),len(data)+8)+data
pathlib.Path(sys.argv[2]).write_bytes(b'icns'+struct.pack('>I',len(payload)+8)+payload)
PYICON
xcrun swiftc -swift-version 5 -O -whole-module-optimization -target "$(uname -m)-apple-macosx15.0" \
  -module-cache-path "${SWIFT_MODULECACHE_PATH:-$out/ModuleCache}" -framework AppKit -framework WebKit macos/*.swift -o "$app/Contents/MacOS/Klever"
# iCloud Drive may tag new directories with Finder metadata that breaks signing.
xattr -rd com.apple.FinderInfo "$app" 2>/dev/null || true
xattr -rd com.apple.ResourceFork "$app" 2>/dev/null || true
codesign --verbose=4 --force --sign - --timestamp=none "$app"
codesign --verify --deep --strict "$app"
if [[ -e "$out/Klever.app" ]]; then mv "$out/Klever.app" "$temp/previous.app"; fi
mv "$app" "$out/Klever.app"
echo "$out/Klever.app"
