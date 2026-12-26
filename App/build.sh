#!/bin/bash
# Build YTDown and wrap it into YTDown.app (ad-hoc signed, local use).
set -euo pipefail
cd "$(dirname "$0")"
[ -d embed/dist ] || ./embed.sh
swift build -c release
APP=build/YTDown.app
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS"
cp .build/release/YTDown "$APP/Contents/MacOS/YTDown"
mkdir -p "$APP/Contents/Resources"
cp -R embed/dist "$APP/Contents/Resources/tools"
# app icon: icon/icon_1024.png (regenerate with: swift icon/make_icon.swift icon/icon_1024.png)
IS=$(mktemp -d)/AppIcon.iconset; mkdir -p "$IS"
for n in 16 32 128 256 512; do
  sips -z $n $n icon/icon_1024.png --out "$IS/icon_${n}x${n}.png" >/dev/null
  sips -z $((n*2)) $((n*2)) icon/icon_1024.png --out "$IS/icon_${n}x${n}@2x.png" >/dev/null
done
iconutil -c icns "$IS" -o "$APP/Contents/Resources/AppIcon.icns"
cp icon/icon_1024.png "$APP/Contents/Resources/icon.png"
cat > "$APP/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>YT Down</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleExecutable</key><string>YTDown</string>
<key>CFBundleIdentifier</key><string>local.ytdown</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.3</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PL
# sign every nested Mach-O first (--deep does not reach code stored in Resources), then the bundle
find "$APP/Contents/Resources" -type f \( -perm -u+x -o -name "*.dylib" -o -name "*.so" \) | while read -r f; do
  file "$f" | grep -q "Mach-O" && codesign --force --sign - "$f" || true
done
codesign --force --sign - "$APP"
# distribution archive (ditto keeps permissions/xattrs; plain zip may drop exec bits)
rm -f build/YTDown.zip; ditto -c -k --keepParent "$APP" build/YTDown.zip
echo "built $APP"
# installer disk image (drag to Applications)
STG=$(mktemp -d); cp -R "$APP" "$STG/"; ln -s /Applications "$STG/Applications"
rm -f build/YTDown.dmg; hdiutil create -quiet -volname "YT Down" -srcfolder "$STG" -format UDZO build/YTDown.dmg
rm -rf "$STG"; echo "packaged build/YTDown.dmg, build/YTDown.zip"
