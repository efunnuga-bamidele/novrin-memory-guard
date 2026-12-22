#!/bin/bash
# Makes "Novrin Memory Guard.app" in .build/app/. Usage: build-app.sh [--debug] [--id BUNDLE_ID] [--sign IDENTITY] [--dmg]
# Signed with the same identity ("Novrin Local Signing"), an update keeps the permissions macOS gave the app before; unsigned, it loses them.
set -euo pipefail
cd "$(dirname "$0")/.."
config=release id=org.novrin.memoryguard.mac sign="${NOVRIN_SIGN:--}" dmg=no
while [ $# -gt 0 ]; do
  case "$1" in
    --debug) config=debug; shift ;;
    --id) id="${2:?--id needs a bundle id}"; shift 2 ;;
    --sign) sign="${2:?--sign needs an identity}"; shift 2 ;;
    --dmg) dmg=yes; shift ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done
name="Novrin Memory Guard" version="$(tr -d '[:space:]' < ../VERSION)" work=.build/app
app="$work/$name.app"

build=(swift build -c "$config" --arch arm64 --arch x86_64 --product NovrinMemoryGuard)
"${build[@]}"
binary="$("${build[@]}" --show-bin-path)/NovrinMemoryGuard"

# Only a debug build may know about made-up homes. This text stands beside that code; see Launch.swift.
trial=no
if LC_ALL=C grep -aqF 'This is a test copy on a made-up home' "$binary"; then trial=yes; fi
case "$config/$trial" in
  release/yes) echo "The release build still has the test-copy code in it." >&2; exit 1 ;;
  debug/no) echo "The test-copy text is missing, so the release check means nothing." >&2; exit 1 ;;
esac

rm -rf "$app" "$work/AppIcon.iconset"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$work/AppIcon.iconset"
cp "$binary" "$app/Contents/MacOS/$name"
[ "$config" = debug ] || strip -x "$app/Contents/MacOS/$name"
for size in 16 32 128 256 512; do
  sips -z $size $size ../brand/novrin-memory-guard-icon-512.png --out "$work/AppIcon.iconset/icon_${size}x${size}.png" > /dev/null
  [ $size = 512 ] || sips -z $((size * 2)) $((size * 2)) ../brand/novrin-memory-guard-icon-512.png --out "$work/AppIcon.iconset/icon_${size}x${size}@2x.png" > /dev/null
done
iconutil -c icns "$work/AppIcon.iconset" -o "$app/Contents/Resources/AppIcon.icns"

files="Memory Guard looks here for large files, duplicates and old files when you start a scan. Nothing is removed without asking you."
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$id</string>
<key>CFBundleName</key><string>$name</string>
<key>CFBundleDisplayName</key><string>$name</string>
<key>CFBundleExecutable</key><string>$name</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleVersion</key><string>$version</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>NSAppleEventsUsageDescription</key><string>Novrin Memory Guard asks an app to quit when you choose Quit, and asks Finder to move an app to the Trash when you uninstall one that macOS protects.</string>
<key>NSDesktopFolderUsageDescription</key><string>$files</string>
<key>NSDocumentsFolderUsageDescription</key><string>$files</string>
<key>NSDownloadsFolderUsageDescription</key><string>$files</string>
<key>NSRemovableVolumesUsageDescription</key><string>$files</string>
</dict></plist>
PLIST
plutil -lint -s "$app/Contents/Info.plist"
codesign --force --sign "$sign" "$app"
codesign --verify --strict "$app"
if [ "$dmg" = yes ]; then
  rm -rf "$work/dmg"; mkdir "$work/dmg"
  ditto "$app" "$work/dmg/$name.app"
  ln -s /Applications "$work/dmg/Applications"
  hdiutil create -quiet -ov -volname "$name" -srcfolder "$work/dmg" -format UDZO "$work/novrin-memory-guard-$version-universal.dmg"
  echo "$PWD/$work/novrin-memory-guard-$version-universal.dmg"
fi
echo "$PWD/$app"
