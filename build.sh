#!/bin/bash
# Builds Ghost Writer.app next to this script (icon included). Usage: ./build.sh [--install]
set -euo pipefail
cd "$(dirname "$0")"
APP="Ghost Writer.app"
rm -rf "$APP" AppIcon.iconset
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# The icon art is a rendered picture; make the sizes macOS asks for from it.
mkdir AppIcon.iconset
for s in 16 32 128 256 512; do
  sips -z $s $s assets/AppIcon.png --out "AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
  sips -z $((s * 2)) $((s * 2)) assets/AppIcon.png --out "AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
cp assets/menubar.png assets/menubar-blink.png "$APP/Contents/Resources/"
iconutil -c icns AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
swiftc -O -swift-version 5 main.swift AX.swift Engine.swift Features.swift Settings.swift Diag.swift ScreenOCR.swift ScreenCopy.swift -o "$APP/Contents/MacOS/Ghost Writer"
cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Ghost Writer</string>
  <key>CFBundleDisplayName</key><string>Ghost Writer</string>
  <key>CFBundleIdentifier</key><string>local.ghosty</string>
  <key>CFBundleExecutable</key><string>Ghost Writer</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
</dict></plist>
EOF
# A stable signing identity keeps macOS permission grants across rebuilds (ad-hoc signatures change every build).
ID=$(security find-identity -p codesigning 2>/dev/null | grep -o '"Ghosty Local Signing"' | head -1 | tr -d '"' || true)
if [ -n "$ID" ]; then codesign --force --sign "$ID" "$APP"; else codesign --force --sign - "$APP"; fi
echo "Built $PWD/$APP"
if [ "${1:-}" = "--install" ]; then
  pkill -x Ghosty 2>/dev/null || true
  pkill -x "Ghost Writer" 2>/dev/null || true
  rm -rf /Applications/Ghosty.app  # the app's earlier name
  rm -rf "/Applications/Ghost Writer.app"
  cp -R "$APP" "/Applications/Ghost Writer.app"
  echo "Installed /Applications/Ghost Writer.app"
fi
