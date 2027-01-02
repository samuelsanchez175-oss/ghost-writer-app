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
# The model runner ships inside the app. Apple Silicon uses the binary plus the MLX libraries next to it.
# shortcut: copied from a local Ollama.app. A Mac that builds without that app still runs if Ollama.app is installed later.
SRC="/Applications/Ollama.app/Contents/Resources"
RUN="$APP/Contents/Resources/ollama-runtime"
if [ -x "$SRC/ollama" ]; then
  mkdir -p "$RUN"
  cp "$SRC/ollama" "$SRC/llama-server" "$RUN/"
  cp -R "$SRC/mlx_metal_v3" "$SRC/mlx_metal_v4" "$RUN/"
  cp "$SRC/GO_LICENSE" "$SRC/XGRAMMAR_LICENSE" "$RUN/" 2>/dev/null || true
  printf '%s\n' "The model runner is Ollama, https://github.com/ollama/ollama, MIT license." > "$RUN/RUNNER.txt"
else
  echo "No Ollama.app. The app will look for one at launch."
fi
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
  <key>CFBundleShortVersionString</key><string>1.1</string>
  <key>CFBundleVersion</key><string>2</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
</dict></plist>
EOF
# A stable signing identity keeps macOS permission grants across rebuilds (ad-hoc signatures change every build).
ID=$(security find-identity -p codesigning 2>/dev/null | grep -o '"Ghosty Local Signing"' | head -1 | tr -d '"' || true)
if [ -d "$APP/Contents/Resources/ollama-runtime" ]; then
  find "$APP/Contents/Resources/ollama-runtime" -type f \( -perm -111 -o -name "*.dylib" \) -print0 |
    while IFS= read -r -d '' f; do
      if [ -n "$ID" ]; then codesign --force --sign "$ID" "$f"; else codesign --force --sign - "$f"; fi
    done
fi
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
